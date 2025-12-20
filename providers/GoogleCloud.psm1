<#
SECURITY NOTE: Never log or expose API keys or secrets in logs or error messages. All sensitive data is handled securely and only stored in Windows Credential Manager.
#>

# Exported provider-specific optimisation settings
$ProviderOptimisationSettings = @{
	MinPoolSize = 1
	MaxPoolSize = 5
	ConnectionTimeout = 30
}
Export-ModuleMember -Variable 'ProviderOptimisationSettings'
if (-not (Get-Module -Name 'Logging')) {
	Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'modules\Logging.psm1')
}

# Load required assemblies for GUI Dialogues
Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue


function ApplyConfigurationToGUI {
	<#
	.SYNOPSIS
	Applies the current configuration to the Google Cloud GUI window.
	.DESCRIPTION
	Sets the API key, region, and endpoint fields in the Google Cloud provider configuration dialog.
	.PARAMETER Configuration
	The hashtable containing the current configuration values.
	.PARAMETER Window
	The WPF window object for the configuration dialog.
	.EXAMPLE
	ApplyConfigurationToGUI -Configuration $config -Window $window
	#>
    param(
        [Parameter(Mandatory=$true)][hashtable]$Configuration,
        [Parameter(Mandatory=$true)]$Window
    )
	if ($Window.GC_APIKey) { $Window.GC_APIKey.Password = $Configuration.APIKey }
	# ProjectID is not required for Google Cloud TTS
	if ($Window.GC_Region -and $Window.GC_Region.Items.Count -gt 0) {
		$Window.GC_Region.SelectedItem = $Configuration.Region
	}
	if ($Window.GC_Endpoint) { $Window.GC_Endpoint.Text = $Configuration.Endpoint }
}
Export-ModuleMember -Function ApplyConfigurationToGUI


function Test-GoogleCloudCredentials {
	<#
	.SYNOPSIS
	Tests Google Cloud API credentials for validity.
	.DESCRIPTION
	Validates the format of the API key and attempts a simple API call to Google Cloud TTS to verify credentials.
	.PARAMETER Config
	Configuration hashtable containing APIKey.
	.OUTPUTS
	Boolean indicating validity.
	.EXAMPLE
	Test-GoogleCloudCredentials -Config $config
	#>
	param(
        [hashtable]$Config
    )
	# Validate API Key format (should start with AIza and be 39 chars)
	if (-not $Config.APIKey -or $Config.APIKey -notmatch '^AIza[0-9A-Za-z\-_]{35}$') {
		Add-ApplicationLog -Message "GoogleCloud Validate-GoogleCloudCredentials: Invalid APIKey format" -Level "WARNING"
		return $false
	}
	$maskedKey = ('*' * ($Config.APIKey.Length - 4)) + $Config.APIKey.Substring($Config.APIKey.Length - 4)
    
    # Try to make a simple API call to validate credentials
    try {
		$endpoint = "https://texttospeech.googleapis.com/v1/voices?key=$($Config.APIKey)"
        $response = Invoke-RestMethod -Uri $endpoint -Method Get -TimeoutSec 10 -ErrorAction Stop
        
		if ($response.voices -and $response.voices.Count -gt 0) {
			Add-ApplicationLog -Message "GoogleCloud credentials validated successfully - $($response.voices.Count) voices available, APIKey: $maskedKey" -Level "INFO"
			return $true
		} else {
			Add-ApplicationLog -Message "GoogleCloud API responded but no voices found, APIKey: $maskedKey" -Level "WARNING"
			return $false
		}
    } catch {
        Add-ApplicationLog -Message "GoogleCloud credential validation failed: $($_.Exception.Message)" -Level "ERROR"
        return $false
    }
}
Export-ModuleMember -Function 'Test-GoogleCloudCredentials', 'Get-GoogleCloudVoiceOptions', 'Invoke-GoogleCloudTTS', 'ShowAdvancedVoiceDialog'


