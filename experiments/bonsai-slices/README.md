# 256 rows a pass, with x in slices

Can a pass of Bonsai 2.5 27B hold 256 tokens in the 8 MiB of fast memory of a Snapdragon 8 Gen 2, and what would it gain over 128? `Get-Slices.ps1` compiles two typed classes with PSC and prints every map and every time below.

**On the phone, January 2, 2027.** One OnePlus 11 (SM8550), layer 3, 256 rows, library `slicesfour` 3186417F: exact against the simulator's digests in 11 of 11 calls. A bite is 32 output rows by 5,120 inputs for all tokens of the block; the half has 1,632.

| Rows | Library | One call | One bite | One bite for 128 rows |
|---:|---|---:|---:|---:|
| 128 | `deeplinetwo`, 6 tiles ahead | 3.604 ms | 2.21 µs | 2.21 µs |
| 256 | `slicesfour` | 6.002 ms | 3.68 µs | 1.84 µs |
| 256 | `slicesfour`, 6 tiles ahead | 5.919 ms | 3.63 µs | 1.81 µs |
| 128 | `deeplinetwo` F026EEAD, now | 3.260 ms | 2.00 µs | 2.00 µs |
| 256 | `slicesfour` 78B54A4C, now | 5.359 ms | 3.28 µs | 1.64 µs |
| 256 | `slicesfour` 78B54A4C, 6 tiles ahead | 5.283 ms | 3.24 µs | 1.62 µs |

The last three rows have longer pauses for waiting threads and the rows' factors in cached memory, and are exact too: a token costs 19 % less than at 128 rows. The raw lines are in [the phone's record](../../docs/results/bonsai-phone-runs-20270102/README.md).

About the first library: a token costs 18 % less than at 128 rows. The matrix unit works 4.1 of the 5.9 ms and waits most for a free place for its sums (1.16 ms) and for tiles as bytes (0.41 ms). Both are the hands' work: each of the four makes tiles for 1.6 ms and finishes sums for 3.2 ms. Making doesn't grow with the rows, finishing does. The count from before, 5.9 to 6.7 ms below, held; a later one from the 128-row line's ticks, 4.7 to 5.3 ms, was too low.

In the simulator it is 0.07 to 0.11 % off exact arithmetic for layers 0 and 3, as the 128-row line is, and 0.27 to 0.35 % for layers 42 and 63, with copies at once or late (`Slices.Expected.csv` has the digests for 0 and 3). The program is `FeedSlices.Program.ps1` in PSC's `transfer/hexagon-kernels/bonsai`; `New-SlicesLibrary.ps1`, `New-SlicesFixture.ps1` and `Test-Slices.ps1` call it. Its weights' bytes are one ring of 8 tiles and not the two rings of the map below, because one multiply may take its weights and its codes from different pages of 4 MiB. The recurrent half for 256 rows is a count only.
**It fits, and it gains a little.** Feed-forward 5.9 to 6.7 ms for 256 rows, where two passes of 128 take 7.2 measured: 7 to 18 % less. The recurrent half, by a straight line through its phone runs, 7.1 against 8.0: about 11 % less. More than 256 gains nothing further in the feed-forward half.

## The form to build

x stays in main memory and comes in by slices, so its room is 524,288 bytes in place of 5,242,880. In main memory it is 80 strips of 64 columns, all rows of the pass in a strip: 64 rows of a strip are 16,384 bytes in one piece, so every copy is a plain one.

| At | Bytes | What | Lives |
|---:|---:|---|---|
| 0 | 983,040 | gate and up as bytes, 6 tiles | until multiplied by all rows |
| 983,040 | 1,310,720 | codes of x | from the norm until gate and up are done |
| 2,293,760 | 622,592 | weights as 2 bits, tables, the hands' rows | the whole call |
| 2,916,352 | 655,360 | sums, 4 places | until finished |
| 3,571,712 | 2,097,152 | SiLU(gate) up in 32 bits, 2 pieces | until a piece is codes |
| 5,668,864 | 524,288 | x, 8 slices | in, a round's sums added, out |
| 6,422,528 | 1,310,720 | codes for down, 5 pieces | until their round is multiplied |
| 7,733,248 | 655,360 | down as bytes, 4 tiles | until multiplied by all rows |
| 2,916,352 | 5,242,880 | x for its norm, 4 slots of 64 rows | before the first sums |

