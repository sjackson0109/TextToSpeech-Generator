# Exported provider-specific optimisation settings
$ProviderOptimisationSettings = @{
    MinPoolSize = 1
    MaxPoolSize = 5
    ConnectionTimeout = 30
}

# Ensure Logging module is loaded
if (-not (Get-Module -Name 'Logging')) {
    Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'modules\Logging.psm1')
}

Export-ModuleMember -Variable 'ProviderOptimisationSettings' -Function 'ShowAdvancedVoiceDialog','ShowConfigurationDialog','Test-OpenAICredentials','Get-OpenAIVoiceOptions','New-OpenAITTSProviderInstance','Show-OpenAIProviderSetup','Get-TTSProviderInfo'

# OpenAI TTS Provider Module
# Provides Text-to-Speech synthesis via OpenAI's Audio API

# Load required assemblies for GUI Dialogues
Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue

function Test-OpenAICredentials {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [hashtable]$Config
    )
    
    try {
        $maskedKey = if ($Config.ApiKey.Length -gt 4) { '****' + $Config.ApiKey.Substring($Config.ApiKey.Length-4) } else { '****' }
        Add-ApplicationLog -Module "OpenAI" -Message "Testing OpenAI API credentials... (length: $($Config.ApiKey.Length), masked: $maskedKey)" -Level "INFO"
        # Validate API key format (OpenAI keys typically start with 'sk-' and are 51 chars)
        if ([string]::IsNullOrWhiteSpace($Config.ApiKey) -or $Config.ApiKey -notmatch '^sk-[A-Za-z0-9]{48}$') {
            Add-ApplicationLog -Module "OpenAI" -Message "OpenAI API key validation failed: Invalid format (should start with 'sk-' and be 51 chars)" -Level "ERROR"
            return $false
        }
        # Async credential test
        $job = Start-Job -ScriptBlock {
            param($apiKey)
            try {
                $headers = @{ "Authorization" = "Bearer $apiKey"; "Content-Type" = "application/json" }
                $response = Invoke-RestMethod -Uri "https://api.openai.com/v1/models" -Method Get -Headers $headers -ErrorAction Stop -TimeoutSec 10
                return $true
            } catch {
                return $false
            }
        } -ArgumentList $Config.ApiKey
        $result = Receive-Job -Job $job -Wait
        Remove-Job -Job $job
        if ($result) {
            Add-ApplicationLog -Module "OpenAI" -Message "OpenAI API credentials validated successfully" -Level "INFO"
        } else {
            Add-ApplicationLog -Module "OpenAI" -Message "OpenAI API credential test failed" -Level "ERROR"
        }
        return $result
    } catch {
        Add-ApplicationLog -Module "OpenAI" -Message "OpenAI credential test error: $($_.Exception.Message)" -Level "ERROR"
        return $false
    }
}

