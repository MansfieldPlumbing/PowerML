# Heart timing candidate

A separately selectable clock for the Heart Student, acquired from text relationships (ProceduralLearning `97e2fc1`). It replaces only the durations. The shipping kernel computes pitch, signed N and field on the new clock. The default is still shipping, and the shipping library, launcher and Student kernel rebuild to their pinned hashes from this source. The launcher does so only in this working copy: a clean checkout of this commit or of `06d446b` gives the same text with other line endings, so its pin fails there.

**Recommendation: keep the 5,668-number composition selectable and do not make it the default yet.** It passes the criterion written before scoring, by a small margin. It is worse than shipping after short openings and in quotations. The 758-number table and the explicit silence did not pass.

## Context table, later on December 19, 2026

A third table, `-Timing Context` (5,836 numbers, ProceduralLearning `bf5c124`), adds phrase length, whole-text length and quotation state. It was scored once on 48 new sentences, 46 of them usable. The criteria were written before the sentences were opened.

| Duration RMSE, frames | Sentences | Shipping | Composition | Context |
| --- | ---: | ---: | ---: | ---: |
| All | 46 | 0.962 | 1.163 | 0.894 |
| Short openings | 14 | 1.040 | 1.544 | 0.938 |
| Quotations | 14 | 0.930 | 0.941 | 0.853 |
| Punctuation | 8 | 1.081 | 1.380 | 1.100 |
| Plain | 6 | 0.669 | 0.722 | 0.703 |
| Questions | 4 | 1.000 | 0.681 | 0.643 |

**The two regressions are resolved on average, and shipping stays the default.** Context is closer than shipping in 26 sentences and further in 19 (p 0.37). It replaces `Composition` as the one to develop. Phrase length explains the short openings. Nothing yet explains the quotations. Field improves slightly (31 of 46), while F0, N and silence are undecided. It fails on "It was late. The shops had closed. We were hungry.", "What? I can't hear you." and "He had one rule: be on time."

It matches its acquisition on all 729 sequences. Evidence: `C:/Dev/Kokoroku-Heart-release-assets/timing-context`.

The rest of this page describes the two earlier tables. The blocker at the end is what Context addresses.

## Run it

Build the package with both optional arguments. `PowerML.ps1` chooses the table as its `Timing` stage:

```powershell
./student/Build-StudentAcousticField.ps1 -Compiler $psc -RuntimeDirectory $sts -OutputPath $out/StudentTiming.dll -ClassName StudentTiming
./student/percepts/Build-HeartPercepts.ps1 -Baseline $baseline -StudentAssembly $student -TimingAssembly $out/StudentTiming.dll -CheckpointPath $checkpoint -OutputDirectory $out/package
./student/Test-HeartTiming.ps1 -PackagePath $out/package/Kokoroku.dll
(& ./PowerML.ps1 -Mode Api -Composition Shipping).With(@{ Timing = 'Composition' }).Voices['Heart'].Speak('Could you pass me the salt, please?')
```

`Timing` is `Shipping`, `Context` (5,836 numbers), `Composition` (5,668 numbers) or `Compact` (758). Writing the stated silence into N was a switch of the launcher that has been removed. Pins, provenance and applicability are in [HeartTiming.psd1](percepts/HeartTiming.psd1). The [fixtures](percepts/timing/fixtures.json) hold values from the acquisition module. Over 721 sequences with each table, the candidate and the acquisition module gave identical frames, durations and silence.

## Fresh material

61 new sentences, captured from stock Heart by the existing unattended speaker acquisition. Shipping accepts 53. Errors are against stock Heart; pitch, N, field and level are compared inside each symbol. The compositions were frozen before this material existed.

| 53 sentences | Duration RMSE, frames | Exact | Silence, frames | F0, cents | N | Field | Level, dB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Shipping | 1.184 | 61.1% | 1.105 | 422 | 2.025 | 0.540 | 8.86 |
| 5,668 | 1.140 | 63.2% | 1.106 | 431 | 1.945 | 0.537 | 8.74 |
| 758 | 1.165 | 58.2% | 1.102 | 431 | 1.954 | 0.539 | 8.62 |
| 5,668 with silence | 1.140 | 63.2% | 1.077 | 431 | 2.122 | 0.542 | 8.81 |
| 758 with silence | 1.165 | 58.2% | 1.095 | 431 | 2.397 | 0.551 | 9.06 |
| Stock clock, shipping pitch, N and field | 0 | 100% | 0.467 | 389 | 1.643 | 0.522 | |

