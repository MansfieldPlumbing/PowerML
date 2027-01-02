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

## Matched writer logits

`Test-WriterLogits.ps1` runs the existing CPU ggml writer with a default Q4_0
path and an optional F32 replacement of the one layer 14 `o_proj` matrix.
The replacement is off by default. The test compares dequantized Q4_0 in F32
with unchanged Q4_0, then compares the three low-bit candidates with both
controls. This separates the effect of the F32 execution path from the
requantization comparison. Each arm has its own K/V cache. Two disjoint
three-token synthetic sequences use verified nonzero embedding rows. The test
checks all 32,769 semantic logits at each position without sampling tokens.

Run in a fresh PowerShell 7.7 session with an authorized matching checkpoint and
the existing Windows CPU ggml libraries. The full-matrix preparation uses
interpreted PowerShell and can take several minutes. The test returns objects.
To save a JSON receipt outside the repository, run the following command.

```powershell
./yue2/native/Test-WriterLogits.ps1 -Gguf <checkpoint> -Ggml <ggml-folder> |
    ConvertTo-Json -Depth 5 | Set-Content -LiteralPath <receipt-path> -Encoding utf8NoBOM
```

The verified run used PowerShell 7.7.0 and one CPU ggml thread. The checkpoint
and target matrix hashes are checked by the script. The synthetic fixture hash
is `B9934E2CD87F7297493B045B68D6BA4D3A8BFD40814DB07606D46793276EB97E`.
The raw receipt SHA-256 is
`2C4943CE782620F7530707448931C5B74464648FBB8150DA8BFA16099F9DEF0D`.
The receipt is retained outside the repository because the repository JSON
census does not include experiment receipts.

Across six positions, mean and maximum KL and the number of top-1 differences
against matched F32 were 0.840664 and 2.078903, 3 for binary, 0.352092 and
0.785168, 2 for ternary, and 0.134246 and 0.255773, 1 for uniform4.
Unchanged Q4_0 versus F32 had mean KL 0.002029, maximum KL 0.004753 and zero
top-1 differences. This small synthetic check does not establish held-out
quality, rollout behavior, or HMX execution. The differential harness is
interpreted PowerShell with CPU ggml. The separate PSC projection probe is
described above and is not used to compute these logits.

## Group-128 Hadamard diagnostic

The local experimental -Hadamard mode of Test-WriterLogits.ps1 compares four
8-position synthetic sequences with independent caches and one CPU ggml thread.
It uses the same group size (128) and FP16 scales for the rotated and
unrotated candidates. The rotation is a normalized block Walsh-Hadamard
transform on both weights and activations. The graph transform is checked
against a PowerShell butterfly and an unquantized projection check runs first.

The local receipt SHA-256 is
DA0D98A404959F02EF08776A1EB5693512E1B70A7B65C2778E761E8A3DF2AAE4.
Mean KL / top-1 changes against matched F32 were 0.001949 / 0 for Q4,
0.000251 / 0 for rotated F32, 2.084471 / 29 for binary,
0.665460 / 14 for ternary, 0.477454 / 8 for uniform4,
0.852199 / 13 for rotated ternary and 0.554566 / 13 for rotated uniform4.
Rotation did not improve mean KL on this fixture. Keep Q4 pending a
representative held-out and rollout test. These are CPU diagnostic results.

Run with the matching authorized checkpoint and CPU libraries in PowerShell 7.7.

    ./yue2/native/Test-WriterLogits.ps1 -Gguf <checkpoint> -Ggml <ggml-folder> -Hadamard

The test returns objects. Store any raw receipt outside the repository.

### Matched comparison results

The fixture is 4 synthetic sequences of 8 positions, group 128, with
absmax scale stored in FP16. These results do not settle any bit width.

| Reference → candidate | Mean KL | Max KL | Top-1 changes / 32 |
|---|---:|---:|---:|
| Q4 → F32 | 0.001949 | 0.005962 | 0 |
| F32 → rotated F32 | 0.000251 | 0.001314 | 0 |
| F32 → binary | 2.084471 | 3.398321 | 29 |
| F32 → ternary | 0.665460 | 1.444359 | 14 |
| F32 → uniform4 | 0.477454 | 1.869221 | 8 |
| F32 → rotated ternary | 0.852199 | 3.398920 | 13 |
| F32 → rotated uniform4 | 0.554566 | 3.371353 | 13 |

Result file SHA-256 `DA0D98A404959F02EF08776A1EB5693512E1B70A7B65C2778E761E8A3DF2AAE4`.
