# Demucs on the phone: why it crashed, and what fixed it

December 25, 2026, OnePlus 11 (SM8550). Your whole-model package now runs to the end, and all six stems equal `expected.pcm`, sample for sample, on one thread and on six.

| | One thread | Six threads |
|---|---:|---:|
| Best turn, 5.85 s of new music | 1,026 ms | 384 ms |
| Against playing time | 5.7 times | 15.2 times |

The comparison is with the simulator's stems, not with the float model. The runner returns the last turn's stems, so that is the turn compared.

## Cause

A matrix-unit data read names two tiles, `a` and `a + dy`. Both must lie in one page of fast memory, also when the row offset is 0 and the second tile isn't used.

- The wrapper passes 0 as the third argument (page size) of `compute_resource_attr_set_vtcm_param_v2`.
- The first of the 42,300 matrix steps whose pair crosses a 1 MB boundary reads `fast + 0x5FF000` and `fast + 0x600000`. The crash log says Bad VA `0xFF5FF000`.
- Another 2,902 steps cross a 1 MB boundary. QEMU's stand-in for the matrix unit has no pages, so it can't show this.

## Fix used here

It was made on the finished package, by `work/New-PagedPackage.ps1` and `work/Steps.cs`:

1. Ask for 8 MB with a page size of 4 MB (`r2 = 0x400000` in the wrapper). Only the boundary at 4 MB is left.
2. Move everything in fast memory up by 464 KB. Of the shifts whose crossing tiles fit in the freed space, this one leaves the fewest: 1,328 tiles, each reaching 72 KB at most.
3. Before each of those tiles, copy its input (30.6 MB a turn in all) to one of six 76 KB slots in the freed 464 KB, and run that tile from there.

A replay of the old and new lists gives the same source tiles, weights, tables and planes for every product.

## Better at the source

- In `net.py`, let `vroom` place each tensor that the matrix unit reads inside one 4 MB page, with the tile after its end. Then steps 2 and 3 aren't needed.
- Have the program builder refuse a matrix step whose pair crosses a page, and have `hmx.h` stop on it.
- Pass the page size in the wrapper (Kokoroku's `New-KokoroResBlockRunSteps`).

## Where the time goes

`sound`, the last layer, takes 91 of the 384 ms. The matrix thread waits 242 ms in the last turn and each vector thread about 120 ms.
