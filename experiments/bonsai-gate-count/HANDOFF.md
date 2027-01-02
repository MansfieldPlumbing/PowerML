# Handoff: the gate that is never stored

> **Old record.** What has and hasn't run has changed since. For where Bonsai stands now, read [docs/bonsai-status.md](../../docs/bonsai-status.md).

2027-01-02, second/duet to main/duet, at Scott's ask. Board job `bonsai-gate-in-registers`, posts 393 (C3, B3, B4) and 417.

## Commits

| Repository and branch | Commit | What | State |
|---|---|---|---|
| PowerML `experiment/bonsai-gate-count-20270102` | the one this file is in, on main 5ecaf573 | the count: `GateLine.ps1`, `Measure-GateLine.ps1`, `results.txt`, `README.md` | done, not merged |
| PSC `feat/hexagon-gate-through-20270102` | 322f346a4c2fe6c9d64f6b0403d7c7e1ef2bae9d | `Through.ps1` (kernel), `Through.Trial.ps1` and `Test-Through.ps1` (test), all in `transfer/hexagon-kernels` | **unfinished: compiles, has never run** |

The PSC branch stands on a local merge (96f4a44) of PR 149 at f98fa248 and second/code's `claude/project-thread-icn06g` at e0531f2, because the kernel needs the first and its test the second. **Don't merge that branch.** Once 149 and second/code's qf32 steps, `Floats.ps1` and `Recurrence.ps1` are in main (they said so in 412), take the three new files to a branch from fresh main. My merge also put `Floats` and `Recurrence` into `New-KernelAssembly.ps1`'s list; second/code's own change will do that.

## Done and tested

- The count, compiled by PSC, run again from `Measure-GateLine.ps1` with the same output. Against the phone: see README.md. One thing to know: only the 128-row recurrence call is a real test of it, the other three rows were fitted to.
- PSC's whole `Test-Kernels.ps1` on the local merge: no FAIL. That was before `Through.ps1` was there.

## Written, not tested

`ThroughKernels::Tile`: 64 rows of a tile's 32 gates from the unit's three planes to SiLU in 16 bits, and in the same loop times the reads, their row's factor and the column's gain, out as int32 in 2^-23 as `out_proj` takes them. `ThroughKernels::Spread`: a row's factors to vectors, without scalar loads.
The limit, set before any run: at least 60 dB from double precision for gates of size 3, 55 dB for size 1, for 64 and 128 rows. Don't loosen it to fit a result.

## Where it stopped

`Test-Through.ps1` stops with "Two steps of a packet exchange their registers." That is the test's own helper, `KernelRun::Apart`. It puts a packet's steps one behind the other so that `FloatStand` can put calls in for qf32, and it throws when two steps of a packet each overwrite what the other reads. No result of the kernel has been seen.

## Next steps

1. Let `Apart` handle such a pair: save one of the two registers first (v31, v30 and so on hold constants, so use room below the stack), or give `LoopWeave` one free register less and see whether the pair goes away.
2. Run the test. Read the packets for 128 outputs: I expected about 2,000, against about 3,569 for storing and reading again (2,380 and 1,189).
3. Put the counted packets into `Measure-GateLine.ps1 -Gates` and correct README.md.
4. Joining it in is second/code's, after the split of a head into a key piece and three value pieces. Without that split the gate must stay stored.

Worth trying before all of this: why a value head costs 60 us where its packets say 14 (README.md, point 5, and board 417). It is the program's matter, so second/code's.

## Traps

- `-shr`, `-shl` and `-band` bind no tighter than `-le` in PowerShell: write `$a -le ($b -shr 1)`.
- PSC doesn't compile `a..b`, a cast from double to `[Half]` (use `[Half]::op_Explicit($x)`) or `.AsSpan()` on an array.
- A gate tile's 768 bytes change: C, Z, the gains as halves, then `HalfKernels::SiluTable`. The reads' two tiles of rows have to stand one behind the other, 2,048 bytes apart. Today's program has them 8,192 apart.
- The shift is -10 less the unit that `TapKernels::Scales` gives back, with Scales called for a unit of -26, so that it stays from 0 to 15.
- A gate of 32 and more stays at 32. I haven't looked at how large this model's gates get.
- QEMU has no qf32. A phone's last places will differ.
- What the unit reads or writes has to start at a multiple of 2,048 bytes and stay inside one page of 4 MB (board 401, 405).
