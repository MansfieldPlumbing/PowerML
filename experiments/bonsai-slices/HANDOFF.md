# Handoff: 256 rows a pass

State on 2 January 2027. The map and the count are done. No kernel, no program and no phone run exists for them.

## Done

- `Slices.Map.ps1`, `Slices.Count.ps1`, `Get-Slices.ps1`: maps and times for 64 to 512 rows, feed-forward and recurrent. `README.md` has the results.
- Commits on `experiment/bonsai-slices-20270102`: `053623d` the first map, with a product of 16 bits; `1774ca7` the product's width as a choice (its report stopped with an error); the commit that adds this file repairs that and holds the form to build.
- PSC: nothing written. The branch `feat/hexagon-slices-20270102` was never pushed.

## Checked

- Both sources compile through PSC, and the report runs to its end.
- No map it prints has two rooms in one place at one time, a room of the unit's off a multiple of 2,048, or one across 4 MiB. This is arithmetic by the program; no phone has held the map.
- The time model gives the phone's four line times to 0.06 ms.

## Guessed

- All times at 256 rows. The recurrent half is a straight line through 64 and 128 rows, not a simulation.
- Copies of 16 to 64 KB at the speed of one large copy.
- Nothing here was compared with a PC reference, so nothing is known yet about accuracy.

## Next

1. **The product's width.** The question was whether SiLU(gate) up is accurate enough in 16 bits. The last count says it need not be asked: with 5 rooms for down's codes in place of 9, the product stays in 32 bits, fits, and is as fast. Read the last map again with fresh eyes before building on it. If 16 bits come back for another reason, check the accuracy on the PC reference before any kernel: a shift for each row and strip, taken from the largest number that is really there and not from a bound.
2. **One missing kernel**, for PSC, in a new file: gather a row of 5,120 int32 from x's strips (80 pieces of 256 bytes, 16,384 bytes apart within a slot of 64 rows) into one row for `ShortKernels::RowNorm`. About 170 packets a row by count. Limit to state before its first run: every byte the same as a plain copy. `HalfKernels::Silu`, `ShortKernels::RowShort` and `HalfKernels::Add` (4 pieces, 2 tiles, its stride set to 256) serve as they are.
3. **The line's program**, main/duet's own files: x in strips in main memory; two rings of bytes, 6 tiles for gate and up and 4 for down; down in rounds of 4, 4, 4 and 5 pieces with 5 rooms, each round after the first strip of gate and up of the piece that follows it (today 5, 4, 4, 4 with 9 rooms), so the record's order of batches changes; a slice of x goes out after the round's last batch is added, and comes in again for the next round.
4. **Phone questions**, for whoever holds the phone: whether one multiply may name codes and weights in different pages of 4 MiB (then one ring of 8 tiles does); and the unit's own time a tile in the running line, which is what the width of the ranges comes from.
5. Passes of 64 and 128 rows stay for what is left of a prompt.
