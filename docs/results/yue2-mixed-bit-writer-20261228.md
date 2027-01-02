# YuE2's writer in mixed bit sizes the matrix unit reads as they are

> **Replaced, December 28, 2026.** The rounding below is GPTQ: it builds `H = 2 XᵀX` and spreads each error through the Cholesky factor of H's inverse, which solves a least-squares problem row by row, and its scales were chosen by squared error. Scott does not allow least squares. The sizes were also picked to hit an average of about 2.25 bits, from estimated damage, not from what each matrix needs. Neither carries over. The replacement measures each matrix's real drift alone at 1, 2, 4 and 8 bits with fixed-rule scales and no least squares: `yue2/bits-scan/` on branch `claude/yue2-bits-scan`. This page stays as a record.

Results from December 28, 2026. These are measured in a simulation on a cloud CPU in 32-bit float. Nothing here has run on a phone yet, and the converter has not been written in PowerShell yet: that is the next job.

Question: how small can YuE2's writer get with every matrix stored in a format the V73 matrix unit (HMX) reads directly, without a training loop, while staying as close to the released writer as Song F, which Scott judged "it sounded fine"?

## Source

| What | Value |
| --- | --- |
| Model | YuE2 3B as released, `m-a-p/YuE2-3B` at revision `8f24312f`, `model.safetensors` |
| SHA-256 | `1d55c42c1a9875c34f5d736e15078449992b044e807ce2a138e6cf289a1e59e9` |
| License | CC BY-NC 4.0. Credit: Multimodal Art Projection (m-a-p), YuE2 |
| Part converted | the writer's 28 layers: q, k, v, o, gate, up and down, 1.409 billion weights. Embedding, output head, norms, sound half and decoder untouched. |

No weights are in this repository.

## Formats

All from `yue2/phone-test/low-bit/README.md`, measured on an SM8550:

| Size | Load | Codes |
| --- | --- | --- |
| 1-bit | `weight.sbit` | 1 and -1 |
| 2-bit | `weight.c` | -2, -1, 0, 1 |
| 4-bit | `weight.n` | -8 to 7 |

Each output row has one 16-bit scale. The matrix unit adds a whole row into one sum, so a scale for each group of 32 inputs would not be free there. A row's scale may be negative, which turns -2..1 into -1..2.

Every input passes through a fixed 1024-point Hadamard mix with fixed signs, the same one for all matrices. On the phone that is a fast Walsh-Hadamard transform of each activation row on HVX, 10 add and subtract stages per 1024 values, before the matrix unit (not built yet).

## Rounding

1. Layers are converted in the order they run, and inside a layer in the order q, k, v, o, gate and up, then down. Each matrix sees the inputs that the converted matrices before it produce.
2. Calibration: 12 songs, 9,990 codes. Eight were made by the released writer in four other styles with seeds 11 and 22; four were made by earlier low-bit writers with the test song's words (the 2-bit file, and 7, 14 and 28 ternary layers). The test song itself is never used. Their inputs give `H = 2 XᵀX` per matrix, in the mixed basis, with 1% of the mean diagonal added.
3. Each row's scale is the best of 27 multiples of the row's RMS (0.2 to 2.8), both signs, judged by the rounding error weighted by H's diagonal.
4. Columns are rounded in order to the nearest code, and each column's error is spread over the columns after it through the Cholesky factor of H's inverse (GPTQ-style error feedback, blocks of 128).

No refit after rounding and no training loop, but the error spreading itself is least squares (see the note at the top).

## Choosing the sizes

1. A scan converted every matrix at 2 bits and carried those forward, and for each matrix measured the output error at 1, 2 and 4 bits: `‖ΔW X‖² / ‖W X‖²` in the H norm.
2. Damage estimate per matrix: that error, relative to ternary's, times how much that layer alone at ternary moved the writer and the share of that kind of matrix from an earlier all-layer scan. These estimates are not measurements.
3. Each matrix takes the size with the least damage plus a price per byte. The price was set for about 2.25 bits a weight.

