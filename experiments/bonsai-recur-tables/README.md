# Bonsai 2.5 27B's recurrent layers in one call

48 of Bonsai 2.5 27B's 64 layers have a recurrence where the others have full attention. Before the recurrence can start, a layer needs four products of its normed rows: queries, keys and values (10,240 outputs, then a filter
over four rows of each channel and SiLU), a gate (6,144 outputs, then SiLU), and two small matrices of 48 outputs each for how fast the 48 tables fade and learn. Here they are one call for any of those layers and for 64 or 128 rows. **It is right in QEMU for layer 0, and on 2027-01-02 the recurrence and `out_proj` ran right on the OnePlus 11** ([results](../../docs/results/bonsai-phone-runs-20270102)). The attention half in one call, and the whole layer, are right in QEMU and haven't run on a phone.

The programs, the records and the files of a call are typed classes in PSC, `transfer/hexagon-kernels/bonsai` (`RecurLineProgram`, `OutLineProgram`, `RecurrentLayerProgram`, `RecurrentRecord`, `RecurrentFixture`), and PSC compiles them. What is here only calls them: [New-TablesLibrary.ps1](New-TablesLibrary.ps1) makes a library, [New-TablesFixture.ps1](New-TablesFixture.ps1) a call's files, [Test-Tables.ps1](Test-Tables.ps1) runs it in QEMU.

| Switch | Library | What one call does |
| --- | --- | --- |
| none | `tablesone`, `tablestwo` | the matrices before the recurrence |
| `-Recurrence` | `recurone`, `recurtwo` | and the recurrence |
| `-OutProj` | `outone`, `outtwo` | `out_proj` alone |
| `-Half` | `halfone`, `halftwo` | the whole attention half, x in and x1 out |
| `-Layer` | `layerone`, `layertwo` | the whole layer, x in and x2 out |

[HANDOFF.md](HANDOFF.md) says where it stands and what comes next.

The form is the feed-forward half's line ([../bonsai-feed](../bonsai-feed), "One line of work, with the scales inside the weights"): one thread has the matrix unit and only the matrix unit, one asks for copies, four hands take
whatever is ready, and nobody owns rows.

## The order of the tiles

A tile is 32 outputs by 5,120 inputs; there are 515 of them, 1.0 ms of the matrix unit for 128 rows at the line's measured 2.0 us a tile (an estimate for this call).

1. Fade and rate, 3 tiles of bytes. They aren't ternary in the file. Turned the way the rows are turned (signs, then a transform of 1,024), they can take the same 8-bit codes as the other matrices, and need no thread and no pass of their own.
2. Then 16 key heads, one after another: a head's queries and keys (8 tiles), its three value heads (12), their gates (12). The recurrence can take a head's three tables as soon as those 32 tiles are through. The norm over the
   answers in the published model is taken for each head of 128, so nothing has to wait for all 48.

## What lives how long

| Buffer | Bytes | Lives |
| --- | --- | --- |
| 2-bit weights, 4 pairs of tiles | 86,016 a pair | until a hand has made bytes of both |
| Tiles as bytes, 8 | 163,840 each | until the matrix unit is through with them |
| The matrix unit's sums, 32 places | 6,144 a place for each 64 rows | until a hand has finished them |
| The norm's codes | 327,680 for each 64 rows | until the last tile |
| Finished rows, 4 blocks | 262,144 a block for each 64 rows | until a hand has used the block |
| The filter's last three rows | 122,880 | from call to call |
| x | 1,310,720 for each 64 rows | the whole call |

4,888,832 bytes of fast memory for 64 rows, 7,796,992 for 128. The blocks are where the recurrence will take its rows; for now a hand only makes a digest of them, or writes them out.

## Finishing

`TapKernels` (PSC) takes the matrix unit's three planes of a tile and gives finished rows: the sums, the output's own factor, the row's, the four-row filter and SiLU, all in one pass down the rows. 13.1 packets for a row of 32
outputs with the filter and SiLU, 9.3 with SiLU alone, 4.2 with neither.

## Checks

[Test-Tables.ps1](Test-Tables.ps1) runs the program in QEMU; the matrix unit, the copies and the threads are stand-ins there. Limit, set before the first run: 1 % relative RMS for each kind of rows. Against exact arithmetic,
layer 0, the first 64 and 128 rows of the reference's text:

| Rows | Queries | Keys | Values | Gate | Fade | Rate |
| --- | --- | --- | --- | --- | --- | --- |
| 64 | 0.144 % | 0.209 % | 0.101 % | 0.430 % | 0.389 % | 0.355 % |
| 128 | 0.139 % | 0.196 % | 0.099 % | 0.396 % | 0.357 % | 0.345 % |

Two calls of 64 rows, the second with the first one's three last rows, give the same bytes as one call of 128. Copies that come late change nothing, and when they stop, every thread leaves and the call says so.

The recurrence and what stands behind it, layer 0, relative RMS against exact arithmetic over all rows:

| One call | Rows | Heads | The 48 tables | x1 | x2 |
| --- | --- | --- | --- | --- | --- |
| the attention half | 64 | 0.243 % | 0.319 % | 0.487 % | |
| the next 64 rows, on what that call left | 64 | 0.246 % | 0.318 % | 0.461 % | |
| the attention half | 128 | 0.245 % | 0.318 % | 0.474 % | |
| the whole layer | 64 | 0.243 % | 0.319 % | 0.487 % | 0.392 % |
| the whole layer | 128 | 0.245 % | 0.318 % | 0.474 % | 0.384 % |

For layers 1, 14, 30, 45 and 62 only the record was made: every coefficient fits. Their rows haven't been compared with anything, because the reference holds layers 0 and 3.

## Behind the recurrence: out_proj

`OutLineProgram` is the last ternary matrix of the attention half, 6,144 inputs by 5,120 outputs, in the same form. The heads' numbers come in with the
inputs' signs already in them, 1,024 columns of all rows after another, as the recurrence makes them. Each 1,024 go through the transform in 16 bits and get a step for each row, the matrix unit gives their sums in 16 bits, and hands add them
to x, as the feed-forward's line does for its last matrix ([bonsai-feed](../bonsai-feed/README.md)). A tile of 32 outputs is two jobs: first all 160 tiles with the first 3,072 inputs, which are there after eight of the sixteen key heads, then the
rest. So half of it can run beside the recurrence. 320 jobs, 4,575,232 bytes of fast memory for 64 rows and 7,958,528 for 128, of which 1,572,864 for each 64 rows are the inputs.

On the reference's exact inputs, layer 0, what it adds to x is 0.473 % from exact arithmetic for 64 rows and 0.464 % for 128; the limit was 1 %. Copies that come late change nothing.

## Run it

```powershell
./experiments/ring-stream/Use-BuiltFaculties.ps1 -Psc ../PSC/PSC.ps1     # once for a PSC.ps1
./experiments/bonsai-recur-tables/Test-Tables.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Half -Next
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 2 -Layer
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer-layer0-2
```

With `-Timed` the fixture asks for no digests. `-Ahead` says how many tiles of bytes the hands keep ready, 4 without it. The digests of the tables are in [Tables.Expected.csv](Tables.Expected.csv), those of `out_proj` in [Out.Expected.csv](Out.Expected.csv).
For the others the phone's host prints `off_by`, and for a half or a layer `stages`: at how many ticks of 19.2 MHz since the beginning each stage ended. `wrong` counts the bytes that differ from exact arithmetic there, and means nothing.
