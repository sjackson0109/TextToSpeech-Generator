using module ..\Modules\TTSProviderBase.psm1
# ElevenLabs text-to-speech provider
# API: https://elevenlabs.io/docs/api-reference/text-to-speech/convert

# Built-in premade voices (name -> voice id) used when the voice list cannot be fetched
$script:ElevenLabsPremadeVoices = [ordered]@{
    'Rachel' = '21m00Tcm4TlvDq8ikWAM'
    'Domi'   = 'AZnzlk1XvdvUeBnXmlld'
    'Bella'  = 'EXAVITQu4vr4xnSDxMaL'
    'Antoni' = 'ErXwobaYiN019PkySvjV'
    'Elli'   = 'MF3mGyEYCl7XYWbV9V6O'
    'Josh'   = 'TxGEqnHWrfWFTfGW9XjX'
    'Arnold' = 'VR6AewLTigWG4xSOukaG'
    'Adam'   = 'pNInz6obpgDQGcFmaJgB'
    'Sam'    = 'yoZ06aMxZJJ28mfd3POQ'
}
$script:ElevenLabsModels = @('eleven_multilingual_v2', 'eleven_turbo_v2_5', 'eleven_flash_v2_5', 'eleven_v3')
$script:ElevenLabsFormats = @('mp3_44100_128', 'mp3_44100_192', 'mp3_44100_64', 'mp3_22050_32')
$script:ElevenLabsStyles = @(
    @{ Label = 'None'; Value = '0' }
    @{ Label = 'Subtle'; Value = '0.3' }
    @{ Label = 'Expressive'; Value = '0.6' }
    @{ Label = 'Very expressive'; Value = '0.9' }
)
$script:ElevenLabsVoiceCache = $null

