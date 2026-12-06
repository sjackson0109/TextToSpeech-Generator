# Test runner for TextToSpeech Generator (Pester 5)
# Usage: .\Tests\RunTests.ps1 [-TestSuites Unit,Integration] [-GenerateReport] [-CI]

[CmdletBinding()]
param(
    [string[]]$TestSuites = @('Unit'),
    [string]$OutputPath = (Join-Path $PSScriptRoot 'TestResults'),
    [switch]$GenerateReport,
    [switch]$CI
)

$ErrorActionPreference = 'Stop'

$pester = Get-Module -Name Pester -ListAvailable | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester -or $pester.Version -lt [version]'5.5.0') {
    Write-Host 'Pester 5.5 or later is required. Install it with:' -ForegroundColor Yellow
    Write-Host '  Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser -Force -SkipPublisherCheck' -ForegroundColor Yellow
    exit 2
}
Import-Module Pester -MinimumVersion 5.5.0 -Force

$paths = foreach ($suite in $TestSuites) {
    $suitePath = Join-Path $PSScriptRoot $suite
    if (Test-Path $suitePath) { $suitePath } else { Write-Warning "Test suite folder not found: $suitePath" }
}
if (-not $paths) {
    Write-Host 'No test suites to run.' -ForegroundColor Red
    exit 2
}

$config = New-PesterConfiguration
$config.Run.Path = @($paths)
$config.Run.PassThru = $true
$config.Output.Verbosity = if ($CI) { 'Detailed' } else { 'Normal' }
if ($GenerateReport -or $CI) {
    if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $config.TestResult.Enabled = $true
    $config.TestResult.OutputFormat = 'NUnitXml'
    $config.TestResult.OutputPath = Join-Path $OutputPath ("TestResults-PS{0}.xml" -f $PSVersionTable.PSVersion.Major)
}

$result = Invoke-Pester -Configuration $config

Write-Host ''
Write-Host ("Passed: {0}  Failed: {1}  Skipped: {2}  Duration: {3:N1}s" -f $result.PassedCount, $result.FailedCount, $result.SkippedCount, $result.Duration.TotalSeconds)

if ($result.FailedCount -gt 0 -or $result.FailedContainersCount -gt 0) { exit 1 }
exit 0