function Get-OpenAIVoiceOptions {
    <#
    .SYNOPSIS
    Returns available voice options for OpenAI TTS provider with dynamic model retrieval
    
    .DESCRIPTION
    Fetches available TTS models from OpenAI API and provides lists of supported voices,
    formats, and speeds. Implements caching and fallback to prevent excessive API calls.
    
    .PARAMETER ApiKey
    Optional API key for live validation. If not provided, returns cached or default values.
    
    .PARAMETER UseCache
    Whether to use cached results if available. Default is $true.
    
    .OUTPUTS
    Hashtable containing Voices, Models, Formats, Languages, Speeds arrays with defaults
    #>
    
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$false)]
        [string]$ApiKey,
        
        [Parameter(Mandatory=$false)]
        [bool]$UseCache = $true
    )
    
    # Fallback/default configuration
    $defaultOptions = @{
        Voices = @(
            "alloy",
            "echo",
            "fable",
            "onyx",
            "nova",
            "shimmer"
        )
        DefaultVoice = "alloy"
        
        Models = @(
            "tts-1",
            "tts-1-hd"
        )
        DefaultModel = "tts-1-hd"
        
        Formats = @(
            "MP3",
            "OPUS",
            "AAC",
            "FLAC",
            "WAV",
            "PCM"
        )
        DefaultFormat = "MP3"
        
        Languages = @("Multi-language")
        DefaultLanguage = "Multi-language"
        
        Speeds = @(
            "0.25",
            "0.5",
            "0.75",
            "1.0",
            "1.25",
            "1.5",
            "2.0",
            "3.0",
            "4.0"
        )
        DefaultSpeed = "1.0"
        
        SupportsAdvanced = $true
        CacheTimestamp = [datetime]::MinValue
        CacheExpiryMinutes = 30
    }
    
    # If no API key provided, return defaults
    if (-not $ApiKey) {
        Add-ApplicationLog -Module "OpenAI" -Message "No API key provided, returning default voice options" -Level "DEBUG"
        return $defaultOptions
    }
    
    # Try to fetch live model and voice data from OpenAI API asynchronously
    $job = Start-Job -ScriptBlock {
        param($apiKey)
        try {
            $headers = @{ "Authorization" = "Bearer $apiKey"; "Content-Type" = "application/json" }
            $response = Invoke-RestMethod -Uri "https://api.openai.com/v1/models" -Method Get -Headers $headers -TimeoutSec 10
            $ttsModels = $response.data | Where-Object { $_.id -like "tts-*" } | Select-Object -ExpandProperty id | Sort-Object
            $voices = @("alloy","echo","fable","onyx","nova","shimmer")
            $result = @{
                Models = $ttsModels
                Voices = $voices
                DefaultVoice = "alloy"
                DefaultModel = "tts-1-hd"
                Formats = @("MP3","OPUS","AAC","FLAC","WAV","PCM")
                DefaultFormat = "MP3"
                Languages = @("Multi-language")
                DefaultLanguage = "Multi-language"
                Speeds = @("0.25","0.5","0.75","1.0","1.25","1.5","2.0","3.0","4.0")
                DefaultSpeed = "1.0"
                SupportsAdvanced = $true
                CacheTimestamp = [datetime]::Now
                CacheExpiryMinutes = 30
            }
            return $result
        } catch {
            return $defaultOptions
        }
    } -ArgumentList $ApiKey
    $result = Receive-Job -Job $job -Wait
    Remove-Job -Job $job
    return $result
}

# Provider Class Definition
class OpenAITTSProvider {
    [string]$ApiKey
    [string]$Voice
    [string]$Model
    [string]$Format
    [double]$Speed
    [hashtable]$Capabilities
    [hashtable]$Configuration
    [hashtable]$CachedVoiceOptions
    [datetime]$CacheTimestamp
    [int]$CacheExpiryMinutes = 30
    
    OpenAITTSProvider() {
        $this.Configuration = @{}
        $this.CachedVoiceOptions = $null
        $this.CacheTimestamp = [datetime]::MinValue
        $this.Capabilities = @{
            Name = "OpenAI"
            MaxTextLength = 4096
            SupportedFormats = @("MP3", "OPUS", "AAC", "FLAC", "WAV", "PCM")
            SupportsSSML = $false
            SupportsNeuralVoices = $true
            StreamingEnabled = $true
            SampleRates = @(24000, 44100, 48000)
        }
    }
    
    [hashtable] GetVoiceOptions([bool]$ForceRefresh) {
        # Check if cache is valid
        $cacheValid = $false
        if ($this.CachedVoiceOptions -and -not $ForceRefresh) {
            $cacheAge = ([datetime]::Now - $this.CacheTimestamp).TotalMinutes
            if ($cacheAge -lt $this.CacheExpiryMinutes) {
                $cacheValid = $true
                Add-ApplicationLog -Module "OpenAI" -Message "Using cached voice options (age: $([math]::Round($cacheAge, 1)) minutes)" -Level "DEBUG"
            }
        }
        
        if ($cacheValid) {
            return $this.CachedVoiceOptions
        }
        
        # Fetch fresh data
        Add-ApplicationLog -Module "OpenAI" -Message "Fetching fresh voice options from API" -Level "INFO"
        $voiceOptions = Get-OpenAIVoiceOptions -ApiKey $this.ApiKey -UseCache $false
        
        # Cache the result
        $this.CachedVoiceOptions = $voiceOptions
        $this.CacheTimestamp = [datetime]::Now
        
        return $voiceOptions
    }
    