- **5,668, duration alone: passes.** Closer durations in 36 of 51 sentences (p 0.005) and closer field in 37 of 53 (p 0.006). No recomputed quantity is worse in significantly more sentences. The gain is much smaller than on the earlier untouched sets (1.237 to 0.927), which came from four Gutenberg books.
- **758, duration alone: does not pass.** 33 of 52 (p 0.07).
- **Explicit silence: does not pass.** N holds more nearly the right amount of silence (41 of 52), but silence in the rendered sound does not improve (27 of 45, p 0.23) and N and field move away from stock in 43 and 46 of 53. It writes -4 where stock Heart's quiet ticks have a median of -7.9.
- **The last row is the most any clock can do here.** A perfect one moves field error only from 0.540 to 0.522, so the field itself limits the result.

| Duration RMSE | Questions | Lists | Long | Short | Unfamiliar words | Punctuation | Quotations |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Sentences | 8 | 8 | 5 | 7 | 7 | 7 | 11 |
| Shipping | 1.114 | 1.150 | 1.374 | 1.779 | 1.043 | 1.176 | 0.835 |
| 5,668 | 0.849 | 0.937 | 1.231 | 1.378 | 1.070 | 1.489 | 1.106 |

A recognizer (whisper.cpp base.en) got 35 of 436 words wrong with the 5,668 table, 34 with shipping and 21 with stock Heart. This is a guard against damage. Nobody has listened, so none of this establishes that it sounds better.

## Evidence limits

- Shipping refuses ʒ ("casual"), parentheses, dashes and curly quotes. Timing has evidence for all but the curly quotes, but the shipping pitch, N and field tables do not reach their floor of 3 texts, so the candidate still refuses them with `FAIL_INSUFFICIENT_DATA` and says which part is short.
- `-MinimumTexts` (a function argument, not a launcher switch) lowers that floor on request and returns `PROVISIONAL_THIN_SYMBOL`. Six such sentences had a duration RMSE of 0.864. The recognizer got 9 of 45 words wrong.
- Dashes have no context row and stay refused.
- Curly quotes are read as straight ones and listed in `ReadAsStraight`. In 12 twin sentences stock Heart gave 96.2% of 530 symbols the same duration (RMSE 0.230 frames), with field 0.131 apart.

## What blocks adoption

Stock Heart hardly pauses after a one-word opening. In 24 pairs such as "Yes. I am ready to leave." and "She told me yes. I am ready to leave.", its silence at the mark averaged 67 ms after the single word and 222 ms otherwise, shorter in all 24 pairs (p 1e-7). The composition gives 281 and 341 ms. 

The acquisition evidence already shows this. Of its 620 phone strings, 87 open with one word before an inner mark. At marks other than a period, in strings of 200 symbols or more, stock Heart pauses 64 ms there and 283 ms after longer openings, while the composition gives 150 and 285 ms. Two things are missing:

- **Opening length.** The composition catches about half of the effect. More data is not needed to see it, only a relationship that states it.
- **Length of the whole input.** In strings under 80 symbols the composition pauses too long after longer openings as well (204 ms against 137 ms, 13 strings). Such strings are rare in the evidence, whose median length is 233 symbols. Stock Heart picks its style row by this length, which may be the cause. That was not tested.

The next step is a refit with those two relationships, using the 620 strings and these 48 sentences, scored on new fresh material. None of the 480 sequences requested earlier were acquired, and this step does not need them.

## Cost

Windows x64, i7-1185G7, PowerShell 7.7, 149 symbols, warm medians. Android was not measured.

| | Shipping | 5,668 | 758 |
| --- | ---: | ---: | ---: |
| Duration step, ms | 0.05 | 4.0 (kernel 0.45, the rest PowerShell setup) | 3.9 |
| Whole front end, ms | 95.6 | 103.5 | |
| First call, 12 symbols, ms | 4.1 | 13.5 | |
| Opening the table, ms | | 209 | 28 |
| Table file, bytes | 42,340 | 69,045 | 10,125 |
| Table in memory, bytes | 42,340 | 48,352 | 9,072 |

The kernel adds 15,872 bytes. The shipping table stays in the package, because its support counts still decide refusals. The generator takes about 5 seconds a sentence, so neither choice changes the total noticeably.

## For PSC

- `StudentTiming.Sum` adds sparse sorted tables over named places of each item and knows nothing about speech. `StudentAcousticField.Resolve` and `Duration` do similar work with their own layout. One shared operation could serve both.
- `StudentTiming.Silence` places an exact run inside each segment and leaves the rest alone.
- Both compiled unchanged under the pinned compiler. The known gap remains: PSC compiles these as a class, not as selected functions typed by STS contracts. See [Functions typed by STS contracts](HeartSourceOwnership.md#functions-typed-by-sts-contracts).
