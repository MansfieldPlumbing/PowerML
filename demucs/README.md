# Split a song into six stems, and mix them

One command takes a song apart into **drums, bass, vocals, guitar, piano and other**, and opens a mixer in your browser: a slider, mute and solo for each stem, and a button that saves your mix. It runs on your own computer. Nothing is uploaded.

The model is Demucs v4 (`htdemucs_6s`) by Alexandre Défossez and others at Meta. Here it is written in PowerShell and runs on a DirectX 12 graphics card or on the processor, with no Python.

> **The weights have terms of their own.** They are not in this repository and not covered by its licence. The first run shows the terms, asks, and downloads them from [their author's page](https://huggingface.co/adefossez/HTDemucs-6s). The [author says](https://github.com/adefossez/demucs#license) that they were trained on data inside Meta, which likely makes them CC BY-NC (no commercial use), and that they can't make it clearer.

## Use it

You need [PowerShell 7.4 or later](https://aka.ms/powershell) (`winget install Microsoft.PowerShell`). Then, in the folder `demucs`:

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

**Room it needs.** About 4 GB of free memory on a processor, however long the song is. On disk, about 200 MB for each minute of music, a third of it for the mixer. Songs can be up to three hours long.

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
| `directml/` | The model itself, for graphics cards and processors, with [its own page](directml/README.md) and measurements |