    [PSCustomObject] ProcessTTS([string]$Text, [string]$OutputPath, [hashtable]$Options) {
        $job = Start-Job -ScriptBlock {
            param($Text, $OutputPath, $Options, $ApiKey, $Voice, $Model, $Format, $Speed)
            try {
                $selectedVoice = if ($Voice) { $Voice } else { "alloy" }
                $selectedModel = if ($Model) { $Model } else { "tts-1-hd" }
                $selectedFormat = if ($Format) { $Format.ToLower() } else { "mp3" }
                $selectedSpeed = if ($Speed -gt 0) { $Speed } else { 1.0 }
                $headers = @{ "Authorization" = "Bearer $ApiKey"; "Content-Type" = "application/json" }
                $body = @{
                    model = $selectedModel
                    input = $Text
                    voice = $selectedVoice
                    response_format = $selectedFormat
                    speed = $selectedSpeed
                } | ConvertTo-Json
                $response = Invoke-RestMethod -Uri "https://api.openai.com/v1/audio/speech" -Method Post -Headers $headers -Body $body -OutFile $OutputPath -ErrorAction Stop
                return [PSCustomObject]@{
                    Success = $true
                    OutputPath = $OutputPath
                    Provider = "OpenAI"
                    Voice = $selectedVoice
                    Model = $selectedModel
                    CharacterCount = $Text.Length
                    Duration = 0
                    Message = "OpenAI TTS processing completed successfully"
                }
            } catch {
                return [PSCustomObject]@{
                    Success = $false
                    Error = $_.Exception.Message
                    Provider = "OpenAI"
                }
            }
        } -ArgumentList $Text, $OutputPath, $Options, $this.ApiKey, $this.Voice, $this.Model, $this.Format, $this.Speed
        $result = Receive-Job -Job $job -Wait
        Remove-Job -Job $job
        return $result
    }
    
    [bool] ValidateConfiguration() {
        if ([string]::IsNullOrWhiteSpace($this.ApiKey)) {
            Add-ApplicationLog -Module "OpenAI" -Message "OpenAI configuration invalid: API Key is required" -Level "ERROR"
            return $false
        }
        # OpenAI API keys typically start with 'sk-' and are 51 chars
        if ($this.ApiKey -notmatch '^sk-[A-Za-z0-9]{48}$') {
            Add-ApplicationLog -Module "OpenAI" -Message "OpenAI configuration invalid: API Key format incorrect (should start with 'sk-' and be 51 chars)" -Level "ERROR"
            return $false
        }
        return $true
    }
    
    [array] GetAvailableVoices() {
        $options = Get-OpenAIVoiceOptions
        return $options.Voices
    }
    
    [hashtable] ShowConfigurationDialog([hashtable]$CurrentConfig) {
        $xamlPath = Join-Path $PSScriptRoot '..\XAML\OpenAIConfigDialog.xaml'
        $xamlContent = Get-Content $xamlPath -Raw
        
        try {
            $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
            $xamlReaderType = 'Windows.Markup.XamlReader' -as [type]
            $window = $xamlReaderType::Load($reader)
            $reader.Close()
            
            # Get controls
            $apiKeyBox = $window.FindName("ApiKeyBox")
            $testBtn = $window.FindName("TestConnectionBtn")
            $testStatus = $window.FindName("TestStatus")
            $saveBtn = $window.FindName("SaveButton")
            $cancelBtn = $window.FindName("CancelButton")
            
            # Load existing configuration
            if ($null -eq $CurrentConfig) {
                Add-ApplicationLog -Module "OpenAI" -Message "ShowConfigurationDialog - CurrentConfig is null" -Level "INFO"
            } elseif ($CurrentConfig -is [hashtable]) {
                Add-ApplicationLog -Module "OpenAI" -Message "ShowConfigurationDialog - CurrentConfig is hashtable with $($CurrentConfig.Count) keys: $($CurrentConfig.Keys -join ', ')" -Level "INFO"
                if ($CurrentConfig.ApiKey -and -not [string]::IsNullOrWhiteSpace($CurrentConfig.ApiKey)) {
                    $apiKeyBox.Password = $CurrentConfig.ApiKey
                    Add-ApplicationLog -Module "OpenAI" -Message "Loaded API key into Dialogue (length: $($CurrentConfig.ApiKey.Length))" -Level "INFO"
                } else {
                    Add-ApplicationLog -Module "OpenAI" -Message "CurrentConfig does not have ApiKey or it's empty" -Level "INFO"
                }
            } else {
                Add-ApplicationLog -Module "OpenAI" -Message "ShowConfigurationDialog - CurrentConfig is type: $($CurrentConfig.GetType().FullName)" -Level "INFO"
            }
            
            # Test Connection button
            $testBtn.Add_Click({
                $testStatus.Text = "Testing..."
                $testStatus.Foreground = "#FFFFFF00"
                
                $apiKey = $apiKeyBox.Password
                
                Add-ApplicationLog -Module "OpenAI" -Message "Test Connection clicked - APIKey length: $($apiKey.Length)" -Level "INFO"
                
                if ([string]::IsNullOrWhiteSpace($apiKey)) {
                    $testStatus.Text = "Error - Enter API Key"
                    $testStatus.Foreground = "#FFFF0000"
                    return
                }
                
                $testResult = Test-OpenAICredentials -Config @{ ApiKey = $apiKey }
                Add-ApplicationLog -Module "OpenAI" -Message "Test result: $testResult" -Level "INFO"
                
                if ($testResult) {
                    $testStatus.Text = "✓ Credentials Valid!"
                    $testStatus.Foreground = "#FF28A745"
                } else {
                    $testStatus.Text = "❌ Invalid Credentials"
                    $testStatus.Foreground = "#FFFF0000"
                }
            })
            
            # Save button
            $saveBtn.Add_Click({
                $apiKey = $apiKeyBox.Password
                if ([string]::IsNullOrWhiteSpace($apiKey)) {
                    $msgBoxType = 'System.Windows.MessageBox' -as [type]
                    if ($msgBoxType) {
                        $msgBoxType::Show("Please enter an API Key", "Validation Error", 0, 48)
                    }
                    return
                }
                
                $window.Tag = @{
                    Success = $true
                    ApiKey = $apiKey
                }
                $window.DialogResult = $true
                $window.Close()
            }.GetNewClosure())
            
            # Cancel button
            $cancelBtn.Add_Click({
                $window.Tag = @{ Success = $false }
                $window.DialogResult = $false
                $window.Close()
            })
            
            # Show Dialogue
            $result = $window.ShowDialog()
            
            if ($window.Tag -and $window.Tag.Success) {
                return $window.Tag
            } else {
                return @{ Success = $false }
            }
            
        }
        catch {
            Add-ApplicationLog -Module "OpenAI" -Message "Error showing configuration Dialogue: $($_.Exception.Message)" -Level "ERROR"
            return @{ Success = $false; Error = $_.Exception.Message }
        }
    }
    
