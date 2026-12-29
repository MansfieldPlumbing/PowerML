# Split a song into six stems, and mix them

One command takes a song apart into **drums, bass, vocals, guitar, piano and other**, and opens a mixer in your browser: a slider, mute and solo for each stem, and a button that saves your mix. It runs on your own computer. Nothing is uploaded.

The model is Demucs v4 (`htdemucs_6s`) by Alexandre Défossez and others at Meta. Here it is written in PowerShell, which is all you need: no Python, no runtime to install. It runs on a DirectX 12 graphics card in Windows, or on the processor in Windows, Linux and macOS.

> **The weights have terms of their own.** They are not in this repository and not covered by its licence. The first run shows the terms, asks, and downloads them from [their author's page](https://huggingface.co/adefossez/HTDemucs-6s). The [author says](https://github.com/adefossez/demucs#license) that they were trained on data inside Meta, which likely makes them CC BY-NC (no commercial use), and that they can't make it clearer.

## Use it

You need [PowerShell 7.5 or later](https://aka.ms/powershell) (`winget install Microsoft.PowerShell`). Then, in the folder `demucs`:

```powershell
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 song.mp3
```

On Windows you can also drop songs on `Split-Song.cmd`.

Beside the song you get a folder called `song stems`, with six WAV files and `Mixer.html`. The page opens when the first seconds are ready and keeps up while the rest is split. Later, just open it again: it needs no network and nothing installed.

| Switch | What it does |
|---|---|
| `-OutDir D:\stems` | Puts the folder somewhere else |
| `-Device Processor` | Leaves the graphics card alone. `Graphics` uses nothing but the card. By default it picks |
| `-NoMixer` | Only the six WAV files |
| `-NoOpen` | Makes the page but doesn't open it |
| `-AcceptWeightsTerms` | Doesn't stop to ask, for scripts |

`Get-Help .\Split-Song.ps1 -Full` has the rest.

**Files it reads.** On Windows, whatever Windows can play. Elsewhere, and for anything else, whatever `ffmpeg` reads if it is installed. WAV at 44.1 kHz always works.

**Room it needs.** About 2 GB of free memory on a processor, however long the song is. On disk, about 200 MB for each minute of music, a third of it for the mixer. Songs can be up to three hours long.

## Good to know

- **It checks the graphics card.** Some cards, above all overclocked ones, give wrong numbers without saying so. Before and after each song the card works out a made-up piece with a known answer. If that is wrong, the song goes to the processor instead, or you are told not to trust the stems.
- **All sliders at 100% is close to the song, not the song itself.** The model's six stems don't add up to it exactly.
- **Nothing clips.** Stems are 32-bit floats, and a saved mix that would be too loud is turned down, and the page says by how much.
- **Piano is the weakest stem,** by its [author's own account](https://github.com/adefossez/demucs): expect some bleeding and artifacts there.

## What is where

| File | |
|---|---|
| `Split-Song.ps1` | The command: weights, reading songs, cutting and joining, WAV files, the mixer page |
| `Split-Song.cmd` | Starts it for songs dropped on it |
| `Test-SplitSong.ps1` | Checks all of that with a stand-in for the model. Needs no weights |
| `processor/` | The model on a processor. `Test-Processor.ps1` checks every kind of layer against the textbook formula, with or without the weights |
| `directml/` | The model on a graphics card, with [its own page](directml/README.md) and measurements |

## Is it the same model?

Yes. For the same 7.8 seconds of sound, the processor side and the authors' own program (demucs 4.0.1 on PyTorch 2.16) give the same stems: the difference lies 87 to 124 dB below them, 87 being the piano, which was nearly silent there. The graphics side was held against the same arithmetic in ONNX Runtime: 124 dB on a Radeon Pro V340L.

Two choices differ from the authors' command line. It shifts the song by a random amount first, so its result changes a little from run to run; this doesn't, so a song always gives the same stems. And the last piece here ends where the song does, instead of being filled up with silence.

On a processor, a 3:16 song took 50 seconds on four threads of an Intel Xeon at 2.3 GHz, 3.9 times as fast as it plays: `pwsh -File Split-Song.ps1 song.wav -Device Processor`.
