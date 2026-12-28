# Unattended speaker acquisition

[Start-SpeakerAcquisition.ps1](Start-SpeakerAcquisition.ps1) runs a finite acquisition objective. It uses the existing stock capture operation and keeps [the observation contract](SpeakerObservations.md), including its lossless tensor representation. The accepted pilot remains independently readable. The new capture-source digests and the selected voice and thread configuration belong to a new recipe. Reuse of a committed observation is exact within its recipe.

## Select and seal an objective

Supply the existing plan CSV fields `Case,Split,Group,Components,Text`. Assign related texts to one partition. The initializer rejects duplicate case IDs, duplicate NFC and whitespace-normalized text, and a named group spanning partitions. It ranks each candidate by the SHA-256 of the selection seed, case ID and normalized text, and takes the requested count in each partition. The selected rows, limits, voice order, original candidate plan hash and exact acquisition source pins are sealed before any capture. A second initialization needs a fresh root.

Use a PowerShell data file with this shape. This example selects 100 inputs and therefore needs an approved candidate plan with at least the stated partition counts.

```powershell
@{
    Purpose = 'Acquire matched US English speaker conditioning'
    SelectionSeed = 'kokoroku-speaker-workstation-v1'
    SplitCounts = @{ train = 70; development = 15; withheld = 15 }
    Voices = @('af_heart', 'am_michael', 'af_bella')
    FixedClock = $true
    MaxWorkers = 2
    Threads = 4
    MaxWorkerMiB = 6144
    MaxStageMiB = 512
    MaxEvidenceMiB = 4096
    MinFreeMiB = 8192
    MaxPhones = 220
}
```

The verified pack catalog supports any subset of these three names. Fixed-clock objectives put Heart first. A plan row with `Components=true` adds the existing two single-component comparisons for each alternate in a fixed-clock objective. `FixedClock=$false` captures natural comparisons only. The objective's `MaxPhones` guards the output of the pinned phonemizer. Input text also has a 4,096 UTF-16 code unit limit. Individual observed tensors are limited to 16 million elements and 64 MiB, including digest-only stages.

## Launch and control

Pin Windows x64 PowerShell 7.7.1 and use the accepted Windows package and stock renderer. The input repository needs the cached original checkpoint, config and voice packs at their pinned model revision. Use a local writable filesystem that supports exclusive file sharing and same-volume atomic rename. The acquisition command accepts absolute paths and does not need a particular working directory.

```powershell
$launch = 'C:/Dev/Kokoroku-native-voices/student/Start-SpeakerAcquisition.ps1'
$root = 'D:/KokorokuEvidence/speaker-100'
& $pwsh -NoProfile -NonInteractive -File $launch -Action Initialize -Root $root `
    -Objective $objectiveFile -Plan $candidatePlan -InputRepository $inputRepository `
    -HeartPackage $verifiedWindowsDll -Renderer $verifiedStockRenderer
& $pwsh -NoProfile -NonInteractive -File $launch -Action Run -Root $root
& $pwsh -NoProfile -NonInteractive -File $launch -Action Verify -Root $root
```

`Run` starts the requested number of local workers and waits for them. Alternatively start independent processes with `-Action Worker` against the same root. The leases enforce the objective's worker limit across both entrances. `-Action Status` reports completed, remaining and failed cases, committed and staging bytes, working-set high water and aggregate worker throughput. The worker and coordinator need no terminal input or network inference. For startup after a workstation reboot, a Windows Task Scheduler action can invoke the same absolute PowerShell executable and `-NoProfile -NonInteractive -File <launch> -Action Run -Root <root>` arguments under the account that owns the assets. Register that action only for an approved objective. The Task Scheduler action is a launch procedure and was not installed during qualification.

`Pause` leaves the slot assignment and staged observations in place. An active capture stops at the next new observation boundary. `Continue` clears the pause, then `Run` or `Worker` resumes the same objective. `Cancel` drains in-flight observation work and seals the control state. A cancelled objective stays cancelled. A process termination requires no special unlock operation. Restart the same command once the interruption has ended.

The publication cap is immutable for an objective. A publication conflict, unsupported input or storage refusal gets a persistent case failure and retains that slot's evidence for inspection. A failed case is not silently overwritten or retried. For a failure that requires different inputs, caps, numerical settings or code, initialize a new objective in a separate root. A sampled memory stop pauses the objective and preserves its staged progress. Continue only when the budget can admit the case. Action `Step` is the internal child entry used by `Worker`, which supplies the private-memory monitor.

## Persistence and resource boundaries

- Each capture process owns an OS file lease for one numbered slot. A short dispatch lease guards case assignment. Only one slot can be assigned an input, even with independently launched workers. The retained assignment lets the next process find the partial case after termination. Each child processes one case, so renderer caches and managed memory have case-sized lifetimes.
- The existing capture operation writes sealed observations into that slot and verifies any reused staged record. Publication copies the verified case's reachable content-addressed blobs and metadata into `corpus`. Existing same-name content must match before reuse. Only fully written files move into view. The per-case receipt publishes last and identifies every observation and record digest. It permits staging cleanup without re-rendering.
- Under the short publication lease, a journal marks the period when file copies and the usage counter can differ. Restart reconciles the exact size of published files and discards unfinished copies when it finds a journal. A case may already have some visible verified observation references even without a case receipt. The next worker verifies staging and completes the publication idempotently.
- The published corpus has an exact file-content cap. Each numbered slot has a separate staging allowance, with 80 MiB reserved within it for one temporary tensor write and metadata. Capture also checks the volume reserve. Budget disk space for the published cap plus all slots plus the free-space reserve, and allow headroom for filesystem allocation and objective reports. Space used by unrelated processes is outside the lease.
- `MaxWorkerMiB` is a sampled private-memory stop, checked every 200 ms by its worker. It bounds the admitted workload through phone length, per-tensor and stage limits and a worker count, with a kill-and-pause response when sampling finds an overrun. This is a process monitor, so a transient allocation can exceed the threshold before the next sample. Case receipts report peak working set, which is a different measurement. Kernel-enforced memory quotas are outside this implementation.
- The receipt's worker seconds cover the successful attempt (including any staged reuse), excluding the serialized publication and early interrupted work. `status.json` adds coordinator wall time and newly published observations per run. A fresh `Verify` checks sealed plan identity, exact tensor bytes, fixed-clock and style controls, and the case receipts against the canonical record digests. Verification reads the corpus rather than trusting the progress counts.

