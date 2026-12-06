using module ..\Modules\TTSProviderBase.psm1
# Amazon Polly text-to-speech provider
# API: https://docs.aws.amazon.com/polly/latest/dg/API_SynthesizeSpeech.html
# Requests are signed with AWS Signature Version 4; no AWS module is required.

$script:PollyRegions = @(
    'us-east-1', 'us-east-2', 'us-west-1', 'us-west-2', 'ca-central-1', 'eu-west-1', 'eu-west-2', 'eu-west-3',
    'eu-central-1', 'eu-north-1', 'eu-south-2', 'ap-south-1', 'ap-southeast-1', 'ap-southeast-2', 'ap-northeast-1',
    'ap-northeast-2', 'af-south-1', 'sa-east-1'
)
$script:PollyDefaultVoices = @('Amy', 'Emma', 'Brian', 'Arthur', 'Joanna', 'Matthew', 'Ruth', 'Stephen', 'Olivia', 'Niamh', 'Lea', 'Vicki')
$script:PollyFormats = [ordered]@{ 'mp3' = 'mp3'; 'ogg' = 'ogg_vorbis' }
$script:PollyEngines = @('neural', 'generative', 'long-form', 'standard')
$script:PollyVoiceCache = @{}

function Get-Sha256Hex {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (-join ($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') })) } finally { $sha.Dispose() }
}

function Get-HmacSha256 {
    param([Parameter(Mandatory = $true)][byte[]]$Key, [Parameter(Mandatory = $true)][string]$Data)
    $hmac = New-Object System.Security.Cryptography.HMACSHA256 (, $Key)
    try { return , $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Data)) } finally { $hmac.Dispose() }
}

function ConvertTo-AwsUriEncoded {
    param([AllowEmptyString()][string]$Value)
    # RFC 3986 unreserved characters stay; everything else is percent-encoded (upper-case hex)
    $builder = New-Object System.Text.StringBuilder
    foreach ($byte in [System.Text.Encoding]::UTF8.GetBytes($Value)) {
        $c = [char]$byte
        if (($c -ge 'A' -and $c -le 'Z') -or ($c -ge 'a' -and $c -le 'z') -or ($c -ge '0' -and $c -le '9') -or '-_.~'.Contains([string]$c)) {
            [void]$builder.Append($c)
        } else {
            [void]$builder.Append('%' + $byte.ToString('X2'))
        }
    }
    return $builder.ToString()
}

function New-AwsSigV4Headers {
    <#
    .SYNOPSIS
    Returns the headers (Authorization, X-Amz-Date, ...) for an AWS Signature Version 4 request.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('GET', 'POST')][string]$Method,
        [Parameter(Mandatory = $true)][Uri]$Uri,
        [Parameter(Mandatory = $true)][string]$Region,
        [Parameter(Mandatory = $true)][string]$Service,
        [Parameter(Mandatory = $true)][string]$AccessKey,
        [Parameter(Mandatory = $true)][string]$SecretKey,
        [string]$SessionToken,
        [AllowEmptyCollection()][byte[]]$Body = @(),
        [hashtable]$Headers = @{},
        [datetime]$Timestamp = [datetime]::UtcNow
    )
    $amzDate = $Timestamp.ToUniversalTime().ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $dateStamp = $amzDate.Substring(0, 8)
    $payloadHash = Get-Sha256Hex -Bytes $Body

    $allHeaders = @{}
    foreach ($key in $Headers.Keys) { $allHeaders[$key.ToLowerInvariant()] = ([string]$Headers[$key]).Trim() }
    $allHeaders['host'] = $Uri.Authority
    $allHeaders['x-amz-date'] = $amzDate
    if ($SessionToken) { $allHeaders['x-amz-security-token'] = $SessionToken }

    $sortedNames = @($allHeaders.Keys | Sort-Object { $_ } -CaseSensitive)
    $canonicalHeaders = ($sortedNames | ForEach-Object { "$($_):$($allHeaders[$_])`n" }) -join ''
    $signedHeaders = $sortedNames -join ';'

    $path = $Uri.AbsolutePath
    if (-not $path) { $path = '/' }
    $canonicalPath = (($path -split '/') | ForEach-Object { ConvertTo-AwsUriEncoded ([Uri]::UnescapeDataString($_)) }) -join '/'

    $query = $Uri.Query.TrimStart('?')
    $canonicalQuery = ''
    if ($query) {
        $pairs = foreach ($part in ($query -split '&')) {
            $kv = $part -split '=', 2
            $name = ConvertTo-AwsUriEncoded ([Uri]::UnescapeDataString($kv[0]))
            $value = if ($kv.Count -gt 1) { ConvertTo-AwsUriEncoded ([Uri]::UnescapeDataString($kv[1])) } else { '' }
            "$name=$value"
        }
        $canonicalQuery = ($pairs | Sort-Object -CaseSensitive) -join '&'
    }

    $canonicalRequest = "$Method`n$canonicalPath`n$canonicalQuery`n$canonicalHeaders`n$signedHeaders`n$payloadHash"
    $scope = "$dateStamp/$Region/$Service/aws4_request"
    $stringToSign = "AWS4-HMAC-SHA256`n$amzDate`n$scope`n$(Get-Sha256Hex -Bytes ([System.Text.Encoding]::UTF8.GetBytes($canonicalRequest)))"

    $kDate = Get-HmacSha256 -Key ([System.Text.Encoding]::UTF8.GetBytes("AWS4$SecretKey")) -Data $dateStamp
    $kRegion = Get-HmacSha256 -Key $kDate -Data $Region
    $kService = Get-HmacSha256 -Key $kRegion -Data $Service
    $kSigning = Get-HmacSha256 -Key $kService -Data 'aws4_request'
    $signature = -join ((Get-HmacSha256 -Key $kSigning -Data $stringToSign) | ForEach-Object { $_.ToString('x2') })

    $result = @{
        'Authorization'        = "AWS4-HMAC-SHA256 Credential=$AccessKey/$scope, SignedHeaders=$signedHeaders, Signature=$signature"
        'X-Amz-Date'           = $amzDate
    }
    if ($SessionToken) { $result['X-Amz-Security-Token'] = $SessionToken }
    return $result
}

