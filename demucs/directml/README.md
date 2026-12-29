# Six stems, straight from PowerShell

Splits a song into drums, bass, other, vocals, guitar and piano with Demucs v4 (`htdemucs_6s`, by Alexandre Défossez and others at Meta). The model is written here in PowerShell, operator by operator, and runs as one graph: sound in, six stems out. No Python, no PyTorch, no TensorRT.

| File | What it is |
|---|---|
| `Demucs.ps1` | The model on any DirectX 12 graphics card. Calls DirectML itself, with no ONNX Runtime. One file that runs alone |
| `Demucs-Cpu.ps1` | The same model on a processor. Writes an ONNX file and downloads ONNX Runtime from nuget.org to run it |
| `Test-Demucs.ps1` | Checks `Demucs.ps1` on a real DirectML with no weights. GitHub runs it on Microsoft's software renderer |
| `Write-DemucsReference.ps1` | Writes the full right answer of all 35 steps, 349 MB, for `-Reference` |

The [native encoder front investigation](native-front.md) records the shape correction and its verification limits.

```powershell
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -Song song.mp3 -Weights 5c90dfd2.safetensors
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -SelfTest -Weights 5c90dfd2.safetensors
pwsh -ExecutionPolicy Bypass -File .\Demucs-Cpu.ps1 -Song song.mp3 -Weights 5c90dfd2.safetensors
```

**Weights are not here and are not covered by this repository's licence.** Use the author's `5c90dfd2.safetensors` (55 MB, `adefossez/HTDemucs-6s` on Hugging Face). They are likely for non-commercial use only: the [author says](https://github.com/adefossez/demucs#license) that the six-stem model was trained on Meta's internal data, which likely means a CC BY-NC licence, and that they can't clarify it further.

The model's design, layer names and constants are Meta's Demucs, under the MIT licence. Its notice is in `THIRD_PARTY_NOTICES.md`.

## Measured
Error is how far below the sound it lies, so more is better. Inputs are made-up music, 7.8 s a chunk.

| Where | Right? | Time for 7.8 s of music |
|---|---|---|
| Radeon Pro V340L, either chip, core held at 300 MHz, DirectML 1.15.4 | stems 124 dB, every step 92 dB or better, five runs the same to the last bit | about 1.0 s, one graph of 1,600 operators |
| Processor, 4 cores, ONNX Runtime 1.32 | stems 87 dB or better against `Demucs.ps1`'s operators, worked out on a processor, on a 12 s song | about 1.0 s |

The V340L gave changing and wrong answers at higher clocks (up to 769 MHz core, 645 MHz memory, on a custom power table). That was the card: a healthy one gives the same bits every time. To check one:

```powershell
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -TestSteps encoder.1 -Repeat 20 -Weights 5c90dfd2.safetensors
```

It ends in RIGHT, WRONG but the same every time, or UNSTABLE.

## Two things DirectML gets in the way of
**Softmax over [n,1,1,w]** is refused on the V340L with 0x80070057. It goes in as [1,1,n,w].

**A gate after SPLIT gives wrong numbers, and the fault is DirectML's.** Ask for `part1 x sigmoid(part2)` and you get `part2 x sigmoid(part2)`, the same on every run. Halves are cut out with two slices here instead, which is right everywhere.

- SPLIT itself is right, alone and in a graph. So are the same parts added, joined, or multiplied with no sigmoid. Only a product of one part and the sigmoid of another goes wrong.
- Alignment, strides, axis, size and the driver's own kernels change nothing. An IDENTITY on either part, or a second SPLIT, puts it right.
- DirectML 1.8.2, 1.10.1 and 1.12.1 are right. 1.13.1, 1.14.2, 1.15.0, 1.15.4 and the 1.15.6 inside Windows Server 2025 are wrong, on Microsoft's software renderer. A V340L and a P2000 show it too.
- The likely cause, not confirmed by Microsoft: 1.13 brought an operator for `x * sigmoid(x)`, called SWISH. It seems to stand in for `x * sigmoid(y)` whenever both come from the same operator, even when they are different results of it.

`Test-Demucs.ps1 -Split` runs all 31 graphs. `-UseSplit` puts SPLIT back into the model for a test. The answers it is held against are always made with slices and checked against the ones saved in the file.

## Switches for looking closer
`-CutAfter` ends a graph after the steps named. The default is one graph. `-Keep` keeps a step's result. `-TestSteps` joins only some steps. `-FindFault` finds the first operator that goes wrong and shrinks the graph round it, but stops if the card doesn't repeat itself. `Get-Help .\Demucs.ps1 -Full` has them all.

It uses the DirectML that Windows has, unless another is already loaded or sits beside `pwsh.exe`.
