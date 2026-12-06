using module ..\Modules\TTSProviderBase.psm1
# Google Cloud Text-to-Speech provider
# API: https://cloud.google.com/text-to-speech/docs/reference/rest/v1/text/synthesize
# The API key is sent in the X-Goog-Api-Key header, never in the URL.

$script:GoogleFormats = [ordered]@{
    'mp3' = 'MP3'
    'wav' = 'LINEAR16'
    'ogg' = 'OGG_OPUS'
}

$script:GoogleDefaultVoices = @(
    'en-GB-Neural2-A', 'en-GB-Neural2-B', 'en-GB-Neural2-C', 'en-GB-Wavenet-A', 'en-GB-Wavenet-B',
    'en-US-Neural2-C', 'en-US-Neural2-D', 'en-US-Neural2-F', 'en-US-Wavenet-D', 'en-US-Wavenet-F',
    'en-AU-Neural2-A', 'fr-FR-Neural2-A', 'de-DE-Neural2-B', 'es-ES-Neural2-A'
)

$script:GoogleLanguages = @('en-GB', 'en-US', 'en-AU', 'en-IN', 'fr-FR', 'de-DE', 'es-ES', 'it-IT', 'nl-NL', 'pt-BR', 'ja-JP')
$script:GoogleVoiceCache = $null

function Get-GoogleVoiceLanguage {
    param([Parameter(Mandatory = $true)][string]$Voice)
    if ($Voice -match '^([a-z]{2,3}-[A-Z]{2})-') { return $Matches[1] }
    return 'en-US'
}

function New-GoogleSynthesisRequest {
    <#
    .SYNOPSIS
    Builds the JSON body for text:synthesize.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $voice = if ($Settings['Voice']) { [string]$Settings['Voice'] } else { 'en-GB-Neural2-A' }
    $language = if ($Settings['Language']) { [string]$Settings['Language'] } else { Get-GoogleVoiceLanguage -Voice $voice }
    $format = if ($Settings['Format']) { ([string]$Settings['Format']).ToLowerInvariant() } else { 'mp3' }
    $encoding = if ($script:GoogleFormats.Contains($format)) { $script:GoogleFormats[$format] } else { 'MP3' }

    $audioConfig = @{ audioEncoding = $encoding }
    if ($Settings['Rate']) { $audioConfig.speakingRate = [math]::Min(4.0, [math]::Max(0.25, [double]$Settings['Rate'])) }
    if ($Settings['Pitch']) { $audioConfig.pitch = [math]::Min(20.0, [math]::Max(-20.0, [double]$Settings['Pitch'])) }
    if ($Settings['Volume']) { $audioConfig.volumeGainDb = [math]::Min(16.0, [math]::Max(-96.0, [double]$Settings['Volume'])) }

    $inputBlock = if ([bool]$Settings['EnableSSML'] -and $Text.TrimStart().StartsWith('<speak')) { @{ ssml = $Text } } else { @{ text = $Text } }
    return @{
        input       = $inputBlock
        voice       = @{ languageCode = $language; name = $voice }
        audioConfig = $audioConfig
    } | ConvertTo-Json -Depth 5 -Compress
}

function Invoke-GoogleCloudSynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $body = New-GoogleSynthesisRequest -Text $Text -Settings $Settings
    $response = Invoke-TTSHttpRequest -Provider 'GoogleCloud' -Method POST -Uri 'https://texttospeech.googleapis.com/v1/text:synthesize' `
        -Headers @{ 'X-Goog-Api-Key' = [string]$Settings['ApiKey'] } -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8'
    if (-not $response.Json -or -not $response.Json.audioContent) { throw 'Google Cloud returned no audioContent' }
    return , ([System.Convert]::FromBase64String($response.Json.audioContent))
}

function Get-GoogleCloudVoiceList {
    param([Parameter(Mandatory = $true)][hashtable]$Settings)
    if ($script:GoogleVoiceCache) { return $script:GoogleVoiceCache }
    $response = Invoke-TTSHttpRequest -Provider 'GoogleCloud' -Uri 'https://texttospeech.googleapis.com/v1/voices' `
        -Headers @{ 'X-Goog-Api-Key' = [string]$Settings['ApiKey'] } -MaxRetries 1 -TimeoutSec 20
    $script:GoogleVoiceCache = @($response.Json.voices | ForEach-Object { $_.name } | Sort-Object)
    return $script:GoogleVoiceCache
}

class GoogleCloudTTSProvider : TTSProvider {
    GoogleCloudTTSProvider() { $this.Init(@{}) }
    GoogleCloudTTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'GoogleCloud'
        $this.DisplayName = 'Google Cloud'
        $this.Description = 'Google Cloud Text-to-Speech (Neural2, WaveNet, Standard)'
        $this.MaxTextLength = 4500   # API limit is 5,000 bytes of input
        $this.SupportedFormats = @('mp3', 'wav', 'ogg')
        $this.SupportsSSML = $true
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'ApiKey'; Control = 'ApiKeyBox'; Label = 'API key'; Required = $true; Secret = $true }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = $script:GoogleDefaultVoices; Default = 'en-GB-Neural2-A' }
            @{ Key = 'Language'; Control = 'LanguageCombo'; Label = 'Language'; Options = $script:GoogleLanguages; Default = 'en-GB' }
            @{ Key = 'Format'; Control = 'FormatCombo'; Label = 'Format'; Options = @($script:GoogleFormats.Keys); Default = 'mp3' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Rate'; Control = 'RateSlider'; Default = 1.0 }
            @{ Key = 'Pitch'; Control = 'PitchSlider'; Default = 0 }
            @{ Key = 'Volume'; Control = 'VolumeSlider'; Default = 0 }
        )
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            [void](Invoke-TTSHttpRequest -Provider 'GoogleCloud' -Uri 'https://texttospeech.googleapis.com/v1/voices?languageCode=en-GB' `
                    -Headers @{ 'X-Goog-Api-Key' = [string]$config['ApiKey'] } -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'GoogleCloud' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $voices = $script:GoogleDefaultVoices
        if ($this.ValidateConfiguration($this.Configuration).IsValid) {
            try { $voices = Get-GoogleCloudVoiceList -Settings $this.Configuration } catch {
                Write-TTSProviderLog -Provider 'GoogleCloud' -Level 'WARNING' -Message "Could not load voice list, using defaults: $($_.Exception.Message)"
            }
        }
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'en-GB-Neural2-A' }
        return @{
            Voices           = @($voices)
            Formats          = @($script:GoogleFormats.Keys)
            Defaults         = @{ Voices = $defaultVoice; Formats = 'mp3' }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-GoogleCloudSynthesis -Text $text -Settings $settings
    }
}

function New-GoogleCloudTTSProviderInstance {
    param([hashtable]$Config = @{})
    return [GoogleCloudTTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'GoogleCloud'
        DisplayName = 'Google Cloud'
        Description = 'Google Cloud Text-to-Speech (Neural2, WaveNet, Standard)'
    }
}

Export-ModuleMember -Function 'New-GoogleCloudTTSProviderInstance', 'Get-TTSProviderInfo', 'New-GoogleSynthesisRequest', 'Invoke-GoogleCloudSynthesis'
