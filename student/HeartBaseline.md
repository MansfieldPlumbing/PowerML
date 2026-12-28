# Heart baseline voice

One selectable voice that joins what was acquired after the December 18 release: `-Voice Baseline`. Shipping stayed the default until December 23, when Preferred became it.

| Part | Shipping | Baseline |
| --- | --- | --- |
| Pronunciation | Released phonemizer | Readings and 237 corrected words ([candidate](HeartPronunciationCandidate.md)) |
| Timing | Released durations | Context table ([candidate](HeartTimingCandidate.md)), without written silence, which did not qualify |
| Pitch | As acquired | The same curve with its tick-to-tick jitter removed, a Gaussian of 2.5 ticks inside each voiced run |
| N and field | Released tables | The same tables and the same sum, with each product done as often as its inputs change |
| Generator | Kokoro's | Kokoro's |

```powershell
./student/Build-StudentAcousticField.ps1 -Compiler $psc -RuntimeDirectory $sts -OutputPath $out/StudentFieldSplit.dll -ClassName StudentFieldSplit
./student/percepts/Build-HeartPercepts.ps1 -Baseline $baseline -StudentAssembly $student -TimingAssembly $timing -PronunciationCandidate -FieldAssembly $out/StudentFieldSplit.dll -CheckpointPath $checkpoint -OutputDirectory $out/package
./student/Test-HeartBaseline.ps1 -PackagePath $out/package/Kokoroku.dll
./PowerML.ps1 -Mode Speak -Composition Baseline -Text 'The photographer left her camera by the door.' -Out photographer.wav
```

## Checked

- The field is the shipping sum to 0.000006, on the new clock and pitch. Durations and N are exactly those of the timing candidate.
- The shipping library and kernel rebuild to their pins from this source. The shipping launcher has the same text, but its pin fails here on line endings, as it did before.
- Six sentences against stock Heart: durations are off by 23 ms RMS a symbol, against 28 for shipping, over the five whose symbols line up. "Photographer" is now right. whisper base.en wrote the right words for all six, and "photograph" for shipping's "photographer".
- Opening the field takes 0.16 s and 15 MB more memory. The warm front end takes 3.1 ms for a second of speech, against 15.8 for shipping. Most of that is now the timing table's setup in PowerShell. With shipping's durations the same field step gives 0.95.

## Not settled

- Scott heard flutter in this voice, as in shipping, on four sentences. The same controls through the original decoder had none and sounded closest to stock Heart. So the steadied pitch is not enough, and the flutter that remains comes from the field step.
- The field step is the largest difference from stock Heart: on stock's own clock, pitch and N it leaves 68% of the field's movement. The compact text encoder in front of it changes that only to 67%, so it is not part of this voice. It belongs with the original decoder, which is a reference and not in the package.
- Pitch is 3 to 6 semitones from stock's. Plurals and other endings of corrected words are not corrected.
- The first sentence is slow: about 1.3 s in the front end before the code is warm.

Evidence: `C:/Dev/Kokoroku-Heart-release-assets/heart-baseline` and `front-end-race`.
