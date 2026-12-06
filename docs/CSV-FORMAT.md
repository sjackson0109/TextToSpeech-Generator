# CSV format for bulk generation

A bulk script is a CSV file with one row per audio file.

## Columns

| Column | Required | Meaning | Also accepted |
| --- | --- | --- | --- |
| `SCRIPT` | Yes | The text to speak | `TEXT` |
| `FILENAME` | Yes | Output file name, without extension | `FILE`, `NAME` |

Column names are not case-sensitive and may be in any order. Other columns are ignored, so you can keep notes alongside the script.

```csv
SCRIPT,FILENAME,NOTES
"Welcome to Contoso. How can we help today?",welcome,Main greeting
"Press 1 for sales, 2 for support, or 3 for billing.",main_menu,
"Our offices are closed. Please call back between 9am and 5pm.",out_of_hours,Used after 17:00
```

See [examples/sample.csv](../examples/sample.csv) for a longer example.

## Rules

- Save the file as **UTF-8** (Excel: *CSV UTF-8 (Comma delimited)*) so accented characters and symbols survive. The separator must be a comma.
- Wrap text in double quotes when it contains commas, line breaks or quotes. Write a quote inside quoted text as two quotes: `"She said ""hello""."`
- Text of any length is accepted. Text longer than the provider's limit is split at sentence boundaries and joined back into one file.
- The extension comes from the File Type you choose, so `welcome` becomes `welcome.mp3`. If you type `welcome.mp3` with MP3 selected, the extension is not doubled.

## How names are made safe

| You write | File created | Why |
| --- | --- | --- |
| `menu/option:1` | `menu_option_1.mp3` | Characters such as `\ / : * ? " < >` and the pipe are not allowed in Windows file names |
| `CON` | `_CON.mp3` | Reserved Windows device names get a leading underscore |
| `welcome` twice | `welcome.mp3`, `welcome_2.mp3` | Duplicate names are numbered instead of overwriting each other |
| (empty) | row reported, nothing created | Every row needs a name |

Names longer than 150 characters are shortened.

## What happens to problem rows

Rows with empty `SCRIPT` or `FILENAME` are listed in the Activity Log with their row number (row 1 is the header) and counted as failed. All other rows are still generated. Pressing **Import CSV** checks a file and reports these problems without generating anything.

## Existing files

By default an existing file with the same name is replaced. Set `"ExistingFiles": "Skip"` under `Output` in `config.json`, or pass `-SkipExisting` on the command line, to keep existing files and only create missing ones, which is handy for re-running a large script after a failure.
