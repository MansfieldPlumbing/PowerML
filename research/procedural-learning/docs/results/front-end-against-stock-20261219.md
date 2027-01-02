# The front end against stock Kokoro, December 19, 2026

From the same sentences to generator-ready inputs, on one thread of the same laptop, stock Kokoro takes 118.7 ms per second of speech and the shipping Student 15.8 ms. With its field step reorganized, the Student takes 0.95 ms, over 1,000 times real time. The output is the same to 0.000006 where values reach 29.5, and all 512 channels are kept.

The speed is settled. The sound is not: the field step that is now fast is also the part that differs most from stock.

The shipping code and PSC are unchanged. The fast form is in the research repository.

## The race

Six sentences, 1.8 to 6.7 seconds, 21 to 111 symbols, warm. Both start from the same phones. Stock is the published PyTorch model (2.14, CPU, AVX-512 available), stopped as its generator is called, median of 9. Ours runs from text, phonemizer included (0.04 ms), one thread, median of 15 or 21.

| ms per second of speech | |
|---|---|
| **Stock, one thread** | **118.7** |
| PL-BERT | 38.8 |
| Duration | 7.0 |
| Pitch and N | 16.3 |
| Text encoder | 4.7 |
| Decoder | 51.5 |
| Stock, four threads | 61.0 |
| **Shipping Student** | **15.8** |
| Phones, table lookup, durations, pitch, N | 0.15 |
| Context | 1.1 |
| Field | 14.1 |
| Script around the steps | 0.4 |

The stock text encoder studied earlier today is 4% of stock's time here.

## Why the field step was slow

Every 12.5 ms it rebuilt 2,576 inputs, normalized them all, and did 65,536 multiplications one at a time through an index list, in double precision. Of those, 56,341 read the phone's context, which is constant for the whole phone.

It is a weighted sum, so it separates exactly by how often the inputs change:

| Changes | What |
|---|---|
| Never | The constant, and everything the means and scales contribute |
| Once per phone | The symbol, its duration, its context |
| When the phone four ticks away changes | What that neighbour's context adds |
| Every tick | 17 numbers: phase, pitch, N, their differences, place in the sentence |

One relation goes further. The context is itself a sum of 24 table rows. So the product of each row with the weights can be done once, ahead of time, and kept. No product with the context remains when speaking, only rows added.

| | ms per second of speech, whole front end | Multiplications per second of speech | Numbers resident |
|---|---|---|---|
| Shipping | 15.8 | 5.64 million, and 0.21 million divisions | 7.8 million context numbers |
| Product once per phone | 2.12 | 2.05 million | the same, plus 0.4 million |
| **Product kept as rows** | **0.95** | **1.30 million** | 11.7 million, in place of the 7.8 million, plus 0.27 million |

Multiplications fall by 77%, but the time falls by 94%. The rest comes from contiguous storage and eight lanes at a time, which the index list had prevented. Astra's suspicion was right: most of the cost was the realization, not the relationship.

The kept rows are derived when the model opens, in 0.15 s, so the distributed size does not change. Resident memory for this table rises from 30 to 45 MB. Of the 0.95 ms, the context and field take 0.54 and the script around the steps 0.26.

## The same output

- Largest difference from the shipping field: 0.0000057, RMS 0.0000005. Sums are now FP32 where shipping uses FP64, so it is not equal bit for bit.
- Audio through Kokoro's generator with the same noise: 111 to 112 dB below the speech.

## Where the sound differs from stock

One part was exchanged at a time on stock's own durations, so frames line up. The figure is the root of the squared difference as a share of the field's own movement, over the six sentences. The field is what the generator receives beside the pitch.

| Exchanged for ours | Difference |
|---|---|
| Nothing (our copy of stock's decoder) | 0.0% |
| Compact text encoder | 7.0% |
| Pitch | 13.2% |
| N | 24.7% |
| Pitch and N | 28.9% |
| **Field step, with stock's pitch, N and durations** | **69.4%** |
| Field step, pitch and N | 71.0% |

- The field step, one weighted sum in place of stock's decoder and text encoder, accounts for most of the difference.
- Our durations are off by 19 to 46 ms RMS for each symbol, and every line is shorter than stock's, by 1 to 11%.
- Our pitch is off by 3 to 6 semitones RMS. That counts every tick where both curves are above 60 Hz, some of them unvoiced. The pitch also drives the generator directly, so its effect on the ear is larger than its share of the field.

These are distances, not percepts. The listening comparison has real stock Heart, the Student in its fast form, the best composition (compact text encoder, original decoder, our controls), and our field step on stock's controls. whisper base.en wrote the right words for all of them.

The earlier Boston clips all shared our durations, pitch and N, and the original decoder. They could not show the gap from stock.

## Predictions

Written before the form existed. The whole front end under 2 ms with kept rows: held, 0.95. Context and field under 1 ms with kept rows: held, 0.54. Difference under 0.0005 and audio over 90 dB below: held. Context and field under 3 ms with the product once per phone: failed in the first form (3.9 ms) and held after phones were taken 32 at a time (1.65 ms). Preparing the rows first took 4.6 s, and the same change brought it to 0.15 s.

## Limits

- One processor and six sentences. Nothing was measured on ARM or Hexagon. The operation uses portable vectors, so it has no AVX-only code.
- Stock ran in PyTorch, not in an optimized runtime. A faster stock is possible.
- The two front ends do not make equally good speech, so the ratio of times is not a ratio of value.
- The first sentence after opening is slower. It was not measured.

## Kept

`StudentFieldOperation.ps1` (through PSC) and `Test-StudentField.ps1` (3 of 3). Evidence: release assets, `front-end-race/`: `stock-time.txt`, `ours-time.txt`, `fast.txt`, `fast.csv`, `gap.txt`, `gap.csv`, `prediction.txt` and the scripts.
