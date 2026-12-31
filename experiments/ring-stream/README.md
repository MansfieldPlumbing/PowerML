# Ring stream: a COPYING BASELINE only

**Status: stopped. This is not a design to build on.** The owner requires that weights are never copied, and this ring copies every byte into a registered slot. It is kept as a measured baseline for what copying costs, and nothing else.

One Hexagon V73 session on an SM8550 phone registered four slots of 64 MiB and a mailbox of 64 KiB once (268,500,992 bytes, 64 KiB over 256 MiB) and streamed 48 slots (3,221,225,472 bytes) through them in one long call. The chip moved each slot to fast memory by DMA and digested it. The PC worked out every digest on its own.

## Measured (December 31, 2026)

| Fed from | Pass | GB/s | Call wall ms | Host source ms | Host copy ms | Chip waited for a slot ms | Waited for DMA ms | Digest ms | Digests right |
|---|---|---|---|---|---|---|---|---|---|
| memory | 1 (cold) | 10.36 | 311.0 | 0 | 282.1 | 184.4 | 3.2 | 109.1 | 48/48 |
| memory | 2 | 11.79 | 273.2 | 0 | 255.9 | 153.8 | 3.2 | 109.1 | 48/48 |
| memory | 3 | 11.81 | 272.7 | 0 | 255.1 | 154.5 | 3.1 | 109.1 | 48/48 |
| file | 1 | 3.99 | 808.3 | 562.5 | 216.0 | 681.2 | 3.2 | 109.1 | 48/48 |
| file | 2 | 4.02 | 801.5 | 596.4 | 186.4 | 681.3 | 3.0 | 109.1 | 48/48 |
| file | 3 | 4.19 | 768.5 | 550.0 | 202.5 | 650.8 | 3.0 | 109.1 | 48/48 |

- The host never waited for a free slot; the chip waited for the host.
- "File" is very likely the page cache: the 3 GiB file was written just before (2.4 s), and Cached rose by about 3 GiB. No cold storage read was measured.
- DMA and digest overlap, so the chip's DMA rate alone was not measured.
- DSP clock 1401.6 MHz. Thermal status 0, battery 36.4 C, nsp0 39.4 C before and after. Available memory about 9.5 to 10.2 GB.
- Giving up, tried once each: with the host filling nothing from slot 5 the chip returned after 5 s with state 2 and 5 consumed; with the abort flag it returned with state 4 and 5 consumed. The DMA time limit and the host's two limits were not exercised.
- After every run the app's 18 files matched their hashes from before.
- The table's run was made before `-GiveUp` was added; without it the job does the same.

Library SHA-256 `1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02`, PSC.ps1 SHA-256 `A017FEFEC1AE7BEBE16A7DA4AAFCEAA0E443F5956C4AB4A2F03EF20948C75894`.

## Reuse check

| Taken | From |
|---|---|
| Phone wrapper, DMA send, wait and idle, zero kernel, session and map calls | branch `bonsai-phone-test` at `04379280` (`yue2/phone-test/LowBit.Common.ps1`, `bonsai/phone-test/`) |
| Runner, used unchanged, taken out with `git archive` | `tools/Invoke-GeneratorTailProbe.ps1` at the same commit |
| Mailbox protocol and bounded wait | `src/jobs/Kokoro.Generator60x16Run.ps1` (`-InputRingMailbox`) |
| `StepList`, packets, library writer, compiler | PSC (`transfer/hexagon-kernels/Kernels.ps1`, `Hexagon` faculty) |

New here: the digest kernel, the slot loop, the host's producer and the PC's digest. The runner's harness binds `setenv` natively, which policy forbids in the canonical path; it was used as it is and nothing of that binding is in this folder.

## Run

```powershell
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root>
```
