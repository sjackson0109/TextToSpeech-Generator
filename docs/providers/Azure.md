# Microsoft Azure (Azure AI Speech)

Neural voices in 140+ languages, with speaking styles for many of them.

## Get a key

1. In the [Azure portal](https://portal.azure.com), create a **Speech service** resource (search for "Speech services"). The free F0 tier includes 0.5 million characters a month for neural voices.
2. Choose the region closest to you, for example **UK South** (`uksouth`).
3. Open the resource, go to **Keys and Endpoint**, and copy **Key 1** and the **Location/Region**.

## Configure

| Field | Value |
| --- | --- |
| API key | Key 1 from Keys and Endpoint |
| Region | The resource's region, e.g. `uksouth`. The key only works in its own region |
| Voice | Default voice, e.g. `en-GB-SoniaNeural` |
| Format | `mp3`, `wav` or `ogg` (24 kHz mono) |

Press **Connect**: the full voice list for your region loads, and you can also type any voice name from the [voice gallery](https://speech.microsoft.com/portal/voicegallery).

## Voice options

**Advanced...** sets speaking rate and pitch, and a speaking style (cheerful, calm, customer service, newscast and others). Styles only apply to voices that support them; others ignore the style.

## Limits

Text is sent in pieces of up to 3,000 characters and joined into one file. Text is escaped, so `<`, `&` and quotes are spoken correctly.

API used: `https://<region>.tts.speech.microsoft.com/cognitiveservices/v1`. See [Text to speech REST API](https://learn.microsoft.com/azure/ai-services/speech-service/rest-text-to-speech).