function Get-GoogleCloudVoiceOptions {
	<#
	.SYNOPSIS
	Returns voice configuration options for Google Cloud Text-to-Speech with dynamic voice retrieval.
	.DESCRIPTION
	Fetches available voices from Google Cloud TTS API and provides lists of supported languages, formats, and quality levels. Implements fallback to default values if API call fails.
	.PARAMETER APIKey
	Optional API key for live validation. If not provided, returns default values.
	.PARAMETER UseCache
	Whether to use cached results if available. Default is $true.
	.OUTPUTS
	Hashtable containing Voices, Languages, Formats, Quality arrays and Defaults hashtable.
	.EXAMPLE
	Get-GoogleCloudVoiceOptions -APIKey $key -UseCache $true
	#>
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$false)]
		[string]$APIKey,
		[Parameter(Mandatory=$false)]
		[bool]$UseCache = $true
	)

	if (-not $script:GoogleCloudVoiceCacheTTL) { $script:GoogleCloudVoiceCacheTTL = 600 }
	if (-not $script:GoogleCloudVoiceCacheTime) { $script:GoogleCloudVoiceCacheTime = (Get-Date).AddSeconds(-$script:GoogleCloudVoiceCacheTTL - 1) }

	$defaultOptions = @{
		Voices    = @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
		Languages = @('en-US', 'en-GB')
		Formats   = @('mp3', 'wav', 'ogg')
		Quality   = @('standard', 'wavenet')
		Defaults  = @{ Voice = 'en-US-Wavenet-D'; Language = 'en-US'; Format = 'mp3'; Quality = 'wavenet' }
	}

	# Use cache if available and valid
	if ($UseCache -and $script:GoogleCloudVoiceCache -and $script:GoogleCloudVoiceCacheTime) {
		$age = (Get-Date) - $script:GoogleCloudVoiceCacheTime
		if ($age.TotalSeconds -lt $script:GoogleCloudVoiceCacheTTL) {
			Add-ApplicationLog -Module "GoogleCloud" -Message "Returning cached voice options (age: $($age.TotalSeconds) seconds)" -Level "DEBUG"
			return $script:GoogleCloudVoiceCache
		}
	}

	# Try to fetch live voices from API
	if ($APIKey) {
		try {
			Add-ApplicationLog -Module "GoogleCloud" -Message "Fetching available voices from Google Cloud TTS API" -Level "INFO"
			$uri = "https://texttospeech.googleapis.com/v1/voices?key=$APIKey"
			$response = Invoke-RestMethod -Uri $uri -Method Get -TimeoutSec 10 -ErrorAction Stop
			if ($response.voices -and $response.voices.Count -gt 0) {
				$voiceNames = $response.voices | ForEach-Object { $_.name } | Sort-Object
				$languageCodes = $response.voices | ForEach-Object { $_.languageCodes } | Select-Object -Unique | Sort-Object
				$defaultOptions.Voices = @($voiceNames)
				if ($languageCodes.Count -gt 0) {
					$defaultOptions.Languages = @($languageCodes)
				}
				Add-ApplicationLog -Module "GoogleCloud" -Message "Successfully retrieved $($voiceNames.Count) voices from API" -Level "INFO"
				$script:GoogleCloudVoiceCache = $defaultOptions
				$script:GoogleCloudVoiceCacheTime = Get-Date
			} else {
				Add-ApplicationLog -Module "GoogleCloud" -Message "No voices found in API response, using defaults" -Level "WARNING"
			}
		} catch {
			Add-ApplicationLog -Module "GoogleCloud" -Message "Failed to fetch voices from API: $($_.Exception.Message). Using default values." -Level "WARNING"
		}
	}
	return $defaultOptions
}

class TTSProvider {
    [string] $Name
    [hashtable] $Capabilities
    [hashtable] $Configuration
    TTSProvider() {
        $this.Name = ''
        $this.Capabilities = @{}
        $this.Configuration = @{}
    }
	
	[hashtable] ProcessTTS([string]$text, [hashtable]$options) {
		return Invoke-GoogleCloudTTS @options
	}
    
	[array] GetAvailableVoices() {
		$apiKey = $this.Configuration["ApiKey"]
		$language = $this.Configuration["Language"]
		if (-not $apiKey) { $apiKey = $env:GOOGLE_CLOUD_API_KEY }
		if (-not $apiKey) {
			Add-ApplicationLog -Message "GoogleCloud GetAvailableVoices: No config or env var, returning demo voices" -Level "DEBUG"
			return @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
		}
		$endpoint = "https://texttospeech.googleapis.com/v1/voices?key=$apiKey"
		try {
			$response = Invoke-RestMethod -Uri $endpoint -Method Get -TimeoutSec 10
			if ($response.voices) {
				return $response.voices | Where-Object { $_.languageCodes -contains $language } | ForEach-Object { $_.name }
			} else {
				return @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
			}
		} catch {
			Add-ApplicationLog -Message "GoogleCloud GetAvailableVoices: Exception $($_.Exception.Message)" -Level "ERROR"
			return @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
		}
	}

	[bool] ValidateConfiguration([hashtable]$config) {
		$required = @("APIKey", "Voice")
		foreach ($key in $required) {
			if (-not $config.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($config[$key])) {
				return $false
			}
		}
		if ($config.APIKey -notmatch '^AIza[0-9A-Za-z\-_]{35}$') {
			return $false
		}
		return $true
	}

	[hashtable] GetCapabilities() {
		return @{ MaxTextLength = 2000; SupportedFormats = @('mp3', 'wav'); Premium = $false }
	}
}

