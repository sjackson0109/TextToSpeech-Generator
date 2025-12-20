# Exported provider-specific optimisation settings
$ProviderOptimisationSettings = @{
	MinPoolSize = 2
	MaxPoolSize = 8
	ConnectionTimeout = 30
}

if (-not (Get-Module -Name 'Logging')) {
	Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'modules\Logging.psm1')
}

# Load required assemblies for GUI Dialogues
Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue

function ApplyConfigurationToGUI {
	param(
		[Parameter(Mandatory=$true)][hashtable]$Configuration,
		[Parameter(Mandatory=$true)]$Window
	)
	if ($Window.MS_KEY) { $Window.MS_KEY.Text = $Configuration.ApiKey }
	if ($Window.MS_Datacenter) { $Window.MS_Datacenter.Text = $Configuration.Datacenter }
	if ($Window.MS_Endpoint) { $Window.MS_Endpoint.Text = $Configuration.Endpoint }
}

function Test-AzureCredentials {
    param(
        [hashtable]$Config
    )
    # Validate API Key format (Azure keys are typically 32 hex chars OR base64-encoded strings of varying length)
    if (-not $Config.ApiKey -or [string]::IsNullOrWhiteSpace($Config.ApiKey)) {
        Add-ApplicationLog -Module "Azure" -Message "Azure Validate-AzureCredentials: Missing ApiKey" -Level "WARNING"
        return $false
    }
    # Accept both 32 hex and 88-char base64 keys
    if ($Config.ApiKey.Length -lt 32) {
        Add-ApplicationLog -Module "Azure" -Message "Azure Validate-AzureCredentials: ApiKey too short" -Level "WARNING"
        return $false
    }
    # Validate datacenter (should be a known Azure region)
    if (-not $Config.Datacenter -or ($AzureRegionList | Where-Object { $_.Id -eq $Config.Datacenter }).Count -eq 0) {
        Add-ApplicationLog -Module "Azure" -Message "Azure Validate-AzureCredentials: Invalid Datacenter '$($Config.Datacenter)'" -Level "WARNING"
        return $false
    }
    # Attempt a real API call to Azure TTS endpoint
    $endpoint = "https://$($Config.Datacenter).tts.speech.microsoft.com/cognitiveservices/v1"
    $headers = @{
        'Ocp-Apim-Subscription-Key' = $Config.ApiKey
        'Content-Type' = 'application/ssml+xml'
        'X-Microsoft-OutputFormat' = 'audio-16khz-32kbitrate-mono-mp3'
        'User-Agent' = 'Copilot-Validation'
    }
    $ssml = "<speak version='1.0' xml:lang='en-US'><voice xml:lang='en-US' name='en-US-JennyNeural'>Test</voice></speak>"
    Add-ApplicationLog -Module "Azure" -Message "Testing Azure API - Endpoint: $endpoint" -Level "DEBUG"
    try {
        $response = Invoke-WebRequest -Uri $endpoint -Method Post -Headers $headers -Body $ssml -TimeoutSec 10
        if ($response.Content -is [byte[]] -and $response.Content.Length -gt 0) {
            Add-ApplicationLog -Module "Azure" -Message "Azure API test successful - received $($response.Content.Length) bytes" -Level "INFO"
            return $true
        } else {
            $responseType = if ($response.Content) { $response.Content.GetType().FullName } else { "null" }
            $responseLength = if ($response.Content -is [byte[]]) { $response.Content.Length } else { "N/A" }
            Add-ApplicationLog -Module "Azure" -Message "Azure API test failed - Response type: $responseType, Length: $responseLength, Status: $($response.StatusCode)" -Level "ERROR"
            return $false
        }
    } catch {
        $errorDetails = "Exception: $($_.Exception.Message)"
        if ($_.Exception.Response) {
            try {
                $responseStream = $_.Exception.Response.GetResponseStream()
                $reader = New-Object System.IO.StreamReader($responseStream)
                $responseBody = $reader.ReadToEnd()
                $reader.Close()
                $responseStream.Close()
                if ($responseBody) {
                    $errorDetails += " | Azure Response: $responseBody"
                    try {
                        $jsonError = $responseBody | ConvertFrom-Json
                        if ($jsonError.error) {
                            $errorDetails += " | Error Code: $($jsonError.error.code) | Message: $($jsonError.error.message)"
                        }
                    } catch {}
                }
            } catch {}
        }
        Add-ApplicationLog -Module "Azure" -Message "Azure API test failed - $errorDetails" -Level "ERROR"
        return $false
    }
}

