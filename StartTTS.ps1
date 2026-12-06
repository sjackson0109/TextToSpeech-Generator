<#
.SYNOPSIS
TextToSpeech Generator - converts text or a CSV script into audio files with a cloud TTS provider.

.DESCRIPTION
With no generation parameters the desktop window opens (Windows only).
With -Text or -InputFile the audio is generated from the command line using the saved settings
(config.json) for the chosen provider, which makes the tool scriptable.

.PARAMETER Provider
Provider for command-line generation, e.g. Azure, AWSPolly, GoogleCloud, OpenAI, ElevenLabs, MurfAI, Telnyx.
Defaults to the provider last selected in the window.

.PARAMETER Text
Text to convert (command-line mode).

.PARAMETER InputFile
CSV with SCRIPT and FILENAME columns, one output file per row (command-line mode). See docs/CSV-FORMAT.md.

.PARAMETER OutputPath
Folder for the audio files, or a file path for -Text. Defaults to the folder in the settings.

.PARAMETER Format
Output format such as mp3 or wav. Defaults to the format in the settings.

.PARAMETER Voice
Voice to use (command-line mode). Defaults to the voice in the settings.

.PARAMETER SkipExisting
Leave existing output files alone instead of overwriting them.

.PARAMETER ConfigPath
Settings file. Defaults to config.json next to this script.

.PARAMETER LogLevel
DEBUG, INFO, WARNING or ERROR. Defaults to INFO.

.PARAMETER ValidateOnly
Load every provider, report whether each is configured, and exit.

.PARAMETER RunTests
Run the unit tests and exit with their result.

.EXAMPLE
.\StartTTS.ps1
Opens the window.

.EXAMPLE
.\StartTTS.ps1 -Provider Azure -Text "Welcome to the service" -OutputPath C:\Audio\welcome.mp3

.EXAMPLE
$env:TTS_OPENAI_APIKEY = '<key>'; .\StartTTS.ps1 -Provider OpenAI -Text "Hello" -OutputPath .\hello.mp3
Settings can come from environment variables named TTS_<PROVIDER>_<SETTING>, which is useful on build
servers and on systems where keys cannot be saved encrypted.