    [hashtable] ShowAdvancedVoiceDialog([hashtable]$CurrentConfig) {
        $xamlPath = Join-Path $PSScriptRoot '..\XAML\OpenAIAdvancedVoiceDialog.xaml'
        $xamlContent = Get-Content $xamlPath -Raw
        try {
            $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
            $xamlReaderType = 'Windows.Markup.XamlReader' -as [type]
            $window = $xamlReaderType::Load($reader)
            $reader.Close()

            # Get controls
            $speedSlider = $window.FindName("SpeedSlider")
            $speedValue = $window.FindName("SpeedValue")
            $modelComboBox = $window.FindName("ModelComboBox")
            $pitchSlider = $window.FindName("PitchSlider")
            $pitchValue = $window.FindName("PitchValue")
            $styleComboBox = $window.FindName("StyleComboBox")
            $saveButton = $window.FindName("SaveButton")
            $cancelButton = $window.FindName("CancelButton")

            # Populate Model dropdown
            $models = @("tts-1", "tts-1-hd")
            foreach ($model in $models) {
                $modelComboBox.Items.Add($model) | Out-Null
            }

            # Populate Style dropdown (if OpenAI supports styles, e.g., 'default', 'narration', 'conversational')
            $styles = @('default', 'narration', 'conversational')
            if ($styleComboBox) {
                foreach ($style in $styles) {
                    $styleComboBox.Items.Add($style) | Out-Null
                }
            }

            # Load current configuration
            if ($CurrentConfig) {
                if ($CurrentConfig.Speed) {
                    $speedSlider.Value = [double]$CurrentConfig.Speed
                }
                if ($CurrentConfig.Model) {
                    $modelComboBox.SelectedItem = $CurrentConfig.Model
                } else {
                    $modelComboBox.SelectedIndex = 1
                }
                if ($pitchSlider -and $CurrentConfig.Pitch) {
                    $pitchSlider.Value = [double]$CurrentConfig.Pitch
                } elseif ($pitchSlider) {
                    $pitchSlider.Value = 0.0
                }
                if ($styleComboBox -and $CurrentConfig.Style) {
                    $styleComboBox.SelectedItem = $CurrentConfig.Style
                } elseif ($styleComboBox) {
                    $styleComboBox.SelectedIndex = 0
                }
            } else {
                $speedSlider.Value = 1.0
                $modelComboBox.SelectedIndex = 1
                if ($pitchSlider) { $pitchSlider.Value = 0.0 }
                if ($styleComboBox) { $styleComboBox.SelectedIndex = 0 }
            }

            # Speed slider value change event
            $speedSlider.Add_ValueChanged({
                $speedValue.Text = "$($speedSlider.Value)x"
            }.GetNewClosure())

            # Pitch slider value change event
            if ($pitchSlider -and $pitchValue) {
                $pitchSlider.Add_ValueChanged({
                    $pitchValue.Text = "$($pitchSlider.Value)"
                }.GetNewClosure())
            }

            # Save button click
            $saveButton.Add_Click({
                $window.Tag = @{
                    Success = $true
                    Speed = [double]$speedSlider.Value
                    Model = $modelComboBox.SelectedItem
                    Pitch = if ($pitchSlider) { [double]$pitchSlider.Value } else { $null }
                    Style = if ($styleComboBox) { $styleComboBox.SelectedItem } else { $null }
                }
                $window.DialogResult = $true
                $window.Close()
            }.GetNewClosure())

            # Cancel button click
            $cancelButton.Add_Click({
                $window.Tag = @{ Success = $false }
                $window.DialogResult = $false
                $window.Close()
            }.GetNewClosure())

            # Show Dialogue
            $result = $window.ShowDialog()

            if ($window.Tag -and $window.Tag.Success) {
                Add-ApplicationLog -Module "OpenAI" -Message "Advanced voice options saved: Speed=$($window.Tag.Speed), Model=$($window.Tag.Model), Pitch=$($window.Tag.Pitch), Style=$($window.Tag.Style)" -Level "INFO"
                return $window.Tag
            } else {
                Add-ApplicationLog -Module "OpenAI" -Message "Advanced voice options Dialogue cancelled" -Level "DEBUG"
                return @{ Success = $false }
            }

        } catch {
            Add-ApplicationLog -Module "OpenAI" -Message "Error showing advanced voice Dialogue: $($_.Exception.Message)" -Level "ERROR"
            return @{ Success = $false; Error = $_.Exception.Message }
        }
    }
}

