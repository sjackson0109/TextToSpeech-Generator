# Google Cloud Text-to-Speech

Neural2, WaveNet, Studio and Chirp voices in many languages.

## Get a key

1. In the [Google Cloud console](https://console.cloud.google.com), create or pick a project and make sure billing is enabled.
2. Enable the **Cloud Text-to-Speech API** (APIs and Services, Library).
3. Under **APIs and Services, Credentials**, create an **API key**. Restricting it to the Cloud Text-to-Speech API is recommended.

## Configure

| Field | Value |
| --- | --- |
| API key | The key from Credentials |
| Voice | Default voice, e.g. `en-GB-Neural2-A` |
| Language | Language code; normally taken from the voice name |
| Format | `mp3`, `wav` (LINEAR16) or `ogg` (Opus) |

Press **Connect**: the full voice list loads, and you can type any voice name from the [supported voices list](https://cloud.google.com/text-to-speech/docs/voices).

The key is sent in the `X-Goog-Api-Key` header, never in the URL, so it does not appear in proxy logs.

## Voice options

**Advanced...** sets speaking rate, pitch and volume gain.

## Limits

The API accepts 5,000 bytes per request; text is sent in pieces of up to 4,500 characters and joined into one file.

API used: `https://texttospeech.googleapis.com/v1/text:synthesize`. See [text.synthesize](https://cloud.google.com/text-to-speech/docs/reference/rest/v1/text/synthesize).
