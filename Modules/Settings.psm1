# Settings.psm1 - reads and writes config.json, keeping secrets encrypted.
#
# Secrets (API keys, secret keys, tokens) are encrypted with Windows DPAPI for the current user
# and stored as "dpapi:<data>". Only the same Windows user on the same machine can decrypt them.
# Plain-text secrets found in older files are read once and re-saved encrypted.

$script:SettingsVersion = '4.0'
$script:SecretPrefix = 'dpapi:'
$script:SecretKeyPattern = '(?i)(apikey|api_key|secret|token|password)'

# Older names used for the same provider in previous versions and config files
$script:ProviderAliases = @{
    'azure'                    = 'Azure'
    'microsoft azure'          = 'Azure'
    'microsoftazure'           = 'Azure'
    'azure cognitive services' = 'Azure'
    'aws polly'                = 'AWSPolly'
    'amazon polly'             = 'AWSPolly'
    'awspolly'                 = 'AWSPolly'
    'polly'                    = 'AWSPolly'
    'google cloud'             = 'GoogleCloud'
    'google cloud tts'         = 'GoogleCloud'
    'googlecloud'              = 'GoogleCloud'
    'murf ai'                  = 'MurfAI'
    'murfai'                   = 'MurfAI'
    'elevenlabs'               = 'ElevenLabs'
    'openai'                   = 'OpenAI'
    'telnyx'                   = 'Telnyx'
}

function Register-TTSSettingsSecrets {
    # Tells the logger to mask every secret value in these settings
    param([hashtable]$Settings)
    if (-not (Get-Command -Name Register-LogSecret -ErrorAction SilentlyContinue)) { return }
    foreach ($config in $Settings.Providers.Values) {
        foreach ($key in @($config.Keys)) {
            if ((Test-TTSSecretKey $key) -and $config[$key] -is [string]) { Register-LogSecret -Value $config[$key] }
        }
    }
}

