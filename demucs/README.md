# Split a song into six stems, and mix them

One command takes a song apart into **drums, bass, vocals, guitar, piano and other**, and opens a mixer in your browser: a slider, mute and solo for each stem, and a button that saves your mix. It runs on your own computer. Nothing is uploaded.

The model is Demucs v4 (`htdemucs_6s`) by Alexandre Défossez and others at Meta. Here it is written in typed PowerShell and compiled by [PSC](https://github.com/MansfieldPlumbing/PSC): no Python, no machine learning runtime. It runs on the processor, in Windows, Linux and macOS.

> **The weights have terms of their own.** They are not in this repository and not covered by its licence. The first run shows the terms, asks, and downloads them from [their author's page](https://huggingface.co/adefossez/HTDemucs-6s). The [author says](https://github.com/adefossez/demucs#license) that they were trained on data inside Meta, which likely makes them CC BY-NC (no commercial use), and that they can't make it clearer.

## Use it

You need [PowerShell 7.5 or later](https://aka.ms/powershell) (`winget install Microsoft.PowerShell`). Then, in the folder `demucs`:

```powershell
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 song.mp3
```

On Windows you can also drop songs on `Split-Song.cmd`.

The download on the release page holds the compiled part, in `bin`. In a clone of this repository, the first run compiles it, which takes about a minute and PowerShell 7.7, a [preview release](https://github.com/PowerShell/PowerShell/releases) for now.

Beside the song you get a folder called `song stems`, with six WAV files and `Mixer.html`. The page opens when the first seconds are ready and keeps up while the rest is split. Later, just open it again: it needs no network and nothing installed.

| Switch | What it does |
|---|---|
| `-OutDir D:\stems` | Puts the folder somewhere else |
| `-Threads 4` | Uses that many of the processor's threads. By default all of them |
| `-NoMixer` | Only the six WAV files |
| `-NoOpen` | Makes the page but doesn't open it |
| `-AcceptWeightsTerms` | Doesn't stop to ask, for scripts |

`Get-Help .\Split-Song.ps1 -Full` has the rest.

**Files it reads.** On Windows, whatever Windows can play. Elsewhere, and for anything else, whatever `ffmpeg` reads if it is installed. WAV at 44.1 kHz always works.

**Room it needs.** About 2 GB of free memory on a processor, however long the song is. On disk, about 210 MB for each minute of music, two fifths of it for the mixer. Songs can be up to three hours long.

## Good to know

- **All sliders at 100% is close to the song, not the song itself.** The model's six stems don't add up to it exactly.
- **Nothing clips.** Stems are 32-bit floats, and a saved mix that would be too loud is turned down, and the page says by how much.
- **Piano is the weakest stem,** by its [author's own account](https://github.com/adefossez/demucs): expect some bleeding and artifacts there.

## What is where

| File | |
|---|---|
| `Split-Song.ps1` | The command: the weights and their terms, the folders, the mixer page |
| `Split-Song.cmd` | Starts it for songs dropped on it |
| `Demucs.ps1` | The model, and all that touches the sound: reading songs, cutting and joining, WAV files. Typed classes for PSC |
| `Build-Demucs.ps1` | Has PSC compile `Demucs.ps1`, for processors that work on 16, 8 or 4 numbers at a time |
| `Test-SplitSong.ps1` | Checks everything but the model, with known answers in its place. Needs no weights |
| `Test-Layers.ps1` | Checks every kind of layer against the textbook formula, with or without the weights |
| `hexagon/`, `Test-DemucsPhone.ps1` | A test of the model on a phone's Hexagon chip, with [its own page](https://github.com/MansfieldPlumbing/PowerML/blob/main/demucs/hexagon/README.md) |
| `directml/` | An earlier build for graphics cards, with [its own page](https://github.com/MansfieldPlumbing/PowerML/blob/main/demucs/directml/README.md) and measurements. The command doesn't use it |

## Is it the same model?

Yes. For the same 7.8 seconds of sound, this and the authors' own program (demucs 4.0.1 on PyTorch 2.16) give the same stems: the difference lies 87 to 125 dB below them, 87 being the piano, which was nearly silent there.

Two choices differ from the authors' command line. It shifts the song by a random amount first, so its result changes a little from run to run; this doesn't, so a song always gives the same stems. And the last piece here ends where the song does, instead of being filled up with silence.

A 3:16 song took 64 seconds on four threads of an Intel Xeon at 2.3 GHz, 3.1 times as fast as it plays: `pwsh -File Split-Song.ps1 song.mp3`.
