# Chatterbox's vocoder on the phone's Hexagon chip

The last of Chatterbox's stages, from the mel to sound, for Snapdragon 8 Gen 2 (SM8550). The PC does the stages before it. One command says any sentence in any voice, runs the vocoder on the phone, compares the sound with the PC's and times it:

```powershell
./chatterbox/hexagon/Test-ChatterboxOnPhone.ps1 -Recording ../me.wav -Text 'The little bird flew home before the rain began.'
```

It needs a OnePlus 11 or another SM8550 phone on USB with the Kokoro app on it, PowerShell 7.7, and a whole PSC checkout beside this one. Nothing plays and nothing is installed. The first run for a voice takes a few minutes, because it builds the job. After that, any other sentence in the voice takes the same job. The result is in `build/chatterbox/phone`: `phone-result.txt`, `phone.wav` and `pc.wav`.

**PASS** means that every passage came to its end on one thread and on six with the same numbers, and that the sound is within 40 dB of the PC's. On anything else it says **STOP**: don't run it again, and keep `phone-result.txt`.

## How it works

| File | |
|---|---|
| `Chatterbox.Program.ps1` | The vocoder's stages as calls of PSC's kernels: the way in, three steps up, their windows, and the step of every tensor |
| `New-VocoderJob.ps1` | The weights in the chip's order, the two libraries, on one thread and on six, and where a passage goes |
| `Test-ChatterboxOnPhone.ps1` | The command |

- The job is made once for 256 frames of mel, 5.12 s, and has places for a mel and for the spectra of its source. Another sentence only fills those places again.
- Longer speech goes in passages that overlap by 32 frames. A row of the answer depends on fewer than 16 frames on each side, so the middle parts fit together without a seam. A shorter one repeats its last frame, which is silence.
- All numbers on the chip are whole: 16 bits for the values, 8 bits for the weights, with a step for each channel. The steps come from the largest values that six sentences on the PC reach, with 1.4 times the room.
- Fast memory is asked for in pages of 4 MB, and no matrix read crosses one. The first phone build did not ask, and had a memory fault.
- The last inverse transform still runs on the PC.

## Checked

December 29, 2026, on Linux with PSC `5fbc75e`, in QEMU 8.2 with a stand-in for the matrix unit (the runner from [pull request 19](https://github.com/MansfieldPlumbing/PowerML/pull/19), which stays out of this repository because it is C and Python):

| Sentence | Passages | Against the PC's sound |
|---|---:|---:|
| 7.36 s | 2 | 51.4 dB |
| 2.52 s, in the same job | 1 | 55.6 dB |

**This build has not run on a phone.** An older build for one built-in sentence did, in [50.2 ms for 5.12 s](../../docs/results/phone-page-fix-sm8550-20261225/chatterbox-vocoder/README.md). The libraries have not been through Qualcomm's assembler either (`tools/Invoke-HexagonSimulator.ps1 -Mode Check`), because that needs Qualcomm's license accepted.