# Session-level cache for Azure voice options
$AzureVoiceOptionsCache = $null

function Get-AzureVoiceOptions {
	param(
		[Parameter(Mandatory=$true)][hashtable]$Config
	)
	# Return cached voice options if available
	if ($null -ne $script:AzureVoiceOptionsCache) {
		return $script:AzureVoiceOptionsCache
	}
	
	# Fetch voice options from Azure API
	try {
		$endpoint = "https://$($Config.Datacenter).tts.speech.microsoft.com/cognitiveservices/voices/list"
		$headers = @{
			'Ocp-Apim-Subscription-Key' = $Config.ApiKey
		}
		$response = Invoke-RestMethod -Uri $endpoint -Method Get -Headers $headers
		$script:AzureVoiceOptionsCache = $response
		return $response
	} catch {
		Add-ApplicationLog -Module "Azure" -Message "Failed to fetch voice options: $($_.Exception.Message)" -Level "ERROR"
		return @()
	}
}

function Invoke-AzureTTS {
	param(
		[Parameter(Mandatory=$true)][string]$Text,
		[Parameter(Mandatory=$true)][hashtable]$Config
	)
	
	$endpoint = "https://$($Config.Datacenter).tts.speech.microsoft.com/cognitiveservices/v1"
	$headers = @{
		'Ocp-Apim-Subscription-Key' = $Config.ApiKey
		'Content-Type' = 'application/ssml+xml'
		'X-Microsoft-OutputFormat' = 'audio-16khz-32kbitrate-mono-mp3'
		'User-Agent' = 'PowerShell-TTS'
	}
	
	$voice = if ($Config.Voice) { $Config.Voice } else { "en-US-JennyNeural" }
	$rate = if ($Config.Rate) { $Config.Rate } else { 1.0 }
	$pitch = if ($Config.Pitch) { $Config.Pitch } else { 0 }
	$volume = if ($Config.Volume) { $Config.Volume } else { 100 }
	
	$ssml = @"
<speak version='1.0' xml:lang='en-US'>
	<voice xml:lang='en-US' name='$voice'>
		<prosody rate='$rate' pitch='${pitch}Hz' volume='$volume'>
			$Text
		</prosody>
	</voice>
</speak>
"@
	
	try {
		$response = Invoke-WebRequest -Uri $endpoint -Method Post -Headers $headers -Body $ssml -TimeoutSec 30
		if ($response.Content -is [byte[]] -and $response.Content.Length -gt 0) {
			return @{
				Success = $true
				AudioData = $response.Content
				Format = "mp3"
			}
		} else {
			return @{
				Success = $false
				Message = "No audio data received"
			}
		}
	} catch {
		$errorDetails = "Exception: $($_.Exception.Message)"
		if ($_.Exception.Response) {
			try {
				$responseStream = $_.Exception.Response.GetResponseStream()
				$reader = New-Object System.IO.StreamReader($responseStream)
				$responseBody = $reader.ReadToEnd()
				$reader.Close()
				$responseStream.Close()
				if ($responseBody) {
					$errorDetails += " | Azure Response: $responseBody"
					try {
						$jsonError = $responseBody | ConvertFrom-Json
						if ($jsonError.error) {
							$errorDetails += " | Error Code: $($jsonError.error.code) | Message: $($jsonError.error.message)"
						}
					} catch {}
				}
			} catch {}
		}
		Add-ApplicationLog -Module "Azure" -Message "Azure TTS failed: $errorDetails" -Level "ERROR"
		return @{
			Success = $false
			Message = $errorDetails
			ErrorCode = $_.Exception.HResult
		}
	}
}

function Get-AzureCapabilities {
	return @{
		MaxTextLength = 5000
		SupportedFormats = @("mp3", "wav", "ogg")
		SupportsSSML = $true
		SupportsNeuralVoices = $true
		RateLimits = @{
			RequestsPerSecond = 20
			CharactersPerMonth = 500000
		}
	}
}

function GetProviderSetupFields {
	return @(
		@{
			Name = "ApiKey"
			Label = "API Key"
			Type = "Password"
			Required = $true
			Validation = '^[a-f0-9]{32}$|^[A-Za-z0-9+/=]{88}$'
		},
		@{
			Name = "Datacenter"
			Label = "Region"
			Type = "ComboBox"
			Required = $true
			Options = $AzureRegionList
		},
		@{
			Name = "Endpoint"
			Label = "Endpoint URL"
			Type = "TextBox"
			Required = $false
		}
	)
}

