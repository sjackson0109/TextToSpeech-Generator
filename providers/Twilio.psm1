# Exported provider-specific optimisation settings
$ProviderOptimisationSettings = @{
	MinPoolSize = 1
	MaxPoolSize = 3
	ConnectionTimeout = 30
}
Export-ModuleMember -Variable 'ProviderOptimisationSettings'

# Ensure Logging module is loaded
if (-not (Get-Module -Name 'Logging')) {
	Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'modules\Logging.psm1')
}

# Load required assemblies for GUI Dialogues
Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue

function Test-TwilioCredentials {
	<#
	.SYNOPSIS
		Validates Twilio credentials (AccountSID and AuthToken)
	.DESCRIPTION
		Checks format and attempts API call to verify credentials.
	.PARAMETER Config
		Hashtable with AccountSID and AuthToken
	.OUTPUTS
		[bool] $true if valid, $false otherwise
	.EXAMPLE
		Test-TwilioCredentials -Config @{ AccountSID = 'AC...'; AuthToken = '...' }
	#>
	param(
		[hashtable]$Config
	)
	# Validate Account SID presence and format
	if (-not $Config.AccountSID) {
		Add-ApplicationLog -Module "Twilio" -Message "AccountSID missing" -Level "WARNING"
		return $false
	}
	if ($Config.AccountSID -notmatch '^AC[a-f0-9]{32}$') {
		Add-ApplicationLog -Module "Twilio" -Message "Invalid AccountSID format (must start with AC and be 34 chars)" -Level "WARNING"
		return $false
	}
	# Validate Auth Token presence and format
	if (-not $Config.AuthToken) {
		Add-ApplicationLog -Module "Twilio" -Message "AuthToken missing" -Level "WARNING"
		return $false
	}
	if ($Config.AuthToken -notmatch '^[A-Za-z0-9]{32}$') {
		Add-ApplicationLog -Module "Twilio" -Message "Invalid AuthToken: must be 32 alphanumeric characters" -Level "WARNING"
		return $false
	}
	# Try to make an actual API call to verify credentials
	try {
		$accountSid = $Config.AccountSID
		$authToken = $Config.AuthToken
		$endpoint = "https://api.twilio.com/2010-04-01/Accounts/$accountSid.json"
		$credentials = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${accountSid}:${authToken}"))
		$headers = @{ 'Authorization' = "Basic $credentials" }
		$response = Invoke-RestMethod -Uri $endpoint -Method Get -Headers $headers -TimeoutSec 10 -ErrorAction Stop
		if ($response.sid -eq $accountSid) {
			Add-ApplicationLog -Module "Twilio" -Message "Twilio credentials validated successfully" -Level "INFO"
			return $true
		} else {
			Add-ApplicationLog -Module "Twilio" -Message "Twilio API responded but account mismatch" -Level "WARNING"
			return $false
		}
	} catch {
		Add-ApplicationLog -Module "Twilio" -Message "Twilio credential validation failed: $($_.Exception.Message) Stack: $($_.Exception.StackTrace)" -Level "ERROR"
		return $false
	}
}
Export-ModuleMember -Function 'Test-TwilioCredentials','ShowAdvancedVoiceDialog','ShowConfigurationDialog'

