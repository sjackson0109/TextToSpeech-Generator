using module ..\Modules\TTSProviderBase.psm1
# Telnyx text-to-speech provider
# API: https://developers.telnyx.com/api-reference/text-to-speech-commands/generate-speech-from-text

$script:TelnyxModels = @('NaturalHD', 'Natural', 'KokoroTTS')
$script:TelnyxDefaultVoices = @(
    'Telnyx.NaturalHD.astra', 'Telnyx.NaturalHD.luna', 'Telnyx.NaturalHD.orion', 'Telnyx.NaturalHD.atlas',
    'Telnyx.Natural.abbie', 'Telnyx.Natural.brian', 'Telnyx.Natural.claire', 'Telnyx.Natural.david',
    'Telnyx.KokoroTTS.af_sarah', 'Telnyx.KokoroTTS.am_michael'
)
$script:TelnyxSampleRates = @('24000', '22050', '16000', '8000')

function Resolve-TelnyxVoice {
    <#
    .SYNOPSIS
    Returns the full voice identifier (provider.model.voice). A bare voice name is combined with Model.
    #>
    param([hashtable]$Settings = @{})
    $voice = if ($Settings['Voice']) { [string]$Settings['Voice'] } else { 'Telnyx.NaturalHD.astra' }
    if ($voice -notmatch '\.') {
        $model = if ($Settings['Model']) { [string]$Settings['Model'] } else { 'NaturalHD' }
        $voice = "Telnyx.$model.$voice"
    }
    return $voice
}

function New-TelnyxSpeechRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $telnyx = [ordered]@{}
    if ($Settings['Rate']) { $telnyx.voice_speed = [math]::Min(2.0, [math]::Max(0.5, [double]$Settings['Rate'])) }
    if ($Settings['SampleRate']) { $telnyx.sampling_rate = [int]$Settings['SampleRate'] }
    $body = [ordered]@{ voice = (Resolve-TelnyxVoice -Settings $Settings); text = $Text; output_type = 'binary_output' }
    if ($telnyx.Count -gt 0) { $body.telnyx = $telnyx }
    return $body | ConvertTo-Json -Depth 4 -Compress
}

function Invoke-TelnyxSynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $body = New-TelnyxSpeechRequest -Text $Text -Settings $Settings
    $response = Invoke-TTSHttpRequest -Provider 'Telnyx' -Method POST -Uri 'https://api.telnyx.com/v2/text-to-speech' `
        -Headers @{ 'Authorization' = "Bearer $([string]$Settings['ApiKey'])" } -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8'
    if ($response.ContentType -match 'json') {
        if ($response.Json -and $response.Json.base64_audio) { return , ([System.Convert]::FromBase64String($response.Json.base64_audio)) }
        throw "Telnyx returned JSON instead of audio: $($response.Text)"
    }
    return , ([byte[]]$response.Bytes)
}

class TelnyxTTSProvider : TTSProvider {
    TelnyxTTSProvider() { $this.Init(@{}) }
    TelnyxTTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'Telnyx'
        $this.DisplayName = 'Telnyx'
        $this.Description = 'Telnyx NaturalHD, Natural and Kokoro voices'
        $this.MaxTextLength = 3000
        $this.SupportedFormats = @('mp3')
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'ApiKey'; Control = 'ApiKeyBox'; Label = 'API key'; Required = $true; Secret = $true }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = $script:TelnyxDefaultVoices; Default = 'Telnyx.NaturalHD.astra' }
            @{ Key = 'Model'; Control = 'ModelCombo'; Label = 'Model'; Options = $script:TelnyxModels; Default = 'NaturalHD' }
            @{ Key = 'SampleRate'; Control = 'SampleRateCombo'; Label = 'Sample rate'; Options = $script:TelnyxSampleRates; Default = '24000' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Rate'; Control = 'RateSlider'; Default = 1.0 }
            @{ Key = 'Model'; Control = 'ModelCombo'; Options = $script:TelnyxModels; Default = 'NaturalHD' }
            @{ Key = 'SampleRate'; Control = 'SampleRateCombo'; Options = $script:TelnyxSampleRates; Default = '24000' }
        )
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            # Cheap authenticated call: list one phone number record
            [void](Invoke-TTSHttpRequest -Provider 'Telnyx' -Uri 'https://api.telnyx.com/v2/phone_numbers?page[size]=1' `
                    -Headers @{ 'Authorization' = "Bearer $([string]$config['ApiKey'])" } -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'Telnyx' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'Telnyx.NaturalHD.astra' }
        return @{
            Voices           = $script:TelnyxDefaultVoices
            Defaults         = @{ Voices = $defaultVoice }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-TelnyxSynthesis -Text $text -Settings $settings
    }
}

function New-TelnyxTTSProviderInstance {
    param([hashtable]$Config = @{})
    return [TelnyxTTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'Telnyx'
        DisplayName = 'Telnyx'
        Description = 'Telnyx NaturalHD, Natural and Kokoro voices'
    }
}

Export-ModuleMember -Function 'New-TelnyxTTSProviderInstance', 'Get-TTSProviderInfo', 'New-TelnyxSpeechRequest', 'Invoke-TelnyxSynthesis', 'Resolve-TelnyxVoice'
