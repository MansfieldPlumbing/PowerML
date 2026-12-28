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
