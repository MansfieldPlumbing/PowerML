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

## One line of work, with the scales inside the weights

The program is PSC's `transfer/hexagon-kernels/bonsai/FeedLine.Program.ps1`. The form above reads the matrix unit's sums after every 128 inputs, because every 128 have a scale of their own, and each hand owns 16 rows, so all wait for
the slowest. Here:

- **The weights carry their scales.** The copies bring 2-bit codes and a byte of scale for each output and 128 inputs; a hand makes bytes of them (`UnpackKernels`, PSC), an odd number from 1 to 127 of the output's largest
  scale with the weight's sign. Then the unit adds up all 5,120 inputs of gate and up before it is read, and 1,024 of down, whose codes have a step for each 1,024. That is 3,808 readings for 64 rows and not 65,280.
- **A reading is two planes of bytes, a total in 16 bits with its scale already in.** The unit's output table shifts each of 32 outputs by its own power of two and adds half a step; what is left of the scale, a number
  from 1 to 2, is one rounding multiply in the hands. Anything but a power of two in that table is off by one now and then on the phone (probe of 2027-01-02), so there is nothing else in it. The PC picks the powers from the
  length of each output's weights: gate's and up's totals get 16/28 of the largest that the lengths allow (four texts through all layers used up to 10.4, and up of layer 42, which
  gets 24, 14.9), and down's nearly all of it. A total beyond that stays at the end of the range.
- **Three kernels finish an answer** (`HalfKernels`, PSC): one turns the rows' scales into whole numbers, one adds a strip's totals to a piece's 16 rows, and one reads SiLU from 32 parabolas and multiplies gate by up, all in 16 bits.
- **No hand owns anything.** Two counters hand out the next tile to make and the next answer to finish. A hand that is free makes a tile if too few are ahead of the unit, else it finishes the oldest answer, else it
  makes a tile if there is room. Too few is fewer than the input's fourth word after x1 says, and 4 where that is 0 (`-Ahead` of the fixture); the ones being made count. Whoever adds the last strip to a piece's 16 rows turns them into codes.
- **The unit's thread only multiplies.** A sixth thread, the feeder, asks for all copies, looks at the descriptors, which stay in main memory, and writes down what the next job needs once it is all there.
- **Both transforms are in 16 bits** (`ShortKernels`, PSC): down's 1,024 inputs take about 270 packets a row and not 700, x with its norm about 1,300 and not 3,500. A shift that turns out too small is seen and made good. Up's rows already carry the signs of down's inputs, and down's inputs stand in the order that the
  transform leaves.
- **Every hand's time is kept**: record words 1,296 + 128 h and 1,300 + 128 h, its ticks of making tiles and of finishing answers. The rest of its time it waited.

It changes the model a little: a scale is rounded to one of 64 steps of its output's largest. `Parts` in the test's table is what that alone does to what the layer adds, in double precision.

| Layer | Rows | x2, relative RMS, the blocks | What it adds, off by | of that the rounded scales |
| --- | --- | --- | --- | --- |
| 3 | 64 and 128 | 0.105 %, 0.075 % | 1.16 %, 1.13 % | 0.63 %, 0.60 % |
| 30 | 64 | 0.259 % | 1.45 % | 0.71 % |
| 62 | 64 | 0.317 % | 1.26 % | 0.62 % |
| 63 | 64 | 0.313 % | 0.65 % | 0.29 % |

With totals in 32 bits and the older transforms, layer 3 was off by 1.15 and 1.11 % and layer 63 by 0.58 %. No other layer was run in this form.

Fast memory with eight tiles as bytes: 5,103,616 bytes for 64 rows, 8,200,192 for 128. What it does to the model's answers, on a PC, 4 texts of 1,024 tokens: 99.15 % the same next word as the exact model with the odd
steps, 99.27 % with the form above.

On the OnePlus 11, layer 3, 2027-01-02, by the session that holds the phone, eleven calls a case, every one exact. Medians without digests; a bite is 32 outputs by 5,120 inputs for all rows, and a call has 1,632 of them:

