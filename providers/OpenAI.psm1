using module ..\Modules\TTSProviderBase.psm1
# OpenAI text-to-speech provider
# API: https://platform.openai.com/docs/api-reference/audio/createSpeech

$script:OpenAIVoices = @('alloy', 'ash', 'ballad', 'coral', 'echo', 'fable', 'nova', 'onyx', 'sage', 'shimmer', 'verse')
$script:OpenAIModels = @('gpt-4o-mini-tts', 'tts-1', 'tts-1-hd')
$script:OpenAIFormats = @('mp3', 'wav', 'opus', 'aac', 'flac')

# Speaking-style presets; only gpt-4o-mini-tts honours instructions
$script:OpenAIStyles = [ordered]@{
    'Default'      = ''
    'Friendly'     = 'Speak in a warm, friendly and upbeat tone.'
    'Professional' = 'Speak in a clear, calm and professional tone, like a customer service line.'
    'Calm'         = 'Speak slowly and calmly in a soothing tone.'
    'Energetic'    = 'Speak with energy and enthusiasm.'
}

function New-OpenAISpeechRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $model = if ($Settings['Model']) { [string]$Settings['Model'] } else { 'gpt-4o-mini-tts' }
    $voice = if ($Settings['Voice']) { ([string]$Settings['Voice']).ToLowerInvariant() } else { 'alloy' }
    $format = if ($Settings['Format']) { ([string]$Settings['Format']).ToLowerInvariant() } else { 'mp3' }
    if ($script:OpenAIFormats -notcontains $format) { $format = 'mp3' }

    $body = [ordered]@{ model = $model; input = $Text; voice = $voice; response_format = $format }
    $speed = if ($Settings['Speed']) { [double]$Settings['Speed'] } elseif ($Settings['Rate']) { [double]$Settings['Rate'] } else { 1.0 }
    if ([math]::Abs($speed - 1.0) -gt 0.001) { $body.speed = [math]::Min(4.0, [math]::Max(0.25, $speed)) }

    $instructions = [string]$Settings['Instructions']
    if (-not $instructions -and $Settings['Style'] -and $script:OpenAIStyles.Contains([string]$Settings['Style'])) {
        $instructions = $script:OpenAIStyles[[string]$Settings['Style']]
    }
    if ($instructions -and $model -notmatch '^tts-1') { $body.instructions = $instructions }
    return $body | ConvertTo-Json -Compress
}

function Invoke-OpenAISynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $body = New-OpenAISpeechRequest -Text $Text -Settings $Settings
    $response = Invoke-TTSHttpRequest -Provider 'OpenAI' -Method POST -Uri 'https://api.openai.com/v1/audio/speech' `
        -Headers @{ 'Authorization' = "Bearer $([string]$Settings['ApiKey'])" } -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8'
    return , ([byte[]]$response.Bytes)
}

class OpenAITTSProvider : TTSProvider {
    OpenAITTSProvider() { $this.Init(@{}) }
    OpenAITTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'OpenAI'
        $this.DisplayName = 'OpenAI'
        $this.Description = 'OpenAI speech models (gpt-4o-mini-tts, tts-1, tts-1-hd)'
        $this.MaxTextLength = 4096
        $this.SupportedFormats = $script:OpenAIFormats
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'ApiKey'; Control = 'ApiKeyBox'; Label = 'API key'; Required = $true; Secret = $true }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = $script:OpenAIVoices; Default = 'alloy' }
            @{ Key = 'Model'; Control = 'ModelCombo'; Label = 'Model'; Options = $script:OpenAIModels; Default = 'gpt-4o-mini-tts' }
            @{ Key = 'Format'; Control = 'FormatCombo'; Label = 'Format'; Options = $script:OpenAIFormats; Default = 'mp3' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Speed'; Control = 'SpeedSlider'; Default = 1.0 }
            @{ Key = 'Model'; Control = 'ModelComboBox'; Options = $script:OpenAIModels; Default = 'gpt-4o-mini-tts' }
            @{ Key = 'Style'; Control = 'StyleComboBox'; Options = @($script:OpenAIStyles.Keys); Default = 'Default' }
        )
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            [void](Invoke-TTSHttpRequest -Provider 'OpenAI' -Uri 'https://api.openai.com/v1/models' `
                    -Headers @{ 'Authorization' = "Bearer $([string]$config['ApiKey'])" } -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'OpenAI' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'alloy' }
        return @{
            Voices           = $script:OpenAIVoices
            Models           = $script:OpenAIModels
            Formats          = $script:OpenAIFormats
            Defaults         = @{ Voices = $defaultVoice; Models = 'gpt-4o-mini-tts'; Formats = 'mp3' }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-OpenAISynthesis -Text $text -Settings $settings
    }
}

function New-OpenAITTSProviderInstance {
    param([hashtable]$Config = @{})
    return [OpenAITTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'OpenAI'
        DisplayName = 'OpenAI'
        Description = 'OpenAI speech models (gpt-4o-mini-tts, tts-1, tts-1-hd)'
    }
}

Export-ModuleMember -Function 'New-OpenAITTSProviderInstance', 'Get-TTSProviderInfo', 'New-OpenAISpeechRequest', 'Invoke-OpenAISynthesis'
