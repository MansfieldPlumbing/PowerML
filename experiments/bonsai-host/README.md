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

## The first phone run, from cold

Asked for on January 2, 2027 and not run when this was written. It takes two checkouts:

| Repository | Branch | Commit |
| --- | --- | --- |
| PowerML | `feat/bonsai-host-20270102` | `2bb860b`; the runner's switch is in main since `52eda433` |
| PSC | `feat/bonsai-host-base3-20270102` | `239724d`, PSC.ps1 `91546F4B…` |

1. Make the folder, on the PC. It prints the folder's digest and the three libraries:

   ```powershell
   ./experiments/bonsai-host/New-BonsaiStage.ps1 -Psc <PSC.ps1> -Out <folder>
   ```

   - `tokencall` 039C0F21721F3ECD0BD725DA7E035FC0F658D3611187D17AF142CB99629A234D
   - `layers` AEEC9C8628152D7EF6D646098FDC03D246BE6E73F0B9452F39C2DE9948FED83D
   - `endcall` 52CE3D2ECED3431BADC4A32756D1998A8F77CD9DB0FEF3CD20868F50C58F9EF0

   Each was right on the phone by itself. Other commits give other hashes for `layers`; then it has to be right by itself first.
2. Eight layers in two processes, about 3.6 GB:

   ```powershell
   ./experiments/ring-stream/Invoke-RingStream.ps1 <the phone's settings> -Stage <folder> -StageSha256 <digest> -Bonsai 'Layers:8;Stretches:2;Passes:2;Threads:6'
   ```

   Right: x behind layer 3 is about 0.4 % off in all four rows, below 1; `finished=bonsai`; no `error=`. The next words mean nothing here.
3. All 64 layers in four processes, about 9.4 GB available:

   ```powershell
   ./experiments/ring-stream/Invoke-RingStream.ps1 <the phone's settings> -Stage <folder> -StageSha256 <digest> -Bonsai 'Passes:3;Threads:6' -Temps
   ```

   Right: **prompt 0 says token 369 first, about 1.6 ahead of the second.** x may be a few % off at the end; the simulator has 0.7 % behind layer 15 and 1.6 % behind layer 35. Prompt 1 is 2,048 tokens: pass 0 is the cold time and pass 2 the warm one, to hold against Prism's 137 tokens a second.

If it stops, `files/kokoro/generator-tail/ring-stream-progress.txt` in the app says how far it got. The run has 600 s, and making the files takes most of it. Nothing stays on the phone without `Keep:1`. Each part's time is given three ways: as the host saw it, the driver's call in the child, and the chip's own ticks.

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
