# The feed-forward half, with more rows for each read of the weights

All 64 layers of Bonsai 2.5 27B have the same feed-forward half: a norm, `gate_proj` and `up_proj` (5,120 to 17,408), SiLU(gate) times up, and `down_proj` back to 5,120. Here it is one call for any layer and for 64, 128
or 192 rows, a number that is chosen when the library is built. **Nothing here has run on a phone.** The form before it, 64 rows only, is [../bonsai-attention](../bonsai-attention)'s `-Feed`: 5.2 ms on the OnePlus 11.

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

Digests of every step are in [Feed.Expected.csv](Feed.Expected.csv); a phone run is held against them.

## Running it

```powershell
./experiments/bonsai-feed/Test-Feed.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 1, 2, 3
./experiments/bonsai-feed/New-FeedFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 2 -Timed
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-2-timed
```