# Factory function to create provider instance
function New-OpenAITTSProviderInstance {
    [CmdletBinding()]
    param(
        [hashtable]$Configuration
    )
    
    $provider = [OpenAITTSProvider]::new()
    
    if ($Configuration) {
        if ($Configuration.ApiKey) { $provider.ApiKey = $Configuration.ApiKey }
        if ($Configuration.Voice) { $provider.Voice = $Configuration.Voice }
        if ($Configuration.Model) { $provider.Model = $Configuration.Model }
        if ($Configuration.Format) { $provider.Format = $Configuration.Format }
        if ($Configuration.Speed) { $provider.Speed = $Configuration.Speed }
    }
    
    return $provider
}

# Setup function for GUI integration
function Show-OpenAIProviderSetup {
    <#
    .SYNOPSIS
    Shows the OpenAI provider setup Dialogue for GUI configuration
    #>
    
    try {
        # Load current configuration
        $config = Get-Configuration
        $currentConfig = if ($config.ProviderConfigurations -and $config.ProviderConfigurations."OpenAI") {
            $config.ProviderConfigurations."OpenAI"
        } else {
            @{}
        }
        
        # Create and show configuration Dialogue
        $provider = [OpenAITTSProvider]::new()
        $provider.ShowConfigurationDialog($currentConfig)
        
        # Save updated configuration if Dialogue was accepted
        if ($provider.ApiKey) {
            if (-not $config.ProviderConfigurations) {
                $config.ProviderConfigurations = @{}
            }
            $config.ProviderConfigurations."OpenAI" = @{
                ApiKey = $provider.ApiKey
            }
            
            Save-Configuration -Config $config
            Add-ApplicationLog -Module "OpenAI" -Message "Configuration saved successfully" -Level "INFO"
        }
    }
    catch {
        Add-ApplicationLog -Module "OpenAI" -Message "Error in provider setup: $($_.Exception.Message)" -Level "ERROR"
        throw
    }
}

function Get-TTSProviderInfo {
    [PSCustomObject]@{
        Name        = 'OpenAI'
        DisplayName = 'OpenAI'
        Description = 'OpenAI text-to-speech service'
    }
}
Export-ModuleMember -Function Test-OpenAICredentials, Get-OpenAIVoiceOptions, New-OpenAITTSProviderInstance, Show-OpenAIProviderSetup, Get-TTSProviderInfo
