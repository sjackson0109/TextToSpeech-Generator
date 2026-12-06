# Providers.psm1 - discovers, loads and hands out TTS provider instances.
#
# Each *.psm1 in ..\providers is a provider. Its file name is the canonical provider name
# (e.g. 'Azure'), and it must export New-<Name>TTSProviderInstance returning a [TTSProvider].

if (-not (Get-Module -Name 'Logging')) {
    Import-Module (Join-Path $PSScriptRoot 'Logging.psm1')
}

$script:ProvidersPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'providers'

# Name -> @{ ModuleName; ModulePath; Module; Instance; Status; Error; LoadedAt }
$script:LoadedProviders = [ordered]@{}

function Write-ProvidersLog {
    param([string]$Message, [string]$Level = 'INFO')
    Add-ApplicationLog -Module 'Providers' -Message $Message -Level $Level
}

function Import-TTSProviderModule {
    <#
    .SYNOPSIS
    Imports one provider module and creates its instance.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ProviderPath,
        [string]$ProviderName
    )
    if (-not $ProviderName) { $ProviderName = [System.IO.Path]::GetFileNameWithoutExtension($ProviderPath) }
    $entry = @{
        ModuleName = $ProviderName
        ModulePath = $ProviderPath
        Module     = $null
        Instance   = $null
        Status     = 'Not Loaded'
        Error      = $null
        LoadedAt   = Get-Date
    }
    try {
        $module = Import-Module $ProviderPath -Force -Global -PassThru -ErrorAction Stop -WarningAction SilentlyContinue
        $entry.Module = $module
        $factoryName = "New-$($ProviderName)TTSProviderInstance"
        if (-not $module.ExportedFunctions.ContainsKey($factoryName)) {
            throw "module does not export $factoryName"
        }
        $entry.Instance = & $module.ExportedFunctions[$factoryName]
        $entry.Status = 'Loaded'
        Write-ProvidersLog -Message "Loaded provider: $ProviderName"
        $script:LoadedProviders[$ProviderName] = $entry
        return $true
    } catch {
        $entry.Status = 'Error'
        $entry.Error = $_.Exception.Message
        $script:LoadedProviders[$ProviderName] = $entry
        Write-ProvidersLog -Message "Failed to load provider $ProviderName from $ProviderPath : $($_.Exception.Message)" -Level 'ERROR'
        return $false
    }
}

function Initialize-TTSProviders {
    <#
    .SYNOPSIS
    Discovers and loads every provider module. Safe to call again to reload.
    #>
    Write-ProvidersLog -Message "Loading TTS providers from $script:ProvidersPath"
    $script:LoadedProviders = [ordered]@{}
    if (-not (Test-Path -LiteralPath $script:ProvidersPath)) {
        Write-ProvidersLog -Message "Providers folder not found: $script:ProvidersPath" -Level 'ERROR'
        return @{ LoadedCount = 0; FailedCount = 0; Providers = @() }
    }
    $loaded = 0
    $failed = 0
    $files = Get-ChildItem -LiteralPath $script:ProvidersPath -Filter '*.psm1' -File | Where-Object { $_.Name -notmatch '^DECOM-' } | Sort-Object Name
    foreach ($file in $files) {
        if (Import-TTSProviderModule -ProviderPath $file.FullName -ProviderName $file.BaseName) { $loaded++ } else { $failed++ }
    }
    Write-ProvidersLog -Message "TTS providers loaded: $loaded, failed: $failed"
    return @{ LoadedCount = $loaded; FailedCount = $failed; Providers = @($script:LoadedProviders.Keys) }
}

function Get-AvailableProviders {
    <#
    .SYNOPSIS
    Returns one row per provider: Name, DisplayName, Description, Status, ModulePath, Error.
    #>
    foreach ($name in $script:LoadedProviders.Keys) {
        $entry = $script:LoadedProviders[$name]
        $displayName = $name
        $description = ''
        if ($entry.Instance) {
            $info = $entry.Instance.GetProviderInfo()
            if ($info.DisplayName) { $displayName = $info.DisplayName }
            $description = $info.Description
        }
        [PSCustomObject]@{
            Name        = $name
            DisplayName = $displayName
            Description = $description
            Status      = $entry.Status
            ModulePath  = $entry.ModulePath
            Error       = $entry.Error
        }
    }
}

