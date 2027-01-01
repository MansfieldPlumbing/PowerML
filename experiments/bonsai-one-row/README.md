# One token at a time: the matrix unit with mostly empty rows, or the vector unit alone

The notes ask for a measurement between two ways to multiply one row by Bonsai's ternary matrices. This is the part that needs no phone: **both ways give the same whole numbers, and what each one costs the vector unit in packets.** QEMU counts packets, not time, and has no matrix unit. **No phone has run this, so nothing here is a speed.**

**The matrix unit looks like the better one even for a single row.** It leaves the vector unit about an eighth of the packets, and up to four rows cost the same. The phone has to decide.

## Same numbers

`Test-OneRow.ps1` takes layers 0 (recurrent) and 3 (full attention) of [bonsai-layer-reference](../bonsai-layer-reference): all 13 ternary matrices, three tiles of 32 outputs each, four rows of real codes. **All 4,992 numbers of each way are the reference's to the bit.** PSC's kernels are in `transfer/hexagon-kernels/OneRow.ps1`: `RowTile` reads the 2-bit weights in the matrix unit's own order, so one copy of the weights serves both schedules.

| Packets for 32 outputs by | 5,120 inputs | 6,144 | 17,408 |
|---|---:|---:|---:|
| one row by vectors alone (`RowTile`) | 1,201 | 1,429 | 3,937 |
| one to four rows behind the matrix unit (`FoldFour`) | 147 | 171 | 435 |
| for scale: 16 rows behind it (`FoldPlanes`) | 441 | | |

Over all 64 layers and the output head, 25.6 billion weights:

| A token | Vectors alone | Matrix unit and fold |
|---|---:|---:|
| vector packets, all threads together | 186 million | 22 million |
| four rows (one real, three guessed) | 744 million | 22 million |
| matrix unit | not used | about 103 ms, **calculated** |
| reading the weights, 6.80 GB as 2-bit | about 138 ms, **calculated** | the same |

The 103 ms are the phone's own 63.0 us for 96 tiles (one row took what 64 do; made-up weights), times the tiles of the model. The 138 ms are its measured 49.4 GB/s.

## What each one would wait for

- **Matrix unit:** for the weights. A tile takes about 0.66 us to multiply and 0.88 us to read with its steps, so the unit could be busy at most about three quarters of the time. The vector threads have room for everything else.
- **Vectors alone:** also for the weights, but only if four threads hold about 4 cycles a packet with nothing else to do. Norms, the transform, SiLU and the recurrence need the same threads, so most likely it waits for the vector unit. The matrix unit would stand idle.
- So the second way can only win if the matrix unit has to rest, or if the weights no longer come from main memory. Neither is the case today.

## What to time on the phone

One gate tile of 5,120 inputs, weights in fast memory: `RowTile` on one thread and on four; the matrix unit with one row, then `FoldFour`. Above about 4 cycles a packet on four threads, `RowTile` is slower than the reading. Nothing more is needed to choose.

Not tried: table look-ups in place of multiplies for the vector way. They need another order of the weights, so a second copy.

## Run

```powershell
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
./experiments/bonsai-one-row/Test-OneRow.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
```

About two minutes. Needs `qemu-hexagon` 8.2 or later and PSC with `OneRow.ps1`.
