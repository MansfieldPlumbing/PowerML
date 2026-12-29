# Chatterbox on this generator

Chatterbox's last stage, the vocoder, is the same family of generator as Kokoro's. The PC generator in `PowerML.ps1` (`Invoke-OfflineGenerator`) takes a form, and Chatterbox's form is here. With no form named it is Kokoro's generator, and its sound is unchanged to the byte.

It works on a passage at a time. The speed goal is only to be quicker than speech.

## The two contracts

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

## Use

```powershell
# Heart speaks, and Chatterbox's vocoder says it again from the mel alone.
./chatterbox/Invoke-ChatterboxVocoder.ps1 -Weights ../s3gen_meanflow.safetensors -Text 'The little bird flew home.' -Out ../bird

# From a mel of your own: 80 bands by frames, 50 a second.
. ./chatterbox/Chatterbox.Generator.ps1
$chatterbox = Open-ChatterboxGenerator (./PowerML.ps1 -Mode Api) ../s3gen_meanflow.safetensors
$sound = Invoke-ChatterboxGenerator $chatterbox $mel
```

PSC beside the checkout compiles `GeneratorTransform.ps1` on first use.

## Checked

`Test-Chatterbox.ps1 -Reference <folder> -Against <another checkout>` first speaks three sentences as Heart with both checkouts and compares every sample. Then it compares every number with what Chatterbox's own Python made from the same weights, mel and draws. With stand-in weights, on 2.4 s: the mel matches to 131 dB, the pitch to 119 dB, the source to 136 dB and the sound to 122 dB. With the pitch read from the mel, rounding adds up in the phase and the sound matches to 68 dB. That difference is far below the sound.

Heart is the same to the bit from this checkout and from main, in all three sentences. With Chatterbox's real weights (`s3gen_meanflow.safetensors`, SHA-256 `d65cb687...`) and the mel that its own text model made for "The little bird flew home before the rain began." the pitch matches to 126 dB and the sound to 97 dB. A speech recognizer reads every word right in that sentence and one of 19 words.

The makers' own model files, and the steps of an ONNX program that sends the start token twice, were also run on a PC's processor: both speak clearly, so the second start token does no harm. The published ONNX files turn the tokenizer's two end marks into the same two start tokens.

## Text to the mel

`SpeechStages.ps1` holds the two stages before the vocoder, for Chatterbox Turbo, and the way from text to the first one's tokens. PSC compiles it on first use. `Chatterbox.Speech.ps1` reads the weights with PSC's safetensors reader and starts the threads.

| Stage | What it is | Work for each second of speech |
|---|---|---|
| Text model | GPT-2: 24 layers of 1,024 channels, 16 heads. One speech token at a time, 25 a second | 7.6 billion multiplications, nearly all of them weights read once a token |
| Mel, first half | 6 layers at 25 rows a second, then 4 at 50; 512 channels | under 0.3 billion |
| Mel, second half | 14 blocks with 4 layers each, 256 channels, run twice | 6.7 billion, more with the length: every frame looks at every other |

The mel stage also works through the voice's own 10 seconds, each time, before the new speech. That is a fixed cost.

`Test-ChatterboxSpeech.ps1 -Reference <folder>` compares both with numbers from Chatterbox's own Python, with Turbo's real weights:

| | Match |
|---|---:|
| Text model, scores at 119 steps, one token at a time | 122 dB |
| Text model, chances after temperature, top-k, top-p and the penalty for repeats | 103 dB |
| Mel | 130 dB |
| Text to tokens, 1,504 odd texts | all the same |

## Say something

```powershell
./chatterbox/Invoke-ChatterboxSpeech.ps1 -Weights ../chatterbox-turbo -Voice ../chatterbox-turbo/conds.pt -Text 'Hello there.' -Out ../hello.wav
```

`-Weights` is a folder with `t3_turbo_v1.safetensors`, `s3gen_meanflow.safetensors` and `merges.txt` from Chatterbox Turbo. On four 2.6 GHz cores, 7 seconds of speech take about 21: 12 for the text model, 7 for the mel, 3 for the sound.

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

`Chatterbox.Voice.ps1` makes the voice that both stages take, from any recording of one speaker that is longer than 5 seconds: `VoiceStages.ps1` holds the arithmetic. Nothing in it is tuned to a voice. The recording is a wave file of any sample rate, one channel or more.

```powershell
./chatterbox/Chatterbox.Voice.ps1 -Weights ../chatterbox-turbo -Recording ../recording.wav -Out ../somebody.safetensors
./chatterbox/Invoke-ChatterboxSpeech.ps1 -Weights ../chatterbox-turbo -Voice ../somebody.safetensors -Text 'Hello there.' -Out ../hello.wav
```

`-Weights` needs Turbo's `ve.safetensors` here too. The file is the one under "The voice file" above.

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

The lower numbers are 44.1 and 22.05 kHz, where the first change of sample rate follows Chatterbox's to 78 to 93 dB. A voice takes about 4 s on four threads of a 2.3 GHz server processor. No recording and nothing made from one is in this repository.

## Not here yet

- The Hexagon generator. Its passage mode (`-Schedule Layer` in `src/jobs/Kokoro.Generator60x16Run.ps1`) still knows only 256 and 128 channels, steps of 10 and 6 and a transform of 20. It needs a 64-channel section, steps of 8, 5 and 3 and a transform of 16, and scales measured on real speech. Kernels that are not about speech go to PSC.
- The Hexagon form of the two stages before the vocoder.

## Licences and watermark

Chatterbox's code is MIT, with parts from CosyVoice and others under Apache-2.0, and its model page gives the weights as MIT. Nothing of its code is copied here. Chatterbox adds Resemble AI's Perth watermark to its sound after the vocoder. This does not.