The result (`sizes.json`): 11.8% of weights at 4 bits, 87.1% at 2 bits, 1.2% at 1 bit. Every v is at 4 bits. Layers 1 and 27 are mostly at 4 bits, the o matrix of nine layers, and k of layers 1, 14 and 27. Layer 0's q and gate are at 1 bit.

| Layer | q | k | v | o | gate | up | down |
|---|---|---|---|---|---|---|---|
| 0 | 1-bit | 2-bit | 4-bit | 2-bit | 1-bit | 2-bit | 2-bit |
| 1 | 2-bit | 4-bit | 4-bit | 4-bit | 4-bit | 4-bit | 2-bit |
| 2 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 3 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 4 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 5 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 6 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 7 | 2-bit | 2-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 8 | 2-bit | 2-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 9 | 2-bit | 2-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 10 | 2-bit | 2-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 11 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 12 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 13 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 14 | 2-bit | 4-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 15 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 16 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 17 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 18 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 19 | 2-bit | 2-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 20 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 21 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 22 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 23 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 24 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 25 | 2-bit | 2-bit | 4-bit | 2-bit | 2-bit | 2-bit | 2-bit |
| 26 | 2-bit | 2-bit | 4-bit | 4-bit | 2-bit | 2-bit | 2-bit |
| 27 | 2-bit | 4-bit | 4-bit | 4-bit | 4-bit | 4-bit | 4-bit |

## Drift

KL divergence from the released writer, per code, over the first 500 codes of the test song (Song A: style and words of the default prompt, seed 831001), teacher-forced. Lower is closer.

| Writer | Bits a weight, scales included | Size | First 7 layers | 14 | 21 | All 28 |
| --- | --- | --- | --- | --- | --- | --- |
| Earlier: ternary with a scale per 32 inputs, not phone-ready | 2.5 | 440 MB | 0.051 | 0.186 | 0.317 | 0.441 |
| All at 2 bits (`weight.c`), one scale per output | 2.01 | 353 MB | 0.043 | 0.150 | 0.286 | 0.401 |
| **Mixed sizes, `sizes.json`** | **2.23** | **393 MB** | **0.035** | **0.098** | **0.183** | **0.276** |
| The same, with every q and k that was at 2 bits at 1 bit (`sizes-qk-1bit.json`) | 2.11 | 372 MB | 0.065 | 0.203 | 0.321 | 0.431 |

For scale, from Scott's ear: 14 ternary layers and 14 from the published 2-bit file (0.272, Song F) "sounded fine", and 21 and 7 (0.357, Song G) was "definitely a song".

**q and k at 1 bit.** Both runs used the same method, the same calibration and the same kind of scale search, and only the size of 52 q and k matrices changed. Moving them from 2 bits to 1 bit saves 21 MB (5%) and raises the drift from 0.276 to 0.431. Keep q and k at 2 bits.

## Songs

One grunge song made twice, same words, style and seed: once by the released writer, once by the mixed writer, with the sound half and decoder unchanged. Neither clips or drops out. Scott has not listened yet; the key stays hidden until he has.

## Files

| File | SHA-256 |
| --- | --- |
| `yue2/mixed-bits/sizes.json` | `3fa7acbb30e1786e482ac7ad6a7c147d5263233f78258fa8ba5ffb8549cfdf3a` |
| `yue2/mixed-bits/sizes-qk-1bit.json` | `9b0d2f3dee3a6ce3bcaebd98c7c264c0bf80058fa25e085c69acf25ee54cf636` |
| Converted writer, simulated, 16-bit float, not in the repository | `b0aa27545d9ac9a523623142f7ee5df1ef1c6ce302cfaca2b89410579f25cb28` |

Each key in the size files is `layer,matrix`; the values are `1`, `c` (2-bit `weight.c`) and `4`.

## Not done yet

- The converter in typed PowerShell, writing the packed codes and scales in the order the matrix unit reads them, with hashes of the packed file.
- The Hadamard mix on HVX, and a phone run of one converted layer against this simulation.
- Scott's ear on the song pair.
