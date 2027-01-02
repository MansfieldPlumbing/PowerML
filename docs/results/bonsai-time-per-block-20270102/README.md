# Where the time of a 128-token block goes, January 2, 2027

Worked out from the [whole-model run](../bonsai-whole-model-20270102/README.md) (`host-output.txt`) and the [single-layer runs](../bonsai-phone-runs-20270102/README.md). Nothing new was run on the phone.

On the 2,048-token prompt a block took 446.8, 457.3 and 459.8 ms in the three passes. 300 tokens a second is 426.7 ms a block, so 20 to 33 ms have to go.

## Handoffs: 14 ms a block, measured

Pass 0, medians, what the host saw less what the chip's ticks cover:

| Call | ms |
| --- | --- |
| Front | 1.8 |
| Four layer calls | 12.5 (10.0 inside the child's driver call, 2.5 between host and child) |

The end is called once a prompt, so it does not count. What the 2.4 ms inside each driver call is made of (FastRPC, the clock vote, taking HMX and fast memory) has not been split.

The host now also prints, for every call, the time from its arrival on the chip to its return (a fourth column, "the whole call on the chip", from words the libraries' wrapper already writes). Host less that is the way there and back, which sending the next process's call early could win; that less the program's ticks is the clock votes and taking and giving back fast memory, which it could not win whole. The four processes and their chip sessions are already opened once, before the timed part.

## On the chip

| Layers, four calls added, ms | Pass 0 | Pass 1 | Pass 2 |
| --- | --- | --- | --- |
| 128-token prompt (nothing before) | 341 | 351 | 363 |
| 2,048-token prompt (median block) | 440 | 447 | 449 |

- **Deeper layers are not slower.** With nothing before, layers 32 to 47 took 83.8 ms and layers 0 to 15 took 86.2 ms (pass 0). Four layers alone took 21.8 to 22.3 ms, which is 87 to 89 ms for 16.
- **The same work got 6 % slower within about a second** of the short prompt (341, 351, 363 ms). The likely cause is the chip's clock, which could not be read.
- **Text before the block costs more than the single-layer runs predict.** 1,024 tokens before added 2.0 ms to an attention layer alone, which for 16 layers and the prompt's average of 960 tokens is about 31 ms a block. In the whole model the chip takes about 90 ms a block more than with nothing before (allowing that the medians above add up to about 9 ms more than a block's mean). That leaves about 60 ms.

The record does not say whether those 60 ms are the clock or attention, because the host printed only medians over the blocks.

## The run that says which

`-Bonsai 'Passes:3;Threads:6;ByBlock:1'`, with a stage built after this change. The host then prints a line for every block with every layer's time, from ticks that the `layers` library already writes; no library changes, and without `ByBlock` the host does what it did.

- The **recurrent** layers do not read earlier text. If their sum rises from block 0 to block 15, the chip slowed down (clock or memory), by that share.
- What the **attention** sum rises by beyond that share is attention over the longer text.

Checked on a computer with `Test-BonsaiHost.ps1` (stand-ins for the chip, so every layer reads 0.00 ms there).