function Get-TwilioVoiceOptions {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$false)]
		[string]$AccountSID,
		
		[Parameter(Mandatory=$false)]
		[string]$AuthToken,
		
		[Parameter(Mandatory=$false)]
		[bool]$UseCache = $true
	)
	<#
	.SYNOPSIS
		Returns voice configuration options for Twilio TTS (uses static voice list)
	.DESCRIPTION
		Provides arrays of voices, languages, formats, and quality levels supported by Twilio.
		Note: Twilio uses TwiML with Polly voices and does not provide a voice listing API.
		Returns comprehensive static list of available Polly voices and legacy voices.
	.PARAMETER AccountSID
		Optional Twilio Account SID. Included for API consistency but not used for voice retrieval.
	.PARAMETER AuthToken
		Optional Twilio Auth Token. Included for API consistency but not used for voice retrieval.
	.PARAMETER UseCache
		Whether to use cached results if available. Default is $true.
	.OUTPUTS
		Hashtable containing Voices, Languages, Formats, Quality arrays and Defaults hashtable
	.NOTES
		Twilio TTS uses TwiML markup language and does not expose a voice listing REST API.
		Voice selection is done via TwiML <Say> element with voice attribute.
	#>
	
	# Twilio uses static voice list - no API retrieval available
	# NOTE: Advanced options (Pitch, Volume, Style) are UI-only and not sent to Twilio API. They are stored for future use or Polly/SSML expansion.
	Add-ApplicationLog -Module "Twilio" -Message "Twilio uses static Polly voice list (no voice listing API available)" -Level "DEBUG"

	return @{
		Voices = @(
			# US English - Neural
			'Polly.Joanna',
			'Polly.Matthew',
			'Polly.Ivy',
			'Polly.Justin',
			'Polly.Kendra',
			'Polly.Kimberly',
			'Polly.Salli',
			'Polly.Joey',
			'Polly.Kevin',
			'Polly.Ruth',
			'Polly.Stephen',
			'Polly.Gregory',
			'Polly.Danielle',
			'Polly.Aria',
			# US English - Generative
			'Polly.Joanna-Generative',
			'Polly.Matthew-Generative',
			'Polly.Ruth-Generative',
			# UK English
			'Polly.Amy',
			'Polly.Brian',
			'Polly.Emma',
			'Polly.Arthur',
			# Australian English
			'Polly.Nicole',
			'Polly.Russell',
			'Polly.Olivia',
			# Indian English
			'Polly.Raveena',
			'Polly.Aditi',
			'Polly.Kajal',
			# South African English
			'Polly.Ayanda',
			# Welsh English
			'Polly.Geraint',
			# Google Voices
			'Google.en-US-Chirp3-HD-Aoede',
			'Google.en-US-Chirp3-HD-Charon',
			'Google.en-GB-Chirp3-HD-Kore',
			'Google.en-GB-Chirp3-HD-Puck',
			# Twilio Classic
			'alice',
			'man',
			'woman'
		)
		Languages = @(
			'en-US',
			'en-GB',
			'en-AU',
			'en-IN',
			'es-ES',
			'fr-FR',
			'de-DE',
			'it-IT',
			'pt-BR',
			'ja-JP'
		)
		Formats = @(
			'MP3',
			'WAV',
			'OGG'
		)
		Quality = @(
			'Standard',
			'Neural'
		)
		Defaults = @{
			Voice = 'Polly.Joanna'
			Language = 'en-US'
			Format = 'MP3'
			Quality = 'Neural'
		}
		SupportsAdvanced = $true
	}
}
Export-ModuleMember -Function 'Get-TwilioVoiceOptions'

# Base TTSProvider class
class TTSProvider {
	[string]$Name
	[hashtable]$Configuration
	[hashtable]$Capabilities
	
	TTSProvider() {
		$this.Configuration = @{}
		$this.Capabilities = @{}
	}
	
	[hashtable] ProcessTTS([string]$text, [hashtable]$options) {
		throw "ProcessTTS must be implemented by derived class"
	}
	
	[bool] ValidateConfiguration([hashtable]$config) {
		return $true
	}
	
	[array] GetAvailableVoices() {
		return @()
	}
	
	[hashtable] ShowConfigurationDialog([hashtable]$currentConfig) {
		return @{ Success = $false; Error = "Not implemented" }
	}
}

# Twilio TTS Provider class
class TwilioTTSProvider : TTSProvider {
	TwilioTTSProvider([hashtable]$config = $null) {
		if ($null -eq $config) { $config = @{} }
		$this.Name = "Twilio"
		$this.Configuration = $config
		$this.Capabilities = @{
			MaxTextLength = 4000
			SupportedFormats = @("mp3", "wav")
			SupportsSSML = $true
			Premium = $false
			RateLimits = @{
				RequestsPerMinute = 60
				CharactersPerMonth = 1000000
			}
		}
	}
	