function Get-ElevenLabsVoiceMap {
    <#
    .SYNOPSIS
    Returns an ordered name -> voice id map for the account, falling back to the premade voices.
    #>
    param([hashtable]$Settings = @{})
    if ($script:ElevenLabsVoiceCache) { return $script:ElevenLabsVoiceCache }
    if ([string]::IsNullOrWhiteSpace([string]$Settings['ApiKey'])) { return $script:ElevenLabsPremadeVoices }
    try {
        $response = Invoke-TTSHttpRequest -Provider 'ElevenLabs' -Uri 'https://api.elevenlabs.io/v1/voices' `
            -Headers @{ 'xi-api-key' = [string]$Settings['ApiKey'] } -MaxRetries 1 -TimeoutSec 20
        $map = [ordered]@{}
        foreach ($voice in ($response.Json.voices | Sort-Object name)) { $map[[string]$voice.name] = [string]$voice.voice_id }
        if ($map.Count -gt 0) { $script:ElevenLabsVoiceCache = $map; return $map }
    } catch {
        Write-TTSProviderLog -Provider 'ElevenLabs' -Level 'WARNING' -Message "Could not load voice list, using premade voices: $($_.Exception.Message)"
    }
    return $script:ElevenLabsPremadeVoices
}

function Resolve-ElevenLabsVoiceId {
    <#
    .SYNOPSIS
    Accepts a voice id or a voice name and returns the voice id.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Voice,
        [hashtable]$Settings = @{}
    )
    if ($Voice -match '^[A-Za-z0-9]{20}$') { return $Voice }
    $map = Get-ElevenLabsVoiceMap -Settings $Settings
    foreach ($name in $map.Keys) {
        if ($name -eq $Voice) { return $map[$name] }
    }
    throw "ElevenLabs voice '$Voice' was not found for this account"
}

function New-ElevenLabsSpeechRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $model = if ($Settings['Model']) { [string]$Settings['Model'] } else { 'eleven_multilingual_v2' }
    $voiceSettings = [ordered]@{
        stability        = if ($null -ne $Settings['Stability'] -and "$($Settings['Stability'])" -ne '') { [double]$Settings['Stability'] } else { 0.5 }
        similarity_boost = if ($null -ne $Settings['SimilarityBoost'] -and "$($Settings['SimilarityBoost'])" -ne '') { [double]$Settings['SimilarityBoost'] } else { 0.75 }
    }
    if ($Settings['Style']) { $voiceSettings.style = [math]::Min(1.0, [math]::Max(0.0, [double]$Settings['Style'])) }
    return [ordered]@{ text = $Text; model_id = $model; voice_settings = $voiceSettings } | ConvertTo-Json -Depth 4 -Compress
}

function Invoke-ElevenLabsSynthesis {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][hashtable]$Settings
    )
    $voiceName = if ($Settings['Voice']) { [string]$Settings['Voice'] } else { 'Rachel' }
    $voiceId = Resolve-ElevenLabsVoiceId -Voice $voiceName -Settings $Settings
    $format = [string]$Settings['Format']
    if ($script:ElevenLabsFormats -notcontains $format) { $format = 'mp3_44100_128' }
    $body = New-ElevenLabsSpeechRequest -Text $Text -Settings $Settings
    $response = Invoke-TTSHttpRequest -Provider 'ElevenLabs' -Method POST -Uri "https://api.elevenlabs.io/v1/text-to-speech/$voiceId`?output_format=$format" `
        -Headers @{ 'xi-api-key' = [string]$Settings['ApiKey']; 'Accept' = 'audio/mpeg' } -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json; charset=utf-8'
    return , ([byte[]]$response.Bytes)
}

class ElevenLabsTTSProvider : TTSProvider {
    ElevenLabsTTSProvider() { $this.Init(@{}) }
    ElevenLabsTTSProvider([hashtable]$config) { $this.Init($config) }

    hidden [void] Init([hashtable]$config) {
        $this.Name = 'ElevenLabs'
        $this.DisplayName = 'ElevenLabs'
        $this.Description = 'ElevenLabs expressive and cloned voices'
        $this.MaxTextLength = 5000
        $this.SupportedFormats = @('mp3')
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }

    [object[]] GetConfigurationFields() {
        return @(
            @{ Key = 'ApiKey'; Control = 'ApiKeyBox'; Label = 'API key'; Required = $true; Secret = $true }
            @{ Key = 'Voice'; Control = 'VoiceCombo'; Label = 'Voice'; Options = @((Get-ElevenLabsVoiceMap -Settings $this.Configuration).Keys); Default = 'Rachel' }
            @{ Key = 'Model'; Control = 'ModelCombo'; Label = 'Model'; Options = $script:ElevenLabsModels; Default = 'eleven_multilingual_v2' }
            @{ Key = 'Format'; Control = 'FormatCombo'; Label = 'Format'; Options = $script:ElevenLabsFormats; Default = 'mp3_44100_128' }
        )
    }

    [object[]] GetAdvancedFields() {
        return @(
            @{ Key = 'Stability'; Control = 'StabilitySlider'; Default = 0.5 }
            @{ Key = 'SimilarityBoost'; Control = 'SimilaritySlider'; Default = 0.75 }
            @{ Key = 'Style'; Control = 'StyleCombo'; Options = $script:ElevenLabsStyles; Default = '0' }
        )
    }

    [bool] TestCredentials([hashtable]$config) {
        if (-not $this.ValidateConfiguration($config).IsValid) { return $false }
        try {
            [void](Invoke-TTSHttpRequest -Provider 'ElevenLabs' -Uri 'https://api.elevenlabs.io/v1/user' `
                    -Headers @{ 'xi-api-key' = [string]$config['ApiKey'] } -MaxRetries 0 -TimeoutSec 15)
            return $true
        } catch {
            Write-TTSProviderLog -Provider 'ElevenLabs' -Level 'WARNING' -Message "Credential test failed: $($_.Exception.Message)"
            return $false
        }
    }

    [hashtable] GetVoiceOptions() {
        $voices = @((Get-ElevenLabsVoiceMap -Settings $this.Configuration).Keys)
        $defaultVoice = if ($this.Configuration['Voice']) { $this.Configuration['Voice'] } else { 'Rachel' }
        return @{
            Voices           = $voices
            Models           = $script:ElevenLabsModels
            Defaults         = @{ Voices = $defaultVoice; Models = 'eleven_multilingual_v2' }
            SupportsAdvanced = $true
        }
    }

    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        return Invoke-ElevenLabsSynthesis -Text $text -Settings $settings
    }
}

function New-ElevenLabsTTSProviderInstance {
    param([hashtable]$Config = @{})
    return [ElevenLabsTTSProvider]::new($Config)
}

function Get-TTSProviderInfo {
    return [PSCustomObject]@{
        Name        = 'ElevenLabs'
        DisplayName = 'ElevenLabs'
        Description = 'ElevenLabs expressive and cloned voices'
    }
}

Export-ModuleMember -Function 'New-ElevenLabsTTSProviderInstance', 'Get-TTSProviderInfo', 'New-ElevenLabsSpeechRequest', 'Invoke-ElevenLabsSynthesis', 'Resolve-ElevenLabsVoiceId'