| Form | 64 rows | 128 rows |
| --- | --- | --- |
| sums read after every 128 inputs (f2daa83a) | 3.61 ms, 2.21 us a bite | 6.16 ms, 3.77 us |
| the line, the unit's thread looks after the copies (d1e8f7fa) | 3.85 ms, 2.36 us | 5.76 ms, 3.53 us |
| the line with the feeder (c6f0f833) | 3.04 ms, 1.86 us | 4.85 ms, 2.97 us |
| down's transform in 16 bits, six tiles ahead (bc6c93cf) | 2.87 ms, 1.76 us | 4.35 ms, 2.67 us |
| totals in 16 bits, 32 outputs a pass (B54E420E, 711C852D) | 2.56 ms, 1.57 us | 3.93 ms, 2.41 us |
| totals in 16 bits, 64 outputs a pass (EEA24684, 6D87E98F) | 2.66 ms, 1.63 us | 3.60 ms, 2.21 us |

Of the 2.97 us the unit multiplies 2.00 and waits 0.77 for a tile as bytes, with two tiles kept ahead. A hand makes tiles for 0.90, finishes answers for 1.57 and waits 0.50. With four, six and eight tiles ahead bc6c93cf takes 4.38, 4.35 and 4.39 ms.

**64 outputs a pass, `-Deep`** (also `New-DeeplineoneLibrary.ps1` and `New-DeeplinetwoLibrary.ps1`). The unit takes two tiles at once, whose bytes the hands write side by side and in two's complement (`TightKernels`, PSC, 38 packets for 128 inputs of a tile where the other form takes 33). Copies,
tiles in memory, jobs and answers stay as they are, and in QEMU the digests are the same, byte for byte (layer 3, 64 rows; 128 rows with `-Touch` only). A probe of the unit alone took 1.13 us a bite on the phone in this form and 1.49 in the other. The line itself gains at 128 rows only: 2.21 against 2.41.

**The totals in 16 bits are exact on the phone, January 2, 2027** (layer 3, four libraries, with digests and timed: 11 of 11 calls right in all eight runs). Every library of this line built before PowerML 710dd6b5 and PSC #147 held a loop start that didn't stand first in its packet. The processor takes one only there. QEMU refuses such a packet outright, but its stand-in for the matrix unit never runs it, so the line was right in the simulator and stopped after 392 of 1,728 tiles on the phone. PSC refuses to pack one now. The attention half as a line has not run on a phone with the repair.

**What a hand's time goes into.** `New-FeedLibrary.ps1 -Clock` makes a library that times each vector kernel of the line, and plain stores, loads, look-ups, sums, scalar steps and numbers read back from the vector unit, with one, two and four hands at once, beside a matrix unit that multiplies (fixture `New-FeedFixture.ps1 -Clock -Ahead 1`) or stands still (`-Ahead 2`). The phone's ticks on January 2 have the hands busy 87 % of the line and the unit 60 %, so this is to show whether fast memory, the threads' shared slots or the kernels themselves set that pace. It has run in QEMU only.

**The builders are compiled, January 2, 2027.** The attention call and the line are typed classes in PSC now, `transfer/hexagon-kernels/bonsai`. `New-FeedLibrary.ps1` and `../bonsai-attention/New-AttentionCallLibrary.ps1` have PSC compile them, with the kernels and the phone wrapper, once for each
state of the sources and of PSC.ps1: 58 s on a 4-core Linux machine, and then 0.3 s a library.

