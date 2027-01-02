# Column first: gate and up in strips of columns of the weight tables

Scott asked for this order to be tested. The matrix unit takes 1,024 columns of `gate_proj` and `up_proj` over all 1,024 outputs of a piece, then the next 1,024, with a running sum for every output. Today's order takes all
5,120 columns for 32 outputs at a time. It is [../bonsai-feed](../bonsai-feed)'s feed-forward half with that one change: the same weights, inputs, kernels of the matrix unit, SiLU, `down_proj` and **the same bytes out**.

**On the OnePlus 11 it is slower**, and exact (2027-01-02): 4.14 ms against 3.61 for 64 rows, 7.33 against 6.16 for 128. The running sums cost more than any wait they could hide, so strips everywhere are not the way.

## What differs

| | Today | Column first |
| --- | --- | --- |
| A job of the matrix unit | 1 tile of 32 outputs, 40 sets | 4 tiles of 32 outputs, 8 sets |
| A hand's sums of gate and up | 16 KB for each 64 rows, in turn | 128 KB for each 64 rows, all at once |
| The fold | keeps the sums in registers for a whole row of columns | loads and stores them in every strip after the first (`FoldTilesOn`, PSC) |
| SiLU times up | after each 128 columns | in the last strip |
| Fast memory, 64 / 128 rows | 3,723,264 / 6,508,544 | 4,182,016 / 7,426,048 bytes |

Running sums are all that this order can cost here: x is whole before the call starts. What it can win is at the edge, where `o_proj`'s first columns are final while its last are still being made. That is not built yet.

## Checks

[Test-Column.ps1](Test-Column.ps1), QEMU with the same stand-ins as the original's test: layer 3, 64 and 128 rows, all 280 digests the same as [../bonsai-feed/Feed.Expected.csv](../bonsai-feed/Feed.Expected.csv).
Qualcomm's assembler accepts the packets of both libraries (`Invoke-HexagonSimulator.ps1 -Mode Check`, 0 wrong). QEMU says nothing about time.

## On the phone

OnePlus 11, 2027-01-02, by the session that holds the phone; 9788f133 with PSC 2a4f7af1. All four cases exact. "A bite" is one tile of 32 outputs by 5,120 inputs, all rows of the block.

| Rows | Column first | Today's order, same heat |
| --- | --- | --- |
| 64 | 4.14 ms, 2.54 us a bite, unit busy 45 % | 3.61 ms, 2.21 us, 48 % |
| 128 | 7.33 ms, 4.49 us a bite, unit busy 51 % | 6.16 ms, 3.77 us, 55 % |

## The edge, not run on a phone yet

[Edge.Program.ps1](Edge.Program.ps1) is a copy of the whole attention layer's program with two more timer words: words 11 and 12 from record byte 1,024 are the ticks the matrix unit's thread waits for codes before the feed forward's
first gate (the edge behind `o_proj`) and before `o_proj`. The first is the most that strips behind that edge can win. In QEMU all 1,528 digests are as `AttentionCall.Expected.csv`.

```powershell
./experiments/bonsai-column-first/New-EdgeFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 [-Timed]
# then Invoke-RingStream.ps1 -Check build/bonsai-attention/call-whole-0[-timed]
```
