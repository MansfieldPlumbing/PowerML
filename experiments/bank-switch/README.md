# Hexagon bank switching

**Stopped on December 30, 2026.** The chip never acknowledged the first overlapping map. Kept as source, not a pattern to copy: these builders run as scripts, which AGENTS.md no longer allows.

This isolated experiment uses PSC's V73 emitter and PowerML's HMX runner, RPCMEM, FastRPC and native binding. It does not run model inference. The host mapper tests exercise bounded logical leases and backing selection based on PSNES's mapper principles.

## Single-session overlap test

The overlap test allocates two distinct 256 MiB DMA-BUFs and two 128 MiB output buffers. Each weight bank repeats a bank-specific 1 MiB template of 64 distinct 16 KiB panels. The test checks every output byte but cannot distinguish offsets separated by 1 MiB. A separate scalar oracle supplies the expected output. The host compares every byte, including low bytes, after each invocation.

One owned app process opens one CDSP handle. The baseline keeps bank A mapped. Both arms use two output slots, one warmup and 41 measured invocations with identical byte counts, output poisoning, verification and dispatch scheduling. The overlap arm alternates banks and attempts 40 map operations after the DSP has published completion of its first HMX panel. The DSP acknowledges the host's map return before a subsequent panel and records the remaining panel count. If the map returns after the loop ends, the test stops. The previous mapping is released after its invocation completes. No host copy occurs between banks. Each HMX panel is staged from DDR into VTCM and its output is copied back to DDR. Those transfers are separate from host bank switching.

The handshake proves an HMX workload was in flight during the map call. It does not measure hardware busy cycles. DSP gaps span one loop's end through the next loop's start and include resource lifecycle, output publication, host dispatch, poisoning, verification and unmapping as applicable. Wall bandwidth counts logical weight bytes per arm divided by elapsed wall seconds, in decimal GB/s. It includes host validation and excludes allocation, initial mapping and warmups. Raw receipts include map entry and return host ticks, DSP handshake ticks, remaining panels, and individual DSP gaps. The two clocks are not directly compared.

## Reproduction

Run with PowerShell 7.7 and the existing PSC checkout. The build records the PSC revision, source hashes, data hashes and emitted ELF hash. The runner requires the existing ADB server, an idle app, at least 3 GiB available before launch, a 2 GiB reserve during execution and normal thermal status. It stages only owned files, stops its own app process and verifies cleanup. It does not restart the ADB server or change firmware. The native search path uses the existing binding in `src/runspace/KokoroGeneratorTailProbe.ps1` through its bindings-only entry. That binding is an existing recorded source-policy defect and is reused under Scott's scoped authorization.

```powershell
$test = Join-Path (Get-Location).Path 'experiments/bank-switch'
$build = Join-Path (Get-Location).Path 'build/bank-switch-overlap'
& "$test/Build-BankSwitch.ps1" -OutputDirectory $build -Blocks 16384 -Overlap
& "$test/Invoke-BankSwitch.ps1" -Library "$build/libbank_switch_probe_skel.so" -ReceiptDirectory "$build/receipt" -Overlap -TimeoutSeconds 1800
```

The `Test-BankSwitch*.ps1` files run host-only checks. They do not establish device execution. The device run is intentionally limited to one session. An unavailable async API, unsafe headroom, thermal warning, mapping error or unproven overlap stops the test.

## Observed single-run result

The tested source was commit `5cfe5963e25a4e34cbe427209f92cddbb782b612`, with PSC `5fbc75ed1c36df97d82cbd38c33d472a4b1ef828`. The emitted ELF SHA-256 was `4674835B2B5CC1CBD8F96826CE8E8DB5D357FC607250B332A8F9E0B674FAD502`. The exact staged artifact hashes and device receipt are in `../../docs/results/bank-switch-phone-20261229/overlap-manifest.txt` and `../../docs/results/bank-switch-phone-20261229/overlap-device.txt`.

The OnePlus 11 reported SM8550, kernel `5.15.223-ga3039b28d0a9`, release property 17, security patch 2026-11-01, and 15,504,312 KiB total memory. The run verified 41 resident baseline invocations and two warmups. Each consumed 256 MiB and checked 67,108,864 output elements. The total was 2,885,681,152 elements and 5,771,362,304 output bytes. Bank A was computationally verified. Both 256 MiB buffers were allocated, and both window unmaps succeeded. Bank B was never computationally verified.

