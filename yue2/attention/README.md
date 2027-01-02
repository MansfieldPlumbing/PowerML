# YuE2 attention scheduling experiment

This is a single-device CPU F32 experiment over prepared Q, K and V. It follows
the attention portion of Yue2Writer.Flow in
yue2/song-handoff/scripts/Yue2.ps1. The source uses 16 query heads, 8 key/value
heads, width 128, and attends over both the heard cache and the current frames.
The source passes no mask to softmax. This experiment likewise includes every
kept and local key for every query. It does not run the source's projections,
normalization, RoPE, output projection, residual, MLP or full Flow. It does not
use model weights, produce audio, or establish parity with ggml.

Buffers use contiguous [head, frame, component] order. Query heads are grouped
contiguously by key/value head. Kept and local K/V are separate buffers, with
kept keys traversed first. Call Invoke-Yue2Attention in Invoke-Attention.ps1 to
validate and allocate. Attention.ps1 contains the typed arithmetic that PSC
compiles. Materialized stores all scores, then overwrites them with normalized
probabilities. Tiled processes one head and query tile at a time, streaming
key tiles. It maintains a running maximum, denominator and weighted sum,
rescaling the latter two when the maximum changes. It divides only after all
keys have been consumed. Tail tiles are included.

Both schedules use F32 buffers and explicitly rounded F32 arithmetic in the
kernel. Exp is evaluated through System.Math.Exp and rounded to F32. Reduction
order differs, so the result is not bit-identical. Inputs must be finite and
the arithmetic must remain in the finite F32 range. The wrapper rejects
nonfinite inputs and outputs.

## Reproduce

From the repository root in PowerShell 7.4 or later, with the current PSC
checkout beside PowerML, run

    ./yue2/attention/Build-Test-Attention.ps1 -Psc ../PSC/PSC.ps1 -OutputDirectory <scratch>
    ./yue2/attention/Measure-Attention.ps1 -AssemblyPath <scratch>/Yue2Attention.dll

The build runs both interpreted and PSC-compiled kernels against the independent
double-precision oracle and checks schedule parity. Tests include asymmetric
head counts, zero kept keys, tails, large logits, a maximum in the last key tile,
and invalid inputs. Gates are max absolute error 1e-4 and cosine at least
0.99999. The build prints the compiled assembly digest.

## Storage and timing

Scratch counts array payload bytes only, excluding headers, shared inputs,
output, runtime overhead and allocator effects. Materialized uses
4 * Hq * N * (P + N) bytes. Tiled uses
4 * (Bq * Bk + Bq * D + 2 * Bq) bytes, with tile sizes capped to actual
dimensions. Scratch is reused across heads. Both write the same
4 * Hq * N * D output bytes. Input K/V are not copied or concatenated.

For N=64, P=1024, Hq=16, Hkv=8, D=128, Bq=16, Bk=64, the respective scratch
payloads are 4,456,448 and 12,416 bytes. The common output is 524,288 bytes
and the common K/V payload is 8,912,896 bytes. These are allocation
calculations for this implementation. No realistic-shape timing was taken.

The bounded workstation CPU run used the compiled managed kernel on the
Xeon W-2145, PowerShell 7.7.1, N=8, P=12, Hq=4, Hkv=2, D=8, Bq=3,
Bk=7, seed 1927. Three warmups preceded ten alternating calls per schedule.
Median materialized time was 0.19000 ms and tiled time was 0.20940 ms.
The timed boundary is one compiled static call from PowerShell with
preallocated buffers. It includes invocation overhead and excludes input
generation, validation, allocations and projections. The maximum schedule
difference was 1.1920928955078125e-7. The assembly SHA-256 was
A99D217469A814CAF270F73D908E0E6C19D8DE000C271D08DC688A87568D8198,
built with PSC 2577d5650bca068325c37fd41ebd7e52f3bb5624 from this source.
This small case reduced scratch and ran slower. It does not establish a
full-layer speedup, device memory traffic, first-tile latency, or suitability
for default lowering. The next measurement requires a realistic kernel
implementation and comparison against the actual Flow attention.