function ValidateProviderCredentials {
	param($Config)
	return (Test-AzureCredentials -Config $Config)
}

class AzureTTSProvider : TTSProvider {
	AzureTTSProvider([hashtable]$config = $null) {
		if ($null -eq $config) { $config = @{} }
		$this.Name = "Azure Cognitive Services"
		$this.Configuration = $config
		$this.Capabilities = @{
			MaxTextLength = 5000
			SupportedFormats = @("mp3", "wav", "ogg")
			SupportsSSML = $true
			SupportsNeuralVoices = $true
			RateLimits = @{
				RequestsPerSecond = 20
				CharactersPerMonth = 500000
			}
		}
	}
	
	[hashtable] ProcessTTS([string]$text, [hashtable]$options) {
		return Invoke-AzureTTS -Text $text -Config $options
	}
	
	[bool] ValidateConfiguration([hashtable]$config) {
		$required = @("ApiKey", "Datacenter")
		foreach ($key in $required) {
			if (-not $config.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($config[$key])) {
				return $false
			}
		}
		if ($config.ApiKey.Length -lt 32) {
			return $false
		}
		return $true
	}
	
	[hashtable] ShowConfigurationDialog([hashtable]$currentConfig) {
		Add-ApplicationLog -Module "Azure" -Message "Showing Azure configuration Dialogue (external XAML)" -Level "INFO"
		try {
			# Load PresentationFramework if not already loaded
			Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
			Add-Type -AssemblyName PresentationCore -ErrorAction SilentlyContinue
			Add-Type -AssemblyName WindowsBase -ErrorAction SilentlyContinue

			# Path to XAML file (main config dialog)
			$xamlPath = Join-Path $PSScriptRoot '..\..\XAML\AzureConfigDialog.xaml'
			if (-not (Test-Path $xamlPath)) {
				throw "AzureConfigDialog.xaml not found at $xamlPath"
			}
			
			$xamlContent = Get-Content $xamlPath -Raw
			$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
			$xamlReaderType = 'Windows.Markup.XamlReader' -as [type]
			$window = $xamlReaderType::Load($reader)
			$reader.Close()

			# Get all control references FIRST
			$apiKeyBox = $window.FindName("ApiKeyBox")
			$regionCombo = $window.FindName("RegionCombo")
			$endpointBox = $window.FindName("EndpointBox")
			$testStatus = $window.FindName("TestStatus")
			$testBtn = $window.FindName("TestConnectionBtn")
			$saveBtn = $window.FindName("SaveButton")
			$cancelBtn = $window.FindName("CancelButton")

			# Set up region ComboBox population if not already populated
			if ($regionCombo -and $regionCombo.Items.Count -eq 0) {
				foreach ($region in $AzureRegionList) {
					$item = New-Object System.Windows.Controls.ComboBoxItem
					$item.Content = "$($region.Id) ($($region.Name))"
					$item.Tag = $region.Id
					$regionCombo.Items.Add($item) | Out-Null
				}
			}

			# Populate controls from currentConfig
			if ($currentConfig) {
				if ($currentConfig.ApiKey -and $apiKeyBox) { $apiKeyBox.Text = $currentConfig.ApiKey }
				if ($currentConfig.Datacenter -and $regionCombo) {
					foreach ($item in $regionCombo.Items) {
						if ($item.Tag -eq $currentConfig.Datacenter) { 
							$regionCombo.SelectedItem = $item
							break 
						}
					}
				}
				if ($endpointBox -and $currentConfig.Endpoint) { 
					$endpointBox.Text = $currentConfig.Endpoint 
				}
			}

			# Default to uksouth if nothing selected
			if ($regionCombo -and -not $regionCombo.SelectedItem -and $regionCombo.Items.Count -gt 0) {
				foreach ($item in $regionCombo.Items) {
					if ($item.Tag -eq 'uksouth') { 
						$regionCombo.SelectedItem = $item
						break 
					}
				}
				if (-not $regionCombo.SelectedItem) { 
					$regionCombo.SelectedIndex = 0 
				}
			}

			# Update endpoint when region changes
			if ($regionCombo) {
				$regionCombo.add_SelectionChanged({
					param($senderObj, $eventArgs)
					$combo = $senderObj
					if ($combo.SelectedItem -and $combo.SelectedItem.Tag -and $endpointBox) {
						$endpointBox.Text = "https://$($combo.SelectedItem.Tag).tts.speech.microsoft.com/cognitiveservices/v1"
					}
				}.GetNewClosure())
			}
			
			# Trigger initial endpoint update
			if ($regionCombo -and $regionCombo.SelectedItem -and $regionCombo.SelectedItem.Tag -and $endpointBox) {
				$endpointBox.Text = "https://$($regionCombo.SelectedItem.Tag).tts.speech.microsoft.com/cognitiveservices/v1"
			}

			# Test Connection button handler
			if ($testBtn) {
				$testBtn.add_Click({
					$testStatus.Text = "Testing..."
					$testStatus.Foreground = "#FFFFFF00"
					$apiKey = $apiKeyBox.Text.Trim()
					$region = if ($regionCombo.SelectedItem) { $regionCombo.SelectedItem.Tag } else { "uksouth" }
					
					if ([string]::IsNullOrWhiteSpace($apiKey)) {
						$testStatus.Text = "❌ Please enter an API Key"
						$testStatus.Foreground = "#FFFF0000"
						return
					}
					
					$testResult = Test-AzureCredentials -Config @{ ApiKey = $apiKey; Datacenter = $region }
					
					if ($testResult) {
						$testStatus.Text = "✓ Connection successful!"
						$testStatus.Foreground = "#FF28A745"
					} else {
						$testStatus.Text = "❌ Connection failed - check credentials"
						$testStatus.Foreground = "#FFFF0000"
					}
				}.GetNewClosure())
			}

			# Save button handler
			if ($saveBtn) {
				$saveBtn.add_Click({
					$apiKey = $apiKeyBox.Text.Trim()
					$region = if ($regionCombo.SelectedItem) { $regionCombo.SelectedItem.Tag } else { "uksouth" }
					$endpoint = $endpointBox.Text
					
					if ([string]::IsNullOrWhiteSpace($apiKey)) {
						$testStatus.Text = "❌ Please enter an API Key before saving"
						$testStatus.Foreground = "#FFFF0000"
						return
					}
					
					$window.Tag = @{
						Success = $true
						ApiKey = $apiKey
						Datacenter = $region
						Endpoint = $endpoint
					}
					$window.DialogResult = $true
					$window.Close()
				}.GetNewClosure())
			}

			# Cancel button handler
			if ($cancelBtn) {
				$cancelBtn.add_Click({
					$window.Tag = @{ Success = $false }
					$window.DialogResult = $false
					$window.Close()
				}.GetNewClosure())
			}

			# Show Dialogue and get result
			$DialogResult = $window.ShowDialog()
			Add-ApplicationLog -Module "Azure" -Message "Dialog closed, DialogResult=$DialogResult, Tag=$($window.Tag | ConvertTo-Json -Compress)" -Level "DEBUG"
			
			if ($window.Tag -and $window.Tag.Success) {
				Add-ApplicationLog -Module "Azure" -Message "Returning successful config: $($window.Tag | ConvertTo-Json -Compress)" -Level "INFO"
				return $window.Tag
			} else {
				Add-ApplicationLog -Module "Azure" -Message "Returning failed config" -Level "INFO"
				return @{ Success = $false }
			}
		} catch {
			Add-ApplicationLog -Module "Azure" -Message "Error in ShowConfigurationDialog: $($_.Exception.Message)" -Level "ERROR"
			return @{ Success = $false; Error = $_.Exception.Message }
		}
	}
}

