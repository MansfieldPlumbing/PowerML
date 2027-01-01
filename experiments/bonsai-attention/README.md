# One full attention layer of Bonsai by the chip's kernels

Layer 3, from what comes in to what goes out, for two blocks of 64 rows in a row: both norms, 24 query heads over 4 kept heads of keys and values, the gate, and the feed forward.
The kernels are PSC's (`transfer/hexagon-kernels/Heads.ps1` and `Folds.ps1`). The check runs them in QEMU and holds them against [the layer reference](../bonsai-layer-reference/README.md).

**No phone has run this, and there is no time in it.** QEMU counts packets; it has no matrix unit, no fast memory and no DMA.

## Run it

```powershell
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
./experiments/bonsai-attention/Test-Attention.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
```

PSC needs its draft 127. The second command takes about half a minute, and a few minutes more the first time, while PSC builds its parts. `-Pass Given -AttentionOnly` takes seconds.

## What is the chip's code and what isn't

The chip's: every step between two ternary matrices, over all rows and heads, one program for each stretch. Also `FoldPlanes`, the step behind the matrix unit, for three tiles of every matrix.
Not the chip's: the ternary products themselves, worked out on the PC in whole numbers, and the few floats that say what 1 is worth in a row, which a phone program has to multiply out once a row and matrix.

## Results, 2027-01-01

Relative RMS, and after it the worst number over its row's largest; the larger of the two blocks. "Given": each stretch gets the coded reference's N and is held against the coded reference, so this is the kernels' own error.
"Run": nothing but `x` goes in, held against exact arithmetic. "8-bit inputs": the coded reference itself against exact arithmetic, for comparison.

| Step | Given | Run | 8-bit inputs |
| --- | --- | --- | --- |
| queries, normed and turned | 0.07 %, 0.07 % | 1.5 %, 2.8 % | 1.5 %, 2.8 % |
| softmax | 0.08 %, 0.3 % | 1.7 %, 8.4 % | 1.7 %, 8.6 % |
| what the queries read | 0.04 %, 0.1 % | 1.3 %, 3.7 % | 1.3 %, 3.7 % |
| and gated | 0.05 %, 0.2 % | 1.3 %, 4.8 % | 1.3 %, 4.5 % |
| back to the model's width | exact N | 0.35 %, 0.4 % | 0.34 %, 0.4 % |
| after attention, `x1` | 0.00 % | 0.12 %, 0.15 % | 0.12 %, 0.1 % |
| SiLU of gate times up | 0.01 %, 0.01 % | 1.2 %, 2.1 % | 1.1 %, 1.6 % |
| what goes out, `x2` | 0.00 % | 0.17 %, 0.13 % | 0.16 %, 0.1 % |

- Every code made from given numbers is within 1 of the reference's; 1 in 90 or fewer is off at all.
- **The kernels add next to nothing to what 8-bit inputs cost.** What the layer adds to a row is 0.44 % and 0.40 % from exact arithmetic.
- 45 tiles of 64 rows by 32 outputs from `FoldPlanes`, all seven matrices, are exact.
- The check does notice a fault: one row of 64 turned by the next position's angles puts every step from there to the gate's codes outside its tolerance.

Limits set before the first run and not changed: given, 0.3 % and 1 %, codes within 1; run, 3 % and 10 %.

Vector packets for a block of 64 rows, one thread, all in memory that answers at once:

| Stretch | Packets |
| --- | --- |
| `x` to the first norm's codes | 304,388 |
| queries, keys, values, softmax and read over one chunk of 128 positions, gate, codes | 3,622,324 |
| of it, scores and reads alone; each further chunk of 128 positions costs this again | 2.58 million |
| added to `x`, second norm, codes | 477,652 |
| SiLU, times, codes | 1,766,052 |

## Left for the phone

- One program that ties the matrix unit, `FoldPlanes` and these stretches together, with rows shared out over threads, tables in fast memory, and the cache brought in by DMA in chunks of 128 positions.
- More than 128 positions on real numbers: the reference has 128. Three chunks are checked on random numbers in PSC.
- Ideas, not tried: keys and queries in 8 bits would halve the scores' packets; two queries could share one load of a key; `Align` could be folded into the kernels behind it.
