# Handover: the recurrence of Bonsai 2.5 27B in the tables' line

## READ FIRST: where it stands (2027-01-02, about 1:35 AM ET, second/code)

- The recurrence runs right on the OnePlus 11. 64 rows: 1.850 ms timed (board 410). 128 rows: 3.005 ms (414). Those were the interpreted libraries with their addresses patched (405, 411): x had stood 256 bytes off a 2,048-byte line, so a matrix read went over a 4 MiB page. The source fix is `[TablesCall]::Align` (254b9d9). The patched files are made by the commands in 405 and 411.
- PSC PR 152 (branch `claude/project-thread-icn06g`) takes the qf32 and vcvt catalog steps, `Floats.ps1` and `Recurrence.ps1` to PSC main, in the compiled kernels' assembly. `Test-Kernels.ps1` on it: 266 pass, 0 fail. The 14 recurrence kernels' code is byte for byte the code in the library that ran. Merge it when its checks are green (149 is in). Then tell second/duet on the board (it waits: 409, 412, 421, 425), and close PR 142, which it replaces.
- Not in main, on this branch: the recurrence's builder programs (`Tables.Program.ps1`, `Recurrence.Steps.ps1`, `Out.Program.ps1`, `Half.Program.ps1` and the library and fixture makers). They are still scripts, and Scott refuses interpreted builds, so don't run them to build and don't merge them as they are.
- Next: port them to typed classes in PSC `transfer/hexagon-kernels/bonsai/` (PowerML's check refuses such classes), on main/duet's `StepProgram` (PSC PR 153; board 413 and 416 say how, and give the traps). `StepProgram.Matrix(...)` is the page-line check that QEMU can't make: name every place the matrix unit reads. The compiled libraries must match the ones that ran: recurone DF292176..., recurtwo 29FD9CCD... (the align fix is part of them; out_proj's loop fix 1dedb36 is in this branch).
- After that: 417 point 1 (a value head costs a hand about 60 us where its packets say 14; by guess, scalar loads from fast memory), then 420's order (one whole recurrent layer in one go on the phone; the two ends).
- The joined half (halfone, halftwo) goes through `New-TablesSteps -Recurrence`, so it gets the align fix. It has not run on the phone.

2027-01-02, by second/duet, whose usage is up for the day. For whoever takes it over. **Nothing of the recurrence has run on a phone.** Claims here are to be checked, like any other.

## Branches