function New-AzureTTSProviderInstance {
	<#
	.SYNOPSIS
	Factory function to create an AzureTTSProvider instance
	#>
	param([hashtable]$config = $null)
	
	return [AzureTTSProvider]::new($config)
}

function Get-TTSProviderInfo {
    [PSCustomObject]@{
        Name        = 'MicrosoftAzure'
        DisplayName = 'Microsoft Azure'
        Description = 'Microsoft Azure Cognitive Services TTS'
    }
}

# Centralised Azure region list for reuse
$AzureRegionList = @(
    @{ Id = 'australiacentral'; Name = 'Australia Central' },
    @{ Id = 'australiaeast'; Name = 'Australia East' },
    @{ Id = 'brazilsouth'; Name = 'Brazil South' },
    @{ Id = 'canadacentral'; Name = 'Canada Central' },
    @{ Id = 'canadaeast'; Name = 'Canada East' },
    @{ Id = 'centralus'; Name = 'Central US' },
    @{ Id = 'eastasia'; Name = 'East Asia' },
    @{ Id = 'eastus'; Name = 'East US' },
    @{ Id = 'eastus2'; Name = 'East US 2' },
    @{ Id = 'francecentral'; Name = 'France Central' },
    @{ Id = 'germanywestcentral'; Name = 'Germany West Central' },
    @{ Id = 'japaneast'; Name = 'Japan East' },
    @{ Id = 'japanwest'; Name = 'Japan West' },
    @{ Id = 'koreacentral'; Name = 'Korea Central' },
    @{ Id = 'northeurope'; Name = 'North Europe' },
    @{ Id = 'southcentralus'; Name = 'South Central US' },
    @{ Id = 'southeastasia'; Name = 'Southeast Asia' },
    @{ Id = 'uksouth'; Name = 'UK South' },
    @{ Id = 'ukwest'; Name = 'UK West' },
    @{ Id = 'westeurope'; Name = 'West Europe' },
    @{ Id = 'westus'; Name = 'West US' },
    @{ Id = 'westus2'; Name = 'West US 2' },
    @{ Id = 'westus3'; Name = 'West US 3' }
)

