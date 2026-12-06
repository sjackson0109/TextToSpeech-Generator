# ElevenLabs

Highly expressive voices, including any voices you have created or added to your library.

## Get a key

1. Sign in at [elevenlabs.io](https://elevenlabs.io).
2. Open your profile, **API Keys**, create a key and copy it.

## Configure

| Field | Value |
| --- | --- |
| API key | Your ElevenLabs key |
| Voice | A voice name from your library (e.g. `Rachel`) or a voice ID |
| Model | `eleven_multilingual_v2` (default), `eleven_turbo_v2_5`, `eleven_flash_v2_5` or `eleven_v3` |
| Format | MP3 quality, e.g. `mp3_44100_128`. Higher bitrates need a paid plan |

Press **Connect**: the voices in your library, including cloned voices, are listed by name. Names are turned into voice IDs for you.

## Voice options

**Advanced...** sets stability, similarity boost and style exaggeration. Lower stability gives more varied delivery; higher is more consistent across a bulk run.

## Limits

Text is sent in pieces of up to 5,000 characters and joined into one file. Usage counts against your plan's monthly characters; HTTP 401 with `quota_exceeded` means it has run out.

API used: `https://api.elevenlabs.io/v1/text-to-speech/<voice id>`. See [Create speech](https://elevenlabs.io/docs/api-reference/text-to-speech/convert).