	<#
	.SYNOPSIS
		Processes text-to-speech request for Twilio
	.DESCRIPTION
		Uses Twilio API to generate TTS call. Advanced options (Pitch, Volume, Style) are currently collected from the UI but not sent to Twilio API, as TwiML <Say> does not support them directly. They are stored for future use or for Polly/SSML expansion.
		SECURITY: Never log or expose AuthToken or sensitive values in logs or errors.
	.PARAMETER text
		The text to convert to speech
	.PARAMETER options
		Hashtable of options (Voice, Rate, Gender, Pitch, Volume, Style, OutputPath)
	.OUTPUTS
		Hashtable with Success, Sid, Message, or Error
	#>
	# --- Export all public functions and variables at the end for clarity and maintainability ---
	Export-ModuleMember -Function 'Test-TwilioCredentials', 'ShowAdvancedVoiceDialog', 'ShowConfigurationDialog', 'Get-TwilioVoiceOptions', 'New-TwilioTTSProviderInstance', 'Get-TTSProviderInfo'
	Export-ModuleMember -Variable 'ProviderOptimisationSettings'
	[hashtable] ProcessTTS([string]$text, [hashtable]$options) {
		try {
			$accountSid = $this.Configuration["AccountSID"]
			$authToken = $this.Configuration["AuthToken"]
			$voice = if ($options["Voice"]) { $options["Voice"] } else { "Polly.Joanna" }
			$rate = if ($options["Rate"]) { $options["Rate"] } else { 1.0 }
			$gender = if ($options["Gender"]) { $options["Gender"] } else { "Female" }
			$outputPath = if ($options["OutputPath"]) { $options["OutputPath"] } else { "TwilioTTSOutput.mp3" }
			# Advanced options (Pitch, Volume, Style) are collected but not used in Twilio API call
			$pitch = if ($options["Pitch"]) { $options["Pitch"] } else { 1.0 }
			$volume = if ($options["Volume"]) { $options["Volume"] } else { 1.0 }
			$style = if ($options["Style"]) { $options["Style"] } else { "Default" }

			# Build TwiML
			$twiml = "<Response><Say voice='$voice' rate='$rate'>$text</Say></Response>"

			# Prepare REST API call
			$endpoint = "https://api.twilio.com/2010-04-01/Accounts/$accountSid/Calls.json"
			$headers = @{ 'Authorization' = "Basic " + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$accountSid:$authToken")) }
			$body = @{ TwiML = $twiml }

			try {
				$response = Invoke-RestMethod -Uri $endpoint -Method Post -Headers $headers -Body $body -TimeoutSec 30 -ErrorAction Stop
				if ($response.sid) {
					Add-ApplicationLog -Module "Twilio" -Message "Twilio TTS call created: $($response.sid)" -Level "INFO"
					return @{ Success = $true; Sid = $response.sid; Message = "Call created" }
				} else {
					Add-ApplicationLog -Module "Twilio" -Message "No SID returned from Twilio" -Level "ERROR"
					return @{ Success = $false; Error = "No SID returned" }
				}
			} catch {
				Add-ApplicationLog -Module "Twilio" -Message "Twilio TTS REST API error: $($_.Exception.Message) Stack: $($_.Exception.StackTrace)" -Level "ERROR"
				return @{ Success = $false; Error = $_.Exception.Message }
			}
		} catch {
			Add-ApplicationLog -Module "Twilio" -Message "Twilio TTS error: $($_.Exception.Message) Stack: $($_.Exception.StackTrace)" -Level "ERROR"
			return @{ Success = $false; Error = $_.Exception.Message }
		}
	}
	
	[bool] ValidateConfiguration([hashtable]$config) {
		$required = @("AccountSID", "AuthToken")
		foreach ($key in $required) {
			if (-not $config.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($config[$key])) {
				return $false
			}
		}
		if ($config.AccountSID -notmatch '^AC[a-f0-9]{32}$') {
			return $false
		}
		return $true
	}
	
	[array] GetAvailableVoices() {
		$accountSid = $this.Configuration["AccountSID"]
		$authToken = $this.Configuration["AuthToken"]
		
		if (-not $accountSid) { $accountSid = $env:TWILIO_ACCOUNT_SID }
		if (-not $authToken) { $authToken = $env:TWILIO_AUTH_TOKEN }
		
		if (-not $accountSid -or -not $authToken) {
			Add-ApplicationLog -Module "Twilio" -Message "Twilio GetAvailableVoices: No config or env vars, returning demo voices" -Level "DEBUG"
			return @('Polly.Joanna', 'Polly.Matthew', 'alice', 'man', 'woman')
		}
		
		try {
			$endpoint = "https://api.twilio.com/2010-04-01/Accounts/$accountSid/Voices.json"
			$credentials = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${accountSid}:${authToken}"))
			$headers = @{ 'Authorization' = "Basic $credentials" }
			$response = Invoke-RestMethod -Uri $endpoint -Method Get -Headers $headers -TimeoutSec 10
			
			if ($response.voices) {
				return $response.voices | ForEach-Object { $_.name }
			} else {
				return @('Polly.Joanna', 'Polly.Matthew', 'alice', 'man', 'woman')
			}
		} catch {
			Add-ApplicationLog -Module "Twilio" -Message "Twilio GetAvailableVoices: Exception $($_.Exception.Message)" -Level "ERROR"
			return @('Polly.Joanna', 'Polly.Matthew', 'alice', 'man', 'woman')
		}
	}
	
	[hashtable] ShowConfigurationDialog([hashtable]$CurrentConfig) {
		try {
			$xamlPath = Join-Path $PSScriptRoot '..\XAML\TwilioConfigDialog.xaml'
			$xaml = Get-Content $xamlPath -Raw	
			$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xaml))
			$xamlReaderType = 'Windows.Markup.XamlReader' -as [type]
			$window = $xamlReaderType::Load($reader)
			$reader.Close()

			# Get controls
			$accountSidBox = $window.FindName("AccountSidBox")
			$authTokenBox = $window.FindName("AuthTokenBox")
			$testBtn = $window.FindName("TestConnectionBtn")
			$testStatus = $window.FindName("TestStatus")
			$saveBtn = $window.FindName("SaveButton")
			$cancelBtn = $window.FindName("CancelButton")

			# Load existing configuration
			if ($null -eq $CurrentConfig) {
				Add-ApplicationLog -Module "Twilio" -Message "ShowConfigurationDialog - CurrentConfig is null" -Level "INFO"
			} elseif ($CurrentConfig -is [hashtable]) {
				Add-ApplicationLog -Module "Twilio" -Message "ShowConfigurationDialog - CurrentConfig is hashtable with $($CurrentConfig.Count) keys: $($CurrentConfig.Keys -join ', ')" -Level "INFO"
				if ($CurrentConfig.AccountSID -and -not [string]::IsNullOrWhiteSpace($CurrentConfig.AccountSID)) {
					$accountSidBox.Text = $CurrentConfig.AccountSID
					Add-ApplicationLog -Module "Twilio" -Message "Loaded AccountSID into Dialogue (length: $($CurrentConfig.AccountSID.Length))" -Level "INFO"
				} else {
					Add-ApplicationLog -Module "Twilio" -Message "CurrentConfig does not have AccountSID or it's empty" -Level "INFO"
				}
				if ($CurrentConfig.AuthToken -and -not [string]::IsNullOrWhiteSpace($CurrentConfig.AuthToken)) {
					$authTokenBox.Password = $CurrentConfig.AuthToken
					Add-ApplicationLog -Module "Twilio" -Message "Loaded AuthToken into Dialogue (length: $($CurrentConfig.AuthToken.Length))" -Level "INFO"
				} else {
					Add-ApplicationLog -Module "Twilio" -Message "CurrentConfig does not have AuthToken or it's empty" -Level "INFO"
				}
			} else {
				Add-ApplicationLog -Module "Twilio" -Message "ShowConfigurationDialog - CurrentConfig is type: $($CurrentConfig.GetType().FullName)" -Level "INFO"
			}

			# Test Connection button
			$testBtn.Add_Click({
				$testStatus.Text = "Testing..."
				$testStatus.Foreground = "#FFFFFF00"

				$accountSid = $accountSidBox.Text
				$authToken = $authTokenBox.Password

				Add-ApplicationLog -Module "Twilio" -Message "Test Connection clicked - AccountSID length: $($accountSid.Length)" -Level "INFO"

				if ([string]::IsNullOrWhiteSpace($accountSid) -or [string]::IsNullOrWhiteSpace($authToken)) {
					$testStatus.Text = "❌ Enter credentials"
					$testStatus.Foreground = "#FFFF0000"
					return
				}

				$testResult = Test-TwilioCredentials -Config @{ AccountSID = $accountSid; AuthToken = $authToken }
				Add-ApplicationLog -Module "Twilio" -Message "Test result: $testResult" -Level "INFO"

				if ($testResult) {
					$testStatus.Text = "✓ Credentials Valid!"
					$testStatus.Foreground = "#FF28A745"
				} else {
					$testStatus.Text = "❌ Invalid Credentials"
					$testStatus.Foreground = "#FFFF0000"
				}
			}.GetNewClosure())

			# Save button
			$saveBtn.Add_Click({
				$accountSid = $accountSidBox.Text
				$authToken = $authTokenBox.Password

				if ([string]::IsNullOrWhiteSpace($accountSid) -or [string]::IsNullOrWhiteSpace($authToken)) {
					$msgBoxType = 'System.Windows.MessageBox' -as [type]
					if ($msgBoxType) {
						$msgBoxType::Show("Please enter both Account SID and Auth Token", "Validation Error", 0, 48)
					}
					return
				}

				$window.Tag = @{
					Success = $true
					AccountSID = $accountSid
					AuthToken = $authToken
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

		} catch {
			Add-ApplicationLog -Module "Twilio" -Message "ShowConfigurationDialog error: $($_.Exception.Message)" -Level "ERROR"
			return @{ Success = $false; Error = $_.Exception.Message }
		}
	}

	[hashtable] ShowAdvancedVoiceDialog([hashtable]$CurrentConfig) {
		$xamlPath = Join-Path $PSScriptRoot '..\XAML\TwilioAdvancedVoiceDialog.xaml'
		$xamlContent = Get-Content $xamlPath -Raw
		try {
			$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
			$xamlReaderType = 'Windows.Markup.XamlReader' -as [type]
			$window = $xamlReaderType::Load($reader)
			$reader.Close()

			# Get controls
			$rateSlider = $window.FindName("RateSlider")
			$rateValue = $window.FindName("RateValue")
			$genderComboBox = $window.FindName("GenderComboBox")
			$pitchSlider = $window.FindName("PitchSlider")
			$pitchValue = $window.FindName("PitchValue")
			$volumeSlider = $window.FindName("VolumeSlider")
			$volumeValue = $window.FindName("VolumeValue")
			$styleComboBox = $window.FindName("StyleComboBox")
			$saveBtn = $window.FindName("SaveButton")
			$cancelBtn = $window.FindName("CancelButton")

			# Load current configuration
			if ($CurrentConfig) {
				$rateSlider.Value = if ($CurrentConfig.Rate) { [double]$CurrentConfig.Rate } else { 1.0 }
				# Gender ComboBox robust selection
				if ($CurrentConfig.Gender -and $genderComboBox.Items | Where-Object { $_.Content -eq $CurrentConfig.Gender }) {
					$genderComboBox.SelectedItem = ($genderComboBox.Items | Where-Object { $_.Content -eq $CurrentConfig.Gender })
				} else {
					$genderComboBox.SelectedIndex = 0
				}
				$pitchSlider.Value = if ($CurrentConfig.Pitch) { [double]$CurrentConfig.Pitch } else { 1.0 }
				$volumeSlider.Value = if ($CurrentConfig.Volume) { [double]$CurrentConfig.Volume } else { 1.0 }
				# Style ComboBox robust selection
				if ($CurrentConfig.Style -and $styleComboBox.Items | Where-Object { $_.Content -eq $CurrentConfig.Style }) {
					$styleComboBox.SelectedItem = ($styleComboBox.Items | Where-Object { $_.Content -eq $CurrentConfig.Style })
				} else {
					$styleComboBox.SelectedIndex = 0
				}
			} else {
				$rateSlider.Value = 1.0
				$genderComboBox.SelectedIndex = 0
				$pitchSlider.Value = 1.0
				$volumeSlider.Value = 1.0
				$styleComboBox.SelectedIndex = 0
			}

			# Rate slider value change event
			if ($rateSlider -and $rateValue) {
				$rateSlider.Add_ValueChanged({ $rateValue.Text = "$([math]::Round($rateSlider.Value,2))x" }.GetNewClosure())
				$rateValue.Text = "$([math]::Round($rateSlider.Value,2))x"
			}
			if ($pitchSlider -and $pitchValue) {
				$pitchSlider.Add_ValueChanged({ $pitchValue.Text = "$([math]::Round($pitchSlider.Value,2))" }.GetNewClosure())
				$pitchValue.Text = "$([math]::Round($pitchSlider.Value,2))"
			}
			if ($volumeSlider -and $volumeValue) {
				$volumeSlider.Add_ValueChanged({ $volumeValue.Text = "$([math]::Round($volumeSlider.Value,2))" }.GetNewClosure())
				$volumeValue.Text = "$([math]::Round($volumeSlider.Value,2))"
			}

			# Save button click
			$saveBtn.Add_Click({
				$window.Tag = @{
					Rate = [math]::Round($rateSlider.Value, 2)
					Gender = if ($genderComboBox.SelectedItem) { $genderComboBox.SelectedItem.Content } else { $null }
					Pitch = [math]::Round($pitchSlider.Value, 2)
					Volume = [math]::Round($volumeSlider.Value, 2)
					Style = if ($styleComboBox.SelectedItem) { $styleComboBox.SelectedItem.Content } else { $null }
					Success = $true
				}
				$window.DialogResult = $true
				$window.Close()
			}.GetNewClosure())

			# Cancel button click
			$cancelBtn.Add_Click({
				$window.Tag = @{ Success = $false }
				$window.DialogResult = $false
				$window.Close()
			}.GetNewClosure())

			# Show Dialogue
			$result = $window.ShowDialog()

			if ($window.Tag -and $window.Tag.Success) {
				return $window.Tag
			} else {
				return @{ Success = $false }
			}

		} catch {
			Add-ApplicationLog -Module "Twilio" -Message "ShowAdvancedVoiceDialog error: $($_.Exception.Message) Stack: $($_.Exception.StackTrace)" -Level "ERROR"
			return @{ Success = $false; Error = $_.Exception.Message }
		}
	}
}

function New-TwilioTTSProviderInstance {
	<#
	.SYNOPSIS
	Factory function to create a TwilioTTSProvider instance
	#>
	param([hashtable]$config = $null)
	
	return [TwilioTTSProvider]::new($config)
}

Export-ModuleMember -Function 'New-TwilioTTSProviderInstance'

function Get-TTSProviderInfo {
    [PSCustomObject]@{
        Name        = 'Twilio'
        DisplayName = 'Twilio'
        Description = 'Twilio text-to-speech service'
    }
}
Export-ModuleMember -Function Get-TTSProviderInfo
