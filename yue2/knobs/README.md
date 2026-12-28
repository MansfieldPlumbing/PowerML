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

TIMES
