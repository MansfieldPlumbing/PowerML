# Synthetic CDSP bank-switch qualification

**A record.** The code is not in main; it is at commit `de09d07`.

This experiment tests addressability and HMX consumption of synthetic weights. It does not implement model inference. The results below distinguish the FastRPC session, mapped backing and output verification boundaries.

## Device and conditions

The device reported `SM8550`, model `CPH2451`, Android 17, security patch `2026-11-01`, kernel `5.15.223-ga3039b28d0a9` and build fingerprint `OnePlus/CPH2449EEA/OP594DL1:16/TP1A.220905.001/T.R4T3.3b5d87c-159204d-16035e1:user/release-keys`. The executable targeted Hexagon V73 and used the existing FastRPC binding and PSC Hexagon emitter. Successful HMX telemetry qualifies that target path. The firmware's full mapping API inventory was not established.

For receipt 11, `/proc/meminfo` reported 15,504,312 KiB total and 9,234,916 KiB available before the test, approximately 14.786 GiB and 8.807 GiB respectively. Afterward it reported 9,285,112 KiB available. Thermal status was 0 before and after. These are snapshots and do not measure peak pressure or temperature.

## Mechanisms

| Mechanism | Observed evidence | Result and limits |
| --- | --- | --- |
| Select an already mapped backing in one session | Receipts 6, 9, 10 and 11 select distinct allocations and return to bank 0 without another host map or upload in the invocation loop. | Verified at small sizes. Receipt 11 checks two 1 MiB banks and a deliberately altered control. This does not exceed a single DSP address space. |
| Separate persistent CDSP sessions | Session query and reservation were attempted in the installed FastRPC implementation. `GET_EFFECTIVE_DOMAIN_ID` and `RESERVE_NEW_SESSION` returned 20 in their respective probes. | No independent second session was established. Three and four persistent sessions remain untested. The pinned header describes these requests, but firmware support must be established empirically. |
| Unmap and map another allocation | Each test allocates and maps backing before invoking the kernel. Reported unmaps returned 0. | Mapping lifecycle observed. A repeated window remap was not established by receipts 6–11. Its switch cost and address reuse are unmeasured. |
| Fixed DSP virtual address | `remote_mem_map` returned addresses to the caller. | No fixed-address replacement demonstrated. A returned address does not establish fixed-VA support. |
| Host IOMMU mapping lifetime | The existing FastRPC allocation and map APIs were used. | Kernel IOMMU map/unmap events were not observed independently. Host IOMMU retention and reacquisition costs remain unknown. |
| Copy into a reusable buffer | The host populates each allocation once; the batched native kernel stages panels into VTCM for HMX. | No host upload or host copy occurs in the small bank-selection loop. DSP DDR-to-VTCM staging still occurs and must be included in traversal time. A reusable-buffer copy alternative was not benchmarked. |
| Compute resource acquisition | Receipts report successful power, HVX and HMX return codes and 262,144 VTCM bytes, with release in the existing job body. | Resources are acquired and released as part of each invocation. Independent VTCM/HMX/HVX release and reacquisition were not isolated. |

The session-control experiment used FastRPC header revision `d247519650fe5cb16de6c78edaa95bcc4be25073`. The pinned source describes reserve, effective-domain query, URI generation and domain close. Domain close closes all handles in that domain, so the helper restricts it to an exclusively reserved nondefault session. A failed open can leave a reservation until process teardown if scoped close fails.

## Verification and measurements

The native workload uses the existing 128-channel pointwise HMX kernel. Each 16 KiB weight batch contains eight 2 KiB panels. Activation inputs select one row per 32-channel block. The scalar reference calculates expected values from logical coordinates. Small tests check every output. The batched digest sums every 32-bit output word and its running sum modulo 2^32. The digest is an error detector, and distinct incorrect outputs can collide. Receipt 11 deliberately changed one weight and detected one digest mismatch.

| Receipt | Weight coverage | Observed result |
| --- | --- | --- |
| 6 | Two 16 KiB allocations | 0→1→0 and four individual input blocks for each bank passed, with 4,096 outputs per invocation. |
| 9 | Two 1 MiB allocations | 0→1→0 passed, 262,144 outputs per invocation. |
| 10 | Two 16 KiB allocations | Both banks and individual blocks passed. Low output bytes were zero in the sampled output. |
| 11 | Two 1 MiB banks plus one 1 MiB corrupted control | The two banks and return to bank 0 passed. The deliberately changed weight produced one mismatching digest. |
| 12 | Same 3 MiB allocation and control | Repeated the digest check with resource-call timing enabled. The corrupted control produced one mismatch. |

Receipt 11 host invocation times were 12.949 ms for the first call and 7.123, 6.403, 6.350 ms for subsequent calls. The latter three have median 6.403 ms, nearest-rank p95 7.123 ms and maximum 7.123 ms. This includes invocation, staging and resource management. It is not an isolated context-switch or remap latency. The corresponding region counter values were 111,046, 110,939, 106,738 and 106,676 ticks. The first call and subsequent calls used different bank/control cases, so these numbers do not establish a matched single-bank overhead.

Receipt 11 allocated and mapped each 1 MiB buffer in 13.847, 12.370 and 4.378 ms respectively. All four domain unmaps and the handle close returned 0. The existing ADB owner was retained. These timings combine allocation and mapping and do not isolate registration or transfer. There was no measured HMX traversal bandwidth beyond this workload. The physical resident footprint is at most the reported allocation size, and allocation size alone does not prove residency.

Receipt 12 instrumented the resource calls in the order shown below. The first call is cold and the other three include the corrupted control. Values are raw DSP counter ticks. The canonical HMX job describes the counter as 19.2 MHz, so one tick is approximately 52.1 ns at that documented rate. Instrumentation overhead is included.

| Resource call | First | Subsequent calls |
| --- | ---: | --- |
| Combined VTCM/HMX acquire | 1,303 | 486, 453, 435 |
| HVX lock | 14 | 14, 9, 9 |
| HMX lock | 20 | 20, 18, 18 |
| HMX unlock | 54 | 35, 32, 43 |
| HVX unlock | 24 | 20, 20, 20 |
| Combined resource release | 944 | 886, 778, 838 |

Receipt 12 invocation times were 13.547 ms first, then 7.241, 6.405 and 6.320 ms. Subsequent-call median was 6.405 ms, nearest-rank p95 and maximum 7.241 ms. These are whole-invocation costs and cannot be interpreted as isolated switching latency.

## Recommendation and outstanding qualification

Use the existing typed logical mapper to select retained backing in one session where addressable. Keep physical ownership and logical identifiers separate, and make the mapping lifetime explicit. A large-bank design needs a measured window strategy if the per-context DSP address limit prevents persistent mappings. Do not assume the documented FastRPC session controls exist on this firmware.

The staged 512 MiB, 1 GiB, 2 GiB, 3 GiB, 4 GiB, 6 GiB, approximately 6.8 GB and 8 GiB tests, 100-cycle switching, actual sustained traversal bandwidth and restored peak capacity require separate receipts. GB means 1,000,000,000 bytes and GiB means 1,073,741,824 bytes. The verified small tests do not establish the primary greater-than-4-GiB success criterion.
