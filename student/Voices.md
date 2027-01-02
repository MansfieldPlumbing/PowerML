# Choosing a voice

An app lists the voices and picks one with the system it already has open:

```powershell
$system = ./PowerML.ps1 -Mode Api -Composition Preferred
$system.Choices()                        # Name, Label, GainDb, InUse
$alloy = $system.With(@{ Voice = 'af_alloy' })
```

- Show `Label`, keep `Name`. Heart comes first and is the default.
- `Choices` offers a voice only when it is calibrated, accepted by ear (`Heard` in `PowerML.psd1`) and its pack is here. In a packed system the pack, for example `af_alloy.pt`, lies beside `PowerML.ps1` and `Kokoroku.dll`. The calibration is inside the assembly.
- `GainDb` belongs on the phone generator's sound: the live session applies it to that voice's own passages. An app that calls the generator some other way multiplies the PCM by 10^(GainDb/20). The CPU generator measures its own levels, so its sound takes no gain.
- In the live session the voice goes with the passage: `Add-KokoroLiveText $live $text -Voice af_alloy`. `$live.Kokoro.Choices()` lists the voices there. Leave `Heights` out, since one passed in wins over the manifest's.
- Pitch height and generator levels need nothing from the app. The height is applied where the text is read. `Get-KokoroGeneratorCoefficients` knows the voice by its row, so levels follow it from passage to passage.

## What a voice needs

| Where in `PowerML.psd1`, `VoicePacks` | What it is |
|---|---|
| `Levels` or `LevelRows` | The digest of `student/voice-levels/<voice>.f32`, or the voice's row in `packs.f32`: one steady set of levels, whatever the voice says. A voice without one gets Heart's and is not offered |
| `Calibrated`, `Label` | The name to show |
| `Calibrated`, `Height` | Its middle pitch over Heart's 194.3 Hz |
| `Calibrated`, `GainDb` | A volume trim for the phone's sound, 0.0 for none |
| `Calibrated`, `Heard` | Who accepted it by ear, when and on what. Leave it out until then: the voice can be selected for a test, and `Choices` does not offer it |
| `Calibrated`, `Open` | What is still unknown |

A set of levels is 18,432 float32: the log variance of each of the generator's 9,216 channels, then its mean in deviations, in the phone's units. It comes from the CPU generator over five long passages with voice row 120. Means and squares are pooled by length and the squared mean is taken off at the end. The CPU's log variances need an offset for each channel to become the phone's.

## Before a clip goes to Scott

Compare the loudness of every line with its neighbours, a very short one included. Averages, and a comparison with the previous clip, both missed the fault below.

`tools/Test-Voices.ps1` checks the entries and files. It says nothing about the sound.

## What is known

- Until 2026-12-24 levels were set for each passage from its length and pitch, with a constant for each voice. That made short lines loud: on the PC, 6.7 dB for Alloy on "Tom had mentioned it off-handedly" and 12 dB on two words.
- With one steady set, one sentence cut at six places stays within 1.4 dB of the voice's own measured levels from 138 ticks up, for Heart and Alloy. At 108 ticks Heart is 2.4 dB quieter. PC renders, loudness only.
- Scott approved Alloy's sound with the steady set from a PC clip. It is not offered until a phone run sounds the same.
- Alloy needs no trim: over the five long passages it is 0.3 dB from Heart.
- All packs but Heart and Alloy have a row in `packs.f32`, at Heart's loudness (2026-12-25, on the PC). Ten of them got a `Height` of their own on 2027-01-02, and their rows were made before that: aoede, bella, nicole, nova, sky, puck, lewis, alpha (hf), xiaoxiao and yunxi. Their loudness at the new height isn't measured, and the rows are to be made again.
- An older set for Puck, made at its own height and 3 to 4 dB louder than Heart, is in the history: `git show e691cb0f:student/voice-levels/am_puck.f32`.
- Timing and melody are Heart's for every voice.
