# Troubleshooting

Start with the **Activity Log** in the window. Every failure names the provider, the file and, for service errors, the HTTP status and the service's own message. More detail is in `application.log` (start with `-LogLevel DEBUG` for the most).

## Errors from a provider

| You see | What it means | What to do |
| --- | --- | --- |
| `HTTP 400` | The service rejected the request: usually a voice that does not exist for this account or region, unsupported SSML, or a setting outside its range | Pick a voice from the list after pressing **Connect**; reset Advanced options to defaults |
| `HTTP 401` or `HTTP 403` | The key is wrong, expired, or not allowed to use this service | Re-enter the key in **Configure**. Azure: the key and region must belong to the same Speech resource. Google: enable the Cloud Text-to-Speech API for the key's project and check the key's API restrictions. Amazon: the IAM user needs `polly:SynthesizeSpeech` and `polly:DescribeVoices` |
| `HTTP 402` | No credit or quota left | Top up or upgrade the plan with the provider |
| `HTTP 404` | Wrong region or a voice ID that does not exist | Check the region in **Configure**; for ElevenLabs, use a voice from your library |
| `HTTP 429` | Too many requests | Retried automatically with increasing waits. If it keeps happening, the plan's rate limit is too low for the batch; run it in smaller parts |
| `HTTP 5xx`, timeouts | The service is having trouble | Retried automatically. Try again later or try another region |

Authentication and billing errors (401, 402, 403) stop a bulk run immediately, because every other row would fail the same way. Everything else fails only the affected row and the run continues.

## Connect says Failed

**Connect** makes one small, free request to the provider (for example listing voices) with your saved settings.

- Check there are no spaces before or after the key.
- Check the region (Azure, Amazon Polly).
- If you are behind a corporate proxy, PowerShell uses the system proxy settings; ask IT to allow the provider's API address (listed in each provider guide).

## Nothing happens, or the window will not open

- Run from a PowerShell prompt so you can see errors: `.\StartTTS.ps1`.
- "running scripts is disabled on this system": run `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, or start with `powershell -ExecutionPolicy Bypass -File .\StartTTS.ps1`. If the files were downloaded as a ZIP, also run `Get-ChildItem -Recurse | Unblock-File` in the folder.
- The window needs Windows. On macOS and Linux, use the command line (`-Text` or `-InputFile`).

## Bulk generation

- "CSV must have a SCRIPT column": the header row needs `SCRIPT` and `FILENAME` (see [CSV format](CSV-FORMAT.md)). If Excel saved it with semicolons, save as *CSV UTF-8 (Comma delimited)*.
- Accented characters come out wrong: the CSV was not saved as UTF-8.
- Some rows say "not generated": that row's text or file name is empty. The row number counts the header as row 1.
- To re-run only the files that failed, set `"ExistingFiles": "Skip"` under `Output` in `config.json` (or use `-SkipExisting`) and run the same CSV again.

## Keys need entering again

API keys are encrypted for your Windows account on this computer. After moving `config.json` to another computer or user, or after a Windows profile reset, the Activity Log says the key could not be decrypted; enter it again in **Configure**.

## Reporting a problem

Open an issue on [GitHub](https://github.com/sjackson0109/TextToSpeech-Generator/issues) with the steps, what you expected, and the relevant lines from the Activity Log (**Export Log**). Keys are masked in logs, but please check before posting.