The first map returned in 1.264 ms. The DSP recorded start `5823035736447`, end `5823053003106`, acknowledgement zero and zero remaining panels. The test stopped before a second swap. This establishes a missing acknowledgement, with insufficient evidence to determine whether the map blocked or the DSP failed to observe the host signal. The map duration alone cannot establish overlap. The first overlap invocation passed resource telemetry, but its output was not verified. The 40-swap target and overlapping throughput remain unproven.

The two warmup DSP intervals were 0.892516 s and 0.901313 s, corresponding to 0.300763 and 0.297827 decimal GB/s of logical weight traffic over the measured loop. The first overlap loop lasted 0.899305 s. These intervals include staging and output work. The stopped run did not emit the aggregate baseline wall time, overlap wall time, DSP gap distribution or a throughput ratio. No values for those metrics can be recovered from the receipt.

Initial and final available memory were 9,993,424 and 10,091,600 KiB. The minimum sampled value was 8,893,172 KiB. Thermal status stayed 0 across 19 samples. Both window unmaps, four shared unmaps and session close returned 0. The app paths were clear, the original ADB owner remained, and cleanup reported no failure. No further phone run was performed.

## Earlier qualification evidence

The logs are in [docs/results/bank-switch-phone-20261229](../../docs/results/bank-switch-phone-20261229/). They also hold earlier results from the broader qualification. Historical runs reported 2 GiB of simultaneously mapped HMX-traversed weights and a failed 3 GiB mapping with rc 14. The failure does not establish an exact firmware limit or a specific DSP/IOMMU cause. An earlier copy control traversed approximately 6.799 GB using a permanently mapped destination and physical host copies. It does not establish no-copy access at that size. Earlier independent-session reservation returned rc 20, and two entry points shared one default domain. Independent CDSP address spaces remain unproven.

Historical device receipts used a duplicate native C-runtime binding that failed the source policy. Their exact tested snapshot was retained locally and was not published. Other historical receipts predate the current source. Treat them as historical observations, not verification of this revision. Some historical scaled tests used a digest and an exact first-crouton check, which can miss other collisions. The overlap test checks complete output bytes against the scalar oracle.

## Handshake predicate repair

The prior overlap build published the start on the wrong path and skipped the first acknowledgement when the acknowledgement word was zero. The repaired build publishes once when the remaining count equals 16,383 and records the first nonzero host flag only while the acknowledgement word is zero. The loop count decreases after each HMX panel. A flag arriving after the last panel cannot be acknowledged.

`Test-BankSwitchHandshake.ps1` builds the ordinary overlap ELF using PSC, checks the encoded comparison and branch fields and targets, checks the loop initialization and back edge, and evaluates the two conditions at early, late, and absent flag boundaries. It also rejects a mutation of each encoded predicate. The test does not execute instructions, run HMX, or establish device overlap. The historical device receipt remains associated with its original source commit.

The repair reuses PSC's `HexagonCatalog`, `HexagonEncoder` and `HexagonLibrary` and PowerML's existing `New-KokoroHmxConvRunSteps` and bank-switch builder. No transport, mapping API, or native binding changed. The tested PSC revision is `5fbc75ed1c36df97d82cbd38c33d472a4b1ef828`. PSC main was inspected at `010036c8fb3e5ae13fe4dc05ba23926cfc12d271`, Subsystem main at `41596a8502ebee654a5964af08dac83a1a0885b3`, and Subsystem-Research main at `c0c38e24809a4a7b24d49e7225f153c65ea2680d`. The repair is based on the existing `bank-switch` revision `ad91124dbb2f642ef12dc0470f3223730e366fe9`. The host receipt is in `../../docs/results/bank-switch-phone-20261229/handshake-host.txt`.

```powershell
& ./experiments/bank-switch/Test-BankSwitchHandshake.ps1
```

The FastRPC mapping return code 14 is named `AEE_EBADPARM` in the [pinned header](https://github.com/qualcomm/fastrpc/blob/d247519650fe5cb16de6c78edaa95bcc4be25073/inc/remote.h). The [mapping implementation](https://github.com/qualcomm/fastrpc/blob/d247519650fe5cb16de6c78edaa95bcc4be25073/src/fastrpc_mem.c) translates lower-level errors. An unmap success does not prove immediate host IOMMU reclamation.
