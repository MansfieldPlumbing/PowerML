# Remix work, handed off

Stopped on December 28, 2026. One bossa nova take of "Fight Back" (NEFFEX, CC BY 3.0) was made and turned down. The next idea, starting YuE2 from the real recording, is worked out below but has never been run.

## What was made, and why it failed

- `yue2/song/Read-Stem.ps1` read the riff, bars 37 to 52. The riff's score is in `docs/results/yue2-fight-back-take-20261228.md`.
- `-Restyle riff.abc -As Bossa` rewrote it (rules below), and YuE2 played that score at 140 with no singer. The real rap was then laid on top.
- **Scott turned it down.** In his terms, it had no strength, the way image models mean the word: nothing set how much of the real song comes in. YuE2 never heard the recording or the vocal, so the two halves were made apart. And the tempo was locked to the original only so the vocal would fit.
- By numbers it did what the score asked: 140.0 a minute, 27 of 27 riff notes present, no clipping. Those numbers didn't predict what his ear said.
- A sung version was written, `-Croon -Pace 126`, and never run. Its melody comes from a fixed rule, so treat it as a placeholder.

## Starting from the real recording

This is img2img for sound. YuE2 has two halves: the writer turns words and a score into codes, and the sound half turns noise into sound in small steps while it listens to those codes. Start its steps from the real song with noise mixed in, instead of from noise alone, and the amount of noise is the strength.

### Confirmed by reading YuE2's own code

From `yue2_infer` 0.1.5 (`nar.py`, `modeling_yue2.py`, `modeling_vae.py`) and the released config:

- **Time runs from 1 to 0.** `solve` starts at t = 1 with pure noise and ends at t = 0 with the sound: `state = state - velocity * dt`.
- **The path is a straight line.** The velocity is noise minus sound, so the state at time t is `(1 - t) * sound + t * noise`. `timestep_shift` is 1.0, so the t given to the model is the plain t.
- **The codec's encoder was released** along with its decoder. The `vae16.gguf` used here holds both, 174 encoder tensors and 173 decoder tensors. `yue2/song-handoff` uses a file of the same name, so if the hash at the end matches, there is nothing to download.
- **No scaling between the two.** The sound half's result goes straight into the decoder, and the encoder's mean is what the decoder takes back. So the encoder's mean can be used as `sound` above, as it is.
- **The sound half has no guidance setting.** `cfg_scale` acts only on the writer's choice of codes. It is 1.0 by default when a score is given, which means off.

### Measured here

- The song's 27.4 s became 686 frames of 64 numbers, 25 frames a second, with a spread (standard deviation) of 0.92. A finished YuE2 take, encoded the same way, has 1.08. Pure noise has 1.
- Encoded and decoded again, the song keeps its timing exactly. Its pattern over time and pitch agrees 0.79 with the original (1 is identical). Below 200 Hz the wave itself survives; above 1 kHz only the pattern does.

### Still a guess

- That the result sounds like a remix at all. It could be a blur of both, or ignore one of them.
- That 40, 60 and 80% are the right levels. They are borrowed from pictures.
- That the codes and the recording can disagree on drums and singer and still give something clean. In training the sound half only saw codes that belong to the sound.

### The formula

With strength `s` between 0 and 1, `song` from the encoder and `noise` from the usual seed, both frames x 64:

    state = (1 - s) * song + s * noise
    n     = round(32 * s)          # 13, 19 and 26 steps for 0.4, 0.6 and 0.8
    dt    = s / n
    for k = 0 .. n - 1
        t     = s - k * dt
        mid   = state - velocity(state, t) * dt / 2
        state = state - velocity(mid, t - dt / 2) * dt

At `s = 1` this is the ordinary take. Low `s` stays close to the record, high `s` follows the codes.

### Where it goes in our engine

`yue2/song-handoff/scripts/Yue2.ps1`, `Yue2Writer.Paint` (line 184). Not written or tested, this is only the change it needs:

