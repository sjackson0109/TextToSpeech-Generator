using module ..\Modules\TTSProviderBase.psm1
# Murf AI text-to-speech provider
# API: https://murf.ai/api/docs/api-reference/text-to-speech/generate

$script:MurfDefaultVoices = @(
    'en-UK-hazel', 'en-UK-ruby', 'en-UK-theo', 'en-UK-mason', 'en-US-natalie', 'en-US-terrell',
    'en-US-ken', 'en-US-julia', 'en-AU-kylie', 'fr-FR-adelie', 'de-DE-matthias', 'es-ES-elvira'
)
$script:MurfLanguages = @('en-UK', 'en-US', 'en-AU', 'en-IN', 'fr-FR', 'de-DE', 'es-ES', 'it-IT', 'nl-NL', 'pt-BR')
$script:MurfFormats = @('mp3', 'wav', 'flac', 'ogg')
$script:MurfStyles = @('Conversational', 'Promo', 'Narration', 'Newscast', 'Calm', 'Sad', 'Angry', 'Inspirational')
$script:MurfVoiceCache = $null

function Get-MurfLocale {
    param([Parameter(Mandatory = $true)][string]$Voice)
    if ($Voice -match '^([a-z]{2}-[A-Z]{2})-') { return $Matches[1] }
    return $null
}

function New-MurfSpeechRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $voice = if ($Settings['Voice']) { [string]$Settings['Voice'] } else { 'en-UK-hazel' }
    $format = if ($Settings['Format']) { ([string]$Settings['Format']).ToLowerInvariant() } else { 'mp3' }
    if ($script:MurfFormats -notcontains $format) { $format = 'mp3' }

    $body = [ordered]@{ voiceId = $voice; text = $Text; format = $format.ToUpperInvariant() }
    $locale = if ($Settings['Language']) { [string]$Settings['Language'] } else { Get-MurfLocale -Voice $voice }
    if ($locale) { $body.locale = $locale }
    if ($Settings['Rate']) {
        # The dialog uses a 0.5-2.0 multiplier; Murf expects an integer offset from -50 to 50
        $rate = [double]$Settings['Rate']
        $offset = if ($rate -le 2.0 -and $rate -ge 0.5) { [int][math]::Round(($rate - 1.0) * 50) } else { [int]$rate }
        if ($offset -ne 0) { $body.rate = [math]::Max(-50, [math]::Min(50, $offset)) }
    }
    if ($Settings['Pitch']) { $body.pitch = [math]::Max(-50, [math]::Min(50, [int][math]::Round([double]$Settings['Pitch']))) }
    if ($Settings['Style']) { $body.style = [string]$Settings['Style'] }
    return $body | ConvertTo-Json -Compress
}

function Invoke-MurfAISynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $headers = @{ 'api-key' = [string]$Settings['ApiKey']; 'Accept' = 'application/json' }
    $body = New-MurfSpeechRequest -Text $Text -Settings $Settings
    $response = Invoke-TTSHttpRequest -Provider 'MurfAI' -Method POST -Uri 'https://api.murf.ai/v1/speech/generate' `
        -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8'
    $result = $response.Json
    if (-not $result) { throw 'Murf AI returned an unexpected response' }
    if ($result.encodedAudio) { return , ([System.Convert]::FromBase64String($result.encodedAudio)) }
    if ($result.audioFile) {
        $download = Invoke-TTSHttpRequest -Provider 'MurfAI' -Uri $result.audioFile -TimeoutSec 120
        return , ([byte[]]$download.Bytes)
    }
    throw 'Murf AI response contained no audio'
}

function Get-MurfAIVoiceList {
    param([Parameter(Mandatory = $true)][hashtable]$Settings)
    if ($script:MurfVoiceCache) { return $script:MurfVoiceCache }
    $response = Invoke-TTSHttpRequest -Provider 'MurfAI' -Uri 'https://api.murf.ai/v1/speech/voices' `
        -Headers @{ 'api-key' = [string]$Settings['ApiKey'] } -MaxRetries 1 -TimeoutSec 20
    $script:MurfVoiceCache = @($response.Json | ForEach-Object { $_.voiceId } | Where-Object { $_ } | Sort-Object)
    return $script:MurfVoiceCache
}

class MurfAITTSProvider : TTSProvider {
    MurfAITTSProvider() { $this.Init(@{}) }
    MurfAITTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'MurfAI'
        $this.DisplayName = 'Murf AI'
        $this.Description = 'Murf AI studio-quality voices'
        $this.MaxTextLength = 3000
        $this.SupportedFormats = $script:MurfFormats
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'ApiKey'; Control = 'ApiKeyBox'; Label = 'API key'; Required = $true; Secret = $true }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = $script:MurfDefaultVoices; Default = 'en-UK-hazel' }
            @{ Key = 'Language'; Control = 'LanguageCombo'; Label = 'Language'; Options = $script:MurfLanguages; Default = 'en-UK' }
            @{ Key = 'Format'; Control = 'FormatCombo'; Label = 'Format'; Options = $script:MurfFormats; Default = 'mp3' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Rate'; Control = 'RateSlider'; Default = 1.0 }
            @{ Key = 'Pitch'; Control = 'PitchSlider'; Default = 0 }
            @{ Key = 'Style'; Control = 'StyleCombo'; Options = $script:MurfStyles; Default = 'Conversational' }
        )
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            [void](Invoke-TTSHttpRequest -Provider 'MurfAI' -Uri 'https://api.murf.ai/v1/speech/voices' `
                    -Headers @{ 'api-key' = [string]$config['ApiKey'] } -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'MurfAI' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $voices = $script:MurfDefaultVoices
        if ($this.ValidateConfiguration($this.Configuration).IsValid) {
            try { $voices = Get-MurfAIVoiceList -Settings $this.Configuration } catch {
                Write-TTSProviderLog -Provider 'MurfAI' -Level 'WARNING' -Message "Could not load voice list, using defaults: $($_.Exception.Message)"
            }
        }
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'en-UK-hazel' }
        return @{
            Voices           = @($voices)
            Formats          = $script:MurfFormats
            Defaults         = @{ Voices = $defaultVoice; Formats = 'mp3' }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-MurfAISynthesis -Text $text -Settings $settings
    }
}

function New-MurfAITTSProviderInstance {
    param([hashtable]$Config = @{})
    return [MurfAITTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'MurfAI'
        DisplayName = 'Murf AI'
        Description = 'Murf AI studio-quality voices'
    }
}

Export-ModuleMember -Function 'New-MurfAITTSProviderInstance', 'Get-TTSProviderInfo', 'New-MurfSpeechRequest', 'Invoke-MurfAISynthesis'
