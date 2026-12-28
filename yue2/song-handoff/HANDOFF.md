# YuE2 song work, handed off

Stopped on December 27, 2026. These are the scripts, the scores, the lyrics and the seeds (`seeds.txt`). The engine was C# at first. It is now all PowerShell, and it makes the same codes and the same sound.

**To run it,** set `YUE2_WORK` to a folder holding `q8.gguf` (YuE2 with 8-bit weights), `vae16.gguf` (its decoder) and `tik.txt` (its token list), and `YUE2_GGML` to a folder holding ggml's two built libraries, `libggml-base` and `libggml-cpu`. None of those are here. Then, from `scripts/`:

    ./perform.ps1 band band 61 0 -
    ./perform.ps1 song lead 71 1 band
    ./paint.ps1 song song 8
    ./sound.ps1 song

It has only run on Linux with PowerShell 7.5.4. It needs about 15 GB of memory for a full song.

YuE2's weights are CC BY-NC 4.0. Everything was made with the full 8-bit writer in the cloud, and nothing here has been timed on a phone.

## 1. Song rules already in use

None of these came from a Max Martin source we checked. They are Scott's song form, plus ideas we tried. File names are in `scripts/`.

| Rule | Where |
|---|---|
| Form: intro, verse 1, interlude, verse 2, chorus, verse 3, harder chorus, bridge, drop-out under a soaring chorus, band back in, short outro | `form.ps1`, `$p.Sections` (lines 8 to 20) |
| Sections are 4 or 8 bars, changes land on bar lines, and she sings 4 bars at a time | `form.ps1`, `perform.ps1` |
| The hook uses the same four short lines in every chorus, one line a bar; verse lines take two bars | `form.ps1`, `$h`, `Lines`, `BarsPerLine` |
| The intro melody comes back in the interlude (instrument only) | `form.ps1`, `$hook` |
| The second and last full choruses add brass and ask for the most energy. It came out barely louder than the first | `form.ps1`, `Chorus2`, `Chorus3` |
| Verse bass is short, leaves gaps under her and answers after her lines; the held sub waits for the chorus (the interlude has some) | `form.ps1`, `$gap` |
| The bridge gets its own words and is steered away from the chorus words | `form.ps1`, `AvoidLines`; `SongForm.ps1`, `Away()` |
| The song ends on her last line, with no fade. The posted file was also trimmed by hand | `form.ps1`, `Outro` |
| The bridge can be held to a share of the song | `Check()` in `SongPlan.ps1` and `SongForm.ps1`. Only `dubplan.ps1` sets it (60%). `form.ps1` doesn't, so its bridge starts at bar 48 of 72 (67%) and the band returns at bar 60 (83%) |

Not in any file: matching syllables or melody between lines, a pre-chorus, a melodic peak saved for the chorus, or a limit on when the first chorus arrives. In the full song it arrives at 38 seconds.

## 2. What we tried on melody, and what Scott said

**None of the songs below tested a real vocal melody.** No result below isolates the tune, and Scott gave no verdict on melody itself.

| Tried | Her tune | Scott |
|---|---|---|
| Fast rap, with and without a score (`fast-rap.abc`) | Near-monotone, with accents | "a rap of some variety", about the set |
| Dubstep clip 1 (`dubstep-clip-1.abc`) | Hand-written verse, and a chorus that rises over five pitches | Clips 1 and 4 "weren't that bad". Clip 4 had no score |
| Verse and chorus from the plan (`verse-chorus-lead.abc`) | Two-note placeholder | Plan alone "sucked"; hearing the band softly "finally decent"; hearing it strongly "the hotness" |
| Lyrics and a style line, no score, three seeds | YuE2's own | "all 3 sound great" |
| 40-bar song on the voiceless band (`forty-bar-lead.abc`) | Two-note placeholder | "not perfect", but like it was raised with "a book by max martin" on the top shelf. Scott didn't name the song; this is our reading |
| Full form, 72 bars (`full-form-lead.abc`) | Two-note placeholder | "kind of rough", and it seemed to clip when it goes hard. The file peaks at 0.876, so the cause is unknown |

The blind test of letting her hear the band has no picks yet, so that feature is unproven.

## 3. Why the score came out as two notes

`Score()` never had a melody to write. It counts syllables and fills in fixed pitches, ignoring the chord under them.

- **Verses, F and A:** `scripts/SongForm.ps1` lines 30 and 31, and `scripts/SongPlan.ps1` lines 29 and 30. For a two-bar line of more than 8 syllables, `$q%4 -eq 2 ? 'A4':'F4'` writes F, with A on the third note of every four.
- **Short lines, also two notes:** the second half of the same line repeats one pitch and ends on another. In `SongPlan.ps1` they are always c and f. In `SongForm.ps1` they come from `Notes`, default c and f. `form.ps1` sets F and A for the bridge (line 16), and f and high c for the soaring chorus (line 17).

That was a rhythm placeholder I wrote and never replaced. In F minor the A is A flat.

## 4. What I would do next

That test is now under way, as a whole song and not one chorus: the same words, seed, style and chords, YuE2's own tune against a written melody. After Scott's pick, put a real tune in the plan's `Score()` in place of the placeholder.

## The engine, now in PowerShell

- `Tokenizer.ps1`: text to YuE2's exact token numbers.
- `Ggml.ps1`: declares ggml's functions from PowerShell. ggml itself is a C library and still does the math.
- `Yue2.ps1`: `Yue2Writer` chooses each code. It pushes toward the lyrics by comparing with a copy of the prompt without them, pushes away from an Avoid prompt, and lets her attend to the band's codes one bar ahead. It can stop at a bar line, and it reports how strongly the lyrics pull on what she sang (near zero on repeated hooks even when she sings them). `Paint` and `Yue2Sound` turn finished codes into audio.

Checked against the C# on the same 4-core cloud machine, one run each:

| Check | Result | C# | PowerShell |
|---|---|---|---|
| 69 texts, every prompt of the full form included | same tokens | | |
| Two bars of the bridge, with band, guidance and Avoid | same 80 codes | 52.5 s | 39.7 s |
| 3.2 s of sound, 2 steps, codes to latents | same bytes | 6.9 s | 8.0 s |
| The same latents to samples | same bytes | 9.1 s | 5.2 s |

`perform.ps1` also sang the last four bars of the full form again and gave the same 160 codes. No whole song has been made with it yet. The singer is quicker because it reads the band once for all three prompts, not because PowerShell is.

`solo.ps1` makes one song from a lyrics file, a style line and a score, with no plan and no band. Given no score, YuE2 writes its own first (`Compose`), saved to be read before singing. First use: `lights-low`, the same words, chords and seed with YuE2's own tune and with a written melody (`scores/lights-low-yue2.abc`, `scores/lights-low-melody.abc`). Scott: "this sounds great. really good", without saying which one.

`live.ps1` runs on it too, and its mid-song changes now come from a PowerShell data file, `knobs-NAME.psd1`, not JSON.

**Not ported:** the scripts in `older/` call earlier singers that aren't here, and won't run: `phrase`, `phrase2`, `phrase3`, `gsing`, `np`, `cal2`, `dub`, `prompts2` and `dubplan1`. The code that refits weights to fewer bits was never part of this folder.
