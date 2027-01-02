# Column first: gate and up in strips of columns of the weight tables

Scott asked for this order to be tested. The matrix unit takes 1,024 columns of `gate_proj` and `up_proj` over all 1,024 outputs of a piece, then the next 1,024, with a running sum for every output. Today's order takes all
5,120 columns for 32 outputs at a time. It is [../bonsai-feed](../bonsai-feed)'s feed-forward half with that one change: the same weights, inputs, kernels of the matrix unit, SiLU, `down_proj` and **the same bytes out**.

**Not run on a phone yet.**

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

PSC: branch `claude/project-thread-o4g7im`. Libraries built here: colone `4071BF8040FE6665E0A69703EB39C52CC710F34B06CBAFC261380E9A56519A62`, coltwo `4D0CA98E969BB638B1E194389631A319A8BD1F2E0BFED5D16211ADD1897044E0`.

```powershell
foreach ($g in 1, 2) { foreach ($t in $false, $true) {
    ./experiments/bonsai-column-first/New-ColumnFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups $g -Timed:$t } }
# then Invoke-RingStream.ps1 -Check on build/bonsai-column-first/layer3-1, layer3-2, layer3-1-timed, layer3-2-timed
```

Right is `rc=0 done=1 wrong=0` on every call. Hold the timed runs against today's order at this commit (libraries feedone `108D4C90`, feedtwo `C76BE094`): 3.6 ms for 64 rows, 6.15 for 128, measured 2027-01-01.
Report the words from record byte 1,024 as before, in ms, and the matrix unit's busy share (multiplying over the call).
