# Bank switching on the phone: the logs of December 29, 2026

**A record of a stopped experiment.** The code is not in main. It is at commit `ba2b64a` (tag `archive/fix/bank-switch-predicates-20261230`). The earlier qualification is in [bank-switch-qualification-20261230.md](../bank-switch-qualification-20261230.md).

The question was whether the phone can map the next weights while the matrix unit still works on the last ones, in one session. It was not answered: the first overlapping map came back in 1.264 ms, but the chip never acknowledged it, so the test stopped before a second swap.

What the logs do show, on a OnePlus 11:

- 2 GiB of weights mapped at once and read by the matrix unit. Mapping 3 GiB failed with code 14 (`simultaneous-limit.txt`, `window-only-limit.txt`).
- A second session in the same process was refused with code 20 (`reservation.txt`, `reservation-final.txt`).
- 43 calls over 256 MiB each, every output right. The two warm-up calls took about 0.9 s each, with the copies of weights and output.

## The overlap test

The overlap test allocates two distinct 256 MiB DMA-BUFs and two 128 MiB output buffers. Each weight bank repeats a bank-specific 1 MiB template of 64 distinct 16 KiB panels. The test checks every output byte but cannot distinguish offsets separated by 1 MiB. A separate scalar oracle supplies the expected output. The host compares every byte, including low bytes, after each invocation.

One owned app process opens one CDSP handle. The baseline keeps bank A mapped. Both arms use two output slots, one warmup and 41 measured invocations with identical byte counts, output poisoning, verification and dispatch scheduling. The overlap arm alternates banks and attempts 40 map operations after the DSP has published completion of its first HMX panel. The DSP acknowledges the host's map return before a subsequent panel and records the remaining panel count. If the map returns after the loop ends, the test stops. The previous mapping is released after its invocation completes. No host copy occurs between banks. Each HMX panel is staged from DDR into VTCM and its output is copied back to DDR. Those transfers are separate from host bank switching.

The handshake proves an HMX workload was in flight during the map call. It does not measure hardware busy cycles. DSP gaps span one loop's end through the next loop's start and include resource lifecycle, output publication, host dispatch, poisoning, verification and unmapping as applicable. Wall bandwidth counts logical weight bytes per arm divided by elapsed wall seconds, in decimal GB/s. It includes host validation and excludes allocation, initial mapping and warmups. Raw receipts include map entry and return host ticks, DSP handshake ticks, remaining panels, and individual DSP gaps. The two clocks are not directly compared.

## What it gave

The tested source was commit `5cfe5963e25a4e34cbe427209f92cddbb782b612`, with PSC `5fbc75ed1c36df97d82cbd38c33d472a4b1ef828`. The emitted ELF SHA-256 was `4674835B2B5CC1CBD8F96826CE8E8DB5D357FC607250B332A8F9E0B674FAD502`. The exact staged artifact hashes and device receipt are in `overlap-manifest.txt` and `overlap-device.txt`.

The OnePlus 11 reported SM8550, kernel `5.15.223-ga3039b28d0a9`, release property 17, security patch 2026-11-01, and 15,504,312 KiB total memory. The run verified 41 resident baseline invocations and two warmups. Each consumed 256 MiB and checked 67,108,864 output elements. The total was 2,885,681,152 elements and 5,771,362,304 output bytes. Bank A was computationally verified. Both 256 MiB buffers were allocated, and both window unmaps succeeded. Bank B was never computationally verified.

The first map returned in 1.264 ms. The DSP recorded start `5823035736447`, end `5823053003106`, acknowledgement zero and zero remaining panels. The test stopped before a second swap. This establishes a missing acknowledgement, with insufficient evidence to determine whether the map blocked or the DSP failed to observe the host signal. The map duration alone cannot establish overlap. The first overlap invocation passed resource telemetry, but its output was not verified. The 40-swap target and overlapping throughput remain unproven.

The two warmup DSP intervals were 0.892516 s and 0.901313 s, corresponding to 0.300763 and 0.297827 decimal GB/s of logical weight traffic over the measured loop. The first overlap loop lasted 0.899305 s. These intervals include staging and output work. The stopped run did not emit the aggregate baseline wall time, overlap wall time, DSP gap distribution or a throughput ratio. No values for those metrics can be recovered from the receipt.

Initial and final available memory were 9,993,424 and 10,091,600 KiB. The minimum sampled value was 8,893,172 KiB. Thermal status stayed 0 across 19 samples. Both window unmaps, four shared unmaps and session close returned 0. The app paths were clear, the original ADB owner remained, and cleanup reported no failure. No further phone run was performed.

## Earlier runs

This folder also holds earlier results from the broader qualification. Historical runs reported 2 GiB of simultaneously mapped HMX-traversed weights and a failed 3 GiB mapping with rc 14. The failure does not establish an exact firmware limit or a specific DSP/IOMMU cause. An earlier copy control traversed approximately 6.799 GB using a permanently mapped destination and physical host copies. It does not establish no-copy access at that size. Earlier independent-session reservation returned rc 20, and two entry points shared one default domain. Independent CDSP address spaces remain unproven.

Historical device receipts used a duplicate native C-runtime binding that failed the source policy. Their exact tested snapshot was retained locally and was not published. Other historical receipts predate the current source. Treat them as historical observations, not verification of this revision. Some historical scaled tests used a digest and an exact first-crouton check, which can miss other collisions. The overlap test checks complete output bytes against the scalar oracle.

## The repair that never ran

The prior overlap build published the start on the wrong path and skipped the first acknowledgement when the acknowledgement word was zero. The repaired build publishes once when the remaining count equals 16,383 and records the first nonzero host flag only while the acknowledgement word is zero. The loop count decreases after each HMX panel. A flag arriving after the last panel cannot be acknowledged.

The repaired build passed a check of its encoded steps on a PC (`handshake-host.txt`). It has not run on a phone.