class GoogleCloudTTSProvider : TTSProvider {
    [hashtable] GoogleCloudTTSProvider([hashtable]$config = $null) {
        if ($null -eq $config) { $config = @{} }
		$this.Name = "Google Cloud"
		$this.Configuration = $config
		$this.Capabilities = @{
            MaxTextLength = 5000
            SupportedFormats = @("mp3", "wav", "ogg")
            SupportsSSML = $true
            SupportsWaveNet = $true
            RateLimits = @{
                RequestsPerMinute = 300
                CharactersPerMonth = 4000000
            }
        }
    }
    [hashtable] ProcessTTS([string]$text, [hashtable]$options) {
        return Invoke-GoogleCloudTTS @options
    }
    [bool] ValidateConfiguration([hashtable]$config) {
        $required = @("APIKey", "Voice")
        foreach ($key in $required) {
            if (-not $config.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($config[$key])) {
                return $false
            }
        }
        if ($config.APIKey -notmatch '^AIza[0-9A-Za-z\-_]{35}$') {
            return $false
        }
        return $true
    }
	[array] GetAvailableVoices() {
		$apiKey = $this.Configuration["ApiKey"]
		$language = $this.Configuration["Language"]
		if (-not $apiKey) { $apiKey = $env:GOOGLE_CLOUD_API_KEY }
		if (-not $apiKey) {
			Add-ApplicationLog -Message "GoogleCloud GetAvailableVoices: No config or env var, returning demo voices" -Level "DEBUG"
			return @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
		}
		$endpoint = "https://texttospeech.googleapis.com/v1/voices?key=$apiKey"
		try {
			$response = Invoke-RestMethod -Uri $endpoint -Method Get -TimeoutSec 10
			if ($response.voices) {
				return $response.voices | Where-Object { $_.languageCodes -contains $language } | ForEach-Object { $_.name }
			} else {
				return @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
			}
		} catch {
			Add-ApplicationLog -Message "GoogleCloud GetAvailableVoices: Exception $($_.Exception.Message)" -Level "ERROR"
			return @('en-US-Wavenet-D', 'en-US-Wavenet-F', 'en-GB-Wavenet-B')
		}
	}
	[hashtable] ShowAdvancedVoiceDialog([hashtable]$CurrentConfig) {
		try {
			Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
			$xamlPath = Join-Path $PSScriptRoot '..\XAML\GoogleCloudAdvancedVoiceDialog.xaml'
			$xamlContent = Get-Content $xamlPath -Raw
			$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
			$xamlReaderType = 'Windows.Markup.XamlReader' -as [type]
			$window = $xamlReaderType::Load($reader)
			$reader.Close()
			$rateSlider = $window.FindName("RateSlider")
			$pitchSlider = $window.FindName("PitchSlider")
			$effectsBox = $window.FindName("EffectsProfileBox")
			$saveBtn = $window.FindName("SaveBtn")
			$cancelBtn = $window.FindName("CancelBtn")
			if ($CurrentConfig) {
				if ($CurrentConfig["Rate"]) { $rateSlider.Value = [double]$CurrentConfig["Rate"] }
				if ($CurrentConfig["Pitch"]) { $pitchSlider.Value = [double]$CurrentConfig["Pitch"] }
				if ($CurrentConfig["EffectsProfile"] -and $effectsBox.Items.Contains($CurrentConfig["EffectsProfile"])) { $effectsBox.SelectedItem = $CurrentConfig["EffectsProfile"] }
			}
			$window.Tag = $null
			$saveBtn.Add_Click({
				$window.Tag = @{
					Rate = [math]::Round($rateSlider.Value, 2)
					Pitch = [math]::Round($pitchSlider.Value, 2)
					EffectsProfile = $effectsBox.SelectedItem
					Success = $true
				}
				$window.DialogResult = $true
				$window.Close()
			}.GetNewClosure())
			$cancelBtn.Add_Click({
				$window.Tag = @{ Success = $false }
				$window.DialogResult = $false
				$window.Close()
			}.GetNewClosure())
			$window.ShowDialog() | Out-Null
			if ($window.Tag -and $window.Tag.Success) {
				return $window.Tag
			} else {
				return @{ Success = $false }
			}
		} catch {
			Add-ApplicationLog -Module "GoogleCloud" -Message ("ShowAdvancedVoiceDialog error: {0} {1}" -f $_.Exception.Message, $_.ScriptStackTrace) -Level "ERROR"
			return @{ Success = $false; Error = $_.Exception.Message }
		}
	}
}
function Invoke-GoogleCloudTTS {
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [Parameter(Mandatory=$true)][string]$APIKey,
        [Parameter(Mandatory=$true)][string]$Voice,
        [Parameter(Mandatory=$true)][string]$OutputPath,
		[hashtable]$AdvancedOptions
	)
	if (-not $AdvancedOptions) { $AdvancedOptions = @{} }
	try {
		if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Length -gt 5000) {
			return @{ Success = $false; Error = "Text must be between 1 and 5000 characters for Google Cloud TTS" }
		}
		$endpoint = "https://texttospeech.googleapis.com/v1/text:synthesize?key=$APIKey"
		# Extract advanced options
		$speakingRate = if ($AdvancedOptions.SpeakingRate) { $AdvancedOptions.SpeakingRate } else { 1.0 }
		$pitch = if ($AdvancedOptions.Pitch) { $AdvancedOptions.Pitch } else { 0.0 }
		$volumeGainDb = if ($AdvancedOptions.VolumeGainDb) { $AdvancedOptions.VolumeGainDb } else { 0.0 }
		$languageCode = if ($AdvancedOptions.LanguageCode) { $AdvancedOptions.LanguageCode } else { "en-US" }
		$audioConfig = @{ audioEncoding = "MP3"; speakingRate = $speakingRate; pitch = $pitch; volumeGainDb = $volumeGainDb }
		if ($AdvancedOptions.EffectsProfileId) {
			$audioConfig.effectsProfileId = @($AdvancedOptions.EffectsProfileId)
		}
		$requestBody = @{
			input = @{ text = $Text }
			voice = @{ languageCode = $languageCode; name = $Voice }
			audioConfig = $audioConfig
		}
		$requestBody = $requestBody | ConvertTo-Json -Depth 10
		$headers = @{
			'Content-Type' = 'application/json'
			'User-Agent' = 'TextToSpeech Generator'
		}
		try {
			$response = Invoke-RestMethod -Uri $endpoint -Method Post -Body $requestBody -Headers $headers -TimeoutSec 30 -ErrorAction Stop
		} catch {
			Add-ApplicationLog -Module "GoogleCloud" -Message "Synthesis API call failed: $($_.Exception.Message)" -Level "ERROR"
			return @{ Success = $false; Error = "Synthesis API call failed" }
		}
		if ($response.audioContent) {
			$audioBytes = [System.Convert]::FromBase64String($response.audioContent)
			[System.IO.File]::WriteAllBytes($OutputPath, $audioBytes)
			Add-ApplicationLog -Module "GoogleCloud" -Message "Audio file written to $OutputPath" -Level "INFO"
			return @{ Success = $true; OutputPath = $OutputPath }
		} else {
			Add-ApplicationLog -Module "GoogleCloud" -Message "No audioContent in response" -Level "ERROR"
			return @{ Success = $false; Error = "No audioContent in response" }
		}
	} catch {
		Add-ApplicationLog -Module "GoogleCloud" -Message "ERROR in Invoke-GoogleCloudTTS: $($_.Exception.Message)" -Level "ERROR"
		return @{ Success = $false; Error = "Unexpected error in TTS synthesis" }
	}
}
# Top-level provider setup fields function
function GetProviderSetupFields {
    return @{
        Fields = @(
			@{ Name = 'ApiKey'; Label = 'API Key'; Type = 'TextBox'; Default = '' },
			@{ Name = 'Region'; Label = 'Region'; Type = 'ComboBox'; Options = @('global','us','eu','asia') },
			@{ Name = 'Endpoint'; Label = 'Service Endpoint'; Type = 'TextBox'; Default = 'https://texttospeech.googleapis.com/v1/text:synthesize' }
        );
        Guidance = @"
1. Go to Google Cloud Console (console.cloud.google.com)
2. Create or select a project
3. Enable the Cloud Text-to-Speech API
4. Create an API key and paste it above
5. Set your preferred region and endpoint
6. Click 'Test Connection' to verify credentials

Note: See docs/providers/Google Cloud.md for full instructions.
"@
    }
}

function New-GoogleCloudTTSProviderInstance {
	<#
	.SYNOPSIS
	Factory function to create a GoogleCloudTTSProvider instance
	#>
	param([hashtable]$config = $null)
	
	return [GoogleCloudTTSProvider]::new($config)
}

Export-ModuleMember -Variable 'ProviderOptimisationSettings' -Function ApplyConfigurationToGUI, Test-GoogleCloudCredentials, Get-GoogleCloudVoiceOptions, Invoke-GoogleCloudTTS, ShowAdvancedVoiceDialog, Get-TTSProviderInfo

function Get-TTSProviderInfo {
    [PSCustomObject]@{
        Name        = 'GoogleCloud'
        DisplayName = 'Google Cloud'
        Description = 'Google Cloud Text-to-Speech service'
    }
}
Export-ModuleMember -Function Get-TTSProviderInfo
