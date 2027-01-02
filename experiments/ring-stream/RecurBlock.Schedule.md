# The recurrence over a block, as one call: the schedule

A plan for the chip version of [RecurBlock.Arithmetic.ps1](RecurBlock.Arithmetic.ps1), mode 2 with 16-bit keys in the products and 24-bit keys in the table's update. **No chip code for it exists.** Packet and byte counts are estimates or PSC's own packet counts; nothing here is timed.

## Kernels

| Work | Kernel (PSC) |
| --- | --- |
| Rows of keys and queries to the matrix unit's bytes | `PairKernels::Quads`; `Quads24` for the update's keys |
| A state table to int16 columns, one scale a table | `RecurKernels::Columns`, then `PairKernels::Columns32` |
| The rows' deltas, row after row | `RecurKernels::Solve` |
| Deltas to the unit's bytes | `PairKernels::Inputs4` |
| Products and their sums back to int32 | `PairKernels::Less`, `Product`, `Join` (`$Long` for the update) |

`Solve` fits the block form as it is: `v` is the row's values, `look[t]` is `P_t` times the held table's answer to key `t`, and `c[t][b]` is `R(t,b) (k_b . k_t)`.

## For 64 rows of one layer

16 key heads, each with 3 value heads: 48 tables of 128 x 128.

| Step | How often | Made by | Needs | Gives |
| --- | --- | --- | --- | --- |
| A. keys and queries to unit length, to bytes | key head | a hand | the rows' projections | K and Q as rows, K as columns |
| B. `K K'` and `Q K'` | key head | matrix | A | 64 x 64 sums, 16 multiplies each |
| C. table to columns | value head | a hand | the table in fast memory | panels |
| D. `K S0` and `Q S0` | value head | matrix | A, C | 64 x 128 sums each |
| E. coefficients and `look` | value head | a hand | B, D, the decays | Q15 words, int32 rows |
| F. `Solve` | value head | a hand | E | delta |
| G. delta to bytes | value head | a hand | F | columns |
| H. read `P (Q S0) + (R o Q K') delta` | value head | matrix, then a hand | D, G | the head's read |
| I. table `P S0 + (R o K)' delta` | value head | matrix (4 x `Product`, long), then a hand | G, keys at 24 bits | the new table |
| J. norm, gains, side, e | row | hands | all 48 reads | e, 6,144 a row |

A value head's decays differ from its key head's other two, so B is shared by three heads and E to I are not.

## Threads and waits

- **Four hands.** A hand owns 4 key heads and their 12 value heads for the whole call, so no table is shared and no step needs all hands.
- **One matrix thread.** It takes whatever product is ready, as the attention call does: two places, so that it can be one head ahead.
- **One step where everyone waits: before J**, because a row's norm is over all 48 reads. A hand can take rows as soon as the last read is in.
- **One DMA thread's work** (the first hand, between its own steps): the next head's table in, the last head's table out. A head's table is 64 KB; 2 a hand in fast memory is enough.

## Fast memory

The tables of all 48 recurrent layers are 144 MiB, so a table comes in and goes out once for every stripe of rows. Resident at once: 8 heads' tables (512 KB), their int16 columns and panels, and for each group of 64 rows the projections, keys, queries, deltas and e. Rows per block stays a parameter, and the x of PowerML 88 keeps its place on entry and exit.

## What decides the time

About 1.4 to 1.6 million packets over four hands, most of them `Join` (470,000) and `Solve` (48 x 13,602 = 653,000). At the feed-forward half's measured rate for a hand that is 1.2 to 1.5 ms for 64 rows. The matrix unit has about 6,700 multiplies, well under 0.5 ms: **its busy share will be low, about 10 to 30 %**, and this part is bounded by the hands. It is the reason to run it in one call with work for the matrix thread: the layer's projections before it and the feed-forward half behind it.

## Order of building

1. One value head, one hand, no matrix thread: C, D, E, F, with digests of `look` and delta against the PC. Smallest thing that can be wrong.
2. All 48 heads, reads and tables (G to I), digests of the reads and the new tables.
3. Four hands and the matrix thread, J, then the time.

Each needs a run in QEMU before the phone.

## What the first group of four layers is held against

Made on the PC from the reference, not in git (it is large); [RecurBlock.Group0-3.csv](RecurBlock.Group0-3.csv) has every file's SHA-256.

```
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights <weights> -Out build/bonsai-layer-reference/group0-3 -Layers 0,1,2,3
```

The rows that go in are `layer0/block<b>/*/x.f32`; each layer's x after it is its `x2.f32`; the tables after a block are `state.f32` (layers 0 to 2; layer 3 is attention and keeps keys and values). 64 rows are block 0. 128 rows are block 0 and then block 1, with the tables after block 1. `exact` is double precision; `coded` has the products quantized, and is the one the chip's numbers are nearer to. Both chain one layer's exact output into the next, so a chip that carries its own x is held to a tolerance, not to the bytes.
