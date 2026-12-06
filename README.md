# TextToSpeech Generator

Turn text, or a whole CSV script of prompts, into audio files using the text-to-speech service of your choice. Built for IVR prompts, announcements, e-learning and anything else where you need many consistent, well-named audio files.

![Version](https://img.shields.io/badge/version-v4.0-blue)
![Platform](https://img.shields.io/badge/window-Windows-lightgrey)
![PowerShell](https://img.shields.io/badge/powershell-5.1%20%7C%207-blue)
![Licence](https://img.shields.io/badge/licence-MIT-green)

## What it does

- **Seven providers, one workflow**: Microsoft Azure, Amazon Polly, Google Cloud, OpenAI, ElevenLabs, Murf AI and Telnyx.
- **Single text or bulk CSV**: one file from the text box, or one file per CSV row with the names you choose.
- **Long text just works**: text longer than a provider's limit is split at sentence boundaries and joined back into one file.
- **Stays responsive**: generation runs in the background with live progress and a Cancel button.
- **Reliable**: temporary failures (timeouts, 429, 5xx) are retried with back-off; a bad API key stops the batch straight away instead of failing every row; files are written atomically, so a failure never leaves a half-written file.
- **Keys kept safe**: API keys are encrypted with Windows DPAPI for your user account and masked in every log.
- **Scriptable**: the same engine runs from the command line for scheduled jobs and build servers.

## Requirements

- **Window**: Windows 10 or 11 with Windows PowerShell 5.1 (built in) or PowerShell 7.
- **Command line**: any system with PowerShell 7 (Windows, macOS or Linux).
- An account and API key with at least one provider (see [Provider setup](#provider-setup)).

## Quick start

```powershell
git clone https://github.com/sjackson0109/TextToSpeech-Generator.git
cd TextToSpeech-Generator
.\StartTTS.ps1
```

If scripts are blocked, run `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` once, or start with `powershell -ExecutionPolicy Bypass -File .\StartTTS.ps1`.

1. Pick a **Provider** and press **Configure**. Enter your API key (and region where asked) and press Save.
2. Press **Connect** to check the key works. The full voice list loads once it does.
3. Choose a **Voice** (and model or engine where offered). **Advanced...** adjusts rate, pitch and style.
4. Type some **Text**, choose an **Output** folder or file and a **File Type**, then press **Generate Speech** (F5).

### Bulk generation from a CSV

Create a CSV with a `SCRIPT` column (the text) and a `FILENAME` column (the output name, without extension):

```csv
SCRIPT,FILENAME
"Welcome to Contoso. How can we help today?",welcome
"Press 1 for sales or 2 for support.",main_menu
```

Choose it with the **...** button next to CSV (or Ctrl+O), which turns on **Bulk Mode**, pick an output folder and press **Generate Speech**. Each row becomes `<FILENAME>.<format>` in that folder. Rows with problems (empty text or name) are reported and the rest still run. Unsafe characters in names are replaced, and duplicate names get `_2`, `_3`, ... See [CSV format](docs/CSV-FORMAT.md).

### Keyboard shortcuts

| Key | Action |
| --- | --- |
| F5 or Ctrl+R | Generate |
| Esc | Cancel generation (after the current file) |
| Ctrl+S | Save settings |
| Ctrl+O | Choose a CSV file |

## Command line

```powershell
# One file
.\StartTTS.ps1 -Provider Azure -Text "Thank you for calling." -OutputPath C:\Audio\thanks.mp3

# A CSV script, leaving files that already exist
.\StartTTS.ps1 -Provider OpenAI -InputFile .\examples\sample.csv -OutputPath C:\Audio -SkipExisting

# Check which providers are configured
.\StartTTS.ps1 -ValidateOnly
```

Command-line runs use the provider settings saved from the window. `-Voice` and `-Format` override them, and environment variables named `TTS_<PROVIDER>_<SETTING>` override any setting, which suits build servers and non-Windows systems:

```powershell
$env:TTS_OPENAI_APIKEY = '<your key>'
.\StartTTS.ps1 -Provider OpenAI -Text "Hello" -OutputPath ./hello.mp3
```

The exit code is 0 when every file was created, 1 when any failed and 2 for a configuration problem. Run `Get-Help .\StartTTS.ps1 -Full` for every option.

## Provider setup

| Provider | You need | Guide |
| --- | --- | --- |
| Microsoft Azure | Speech resource key and region | [Azure](docs/providers/Azure.md) |
| Amazon Polly | IAM access key ID, secret access key and region | [Amazon Polly](docs/providers/AWSPolly.md) |
| Google Cloud | API key with the Text-to-Speech API enabled | [Google Cloud](docs/providers/GoogleCloud.md) |
| OpenAI | API key | [OpenAI](docs/providers/OpenAI.md) |
| ElevenLabs | API key | [ElevenLabs](docs/providers/ElevenLabs.md) |
| Murf AI | API key | [Murf AI](docs/providers/MurfAI.md) |
| Telnyx | API key | [Telnyx](docs/providers/Telnyx.md) |

## Settings and security

- Settings are saved to `config.json` next to `StartTTS.ps1` when you press Save, change a provider's configuration or close the window. [examples/config.example.json](examples/config.example.json) shows the layout.
- API keys and other secrets are stored as `dpapi:...`, encrypted for your Windows account on this computer. Another user, or another computer, cannot decrypt them and will be asked to enter the key again.
- Settings files from earlier versions are upgraded automatically the first time they are opened, and any plain-text keys in them are encrypted.
- On macOS and Linux secrets are never written to disk; use the `TTS_<PROVIDER>_<SETTING>` environment variables instead.
- `config.json` and `application.log` are in `.gitignore`. Never commit them.

## Logs

The window's **Activity Log** shows what happened in plain language, and **Export Log** saves it. A detailed log, one JSON object per line, is written to `application.log` and rotated at 10 MB. Keys, tokens and signatures are replaced with `***` before anything is logged. Start with `-LogLevel DEBUG` for more detail.

## Troubleshooting

See [Troubleshooting](docs/TROUBLESHOOTING.md). The most common causes are a key from the wrong region (Azure), the Text-to-Speech API not being enabled for the key's project (Google), or no credit on the account (OpenAI, ElevenLabs, Murf).

## Development

```text
StartTTS.ps1              entry point: window, command line, -ValidateOnly, -RunTests
Modules/
  TTSProviderBase.psm1    TTSProvider base class, HTTP retries, text splitting, audio joining, dialog binding
  Providers.psm1          finds and loads providers/*.psm1
  Generation.psm1         CSV import, output naming, batch runner, background job
  Settings.psm1           config.json, migration, DPAPI secrets
  Logging.psm1            JSON log with secret masking and rotation
  GUI.psm1                main window behaviour
providers/<Name>.psm1     one module per provider
XAML/                     main window and each provider's Configure and Advanced dialogs
Tests/                    Pester 5 tests (Tests/RunTests.ps1)
```

Run the tests with `.\StartTTS.ps1 -RunTests` or `.\Tests\RunTests.ps1` (Pester 5.5 or later). CI runs them on Windows PowerShell 5.1 and PowerShell 7, and runs PSScriptAnalyzer, on every pull request.

### Adding a provider

1. Create `providers/<Name>.psm1` starting with `using module ..\Modules\TTSProviderBase.psm1`, with a class that inherits `TTSProvider`. Set `Name` to the file name, and implement `SynthesiseChunk` (return the audio bytes for one piece of text), `GetConfigurationFields`, `GetRequiredKeys`, `TestCredentials` and `GetVoiceOptions`.
2. Export `New-<Name>TTSProviderInstance -Config` and `Get-TTSProviderInfo`.
3. Add `XAML/<Name>ConfigDialog.xaml` (and optionally `<Name>AdvancedVoiceDialog.xaml`) with `SaveButton` and `CancelButton`, and controls named as in your field list.
4. Add request tests to `Tests/Unit/Providers.Tests.ps1`; the shared contract tests pick the provider up automatically.
5. Add `docs/providers/<Name>.md`.

## Attribution and licence

Inspired by Luca Vitali's [AzureTTSVoiceGeneratorGUI](https://github.com/LucaVitali/AzureTTSVoiceGeneratorGUI) (2019, MIT). Extended by Simon Jackson. Both are released under the MIT licence; see [LICENSE](LICENSE) and [ATTRIBUTION.md](ATTRIBUTION.md).

Issues and pull requests are welcome on [GitHub](https://github.com/sjackson0109/TextToSpeech-Generator/issues).