function Test-TTSWindows {
    return [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

function Resolve-TTSProviderName {
    <#
    .SYNOPSIS
    Maps any historical provider name to its canonical name (the provider's file name).
    #>
    param([AllowEmptyString()][AllowNull()][string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $null }
    $key = $Name.Trim().ToLowerInvariant()
    if ($script:ProviderAliases.ContainsKey($key)) { return $script:ProviderAliases[$key] }
    return $Name.Trim()
}

function Test-TTSSecretKey {
    <#
    .SYNOPSIS
    True when a configuration key holds a secret that must be encrypted.
    #>
    param([Parameter(Mandatory = $true)][string]$Key)
    return $Key -match $script:SecretKeyPattern
}

function Protect-TTSSecret {
    # The plain text is the key the user typed; it is converted only to encrypt it with DPAPI.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '')]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$PlainText)
    if ($PlainText -eq '') { return '' }
    if ($PlainText.StartsWith($script:SecretPrefix)) { return $PlainText }
    if (-not (Test-TTSWindows)) { throw 'Encrypted credential storage requires Windows (DPAPI)' }
    $secure = ConvertTo-SecureString -String $PlainText -AsPlainText -Force
    return $script:SecretPrefix + (ConvertFrom-SecureString -SecureString $secure)
}

function Unprotect-TTSSecret {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)
    if (-not $Value.StartsWith($script:SecretPrefix)) { return $Value }
    $secure = ConvertTo-SecureString -String $Value.Substring($script:SecretPrefix.Length)
    $pointer = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

function ConvertTo-TTSPlainHashtable {
    <#
    .SYNOPSIS
    Converts a ConvertFrom-Json object (or dictionary) into nested hashtables.
    #>
    param($InputObject)
    $hash = @{}
    if ($null -eq $InputObject) { return $hash }
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in @($InputObject.Keys)) { $hash[[string]$key] = ConvertTo-TTSPlainValue $InputObject[$key] }
    } else {
        foreach ($property in $InputObject.PSObject.Properties) { $hash[$property.Name] = ConvertTo-TTSPlainValue $property.Value }
    }
    return $hash
}

function ConvertTo-TTSPlainValue {
    param($Value)
    if ($Value -is [System.Management.Automation.PSCustomObject] -or $Value -is [System.Collections.IDictionary]) {
        return ConvertTo-TTSPlainHashtable $Value
    }
    return $Value
}

function New-TTSSettings {
    <#
    .SYNOPSIS
    Returns default settings.
    #>
    $documents = [Environment]::GetFolderPath('MyDocuments')
    if ([string]::IsNullOrEmpty($documents)) { $documents = [Environment]::GetFolderPath('UserProfile') }
    return @{
        ConfigVersion    = $script:SettingsVersion
        SelectedProvider = $null
        Output           = @{
            Directory     = (Join-Path $documents 'TextToSpeech')
            Format        = 'mp3'
            ExistingFiles = 'Overwrite'
        }
        Providers        = @{}
        VoiceOptions     = @{}
    }
}

function Get-TTSSettingsPath {
    <#
    .SYNOPSIS
    Default settings location: config.json next to StartTTS.ps1.
    #>
    return Join-Path (Split-Path $PSScriptRoot -Parent) 'config.json'
}

function Read-TTSSettings {
    <#
    .SYNOPSIS
    Loads settings, migrating older layouts and decrypting secrets.
    .OUTPUTS
    Hashtable as from New-TTSSettings, plus NeedsSave = $true when the file should be re-written
    (older layout or plain-text secrets found).
    #>
    param([string]$Path = (Get-TTSSettingsPath))

    $settings = New-TTSSettings
    $settings.NeedsSave = $false
    $settings.Warnings = @()
    if (-not (Test-Path -LiteralPath $Path)) { return $settings }

    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        $settings.Warnings += "Could not read $Path : $($_.Exception.Message). Using defaults."
        return $settings
    }
    $data = ConvertTo-TTSPlainHashtable $raw

    if ($data.ContainsKey('Providers') -and $data.ConfigVersion -eq $script:SettingsVersion) {
        # Current layout
        $settings.SelectedProvider = Resolve-TTSProviderName $data.SelectedProvider
        if ($data.Output) { foreach ($key in $data.Output.Keys) { $settings.Output[$key] = $data.Output[$key] } }
        foreach ($name in $data.Providers.Keys) { $settings.Providers[(Resolve-TTSProviderName $name)] = ConvertTo-TTSPlainHashtable $data.Providers[$name] }
        if ($data.VoiceOptions) { foreach ($name in $data.VoiceOptions.Keys) { $settings.VoiceOptions[(Resolve-TTSProviderName $name)] = ConvertTo-TTSPlainHashtable $data.VoiceOptions[$name] } }
    } else {
        # Older layouts: GUI save format { Provider, ProviderConfigurations } or Default.json style { Profiles.Default.Providers }
        $settings.NeedsSave = $true
        if ($data.ProviderConfigurations) {
            foreach ($name in $data.ProviderConfigurations.Keys) { $settings.Providers[(Resolve-TTSProviderName $name)] = ConvertTo-TTSPlainHashtable $data.ProviderConfigurations[$name] }
        }
        $legacyProfile = $null
        if ($data.Profiles -and $data.Profiles.Default) { $legacyProfile = $data.Profiles.Default }
        if ($legacyProfile -and $legacyProfile.Providers) {
            foreach ($name in $legacyProfile.Providers.Keys) {
                $canonical = Resolve-TTSProviderName $name
                if (-not $settings.Providers.ContainsKey($canonical)) {
                    $config = ConvertTo-TTSPlainHashtable $legacyProfile.Providers[$name]
                    if ($config.ContainsKey('DefaultVoice') -and -not $config.ContainsKey('Voice')) { $config.Voice = $config.DefaultVoice }
                    $settings.Providers[$canonical] = $config
                }
            }
        }
        $selected = if ($data.Provider) { $data.Provider } elseif ($legacyProfile -and $legacyProfile.SelectedProvider) { $legacyProfile.SelectedProvider } else { $null }
        $settings.SelectedProvider = Resolve-TTSProviderName $selected
        if ($data.OutputPath) { $settings.Output.Directory = $data.OutputPath }
        elseif ($legacyProfile -and $legacyProfile.Processing -and $legacyProfile.Processing.OutputDirectory) { $settings.Output.Directory = $legacyProfile.Processing.OutputDirectory }
    }

    # Decrypt secrets; plain-text secrets mean the file must be re-saved encrypted
    foreach ($name in @($settings.Providers.Keys)) {
        $config = $settings.Providers[$name]
        foreach ($key in @($config.Keys)) {
            $value = $config[$key]
            if (-not ($value -is [string]) -or -not (Test-TTSSecretKey $key) -or $value -eq '') { continue }
            if ($value.StartsWith($script:SecretPrefix)) {
                try { $config[$key] = Unprotect-TTSSecret $value } catch {
                    $config[$key] = ''
                    $settings.Warnings += "Could not decrypt $name $key (saved by another Windows user or machine). Please enter it again."
                }
            } elseif ($value -match '^(demo-|your-)') {
                $config[$key] = ''   # placeholder from the old Default.json
                $settings.NeedsSave = $true
            } else {
                $settings.NeedsSave = $true
            }
        }
    }
    Register-TTSSettingsSecrets -Settings $settings
    return $settings
}

function Save-TTSSettings {
    <#
    .SYNOPSIS
    Writes settings atomically with every secret encrypted. On non-Windows systems secrets are not saved.
    #>
    param(
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [string]$Path = (Get-TTSSettingsPath)
    )
    $canEncrypt = Test-TTSWindows
    Register-TTSSettingsSecrets -Settings $Settings
    $providers = @{}
    foreach ($name in $Settings.Providers.Keys) {
        $out = [ordered]@{}
        $config = $Settings.Providers[$name]
        foreach ($key in ($config.Keys | Sort-Object)) {
            $value = $config[$key]
            if ($value -is [string] -and (Test-TTSSecretKey $key) -and $value -ne '') {
                if ($canEncrypt) { $value = Protect-TTSSecret $value } else { continue }
            }
            $out[$key] = $value
        }
        $providers[$name] = $out
    }
    $document = [ordered]@{
        ConfigVersion    = $script:SettingsVersion
        SelectedProvider = $Settings.SelectedProvider
        Output           = $Settings.Output
        Providers        = $providers
        VoiceOptions     = if ($Settings.VoiceOptions) { $Settings.VoiceOptions } else { @{} }
    }
    $json = $document | ConvertTo-Json -Depth 8
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $directory = [System.IO.Path]::GetDirectoryName($fullPath)
    if ($directory -and -not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
    $temp = "$fullPath.tmp"
    [System.IO.File]::WriteAllText($temp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $temp -Destination $fullPath -Force
    $Settings.NeedsSave = $false
    return $fullPath
}

Export-ModuleMember -Function @(
    'Resolve-TTSProviderName',
    'Test-TTSSecretKey',
    'Protect-TTSSecret',
    'Unprotect-TTSSecret',
    'New-TTSSettings',
    'Get-TTSSettingsPath',
    'Read-TTSSettings',
    'Save-TTSSettings'
)
