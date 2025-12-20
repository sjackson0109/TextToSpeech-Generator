
	<#
	.SYNOPSIS
	Normalises Murf AI voices API response to canonical objects
	.PARAMETER response
	The API response object (should contain .data array)
	.RETURNS
	[object[]] Array of PSCustomObjects with VoiceId, Name, Language
	#>
	#
	<#
	.SYNOPSIS
	Normalises Murf AI voices API response to canonical objects
	.PARAMETER response
	The API response object (should contain .data array)
	.RETURNS
	[object[]] Array of PSCustomObjects with VoiceId, Name, Language
	#>
	hidden [object[]] NormaliseVoicesResponse($response) {
		if ($null -eq $response -or -not $response.data) { return @() }
		return $response.data | ForEach-Object {
			[PSCustomObject]@{
				VoiceId  = $_.voiceId
				Name     = $_.name
				Language = $_.language
			}
		}
	}
#

# ProviderOptimisationSettings: module-scope, exported
$script:ProviderOptimisationSettings = @{
	MinPoolSize          = 1
	MaxPoolSize          = 3
	ConnectionTimeoutSec = 30
	RequestTimeoutSec    = 30
	RetryCount           = 2
	RetryBackoffMs       = 500
}
# .SYNOPSIS
#   Murf AI TTS provider module for TextToSpeech-Generator
# .DESCRIPTION
#   Provides class-based, modular TTS integration with robust error handling, dynamic voice retrieval, and secure credential management.
#   Compatible with PowerShell 5.1 and 7+.
#   Author: Simon Jackson / @sjackson0109
#   Project: https://github.com/sjackson0109/TextToSpeech-Generator
#
# Base TTSProvider class
class TTSProvider {
	[string]$Name
	[hashtable]$Configuration
	[hashtable]$Capabilities
	
	TTSProvider() {
		$this.Configuration = @{}
		$this.Capabilities = @{}
	}
	
	[hashtable] GetProviderInfo() {
		throw "GetProviderInfo must be implemented by derived class"
	}
	
	[hashtable] GetConfigurationSchema() {
		throw "GetConfigurationSchema must be implemented by derived class"
	}

	[hashtable] ProcessTTS([string]$text, [hashtable]$options) {
		throw "ProcessTTS must be implemented by derived class"
	}
	
	[bool] ValidateConfiguration([hashtable]$config) {
		throw "ValidateConfiguration must be implemented by derived class"
	}

	[array] GetAvailableVoices() {
		throw "GetAvailableVoices must be implemented by derived class"
	}
	
	[hashtable] ShowConfigurationDialog([hashtable]$currentConfig) {
		throw "ShowConfigurationDialog must be implemented by derived class"
	}
}

# Murf AI TTS Provider class
class MurfAITTSProvider : TTSProvider {
	MurfAITTSProvider([hashtable]$config = $null) {
		if ($null -eq $config) { $config = @{} }
		$this.Name = "Murf AI"
		$this.Configuration = $config
		$this.Capabilities = @{
			MaxTextLength = 10000
			SupportedFormats = @("mp3", "wav", "flac", "pcm", "ogg")
			SupportsSSML = $true
			SupportsNeural = $true
			RateLimits = @{
				RequestsPerMinute = 100
				CharactersPerMonth = 100000
			}
		}
	}
	<#
	.SYNOPSIS
	Returns provider metadata (name, display name, description)
	#>
	[hashtable] GetProviderInfo() {
		return @{
			Name        = 'MurfAI'
			DisplayName = 'Murf AI'
			Description = 'Murf AI text-to-speech service'
		}
	}

	<#
	.SYNOPSIS
	Returns the configuration schema for Murf AI
	#>
	[hashtable] GetConfigurationSchema() {
		return @{
			ApiKey = @{
				Type = 'string'
				Required = $true
				Description = 'Murf AI API Key'
				Instructions = 'Obtain your API key from your Murf AI account dashboard.'
				DetailedInstructions = 'Log in to your Murf AI account, navigate to the API section, and generate a new API key if you do not have one already. Copy the key and paste it into the configuration field.'
			}
		}
	}

