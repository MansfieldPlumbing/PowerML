# The weight pack of Bonsai 2.5 27B

All ternary weights of the language model in the order in which the phone reads them, each once, in three files of whole layers. A process of its own maps each file and hands 64 rows on to the next.

```powershell
./experiments/bonsai-weight-pack/New-BonsaiPack.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1 -Out ../bonsai-pack    # writes the arenas and checks them
./experiments/bonsai-weight-pack/New-BonsaiPack.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1 -DryRun               # the same checks, writes nothing
```

`-ArenaNumber 2` makes one arena only. `-Layers 0,3,64` checks some layers and writes nothing; 64 is the output table. The weights are made by `../bonsai-ends` and PowerML's own conversion, and never go into Git.

| Arena | Layers | Bytes |
|---|---|---|
| 0 | 0 to 21 | 2,259,894,272 |
| 1 | 22 to 44 | 2,359,631,872 |
| 2 | 45 to 63, output table | 2,287,816,704 |

Every cut falls where the largest arena is smallest. One process on the OnePlus 11 mapped 2,432 MB, and three together 6 GiB, with test data (`../ring-stream`).

**A pass reads 6,837,127,168 bytes of weights, each byte once:** 6,498,418,688 for the 64 layers, and 338,708,480 for the output table, which only a pass that needs a next word reads.

## The file

The first 4,096 bytes say what is in it: `BNSA`, arena, of how many, layers, bytes, then 32 bytes a layer from byte 128: number, kind (0 recurrent, 1 attention, 2 output table), at, bytes, and where in the layer the lines, the stream, the count of tiles and the small tables are. Every layer starts at a multiple of 4,096.

A layer is its small tables, then a line of 32 bytes for each tile, then the tiles one after the other, so one pass of DMA over the file feeds the matrix unit in order. A tile holds 32 outputs by up to some sets of 128 inputs: the 2-bit codes as the matrix unit takes them, the steps of 16 bits, and 128 bytes that `FoldPlanes` starts from.

Small tables filled in: the output table's; of a recurrent layer the matrices that aren't ternary. The rest is zero until each layer's program says what goes there.

| In a recurrent layer, from byte | What |
|---|---|
| 0 | 153,600 bytes for its program |
| 153,600 | rates a, then b: 48 rows of 5,120 each, 16 bits |
| 1,136,640 | four taps of 10,240 channels: all channels of tap 0, then tap 1 and so on, 16 bits |
| 1,218,560 | G: a word for each of the 96 rows, then one for the taps. A number is worth 2^(G - 15) |

## What is checked

After packing, every code, step and seed is read back from where the matrix unit and `FoldPlanes` read it, and held against the checkpoint. Each set of 128 inputs of each output has to be there exactly once. The 16-bit matrices have to be within half a step.

**All 65 records are right:** 293,456 tiles, every weight of the language model read back once. Layer 3 is byte for byte the fixture of `../bonsai-attention`'s call. `-Table` writes each record's place, size and SHA-256 as CSV. The run took 6.5 minutes on four cores.

This is arithmetic on a PC. No phone has read the whole pack.