1. Give `Paint` the song's frames and `s`. Fill `$s` with the mix above instead of a copy of `$noise`. (`$s` is already the state's name there, so call the strength something else.)
2. `$dt = strength / $steps`, and `$t = strength - $k * $dt` in place of `1 - $k * $dt`.
3. `Yue2Sound` needs an `Encode`. It is `Decode` in mirror image, and `Conv` there has its stride fixed at 1, so it needs a stride:
   - in: 48 kHz stereo, 2 channels. `encoder.layers.0`, width 7, pad 3
   - six blocks, `encoder.layers.1` to `6`, strides 2, 2, 4, 4, 5, 6. In each: three residual parts (`layers.0` to `2`, gaps 1, 3, 9, the same as in the decoder), a snake (`layers.3`), then a convolution (`layers.4`) with width twice the stride and pad half the stride, rounded up
   - out: a snake (`encoder.layers.7`), then `encoder.layers.8`, width 3, pad 1. It gives 128 channels. The first 64 are the mean, which is what you want. The other 64 are a spread, to be left alone
   - in pieces: 250 frames at a time with 16 more on each side worked here. A frame is 1920 samples

### Line the two up before mixing

- Codes and recording need the same bars, tempo and length. For bars 37 to 52 the recording was cut from 61.603 s, so that its bar 1 meets the take's bar 1 at 0.154 s.
- For a remix at another tempo, stretch the recording to the new tempo first, keeping its pitch, and then encode it.
- Use bars whose chords match the score. The rap verse (bars 5 to 20) has other chords than this riff.

## The bossa rules

    ./yue2/song/Read-Stem.ps1 -Restyle riff.abc -As Bossa -Abc bossa.abc

Class `StemStyle`, plain rules and no model. Every two bars, the tune's notes go to the five hits of the bossa clave (sixteenths 0, 6, 12, 20, 26), in order and as near as they can. Passing notes take the hits left over. Chords get their sevenths. 28 of the riff's 29 notes keep their pitch.

