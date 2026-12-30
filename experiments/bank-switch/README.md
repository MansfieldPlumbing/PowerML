# Hexagon bank switching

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

## Earlier qualification evidence

The `evidence` directory also contains earlier results from the broader qualification. Historical runs reported 2 GiB of simultaneously mapped HMX-traversed weights and a failed 3 GiB mapping with rc 14. The failure does not establish an exact firmware limit or a specific DSP/IOMMU cause. An earlier copy control traversed approximately 6.799 GB using a permanently mapped destination and physical host copies. It does not establish no-copy access at that size. Earlier independent-session reservation returned rc 20, and two entry points shared one default domain. Independent CDSP address spaces remain unproven.

Historical device receipts used a duplicate native C-runtime binding that failed the source policy. Their exact tested snapshot was retained locally and was not published. Other historical receipts predate the current source. Treat them as historical observations, not verification of this revision. Some historical scaled tests used a digest and an exact first-crouton check, which can miss other collisions. The overlap test checks complete output bytes against the scalar oracle.

The FastRPC mapping return code 14 is named `AEE_EBADPARM` in the [pinned header](https://github.com/qualcomm/fastrpc/blob/d247519650fe5cb16de6c78edaa95bcc4be25073/inc/remote.h). The [mapping implementation](https://github.com/qualcomm/fastrpc/blob/d247519650fe5cb16de6c78edaa95bcc4be25073/src/fastrpc_mem.c) translates lower-level errors. An unmap success does not prove immediate host IOMMU reclamation.