	<#
	.SYNOPSIS
	Validates the current API key in the provider configuration
	#>
	   [bool] TestCredentials() {
		   $Config = $this.Configuration
		   if (-not $Config.ApiKey -or $Config.ApiKey.Length -lt 20) {
			   Add-ApplicationLog -Module "MurfAI" -Message "Murf AI Validate-MurfAICredentials: Invalid ApiKey format" -Level "WARNING"
			   return $false
		   }
		   try {
			   $apiKey = $Config.ApiKey.Trim()
			   Add-ApplicationLog -Module "MurfAI" -Message "Testing Murf AI API key (length: $($apiKey.Length))" -Level "DEBUG"
			   $headers = @{ "api-key" = $apiKey; "Accept" = "application/json" }
			   $endpoint = "https://api.murf.ai/v1/speech/voices"
			   $response = Invoke-RestMethod -Uri $endpoint -Method Get -Headers $headers -TimeoutSec 10 -ErrorAction Stop
			   if ($response -and $response.Count -gt 0) {
				   Add-ApplicationLog -Module "MurfAI" -Message "Murf AI credentials validated successfully - $($response.Count) voices available" -Level "INFO"
				   return $true
			   } else {
				   Add-ApplicationLog -Module "MurfAI" -Message "Murf AI API responded but no voices found" -Level "WARNING"
				   return $false
			   }
		   } catch {
			   $resp = $_.Exception.Response
			   $statusCode = if ($resp -and $resp.StatusCode) { [int]$resp.StatusCode } else { $null }
			   $detail = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
			   $msg = "Murf AI credential validation failed: $detail"
			   if ($statusCode) { $msg += " | Status: $statusCode" }
			   Add-ApplicationLog -Module "MurfAI" -Message $msg -Level "ERROR"
			   return $false
		   }
	   }

