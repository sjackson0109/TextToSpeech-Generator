# Instructions for AI assistants working on TextToSpeech-Generator

TextToSpeech-Generator converts text, or a CSV script of prompts, into audio files using cloud text-to-speech providers. It has a WPF window on Windows and a command-line mode on any PowerShell 7 system.

Write in UK English. Code must run on both Windows PowerShell 5.1 and PowerShell 7: no `??`, `?.`, ternaries or `$IsWindows`; save any file containing non-ASCII characters as UTF-8 with BOM. Never leave placeholders or stubs; every change ships with tests.

## Layout

| Path | Purpose |
| --- | --- |
| `StartTTS.ps1` | Entry point: window (default), `-Text` / `-InputFile` command-line generation, `-ValidateOnly`, `-RunTests` |
| `Modules/TTSProviderBase.psm1` | `TTSProvider` base class, `TTSProviderException`, `Invoke-TTSHttpRequest` (retries 408/429/5xx), `Split-TTSText`, `Join-TTSAudioChunks`, `Write-TTSAudioFile` (atomic), generic XAML dialog binding |
| `Modules/Providers.psm1` | Discovers `providers/*.psm1` and hands out instances (`Initialize-TTSProviders`, `Get-TTSProvider`, `Get-AvailableProviders`) |
| `Modules/Generation.psm1` | `Import-TTSScript` (CSV), `New-TTSJobList`, `Invoke-TTSBatch`, `Start-TTSGenerationJob` (background STA runspace) |
| `Modules/Settings.psm1` | `config.json` read/write, migration of older layouts, DPAPI-encrypted secrets (`dpapi:` prefix) |
| `Modules/Logging.psm1` | `Add-ApplicationLog` to `application.log` (JSON lines, rotation), secret masking (`Register-LogSecret`, `Protect-LogText`) |
| `Modules/GUI.psm1` | Main window behaviour; pure helpers at the top are unit-tested |
| `providers/<Name>.psm1` | One provider per file; the file name is the provider's canonical name |
| `XAML/` | `MainWindow.xaml` and `<Name>ConfigDialog.xaml` / `<Name>AdvancedVoiceDialog.xaml` per provider |
| `Tests/` | Pester 5 tests, run with `Tests/RunTests.ps1` |
| `docs/` | `CSV-FORMAT.md`, `TROUBLESHOOTING.md`, `providers/<Name>.md` |

Providers: Azure, AWSPolly, GoogleCloud, OpenAI, ElevenLabs, MurfAI, Telnyx.

## Provider contract

Each `providers/<Name>.psm1`:

1. Starts with `using module ..\Modules\TTSProviderBase.psm1` and defines a class inheriting `TTSProvider`, with `Name` equal to the file name.
2. Implements `SynthesiseChunk([string]$text, [hashtable]$settings)` returning the audio bytes for one piece of text no longer than `MaxTextLength`. The base `Synthesise` handles splitting, joining, validation and writing the file; never write files or placeholder audio in a provider.
3. Implements `GetConfigurationFields()`, `GetAdvancedFields()` (field hashtables: Key, Control, Label, Required, Secret, Options, Default), `GetRequiredKeys()`, `TestCredentials($config)` (one cheap authenticated call) and `GetVoiceOptions()` (`@{ Voices; Models/Engines/Formats...; Defaults; SupportsAdvanced }`; list names are plural, setting keys singular).
4. Makes HTTP calls only through `Invoke-TTSHttpRequest`, and sends keys in headers, never in URLs.
5. Exports `New-<Name>TTSProviderInstance -Config` and `Get-TTSProviderInfo`.

Contract tests in `Tests/Unit/Providers.Tests.ps1` run against every provider automatically; add request-shape tests for a new provider there.

## Rules

- Secrets: keys matching `apikey|api_key|secret|token|password` are encrypted by `Save-TTSSettings` and must never be logged. Use `Add-ApplicationLog` (or `Write-TTSProviderLog` in providers); never `Write-Host` secrets or response bodies containing them.
- The window must stay responsive: anything slow runs through `Start-TTSGenerationJob`, not on the UI thread and not with `Start-Job`.
- Class methods cannot have default parameter values, must use `$script:` for module variables, and `GetNewClosure()` loses module scope; pass functions in explicitly if you need a closure.
- CI (`.github/workflows/ci.yml`) runs the tests on Windows PowerShell 5.1 and PowerShell 7 and fails on any PSScriptAnalyzer finding (`PSScriptAnalyzerSettings.psd1`).
- WPF cannot run in CI; the window must be checked by hand on Windows after GUI changes.