function Get-PollyCredentials {
    param([hashtable]$Settings = @{})
    $access = $Settings['AccessKey']
    if (-not $access) { $access = $Settings['AccessKeyId'] }
    $secret = $Settings['SecretKey']
    if (-not $secret) { $secret = $Settings['SecretAccessKey'] }
    $region = if ($Settings['Region']) { [string]$Settings['Region'] } else { 'eu-west-2' }
    return @{ AccessKey = [string]$access; SecretKey = [string]$secret; SessionToken = [string]$Settings['SessionToken']; Region = $region.Trim().ToLowerInvariant() }
}

function Invoke-PollyRequest {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [Parameter(Mandatory = $true)][ValidateSet('GET', 'POST')][string]$Method,
        [Parameter(Mandatory = $true)][string]$PathAndQuery,
        [byte[]]$Body = $null,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 60
    )
    $credentials = Get-PollyCredentials -Settings $Settings
    $uri = [Uri]"https://polly.$($credentials.Region).amazonaws.com$PathAndQuery"
    $bodyBytes = if ($Body) { $Body } else { [byte[]]@() }
    $signedHeaders = @{}
    if ($Body) { $signedHeaders['content-type'] = 'application/json' }
    $authHeaders = New-AwsSigV4Headers -Method $Method -Uri $uri -Region $credentials.Region -Service 'polly' `
        -AccessKey $credentials.AccessKey -SecretKey $credentials.SecretKey -SessionToken $credentials.SessionToken -Body $bodyBytes -Headers $signedHeaders
    $params = @{ Provider = 'AWSPolly'; Method = $Method; Uri = $uri.AbsoluteUri; Headers = $authHeaders; MaxRetries = $MaxRetries; TimeoutSec = $TimeoutSec }
    if ($Body) { $params.Body = $Body; $params.ContentType = 'application/json' }
    return Invoke-TTSHttpRequest @params
}

function New-PollySpeechRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $voice = if ($Settings['Voice']) { [string]$Settings['Voice'] } else { 'Amy' }
    $engine = if ($Settings['Engine']) { ([string]$Settings['Engine']).ToLowerInvariant() } else { 'neural' }
    $format = if ($Settings['Format']) { ([string]$Settings['Format']).ToLowerInvariant() } else { 'mp3' }
    $outputFormat = if ($script:PollyFormats.Contains($format)) { $script:PollyFormats[$format] } else { 'mp3' }

    $textType = 'text'
    $content = $Text
    $isSsml = [bool]$Settings['EnableSSML'] -and $Text.TrimStart().StartsWith('<speak')
    $rate = if ($Settings['Rate']) { [double]$Settings['Rate'] } else { 1.0 }
    $pitch = if ($Settings['Pitch'] -and $engine -eq 'standard') { [double]$Settings['Pitch'] } else { 0 }
    if ($isSsml) {
        $textType = 'ssml'
    } elseif ([math]::Abs($rate - 1.0) -gt 0.001 -or [math]::Abs($pitch) -gt 0.001) {
        $attributes = @()
        if ([math]::Abs($rate - 1.0) -gt 0.001) { $attributes += "rate=""$([int][math]::Round($rate * 100))%""" }
        if ([math]::Abs($pitch) -gt 0.001) {
            $sign = if ($pitch -gt 0) { '+' } else { '' }
            $attributes += "pitch=""$sign$([int][math]::Round($pitch))%"""
        }
        $content = "<speak><prosody $($attributes -join ' ')>$(ConvertTo-TTSXmlText $Text)</prosody></speak>"
        $textType = 'ssml'
    }

    $body = [ordered]@{ Engine = $engine; OutputFormat = $outputFormat; Text = $content; TextType = $textType; VoiceId = $voice }
    if ($Settings['LanguageCode']) { $body.LanguageCode = [string]$Settings['LanguageCode'] }
    return $body | ConvertTo-Json -Compress
}

function Invoke-PollySynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $body = New-PollySpeechRequest -Text $Text -Settings $Settings
    $response = Invoke-PollyRequest -Settings $Settings -Method POST -PathAndQuery '/v1/speech' -Body ([System.Text.Encoding]::UTF8.GetBytes($body))
    if ($response.ContentType -match 'json') { throw "Amazon Polly returned JSON instead of audio: $($response.Text)" }
    return , ([byte[]]$response.Bytes)
}

class AWSPollyTTSProvider : TTSProvider {
    AWSPollyTTSProvider() { $this.Init(@{}) }
    AWSPollyTTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'AWSPolly'
        $this.DisplayName = 'Amazon Polly'
        $this.Description = 'Amazon Polly neural, generative and standard voices'
        $this.MaxTextLength = 2800   # 3,000 billed characters per request, leaving room for SSML
        $this.SupportedFormats = @('mp3', 'ogg')
        $this.SupportsSSML = $true
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [string[]] GetRequiredKeys() { return @('AccessKey', 'SecretKey', 'Region') }

    [hashtable] ValidateConfiguration([hashtable]$config) {
        $credentials = Get-PollyCredentials -Settings $config
        $errors = @()
        if (-not $credentials.AccessKey) { $errors += 'AWS access key ID is required' }
        if (-not $credentials.SecretKey) { $errors += 'AWS secret access key is required' }
        if ($credentials.Region -notmatch '^[a-z]{2}(-[a-z]+)+-\d$') { $errors += "Region '$($credentials.Region)' is not a valid AWS region" }
        return @{ IsValid = ($errors.Count -eq 0); Errors = $errors }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'AccessKey'; Control = 'AccessKeyIdBox'; Label = 'Access key ID'; Required = $true }
            @{ Key = 'SecretKey'; Control = 'SecretAccessKeyBox'; Label = 'Secret access key'; Required = $true; Secret = $true }
            @{ Key = 'Region'; Control = 'RegionCombo'; Label = 'Region'; Required = $true; Options = $script:PollyRegions; Default = 'eu-west-2' }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = $script:PollyDefaultVoices; Default = 'Amy' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Rate'; Control = 'RateSlider'; Default = 1.0 }
            @{ Key = 'Pitch'; Control = 'PitchSlider'; Default = 0 }
            @{ Key = 'Format'; Control = 'FormatCombo'; Options = @($script:PollyFormats.Keys); Default = 'mp3' }
        )
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            [void](Invoke-PollyRequest -Settings $config -Method GET -PathAndQuery '/v1/voices?Engine=neural' -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'AWSPolly' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $voices = $script:PollyDefaultVoices
        if ($this.ValidateConfiguration($this.Configuration).IsValid) {
            $region = (Get-PollyCredentials -Settings $this.Configuration).Region
            try {
                if (-not $script:PollyVoiceCache.ContainsKey($region)) {
                    $response = Invoke-PollyRequest -Settings $this.Configuration -Method GET -PathAndQuery '/v1/voices?Engine=neural' -MaxRetries 1 -TimeoutSec 20
                    $script:PollyVoiceCache[$region] = @($response.Json.Voices | ForEach-Object { $_.Id } | Sort-Object)
                }
                $voices = $script:PollyVoiceCache[$region]
            } catch {
                Write-TTSProviderLog -Provider 'AWSPolly' -Level 'WARNING' -Message "Could not load voice list, using defaults: $($_.Exception.Message)"
            }
        }
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'Amy' }
        return @{
            Voices           = @($voices)
            Engines          = $script:PollyEngines
            Formats          = @($script:PollyFormats.Keys)
            Defaults         = @{ Voices = $defaultVoice; Engines = 'neural'; Formats = 'mp3' }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-PollySynthesis -Text $text -Settings $settings
    }
}

function New-AWSPollyTTSProviderInstance {
    param([hashtable]$Config = @{})
    return [AWSPollyTTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'AWSPolly'
        DisplayName = 'Amazon Polly'
        Description = 'Amazon Polly neural, generative and standard voices'
    }
}

Export-ModuleMember -Function 'New-AWSPollyTTSProviderInstance', 'Get-TTSProviderInfo', 'New-AwsSigV4Headers', 'New-PollySpeechRequest', 'Invoke-PollySynthesis'
