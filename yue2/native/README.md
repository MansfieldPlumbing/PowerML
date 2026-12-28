# YuE2 CPU projections

The CPU projection reads Q4_0 rows from a GGUF file and multiplies them by a
float vector. It uses PowerShell and the .NET runtime without loading ggml.
The writer's first attention query projection is a 2048 by 2048 matrix. The
phone writer's build now shares the GGUF reader.

Run the synthetic checks with

    ./Test-Projection.ps1

To evaluate four rows of an existing authorized model with a deterministic
synthetic input, run

    ./Test-Projection.ps1 -Gguf <path>

The reusable entry point is `Invoke-Yue2WriterProjection` in
`WriterProjection.ps1`. It accepts a `Yue2Gguf` model, tensor name, input
vector, first output row and row count. It supports two-dimensional Q4_0
tensors only. The kernel computes the dequantized dot product in double
precision and returns float values.

This is a CPU reference path. The desktop graph still uses ggml for its
operations, and the phone writer continues to use its existing Hexagon
program. This change does not replace the complete writer or sound decoder.

## PSC x64 leaf

`ProjectionLeaf.ps1` owns the arithmetic over caller-supplied buffers. The
public wrapper checks dimensions and finite scales and allocates the output.
The leaf assumes validated buffers and returns a completion code. It preserves
the same Q4_0 decoding and double accumulation as the reference path.

Build the native probe with

    ./Build-ProjectionNativeProbe.ps1 -Psc <PSC.ps1> -RuntimeDirectory <runtime> -OutputDirectory <scratch>

The runtime directory needs PSC's HandleTable, ScriptType, NativeEncoding and
ElfEncoding faculties, built with `-Mode BuildFaculty` as described by PSC.
The probe emits and runs a native x64 executable using a synthetic block.
Its exit code establishes completion only. The current PSC native profile
rejects floating comparison, float-to-integer conversion, and
`BitConverter.SingleToInt32Bits`, so this probe does not capture native float
outputs. The four-row real-weight numerical comparison still needs a supported
output boundary before native accuracy or throughput can be claimed. The
managed PSC and interpreted reference paths have been compared on those rows.

## Low-bit projection experiment

Run `./Test-LowBitProjection.ps1` for deterministic code and scale tests. To
compare a contiguous range of layer 14 `o_proj` rows against unchanged Q4_0, use

```powershell
./Test-LowBitProjection.ps1 -Gguf <authorized-gguf> -FirstRow 0 -Rows 4
./Test-LowBitProjection.ps1 -Gguf <authorized-gguf> -Group 128 -ScaleType FP32
```

The default uses groups of 32 and FP16 scales. The alternative group size is
128. Each group uses the maximum absolute decoded Q4_0 weight, with no fitted
scale or codebook. Binary uses ±scale and chooses positive at zero. Ternary
uses −scale, 0, +scale and chooses zero at the half-scale ties. Uniform4 uses
−3s, −s, +s, +3s, where s is the rounded absmax/3. Its ties choose the inner
magnitude and zero chooses +s. Thresholds use the stored scale. All-zero groups
reconstruct as zero. Nonfinite values and nonzero scales that underflow to zero
are rejected. The reference computes products and sums in double and returns
float outputs, using the same activation vectors for both paths.

The packed codes are logical row-major slots, with the low bits first. Binary
uses 0 for +1 and 1 for −1, matching `weight.sbit` values. Ternary uses 00 for 0,
01 for +1 and 11 for −1. Uniform4 uses the signed `weight.c` codes −2, −1, 0, +1
and reconstructs them as (2 × code + 1) × s. The last mapping needs an affine
correction if implemented with integer HMX products. These buffers do not
implement HMX tile interleaving or establish a working Hexagon kernel. The
existing silicon tests are in `../phone-test/low-bit`.

The local test used `yue2-3b-q4_0.gguf`, SHA-256
`192D179B8FD7D67EBEC2259208C985728AF879099D61FE551B76098FDE39D34B`,
and rows 0–3 of `model.layers.14.self_attn.o_proj.weight`. The row bytes have
SHA-256 `A128A747F2CE0E05C6108DC4B0F35678287081181ACC82564EBBC031C0BAAABB`.
For group 32 and FP16 scales, relative output L2 errors for binary, ternary,
and uniform4 were 2.185, 1.038, 0.517 for the repeating pattern, and 14.186,
0.972, 5.308 for the constant vector. The impulse gave 1.571, 0.444, 0.349.
The local checkpoint differs from the published hash and has zero NAR slices.
Only the selected AR rows are used here. Results are synthetic projection errors.
They do not establish token KL, rollout quality, whole-matrix quality, or speed.
The evaluator can select more rows, with increasing PowerShell reference cost.

Before a quality decision, obtain a verified nonzero checkpoint inference path
and held-out activations and compare unchanged and swapped logits and greedy
rollouts. Preserve the original Q4_0 control. Hadamard rotation is not included.

## Separate scheduling experiment

The NAR flow path needs a same-precision baseline with real nonzero weights and
valid K/V cache inputs before a tile-first experiment. RMSNorm reduces hidden
channels per frame, and attention softmax reduces over all available keys per
query. A tiled implementation must preserve masks, positions, cache ownership and
the softmax normalization across key blocks. Measure maximum absolute error and
cosine similarity against the unchanged path, peak live intermediate bytes,
first-tile latency and total layer time over warm repeats. Include scratch,
cache and synchronization costs. No scheduler or generator change is made here.
