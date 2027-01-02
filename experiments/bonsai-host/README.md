# The whole of Bonsai 2.5 27B on the phone's chip

From tokens to the likeliest next words: the front, 64 layers and the end, 128 tokens at a time, each part the phone library that was checked by itself ([bonsai-ends](../bonsai-ends/README.md), [bonsai-layers](../bonsai-layers/README.md)). It runs in the app's .NET and needs no new app.

**No phone has run this yet.** On a computer the same assembly ran with all 64 layers' real files, four children and 2,048 tokens, twice; FastRPC and the chip were stand-ins there, so that shows memory, order and file numbers and no number of the model.

## Run it

```powershell
# what runs on the phone, on a Linux computer: eight layers, about a minute the first time
./experiments/bonsai-host/Test-BonsaiHost.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1
# the phone: a finished folder first, which says its SHA-256; then eight layers, x held against the reference behind layer 3; then all of them
./experiments/bonsai-host/New-BonsaiStage.ps1 -Psc ../PSC/PSC.ps1 -Out build/bonsai-stage
./experiments/ring-stream/Invoke-RingStream.ps1 <the phone's settings> -Stage build/bonsai-stage -StageSha256 <digest> -Bonsai 'Layers:8;Stretches:2;Passes:2'
./experiments/ring-stream/Invoke-RingStream.ps1 <the phone's settings> -Stage build/bonsai-stage -StageSha256 <digest> -Bonsai 'Passes:3;Threads:6' -Temps
```

The checkpoint has to be in the app's `files/bonsai`. The phone makes its files from it each time, in shared memory. `Keep:1` leaves them in `files/bonsai/chip` (7.2 GB, only if 4 GB stay free), so that the next run only reads them; that's for the phone's owner to say. The prompts are `bonsai-tokens-0.txt`, the
reference's 128 tokens, behind which token 369 is the likeliest by 1.61, and `bonsai-tokens-1.txt`, 2,048 tokens of this repository's README and docs. Each is read `Passes` times; the first is the cold one. `reference` has rows 31, 63, 95 and 127 of x behind layers 3, 15, 31, 47 and 63 in double precision, as half floats, and the host says how far off the phone's are.

## How it stands

| What | Size |
| --- | --- |
| layers in one process | 16, 1.65 GB at 2,048 positions, keys and values and recurrent states among them |
| the front's table, with layers 0 to 15 | 286 MB |
| the end's table, with layers 48 to 63 | 339 MB |
| x from one part to the next | 2.6 MB, copied by nobody |

- **Four processes.** One process gets about 2.4 GB of the chip's addresses, and one piece of shared memory ends below 2 GiB ([ring-stream](../ring-stream/README.md)). So 64 layers take four children of 16.
- **The child** (`Arena.Program.ps1`) is a small arm64 program from PSC's encoder. It calls the function that it's told over a socket and gives back what came out; the host tells it to open FastRPC, map memory and start a library. Nothing about Bonsai is in it.
- **The host** (`Arena.ps1`, `Bonsai.Host.ps1`) has all memory and every decision, and is one assembly, compiled by PSC. `Bonsai.Chip.Host.ps1`, which the runner starts, loads it and binds seven C functions.
- **x isn't copied.** A stretch leaves x at byte 16,384 of its output with the block's words and angles behind it, which is the form of the next one's input; both children have mapped it.

The classes stand beside the programs they start, in PSC's `transfer/hexagon-kernels/bonsai`. `New-BonsaiHost.ps1` makes the host, `New-BonsaiStage.ps1` the folder with everything that goes to the phone, each file with its SHA-256; the runner checks them and builds nothing.