- **The bytes are the same.** PSC.ps1 F3088FA0 gives `lineone` B54E420E, `linetwo` 711C852D, `deeplineone` EEA24684 and `deeplinetwo` 6D87E98F, the files that were repaired by hand. The attention call, packed by PSC.ps1 A41FF567, gives 51D18268, the file the scripts made that day.
- **On the phone** (OnePlus 11, layer 3, January 2, all eight runs exact, 11 of 11 calls each): 1.57 µs a bite at 64 rows (2.562 ms), 2.41 at 128 rows (3.928 ms), and 2.21 with 64 outputs a pass (3.604 ms). Before: 1.76 and 2.67.
- **Not run on a phone:** the attention call as PSC.ps1 F3088FA0 packs it, and any layer but 3.
- **The attention half as a line** is compiled too: 64CF90BA, again the repaired file. It has not run on a phone with the repair.
- **Fixtures and the QEMU tests are compiled too**: a fixture takes 1 to 3 s, and ten of them are the scripts' byte for byte (layers 3, 43 and 63). Every committed digest of the line comes out again.
- **Still scripts**, so nothing is built from them: the form before the line (`Feed.Program.ps1`, `Feed.Layer.ps1`), which `../bonsai-column-first` stands on. The line's script files are gone; its history has them up to b4e001d4.

## The transform between gate times up and down, on the matrix unit

`-Turn` on `New-FeedLibrary.ps1`, `New-FeedFixture.ps1` and `Test-Feed.ps1`. On the phone the hands set the pace at 128 rows while the unit works some 60 % of the time, and turning the 1,024 products of a piece into down's codes is their largest step behind a tile. Here a hand only makes two planes of bytes of them (PSC's `TurnKernels`), 149 packets a row in place of about 305, and the unit does the transform between two tiles: 1,024 passes for each 64 rows and piece, 13 % more than it has to do anyway. What it writes is down's input as it stands.

- **Wrong on the phone, so it stays off.** `turnlinetwo` 9CC1F662 ran twice on January 2, 11 calls each: up's and gate's codes right, down's codes and x2 wrong, the same way each time. Of the first four rows one was right, one 8 % off and two were something else. The cause isn't known. With its digests it took 3.487 ms, and the same line without it 3.441, so at 128 rows there is nothing to win and nobody looks for the cause.
- **In QEMU** it is right. Off exact at 128 rows, the reference's first and second block: layer 0 0.124 and 0.092 % (today's form 0.100 and 0.074), layer 3 0.115 and 0.081 (0.105 and 0.075), layer 63 0.335 and 0.377 (0.313 and 0.348). `Turn.Expected.csv` has the digests.
- **Weights and fixtures stay as they are.** The unit's tables, 16,896 bytes, are made on the chip by the first hand, in the order of sums that down's weights already have.
- **Fast memory**: 8,222,720 of 8,388,608 bytes.
- **Library** `turnlinetwo`, PSC.ps1 91546F4B: 768EA9B8, and DDD7B788 with `-Pause 255`. `deeplinetwo` is still 6D87E98F.

## What the hands' clock showed

`New-FeedLibrary.ps1 -Clock` timed each of the hands' steps by itself on the phone (OnePlus 11, January 2; four hands, the unit working): a tile to bytes 4.36 µs, SiLU 0.96, a piece's codes 13.1, adding five pieces 1.47. Over their packets, counted in QEMU, that is 2.9, 2.6, 2.7 and **6.9 ns a packet**. The adding step read its ten row factors as plain words out of fast memory, and such a word takes 47 ns there, whatever the unit does; through the cached stack a number comes back from the vector unit in 31 ns, through fast memory in 67. So the factors now stand in the output's record. The digests are the same.

- **Libraries**, PSC.ps1 91546F4B, all with `-Pause 255`, which is the default now: `deeplinetwo` F026EEAD, `turnlinetwo` 9CC1F662, `deepattnline` 93A21935, `deepattnlayer` 14E95E6B. On the phone, January 2, 11 calls each: `deeplinetwo` exact, **3.260 ms (3.249 to 3.282), 2.00 µs a bite**, against 3.551 for the form before (BD791A52) in the same run. Adding a tile's sums took 22,478 ticks a hand, before 29,112. `deepattnlayer` exact, see ../bonsai-attention/README.md. `turnlinetwo` wrong, see above.
- **A longer pause** of waiting threads, 255 cycles and not 8, was exact on the phone: 3.504 ms and not 3.604 for 128 rows, 2.15 µs a bite.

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