.EXAMPLE
.\StartTTS.ps1 -Provider OpenAI -InputFile .\examples\script.csv -OutputPath C:\Audio -SkipExisting
#>
[CmdletBinding(DefaultParameterSetName = 'Window')]
param(
    [Parameter(ParameterSetName = 'Text', Mandatory = $true)][string]$Text,
    [Parameter(ParameterSetName = 'Csv', Mandatory = $true)][string]$InputFile,
    [Parameter(ParameterSetName = 'Text')][Parameter(ParameterSetName = 'Csv')][string]$Provider,
    [Parameter(ParameterSetName = 'Text')][Parameter(ParameterSetName = 'Csv')][string]$OutputPath,
    [Parameter(ParameterSetName = 'Text')][Parameter(ParameterSetName = 'Csv')][string]$Format,
    [Parameter(ParameterSetName = 'Text')][Parameter(ParameterSetName = 'Csv')][string]$Voice,
    [Parameter(ParameterSetName = 'Text')][Parameter(ParameterSetName = 'Csv')][switch]$SkipExisting,
    [Parameter(ParameterSetName = 'Validate', Mandatory = $true)][switch]$ValidateOnly,
    [Parameter(ParameterSetName = 'Tests', Mandatory = $true)][switch]$RunTests,
    [string]$ConfigPath,
    [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')][string]$LogLevel = 'INFO'
)

$ErrorActionPreference = 'Stop'
$mode = $PSCmdlet.ParameterSetName

if ($mode -eq 'Tests') {
    & (Join-Path $PSScriptRoot 'Tests/RunTests.ps1')
    exit $LASTEXITCODE
}

$isWindowsHost = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

# The window needs an STA thread. Windows PowerShell uses STA by default; restart in STA if needed.
if ($mode -eq 'Window' -and $isWindowsHost -and [System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $arguments = @('-NoProfile', '-STA', '-File', $PSCommandPath)
    foreach ($entry in $PSBoundParameters.GetEnumerator()) { $arguments += @("-$($entry.Key)", [string]$entry.Value) }
    $process = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $arguments -Wait -PassThru -NoNewWindow
    exit $process.ExitCode
}

$modules = Join-Path $PSScriptRoot 'Modules'
Import-Module (Join-Path $modules 'Logging.psm1') -Global -Force
$logPath = Join-Path $PSScriptRoot 'application.log'
New-LoggingSystem -LogPath $logPath -Level $LogLevel -NoConsole
foreach ($name in @('Settings', 'Generation', 'Providers')) {
    Import-Module (Join-Path $modules "$name.psm1") -Global -Force
}
if (-not $ConfigPath) { $ConfigPath = Get-TTSSettingsPath }

function Write-Console {
    param([string]$Message, [string]$Level = 'INFO')
    Add-ApplicationLog -Module 'StartTTS' -Message $Message -Level $Level
    $colour = @{ DEBUG = 'DarkGray'; INFO = 'Gray'; WARNING = 'Yellow'; ERROR = 'Red' }[$Level]
    if (-not $colour) { $colour = 'Gray' }
    Write-Host $Message -ForegroundColor $colour
}

Add-ApplicationLog -Module 'StartTTS' -Message "Starting ($mode mode, PowerShell $($PSVersionTable.PSVersion))"
$null = Initialize-TTSProviders

switch ($mode) {
    'Window' {
        if (-not $isWindowsHost) {
            Write-Console 'The window needs Windows. On other systems use -Text or -InputFile (see Get-Help .\StartTTS.ps1).' 'ERROR'
            exit 1
        }
        Import-Module (Join-Path $modules 'GUI.psm1') -Global -Force
        try {
            Show-TTSMainWindow -SettingsPath $ConfigPath -LogPath $logPath
        } catch {
            Write-Console "The window failed: $($_.Exception.Message)" 'ERROR'
            Add-ApplicationLog -Module 'StartTTS' -Message $_.ScriptStackTrace -Level 'DEBUG'
            exit 1
        }
        exit 0
    }

    'Validate' {
        $settings = Read-TTSSettings -Path $ConfigPath
        foreach ($warning in $settings.Warnings) { Write-Console $warning 'WARNING' }
        $failed = 0
        foreach ($row in (Get-AvailableProviders)) {
            if ($row.Status -ne 'Loaded') {
                Write-Console ("{0,-12} failed to load: {1}" -f $row.Name, $row.Error) 'ERROR'
                $failed++
                continue
            }
            $instance = Get-TTSProvider -ProviderName $row.Name
            $config = if ($settings.Providers.ContainsKey($row.Name)) { $settings.Providers[$row.Name] } else { @{} }
            $validation = $instance.ValidateConfiguration($config)
            if ($validation.IsValid) { Write-Console ("{0,-12} configured" -f $row.Name) }
            else { Write-Console ("{0,-12} not configured: {1}" -f $row.Name, ($validation.Errors -join '; ')) 'WARNING' }
        }
        exit ([int]($failed -gt 0))
    }

    default {
        # Command-line generation
        $settings = Read-TTSSettings -Path $ConfigPath
        foreach ($warning in $settings.Warnings) { Write-Console $warning 'WARNING' }
        $providerName = Resolve-TTSProviderName $(if ($Provider) { $Provider } else { $settings.SelectedProvider })
        if (-not $providerName) { Write-Console 'Choose a provider with -Provider (or select one in the window first).' 'ERROR'; exit 2 }
        $instance = Get-TTSProvider -ProviderName $providerName
        if (-not $instance) {
            Write-Console "Unknown provider '$providerName'. Available: $((Get-AvailableTTSProviders) -join ', ')" 'ERROR'
            exit 2
        }
        $providerName = $instance.Name
        if ($settings.Providers.ContainsKey($providerName)) { $instance.Configuration = $settings.Providers[$providerName].Clone() }
        # Environment variables override saved settings, e.g. TTS_OPENAI_APIKEY or TTS_AZURE_REGION
        $prefix = "TTS_$($providerName.ToUpperInvariant())_"
        foreach ($variable in (Get-ChildItem Env: | Where-Object { $_.Name.ToUpperInvariant().StartsWith($prefix) })) {
            $setting = $variable.Name.Substring($prefix.Length)
            $existing = @($instance.Configuration.Keys) | Where-Object { $_ -eq $setting } | Select-Object -First 1
            if ($existing) { $setting = $existing }
            $instance.Configuration[$setting] = $variable.Value
            if (Test-TTSSecretKey $setting) { Register-LogSecret -Value $variable.Value }
        }
        $validation = $instance.ValidateConfiguration($instance.Configuration)
        if (-not $validation.IsValid) {
            Write-Console ("$providerName is not configured: " + ($validation.Errors -join '; ') + '. Configure it in the window first.') 'ERROR'
            exit 2
        }

        $options = @{}
        if ($settings.VoiceOptions.ContainsKey($providerName)) { $options = $settings.VoiceOptions[$providerName].Clone() }
        if ($Voice) { $options.Voice = $Voice }
        if (-not $Format) { $Format = if ($settings.Output.Format) { $settings.Output.Format } else { 'mp3' } }
        if ($PSBoundParameters.ContainsKey('Format')) { $options.Format = $Format }
        $extension = $Format.Split('_')[0].ToLowerInvariant()
        if (-not $OutputPath) { $OutputPath = $settings.Output.Directory }

        if ($mode -eq 'Csv') {
            $rows = @(Import-TTSScript -Path $InputFile)
            $jobs = @(New-TTSJobList -Rows $rows -OutputDirectory $OutputPath -Extension $extension)
        } else {
            $outputExtension = [System.IO.Path]::GetExtension($OutputPath).TrimStart('.')
            if ($outputExtension) {
                $directory = Split-Path $OutputPath -Parent
                if (-not $directory) { $directory = (Get-Location).Path }
                $name = [System.IO.Path]::GetFileNameWithoutExtension($OutputPath)
                if (-not $PSBoundParameters.ContainsKey('Format')) { $extension = $outputExtension.ToLowerInvariant() }
            } else {
                $directory = $OutputPath
                $name = 'speech_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
            }
            $jobs = @(New-TTSJobList -Rows @([PSCustomObject]@{ Row = 1; Text = $Text; FileName = $name }) -OutputDirectory $directory -Extension $extension)
        }

        $state = New-TTSGenerationState -Total $jobs.Count
        $existing = if ($SkipExisting) { 'Skip' } else { 'Overwrite' }
        Write-Console "Generating $($jobs.Count) file(s) with $($instance.DisplayName)"
        $summary = Invoke-TTSBatch -Provider $instance -Jobs $jobs -Options $options -ExistingFiles $existing -State $state 6>$null
        foreach ($message in (Receive-TTSStateMessages -State $state)) {
            if ($message.Level -ne 'DEBUG') { Write-Host ("  " + $message.Message) -ForegroundColor $(if ($message.Level -eq 'ERROR') { 'Red' } elseif ($message.Level -eq 'WARNING') { 'Yellow' } else { 'Gray' }) }
        }
        exit ([int]($summary.Failed -gt 0))
    }
}