`riff.abc` has SHA-256 `ab787a901c53ea16e580ca4e28e68f0d273e5520f38e17fcd4907621b3d5c76c`, and `bossa.abc` has `f2b2b418152001454fecf93c773ace19da92783c84afa167ed837b168a66e1e9`:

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
"D#m7"z16|"D#m7"z16|"D#m7"z16|"D#m7"z16|
V: Ins
D6d6=e4-|=e2z2D6C6|D6d6D4-|D2z2D6C6|
V: Vocal
"F#maj7"z16|"F#maj7"z16|"G#7"z16|"G#7"z16|
V: Ins
F6F6F4-|F2z2F6E6|G6F6G4-|G2z2G6D6|
V: Vocal
"D#m7"z16|"D#m7"z16|"D#m7"z16|"D#m7"z16|
V: Ins
c6d6D4-|D2z2D6C6|D6C6D4-|D2z2D6C6|
V: Vocal
"F#maj7"z16|"F#maj7"z16|"G#7"z16|"G#7"z16|
V: Ins
F6E6F4-|F2z2F6E6|G6F6G4-|G2z2G6F6|
```

## The bossa take's settings

YuE2 3B as released, 32-bit float on a processor, in our own copy of its arithmetic. Seed 831001, temperature 1.0, top_p 0.95, top_k 100, repetition penalty 1.2 over 50, `cfg_scale` 1.0, 686 codes, 32 midpoint steps, lyrics `[instrumental]`. The style line:

> English, bossa nova, 140 BPM, D-sharp minor, in 4/4, light and swaying, relaxed, soft and quiet from start to end, small Rio de Janeiro cafe at night, warm close acoustic recording, Instrumental, no vocals, bright steelpan (steel drum) playing the riff as the lead, one note at a time; soft syncopated nylon-string guitar chords; upright acoustic bass; brushed snare and quiet rim clicks on the off-beats, light shaker

It names a steel drum, but the riff came out two octaves under the score, more bass than steel drum.

| File | SHA-256 |
| --- | --- |
| text before the score | `c2b3e885c946f428d5e4225314d76d70b5c08d63bfe6240681b99e22a614c0c8` |
| the 686 codes | `2a004cebd65dd7340966944a1eeb89e81f9c599be0c3920c884d33052d6dd97d` |

The released code draws its noise with PyTorch and our engine with .NET, so the same seed gives a different take in each.

## What isn't here

- **Weights.** YuE2 3B and its codec, by M-A-P, CC BY-NC 4.0. The codec file used here, `vae16.gguf`, has SHA-256 `d4f4a05d8f291ae820cd1e43609da3fa91b56465810091a2b08c3350b751719d`.
- **The song and its stems.** "Fight Back" is by NEFFEX, CC BY 3.0. The stems are in `MansfieldPlumbing/demucs_v4_trt`.
- **The take, the clips and the encoded song.** They stay out of the repository. The recipe above remakes the score and the settings, and the encoded song has to be made again.
- **The encoder and the grading of the real-audio test.** They were throwaway Python, so they are described above and not included.
- **Lyrics.** None are here.

## Later on December 28: it works, and it is in the engine

`yue2/song-handoff/scripts/Yue2.ps1` now has `Encode` and a `Paint` that takes a song and a strength. `remix.ps1` beside it sings a lyric on a score and starts the sound from a recording, with one tempo setting for the score, the length in codes and the recording.

Checked on a 4-core cloud machine:

- Strength 1 gives the same latents as the engine before the change, byte for byte (80 codes, 8 steps).
- With 8 steps, the result agreed with the encoded song by 0.99 at strength 0.1, 0.86 at 0.4, 0.62 at 0.6 and 0.32 at 0.8 (1 is identical).
- The encoder and decoder together keep 0.94 of the pattern of a 5 second piece of the song, and 0.97 of its wave below 200 Hz.

One Spanish take of the hook, bars 26 to 37, on the tune read from the vocal stem (`fight-back-dub.abc`), 8-bit writer, seed 91, lyric guidance 2 (`-Push 1`), 8 steps. A speech recognizer on each:

| Strength | Steered by | Heard |
| --- | --- | --- |
| 1 | nothing | every word, on all six lines |
| 0.8 | the full mix | nearly every word |
| 0.6 | the full mix | Spanish, wrong words |
| 0.6 | the stems without the vocal | Spanish, wrong words, but one line for each line |
| 0.4 | the full mix | mostly the record's English |

- **Write a fast song's score in half time.** The same tune written at 140, one line over two bars, was sung twice too fast. Written at 70, one line a bar, it lands where the record does. `-RecordTempo` is then 70 too.
- Spanish needs no respelling, though YuE2's page lists only English and Chinese.
- The takes, the lyrics and the recordings are not here.

A preschool version of the same hook, on a tune of its own (`preschool.abc`) with no recording: asked 112 and 88 a minute, measured about 113 and 89, every word heard at both. One line a bar, seed 91, `-Push 1`, 8 steps.

Style lines, both with `-Seed 91`:

> Spanish, rap rock, trap metal, 70 BPM, D-sharp minor, in 4/4, aggressive, defiant, full energy, gritty young male voice, shouted melodic hook, half-time beat, big clap, distorted 808, deep sub, palm-muted distorted guitar

> English, children's music, preschool sing-along, 112 BPM, C major, in 4/4, cheerful, bouncy, warm, silly, big friendly deep male host voice, group of kids singing along, hand claps, ukulele, glockenspiel, toy piano, tuba

The recording was started at `-From 42.896` seconds. The weights came from `audio-cpp/Yue2-3B-GGUF`: `yue2-3b-q8_0.gguf` as `q8.gguf` (SHA-256 `52be345b5155bf9ef0b2411e7df8d1d2b8e13b6d977a2f70c35612ec69b1f591`), `yue2-vae-f16.gguf` as `vae16.gguf`, `sidecars/yue2-qwen.tiktoken` as `tik.txt`. ggml was at `1b7fc2e`.
