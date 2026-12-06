using module ..\Modules\TTSProviderBase.psm1
# Microsoft Azure AI Speech text-to-speech provider
# API: https://learn.microsoft.com/azure/ai-services/speech-service/rest-text-to-speech

$script:AzureRegions = @(
    'australiacentral', 'australiaeast', 'brazilsouth', 'canadacentral', 'canadaeast', 'centralindia', 'centralus',
    'eastasia', 'eastus', 'eastus2', 'francecentral', 'germanywestcentral', 'japaneast', 'japanwest', 'koreacentral',
    'northcentralus', 'northeurope', 'norwayeast', 'southafricanorth', 'southcentralus', 'southeastasia',
    'swedencentral', 'switzerlandnorth', 'uaenorth', 'uksouth', 'ukwest', 'westcentralus', 'westeurope',
    'westus', 'westus2', 'westus3'
)

# Format name -> X-Microsoft-OutputFormat value
$script:AzureFormats = [ordered]@{
    'mp3' = 'audio-24khz-96kbitrate-mono-mp3'
    'wav' = 'riff-24khz-16bit-mono-pcm'
    'ogg' = 'ogg-24khz-16bit-mono-opus'
}

$script:AzureDefaultVoices = @(
    'en-GB-SoniaNeural', 'en-GB-RyanNeural', 'en-GB-LibbyNeural', 'en-US-JennyNeural', 'en-US-GuyNeural',
    'en-US-AriaNeural', 'en-AU-NatashaNeural', 'en-IE-EmilyNeural', 'fr-FR-DeniseNeural', 'de-DE-KatjaNeural',
    'es-ES-ElviraNeural', 'it-IT-ElsaNeural'
)

$script:AzureStyles = @('general', 'cheerful', 'friendly', 'calm', 'sad', 'angry', 'excited', 'hopeful', 'customerservice', 'newscast', 'empathetic')

$script:AzureVoiceCache = @{}

function Get-AzureRegion {
    param([hashtable]$Settings)
    $region = $Settings['Region']
    if (-not $region) { $region = $Settings['Datacenter'] }   # older config.json files
    if ($region) { $region = ([string]$region).Trim().ToLowerInvariant() }
    return $region
}

function Get-AzureVoiceLocale {
    <#
    .SYNOPSIS
    Derives the xml:lang locale from an Azure voice name (en-GB-SoniaNeural -> en-GB).
    #>
    param([Parameter(Mandatory = $true)][string]$Voice)
    if ($Voice -match '^([a-z]{2,3}-[A-Za-z]{2,4}(-[A-Za-z]{2})?)-') { return $Matches[1] }
    return 'en-US'
}

function New-AzureSsml {
    <#
    .SYNOPSIS
    Builds an SSML document for Azure. Text is XML-escaped unless it is already SSML.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][string]$Voice,
        [double]$Rate = 1.0,
        [double]$Pitch = 0,
        [string]$Style = '',
        [switch]$IsSsml
    )
    if ($IsSsml -and $Text.TrimStart().StartsWith('<speak', [System.StringComparison]::OrdinalIgnoreCase)) { return $Text }

    $locale = Get-AzureVoiceLocale -Voice $Voice
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $body = if ($IsSsml) { $Text } else { ConvertTo-TTSXmlText -Text $Text }

    $prosodyAttributes = @()
    if ($Rate -gt 0 -and [math]::Abs($Rate - 1.0) -gt 0.001) { $prosodyAttributes += "rate='$($Rate.ToString('0.##', $culture))'" }
    if ([math]::Abs($Pitch) -gt 0.001) {
        $sign = if ($Pitch -gt 0) { '+' } else { '' }
        $prosodyAttributes += "pitch='$sign$($Pitch.ToString('0.#', $culture))st'"
    }
    if ($prosodyAttributes.Count -gt 0) { $body = "<prosody $($prosodyAttributes -join ' ')>$body</prosody>" }
    if ($Style -and $Style -ne 'general') { $body = "<mstts:express-as style='$(ConvertTo-TTSXmlText $Style)'>$body</mstts:express-as>" }

    return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xmlns:mstts='https://www.w3.org/2001/mstts' xml:lang='$locale'><voice name='$(ConvertTo-TTSXmlText $Voice)'>$body</voice></speak>"
}