Every room the matrix unit reads or writes begins at a multiple of 2,048 and lies in one page of 4 MiB, padding counted. The bytes of gate and up stand in the page of their codes, and those of down in the page of theirs: no phone has shown yet that one multiply may name two pages.

**The product may stay in 32 bits.** Nine rooms for down's codes would need it in 16 bits, with a scale for each row that isn't known yet when the first columns are made. Five rooms need no such thing and cost nothing: down in 4 rounds of 4, 4, 4 and 5 pieces, where x passes 4 times instead of 2, is as fast as nine rooms with 16 bits (5.91 to 6.73 ms against 5.89 to 6.68). The unit is the slow side by then, and the copies have time to spare.

## Time by count

Each range is what three sets of costs give. All three agree with the phone's four runs of today's line to 0.06 ms (2.562, 3.928, 2.661 and 3.604 ms), and they differ in what the runs leave open, above all how fast the unit alone is.

| Rows | Feed-forward fits as | ms | for 128 rows | Recurrent half, for 128 rows |
|---:|---|---:|---:|---:|
| 128, today | x inside | 3.60 measured | 3.60 | 4.01 |
| 128 | 9 rooms | 3.6 to 3.8 | 3.6 to 3.8 | 4.01 |
| 192 | 9 rooms | 4.7 to 5.2 | 3.15 to 3.45 | 3.71 |
| **256** | **5 rooms** | **5.9 to 6.7** | **2.96 to 3.37** | **3.56** |
| 320 | 3 rooms, or 7 with 16 bits | 7.3 to 8.8 | 2.9 to 3.5 | 3.47 |
| 384 | 5 rooms, 16 bits, 2 places for sums | 9.3 to 10.6 | 3.09 to 3.54 | 3.41 |
| 448 | 3 rooms, 16 bits, 2 places | 12.1 to 13.6 | 3.46 to 3.90 | 3.36 |
| 512 | does not fit | | | 3.33 |

What stops more rows: codes and products grow with the rows, so the queues shrink and the unit waits; and from 256 on the unit itself is busy about three quarters of the time, so fixed costs have little left to give. A gate multiplied in and never stored frees 786,432 bytes at 256 rows in the recurrent half only, which then holds 512. The feed-forward half doesn't change.

A prompt gains only for its full blocks of 256. Up to 128 tokens today's passes stay the better ones.

## What is measured, and what is not

- Measured on a phone: the four line times above; copies at 49 GB/s; tables 0.944 and 1.348 ms and out_proj 0.609 and 1.007 ms at 64 and 128 rows; tables with the recurrence 1.850 and 3.005 ms.
- Counted in a simulator: packets for each piece of the hands' work.
- Chosen so that the line's four runs come out: nanoseconds for a packet, the unit's time for a tile, the fixed time of a call.
- Guessed: that those costs stay as they are at 256 rows; that many copies of 16 KB run as fast as one large one; the straight line for the recurrent half, where nothing was acted out; 556 packets where a product is narrowed to 16 bits (no such kernel exists).

## Run

```powershell
./experiments/bonsai-slices/Get-Slices.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory <PSC's compiled faculties>
```

The program, in the simulator and for the phone:

```powershell
./experiments/bonsai-slices/Test-Slices.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3
./experiments/bonsai-slices/New-SlicesLibrary.ps1 -Out build/bonsai-slices/lib -PscPath ../PSC/PSC.ps1
./experiments/bonsai-slices/New-SlicesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 [-Timed] [-Ahead 6]
```
`-What Maps` prints the maps alone, `-What Times` the times.