	<#
	.SYNOPSIS
	Retrieves available voice options from Murf AI API or returns defaults
	#>
	   [hashtable] GetVoiceOptions([bool]$UseCache = $true) {
		   $ApiKey = $this.Configuration.ApiKey
		   $defaultVoices = @(
			   [PSCustomObject]@{ VoiceId = 'en-US-natalie'; Name = 'Natalie'; Language = 'en-US' },
			   [PSCustomObject]@{ VoiceId = 'en-US-julia'; Name = 'Julia'; Language = 'en-US' },
			   [PSCustomObject]@{ VoiceId = 'en-GB-matthew'; Name = 'Matthew'; Language = 'en-GB' }
			   # ... add more as needed for offline fallback
		   )
		   $defaultOptions = @{
			   Voices      = $defaultVoices
			   VoicesList  = $defaultVoices | ForEach-Object { $_.VoiceId }
			   Languages   = @('en-US','en-GB','en-AU','en-CA','de-DE','es-ES','fr-FR','it-IT','pt-BR','nl-NL','ja-JP','ko-KR')
			   Formats     = @('WAV','MP3','FLAC','PCM','OGG')
			   Quality     = @('Standard','High')
			   Models      = @('GEN2','FALCON')
			   Styles      = @('Conversational','Promo','Newscast','Storytelling','Calm')
			   Defaults    = @{ Voice = 'en-US-natalie'; Language = 'en-GB'; Format = 'MP3'; Quality = 'High'; Model = 'GEN2'; Style = 'Conversational' }
			   SupportsAdvanced = $true
		   }
		   if (-not $ApiKey) {
			   Add-ApplicationLog -Module "MurfAI" -Message "No API key provided, returning default voice options" -Level "DEBUG"
			   return $defaultOptions
		   }
		   try {
			   Add-ApplicationLog -Module "MurfAI" -Message "Fetching available voices from Murf AI API" -Level "INFO"
			   $headers = @{ "api-key" = $ApiKey; "Content-Type" = "application/json" }
			   $response = Invoke-RestMethod -Uri "https://api.murf.ai/v1/speech/voices" -Method Get -Headers $headers -TimeoutSec 10 -ErrorAction Stop
			   $voices = $this.NormaliseVoicesResponse($response)
			   if ($voices.Count -gt 0) {
				   $defaultOptions.Voices = $voices
				   $defaultOptions.VoicesList = $voices | ForEach-Object { $_.VoiceId }
				   $languageCodes = $voices | ForEach-Object { $_.Language } | Select-Object -Unique | Sort-Object
				   if ($languageCodes.Count -gt 0) {
					   $defaultOptions.Languages = @($languageCodes)
				   }
			   } else {
				   Add-ApplicationLog -Module "MurfAI" -Message "No voices found in API response, using defaults" -Level "WARNING"
			   }
		   } catch {
			   Add-ApplicationLog -Module "MurfAI" -Message "Failed to fetch voices from API: $($_.Exception.Message). Using default values." -Level "WARNING"
		   }
		   return $defaultOptions
	   }
	<#
	.SYNOPSIS
	Displays advanced voice configuration dialog
	.DESCRIPTION
	Opens a WPF dialog to allow users to configure advanced voice settings such as rate, model, and style.
	.PARAMETER CurrentConfig
	Hashtable containing current configuration values to pre-fill the dialog fields.
	.RETURNS
	Hashtable with updated configuration values if saved, or Success = $false if cancelled.
	#>
	[hashtable] ShowAdvancedVoiceDialog([hashtable]$CurrentConfig) {
		try {
			Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
			Add-Type -AssemblyName PresentationCore -ErrorAction SilentlyContinue
			Add-Type -AssemblyName WindowsBase -ErrorAction SilentlyContinue
			if (-not ([type]::GetType('Windows.Markup.XamlReader, PresentationFramework'))) {
				Add-ApplicationLog -Module "MurfAI" -Message "WPF XAML support not available in this session (Windows.Markup.XamlReader missing)" -Level "ERROR"
				return @{ Success = $false; Error = 'WPF/XAML not available in this session.' }
			}
			$xamlPath = Join-Path $PSScriptRoot '..\XAML\MurfAIAdvancedVoiceDialog.xaml'
			if (-not (Test-Path $xamlPath)) {
				Add-ApplicationLog -Module "MurfAI" -Message "Advanced dialog XAML not found: $xamlPath" -Level "ERROR"
				return @{ Success = $false; Error = "XAML not found: $xamlPath" }
			}
			$xamlContent = Get-Content $xamlPath -Raw
			$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
			$xamlReaderType = [type]::GetType('Windows.Markup.XamlReader, PresentationFramework')
			if (-not $xamlReaderType) {
				Add-ApplicationLog -Module "MurfAI" -Message "WPF XAML support not available in this session (Windows.Markup.XamlReader missing)" -Level "ERROR"
				return @{ Success = $false; Error = 'WPF/XAML not available in this session.' }
			}
			$window = $xamlReaderType.GetMethod('Load', [type[]]@([System.Xml.XmlReader])).Invoke($null, @($reader))
			$reader.Close()
			# Advanced options controls
			$rateSlider = $window.FindName("RateSlider")
			$modelDropdown = $window.FindName("ModelDropdown")
			$styleDropdown = $window.FindName("StyleDropdown")
			$saveBtn = $window.FindName("SaveBtn")
			$cancelBtn = $window.FindName("CancelBtn")
			# Load existing config values
			if ($CurrentConfig) {
				if ($CurrentConfig["Rate"]) { $rateSlider.Value = [double]$CurrentConfig["Rate"] }
				if ($CurrentConfig["Model"]) { $modelDropdown.SelectedItem = $CurrentConfig["Model"] }
				if ($CurrentConfig["Style"]) { $styleDropdown.SelectedItem = $CurrentConfig["Style"] }
			}
			$window.Tag = $null
			$saveBtn.Add_Click({
				$window.Tag = @{
					Rate = [math]::Round($rateSlider.Value, 2)
					Model = $modelDropdown.SelectedItem
					Style = $styleDropdown.SelectedItem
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
			Add-ApplicationLog -Module "MurfAI" -Message ("ShowAdvancedVoiceDialog error: {0} {1}" -f $_.Exception.Message, $_.ScriptStackTrace) -Level "ERROR"
			return @{ Success = $false; Error = $_.Exception.Message }
		}
	}
	
	   <#
	   .SYNOPSIS
	   Processes TTS request using Murf AI API synchronously (in-process)
	   .DESCRIPTION
	   Submits a TTS request to Murf AI API and retrieves the generated audio file.
	   .PARAMETER text
	   The text to be converted to speech.
	   .PARAMETER options
	   Hashtable of options including VoiceId, Model, Format, OutputPath, etc.
	   .RETURNS
	   Hashtable with Success status and Path to audio file or Error message.
	   #>
	   [hashtable] ProcessTTS([string]$text, [hashtable]$options) {
		   if (-not $this.Configuration.ApiKey) {
			   return @{ Success = $false; Error = "API Key not configured" }
		   }
		   # OutputPath validation and directory creation
		   if (-not $options -or -not $options.OutputPath -or [string]::IsNullOrWhiteSpace($options.OutputPath)) {
			   return @{ Success = $false; Error = 'OutputPath is required.' }
		   }
		   $outputPath = $options.OutputPath
		   # Resolve to full path
		   $resolvedPath = [System.IO.Path]::GetFullPath($outputPath)
		   $dir = [System.IO.Path]::GetDirectoryName($resolvedPath)
		   if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir)) {
			   New-Item -ItemType Directory -Path $dir -Force | Out-Null
		   }
		   try {
			   $headers = @{ "api-key" = $this.Configuration.ApiKey; "Content-Type" = "application/json" }
			   $voiceId = if ($options.VoiceId) { $options.VoiceId } else { "en-US-natalie" }
			   $endpoint = "https://api.murf.ai/v1/speech/generate"
			   $body = @{
				   text = $text
				   voiceId = $voiceId
				   modelVersion = if ($options.Model) { $options.Model } else { "GEN2" }
				   format = if ($options.Format) { $options.Format.ToUpper() } else { "MP3" }
				   channelType = "MONO"
				   sampleRate = 44100
			   }
			   if ($options.Style) { $body.style = $options.Style }
			   if ($options.MultiNativeLocale) { $body.multiNativeLocale = $options.MultiNativeLocale }
			   $jsonBody = $body | ConvertTo-Json
			   $response = Invoke-RestMethod -Uri $endpoint -Method Post -Headers $headers -Body $jsonBody -TimeoutSec 30 -ErrorAction Stop
			   if ($response.audioData) {
				   $audioBytes = [System.Convert]::FromBase64String($response.audioData)
				   [System.IO.File]::WriteAllBytes($resolvedPath, $audioBytes)
				   Add-ApplicationLog -Module "MurfAI" -Message "Audio file written to $resolvedPath" -Level "INFO"
				   return @{ Success = $true; Path = $resolvedPath }
			   } else {
				   Add-ApplicationLog -Module "MurfAI" -Message "No audio data returned from Murf AI API" -Level "ERROR"
				   return @{ Success = $false; Error = "No audio data returned" }
			   }
		   } catch {
			   $resp = $_.Exception.Response
			   $statusCode = if ($resp -and $resp.StatusCode) { [int]$resp.StatusCode } else { $null }
			   $detail = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
			   $msg = "ProcessTTS error: $detail"
			   if ($statusCode) { $msg += " | Status: $statusCode" }
			   Add-ApplicationLog -Module "MurfAI" -Message $msg -Level "ERROR"
			   return @{ Success = $false; Error = $detail }
		   }
	   }

	<#
	.SYNOPSIS
	Validates the provider configuration
	.DESCRIPTION
	Checks if the required configuration parameters are present and valid.
	.PARAMETER config
	Hashtable containing configuration parameters.
	.RETURNS
	Bool indicating if the configuration is valid.
	#>
	[bool] ValidateConfiguration([hashtable]$config) {
		if (-not $config.ContainsKey("ApiKey") -or [string]::IsNullOrWhiteSpace($config["ApiKey"])) {
			return $false
		}
		if ($config.ApiKey.Length -lt 20) {
			return $false
		}
		return $true
	}
	
	<#
	.SYNOPSIS
	Retrieves available voices from Murf AI API
	#>
	   [array] GetAvailableVoices() {
		   if (-not $this.Configuration.ApiKey) {
			   return @('en-US-natalie','en-US-julia','en-GB-matthew')
		   }
		   try {
			   $headers = @{ "api-key" = $this.Configuration.ApiKey }
			   $response = Invoke-RestMethod -Uri "https://api.murf.ai/v1/speech/voices" -Method Get -Headers $headers -TimeoutSec 10 -ErrorAction Stop
			   $voices = $this.NormaliseVoicesResponse($response)
			   return $voices | ForEach-Object { $_.VoiceId }
		   } catch {
			   Add-ApplicationLog -Module "MurfAI" -Message "Failed to get voices: $($_.Exception.Message)" -Level "ERROR"
			   return @('en-US-natalie','en-US-julia','en-GB-matthew')
		   }
	   }
	
	<#
	.SYNOPSIS
	Displays configuration dialog for Murf AI provider
	.DESCRIPTION
	Opens a WPF dialog to allow users to configure Murf AI provider settings.
	.PARAMETER currentConfig
	Hashtable containing current configuration values to pre-fill the dialog fields.
	.RETURNS
	Hashtable with updated configuration values if saved, or Success = $false if cancelled.
	#>
	   [hashtable] ShowConfigurationDialog([hashtable]$currentConfig) {
		   try {
			   Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
			   Add-Type -AssemblyName PresentationCore -ErrorAction SilentlyContinue
			   Add-Type -AssemblyName WindowsBase -ErrorAction SilentlyContinue
			   if (-not ([type]::GetType('Windows.Markup.XamlReader, PresentationFramework'))) {
				   Add-ApplicationLog -Module "MurfAI" -Message "WPF XAML support not available in this session (Windows.Markup.XamlReader missing)" -Level "ERROR"
				   return @{ Success = $false; Error = 'WPF/XAML not available in this session.' }
			   }
			   $xamlPath = Join-Path $PSScriptRoot '..\XAML\MurfAIConfigDialog.xaml'
			   if (-not (Test-Path $xamlPath)) {
				   Add-ApplicationLog -Module "MurfAI" -Message "Config dialog XAML not found: $xamlPath" -Level "ERROR"
				   return @{ Success = $false; Error = "XAML not found: $xamlPath" }
			   }
			   $xamlContent = Get-Content $xamlPath -Raw
			   $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
			   $xamlReaderType = [type]::GetType('Windows.Markup.XamlReader, PresentationFramework')
			   if (-not $xamlReaderType) {
				   Add-ApplicationLog -Module "MurfAI" -Message "WPF XAML support not available in this session (Windows.Markup.XamlReader missing)" -Level "ERROR"
				   return @{ Success = $false; Error = 'WPF/XAML not available in this session.' }
			   }
			   $window = $xamlReaderType.GetMethod('Load', [type[]]@([System.Xml.XmlReader])).Invoke($null, @($reader))
			   $reader.Close()

			   # Get controls
			   $apiKeyBox = $window.FindName("ApiKeyBox")
			   $voiceCombo = $window.FindName("VoiceCombo")
			   $languageCombo = $window.FindName("LanguageCombo")
			   $formatCombo = $window.FindName("FormatCombo")
			   $saveBtn = $window.FindName("SaveButton")
			   $cancelBtn = $window.FindName("CancelButton")

			   # Populate voice combo with VoiceId strings (safe for XAML)
			   $voiceOptions = $this.GetVoiceOptions()
			   $voiceCombo.ItemsSource = $voiceOptions.VoicesList

			   # Load current values
			   if ($currentConfig) {
				   if ($currentConfig.ApiKey) { $apiKeyBox.Password = $currentConfig.ApiKey }
				   if ($currentConfig.Voice) { $voiceCombo.SelectedItem = $currentConfig.Voice }
				   if ($currentConfig.Language) { $languageCombo.SelectedItem = $currentConfig.Language }
				   if ($currentConfig.Format) { $formatCombo.SelectedItem = $currentConfig.Format }
			   }

			   # Save handler
			   $saveBtn.Add_Click({
				   $window.Tag = @{
					   Success = $true
					   ApiKey = $apiKeyBox.Password
					   Voice = $voiceCombo.SelectedItem  # Always VoiceId
					   Language = $languageCombo.SelectedItem
					   Format = $formatCombo.SelectedItem
				   }
				   $window.DialogResult = $true
				   $window.Close()
			   }.GetNewClosure())

			   # Cancel handler
			   $cancelBtn.Add_Click({
				   $window.Tag = @{ Success = $false }
				   $window.DialogResult = $false
				   $window.Close()
			   }.GetNewClosure())

			   # Show Dialogue
			   $window.ShowDialog() | Out-Null
			   if ($window.Tag -and $window.Tag.Success) {
				   return $window.Tag
			   } else {
				   return @{ Success = $false }
			   }
		   } catch {
			   Add-ApplicationLog -Module "MurfAI" -Message "ShowConfigurationDialog error: $($_.Exception.Message)" -Level "ERROR"
			   return @{ Success = $false; Error = $_.Exception.Message }
		   }
	   }
}

# SECURITY NOTE: Never log or expose API keys or secrets in logs or error messages. This module does not persist secrets. The caller supplies ApiKey via configuration.

# Wrapper functions for module exports

<#
	.SYNOPSIS
	Opens the Murf AI provider configuration dialog.
	.DESCRIPTION
	Instantiates a MurfAITTSProvider and opens the configuration dialog for the current provider settings.
	.PARAMETER CurrentConfig
	The current configuration hashtable to pre-fill dialog fields.
	.EXAMPLE
	ShowConfigurationDialog -CurrentConfig $config
#>
function ShowConfigurationDialog {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$true)]
		[hashtable]$CurrentConfig
	)
	try {
		$provider = [MurfAITTSProvider]::new($CurrentConfig)
		return $provider.ShowConfigurationDialog($CurrentConfig)
	} catch {
		Write-Error "Failed to show configuration dialog: $($_.Exception.Message)"
		return @{ Success = $false; Error = $_.Exception.Message }
	}
}


<#
	.SYNOPSIS
	Processes text-to-speech using Murf AI.
	.DESCRIPTION
	Instantiates a MurfAITTSProvider and processes the TTS request with the given text and options.
	.PARAMETER Text
	The text to convert to speech.
	.PARAMETER Options
	Hashtable of TTS options (voice, model, etc).
	.PARAMETER Config
	Provider configuration hashtable.
	.EXAMPLE
	ProcessTTS -Text 'Hello world' -Options $opts -Config $config
#>
function ProcessTTS {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Text,
		[Parameter(Mandatory=$true)][hashtable]$Options,
		[Parameter(Mandatory=$true)][hashtable]$Config
	)
	try {
		$provider = [MurfAITTSProvider]::new($Config)
		return $provider.ProcessTTS($Text, $Options)
	} catch {
		Write-Error "Failed to process TTS: $($_.Exception.Message)"
		return @{ Success = $false; Error = $_.Exception.Message }
	}
}

