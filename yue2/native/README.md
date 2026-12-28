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
The PSC direct-native compiler has not been verified on this kernel. A local
probe stopped because the PSC runtime assemblies were unavailable.
