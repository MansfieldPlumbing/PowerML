# What our field step lacks, and how small the original decoder can be, December 19, 2026

Scott listened to the new baseline twice, once with our field step and once with Kokoro's original decoder on the same words, timing, pitch and N. The decoder's version was "the most genuinely like heart" and had no flutter. This asks what the difference is and what the cheapest way to it might be. Nothing here is in Kokoroku, and PSC is unchanged.

## The difference

Energy of the decoder's field less ours, as a share of the decoder's own movement, on six sentences:

| Part | Share | Mel distance when put back alone (47.4 with none) |
|---|---|---|
| One level for the whole sentence | 0.5% | 29.1, together with the next row |
| Each sound's average | 14.8% | |
| Movement inside a sound | 11.0% | 36.7 |
| Alternation between the two ticks of a frame | 20.9% | 39.6 |

Our field has 15% of the decoder's tick-to-tick energy. Whole-sentence rescaling, which I had named as a cause, is not where the loss shows.

## Patching our step

Averages over 46 sentences (two more were refused), scored on 18 kept apart. No coefficient was fitted beyond the average.

- The steady part of the alternation follows the sound and the next sound: 47 to 51% is left.
- The sound's average does not: 87% is left given both neighbours, and 61% of it still differs between two uses of the same three sounds.
- Adding N by steps left 82% of the sound average and inside movement together, against 86% without it. N explains little of what is missing.
- All three averages in our step took the error from 67.7% to 60.1% of the field's movement and the mel distance from 51.1 to 46.7. That is a small gain.

## Shrinking the decoder

Each convolution kept on the directions its products take. Directions came from 46 other strings. Judged on the same 18 sentences, sound on six.

| Variance kept | Convolution numbers, millions | Products a second of speech, millions | Field error | Mel distance |
|---|---|---|---|---|
| All | 31.1 | 1,366 | 0 | 0 |
| 0.97 | 5.11 | 249 | 28.0% | 18.7 |
| 0.93 | 3.20 | 157 | 42.6% | 30.4 |
| 0.88 | 2.23 | 110 | 55.6% | 42.1 |
| 0.80 | 1.44 | 71 | 71.7% | 56.3 |
| 0.70 | 0.91 | 45 | 83.6% | 68.3 |
| Our field step | | | 67.7% | 51.1 |

These are approximations, tried by putting projected weights back at full size. whisper base.en wrote nearly every word down to 0.88 ("right" became "ride" there), and lost many at 0.80 and below. Nobody has listened yet.

## Cost

Products are counted, not timed. The 0.97 size was timed earlier in the existing worker at 44 ms a second of speech, about 5.7 billion products a second. This processor's arithmetic limit is roughly ten times that, so a kernel written for it might reach 8 ms. That is an estimate. It does not reach 1 ms on one CPU thread. Hexagon was not measured.

Evidence: release assets, `field-step/` (`parts.txt`, `depend.txt`, `loud.txt`, `drive.txt`, `shrink.txt`, `near*.csv`, `heard.txt`, `scripts/`).