function Get-AvailableTTSProviders {
    <#
    .SYNOPSIS
    Returns the names of providers that loaded successfully.
    #>
    return @($script:LoadedProviders.Keys | Where-Object { $script:LoadedProviders[$_].Instance } | Sort-Object)
}

function Get-TTSProvider {
    <#
    .SYNOPSIS
    Returns the provider instance for a name (case-insensitive), or $null.
    #>
    param([Parameter(Mandatory = $true)][string]$ProviderName)
    foreach ($name in $script:LoadedProviders.Keys) {
        if ($name -eq $ProviderName) { return $script:LoadedProviders[$name].Instance }
    }
    Write-ProvidersLog -Message "Provider not found: $ProviderName" -Level 'WARNING'
    return $null
}

function Register-TTSProvider {
    <#
    .SYNOPSIS
    Registers a provider instance created outside the providers folder (used by tests and extensions).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ProviderName,
        [Parameter(Mandatory = $true)]$Instance
    )
    $script:LoadedProviders[$ProviderName] = @{
        ModuleName = $ProviderName; ModulePath = $null; Module = $null
        Instance = $Instance; Status = 'Loaded'; Error = $null; LoadedAt = Get-Date
    }
    Write-ProvidersLog -Message "Registered TTS provider: $ProviderName"
}

function Test-TTSProviderCapabilities {
    <#
    .SYNOPSIS
    Reports each provider's load status and whether it has enough configuration to run.
    #>
    $results = [ordered]@{}
    foreach ($name in $script:LoadedProviders.Keys) {
        $entry = $script:LoadedProviders[$name]
        if (-not $entry.Instance) {
            $results[$name] = @{ Status = 'Error'; Message = $entry.Error }
            continue
        }
        $validation = $entry.Instance.ValidateConfiguration($entry.Instance.Configuration)
        $results[$name] = @{
            Status       = if ($validation.IsValid) { 'Available' } else { 'Not Configured' }
            Capabilities = $entry.Instance.GetProviderInfo()
            Message      = ($validation.Errors -join '; ')
        }
    }
    return $results
}

function Get-ProviderStatus {
    $details = @{}
    foreach ($name in $script:LoadedProviders.Keys) {
        $entry = $script:LoadedProviders[$name]
        $details[$name] = @{ Status = $entry.Status; Error = $entry.Error; ModulePath = $entry.ModulePath; LoadedAt = $entry.LoadedAt }
    }
    return @{
        TotalProviders  = $script:LoadedProviders.Count
        LoadedProviders = Get-AvailableTTSProviders
        ProviderDetails = $details
    }
}

function Show-ProviderConfiguration {
    <#
    .SYNOPSIS
    Opens the configuration dialog for a provider and stores the result on its instance.
    #>
    param([Parameter(Mandatory = $true)][string]$Provider)
    $instance = Get-TTSProvider -ProviderName $Provider
    if (-not $instance) { return @{ Success = $false; Error = "Provider '$Provider' is not loaded" } }
    $result = $instance.ShowConfigurationDialog($instance.Configuration)
    if ($result.Success) {
        foreach ($key in $result.Keys) { if ($key -ne 'Success') { $instance.Configuration[$key] = $result[$key] } }
    }
    return $result
}

# Load providers when the module is imported
$initResult = Initialize-TTSProviders
if ($initResult.LoadedCount -eq 0) {
    Write-ProvidersLog -Message "No provider modules could be loaded from $script:ProvidersPath" -Level 'WARNING'
}

Export-ModuleMember -Function @(
    'Initialize-TTSProviders',
    'Import-TTSProviderModule',
    'Get-AvailableProviders',
    'Get-AvailableTTSProviders',
    'Get-TTSProvider',
    'Register-TTSProvider',
    'Test-TTSProviderCapabilities',
    'Get-ProviderStatus',
    'Show-ProviderConfiguration'
)
