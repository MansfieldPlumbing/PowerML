# One Mage-Flow layer on the phone

Times one real layer of Mage-Flow-Edit-Turbo, a picture model, on a Snapdragon 8 Gen 2 (SM8550, Hexagon V73) and checks its answer byte for byte. The OnePlus 11 5G run matched the simulator answer. See [the recorded results](results/).

## Run it

Needs PowerShell 7.7, Git, 1.5 GB free on the PC and 1 GB on the phone, and Kokoro's debuggable app (`dev.mansfieldplumbing.kokoro`) on the phone, which PowerML's runner borrows. No Python and no SDK.

```powershell
git clone -b mage-layer-test https://github.com/MansfieldPlumbing/PowerML
git clone https://github.com/MansfieldPlumbing/PSC
cd PowerML
./mage/phone-test/New-MageLayer.ps1                       # downloads 453 MB, makes everything, checks every hash; no phone needed
./mage/phone-test/Test-MageLayer.ps1                      # a phone on USB
./mage/phone-test/Test-MageLayer.ps1 -DeviceCloud         # or a Qualcomm Device Cloud phone
./mage/phone-test/Test-MageLayer.ps1 -Jobs six -Times 5   # only after both parts said RIGHT
```

Everything goes into `build/mage-layer-test`, which git ignores. Send back every `mage-result*.txt` from there, unedited.

**A pass:** both parts say `RIGHT`, so the answer has the SHA-256 below, and `StartupRestored: True`. If a part says `WRONG`, its times don't count.

**The time is the finding:** 22 ms a layer is the matrix unit's floor (calculated), about 36 ms is expected (estimated), and above 60 ms the idea is dropped.

## Device Cloud

- Pick a phone with **SM8550**. The library is for Hexagon V73 and the script takes no other chip. On V81 the generator's lock handover stalls ([December 23 results](../../docs/results/newer-snapdragon-chips-20261223.md)), and this job uses the same wrapper.
- Those phones keep `/data` at mode 777, which `run-as` refuses. `-DeviceCloud` sets 771 just before each `run-as`. That switch was only tried with a stand-in for the phone.
- The DSP query reports the matrix unit as 0 on chips that have it. Ignore that line.
- Most of the minutes go into copying 243 MB, so run `New-MageLayer.ps1` before the session starts. `-Adb` takes another `adb.ps1` if the usual client can't reach the phone.

## From the public file to the bytes on the phone

| Step | Bytes | SHA-256 |
|---|---|---|
| 1. The published file, bfloat16. `New-MageLayer.ps1` asks the site for its hash before it downloads | 8,231,536,760 | `29C3726ECD64AFE149EEF28AF3E27B6B40DE52646BFD16757A37DA4B6FBCF288` |
| 2. Bytes 5,497,146,488 to 5,799,217,271 of it | 302,070,784 | `A1910026EB390CF606947B77998F9D6F69797A8832ED3AD218641B479C0533E0` |
| and bytes 5,912,500,344 to 6,063,526,007 | 151,025,664 | `A4787F43B2C040BAAAFC8366CA965B20FABF9C4478CDBC1484AD3A74575A5DA8` |
| 3. `weights.bin`: those weights at 8 bits, the input rows, records and steps | 243,077,120 | `E2D41EF15645D0668422A523FD214DA5F4DDC177C8D3045BDCABF64D2A9E4330` |
| 4. The library for one thread, built by PSC `b438e25` | 28,904 | `7FB4C4674F640B3F2108AEFFF824580B6AF71F43B243730F3A45F1349DB872E7` |
| and for six threads | 28,916 | `20C525BE6B5ECA82BDAB3A211D7274FF52C6D2655C1C3D61AF24151B61CFB001` |
| 5. The answer the phone has to give | 7,077,888 | `60E9FEC0B1D71A64F22A413AF8D52110D69A64C67AD83684651E25D6FF61CFF2` |

**Source:** [`mage-flow-community/Mage-Flow-Edit-Turbo`](https://huggingface.co/mage-flow-community/Mage-Flow-Edit-Turbo) at revision `66df6fa1aba5b40cd4120739134292eab9779da3`. If it is gone, the script takes the same file from `Comfy-Org/Mage-Flow` at `6ff68fbf3c667325e961d551691b246791d5eec0`. The model is Microsoft's, MIT license, copyright 2026 Microsoft; the notice is in [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md).

**The rule for 8 bits**, for each output of a matrix: scale its weights by input step over output step, divide by the largest, times 127, round half to even, in 64-bit floating point. The largest becomes a power of two and a 16-bit ratio beside the weights. `MageWeights.ps1` has it all, and `layer.psd1` has every place in the file and every scale.

**The input rows** are from a formula (`Rows` in `MageWeights.ps1`): a seeded generator with the mean and spread that each of the 3,072 channels had when the real model painted. The real rows need six layers of the model and its text reader first, so no small script can make them. The work done, and so the time, is the same.

## What this repository doesn't rebuild

- **`layer.br`** (265 KB, Brotli) was made outside the repository by throwaway planning code: the order of the 22,955 steps for one and for six threads, the small records they read, this step's norm scales, the channel means and spreads, and 4 bytes of hash for each tile of the answer. It has none of the model's weight matrices, biases or gains; those places are empty and `New-MageLayer.ps1` fills them from the published file. A planner in PowerShell would close this gap.
- **The answer** came from QEMU 8.2.2, December 28, 2026, with the matrix unit worked out in C beside it. There is no way yet to make it again on a PC with PowerShell alone, so the test compares hashes. If tiles differ it says which, but not by how much.

## Checked, December 28, 2026

- Simulated: the plain run, one thread and six threads give the same answer. Against the full-precision layer on the same rows it is 47.8 dB for the picture and 49.1 dB for the words.
- PowerML's own phone runner went through it from start to end against a stand-in for the phone, with a right answer, a wrong one and none.
- OnePlus 11 5G, SM8550, local USB, December 27, 2026 Eastern time. The [one-thread run](results/mage-result-one.txt), [first six-thread run](results/mage-result-six-initial.txt), and [five six-thread trials](results/mage-result-six-five.txt) all matched the pinned answer and restored startup. The original phone weights were verified restored.
- The five six-thread medians were 33.67, 33.78, 33.75, 33.69, and 33.88 ms. The reported median of medians is 33.8 ms per layer, measured on the chip over 20 turns per trial. The inputs are the seeded rows described above. The twelve-layer picture times are calculations from this layer and exclude the reader and decoder.
- Sustained heat remains unmeasured in this one-layer trial. The simulator has no timing.

| File | What it does |
|---|---|
| `New-MageLayer.ps1` | Steps 1 to 4 above |
| `Test-MageLayer.ps1` | The run on the phone and the reading of its answer |
| `MageWeights.ps1` | The weights' way from bfloat16 to 8 bits, compiled by PSC |
| `MageKernels.ps1` | Four small kernels made from PSC's own, and which PSC kernels the rest are |
| `layer.psd1`, `layer.br` | The layer's numbers and hashes; its steps and records |
