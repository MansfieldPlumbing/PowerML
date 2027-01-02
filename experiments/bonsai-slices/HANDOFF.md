# Handoff: 256 rows a pass

State on 2 January 2027. The feed-forward half runs on the OnePlus 11, exact on layer 3: 5.919 ms, 3.63 µs a bite, 1.81 for 128 rows. `README.md` has the details.

## Done

- `Slices.Map.ps1`, `Slices.Count.ps1`, `Get-Slices.ps1`: maps and times for 64 to 512 rows, feed-forward and recurrent, by count.
- PSC: `StripKernels::Row` (a row of x out of strips), and `FeedSlices`, `FeedSlicesProgram` (the line for 256 rows).
- Here: `New-SlicesLibrary.ps1`, `New-SlicesFixture.ps1`, `Test-Slices.ps1`, `Slices.Expected.csv`, and `../ring-stream/New-SlicesfourLibrary.ps1` for `Invoke-RingStream.ps1 -Check`.

## Checked

- On the phone: layer 3, 256 rows, digests of x's codes, of down's last codes and of x2.
- In QEMU: layers 0, 3, 42 and 63, 256 rows, against exact arithmetic; copies that come late; copies that stop; the steps around the matrix unit.

## Not checked

- Other layers on the phone, and a longer run that warms it.
- The whole recurrent half at 256 rows: its time is a straight line through 64 and 128 rows.

## Next

1. The hands. They set the pace: finishing sums takes each of them 3.2 of the 5.9 ms, making tiles 1.6. A longer pause in the waiting threads gave the 128-row line 2.7 %.
2. The recurrent half in slices.
3. Passes of 64 and 128 rows stay for what is left of a prompt.
