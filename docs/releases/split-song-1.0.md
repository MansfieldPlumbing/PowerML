# Split-Song 1.0

> **Before you use it: the model's weights have terms of their own.** They are not part of this download or covered by its Apache 2.0 licence. The first run shows you the terms, asks, and only then downloads them (55 MB) from [their author's page](https://huggingface.co/adefossez/HTDemucs-6s). The [author says](https://github.com/adefossez/demucs#license) that they were trained on data inside Meta, which likely makes them CC BY-NC, so **no commercial use**, and that they can't make it clearer. Splitting a song also gives you no rights to it.

One command takes a song apart into six stems, **drums, bass, vocals, guitar, piano and other**, and opens a mixer in your browser: a slider, mute and solo for each stem, and a button that saves your mix. It all happens on your own computer.

## Get it

1. Install [PowerShell 7.5 or later](https://aka.ms/powershell), if you don't have it: `winget install Microsoft.PowerShell`
2. Download `Split-Song.zip` below and unpack it.
3. In that folder:

```powershell
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 song.mp3
```

On Windows you can also drop songs on `Split-Song.cmd`. Nothing is installed, and deleting the folder removes it.

## What it does

- Reads whatever Windows can play: MP3, M4A, FLAC, WMA, WAV and the sound of most videos. On Linux and macOS, and for other files, it uses `ffmpeg` if you have it.
- Writes six WAV files (44.1 kHz stereo, 32-bit float) and `Mixer.html`, which works without a network.
- Takes songs up to three hours long in about 2 GB of memory. The longest one tried, 61 minutes, took 43 minutes and 2.2 GB on GitHub's Ubuntu server.
- Runs on the processor: x64 with AVX-512 or AVX2, and ARM64. There is no graphics card support in this version.

## Measured

| Machine | Song | Time | |
|---|---|---:|---:|
| Intel Xeon, 2.3 GHz, 4 threads, Linux | 3:16 | 64 s | 3.1 times real time |
| GitHub's Ubuntu server, x64, 4 threads | 3:16 | 77 s | 2.6 times real time |
| GitHub's Windows server, x64, 4 threads | 3:16 | 89 s | 2.2 times real time |
| GitHub's Ubuntu server, ARM64, 4 threads | 3:16 | 108 s | 1.8 times real time |
| GitHub's Windows server, ARM64, 4 threads | 3:16 | 144 s | 1.4 times real time |
| GitHub's macOS server, ARM64, 3 threads | 3:16 | 293 s | 0.7 times real time |

One run each: `pwsh -File Split-Song.ps1 "NEFFEX - Fight Back.mp3" -NoOpen`. The time is for splitting and writing, without reading the file or loading the model. These are shared servers; a computer at home hasn't been timed yet.

**Accuracy.** On the same 7.8 seconds of a song, the stems differ from those of the authors' own program (demucs 4.0.1, PyTorch 2.16) by 87 to 121 dB below the stem. `Test-Layers.ps1` in the repository checks every kind of layer against its textbook formula.

## Known limits

- Piano is the weakest stem, by the author's own account. Expect some bleed and artifacts there.
- The six stems don't add up to exactly the song, so all sliders at 100% is close to it but not the same.
- Not tried on: a computer at home, Windows 10, a processor older than AVX2.

## Credits

The model is **Demucs v4** (`htdemucs_6s`) by **Alexandre Défossez** and colleagues at **Meta**: Simon Rouard, Francisco Massa and Alexandre Défossez, [*Hybrid Transformers for Music Source Separation*](https://arxiv.org/abs/2211.08553), and Alexandre Défossez, [*Hybrid Spectrogram and Waveform Source Separation*](https://arxiv.org/abs/2111.03600). Their code is under the MIT licence. All the hard work of making a model that hears a song this way is theirs.

This version is an independent implementation in typed PowerShell, compiled by [PSC](https://github.com/MansfieldPlumbing/PSC). It is not made or endorsed by Meta or by the authors.

SHA-256 of `Split-Song.zip`: `eacb79b20651121ded6f2497bdc49bb5e34830d2428c6bae827dda555eebe5da`
