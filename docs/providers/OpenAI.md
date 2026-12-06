# OpenAI

Natural-sounding voices that can be steered with plain-language instructions.

## Get a key

1. Sign in at [platform.openai.com](https://platform.openai.com) and add credit under **Billing** (the API is pay-as-you-go and separate from ChatGPT subscriptions).
2. Create a key under **API keys** and copy it (starts with `sk-`).

## Configure

| Field | Value |
| --- | --- |
| API key | Your `sk-...` key |
| Voice | `alloy`, `ash`, `ballad`, `coral`, `echo`, `fable`, `nova`, `onyx`, `sage`, `shimmer` or `verse` |
| Model | `gpt-4o-mini-tts` (default, supports styles), `tts-1` (fast) or `tts-1-hd` (higher quality) |
| Format | `mp3`, `wav`, `opus`, `aac` or `flac` |

## Voice options

**Advanced...** sets speed (0.25x to 4x) and a style such as Friendly, Professional, Calm or Energetic. Styles are sent as instructions and only work with `gpt-4o-mini-tts`; the `tts-1` models ignore them.

## Limits

Text is sent in pieces of up to 4,096 characters and joined into one file. A 429 response usually means the account's rate limit or credit has been reached.

API used: `https://api.openai.com/v1/audio/speech`. See [Create speech](https://platform.openai.com/docs/api-reference/audio/createSpeech).
