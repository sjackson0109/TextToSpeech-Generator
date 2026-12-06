# Telnyx

Text-to-speech from the Telnyx communications platform, well suited to telephony prompts.

## Get a key

1. Sign in to the [Telnyx portal](https://portal.telnyx.com).
2. Go to **Auth** (API Keys), create a **V2 API key** and copy it.

## Configure

| Field | Value |
| --- | --- |
| API key | Your V2 key (starts with `KEY`) |
| Voice | Full voice ID, e.g. `Telnyx.NaturalHD.astra`. A bare name such as `astra` is combined with the model |
| Model | `NaturalHD` (default), `Natural` or `KokoroTTS` |
| Sample rate | `24000`, `22050`, `16000` or `8000` Hz. Use 8000 for traditional phone systems |

## Voice options

**Advanced...** sets speed, model and sample rate.

## Limits

Text is sent in pieces of up to 3,000 characters and joined into one file. Output is MP3.

**Connect** checks the key by listing one phone number on the account, so the key needs read access to numbers.

API used: `https://api.telnyx.com/v2/text-to-speech`. See [Generate speech from text](https://developers.telnyx.com/api-reference/text-to-speech-commands/generate-speech-from-text).
