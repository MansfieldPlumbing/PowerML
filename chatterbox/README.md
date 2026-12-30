# Chatterbox Turbo: speech in a voice from a recording

Give it a recording and a line of text. It says the line in that voice, on a PC's processor. The model is [Chatterbox Turbo](https://huggingface.co/ResembleAI/chatterbox-turbo) by Resemble AI, written out in typed PowerShell and compiled by PSC. No Python, PyTorch or ONNX Runtime is involved.

```powershell
./chatterbox/Chatterbox.ps1 -Recording ./me.wav -Text 'The little bird flew home before the rain began.' -Out ./bird.wav
```

**Use your own voice, or a voice whose owner has said yes.** The original Chatterbox puts an inaudible watermark, Resemble AI's Perth, in everything it says, so that the sound can later be recognized as made by a machine. This version does not. Say so yourself when you share what it makes.

## What you need

- [PowerShell 7.7](https://github.com/PowerShell/PowerShell/releases), a preview release, on 64-bit Windows or Linux. The processor needs AVX2, which nearly every PC since 2015 has. AVX-512 is used where it is there.
- 8 GB of free memory and 4 GB of free disk space.
- A recording as a wave file, longer than 5 seconds, of one person speaking. 10 to 20 seconds without music or other voices are best. Any sample rate, one channel or more. Other kinds of files must be turned into a wave file first.

## The first run

The first run takes a while, and only the first:

1. It fetches Turbo's released weights from Hugging Face, 3 GB, at one fixed version, and checks each file's SHA-256.
2. It compiles the arithmetic for your computer with PSC, about two minutes. PSC comes from a `PSC` folder beside this checkout, or else from GitHub.
3. It makes the voice from the recording, a few seconds, and keeps it.

The weights and the voices stay in the `PowerML` folder of your local application data, `%LOCALAPPDATA%\PowerML` on Windows and `~/.local/share/PowerML` on Linux. Nothing is sent anywhere. Delete a file in `chatterbox-voices` to forget that voice.

| Parameter | |
|---|---|
| `-Recording` | The voice, as a wave file |
| `-Voice` | Instead of a recording: a voice file from an earlier run, or Chatterbox's own `conds.pt`. With neither, Chatterbox's sample voice speaks |
| `-Text` or `-TextFile` | What to say. Turbo knows tags such as `[laugh]`, `[chuckle]`, `[sigh]` and `[cough]`. Long text is said a few sentences at a time |
| `-Out` | The wave file to write: 24 kHz, one channel, 16 bits. A file that is there already is never replaced |
| `-Seed` | Another number is another take. The same recording, text and seed give the same sound |
| `-Weights` | Another folder for the weights |

## How it works

| File | What it holds | Work |
|---|---|---|
| `Kernels.ps1` | The arithmetic that the others share: matrices in panels, vector functions, threads | |
| `VoiceStages.ps1` | A voice from a recording: a speech tokenizer, a speaker encoder and a speaker print | Once for each recording |
| `SpeechStages.ps1` | Text to speech tokens: GPT-2 with 24 layers of 1,024 channels, one token at a time, 25 for each second of speech | 7.6 billion multiplications for each second of speech |
| | Tokens to the mel: an encoder of 10 layers, then a decoder of 14 blocks with 4 layers each, run twice | 6.7 billion, more with the length, for every frame looks at every other. The voice's own 10 seconds go along each time |
| `VocoderStages.ps1` | The mel to 24 kHz sound | |
| `Chatterbox.Speech.ps1` | Reads the weights, starts the threads and hands the numbers from one stage to the next | |

The text model reads all its weights, 1.2 GB, for each token, and memory is what holds it back. So a copy of it in 8 bits drafts up to 11 tokens, and the full weights then read them all at once and keep those that they would have chosen themselves. What is said comes from the full 32-bit weights, to the last token. The copy only saves time. A draft whose choice was a close call is the last of its round.

## Checked

`Test-ChatterboxSpeech.ps1 -Weights <folder> -Reference <folder>` compares every stage with numbers made once from the same weights, and says a few lines with the drafts and without. The first form of these stages was checked against Chatterbox's own Python. This one was checked against that first form:

| | First form against Chatterbox's Python | This form against the first |
|---|---:|---:|
| Text model, scores at every step | 122 dB | 124 dB |
| Text model, chances after temperature, top-k, top-p and the penalty for repeats | 103 dB | 108 dB |
| Mel | 130 dB | 131 dB |
| Sound from the same mel | 97 dB | 102 dB |
| Tokens said, 20 lines in 4 voices | | all the same |
| Text to tokens, 1,504 odd texts | all the same | unchanged |

A match in decibels is how far the difference is below the numbers. 96 dB is the last bit of 16-bit sound.

## The voice file

`-Voice` is Chatterbox's own `conds.pt`, or a safetensors file with these five tensors. Rows are stored one after another.

| Tensor | Shape | Type | What it is |
|---|---|---|---|
| `t3.speaker_emb` | 1, 256 | F32 | The voice encoder's print of the whole recording, of length 1 |
| `t3.cond_prompt_speech_tokens` | 1, up to 375 | I64 or I32 | Speech tokens of the first 15 seconds, 25 a second, each 0 to 6560 |
| `gen.prompt_token` | 1, T up to 250 | I64 or I32 | Speech tokens of the first 10 seconds |
| `gen.prompt_feat` | 1, 2T, 80 | F32 | The mel of the same 10 seconds at 24 kHz: natural logarithm, 50 frames a second, one frame of 80 bands after another |
| `gen.embedding` | 1, 192 | F32 | The mel stage's speaker print |

Chatterbox first brings the recording to a loudness of -27 LUFS. In `conds.pt` itself the mel is kept band after band and its strides say so; the reader follows them. A voice file has no strides, so its mel must be written frame after frame.

## A voice from a recording

`New-ChatterboxVoice` in `Chatterbox.Speech.ps1` makes the voice that both stages take, from any recording of one speaker that is longer than 5 seconds: `VoiceStages.ps1` holds the arithmetic. Nothing in it is tuned to a voice. The recording is a wave file of any sample rate, one channel or more.

| Field | Made from | By |
|---|---|---|
| `t3.speaker_emb`, 256 numbers | the whole recording | three LSTM layers over pieces of 1.6 s |
| `t3.cond_prompt_speech_tokens`, up to 375 | the first 15 s | the speech tokenizer: 6 layers of 1,280 channels |
| `gen.prompt_token`, up to 250 | the first 10 s | the same, but after another change of sample rate, as in Chatterbox |
| `gen.prompt_feat`, two frames a token | the first 10 s | the mel itself |
| `gen.embedding`, 192 numbers | the first 10 s | 13 convolutions over time and pitch, then 52 layers |

`Test-ChatterboxVoice.ps1` compares each field, and with `-Stages` every step between, with an answer key that Chatterbox's own Python left once. With the real weights, on recordings of four readers of 23 to 29 s, and on parts of them as 5 s, 44.1 kHz stereo in 24 bits, 22.05 kHz floating point and 48 kHz:

| | Four readers | The other forms |
|---|---:|---:|
| Speech tokens, both kinds | all the same | all the same |
| `speaker_emb` | 133 to 135 dB | 76 to 134 dB |
| `prompt_feat` | 124 to 141 dB | 86 to 134 dB |
| `embedding` | 106 to 109 dB | 104 to 109 dB |

The lower numbers are 44.1 and 22.05 kHz, where the first change of sample rate follows Chatterbox's to 78 to 93 dB. A voice takes about 4 s on four threads of a 2.6 GHz server processor. No recording and nothing made from one is in this repository.

## On Kokoro's generator

Before `VocoderStages.ps1` there was another form of the vocoder, and it is kept to compare against. Chatterbox's vocoder is the same family of generator as Kokoro's. The PC generator in `PowerML.ps1` (`Invoke-OfflineGenerator`) takes a form, and `Chatterbox.Generator.ps1` has Chatterbox's. With no form named it is Kokoro's generator, and its sound is unchanged to the byte.

### The two contracts

| | Kokoro | Chatterbox | |
|---|---|---|---|
| Field handed over | 512 learned channels | 80 mel bands, natural log, up to 8 kHz | **different** |
| Field rate | 80 frames a second | 50 frames a second | same idea, other size |
| Samples a frame | 300 | 480 | same idea, other size |
| Way in | straight into the first step | one convolution, 80 to 512, kernel 7 | **extra stage** |
| Steps up | 10, 6 | 8, 5, 3 | same idea, other size |
| Step kernels | 20, 12 | 16, 11, 7 | same idea, other size |
| Channels after each step | 256, 128 | 256, 128, 64 | one more step |
| Residual blocks | kernels 3, 7, 11, gaps 1, 3, 5, Snake | the same | same |
| Voice | 128 style numbers scale every block (AdaIN) | already in the mel, no AdaIN | **different** |
| Pitch | handed over with the field | read from the mel by five convolutions | **extra stage** |
| Source | nine harmonics and noise | the same, phase summed at every sample | same, small change |
| Source blocks | kernels 7, 11 | 7, 7, 11 | same idea, other size |
| Source transform | 20 long, every 5, as level and angle | 16 long, every 4, as real and imaginary | same idea, small change |
| Last transform | 20 long, every 5 | 16 long, every 4, level stops at 100, sound at 0.99 | same idea, other size |
| Numbers in the weights | 19.7 million | 17.5 million, and 3.3 million for the pitch | |

So the frame rate is not what keeps Chatterbox's mel out of Kokoro's generator. Kokoro's own field taken from 80 to 50 a second and back keeps every word. The 80 mel bands and the 512 channels mean different things.

### Use it

```powershell
# Heart speaks, and Chatterbox's vocoder says it again from the mel alone.
./chatterbox/Invoke-ChatterboxVocoder.ps1 -Weights ../s3gen_meanflow.safetensors -Text 'The little bird flew home.' -Out ../bird

# From a mel of your own: 80 bands by frames, 50 a second.
. ./chatterbox/Chatterbox.Generator.ps1
$chatterbox = Open-ChatterboxGenerator (./PowerML.ps1 -Mode Api) ../s3gen_meanflow.safetensors
$sound = Invoke-ChatterboxGenerator $chatterbox $mel
```

PSC beside the checkout compiles `GeneratorTransform.ps1` on first use.

### How it was checked

`Test-Chatterbox.ps1 -Reference <folder> -Against <another checkout>` first speaks three sentences as Heart with both checkouts and compares every sample. Then it compares every number with what Chatterbox's own Python made from the same weights, mel and draws. With stand-in weights, on 2.4 s: the mel matches to 131 dB, the pitch to 119 dB, the source to 136 dB and the sound to 122 dB. With the pitch read from the mel, rounding adds up in the phase and the sound matches to 68 dB. That difference is far below the sound.

Heart is the same to the bit from this checkout and from main, in all three sentences. With Chatterbox's real weights (`s3gen_meanflow.safetensors`, SHA-256 `d65cb687...`) and the mel that its own text model made for "The little bird flew home before the rain began." the pitch matches to 126 dB and the sound to 97 dB. A speech recognizer reads every word right in that sentence and one of 19 words.

The makers' own model files, and the steps of an ONNX program that sends the start token twice, were also run on a PC's processor: both speak clearly, so the second start token does no harm. The published ONNX files turn the tokenizer's two end marks into the same two start tokens.

## Not here yet

- The phone. The vocoder has run on a OnePlus 11 for one built-in sentence (pull request 19). The stages before it have no Hexagon form.
- Resemble AI's watermark.

## Credit and licences

Chatterbox and its weights are the work of [Resemble AI](https://github.com/resemble-ai/chatterbox). The code is MIT, with parts from CosyVoice and others under Apache-2.0, and the model page gives the weights as MIT. The weights are fetched from there and are not in this repository. None of the original's code is copied here.