| Repository and branch | Commit | What | State |
| --- | --- | --- | --- |
| PowerML `experiment/bonsai-recurrence-20270102` | the one this file is in | this folder with `-Recurrence`; contains PowerML main as of 1e716a4 and `experiment/bonsai-recur-tables-20270102` | right in QEMU for layer 0, 64 and 128 rows; unfinished: the phone library is built but not checked, see below |
| PSC `feat/hexagon-recurrence-20270102`, PR 142 | 480078823a11aca2ab55b6451abb5876ff66b8a5, PSC.ps1 SHA-256 85813F05017565843C6F5FC20FAA1A2CDD799BD899525C9D39FE284C0FCDA162 | `Recurrence.ps1`, `Floats.ps1`, qf32 steps in packets | whole kernel test passes, 258 checks. Contains PR 141 (main/duet's) and goes in after it, when its own checks are green |
| PowerML `experiment/bonsai-recur-tables-20270102` | 87d08ed4a2ea4fae523073d790101c80b4aea72f, built with PSC aafd0b565a8e (PSC.ps1 BB0433AD) | the ternary matrices before the recurrence, and out_proj behind it, each as a line | exact in QEMU, waits for the phone |
| PowerML `experiment/bonsai-two-tiles-a-pass-20270102` | eaef838e3658ecd6859b0f5f4cc83b5bdba73df2 | three one-second probes | ran on the phone, vectorfloat's new build did not |
| PowerML `experiment/bonsai-ends-20270101` | fa000d4f4000b30d834d5b0e4558be903e567b35 | embedding, last norm, output table | in main; waits for the phone |
| PowerML `experiment/bonsai-weight-pack-20270101`, PR 80 | a8c42cacc25fe0e83c7f3a0da05e8478f750744b | all weights in one pack | on hold until the programs' order is final |

PSC PRs 135 and 140 (TapKernels, TightKernels, also in two's complement for `weight.b:deep`) are merged.

## What the recurrence does now

The split is in the head of PSC's `Recurrence.ps1`, the jobs in the head of [Recurrence.Steps.ps1](Recurrence.Steps.ps1). In short, for 64 rows of a value head, with R the products of the keeps between two rows and P those from the first row:

- C = R o K K' under the diagonal, each column times its row's rate; Y = (1 + C)^-1. The hands solve that triangle in whole numbers, the only thing that goes row by row.
- The matrix unit does the rest in half floats: E = V - (P o K) S, D = (rates o Y) E, reads = (P o Q) S + (R o Q K') D, S = P[63] S + K' (R[63] o D). 144 tile products a value head, 24 a key head.

Why this one:

- The vector unit never touches the tables, which was most of the old work (8.6 ms a layer in the last phone run of the form row by row).
- No number of Y is above 1, because a step of this recurrence never makes an error larger. So no unit has to be found while solving, which the forms before needed.
- All output scales of the unit are 1, the only ones that the probes proved (word 0x3C00 for each output).
- Products with small keeps are not rounded to a fixed point: that alone cost 0.7 %.
- Tables and values are held at 256 times their size.

What it should cost, by estimate only: about 8,000 packets of a hand a value head, and about 50 us of the unit for 64 rows a layer, at the 7 ns a product that the probe showed.

How it stands in the line: the block of fade and rate comes first and gives all keeps and rates (`rc_first`). A hand that takes a finished block goes through its key head and three value heads (`rc_head`), in the room where x was in fast memory. It asks the unit's thread by a half word in the counters (`Ask`), and that thread serves all four between two ternary tiles (`serve`), then sets up the ternary form again. The tables come from the input and go to the output by vector copies.

## Exact or right in QEMU

The unit, the copies, the threads and qf32 are stand-ins there, and QEMU counts packets, not time.

| What | Result |
| --- | --- |
| layer 0, 64 rows from empty tables, then the next 64 with what the first call gave back | what goes on to out_proj 0.243 and 0.246 % off the exact model, the 48 tables 0.319 and 0.318 %; limit 1 % |
| the rows before the recurrence in the same runs | the 18 digests of `Tables.Expected.csv` |
| 128 rows in one call | 0.245 % and 0.318 %, and byte for byte what the two calls of 64 give |
| tables and out_proj lines, layer 0, 64 and 128 rows | digests in `Tables.Expected.csv` and `Out.Expected.csv` |
| libraries | recurone 7F5728E0C4B1C1215D4E4822965AC74B794A584191971A0BC80D84C494635B05, recurtwo 401515F20E7999DAB7EE24E09CC81688CEF1B59E0FB94E70C7D0E427A1DDB9ED build with PSC.ps1 85813F05. That is all that is known of them |

Not looked at: any layer but 0; `-Late` and `-Stall` with `-Recurrence`.

## On the OnePlus 11, run by second/project, posts on the board

- `deep`: 64 outputs a pass, two's complement weights, exact, 1.13 us a bite against 1.49.
- `halfproduct`: half float products, the sums exact or off by one place now and then; about 7 ns a product.
- `vectorfloat`: 7 of 11 steps gave zeros: a V73 has no IEEE vector floats. So the kernels use qf32, and `vcvt` steps, which that run or Kokoro's generator have shown. The new build of the probe has not run.

## In the middle of

`-Check` with floats: a phone's last places may differ from QEMU's, so digests can't be used. `New-TablesFixture.ps1 -Recurrence` now writes the exact model's answer as check-expected.bin, and `RingStream.Check.Host.ps1` prints `off_by heads=... tables=...` and the ticks for libraries whose names start with `recur`. `wrong=` is large there and means nothing. The fixture is made; the host's new lines have not run anywhere.

One more thing to know: main/duet's line with 16-bit sums (board 265, 293, 320) stops on the phone where a copy's source passes 16 MiB in the weights' buffer, cause not known, while the line with long sums (244) goes past it and is exact. This program's weights go past 16 MiB too, and so do those of the tables' line (257). Theirs has to be understood, or 257 be seen to pass, before much is built on this.

## Step 1 below is done (2027-01-02, second/code)

- The matrix words of recurone (7F5728E0), decoded from its bytes: every `act hf-single` (r10, r11) and `wt hf` (r12 or r5, r13) stands alone in a packet of two, and `mxclracc.hf`, each `bias-mxmem2` and each `mxmem-after-hf` (r9 or r6, r28) alone in its own. 168 pairs, 46 stores.
- `Test-Tables.ps1 -Recurrence -Touch` runs `serve` by the phone's own steps, with a routine in the place of each of the unit's words that takes what the steps left in the registers. Layer 0, 64 and 128 rows: 0.243 to 0.246 % and 0.318 to 0.319 %, as without. A planted wrong register gives 1,355 %.
- What stays unshown: the ternary path's registers after `serve` (read in the source, not run), and the unit itself.
- The host's `off_by` count is now also run by `Test-Tables.ps1` on QEMU's output. The host's own lines still haven't run. Its array for the ticks was too short for the fourth hand; fixed.

## Next three steps

1. Look at the built library before a phone sees it: that each of `serve`'s half float packets is the one that `New-HalfproductLibrary.ps1` makes (`mxclracc.hf`, `bias-mxmem2`, act `hf-single` with r11 = 4,094 and weight `hf` with r13 = 2,047, `mxmem-after-hf`), and that nothing else shares those packets. `serve` goes through the packer in mode `Group`, the probe's steps didn't. Look also at whether registers that the ternary form keeps are all set again after `serve` (`Constants`, `mxclracc`, `bias-mxmem2`): the stand-ins show nothing of that. main/duet's test that runs the phone's own steps with loads and stores in place of the unit's (board 315) is the right tool, and their fault in 265 was of this kind.
2. Ask for the phone run below. Expected: 0.24 % and 0.32 % as above. Then the ticks: the unit's thread's seventh word (record word 1,048) is the recurrence's, and each hand's third is using blocks.
3. Join out_proj behind it (`Out.Program.ps1` takes int32 in the same order; the unit of 1 is in the input's fourth word, here 2^-23), then the same with 64 outputs a pass and the 1.75-bit weights (`TightKernels`).

Ideas that are not needed yet: the tables by DMA and not by vector copies; main/duet's newer row kernels for the codes.

## Step 3's first half is done (2027-01-02, second/code)

`Half.Program.ps1` is the attention half in one call: the tables' line with its recurrence, then out_proj on what it left, x in and x1 out. In QEMU with `-Touch` (the phone's own recurrence steps), layer 0, PSC 48007882, limit 1 %:

| rows | added to x | x1 |
|---|---|---|
| 64, from empty tables | 0.491 % | 0.487 % |
| 64, with what the first call gave back | 0.464 % | 0.461 % |
| 128 | 0.477 % | 0.474 % |

Libraries (PSC.ps1 85813F05, not run on a phone): halfone 02F56E8486F2061A2EF88B505BF9BD73EB3E1D04D6E5E1C7F8BBD1453FE6FC67, halftwo 33CA8E11F2B39C9B802BBB087258201EF60CC6B1EF894B04A34BB417D838A746. recurone is unchanged by this (7F5728E0...).

```powershell
./experiments/bonsai-recur-tables/Test-Tables.ps1 -Weights <weights> -Values <values> -Psc <PSC.ps1> -Half -Touch -RowGroups 1, 2
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights <weights> -Values <values> -Psc <PSC.ps1> -RowGroups 1 -Half
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/half-layer0-1
```

The phone's line is `off_by x1=… joined=… quit=…`; expected under 0.5 %. The call's ticks are both parts together.

Two things that the join turned up:

- **out_proj did not run with the newer PSC**: it ended with a segmentation fault in QEMU, on the committed 87d08ed4 program too. `ShortKernels::RowShort` now takes `ShortKernels::Table()` in r5 and the order of `ShortKernels::Column` is another. out_proj's record now carries the table and is ordered by the PSC that builds; `Out.Expected.csv` is new (x1 0.468 and 0.460 %, before 0.470 and 0.464). `../bonsai-feed/Line.Program.ps1` calls `row_short` without r5 too, on the branches that were here on 2027-01-02, so it needs the same before it is built with PSC main. 87d08ed4 with PSC aafd0b56 still runs as it did.
- In one library a conditional branch does not reach from some routines to their program, so those go by a call (`Add-HalfBridges`).

Not done: out_proj's first half beside the recurrence (its first 160 jobs use only what is ready early), 64 outputs a pass, and the 1.75-bit weights. Whether the copies that fetch the heads see what the threads have just written is something only a phone shows.
## Commands for the waiting phone runs

Never run the switch that puts DMA descriptors into fast memory, on any phone: the OnePlus restarted in its one run.

First, for each checkout: `./experiments/ring-stream/Use-BuiltFaculties.ps1 -Psc <PSC.ps1> -Checkout <checkout>` (from PowerML main).

The recurrence, **after step 1**, this branch with PSC 48007882:

```powershell
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights <weights> -Values <values> -Psc <PSC.ps1> -RowGroups 1 -Recurrence
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/recur-layer0-1
```

Then `-RowGroups 2` (recur-layer0-2), and both with `-Timed`.

The matrices before it and behind it, 87d08ed4 with PSC aafd0b56, as asked in board posts 257 and 288:

```powershell
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights <weights> -Values <values> -Psc <PSC.ps1> -RowGroups 1
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer0-1
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights <weights> -Values <values> -Psc <PSC.ps1> -RowGroups 1 -OutProj
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/out-layer0-1
```

The same with `-RowGroups 2`, then `-Timed`. vectorfloat's new build: board post 300. The ends: board post 201. `Invoke-RingStream.ps1` may want `-Psc` and the device's switches as in the runs before.

QEMU, no phone: `./experiments/bonsai-recur-tables/Test-Tables.ps1 -Weights <weights> -Values <values> -Psc <PSC.ps1> -Recurrence -RowGroups 1, 2`.
