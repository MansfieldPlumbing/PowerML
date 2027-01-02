# Layers of Bonsai 2.5 27B back to back in one call

128 tokens go through several layers in one call, recurrent and full-attention ones in the order in which the model has them. Her layers repeat in fours, three recurrent and one with full attention. A layer is an entry in a table: its kind, where its weights and its state stand, and where its output goes. So the same library runs any stretch of layers.

**It has run in QEMU only, not on a phone.** QEMU says whether the numbers are right, and nothing about time.

The program is PSC's `transfer/hexagon-kernels/bonsai/Layers.Program.ps1`. It takes the whole recurrent layer (../bonsai-recur-tables) and the whole attention layer (../bonsai-attention, `-Line -Whole`) as they are, each once.

- **x** is handed on by one copy of the engine, from where a layer's feed-forward half leaves it in fast memory to one place in main memory. Every layer looks for its x there. Both kinds load x again once its place in fast memory was needed for something else.
- **State** is read and written in place, behind what a layer is given: a recurrent layer's 48 tables and last three rows, an attention layer's keys and values. With no positions before, the call empties the recurrent layers' states itself.
- **Each half still has its own threads and its own map of fast memory.** Running them into each other isn't done.

## Results in QEMU

Layers 0 to 3, 128 rows from the text's beginning, one call. x against the double-precision reference of the whole text, which has it behind layers 0, 2 and 3. Limits: 3 % relative RMS, no number off by more than 10 % of its row's largest.

| x behind layer | rows 0 to 63 | rows 64 to 127 | worst number over its row's largest |
| --- | --- | --- | --- |
| 0 | 0.386 % | 0.374 % | 0.46 % |
| 2 | 0.462 % | 0.371 % | 0.46 % |
| 3 | 0.417 % | 0.332 % | 0.53 % |

So four layers in a row end about as close to exact as one.

Not checked: a second block of rows on the state that the first one left. Each kind of layer does that by itself in its own check. The reference has two blocks of 64 rows, and this call takes both at once.

## How to run it

```powershell
./experiments/bonsai-layers/Test-Layers.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Many 4
./experiments/bonsai-layers/New-LayersLibrary.ps1 -Out build/layers -PscPath ../PSC/PSC.ps1
./experiments/bonsai-layers/New-LayersFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
```

`-Turn` gives the feed-forward halves' transform to the matrix unit, `-Highest` asks for the highest core clock. PSC compiles everything once, then a library takes about a second and a fixture a few. The check of four layers takes five to nine minutes. The weights of four layers are 407,355,392 bytes in one mapping.
