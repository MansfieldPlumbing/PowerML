# Bonsai's full attention layers by the chip's kernels

First layer 3 step by step, then the whole layer in one call, then the same program for all 16 ("All 16 layers", at the end of the results).

Layer 3, from what comes in to what goes out, for two blocks of 64 rows in a row: both norms, 24 query heads over 4 kept heads of keys and values, the gate, and the feed forward.
The kernels are PSC's (`transfer/hexagon-kernels/Heads.ps1` and `Folds.ps1`). The check runs them in QEMU and holds them against [the layer reference](../bonsai-layer-reference/README.md).

**These single steps ran in QEMU only**, which counts packets and has no matrix unit, no fast memory and no DMA. The one-call program behind them has run on a phone in its earlier form: "On the phone".

## Run it

```powershell
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
./experiments/bonsai-attention/Test-Attention.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
```

The second command takes about half a minute, and a few minutes more the first time, while PSC builds its parts. `-Pass Given -AttentionOnly` takes seconds.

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

## Nothing runs as a script, 2027-01-02

PSC compiles the programs, the makers of fixtures, the QEMU runner and the exact arithmetic (PSC's `transfer/hexagon-kernels/bonsai`); the scripts here only call them. After the faculties (`../ring-stream/Use-BuiltFaculties.ps1`, once for a PSC.ps1) the first library takes a minute and the first test two
on a 4-core Linux machine, then a library 0.3 s and a fixture 1 to 3 s. The bytes are the scripts': the library `attncall` 51D18268 with PSC.ps1 A41FF567, `attnline` 64CF90BA, ten fixtures, and every committed digest that was run again (eight calls of layer 3).

Still scripts, for `../bonsai-column-first`, `../bonsai-ends`, `../bonsai-weight-pack` and `Test-Attention.ps1`, which stand on them: `AttentionCall.Program.ps1`, `.Steps.ps1`, `.Emulator.ps1` and `.Layer.ps1`. They go when those are compiled. The comparison with the separate kernels' bytes (`-Keep`) went with
the scripts; the digests that it confirmed are the committed ones.

## The half as a line, 2027-01-02

`AttentionLine.Program.ps1`, in PSC's `transfer/hexagon-kernels/bonsai`, is the attention half, `x` to `x1`, for 128 rows in one call, in the form of the feed-forward half's line (../bonsai-feed/README.md): hands turn 2-bit weights into bytes with their scales inside, the matrix unit adds up
whole rows of inputs, or 1,024 for the last matrix, and its sums come in 16 bits. Queries, keys, values and gates are made from those without going through 32 bits. A block is one chunk of the kept keys and values, so it starts at a multiple of 128.

**It is exact on the OnePlus 11, layer 3, January 2, 2027.** Library `64CF90BA`, 128 rows a call, 11 calls each, every digest the one from QEMU (the session that holds the phone; its raw logs are not in the repository yet). A bite is 32 output rows by 5,120 inputs for all 128 tokens; the half has 640 of them without the kept keys.

| Positions before | With digests | Timed, median | A bite |
| --- | --- | --- | --- |
| 0 | 2.352 ms | 2.199 ms | 3.44 µs |
| 1,024 | 4.703 ms | 4.534 ms | 7.08 µs |
| 1,920 | 6.652 ms | 6.507 ms | 10.17 µs |

So 1,024 earlier positions cost 2.3 ms more. By count that is the softmax and the reads of 24 heads: 2.9 million packets for four hands, about 3.2 ns each. The unit waits for a free place most of that time (1.7 ms at 1,024 positions), so here too the hands set the pace.

In QEMU, layer 3, three calls in a row on what the program itself left, against exact arithmetic; limits as above, set before:

| Positions before | `x1`, relative RMS | worst number over its row's largest | what the half adds |
| --- | --- | --- | --- |
| 0 and 64 | 0.146 %, 0.140 % | 0.15 %, 0.17 % | 0.41 %, 0.41 % |
| 128 and 192 | 0.126 %, 0.137 % | 0.16 %, 0.20 % | 0.36 %, 0.40 % |
| 256 and 320 | 0.123 %, 0.136 % | 0.16 %, 0.22 % | 0.35 %, 0.40 % |

The same with keys and values from the reference before it, as a phone run has them (`-Case linephone`), and each held against the exact layer on those:

| Positions before | `x1`, relative RMS | worst number over its row's largest | what the half adds |
| --- | --- | --- | --- |
| 256 and 320 | 0.104 %, 0.113 % | 0.17 %, 0.16 % | 0.30 %, 0.33 % |
| 1,024 and 1,088 | 0.098 %, 0.106 % | 0.18 %, 0.19 % | 0.28 %, 0.31 % |
| 1,920 and 1,984 | 0.096 %, 0.105 % | 0.15 %, 0.23 % | 0.27 %, 0.31 % |

The older program has 0.12 % there. What part of the scales' 8 bits that is, and what of the 16-bit sums, hasn't been taken apart. Packets of a head's numbers, by count: 34 instead of 98 for a query or key, 54 instead of 112 for a gate.

What a head does for each 128 older positions grows with the prompt: 119 packets a row instead of 318, by count. The softmax takes 16 rows at once (32 instead of 176, or 43 in a block's own chunk, where a row sees only what came before it), and what the shares read goes straight into the reads so far (54 instead of 108). Joining the scores and turning shares into bytes, 33, are as before.

The other fifteen layers pass in the same three calls: `x1` is 0.11 to 0.34 % off exact, and what the half adds 0.8 to 1.8 %. They ran with `-Deep`. With `-Deep` the unit takes two tiles a pass (../bonsai-feed/README.md), with the same digests for layer 3.

```powershell
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Case line, linephone, linelate, linestall
```

## The whole layer as two lines in one call, 2027-01-02

`New-AttentionCallLibrary.ps1 -Line -Whole -Deep` puts the feed-forward half's line behind the attention half's in one call, `x` to `x2` for 128 rows (PSC's `AttentionLayer.Program.ps1`). `x1` stays in fast memory between the two: the second half's map goes around it, so nothing is copied out and in, and no cache has to be cleaned.

**On a phone, layer 3:** every byte of x2, the cache and the digests right in 44 of 44 calls. 5.734 ms with nothing before, 8.048 ms with 1,024 positions before (2.11 and 4.42 ms of them the attention half). That build paused 8 cycles between looks. Today's (14E95E6B: 255 cycles, and the adding step's factors in cached memory) is exact in 44 of 44 calls too: **5.084 ms** (5.075 to 5.104) with nothing before and **7.226 ms** (7.207 to 7.247) with 1,024 before, timed without digests. In QEMU, layer 3, keys and values before it from the reference, `x2` against exact arithmetic:

| Positions before | `x2`, relative RMS | worst number over its row's largest | what the layer adds |
| --- | --- | --- | --- |
| 0 and 64 | 0.184 %, 0.164 % | 0.14 %, 0.13 % | 0.49 %, 0.46 % |
| 1,024 and 1,088 | 0.141 %, 0.130 % | 0.16 %, 0.17 % | 0.38 %, 0.36 % |

`Test-AttentionCall.ps1 -Case layer, layerphone -Deep` runs it, about a minute a call.

With `-Turn` in place of `-Deep` the matrix unit does the feed-forward half's transform too (../bonsai-feed/README.md, `-Turn`; digests in AttentionTurn.Expected.csv): 0.190 and 0.167 % in place of 0.184 and 0.164 with nothing before, 0.148 and 0.134 in place of 0.141 and 0.130 with 1,024 before. The feed-forward half with `-Turn` was wrong on the phone, so this form wasn't run there.

## The layer in one call, 2027-01-01

`AttentionCall.Program.ps1` ties all of it together: `x` goes in, `x2` comes out, 64 rows, one call, with the cache of earlier keys and values read and written on the way. `-Half` stops at `x1`.
It works in QEMU, and its form at 4848ac1c, layer 3 alone, on a phone: "On the phone", below.

```powershell
./experiments/bonsai-attention/Test-Attention.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Pass Run -AttentionOnly
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Case half, whole, phone
```

| Whole run | `x1` or `x2` from exact arithmetic (limits 3 %, 10 %) | And |
| --- | --- | --- |
| to `x1`, block 0, then block 1 on its cache | 0.12 %, 0.15 %; 0.12 %, 0.12 % | `x1` and the cache are the separate kernels' bytes |
| to `x2`, the same | 0.15 %, 0.13 %; 0.13 %, 0.12 % | the cache too |
| to `x2` after 320 earlier positions | 0.13 %, 0.12 % | two older chunks of 128 streamed for every kept head |
| the copies stop after 100 | every thread leaves, `done` says 2 | |
| the copying thread pauses after every 16th copy | `x1`, digests and cache are the same bytes | |

One flipped bit in one weight changes the digests of the step that uses it and of those behind it, and none before. Fast memory is full of noise before each run.

## All 16 layers, 2027-01-01

**One program, one library, every full attention layer (3, 7, ... 63).** What belongs to a layer is in what the call is given, and the call looks its layer up by number. QEMU only; layer 3's earlier form (4848ac1c) has run on the phone, this one hasn't.

```powershell
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values -Layers (0..15).ForEach({ 4 * $_ + 3 })
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Case chain -Layer (0..15).ForEach({ 4 * $_ + 3 })
```

The reference takes about a quarter of an hour, a layer's chain three to five minutes.

`chain` is five blocks of 64 rows in a row. Each gets nothing of the earlier ones but the keys and values that the program itself kept, so 320 positions over three chunks of 128; the cache starts as noise. Each answer is held
against the exact layer in double precision with exact keys and values. The first two blocks are the reference's text; the three behind them take its two inputs again, at their own positions.

**Checked so far:** layers 11, 51, 55, 59 and 63 by this chain, and layer 3 on the reference's two blocks (its halves too). The other ten have not been run through the whole program; that waits for the faster form, which has to give the same bytes.

| Layer | `x2`, relative RMS | worst number | kept keys | kept values |
| --- | --- | --- | --- | --- |
| 11 | 0.185 % | 0.093 % | 0.995 % | 1.209 % |
| 51 | 0.454 % | 0.732 % | 0.467 % | 0.687 % |
| 55 | 0.314 % | 0.767 % | 0.450 % | 0.691 % |
| 59 | 0.377 % | 0.890 % | 0.473 % | 0.587 % |
| 63 | 0.372 % | 0.918 % | 0.536 % | 0.338 % |

Largest of the five blocks. Limits as before: 3 % relative RMS, no number off by more than 10 % of its row's largest. "8-bit inputs" is what the coded reference alone costs in blocks 0 and 1.

### What the call is told

Behind `x`, 4 bytes each: how many positions came before, whether digests are wanted, the layer's number, where its kept keys and values are (pages of 4,096 bytes from the arena's first byte), and how many chunks of 128
positions each kept head has room for. The arena is [the weight pack's](https://github.com/MansfieldPlumbing/PowerML/pull/80): its first 4,096 bytes list the layers in it. `AttentionCall.Layer.ps1` makes a layer's record, and its
small tables alone for the pack. A number that isn't there, or that is another kind of layer, isn't run: `done` says 3.

Rows a call (64), the four hands and the 8 MiB of fast memory are not parameters yet. All 16 layers have the same shapes.

### The later layers' values

Layer 3 kept its values as whole numbers of 2^-12, which end at 8. Later layers keep larger ones, so how many of the 16 bits stand behind the point is a number of each layer now. A larger value than fits is kept as the largest that does.

| Layers | Bits behind the point | Ends at | Largest value seen |
| --- | --- | --- | --- |
| 3 | 10 | 32 | 10 |
| 7 to 23 | 9 | 64 | 15 |
| 27 to 51 | 8 | 128 | 52 |
| 55 | 7 | 256 | 46 |
| 59, 63 | 6 | 512 | 85 |

Seen over four texts of 512 tokens from this repository (`Measure-KeptNumbers.ps1`), in all 16 layers. It is what these texts gave, not a bound.

- **Keys, queries and scores need no such number.** A key is at most 16 times the largest gain, 51.8 in any layer, and 64 fits; a score at most 1,978, and 2,048 fits. `New-AttentionSmall` stops if a layer breaks that.
- **Rows between the layers are whole numbers of 2^-20 and end at 2,048.** On the same texts the largest number in a row is 260 or less up to layer 50, 713 at most in layers 51 to 62, and 1,392 after layer 63, which only the model's last norm reads. There is no check for a larger one yet.

### How it goes

- **Roles, from the Kokoro generator.** The first thread owns the matrix unit and the copies. Four others own 16 rows each from the first step to the last. Each says how far it is in a word of its own. A wait that lasts too long ends the call for all.
- **Weights once, in the order of use.** Two jobs of one or five tiles are one copy, their 2-bit weights and their tables for `FoldPlanes`. Four places in fast memory, so up to three copies are on their way while one is multiplied.
- **Nothing large goes back to memory.** The matrix unit's planes have four places; queries are made and used six heads at a time; the feed forward goes in 17 pieces of 1,024 columns, and each piece's product is added straight into `x`.
- **Whoever can go on does.** A thread that attends folds any tile that is ready between two queries, and `down_proj`'s tiles of a piece come after the next piece's `gate` and `up`, so the matrix unit has work while the codes are made. Where it still has to wait for all threads: the first norm's codes, the heads' codes, the second norm's.
- **The cache** is 128 KB for each kept head and 128 positions, in the matrix unit's own order (step 4). Older chunks come in through two places; the newest is built in fast memory, and only the 64 new positions go back.
- The feed forward differs from `Test-Attention.ps1`'s: a code step for each row and piece, not each row, and one power of two for a whole matrix. It is a little closer to the exact answer.

| Read or written in a call | Bytes |
| --- | --- |
| 2-bit weights | 93,061,120 |
| steps of 128 inputs each, as `FoldPlanes` takes them, and seeds | 6,381,568 (5,816,320 as the checkpoint has them) |
| `x` in, `x2` out | 1,310,720 each |
| small tables, the tiles' table, angles | 311,296 |
| cache | 262,144 written; 524,288 read for every 128 earlier positions, 262,144 for a half chunk |

Fast memory: 8,349,696 of 8,388,608 bytes.

### Faster, step 1: no scalar reads or writes of fast memory

**On the phone: 12.4 ms for 64 rows, from 16.9; 15.1 with 320 earlier positions, from 27.6.** The guess it rests on, from the earlier form's ticks: 320 earlier positions cost 10.7 ms more, which is about 12 cycles a packet in `Look`, and `Look` took its query and its shares by some 320 scalar loads from fast memory for each query and chunk. The feed-forward
half lost 4 of its 5 ms a thread in the same way. So now:

- All that a hand reads or writes by scalars (records, what 1 is worth in each row, the layer's few numbers) stands in cached memory behind the stacks. Fast memory holds what vectors, the matrix unit and the DMA use.
- `Look` takes the query over to its record by vectors first, and its loads run two packets ahead round the loop: 1,446 packets for a query and 128 positions, before 1,677.
- New keys go to the cache by `KeepKeys`, 32 positions at once by vectors, a head a hand, in place of 16,384 scalar loads and stores a hand.

The five cases of layer 3 give the same 1,104 digests as before, and `x2` with them.

### Faster, step 2: what is paid once a tile is paid less often

**On the phone: 8.2 ms for 64 rows, from 12.4; 10.8 with 320 earlier positions; the feed-forward half by itself 5.2.** The matrix unit needs about 16 ns for a set of 128 inputs and about 20 for its two readouts (the phone's figures). The rest of a tile's 0.3 to 0.5 microseconds doesn't grow with the tile: a look at a descriptor in mapped memory, a `syncht`, a wait for the last plane, a line of the tiles' table. `down_proj` has 2,720 tiles of 8 sets, so it paid most.

- **Jobs.** Five of `down_proj`'s tiles are one job: one place, one publication, one call of the fold (`FoldTiles` in PSC). Every other tile is a job of its own.
- **Batches.** Weights come two jobs at a time, one descriptor a batch: first all 2-bit weights, then each tile's steps and seed. 1,100 descriptors or so for a layer, before 4,416. Each byte is still read once. The first thread looks at the newest batch on its way first, so one look can answer for all before it.
- **Passes.** A pass is a matrix, or a piece of one: 32 bytes say how many jobs it has and how large they are, and running pointers do the rest. The table of 4,416 tiles is gone.
- **Planes in turns.** Sets read their two planes low, high, then high, low, so a column table is loaded once a set and not twice. That saves about 3 % of the feed-forward half on the phone; that form built it without.
- **The feed-forward half by itself**, `x1` in, `x2` out, for the half that all 64 layers have: `-Feed` of the fixture and the library, `-Case feed` of the test. Only the full attention layers' matrices so far.

Same answer: all 1,408 digests of layers 3 and 63 are the earlier form's. The feed-forward half alone, layer 3, from exact arithmetic: 0.087 % and 0.061 % relative RMS, worst number 0.028 % and 0.009 %.

In the arena a layer's weights now stand in these batches (`New-AttentionRecord`), which whoever packs weights has to follow.

### Faster, step 3: down's sums go straight into `x`

**QEMU only, no time yet.** `down_proj`'s sums went to a buffer of 1.3 MB, and a whole piece was added to `x` later by a step that first looked for each row's largest number. Now `FoldInto` adds them while they are still in registers: 160 packets for a hand's share of a tile, before 122 for the fold and about 175 for what came behind it. A hand's feed forward is some 1.3 million packets, before 1.8 (counted from the routines' loops).

What a row's numbers are worth has to be below 2 in parts of 2^-20 for a 1 in the sums; the largest seen is 0.43, in layer 63. `x2` is as close to exact arithmetic as before, to the last digit printed above, but not the same bytes, so the digests are new. Those of the buffer are gone, and each piece's now are of `x` with the piece added.

The feed-forward half no longer needs the buffer, so a second group of 64 rows would fit: 3.35 MB a group and 0.6 for all.

### Faster, step 4: the matrix unit makes the scores and the reads

**On the phone, with step 3: 6.7 ms for 64 rows, from 8.2; 7.3 with 320 earlier positions, from 10.8; the feed-forward half by itself 4.4, from 5.2.** 320 earlier positions cost 0.6 ms, before 2.6. Queries times keys and shares times values are matrix products too, only with both sides made during the call. They cost a hand 1,446 packets for a query and 128 positions; now it is about 360, and the unit's part is some 1.5 microseconds for a head, 64 rows and 128 positions (an estimate from the Kokoro generator's phone times).

- PSC's `PairKernels` split each int16 into two bytes, multiply on the unit, and join the sums' bytes to the same int32. So nothing is rounded anew: the digests of what the heads read and gate, of `x1`, of every step of the feed forward and of `x2` are step 3's, in layers 3 and 63.
- **The cache has another form.** Keys and values stand as the unit's weights: signed low bytes, and 16,384 bytes behind them the high ones. A chunk is still 131,072 bytes a head, and 64 new positions two pieces of 32,768. A number above 32,639 is kept as that.
- The first thread does a head's scores or reads between two tiles, and whenever it would wait. There are two places, so the unit can be one head ahead. A hand's four steps for a head: shares from scores, to bytes, reads from sums, added up.
- Queries go to the unit's bytes at once; their int16 and the feed forward's place for codes share memory with the heads' places.

### What stands in, and so is unproven

- **The matrix unit.** A vector routine makes the same sums from the same weights, codes and places. The phone's pass is `../ring-stream/New-DownloopLibrary.ps1`'s, instruction for instruction, for 8, 40 and 48 sets.
- **The DMA.** A thread of its own walks the same descriptors in the same order. The chip's start, link and poll steps and the cache steps around them have not run here. A copy from fast memory back to the mapped buffer is new to this work.
- **Fast memory, QuRT's threads, the vector lock, and the wrapper** around the job.
- **When the chip's DMA reads a descriptor's link.** In QEMU the copying thread reads it after it has said that the copy is done. With as many descriptors as places, a descriptor could be filled in again in between, and the call then waited for ever (found by the track that builds the model's ends). There are twice as many now, 16 for the 8 tiles and 4 for the 2 older chunks, so one is only used again once the copy behind it is done too. Whether the chip needs that isn't known.
- LLVM 18 was asked once about the library: it decodes every word but the matrix unit's 13, and accepts all 5,110 packets (registers, slots, pipes). The 13 are all in the down loop's library, which has run on the phone.

### Faster, step 5: the matrix unit doesn't wait for its own last store

**QEMU only, no time yet.** Three changes that don't touch a number; all 1,528 digests of layer 3 stay as they were.

- A job's end is told while the next job runs, after its first eight sets. Before, the thread read a job's last planes back first and the unit stood still, 1,632 times in the feed-forward half. Before the thread waits for anything, it tells at once.
- A set's second store doesn't keep the sums, so there is no clear. The probe of that form is exact on the OnePlus (`../ring-stream/New-ReadoutLibrary.ps1`, form 5).
- A row's norm, transform and codes are one kernel, PSC's `RowThrough`: 31 to 35 % fewer packets.

### On the phone

**The form at 4848ac1c, layer 3 alone, is exact on the OnePlus 11** (2027-01-01, run by the session that holds the phone): all five cases and the timed one, 22 of 22 calls each. Without digests a whole layer takes about 16.9 ms for 64 rows; with 320 earlier positions about 27.6 ms.
The first thread's ticks (19.2 MHz) in a timed call, in ms: weights 1.9, a free place 4.1, codes 3.3, multiplying 5.0, and about 2.5 outside all of these. With 320 earlier positions the free place and the codes take 9.4 and 8.6 and the rest stays.

**Step 1's form (575563b9), the program for all 16 layers, is exact there with layer 3 and 320 earlier positions**, no wrong digest of 40,960 in any call. Ticks of the first thread in timed calls, in the order below:

| Earlier positions | Call | first copies | weights | a free place | codes | multiplying | the end |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | 238,000 (12.4 ms) | 859 | 35,978 | 25,259 | 21,663 | 101,789 | 2,277 |
| 320 | 289,500 (15.1 ms) | 389 | 36,022 | 50,356 | 47,886 | 101,590 | 2,354 |

**Step 2's form (8d641a63) is exact there too**, whole and the feed-forward half alone. Its words time only real waits, so they don't compare with the row above one by one:

| Case | Call | first copies | weights | a free place | codes | multiplying | the end |
| --- | --- | --- | --- | --- | --- | --- | --- |
| feed-forward half | 100,000 (5.2 ms) | 575 | 13,724 | 23,230 | 3,516 | 46,799 | 2,186 |
| whole, 0 earlier | 158,000 (8.2 ms) | 857 | 19,008 | 36,013 | 23,015 | 64,325 | 2,170 |
| whole, 320 earlier | 207,500 (10.8 ms) | 566 | 19,270 | 60,068 | 46,429 | 64,577 | 2,273 |

**Steps 3 and 4 (f1291e0c, with PSC at efc059b9) are exact there**, six cases, every call: the attention half for two blocks, the whole layer with 320 earlier positions, and the three timed ones. The last column is the matrix unit's scores and reads.

| Case | Call | first copies | weights | a free place | codes | multiplying | the end | scores, reads |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| feed-forward half | 84,400 (4.4 ms) | 604 | 13,639 | 8,697 | 3,823 | 46,771 | 1,165 | |
| whole, 0 earlier | 128,800 (6.7 ms) | 613 | 15,820 | 12,985 | 13,095 | 64,385 | 1,290 | 1,184 |
| whole, 320 earlier | 139,800 (7.3 ms) | 471 | 15,812 | 11,929 | 12,994 | 64,794 | 1,154 | 3,256 |

Libraries: `attncall` DADE3B4E…F97, `attnfeed` 69F76FC7…4A2. The hashes in the table below are the first form's.

Needs PSC with `KeepKeys` in `transfer/hexagon-kernels/Heads.ps1`. Smallest first:

```powershell
./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights <weights folder> -Values <values folder> -Psc <PSC.ps1> -Block 0 -Half
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc <PSC.ps1> -Check build/bonsai-attention/call-half-0
```

Then `-Block 0 -Feed` (`call-feed-0`), `-Block 1 -Half` (`call-half-1`), `-Block 0` (`call-whole-0`), `-Block 1` (`call-whole-1`), and `-Block 0 -Past 320` (`call-whole-0-320`). `-Timed` with any of them writes `...-timed`: no digests, so `call=` is the layer's own ticks. That one is held against zeros and says nothing about the answer.

| Folder | SHA-256 of `check-in.bin` | of `check-tables.bin` | of `check-expected.bin` |
| --- | --- | --- | --- |
| `call-half-0` | E4ABF308…CBDE455 | 5F071C6B…D944B | 830F0DCC…3390 |
| `call-half-1` | BF3161AD…62101 | 1DB40E05…0570 | 95A89B13…B093 |
| `call-whole-0` | E4ABF308…CBDE455 | E795758E…CC4C9 | B050F2BD…A2D2 |
| `call-whole-1` | BF3161AD…62101 | 36A3C2D5…2ACBA | BE210B3E…3BAF |
| `call-whole-0-320` | 6613C141…C59B4 | BB150A36…A91107 | 68922B20…1307 |

Every call passes with `rc=0 done=1 wrong=0 of=40960`, and the run ends with `finished=check`. That means each step of each thread gave QEMU's bytes: 128 bytes a step and thread, from byte 4,096 of the output (`AttentionCall.Expected.csv`).

| What it says | What it means |
| --- | --- |
| `half-0` right | matrix unit, weights by DMA, folds, heads and gate work together in one call |
| `half-1` right | the earlier half of a chunk comes back from the cache |
| `whole-0` right | the whole layer |
| `whole-0-320` right | older chunks are streamed |
| `done=2` | a thread waited too long; record word 176 says for what: the number of the `Wait` in the order in which New-AttentionCallSteps writes them |
| `rc` not 0 | the job faulted; nothing else can be read from it |
| `wrong` above 0 | byte / 512 of the first wrong one is the step, byte % 512 / 128 the thread |

Steps: 0 first norm's codes, 1 keys, 2 values, 3 what goes back to the cache, 4 to 19 four a group of heads (queries and gates, turned queries, reads, gated), 20 the heads' codes, 21 back to the model's width, 22 `x1`, 23 second norm's codes, 24 to 74 three a piece (gate and up, codes, and `x` with the piece before added), 75 `x2`. All rows of `x1` or `x2` stand from byte 45,056.
Wrong everywhere from step 1 on, with step 0 right, points at the matrix pass or the copies; wrong from 5 on with 4 right, at the heads. The cache that is written back is not read again in a call, so these runs don't prove that copy.

The first thread's ticks are in the record from byte 1,024: until the first tile can start, waiting for weights, for a free place, for codes, multiplying, and after the last tile. Multiplying over the call is the matrix unit's share.

## Layers one behind the other

`New-AttentionCallSteps -Runner` is the same program for one to eight full attention layers in one call: `x` goes into the first and the last one's `x2` comes out. QEMU only, and no phone library has it yet.
The counts of jobs, batches of weights and matrix results run on across an edge; each layer has its own base for jobs and stages. Before a layer's last pass is multiplied, the first thread sends the next layer's small tables, and its
cache where the block is the second half of its chunk. After that pass it waits for them and says so in a word, and only then do the hands go on. Without `-Runner` the steps and the three phone libraries are the same bytes as before.

Beside what a plain call is told, from byte 1,310,752 of the input: how many layers, then each further one's number and its cache's page. With more than one layer at most 127 positions may come before, because older chunks aren't streamed.
All caches have the same room. Record word 180 names the first layer only, and the digests are the last layer's.

This form is a script only and isn't compiled, so no library may be built from it yet. Its test was `-Case run, late -Layer 3,7` of `Test-AttentionCall.ps1` as it stood at 3e135575; the compiled test doesn't have it.

Layers 3 and 7, and 3, 7 and 11, with 0 and 64 positions before: `x2` and every cache are the bytes of one plain call each. With 3 and 7, also while the copying thread pauses.

On a phone the next layer's small tables are written over this one's while the matrix unit still reads the column table from them for the last pass. Those bytes are the same in every layer, but that hasn't run there.

## Left for the phone

- The half as a line, 128 rows at a time: right in QEMU for all 16 layers. On a phone only layer 3 has run, and not with `-Deep`.
- Another layer than 3.
- Steps 3 and 4.

## Four pairs on their way, 2027-01-02

`-Pairs 4` on `New-AttentionCallLibrary.ps1` and `Test-AttentionCall.ps1` sets PSC's `AttentionLine.PairPlaces`: four pairs of a head's scores and reads are on their way at once instead of two, so the vector threads wait less for the matrix unit. It is meant for long prompts.
It takes 425,984 more bytes of fast memory in the layer (8,355,840 of 8,388,608). Without the switch the libraries are the same bytes as before (`deepattnlayer` `C4AE05CE` at the highest clock, `deepattnline` `93A21935`). With it, QEMU gives the committed digests for the line with 0, 256, 1,024 and 1,920 positions before
and for the layer with 0 and 1,024, and with the copies stopped every thread leaves. **It has not run on a phone**, so nothing is known about its time.