function ShowAdvancedVoiceDialog {
	<#
	.SYNOPSIS
	Shows the Advanced Voice Options dialogue for Microsoft Azure.
	.DESCRIPTION
	Loads the advanced voice options XAML dialog, allowing the user to set advanced parameters such as Rate, Pitch, SSML, Style, and Volume.
	.PARAMETER CurrentConfig
	The current configuration hashtable to pre-populate the dialog.
	.OUTPUTS
	Hashtable with advanced settings, or @{ Success = $false } on cancel/error.
	#>
    param([hashtable]$CurrentConfig)
    try {
        Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
		$xamlPath = Join-Path $PSScriptRoot '..\..\XAML\AzureAdvancedVoiceDialog.xaml'
        $xamlContent = Get-Content $xamlPath -Raw
        $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xamlContent))
        $window = [Windows.Markup.XamlReader]::Load($reader)
        $reader.Close()
        
        $rateSlider = $window.FindName("RateSlider")
        $pitchSlider = $window.FindName("PitchSlider")
        $ssmlCheck = $window.FindName("SSMLCheck")
        $styleBox = $window.FindName("StyleBox")
        $volumeSlider = $window.FindName("VolumeSlider")
        $saveBtn = $window.FindName("SaveBtn")
        $cancelBtn = $window.FindName("CancelBtn")
        
        if ($CurrentConfig) {
            if ($CurrentConfig["Rate"]) { $rateSlider.Value = [double]$CurrentConfig["Rate"] }
            if ($CurrentConfig["Pitch"]) { $pitchSlider.Value = [double]$CurrentConfig["Pitch"] }
            if ($null -ne $CurrentConfig["SSML"]) { $ssmlCheck.IsChecked = [bool]$CurrentConfig["SSML"] }
            if ($CurrentConfig["Style"] -and $styleBox.Items.Contains($CurrentConfig["Style"])) { 
				$styleBox.SelectedItem = $CurrentConfig["Style"] 
			}
            if ($CurrentConfig["Volume"]) { $volumeSlider.Value = [double]$CurrentConfig["Volume"] }
        }
        
        $window.Tag = $null
        
        $saveBtn.Add_Click({
            $window.Tag = @{
                Rate = [math]::Round($rateSlider.Value, 2)
                Pitch = [math]::Round($pitchSlider.Value, 0)
                SSML = $ssmlCheck.IsChecked
                Style = $styleBox.SelectedItem
                Volume = [math]::Round($volumeSlider.Value, 0)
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
        Add-ApplicationLog -Module "Azure" -Message ("ShowAdvancedVoiceDialog error: {0} {1}" -f $_.Exception.Message, $_.ScriptStackTrace) -Level "ERROR"
        return @{ Success = $false; Error = $_.Exception.Message }
    }
}

# Export all public functions and variables
Export-ModuleMember -Variable 'ProviderOptimisationSettings', 'AzureRegionList' -Function 'ApplyConfigurationToGUI', 'Test-AzureCredentials', 'GetProviderSetupFields', 'Get-AzureVoiceOptions', 'Invoke-AzureTTS', 'Get-AzureCapabilities', 'ShowAdvancedVoiceDialog', 'New-AzureTTSProviderInstance', 'Get-TTSProviderInfo', 'ValidateProviderCredentials'