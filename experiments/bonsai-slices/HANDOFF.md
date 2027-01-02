# Handoff: 256 rows a pass

State on 2 January 2027. The feed-forward half is written and right in the simulator. No phone run yet.

## Done

- `Slices.Map.ps1`, `Slices.Count.ps1`, `Get-Slices.ps1`: maps and times for 64 to 512 rows, feed-forward and recurrent. `README.md` has the results.
- PSC: `StripKernels::Row` (a row of x out of strips), and `FeedSlices`, `FeedSlicesProgram` (the line for 256 rows).
- Here: `New-SlicesLibrary.ps1`, `New-SlicesFixture.ps1`, `Test-Slices.ps1`, `Slices.Expected.csv`, and `../ring-stream/New-SlicesfourLibrary.ps1` for `Invoke-RingStream.ps1 -Check`.

## Checked

- In QEMU: layers 0, 3, 42 and 63, 256 rows, against exact arithmetic; copies that come late; copies that stop; the steps around the matrix unit.
- No two rooms of the map are in one place at one time, but for x before its norm, and the program waits for that.

## Guessed

- Every time at 256 rows, and that many copies of 64 KB run as fast as one large one.
- The whole recurrent half at 256 rows.

## Next

1. The phone: digests first, then the timed call, with 0 and with 6 tiles kept ahead. Library 3186417F with PSC.ps1 91546F4B.
2. Passes of 64 and 128 rows stay for what is left of a prompt.
3. The recurrent half in slices.
