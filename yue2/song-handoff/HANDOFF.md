# YuE2 song work, handed off

Stopped on December 27, 2026. These are the PowerShell scripts as they were run, the scores, the lyrics and the seeds (`seeds.txt`). No weights, audio or C# are here, so the songs can't be made from this folder alone. Paths still point at the cloud machine.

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

**We never tested a real vocal melody.** No result below isolates the tune, and Scott gave no verdict on melody itself.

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

Make one chorus twice, with the same words, seed and style and no band feed, once with this two-note tune and once with a real melody in ABC, and let Scott pick blind.

## What the missing C# does

- **Tokenizer** (`bpe.ps1`, left out because it holds C#): `toks` turns text into YuE2's exact token numbers. `song` writes a prompt from tags, lyrics and a score, and a copy without the lyrics.
- **Singers** (`Cal2`, `Cal6`, `Cal7`): run the writer through ggml and choose each code. They push toward the lyrics by comparing with a copy of the prompt without them, push away from an Avoid prompt, and let her attend to the band's codes one bar ahead. They can stop at a bar line, and they report how strongly the lyrics pull on what she sang. That number reads near zero on repeated hooks even when she sings them.
- **Sound** (`Cal`, `CalBig`, `Vae`): turn finished codes into audio. `CalBig` is the same with more memory, for long songs.

The repository's own check fails on this branch for one reason: `live.ps1` reads its mid-song changes from a JSON file. It is left as it was run.
