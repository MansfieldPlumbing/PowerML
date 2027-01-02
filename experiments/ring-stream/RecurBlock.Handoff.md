# The recurrence's program: where it stands (2027-01-02)

> **Old record.** What has and hasn't run has changed since. For where Bonsai stands now, read [docs/bonsai-status.md](../../docs/bonsai-status.md).

**No chip program for it is written.** None of the schedule's three steps is started, so nothing of it has run in QEMU or on a phone.

## What exists

- The schedule: `RecurBlock.Schedule.md` on branch `experiment/bonsai-recur-block-20270101` (a603c2bc0), and the reference it follows, `RecurBlock.Arithmetic.ps1`.
- Comparison data for layers 0 to 3: the same branch at 89849dce (recipe and SHA-256).
- Two kernels, in PSC (branch `claude/project-thread-hbyg6y`, 31cb9ed, PR 131), `transfer/hexagon-kernels/Recur.ps1`: `RecurKernels::Solve` (13,602 packets for 64 rows of a head, 372 for 8) and `RecurKernels::Columns` (2,942 a table). Both exact in QEMU against their own integer rounding; Qualcomm's assembler takes their packets. Layouts are in the file.

## What comes next

1. Schedule step 1: one value head, one hand, no matrix thread (table to columns, `K S0`, coefficients and `look`, `Solve`), with digests held against the PC. Making the coefficients and `look` has no kernel yet.
2. All 48 heads, reads and tables.
3. Four hands and the matrix thread, then the norm and gate, then the time.

## From second/duet (board posts 206, 227), not checked by me

- The norm is over each head's own 128 numbers, so nothing has to wait for all 48 reads before it. Check against the reference.
- The recurrence's products in FP16 on the matrix unit, and `Solve` in blocks of 16 rows, would take much of the hands' work away (its count: 0.7 to 1.0 million packets for 64 rows instead of about 1.5 million).
- It takes `in_proj_a`, `in_proj_b`, and may take `qkv`, `z` and `out_proj` (branch `experiment/bonsai-recur-tables-20270102`). It asked which layout `y` should have for `A` and `v`; int32, 128 columns a row, rows 512 bytes apart is what `Solve` takes for `v`.
