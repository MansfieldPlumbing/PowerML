# The ternary matrices before a recurrence, as one line of work

48 of Bonsai 2.5 27B's 64 layers have a recurrence where the others have full attention. Before the recurrence can start, a layer needs four products of its normed rows: queries, keys and values (10,240 outputs, then a filter
over four rows of each channel and SiLU), a gate (6,144 outputs, then SiLU), and two small matrices of 48 outputs each for how fast the 48 tables fade and learn. Here they are one call for any of those layers and for 64, 128 or
192 rows. **It is right in QEMU for layer 0. It has not run on a phone.**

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
For layers 1, 14, 30, 45 and 62 only the record was made: every coefficient fits. Their rows haven't been compared with anything, because the reference holds layers 0 and 3.

## Run it

```powershell
./experiments/bonsai-recur-tables/Test-Tables.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 1, 2
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 2
./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer0-2
```

With `-Timed` the fixture asks for no digests. `-Ahead` says how many tiles of bytes the hands keep ready, 4 without it. The digests are in [Tables.Expected.csv](Tables.Expected.csv).
