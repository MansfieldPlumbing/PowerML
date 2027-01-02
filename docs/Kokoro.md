# Kokoroku

*Kokoro is PowerML's speech model. [What runs in PowerML, and what doesn't yet](../README.md#what-runs-today).*

**Offline neural speech synthesis on the Qualcomm Hexagon DSP, written in PowerShell.**

Kokoro turns English text into 24 kHz speech on a phone, with no network and no machine learning runtime. It is an independent implementation of the [Kokoro-82M](https://github.com/hexgrad/kokoro) voice model. A procedural front end reads the text on the CPU, and a depth-first generator renders the sound on the DSP. The generator's machine code is emitted directly from PowerShell: no C or C++ compiler, LLVM, QNN, ONNX Runtime or PyTorch takes part.

| OnePlus 11, Snapdragon 8 Gen 2 (SM8550) | Speed |
| --- | ---: |
| Generator alone, median of 15 runs | **214.5× real time** |
| Generator alone, slowest of the 15, the first | 199.5× |

*December 24, 2026, live generator. This leaves out reading the text. [How these are measured](#performance).*

*It's Kokoro. It's Hexagon. It's Pwsh.*

> **Status:** working research software. Speech runs end to end on the phone, but there is no packaged Android app or system text-to-speech service yet.

## Contents

[Quick start](#quick-start) · [Supported devices](#supported-devices) · [How it works](#how-it-works) · [PSC](#psc) · [Performance](#performance) · [Development](#development) · [Repository layout](#repository-layout) · [License](#license)

## Quick start

You need Windows x64 and [PowerShell 7.7](https://github.com/PowerShell/PowerShell/releases). Everything else is in the repository.

```powershell
git clone https://github.com/MansfieldPlumbing/PowerML.git
Set-Location PowerML
./Restore-PowerMLAssets.ps1                                 # model data, into ../Kokoroku-Heart-release-assets
./Build-PowerML.ps1 -OutputDirectory ../Kokoro-pair       # writes PowerML.ps1 and Kokoroku.dll
./Test-PowerML.ps1 -Package ../Kokoro-pair                # every check should pass
../Kokoro-pair/PowerML.ps1 -Mode Speak -Text 'The little bird flew home.' -Out ../hello.wav
```

`PowerML.ps1` and `Kokoroku.dll` are the whole PC release. Copy the two together into any writable folder. Large files are stored under `assets/` in parts of less than 45 MiB; restoring them checks each one against its SHA-256 in `PowerML.psd1`.

**On a phone:** follow [Speak on the phone from a fresh clone](../student/HeartOnDevice.md#speak-on-the-phone-from-a-fresh-clone). It needs a supported phone attached over USB, with the debug build of the host app installed.

## Supported devices

| Chip | Hexagon | VTCM | Status |
| --- | --- | ---: | --- |
| Snapdragon 8 Gen 2 (SM8550) | v73 | 8 MiB | Qualified on a OnePlus 11, with the sound matched to the PC by ear and by measurement |
| Snapdragon 8 Gen 3 (SM8650) | v75 | 8 MiB | Earlier builds of the generator ran on a Qualcomm Device Cloud test phone on December 23, 2026, with sound identical to the OnePlus 11's: [205× for the live generator and 195× for the document stream one](results/newer-snapdragon-chips-20261223.md). The current library hasn't run there |
| Snapdragon 8s Gen 3 (SM8635) | [v73](https://docs.qualcomm.com/nav/home/QNN_general_overview.html?product=924033590759186372) | 4 MiB | Not supported yet: the program loads, but the generator needs 7.6 MiB of VTCM |

VTCM is the DSP's fast on-chip memory. A 4 MiB layout has to be the same generator with the same audio, not a reduced one, and is open work.

## How it works

```text
  Text
   │
   ▼
  Front end (CPU)            pronunciation, timing, pitch, acoustic field
   │
   ▼
  Generator (Hexagon)        HMX convolutions, HVX activations and normalization
   │                         harmonic source and seeded noise
   ▼
  Spectral tail (Hexagon)    inverse transform
   │
   ▼
  24 kHz PCM
```

**Front end.** *Intrinsically motivated insight learning through representational restructuring and analogical transfer* is the goal it works towards. Today it learns reading rules from examples, keeps their exceptions, and can say why it reads a word as it does. [How the front end learns](../student/Learning.md) explains each part of that sentence and which parts exist.

**Generator.** Convolutions run depth-first on 32-frame tiles with bounded history, so intermediate activations stay in VTCM and memory use does not grow with the length of the text. Four HVX threads feed the matrix engine, while DMA moves weights in the background. The live generator starts once, takes text as it arrives, and stops on command. It never restarts between passages.

**Verification.** A change to scheduling must reproduce the approved audio byte for byte. A change to arithmetic is approved by listening first, and is reported as a change. The build of the live generator also proves that the state it carries from one span to the next leaves nothing out.

## PSC

[PSC](https://github.com/MansfieldPlumbing/PSC) is the PowerShell compiler that Kokoroku is built with. It compiles the typed PowerShell in this repository into `Kokoroku.dll`, and it provides the compiled tools that turn kernels into DSP programs. Everything specific to speech stays here. Everything reusable lives in PSC, where other models can use it.

PowerML always uses the current PSC: `$env:POWERML_PSC` (or the older `$env:KOKOROKU_PSC`) if it names a `PSC.ps1`, then a `PSC` folder beside this checkout, then the newest commit on GitHub. Each library is written with a file that names the PSC commit and hash that made it.

### Hexagon

PSC's `Hexagon` faculty is a code generator, assembler and linker for the Hexagon DSP. A kernel is data from beginning to end: there is no assembly text to write or parse.

| Stage | What happens |
| --- | --- |
| Kernels | PowerShell functions in [`src/kernels`](../src/kernels) describe each kernel from its parameters, such as channels, tile height and weight planes |
| Schedule | [`src/jobs`](../src/jobs) arranges kernels, DMA and threads into one job of about 900,000 steps |
| State check | The job is replayed with everything outside the saved state marked unknown; the build stops if an unknown byte is ever used |
| Merge | Builds of three lengths become one program that runs for any length |
| Packets | Steps are grouped into instruction packets by the issue rules of Hexagon v73, and hot loops are pipelined |
| Encode and link | Scalar, HVX and HMX instructions are encoded, branches and calls resolved, and the shared library written |

Building the whole generator takes under a minute. Trying a change to one kernel takes about 14 seconds:

| Build of the live generator | Before | With PSC |
| --- | ---: | ---: |
| Whole library | 6 min 18 s | **52 s** |
| After changing one kernel | 6 min 18 s | **14 s** |

*Four-core cloud machine, 2.1 GHz Xeon, December 24, 2026. The first build with a new PSC also compiles PSC's own tools, which adds about a minute and a half.*

```powershell
./tools/Export-LiveGenerator.ps1 -Work ./build/work -OutputDirectory ./build/generator

# After editing files in src/kernels
./tools/Export-LiveGenerator.ps1 -Work ./build/work -OutputDirectory ./build/trial -KernelsOnly
```

Both routes give the same library, byte for byte. A `-KernelsOnly` build is marked as a trial; a release always comes from a whole build.

## Performance

A speed is only meaningful with its device, input and boundary, so each is given here. "Real time" is seconds of speech divided by seconds of work.

| Measurement on SM8550 | Generator | Speed |
| --- | --- | ---: |
| Text to sound, 597 s story chapter, five passes | Document stream, `4f76ace` | 145–148× |
| Generator alone, 35.3 s in one call, median of 15 runs | Live | **214.5×** |
| Generator alone, 35.3 s in one call | Document stream, `a0b2c27` | 208× |

The live generator's library has the SHA-256 `8DA42660FF83727B936D252EB6F8690DC17175D39F63339E80F7B9F6CCD888B4`, and the same source always gives the same bytes. The live generator has also been timed from text to sound, one run per build. Those runs are in the [speed history](results/speed-history.md) and aren't quoted here while the front end's reading voice is still being worked on. The ready-made generator in `assets/` is still the document stream build.

The generator is an integer implementation with activations rounded between layers, a form approved by listening. It is not bit-identical to upstream PyTorch. The GPU is not used. Earlier results, with their methods and hashes, are in the [speed history](results/speed-history.md).

### An option that does less work

The generator refines the sound in 24 small steps, called residual pairs. `-PairAverages` builds it without four of them and adds each one's average in its place. **It is off by default and changes the sound slightly.** The sound the phone makes with it is still to be approved by listening.

| Generator alone, 35.3 s in one call, 15 runs each | Today's build | Without 4 of 24 pairs |
| --- | ---: | ---: |
| Median | 214.5× | 239.7× |
| Slowest after the first run | 201.4× | 229.3× |
| First run | 199.5× | 207.4× |

Both ran in one session on a warm phone, today's build first. Text to sound has not been measured with this option. [Method and hashes](results/generator-leave-out-pairs-sm8550-20261224.md).

Each voice speaks with one steady set of levels, in `student/voice-levels`: Heart and `af_alloy` have a file each, and the other 52 a row each in `packs.f32`, at Heart's loudness. [What changed on 2027-01-02, not yet heard](results/voice-changes-20270102.md).

## Development

```powershell
./Invoke-PowerMLDevelopment.ps1 Verify     # every repository check; needs no phone
```

[`tools/Invoke-HexagonSimulator.ps1`](../tools/Invoke-HexagonSimulator.ps1) checks every packet of a DSP library and runs it without a phone, on Linux, with Qualcomm's assembler and simulator. Those are for testing only and are not part of this repository.

Read [`AGENTS.md`](../AGENTS.md) before changing anything. It names the current way to do each job, and the rules for testing on a phone.

Open work:

- A front end with the full expressive range of the original voice
- A layout of the generator for phones with 4 MiB of VTCM
- Ordinary PowerShell loops compiled to Hexagon by PSC
- 48 kHz output and Opus encoding
- A packaged Android release

## Repository layout

| Path | Contents |
| --- | --- |
| [`PowerML.ps1`](../PowerML.ps1), [`PowerML.psd1`](../PowerML.psd1) | The front end, and the list of every stage, resource and hash |
| [`src/kernels`](../src/kernels) | Hexagon kernels |
| [`src/jobs`](../src/jobs) | The generator's schedule, and the other DSP jobs |
| [`src/hexagon`](../src/hexagon), [`Invoke-HexagonDevelopment.ps1`](../Invoke-HexagonDevelopment.ps1) | The connection to PSC and its Hexagon faculty |
| [`src/runspace`](../src/runspace) | The live session that feeds the generator |
| [`tools`](../tools) | Building, packaging and measuring |
| [`student`](../student) | Front end research and guides |
| [`docs/results`](results) | Dated measurements, including the failures |

## License

[Apache License 2.0](../LICENSE). The voice model derives from Kokoro-82M by hexgrad, also Apache-2.0. See [`NOTICE`](../NOTICE) and [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md).

Kokoro, as built here, is an independent project, not a product of Qualcomm or the Kokoro authors.
