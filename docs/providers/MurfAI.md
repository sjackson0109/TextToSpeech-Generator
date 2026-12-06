# Murf AI

Studio-quality voices with speaking styles, popular for narration and e-learning.

## Get a key

1. Sign in at [murf.ai](https://murf.ai) and open the [API dashboard](https://murf.ai/api/dashboard). API access is billed separately from the Murf Studio plans.
2. Create an API key and copy it.

## Configure

| Field | Value |
| --- | --- |
| API key | Your Murf API key |
| Voice | Voice ID, e.g. `en-UK-hazel` |
| Language | Locale for multi-language voices; normally taken from the voice ID |
| Format | `mp3`, `wav`, `flac` or `ogg` |

Press **Connect**: the full voice list for your account loads.

## Voice options

**Advanced...** sets rate, pitch and a style (Conversational, Promo, Narration, Newscast, Calm and others). Not every voice has every style; Murf returns HTTP 400 for a style the voice lacks.

## Limits

Text is sent in pieces of up to 3,000 characters and joined into one file. Murf returns a link to the audio, which is downloaded straight away.

API used: `https://api.murf.ai/v1/speech/generate`. See [Murf API reference](https://murf.ai/api/docs/api-reference/text-to-speech/generate).
