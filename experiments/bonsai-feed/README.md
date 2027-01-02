# The feed-forward half, with more rows for each read of the weights

All 64 layers of Bonsai 2.5 27B have the same feed-forward half: a norm, `gate_proj` and `up_proj` (5,120 to 17,408), SiLU(gate) times up, and `down_proj` back to 5,120. Here it is one call for any layer and for 64, 128
or 192 rows, a number that is chosen when the library is built. **It is exact on the OnePlus 11** in layer 3, all three sizes: 3.6 ms for 64 rows, 6.15 for 128 (192 in the form before: 9.65), so 3.1 ms for each 64 rows once it has 128 of them. The form before it, 64 rows only, is
[../bonsai-attention](../bonsai-attention)'s `-Feed`: 4.4 ms.

## Why more rows

Every tile of weights is copied into fast memory once and multiplied by all the rows, 64 at a time, as the Kokoro generator does with its TallBlocks. So the copies cost the same for 192 rows as for 64, and the hands have
more to do for each copy.

## What lives how long

| Buffer | Bytes | Lives |
| --- | --- | --- |
| Weights, 8 batches of two jobs | 90,112 each | until all hands have folded both jobs |
| The matrix unit's output, 4 places, 2 for 192 rows | 163,840 a place for each 64 rows | until all hands have folded the job |
| The norm's codes | 327,680 for each 64 rows | until the last piece's gate and up |
| A piece's codes, two pieces | 65,536 for each 64 rows | until its `down_proj` is multiplied |
| Product of SiLU(gate) and up, one piece | 262,144 for each 64 rows | until its codes are made |
| x | 1,310,720 for each 64 rows | the whole call |
| A hand's sums of gate and up, 128 columns of both | 16,384 for each 64 rows and hand | until their product is made |

| Rows | Fast memory |
| --- | --- |
| 64 | 3,723,264 bytes |
| 128 | 6,508,544 bytes |
| 192 | 8,310,784 bytes |
| 256 | doesn't fit in 8,388,608 |

Three things keep it small, all three the same idea: use a number while it is in a register.

- **Gate and up by turns**, four tiles of 32 columns each. As soon as a hand has the sums of 128 columns of both, `SiluRows` (PSC) makes their product, so that gate and up never lie in memory as a whole.
- **down's sums go straight into x** (`FoldInto`, PSC).
- **The planes by turns**, and each set's second store doesn't keep the sums: one load of the unit's column table a set and no clear. The probe of that order is exact on the OnePlus
  ([../ring-stream/New-ReadoutLibrary.ps1](../ring-stream/New-ReadoutLibrary.ps1)).

## Checks

[Test-Feed.ps1](Test-Feed.ps1) runs the program in QEMU; the matrix unit, the copies and the threads are stand-ins there, as for the whole layer. Limits, set before the first run: 3 % relative RMS, 10 % for the worst number
of a row. Each 64 rows must also come out as the same bytes whatever stands beside them.

| Layer | Rows | x2, relative RMS, the two blocks | Worst number of a row |
| --- | --- | --- | --- |
| 0 | 64 | 0.078 % | 0.064 % |
| 1 | 64 | 0.085 % | 0.012 % |
| 3 | 64, 128 and 192 | 0.087 %, 0.061 % | 0.028 % |
| 30 | 64 | 0.216 % | 0.067 % |
| 62 | 64 | 0.242 % | 0.414 % |
| 63 | 64 | 0.241 % | 0.810 % |

## The unit's thread in 15 packets

With four hands at work each thread gets fewer packets a second than alone, and two sets of 128 inputs were 26 packets of the unit's thread, half of them a step of an address. Now each step stands in the packet of the
instruction that used the address, so two sets are 15. No number changes. Exact on the OnePlus 11 (f2daa83a with PSC at 4e0d4460, layer 3): 3.6 ms for 64 rows, from 3.75, and 6.15 for 128, from 6.4. The unit's own part
fell from 2.18 to 1.74 ms at 64 rows; it is at work for 48 % of the call at 64 rows and 55 % at 128. Much of what it gained it now waits for the hands: 1.71 ms for a free place at 128 rows, from 1.07.

## On the phone

OnePlus 11, 2027-01-01, by the session that holds the phone; 1a21cbde with PSC at 4e0d4460. Six cases, every call exact. Ticks of 19.2 MHz, without digests, the lowest and highest of a run's later calls:

| Rows | Call | For each 64 rows |
| --- | --- | --- |
| 64 | 71,544 to 72,502 (3.75 ms) | 3.75 ms |
| 128 | 122,609 to 123,229 (6.4 ms) | 3.2 ms |
| 192 | 184,987 to 185,665 (9.65 ms) | 3.2 ms |

Waiting for weights nearly goes away with 128 rows. Waiting for a free place takes over: 4,300, 20,700 and 44,600 ticks, so the hands' folds set the pace there. 192 rows have only two places for planes.

Digests of every step are in [Feed.Expected.csv](Feed.Expected.csv); a phone run is held against them.

## Running it

```powershell
./experiments/bonsai-feed/Test-Feed.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 1, 2, 3
./experiments/bonsai-feed/New-FeedFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 2 -Timed
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-2-timed
```
