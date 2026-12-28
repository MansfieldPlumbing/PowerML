# YuE2 knobs page

A page on your own computer for making songs with YuE2: paste lyrics, turn knobs, line up rounds, leave, then tap the takes in order of quality and mark what is wrong. No AI service, no cloud: the page is served on `localhost` only, and the songs are made on this computer's processor. PowerShell 7 and one page of HTML.

    ./Get-KnobsFiles.ps1                                  # lists what is needed, with sizes; downloads nothing
    ./Get-KnobsFiles.ps1 -Get ggml, words, sound          # about 296 MB
    ./Start-Knobs.ps1                                     # opens the page; Ctrl+C stops it

It also needs one set of weights. `Start-Knobs.ps1` looks in `C:\Dev\YuE2-phone-test-4\model`, where a 4-bit file already is on Scott's laptop. For another place: `-Weights <file or folder>, ...`. The page offers every file it finds, so precision is a choice of file. Files made of the writer alone, without the sound half, don't work.

| Download | MB | Needed |
|---|---:|---|
| `ggml`, llama.cpp b13723 for Windows | 27.8 | yes |
| `words`, YuE2's word list | 2.6 | yes |
| `sound`, YuE2's decoder at 16 bits | 265.2 | yes |
| `q4`, weights at 4 bits | 2,665.6 | one set of weights |
| `q2`, at 2 bits (Q2_K) | 1,916.5 | optional |
| `q8`, at 8 bits | 4,264.2 | optional |
| `bf16`, at 16 bits | 7,261.5 | optional |

YuE2's weights are CC BY-NC 4.0. Every download is checked against its SHA-256.

## What it keeps

`~/YuE2-knobs/rounds/<date>` has one folder a round: `round.json` (every knob and seed), the scores, the codes, `take-N.wav`, `times.json`, and `marks.json`, which is written again at every tap with the rank, the tags, the comment and all the settings beside each other. Stop and "Go on" keep what is finished.

## How it works

- `Start-Knobs.ps1` is the server and the queue. It starts a maker when there is work, and the maker leaves when the queue is empty, which frees its memory.
- `Maker-Cpu.ps1` is the maker for the processor. The page only knows its folders, described at the top of the file, so a maker for the phone can take its place with `-Maker`.
- The engine is `../song-handoff/scripts`. The takes of a round that share a tune are sung together, with one read of the weights for all of them; each comes out with the same codes as alone.
- Lyric guidance 1 turns guidance off. Tempo, meter and key are written into the first lines of the score she then finishes.
- The time estimate has its shape from one cloud computer and is scaled by the rounds this computer has finished.
- `Test-Knobs.ps1` makes a three-second round through the running page and checks the result.

## Measured

Text to WAV for one take of 30 s, lyric guidance 2, 8 sound passes, on December 28, 2026, on a 4-core cloud computer (Xeon, 2.1 GHz), one run:

| Weights | Seconds | How |
|---|---:|---|
| 4 bits (Q4_0) | 540, and 79 more when she writes the tune | whole clip through the page |
| 2 bits (Q2_K) | about 370 | worked out from timed parts, scaled by the 4-bit clip |
| 8 bits (Q8_0) | about 525 | the same |
| 16 bits (BF16) | about 495 | the same |

At 4 bits: 196 s singing, 296 s sound passes, 48 s decoding. Four takes sing in about 2.7 times the time of one, but each needs its own sound passes, so four takes of 30 s come to about half an hour. Fewer sound passes is the biggest saving, and changes the sound.

It ran on Windows at GitHub (`windows-latest`, PowerShell 7, 4-bit weights): three-second rounds with a pasted score and with none, ranking and marks included.

On December 28, 2026, the Latitude 5320 completed a three-second page smoke test and one 30-second Q4 take. Queue submission to the first observed ready WAV took 753.8 s. Peak sampled maker-tree working set was 8.75 GB. See the [measurement and settings](results/2026-12-28-latitude-5320.md) for the scope and weight identity.

The other precisions and "She writes it" have run on Linux only. The same seed can give a different take on another kind of processor, because the math library rounds differently there.

Plan on about 9 GB of free memory at 4 bits: 2.7 GB of weights and 5.5 GB while a take is decoded.