function Invoke-AzureSynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $region = Get-AzureRegion -Settings $Settings
    $voice = if ($Settings['Voice']) { [string]$Settings['Voice'] } else { 'en-US-JennyNeural' }
    $format = if ($Settings['Format']) { ([string]$Settings['Format']).ToLowerInvariant() } else { 'mp3' }
    $outputFormat = if ($script:AzureFormats.Contains($format)) { $script:AzureFormats[$format] } else { $format }
    $rate = if ($Settings['Rate']) { [double]$Settings['Rate'] } else { 1.0 }
    $pitch = if ($Settings['Pitch']) { [double]$Settings['Pitch'] } else { 0 }
    $style = if ($Settings['Style']) { [string]$Settings['Style'] } else { '' }

    $ssml = New-AzureSsml -Text $Text -Voice $voice -Rate $rate -Pitch $pitch -Style $style -IsSsml:([bool]$Settings['EnableSSML'])
    $headers = @{
        'Ocp-Apim-Subscription-Key' = [string]$Settings['ApiKey']
        'X-Microsoft-OutputFormat'  = $outputFormat
        'User-Agent'                = 'TextToSpeech-Generator'
    }
    $response = Invoke-TTSHttpRequest -Provider 'Azure' -Method POST -Uri "https://$region.tts.speech.microsoft.com/cognitiveservices/v1" `
        -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes($ssml)) -ContentType 'application/ssml+xml'
    return , ([byte[]]$response.Bytes)
}

function Get-AzureVoiceList {
    param([Parameter(Mandatory = $true)][hashtable]$Settings)
    $region = Get-AzureRegion -Settings $Settings
    if ($script:AzureVoiceCache.ContainsKey($region)) { return $script:AzureVoiceCache[$region] }
    $response = Invoke-TTSHttpRequest -Provider 'Azure' -Uri "https://$region.tts.speech.microsoft.com/cognitiveservices/voices/list" `
        -Headers @{ 'Ocp-Apim-Subscription-Key' = [string]$Settings['ApiKey'] } -MaxRetries 1 -TimeoutSec 20
    $voices = @($response.Json | ForEach-Object { $_.ShortName } | Where-Object { $_ } | Sort-Object)
    $script:AzureVoiceCache[$region] = $voices
    return $voices
}

class AzureTTSProvider : TTSProvider {
    AzureTTSProvider() { $this.Init(@{}) }
    AzureTTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'Azure'
        $this.DisplayName = 'Microsoft Azure'
        $this.Description = 'Microsoft Azure AI Speech neural voices'
        $this.MaxTextLength = 3000
        $this.SupportedFormats = @('mp3', 'wav', 'ogg')
        $this.SupportsSSML = $true
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'ApiKey'; Control = 'ApiKeyBox'; Label = 'API key'; Required = $true; Secret = $true }
            @{ Key = 'Region'; Control = 'RegionCombo'; Label = 'Region'; Required = $true; Options = $script:AzureRegions; Default = 'uksouth' }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = $script:AzureDefaultVoices; Default = 'en-GB-SoniaNeural' }
            @{ Key = 'Format'; Control = 'FormatCombo'; Label = 'Format'; Options = @($script:AzureFormats.Keys); Default = 'mp3' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Rate'; Control = 'RateSlider'; Default = 1.0 }
            @{ Key = 'Pitch'; Control = 'PitchSlider'; Default = 0 }
            @{ Key = 'Style'; Control = 'StyleCombo'; Options = $script:AzureStyles; Default = 'general' }
        )
    }

    [hashtable] ValidateConfiguration([hashtable]$config) {
        if ($null -eq $config) { $config = @{} }
        $errors = @()
        if ([string]::IsNullOrWhiteSpace([string]$config['ApiKey'])) { $errors += 'API key is required' }
        $region = Get-AzureRegion -Settings $config
        if (-not $region) { $errors += 'Region is required' }
        elseif ($region -notmatch '^[a-z0-9]+$') { $errors += "Region '$region' is not a valid Azure region name" }
        return @{ IsValid = ($errors.Count -eq 0); Errors = $errors }
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            $region = Get-AzureRegion -Settings $config
            [void](Invoke-TTSHttpRequest -Provider 'Azure' -Uri "https://$region.tts.speech.microsoft.com/cognitiveservices/voices/list" `
                    -Headers @{ 'Ocp-Apim-Subscription-Key' = [string]$config['ApiKey'] } -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'Azure' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $voices = $script:AzureDefaultVoices
        if ($this.ValidateConfiguration($this.Configuration).IsValid) {
            try { $voices = Get-AzureVoiceList -Settings $this.Configuration } catch {
                Write-TTSProviderLog -Provider 'Azure' -Level 'WARNING' -Message "Could not load voice list, using defaults: $($_.Exception.Message)"
            }
        }
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'en-GB-SoniaNeural' }
        return @{
            Voices           = @($voices)
            Formats          = @($script:AzureFormats.Keys)
            Defaults         = @{ Voices = $defaultVoice; Formats = 'mp3' }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-AzureSynthesis -Text $text -Settings $settings
    }
}

function New-AzureTTSProviderInstance {
    param([hashtable]$Config = @{})
    return [AzureTTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'Azure'
        DisplayName = 'Microsoft Azure'
        Description = 'Microsoft Azure AI Speech neural voices'
    }
}

Export-ModuleMember -Function 'New-AzureTTSProviderInstance', 'Get-TTSProviderInfo', 'New-AzureSsml', 'Get-AzureVoiceLocale', 'Invoke-AzureSynthesis'
