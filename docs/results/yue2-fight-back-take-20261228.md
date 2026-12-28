# YuE2 plays a score read from a recording: the recipe

Recipe written December 28, 2026. The take itself has not been made yet; its hashes and results go in the last section.

Question: when YuE2 is handed the bass line that `yue2/song/Read-Stem.ps1` read from "Fight Back", does it play that line?

"Fight Back" is by NEFFEX, CC BY 3.0. The score below is adapted from it: bars 37 to 52, the riff, written three octaves up.

## Inputs

The recordings are in `MansfieldPlumbing/demucs_v4_trt`, not here.

| File | SHA-256 |
| --- | --- |
| `stems/NEFFEX - Fight Back/bass.mp3` | `6336c7fe9915ee9b8818ab6632c26163ca032ddac2c63bfd807874408ef9dc95` |
| `stems/NEFFEX - Fight Back/other.mp3` | `248590f3be2ee9dc78f579f8dc4bd1a467cf8fc82461a971c7028db75a681589` |
| `stems/NEFFEX - Fight Back/drums.mp3` | `b636a2394485b5bff8e158afe53fb1233b03ef19c59ee22c883a0eeb27a4e13f` |

Each one becomes a 16-bit WAV, turned down so that nothing clips, and the reader writes the score:

```powershell
foreach ($part in 'bass', 'other', 'drums') { ffmpeg -i "$stems/$part.mp3" -af volume=-4.4dB -c:a pcm_s16le "$part.wav" }
./yue2/song/Read-Stem.ps1 -Bass bass.wav -Other other.wav -Drums drums.wav -Abc riff.abc -FirstBar 37 -Bars 16 -Lift 36
```

## The score

`riff.abc`, SHA-256 `ab787a901c53ea16e580ca4e28e68f0d273e5520f38e17fcd4907621b3d5c76c`. The chord names are a guess: the root is the bass note, and the key says major or minor. YuE2's own scores have a chord in every bar, so ours does too.

```text
X:1
T:
M:4/4
L:1/16
Q:1/4=140
V: Vocal clef=treble name="Vocal Melody" snm="Vocal"
V: Ins clef=treble name="Ins Melody" snm="Inst."
K:D#m
% interlude
V: Vocal
"D#m"z16|"D#m"z16|"D#m"z16|"D#m"z16|
V: Ins
D8zdz2=ezD2-|D4D5z7|D8zd2z3D2-|D3zD5z7|
V: Vocal
"F#"z16|"F#"z16|"G#m"z16|"G#m"z16|
V: Ins
F8zF2z3F2-|F2z2F5z7|G10z4G2-|G3zG5z6D-|
V: Vocal
"D#m"z16|"D#m"z16|"D#m"z16|"D#m"z16|
V: Ins
D8zd2z3D2-|D4zD4z7|D9z5D2-|D2z2D5z7|
V: Vocal
"F#"z16|"F#"z16|"G#m"z16|"G#m"z16|
V: Ins
F10z4F2-|F3zF5z7|G9z5G2-|G3zG5z7|
```

Checked against 150 published YuE2 scores before spending a run. 72 use sixteenths as the unit and 13 are in D#m, so the form is one YuE2 writes itself.

The octave matters. YuE2's instrument line is a melody, not a bass: 144 of those scores have one, and no note in them is below 40, while this bass is at 27 to 34. Two octaves up (51 to 58) only 2 of the 144 sit that low, taking each score's middle note. Three octaves up (63 to 70) is ordinary, so that is what the score uses. YuE2 may well give the line to a lead instrument instead of the bass.

## The request

YuE2 3B as released, full precision, no low-bit weights. The fields are those of YuE2's own package, `yue2_infer` 0.1.5.

| Field | Value |
| --- | --- |
| style | English, heavy rap rock instrumental, 140 BPM, D-sharp minor, aggressive, driving, full energy, dry close studio sound, Instrumental, no vocals, half-time acoustic drum kit groove, kick on one and just before the next bar, big snare on three, steady closed hats on every beat; deep distorted electric bass guitar playing the riff, one note at a time; palm-muted distorted guitar doubling the bass |
| lyrics | `[instrumental]` |
| cot | full, with the score above as `abc` |
| seed | 831001 |
| cfg_scale | default, 1.0 |
| codes | temperature 1.0, top_p 0.95, top_k 100, repetition penalty 1.2 over 50 |
| length | 686 codes, 16 bars at 25 codes a second; stop there |
| sound half | midpoint, 32 steps |

The drum pattern can only go in through the style line, because YuE2's score has no drum voice. The text before the score has SHA-256 `fe36e1a82aa3d7592e7e4615ec420cb0c096209a09580d90d5496c5a2a84b51c`.

## How it is graded

```powershell
./yue2/song/Read-Stem.ps1 -Take take.wav -Against riff.abc
```

At each written note it asks whether that name is the strongest of the twelve in its octave. It tries every octave, so it undoes the shift, and it needs no separated stems. What it gives on recordings where the answer is known:

| Recording | As written | A semitone up or down |
| --- | --- | --- |
| "Fight Back", the same 16 bars, untouched song | 25 of 27 notes, 93%, found three octaves down | 7%, 0% |
| "Fight Back", another 27 s of the song | 24% | 4%, 4% |
| An unrelated YuE2 song | 7% | 4%, 4% |
| Another unrelated YuE2 song | 7% | 26%, 0% |

So the line counts as played from about 70%, and as ignored under about 30%. The drums are reported, not graded.

## The take

Not made yet.
