# Amazon Polly

Neural, generative and long-form voices from AWS.

## Get keys

1. In the [IAM console](https://console.aws.amazon.com/iam/), create a user for this tool (no console access needed).
2. Attach a policy allowing `polly:SynthesizeSpeech` and `polly:DescribeVoices` (or the managed **AmazonPollyReadOnlyAccess** plus `polly:SynthesizeSpeech`).
3. Under **Security credentials**, create an **access key** and copy the **Access key ID** and **Secret access key**. The secret is shown only once.

## Configure

| Field | Value |
| --- | --- |
| Access key ID | Starts with `AKIA` |
| Secret access key | The secret shown when the key was created |
| Region | Where Polly runs, e.g. `eu-west-2` (London). Voices and engines vary by region |
| Voice | Default voice, e.g. `Amy` (British English) |

Press **Connect**: the neural voice list for the region loads.

## Voice options

- **Engine** in the main window: `neural` (default), `generative`, `long-form` or `standard`. Not every voice supports every engine; Polly returns HTTP 400 if they do not match.
- **Advanced...** sets rate and pitch (applied with SSML prosody) and the format: `mp3` or `ogg`.

## Limits

Text is sent in pieces of up to 2,800 characters (Polly bills up to 3,000 per request) and joined into one file.

Requests are signed with AWS Signature Version 4; no AWS tools need to be installed. API used: `https://polly.<region>.amazonaws.com/v1/speech`. See [SynthesizeSpeech](https://docs.aws.amazon.com/polly/latest/dg/API_SynthesizeSpeech.html).
