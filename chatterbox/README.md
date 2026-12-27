# Chatterbox on this generator

Chatterbox's last stage, the vocoder, is the same family of generator as Kokoro's. The PC generator in `Kokoroku.ps1` (`Invoke-OfflineGenerator`) takes a form, and Chatterbox's form is here. With no form named it is Kokoro's generator, and its sound is unchanged to the byte.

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
$chatterbox = Open-ChatterboxGenerator (./Kokoroku.ps1 -Mode Api) ../s3gen_meanflow.safetensors
$sound = Invoke-ChatterboxGenerator $chatterbox $mel
```

PSC beside the checkout compiles `GeneratorTransform.ps1` on first use.

## Checked

`Test-Chatterbox.ps1 -Reference <folder> -Against <another checkout>` first speaks three sentences as Heart with both checkouts and compares every sample. Then it compares every number with what Chatterbox's own Python made from the same weights, mel and draws. With stand-in weights, on 2.4 s: the mel matches to 131 dB, the pitch to 119 dB, the source to 136 dB and the sound to 122 dB. With the pitch read from the mel, rounding adds up in the phase and the sound matches to 68 dB. That difference is far below the sound.

Heart is the same to the bit from this checkout and from main, in all three sentences. With Chatterbox's real weights (`s3gen_meanflow.safetensors`, SHA-256 `d65cb687...`) and the mel that its own text model made for "The little bird flew home before the rain began." the pitch matches to 126 dB and the sound to 97 dB. A speech recognizer reads every word right in that sentence and one of 19 words.

The makers' own model files, and the steps of an ONNX program that sends the start token twice, were also run on a PC's processor: both speak clearly, so the second start token does no harm. The published ONNX files turn the tokenizer's two end marks into the same two start tokens.

## Not here yet

- The Hexagon generator. Its passage mode (`-Schedule Layer` in `src/jobs/Kokoro.Generator60x16Run.ps1`) still knows only 256 and 128 channels, steps of 10 and 6 and a transform of 20. It needs a 64-channel section, steps of 8, 5 and 3 and a transform of 16, and scales measured on real speech. Kernels that are not about speech go to PSC.
- The stages before the vocoder: the text model, and the one that turns its tokens into the mel.

## Licences and watermark

Chatterbox's code is MIT, with parts from CosyVoice and others under Apache-2.0, and its model page gives the weights as MIT. Nothing of its code is copied here. Chatterbox adds Resemble AI's Perth watermark to its sound after the vocoder. This does not.
