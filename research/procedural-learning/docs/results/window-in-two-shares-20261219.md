# One expensive operation in two shares, December 19, 2026

The second window of the original text encoder can be computed exactly, up to rounding, with 71% fewer multiplications and in a third of the time. This form stores 54% more numbers. The same relation holds for the version reduced to 64 directions, which is an approximation. Together they need 94% fewer multiplications and 78% fewer numbers than the original operation, and take about a seventh of the time.

Only this operation was studied. Width (512), FP32 arithmetic, the shipping encoder and PSC are unchanged. The forms run in the research module and are not in the product.

## The operation

Each token's 512 outputs are sums over 512 inputs at five places: 1,310,720 coefficients, and as many multiplications away from the ends of a string. The oracle is that product, done in full.

## Relationships

- **Coefficients: nothing found.** None is zero, 98% have distinct sizes, and the values follow no pattern that earlier tests could find.
- **Inputs: bent at zero.** A value below zero passes at one fifth, one above zero passes whole. So every input equals a fifth of its unbent value, plus four fifths of it where it is above zero. On unseen strings 28.7% are above zero.
- **The unbent value is linear in the symbols.** It is five rows of the first window's table, less their mean, times one number for the place, times a gain, plus a shift. The product with the coefficients can therefore be done once for each symbol and place, and kept.

The operation is then two shares:

1. **Straight:** 25 kept rows, added in groups of five, each group times its place's scale.
2. **Bent:** the original coefficients, read only in the columns above zero.

The relation needs no fitting and holds for any matrix in this position, so it carries to a reduction of it unchanged.

**Looked at and not used.** Choosing each channel's habit by its centre symbol lowers the columns read from 28.7% to 23.9%, but the table would grow many times over. Keeping whole five-symbol contexts would need thousands of entries: the commonest 2,000 cover 44% of the corpus.

## Measured

61 unseen strings, 2,940 tokens. One thread, warm, i7-1185G7, median of six passes with the order of the forms turned. Time covers scaling, bending and the product. "Same loop" does every column in the new loop, to separate the relation from better code.

| Form | Multiplications per token | Numbers stored | ms per token |
|---|---|---|---|
| Original, row by row (oracle) | 1,278,086 | 1,311,232 | 0.282 |
| Original, same loop | 1,278,086 | 1,311,232 | 0.210 |
| **Original, two shares** | **369,217** | 2,017,792 | **0.093** |
| 64 directions, row by row (approximate) | 192,529 | 197,120 | 0.058 |
| 64 directions, same loop (approximate) | 192,529 | 197,120 | 0.059 |
| **64 directions, two shares (approximate)** | **79,368** | **285,440** | **0.038** |

Additions fall in the same way, to 383,470 and 80,702. The scaling before the product, about 1,500 multiplications, is the same in every form and is not counted.

- **What the relation itself gives:** 2.3 times the speed of the same loop without it, and 1.5 times for the reduced form. The rest of the factor of 3 is the loop.
- **Whole encoder:** 0.99 to 0.78 ms per token for the original, 0.261 to 0.233 for the small procedure. The recurrence is now most of it.
- **Storage:** the exact form costs 706,560 more numbers, and the reduced one 88,320 more than without the relation. The saving in storage comes from the reduction, which was acquired earlier today, and not from this relation.

## Fidelity

| | Largest difference |
|---|---|
| Window's output, two shares against the oracle | 0.0000053 (RMS 0.00000037) |
| Window's output, the oracle's own products summed in another order | 0.0000079 |
| Final text numbers, exact form | 0.0000013 |
| Final text numbers, 64 directions with and without the relation | 0.0000026 |

It is equal in arithmetic and not in bits. Measured against double precision the row-by-row oracle is the more accurate, 0.00000006 against 0.0000004 RMS.

Four new sentences went through the original decoder with each form. The two shares change the audio by 111 dB below the speech, for both the original and the reduced matrix. About 0.2% of samples move when rounded to 16 bits. A recognizer wrote the same words for the original, the exact split and the reduced split in all four. The small procedure as a whole, which reduces all four matrices, stays an approximation: its waveform differs from the original's by 10 to 16 dB below the speech, as before this work.

## Predictions

Written before the form existed. All held, two with a note:

- "At least 1.5 times as fast as the 64 directions alone" first failed at 1.07 times, because the last step ran token by token in interpreted PowerShell. Moved into the compiled operation, it is 1.51 times, which only just meets the bound.
- The first audio comparison read float files as integers and is void. It is marked so in the evidence.

## Limits

- The strings use 55 symbols. A new symbol needs 25 new rows, computed from the same coefficients.
- The third window has the same bend, but its inputs are not sums over symbols, so the straight share would need another source. It was not tried.
- Times are from one processor.

## Kept

`StudentBentOperation.ps1` (through PSC), `Split-StudentTextWindow` and the `-Split` option of `Get-StudentText` in `StudentText.psm1`, two known answers in `Test-StudentText.ps1` (10 of 10 pass), and four claims in `Invoke-StudentControlInquiry.ps1`, all supported: 61 of 61, 61 of 61, 61 of 61 and 8 of 8. The thirteen earlier claims are unchanged.

Evidence: release assets, `text-encoder-procedure/time/` (`signs`, `bent*`) and scripts `Signs`, `Bent`, `BentSpeech`, `BentAudio`.