## Approved workstation sizes

Generate one objective file per chosen size by setting the following partition counts and MiB limits. The storage projections use the earlier three-voice pilot's mix of 18 natural, 12 fixed-clock and four component observations across six inputs. A different length distribution or component rate changes the budget. Use two workers with four threads each as an initial CPU configuration, then measure on the actual workstation before increasing concurrency.

| Matched inputs | Train / development / withheld | Evidence cap, MiB | Volume reserve, MiB | Projected stored GB | Earlier host capture-only hours |
| --- | --- | ---: | ---: | ---: | ---: |
| 100 | 70 / 15 / 15 | 4,096 | 8,192 | 1.89 | 1.22 |
| 1,000 | 700 / 150 / 150 | 32,768 | 16,384 | 18.94 | 12.15 |
| 10,000 | 7,000 / 1,500 / 1,500 | 262,144 | 32,768 | 189.37 | 121.51 |

Add 1,024 MiB for two staging slots at the example limits. The capture-hour column extrapolates the existing Windows pilot's serial observation timers. It excludes new process startup, publication, full verification, interruptions and load variance. Those numbers are planning inputs, with no measurement of the Xeon workstation.

## CPU and hardware opportunities

The qualified path uses the existing lowered CLR stock kernels in ordinary Windows PowerShell. It runs FP32 tensor capture and stock arithmetic, including the predictor, decoder, generator and waveform. Process-level independence comes from the inputs, so the first hardware measurement should compare one and two workers at fixed numerical thread settings. A separate experiment can vary numerical threads. Include checkpoint loading, traced inference, hash and GZip work, and publication as separate measurements.

The local PSC roadmap identifies Kokoro's typed SIMD packing, ordered accumulation and worker kernels as donor evidence. Those seams are already visible around dense/ALBERT, recurrent and convolution calls. Verify available vector widths on the workstation and preserve ordered accumulation, tails and the existing exact CPU receipts before adopting another lowering. The PSC roadmap does not qualify a new acquisition backend.

The local DirectAI donor has historical V340L whole-stage residency tests for a different FP16 workload. Its graph-builder plan describes cut edges and typed buffer ownership, with no qualified split Kokoro graph. DirectPort provides Windows D3D12 resource and fence exchange for GPU IPC. It does not provide the numerical model. An economical GPU experiment would send disjoint complete observations to different already-resident adapters before attempting to split a single invocation. Candidate seams for a narrower experiment are batched dense or convolution stages with stable tensor shapes, measured transfer and separate FP32 replay. A GPU result would need to satisfy the same shape, style, clocks, conditioning, numeric and evidence identity checks, or be recorded under a different recipe with its own numerical qualification. The Radeon and optional Quadro have no new measurements here, and acquisition has no GPU runtime dependency.

## Qualification receipts

The available Windows x64 host was an Intel Core i7-1185G7 running PowerShell 7.7.1. Two workers with two numerical threads each selected two inputs and produced eight observations with 693 unique verified buffers. The uninterrupted run published 19,172,349 bytes of evidence for 15.75 audio seconds. Its successful case attempts totaled 123.50 worker seconds before publication, and peak case-process working set was 2,396,192,768 bytes. These are bounded sample measurements under local load. [Uninterrupted run](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/cpu-run.log) · [CPU verification](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/cpu-verify.log)

- Two separately launched workers held distinct case assignments concurrently. Killing a capture child left two sealed staging records. A pause prevented further publication. Continuation reused both records and produced the same eight record digests as the uninterrupted run. A completed rerun published zero records. [Termination, pause, continuation and exact reuse](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/restart-final.log) · [Final verification](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/final-verify.log)
- A separate test killed a publisher with its journal present and before its case receipt. Restart accounted for exactly 6,136,962 published bytes and verified the three records. An injected corrupt destination blob blocked publication and retained the original bytes and failure record. [Publication restart and conflict](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/publication.log)
- Reversing candidate order preserved the selected cases. A 1 MiB publication cap blocked a complete staged case. A 64 MiB sampled private-memory cap paused capture before publication. Cancellation persisted across process exit and refused continuation. [Selection, storage and cancellation](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/limits.log) · [Persistent memory-stop receipt](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/memory-final.log)
- The original three-voice pilot still verified all 34 observations and 3,041 buffers. The six Student cases passed all 30 comparisons again. The shipping launcher, package, renderer sources and compiled Student identity remained on the accepted baseline. [Original corpus verification](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/accepted-corpus-verify.log) · [Heart regression](C:/Dev/Kokoroku-Heart-release-assets/unattended-acquisition/heart-regression.log)

Qualification covered local process termination and restart. Power-loss recovery, network shares, workstation performance and alternative GPU execution remain unqualified. The workstation objectives were not launched.
