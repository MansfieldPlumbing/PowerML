<!-- Generated from docs/README.template.md by tools/Update-Readme.ps1. -->

# PowerML

> ***Intrinsically motivated insight learning through representational restructuring and analogical transfer.***

That is what PowerML is working towards. The speech model's front end has the first parts of it, and [How the front end learns](student/Learning.md) says which parts exist today.

**Machine learning models written out in PowerShell and compiled straight to the chip.**

PowerML expresses model arithmetic in typed PowerShell and compiles it through [PSC](https://github.com/MansfieldPlumbing/PSC). The native execution path targets the hardware directly. Existing Windows graphics results below used DirectML as a reference and do not establish native acceptance. Nothing on the phone uses ONNX Runtime, QNN or PyTorch, and the DSP code does not come from a C++ compiler.

Speech is the furthest along. The other models are at different stages, and the table says which.

> **Status:** research software. There is no app to download yet. The speech model runs from text to sound on a phone. On a PC's processor, Chatterbox, Demucs, Qwen3.5-4B and Ternary Bonsai 2.5 27B run from start to finish too.

## What runs today

Checked against the recorded results on January 1, 2027. "Runs" means there is a record of it running on that hardware. A simulator doesn't count as a phone.

| Model | Where | What ran | Speed | What's missing | Code |
| --- | --- | --- | --- | --- | --- |
| **Kokoroku**, text to speech | OnePlus 11 | Text to sound, any length | Generator alone: [214.5× real time](docs/results/generator-leave-out-pairs-sm8550-20261224.md), median of 15 runs; slowest 199.5× | A more expressive reading voice, and an app | Main branch |
| **Demucs v4**, splits a song into six stems | OnePlus 11 | One passage | [5.85 s of music in 384 ms](docs/results/phone-page-fix-sm8550-20261225/demucs/README.md), best of 5 turns in one run | That was an older build, patched by hand. The [current source](demucs/hexagon/README.md), with one command to test it, has only run in a simulator | Main branch |
| | PC processor | Whole songs, with [one command and a mixer page](demucs/README.md) | A 3:16 song in 64 s on four threads of a 2.3 GHz Xeon | A graphics card | Main branch |
| | PC graphics card, Radeon Pro V340L | Test music in 7.8 s pieces, on DirectML | [About 1.0 s for 7.8 s of music](demucs/directml/README.md) | A check on another card. This one was timed at 300 MHz and gave wrong answers at higher clocks | Main branch, kept to compare with |
| **Chatterbox Turbo**, speech in a cloned voice | OnePlus 11 | The last stage only (the vocoder), on one built-in sentence | [5.12 s of speech in 50.2 ms](docs/results/phone-page-fix-sm8550-20261225/chatterbox-vocoder/README.md), best of 5 turns in one run | That was an older build too, patched by hand. The [current build](chatterbox/hexagon/README.md) takes any sentence, and has only run in a simulator. The stages before it run on the PC, and so does the final inverse transform | Main branch |
| | PC processor | A recording and any text to sound | [27 s of speech in 34 s](chatterbox/README.md) on four shared 2.6 GHz server cores | Faster than real time there. Windows has only been tried on [GitHub's machines](.github/workflows/chatterbox.yml) | [Main branch](chatterbox/README.md) |
| **Stable Diffusion 1.5**, pictures | PC graphics card, DirectML | Each network by itself, on Microsoft's software renderer | None recorded | [A finished picture](stable-diffusion/README.md) on a real card. Nothing for the phone is in this repository | Main branch, kept to compare with |
| **YuE2**, music | OnePlus 11 | The token writer at 4 bits, every token as expected | [54 tokens a second](yue2/phone-test/README.md) in a 30 s song, 31.6 near the end of a long one. Playing as it writes needs 25 | The half that turns tokens into sound. [These scripts](yue2/song-handoff/HANDOFF.md) make whole songs on a computer's processor, and [a page with settings](yue2/knobs/README.md) makes short ones | Main branch |
| **Ternary Bonsai 2.5 27B**, text | PC processor | A prompt in, text out, with [the same numbers as Apple's MLX](docs/results/bonsai-2.5-27b-text-20261230.md) | About 2 tokens a second on four cloud cores | Speed | Main branch, `qwen/Qwen.ps1` |
| | OnePlus 11 | Parts on the Hexagon chip, each exact: one [full attention layer](experiments/bonsai-attention/README.md), the [feed-forward half](experiments/bonsai-feed/README.md) that all 64 layers share, and the pieces of a [recurrent layer](experiments/ring-stream/README.md) | 128 rows: four layers in one call, 21.8 ms | The whole model has not run on the chip. [Where it stands](docs/bonsai-status.md) | Main branch, `experiments` |
| **Qwen3.5-4B**, text | PC processor | A prompt in, text out, [checked against the original](docs/results/qwen3.5-4b-first-text-20261228.md) | About 4.6 tokens a second on four cloud threads, one run | The phone | Main branch, `qwen/Qwen.ps1` |

"Generator alone" is the part that turns prepared speech data into sound. It leaves out reading the text. Text to sound has been timed too, one run per build, and those runs are in the [speed history](docs/results/speed-history.md).

## Try the speech model

You need Windows x64 and [PowerShell 7.7](https://github.com/PowerShell/PowerShell/releases).

```powershell
git clone https://github.com/MansfieldPlumbing/PowerML.git
Set-Location PowerML
./Restore-PowerMLAssets.ps1                                 # model data, into ../Kokoroku-Heart-release-assets
./Build-PowerML.ps1 -OutputDirectory ../PowerML-pair       # writes PowerML.ps1 and Kokoroku.dll
./Test-PowerML.ps1 -Package ../PowerML-pair                # every check should pass
../PowerML-pair/PowerML.ps1 -Mode Speak -Text 'The little bird flew home.' -Out ../hello.wav
```

That speaks on the PC. To run it on a phone, follow [Speak on the phone from a fresh clone](student/HeartOnDevice.md#speak-on-the-phone-from-a-fresh-clone). You need a supported phone on USB with a debug build of the host app, which you build yourself.

## Speak in a voice from a recording

[Chatterbox Turbo](chatterbox/README.md) by Resemble AI, on a PC's processor. The first run fetches its weights, 3 GB, and checks them.

```powershell
./chatterbox/Chatterbox.ps1 -Recording ../me.wav -Text 'The little bird flew home.' -Out ../bird.wav
```

Use your own voice, or a voice whose owner has said yes.

## Phones

These results are for the speech generator. On phones, Demucs and Chatterbox have only run on the OnePlus 11.

| Chip | Result |
| --- | --- |
| Snapdragon 8 Gen 2 (SM8550) | Works. This is the OnePlus 11 that everything is developed on |
| Snapdragon 8 Gen 3 (SM8650) | [Earlier builds gave identical sound](docs/results/newer-snapdragon-chips-20261223.md) on a Qualcomm test phone. Today's build hasn't run there |
| Snapdragon 8s Gen 3 (SM8635) | Doesn't work yet. The generator needs 7.6 MiB of the chip's fast memory, and this chip has 4 |
| Snapdragon 8 Elite Gen 5 (SM8850) | [Doesn't work yet.](docs/results/newer-snapdragon-chips-20261223.md) The generator loads, then stalls |
| Snapdragon 8 Elite (SM8750) | Not tried |

## How it works

1. **Write the model out.** Every step becomes plain arithmetic, from input to output, and is checked against the original model.
2. **Settle what never changes.** Tables, memory layout and the order of work are fixed when the model is built, so the chip doesn't work them out while it runs.
3. **Compile it for the chip.** For Hexagon, PSC turns the kernels into machine code, packs the instructions and writes the library. Earlier graphics demonstrations used DirectML as a reference; native execution follows the PSC contract.
4. **Check it on real hardware.** A simulator can miss faults. The first phone builds of Demucs and Chatterbox both had a memory fault that the simulator had passed.

### The fast way to a phone build

Build the library once and send the work as data. Chatterbox, YuE2, Demucs and Mage do that: their phone library walks lists of 32-byte steps, so a new sentence changes the data file and not the program. They share PSC's `ProgramPlan` and `StepRunner`. For the speech generator, `tools/Export-LiveGenerator.ps1 -KernelsOnly` rebuilds after a kernel change in 14 seconds, where the whole library takes 52. [`AGENTS.md`](AGENTS.md) opens with the table of what to use.

The [Kokoroku page](docs/Kokoro.md) covers the speech model in depth: its design, its use of PSC, build times and every measurement.

## Working on it

Read [`AGENTS.md`](AGENTS.md) first. It names the current way to do each job. For Bonsai on the phone, start at [where it stands](docs/bonsai-status.md). To run the repository checks, which need no phone:

```powershell
./Invoke-PowerMLDevelopment.ps1 Verify
```

Dated measurements, including the failures, are in [`docs/results`](docs/results). Many files still carry the project's earlier name, Kokoroku, which is now the name of the speech model.

## Licenses

The code is under the [Apache License 2.0](LICENSE). Model weights have their own terms, and only the speech model's data is included here.

| Model | Weights |
| --- | --- |
| Kokoroku | Derived from [Kokoro-82M](https://github.com/hexgrad/kokoro) by hexgrad, Apache-2.0 |
| Demucs v4, six stems | Made by Meta. **Likely non-commercial only**: the [author says](https://github.com/adefossez/demucs#license) the license is probably CC BY-NC and can't clarify it further |
| Chatterbox Turbo | By Resemble AI, [listed as MIT](https://huggingface.co/ResembleAI/chatterbox-turbo). The original adds an inaudible watermark to its speech; this version doesn't |
| Stable Diffusion 1.5 | CreativeML OpenRAIL-M, which forbids some uses |
| YuE2 | By M-A-P, CC BY-NC 4.0: **non-commercial only** |
| Ternary Bonsai 2.5 27B | By Prism ML, Apache 2.0 |
| Qwen3.5-4B | By the Qwen team at Alibaba Cloud, Apache 2.0 |

See [`NOTICE`](NOTICE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). PowerML is an independent project, not a product of Qualcomm or of the models' authors.
