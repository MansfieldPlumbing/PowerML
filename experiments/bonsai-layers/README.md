# Layers of Bonsai 2.5 27B back to back in one call

128 tokens go through several layers in one call, recurrent and full-attention ones in the order in which the model has them. Her layers repeat in fours, three recurrent and one with full attention. A layer is an entry in a table: its kind, where its weights and its state stand, and where its output goes. So the same library runs any stretch of layers.

**On a OnePlus 11, January 2: layers 0 to 3 right in one call, 22.28 ms for 128 tokens** (library AEEC9C86, 11 calls, 22.11 to 22.33), x behind the fourth layer 0.388 % off the double-precision reference, the same in every call. The layers took 5.77, 5.62, 5.60 and 5.30 ms. The form before it (6C94A8E2, the recurrence without the engine's tables and a place of its own for each layer's output) took 22.59 beside it, with the same x. Both ran at the usual high clock; the highest one, 4 to 5 % faster in the single lines, is the default here now and hasn't run with several layers. 64 layers in a row, `-Crew` and `-Strips` have not run on a phone.

The program is PSC's `transfer/hexagon-kernels/bonsai/Layers.Program.ps1`. It takes the whole recurrent layer (../bonsai-recur-tables) and the whole attention layer (../bonsai-attention, `-Line -Whole`) as they are, each once.

- **x** is handed on by one copy of the engine, from where a layer's feed-forward half leaves it in fast memory to one place in main memory. Every layer looks for its x there. Both kinds load x again once its place in fast memory was needed for something else.
- **State** is read and written in place, behind what a layer is given: a recurrent layer's 48 tables and last three rows, an attention layer's keys and values. With no positions before, the call empties the recurrent layers' states itself.
- **Each half still has its own threads and its own map of fast memory.** Running them into each other isn't done.
- **One place for all layers' own outputs**: records, descriptors, stacks. No later layer reads any of it. So the output of a call is about 12 MB for any stretch. In QEMU x is byte for byte what it was with a place for each layer.

## A stretch of the whole model

`New-LayersFile.ps1` writes what one stretch of layers is given: a table, each layer's weights, and behind them room for its state, about 102 MB a layer with room for 2,048 positions. `[LayersFile]` in PSC's `Layers.Record.ps1` has every size as a function, and makes a layer's part by itself, so a host can do the same without a file. The same library runs any stretch.

One call takes x (2,621,440 bytes), 128 bytes of words (0 how many positions came before, 4 whether digests are wanted, 24 how many of the 128 rows are text, 0 for all) and the angles of its positions, and leaves x at byte 16,384 of the output. The stretch's memory is written to and has to stay from one block to the next. With no positions before, a new text begins.

`Test-Layers.ps1 -From x -Keep x` lets one call go on from another one's x, and `Test-NextWords.ps1` holds the next words that follow from x behind layer 63 against the reference's. The reference's text of 128 tokens goes on with token 369, 1.61 ahead of the second.

## 256 rows

`LayersProgram.Strips` is the form for 256 tokens a call. x stays in its one place in main memory, as 80 strips of 64 columns, and every half of a layer reads it there and leaves it there: the attention half on the first 128 rows, then on the other 128, and the feed-forward half on all 256 (PSC's `FeedSlices.Program.ps1`, 2.64 ms for each 128 rows on the phone where 3.29 was). Only full-attention layers have it so far; the recurrent parts are still to come, so no library is made of it yet.

`Test-LayersHalves.ps1` holds 256 rows in one call against the same rows in two calls of 128, the second one on the state that the first one left. Layer 3 in QEMU: 0.001 % apart in both halves, and 0.18 and 0.16 % off the reference in its 128 rows.

## Results in QEMU

Layers 0 to 3, 128 rows from the text's beginning, one call. x against the double-precision reference of the whole text, which has it behind layers 0, 2 and 3. Limits: 3 % relative RMS, no number off by more than 10 % of its row's largest.

| x behind layer | rows 0 to 63 | rows 64 to 127 | worst number over its row's largest |
| --- | --- | --- | --- |
| 0 | 0.386 % | 0.374 % | 0.46 % |
| 2 | 0.462 % | 0.371 % | 0.46 % |
| 3 | 0.417 % | 0.332 % | 0.53 % |

So four layers in a row end about as close to exact as one.

The same way through the whole model, four layers a call, each call going on from the x that the one before it left, so that the errors add up (relative RMS over rows 0 to 63 and 64 to 127):

| x behind layer | 3 | 7 | 11 | 15 | 19 | 23 | 27 | 31 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| rows 0 to 63 | 0.42 % | 0.57 % | 0.61 % | 0.72 % | 1.01 % | 1.11 % | 1.06 % | 1.16 % |
| rows 64 to 127 | 0.33 % | 0.47 % | 0.50 % | 0.62 % | 0.93 % | 1.12 % | 1.15 % | 1.35 % |

The layers behind 31 are still running.

Not checked: a second block of rows on the state that the first one left. Each kind of layer does that by itself in its own check. The reference has two blocks of 64 rows, and this call takes both at once.

## How to run it

```powershell
./experiments/bonsai-layers/Test-Layers.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Many 4
./experiments/bonsai-layers/New-LayersLibrary.ps1 -Out build/layers -PscPath ../PSC/PSC.ps1
./experiments/bonsai-layers/New-LayersFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
```

`-Turn` gives the feed-forward halves' transform to the matrix unit, `-Turbo` asks for the usual high clock in place of the highest one, `-Crew` keeps one crew of threads for the whole call. PSC compiles everything once, then a library takes about a second and a fixture a few. The check of four layers takes five to nine minutes. The weights of four layers are 407,355,392 bytes in one mapping.
