# Ring stream: the log of Bonsai's phone experiments

This folder began as the ring described next and grew into the workshop for Bonsai on the chip: read speed, mapped weights, the joined feed-forward block, and every step of recurrent layer 0. It is a log, oldest first. **Where a heading says "NOT run on a phone", a later section may have the run.** As of January 1, 2027, on a OnePlus 11:

| Piece | On the phone | Section |
| --- | --- | --- |
| Stages 1 to 3 of layer 0: projections, taps and SiLU, recurrence | exact | "Layer 0 stages 1 to 3 on the phone" |
| Stages 4 and 5, matrix parts and input codes | exact | "Layer 0 stages 4 and 5 on the phone" |
| The feed-forward half in one call | exact, 21.0 down to 9.0 ms for 64 rows; the newer form is in [bonsai-feed](../bonsai-feed/README.md) | "The one-call MLP half on the phone" and after |
| The recurrence on four threads | exact, 8.6 ms for 64 rows | "`recallfour`" |
| Taps, `out_proj`, readout probe | exact | their own sections |
| Recurrent layer 0 joined in one call | not built | |

To run any of it, `Invoke-RingStream.ps1`. Before you write a new library here, read the top of [AGENTS.md](../../AGENTS.md).

## The copying baseline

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

Library SHA-256 `1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02`, PSC.ps1 SHA-256 `A017FEFEC1AE7BEBE16A7DA4AAFCEAA0E443F5956C4AB4A2F03EF20948C75894`. `New-RingStreamAssembly.ps1` writes the same library with a builder that PSC compiled, in about 10 s the first time and then under a second (4-core Linux cloud machine); `New-RingStreamLibrary.ps1` is the script that it replaces for a build with no switch.

## Delayed handles, no copies: they do not get past the window

`-Handles` (`RingStream.Handles.Host.ps1`): buffers are allocated and filled once in place, then registered one after another with `fastrpc_mmap(..., FASTRPC_MAP_FD_DELAYED)` in one session and kept. No call to the chip is made.

| Buffer | Registered before one is refused (code 1) | Bytes | First register ms | Release ms | Register again ms |
|---:|---:|---:|---:|---:|---:|
| 64 MiB | 37 of 96 | 2,483,027,968 | 0.6 to 3.7 | 0.4 to 0.7 | 0.50 |
| 256 MiB | 9 of 24 | 2,415,919,104 | 1.5 to 4.5 | 0.6 to 0.9 | 0.73 |
| 1024 MiB | 2 of 6 | 2,147,483,648 | about 7 to 9 | 1.7 (one reading) | not taken |

The same at every size:

- After releasing one, then after releasing **all** of them (`fastrpc_munmap` returned 0 each time), the refused buffer was still refused.
- A buffer registered before registered again at once.
- After **freeing** four buffers, the refused one went in.
- `FASTRPC_MAP_FD_NOMAP` (16) was refused (code 1) even with nothing registered.

So registering takes address space at once, delayed or not, and releasing does not give it back while the buffer lives. Rotating registration with every allocation kept cannot get further either. A published copy of the driver for this chip family (LineageOS `android_kernel_qcom_sm8550`, `drivers/char/adsprpc.c`, `fastrpc_mmap_create`) sets `DMA_ATTR_DELAYED_UNMAP` for every ordinary buffer it maps, which fits; it has not been shown that the phone's build is the same. Its `NOMAP` branch asks for a buffer in one physical piece, which these are not.

### The chip's side, and other ways in

- `-Handles -Probe`: the chip calls `HAP_mmap` on file numbers. With nothing registered none of 24 mapped. The 9 registered ones mapped (about 0.02 ms each), their first words were right, and `HAP_munmap` answered 0. After that and the host's release, the tenth was still refused.
- `rpcmem_alloc` with flags 1 (cached, what llama.cpp asks for) stops at the same 9. The phone's library does not export `rpcmem_alloc2`. All 24 buffers allocate, so allocation is not the limit.
- A second session in the same process: the reservation (request 13) answered 20, and opening `_session=1` anyway answered -1.

### Three arenas in three processes, one loader
\n**The two scripts of this section are no longer here.** `RingStream.Children.Host.ps1` and the program of `New-RingChild.ps1` handed file numbers over a socket through the C runtime, which this repository does not bind. The numbers below were measured with them at commit `5d3de8ce`, where they still are; the same holds for `-VtcmPass` further down and for the `heap` way of `-Alloc`.

`-Arenas 3 -Buffers 8 -BufferMB 256` (`RingStream.Children.Host.ps1`, `New-RingChild.ps1`): the app process allocated all 24 buffers and filled them once, mapped its own 8 for the chip as delayed handles, and started two children (`/system/bin/linker64` on a PSC-built program in the app's files). Each child was handed the file numbers of its 8 buffers over a socket (SCM_RIGHTS), mapped them in a FastRPC session of its own, and kept them.

- **All 6 GiB were mapped at once**, one window per process, and every arena's digests were right: 96 of 96 quarter digests, worked out on the PC from the byte pattern. A child registers a buffer another process allocated, and its chip session sees the loader's bytes.
- A child was then killed and a new one handed the same file numbers: 32 of 32 right again, 265 ms from the kill to the last digest, nothing loaded again.
- Loading (writing the pattern into 6 GiB) took 0.5 to 0.8 s; a child was ready 0.15 to 0.22 s after its start. About 4.1 GiB stayed free.
- Android ending child processes of an app was not provoked, and was not watched for beyond these seconds.

`rpcmem_alloc` was enough; `/dev/dma_heap` was not needed. Every run left the app's 18 files as they were.

## DMA read speed from mapped weights into fast memory

`-Read -Buffers 8 -Passes 5` (`RingStream.Read.Host.ps1`, the library's `-Dma` mode). One arena: 8 buffers of 256 MiB (2 GiB) mapped as delayed handles. Each engine is a QuRT thread with its own user DMA queue, moving its part of the set in order, 2 MiB a transfer (two chained descriptors, `PowerML.DmaCopy.ps1`), one transfer in flight, into its own 2 MiB of VTCM. Time is from the first thread's start to the last one's end; thread creation is outside it. Buffers were allocated, filled and mapped anew for each engine count.

| Engines | Cold pass (first read through a new mapping) | Warm passes 2 to 5 |
|---|---|---|
| 1 | 47.6 GB/s | 47.5 to 47.8 GB/s |
| 2 | 49.3 GB/s | 49.3 to 49.5 GB/s |
| 4 | 49.2 GB/s | 48.0 to 48.9 GB/s |

One engine nearly reaches what four do, and there is no cold penalty to speak of. Core clock read from the chip's cycle counter: 1,402 MHz (the runner's wrapper's vote; none added). `nsp0` 39.4 C and battery 35.4 C before and after, thermal status 0. Each engine's sum of three words per 2 MiB chunk matched the PC's; the rest of the bytes moved were not compared. The whole measurement is under 1.5 s of reading, so this is not a thermal soak.

## Reuse check

| Taken | From |
|---|---|
| Phone wrapper, DMA send, wait and idle, zero kernel, session and map calls | branch `bonsai-phone-test` at `04379280` (`yue2/phone-test/LowBit.Common.ps1`, `bonsai/phone-test/`) |
| Runner, used unchanged, taken out with `git archive` | `tools/Invoke-GeneratorTailProbe.ps1` at the same commit |
| Mailbox protocol and bounded wait | `src/jobs/Kokoro.Generator60x16Run.ps1` (`-InputRingMailbox`) |
| `StepList`, packets, library writer, compiler | PSC (`transfer/hexagon-kernels/Kernels.ps1`, `Hexagon` faculty) |

New here: the digest kernel, the slot loop, the host's producer and the PC's digest. The runner's harness binds `setenv` natively, which policy forbids in the canonical path; it was used as it is and nothing of that binding is in this folder.

## Run

Once for each new `PSC.ps1`, before the fixtures and the libraries, and again for a fresh checkout:

```powershell
./experiments/ring-stream/Use-BuiltFaculties.ps1 -Psc ../PSC/PSC.ps1 -Checkout .
```

It builds the parts of PSC that they need and puts them where every builder looks, older commits too (`-Checkout <folder>`). From nothing that took 250 s, and 115 s with PSC 139. Each library then takes about 2 s and the feed-forward fixtures 4 s, where one library alone took 265 s before, 263 of them PSC's own parts. Same bytes: 20 libraries built both ways. Measured January 1, 2027, four cores in the cloud, Linux; not timed on Windows.

```powershell
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root>
```

### Other phones, and Qualcomm's Device Cloud. NOT run on any of them yet

`-Soc` names the chip (SM8550 if left out); the libraries stay Hexagon V73 ones, and whether a newer chip runs them is what such a run finds out. The Razr+ 2024 (SM8635) has 4 MiB of fast memory: it takes `-Hmx` (32 tiles in place of 96) and `-Check`, with `-Vtcm 4194304`, and a library that needs more refuses to be built.

A cloud phone is reached with `-CloudPort <port>` in place of the three ADB arguments: the local port of the SSH tunnel that the session's Connect dialog shows. That tunnel ends at an ADB server, which platform-tools' client does not speak to; `device-cloud/adb.ps1` does, with no adb.exe. It also sets `/data` to 771 before each `run-as`, which those phones need. It has run against a pretend server on a PC only. The Kokoro app has to be installed and opened once:

```powershell
./experiments/ring-stream/device-cloud/adb.ps1 install <the debuggable Kokoro apk> -Port <port>
./experiments/ring-stream/Invoke-RingStream.ps1 -CloudPort <port> -Soc SM8650 -Hmx
```

## The 64-row gate projection, timed (before any pipelining)

The verified block of `experiment/bonsai-resident-projection-20261231` (`7afd4459`), its own emission with a repeat count, marks and clock votes added by exact text edits (`New-GateTimingLibraries.ps1`, run by `Invoke-RingStream.ps1 -Gate`). PSC: `feat/hexagon-program-faculty-20261231` at `79cb8a8`, because current PSC main has no `HexagonExecution` faculty. 20 warm calls a build on the OnePlus 11; the output was the verified run's in 21 of 21 calls for all six builds; the 18 app files were as before afterwards.

**HMX is busy 0.6 % of the call** (turbo; 0.8 % with the highest votes). While it is idle: vector work 94 %, DMA 2 %, handoff and setup 3 %.

| | Turbo (1,402 MHz) | Highest votes (1,478 MHz) |
|---|---|---|
| One block on the chip | 2.28 ms | 2.18 ms |
| A block, 8 to a call | 2.21 ms | 2.09 ms |
| Fixed per call | 0.07 ms | 0.07 ms |

One block, from the marks (turbo): float rescale on one thread 2.18 ms (10 calls); DMA 0.055 ms (551,936 bytes, 53 copies); unpack 0.018 ms; HMX 0.014 ms (40 calls, each with its barrier); add and twins 0.015 ms. The other threads wait on the rescale thread. One of the highest votes returned -1, and the HMX clock could not be read (-3).

For scale: 10.5 million multiplies in 15 us is 0.7 TMAC/s; `yue2/phone-test/low-bit/README.md` measured 2-bit weights loaded by the matrix unit itself at about 16 TMAC/s from VTCM.

Estimate from this one block, not a measurement: 52.48 million scale quartets are 164,000 such blocks, about 360 s for one 64-row pass (0.18 tokens/s), about the same at 32, 128 or 256 rows because the rescale grows with the rows. The matrix time alone would be about 2.3 s, and 6.7 GB of weights at 49 GB/s about 0.14 s.

## A long matrix run over 2-bit weights

`Invoke-RingStream.ps1 -Hmx` (`New-HmxRunLibrary.ps1`): the matrix unit loads 2-bit weights itself, and an output tile's sums stay in the unit over all 5,120 inputs (160 multiplies) before they are read out. 96 tiles, 3,932,160 bytes of weights, in VTCM; core 1,402 MHz; 10 warm calls a case on the OnePlus 11. The weights were random codes, not Bonsai's (the time does not depend on the values). Sums of tiles 0, 47 and 95 were checked against plain arithmetic: none wrong. The 18 app files were as before afterwards.

The timed loop is matrix work only (it was 68 % of the whole call; the rest copies weights in and sums out).

| Rows | A pass over the 96 tiles | A row |
|---|---|---|
| 1 | 63.0 us | 63.0 us |
| 32 | 63.1 us | 1.97 us |
| 64 | 63.2 us (15.9 TMAC/s) | 0.99 us |
| 128, both groups on each tile in turn | 126.6 us | 0.99 us |
| 128, two 64-row jobs back to back | 126.3 us | 0.99 us |

A multiply takes 64 rows whether or not they are used. 128 rows are two multiplies, so two 64-row jobs cost the same and keep the working buffers 64 rows wide (320 KB of activations and 8 KB of sums a tile, against 640 KB and 16 KB).

## The rescale spread over the four vector threads

The verified rescale is scalar FP32 on one thread. Variant `w` gives each batch's rescale four calls, a quarter of the folds each, so the planner spreads them over the four vector threads; same instructions, same results. The output was the verified one in 21 of 21 calls. One block on the chip: 2.28 ms before, 0.99 ms after (turbo); 4 blocks in one call 3.69 ms. HMX is busy 1.4 % of the call; the four threads are in the rescale about 0.86 ms each.

### Packed HVX float: fast, not the same numbers, not adopted

- PSC's words for `vmpy-sf`, `vadd-sf` and `vsub-sf` agree with LLVM's table of Hexagon instructions, where they stand under the IEEE float feature. On this V73 they left zeros. Another session's reading of the V73 manual is that it documents only QFloat arithmetic there (not checked here).
- Variants `p` (one call a batch) and `q` (four): `v29.sf = v6.w` (the V73 int32 to FP32 conversion, which PSC's catalog does not have; the script writes its word into the finished library), then `vmpy` and `vadd` to qf32, each converted back to FP32.
- The conversion alone is exact: variants `cv` and `cs` gave the same 2,048 values. (The earlier run's wrong conversion was built from QFloat adds.)
- The multiply and add are not: **1,658 of 2,048 outputs differ** from the verified run, at most 2,816 float steps, 8.9e-8 absolute, 1.9e-4 relative. The same in all of `p1`, `p8`, `p1m`, `q1`, `q4`, `q1m`.

| One block on the chip, turbo | ms | HMX busy | Output |
|---|---:|---:|---|
| scalar, one thread (verified) | 2.280 | 0.6% | exact |
| scalar, four threads | 0.990 | 1.4% | exact |
| packed, one thread | 0.121 | 12.2% | 1,658 differ |
| packed, four threads | 0.124 | 12.2% | 1,658 differ |

The exact four-thread form stays. Using the packed one, building IEEE rounding from integer vector instructions, or moving to an integer rescale are open; the first and last change numbers and need the owner's decision. Only the one verified input was compared.

## Bytes per second with caches and votes

2 GiB read into VTCM, user DMA, 2 engines, warm, sums right in every case. One library to a run.

| Source L2 bypass | Bus vote | GB/s |
|---|---|---|
| on | wrapper only | 49.2 |
| on | bus max | 49.5 |
| off | wrapper only | 26.2 |
| off | bus max | 26.2 |

Destination bypass off: 49.4. CPU-cached buffers instead of uncached: 49.2. No way for the app to leave out the system-level cache was found or tried.

## Layer 0's MLP slice: real weights in the matrix unit's order, three products

`New-MlpSlice.ps1` takes the first 1,024 rows of `ffn_gate` and `ffn_up` (all 5,120 inputs) and every row of `ffn_down` (its first 1,024 inputs) from the affine2 safetensors file (SHA-256 `5AD74AF0...38E5AE`, the one PowerML's `experiments/bonsai-ptq` records), repacks them into the matrix unit's 2-bit order, and works out the expected sums from the GGUF file's own blocks with a separate decoder. `Invoke-RingStream.ps1 -Mlp <folder> -Slice gateup|down` runs them on the chip with 64 rows a group, one weight load a call, 1 to as many groups as fit beside the weights in 8 MiB. The model files stay where they are; nothing of them is in the repository.

**This is not the depth-first slice.** The activations are random bytes, the two runs are not connected, and only the raw sums are made: no scales, biases, transforms, SiLU or quantization.

| Run | Groups | Matrix ms | Call ms | Matrix share | Call ms a group | Wrong sums |
|---|---:|---:|---:|---:|---:|---:|
| gate and up | 1 | 0.043 | 5.57 | 0.8% | 5.57 | 0 of 131,072 |
| | 2 | 0.086 | 8.21 | 1.0% | 4.10 | not read back |
| | 4 | 0.170 | 13.40 | 1.3% | 3.35 | not read back |
| | 6 | 0.255 | 18.47 | 1.4% | 3.08 | 0 of 786,432 |
| down | 1 | 0.028 | 7.13 | 0.4% | 7.13 | 0 of 327,680 |
| | 2 | 0.058 | 12.74 | 0.5% | 6.37 | not read back |
| | 4 | 0.110 | 23.88 | 0.5% | 5.97 | not read back |
| | 5 | 0.137 | 29.51 | 0.5% | 5.90 | 0 of 1,638,400 |

The matrix unit multiplies at 15.4 to 15.8 TMAC/s (gate and up) and 11.5 to 12.3 (down). The rest of each call is the job's own `memcpy` of weights, activations and output planes through the processor, one after the other; it uses no DMA and overlaps nothing. So these shares say what this test job waits for, not what a pipelined slice would.

## The packed rescale after 8-bit quantization

The verified block's activations are real ones (rotated activations of 64 rows from two documents, from the replay `experiments/bonsai-resident` pins), its weights the real gate slice. The pages of `t1` (exact) and `p1` (packed) were quantized on the PC by rows of 32 outputs, symmetric 8 bits, peak / 127, ties to even. Tolerance set before computing it: no code may change. **0 of 2,048 codes changed.** This is the gate's rescale output; the model quantizes later, after SiLU times up and the transform, which this did not test. The float differences above had been seen before this rule was set.

### The same three products with DMA and no processor copy

`-Dma`: the chip's user DMA (L2 bypass both ways) brings the tables and the activations, then one tile's weights while the tile before it is multiplied, and takes each tile's sums out while the next is multiplied. Weights and sums pass through two-place rings in fast memory; the activations of all the groups stay. One chain of four descriptors. Every group of a tile runs before the next tile, so one load of a tile's weights serves them all. One thread; no vector work in this job. All sums against the GGUF blocks were right at 1 group and at the most (24 for gate and up, 16 for down, capped there to keep the read-back small). No transfer was lost.

| Run | Groups a weight load | Call ms | Call ms a group | Matrix busy | Waited: weights | place for sums | first transfers | last sums | asking and the rest |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| gate and up | 1 | 0.150 | 0.150 | 33.8% | 13.5% | 15.7% | 10.3% | 0.7% | 26.0% |
| | 6 | 0.404 | 0.067 | 64.7% | 7.6% | 4.0% | 12.5% | 0.4% | 10.8% |
| | 16 | 0.904 | 0.056 | 75.9% | 3.8% | 1.7% | 13.1% | 0.4% | 5.1% |
| | 24 | 1.309 | 0.055 | 78.3% | 3.5% | 1.1% | 13.4% | 0.4% | 3.3% |
| down | 1 | 0.257 | 0.257 | 16.7% | 31.9% | 14.0% | 2.9% | 0.3% | 34.1% |
| | 6 | 0.395 | 0.066 | 44.6% | 16.5% | 9.2% | 3.8% | 0.4% | 25.4% |
| | 16 | 0.693 | 0.043 | 64.0% | 10.6% | 5.7% | 4.4% | 0.4% | 14.9% |

Against the `memcpy` job: 6 groups of gate and up went from 18.47 ms to 0.40 ms. "First transfers" is the wait for the tables, all the activations and the first tile's weights before anything can multiply; a pipeline that keeps state in fast memory would not pay it each time. The sums here leave fast memory as 32-bit values, which a real slice would not send out: it would requantize or add them in place.

## Fast memory between the processes: it does not pass

`-Arenas 3 -VtcmPass`: each call takes all 8 MiB of fast memory and gives it back when it returns. The app and its two children take turns: one call fills fast memory by DMA from a shared buffer, a later call reads it out by DMA into another.

- **Nothing is left over.** In 13 hand-overs (app to child, child to child, child to app, the same process again, once after 200 ms) every 4 KiB page read back as 0. That holds even for two calls of one process.
- The check of the transfers themselves, fill and read out inside one call, gave all 2,048 pages right in each of the three processes.
- Fast memory stood at the same address in all three.
- So handing state from arena to arena goes through shared DDR: 8 MiB in took 0.164 ms and out 0.170 ms of DMA (about 50 GB/s). An empty call by the app, taking and giving back fast memory, took 0.44 ms on the host (median of 20); the children's calls were not timed, and the gaps between processes include the test's own signalling through pipes.
- Not tried: one long call that keeps fast memory, and two arenas holding parts of it at once. Whether it is cleared when given back or when taken is not known.

### How long a handover takes

`New-Handover.ps1`, `RingStream.Handover.Host.ps1`, `Test-Handover.ps1`. Three arenas, each a process with a session of its own, pass one shared buffer round: 64 rows of 5,120 numbers, 1,310,720 bytes. In its turn an arena reads them into fast memory by DMA, makes each word 3 x + 65,537 (arena + 1), writes them back by DMA and gives the next arena its turn. At the end every word has to be what that many turns make of it, so a turn that was lost, doubled or read too early shows.

| `-Forms` | How an arena takes its turn | Fast memory in a turn |
|---|---|---|
| 0 | the processor looks for the word, then calls; the wrapper takes everything and gives it back | 8 MiB |
| 1 | one call for all turns; the chip's thread looks for the word; fast memory is held without the matrix unit's context, which is asked for and given back each turn | 2 MiB of its own, kept |
| 2 | one call for all turns, and fast memory too is taken and given back each turn, on the chip | 8 MiB |
| 3 | the control: form 2, but an arena looks for its word without dropping its cached copy first | 8 MiB |

**A handover** is the time from the last byte written back to the next arena having all it needs to start reading. The two DMA copies stand beside it, as `in` and `out`.

**The first version stopped on the OnePlus 11 (1c186ea, 2027-01-01, 100 turns an arena), and why.** Turns 2,2,1 in form 0, 1,0,0 in form 2, and two of three arenas got no fast memory in form 1; no word was wrong. In form 0 arena 2's processor read its word as set and called, and the chip then waited 5 s on the same word as not set. So the new word was in memory and the chip read an old copy. Arenas are not threads of one cache: Linux puts a session's stream number above the addresses that it gives the chip (`drivers/misc/fastrpc.c`, `fastrpc_sid_offset`), so the same byte has a cached copy for each session. That version cleaned its lines and never dropped one.

Now the reader drops its copy before every look, as Kokoro's live session does, and every 128 bytes of the buffer have one writer, so that a dropped line never holds anything new. A word counts turns up, and nobody sets it back.

On a PC: `Test-Handover.ps1` runs the chip's steps in QEMU as three processes, each with a copy of the buffer that changes only by `dcinva`. Forms 0, 1 and 2 give every turn and every number. The control stops after turns 1,0,0, and so does form 2 of 1c186ea, as on the phone. This is a model of the caches, not a measurement. The phone script and the arm64 program ran all forms against a stand-in library.

The second phone run (1e4d9d6, 100 turns) gave no turns at all, by a slip in that version: reading the clock fills a pair of registers, and the second one held how many turns an arena has had. `Test-Handover.ps1` had filled only one; it now fills both and stops that version as the phone did. Two things came out of the run. Arena 0 read its word as set from the first look. And **three sessions held 2 MiB of fast memory each at the same time** (form 1), once the matrix unit's context was no longer part of what they keep.

**On the OnePlus 11 (59787565, 2027-01-01, run by main/code, 36 C): all exact.** 1,000 turns an arena in each of forms 0, 1 and 2, 0 of 327,680 words wrong. The control stopped after turns 1,0,0: arena 1's chip read its word as 0 for a second while memory held 1. So the cached copy was the cause. Microseconds, median / 99 in 100 / worst of 2,997 handovers:

| | Form 2, all 8 MiB each turn | Form 0, a call a turn | Form 1, 2 MiB kept |
|---|---|---|---|
| **Handover** | **112.4 / 120.1 / 355.5** | 231.9 / 256.5 / 326.8 | 8.2 / 9.2 / 91.0 |
| of it until the word is seen | 103.0 | 231.9 | 3.1 |
| of it taking fast memory and units | 9.4 | (in the call) | 5.1 |
| DMA in, 1.25 MiB | 26.8 | 26.6 | 26.5 |
| DMA out | 26.1 | 26.3 | 26.1 |

- In form 2 giving back 8 MiB takes 102.6 of the 112.4, and the next arena is told after that.
- A pass through three arenas has three handovers, if the last one goes back to the first. With both copies that is 3 x 165.3 = 0.50 ms in form 2, 0.85 ms in form 0 and 0.18 ms in form 1, by arithmetic from the medians.
- **Form 2 is the one to keep** while a layer uses nearly all of fast memory, as the attention layer does (8,054,784 bytes). Form 1 is the one if arenas can live with a part: a waiting arena could then read its first tiles ahead.
- Not shown: the handover between real layers; what two waiting arenas cost the working one, since each keeps a hardware thread looking; how long 2 MiB parts hold in a long run.

```powershell
./experiments/ring-stream/Test-Handover.ps1 -Base build/ring-stream/base -PscPath <PSC.ps1> -Out build/ring-stream/hand-steps
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Handover -Turns 100    # all forms
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Handover -Forms 201    # the times, 1,000 turns an arena
```

Passes if forms 2, 0 and 1 say `turns=100,100,100 of=100 wrong=0 of=327680`, form 3 stops, and the run ends with `finished=handover` and no `error=`. Times are in microseconds: median, 99 in 100, worst.

### `ffn_down` at its full width

`New-MlpSlice.ps1 -Full`, `-Slice downfull -Dma`: all 5,120 rows over all 17,408 inputs (22.3 MB of real weights, 544 multiplies a tile against 32 before). Seven groups of 64 rows fit. 0 wrong sums at 1 and at 7 groups.

| Groups | Call ms | Call ms a group | Matrix busy | Waited: weights | place for sums | first transfers | last sums | the rest |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 0.720 | 0.720 | 52.4% | 19.4% | 5.9% | 4.8% | 0.1% | 17.6% |
| 2 | 0.997 | 0.498 | 73.5% | 8.0% | 3.0% | 5.6% | 0.1% | 9.8% |
| 4 | 1.738 | 0.434 | 82.5% | 3.8% | 2.1% | 5.8% | 0.1% | 5.8% |
| 6 | 2.500 | 0.417 | 85.3% | 3.2% | 1.5% | 5.8% | 0.1% | 4.1% |
| 7 | 2.879 | 0.411 | 86.3% | 2.8% | 1.3% | 5.9% | 0.1% | 3.7% |

So the low share of the 1,024-input run was mostly its narrow tiles: the costs paid once a tile weighed far more.

### One group of rows, the case generation meets

A matrix pass costs the same for 1 to 64 rows, so one group is the least a pass can do. Busy share: gate and up 33.8%, down at full width 52.4%. Part of it is reading alone. **Calculated** from about 49 GB/s: a gate or up tile needs 40 KiB of weights in and 8 KiB of sums out, about 1.0 us, against 0.8 us of multiplying; a full-width down tile 139 KiB and 8 KiB, about 3.0 us, against 2.4 us. Those alone are about 0.07 ms and 0.50 ms a call, against 0.150 and 0.720 measured. The rest is per-tile work on the one thread (writing a descriptor, flushing it, starting or linking it, polling), the two-tile look-ahead, and the first transfers; "the rest" column is a remainder and is not broken down further. More rows a pass, fewer weight bytes, or weights that stay in fast memory are what would move the reading part.

## Beside the Kokoro generator

Kokoro's figures are from PowerML main, `docs/results/generator-150x-study-sm8550-20261221.md` and `generator-one-pass-planes-sm8550-20261221.md`, each from the build those pages name. They are not one build, and its work (8-bit convolutions, with vector stages between) is not this work.

| About | Kokoro generator | These products now |
|---|---|---|
| Matrix share | Held about 44 of 91 ms (48%); 58% in its lockstep section. It waits mostly for the four vector threads' fill and combine | 78 to 86% with many groups, 34 to 52% with one. No vector work yet, so nothing else to wait for |
| DMA waiting | 6.0 of 91 ms (6.6%) | 4 to 7% at the most groups, 25 to 32% at one group (weights and a place for sums) |
| Weights ahead | Most sections keep their sets in fast memory. The 256-channel section queues each branch's next set one whole phase early; queuing it too soon made a `dmwait` catch it (waiting went from 6.1 to 16.3 ms) | One tile ahead, waited by the transfer's own done bit |
| Reuse of a weight load | 8-tile blocks halve the reloads (647 MB a window before); 3.6 ms a window | Every group of a tile before the next tile: up to 24 (gate, up) and 7 (down) |
| Chained transfers | Queued work behind the running job | One chain of four descriptors, written one at a time as they are asked |
| State | Histories, level rings and records stay in fast memory across blocks | Only the activations of the call; nothing is kept between calls, and fast memory does not survive a return (above) |
| Results | A convolution's output goes to the vector threads in fast memory and into the next stage | Sums leave fast memory as 32-bit planes |
| Threads | A controller that issues the convolutions and vector workers that overlap them; workers 93% busy in the lockstep section | One thread does everything; no vector workers |

What Kokoro does that this does not yet: passes results to the next stage in fast memory; runs vector work while the matrix unit multiplies, on other threads; keeps state and often the weights resident for a long run without returning; and queues the next weights a whole phase ahead, not one tile.

## The joined MLP block: what it computes and what counts as right

Written before the first run of this block. The slice is layer 0's MLP for inner channels 0 to 1,023 on 64 rows: gate and up (2 x 1,024 outputs by 5,120 inputs), then
SiLU(gate) x up, then down's signs and 1,024-point Walsh-Hadamard transform over 32, 8-bit codes, and down over those 1,024 inputs (5,120 outputs). The inputs are the
pinned replay's gate inputs, which are already rotated. Stages, each with its own check:

1. **Fold.** Per output o and group g of 128 inputs the scale is s = M 2^(E - 25) with M odd or zero; with Eo the least E of the output, the chip makes
   `N[r,o] = sum_g (M_g << (E_g - Eo)) p[r,o,g] - C[o]`, p the matrix unit's sum of t (q + 128), C the part the 128 adds. N is an int32 and exact
   (on layer 0 the coefficients need at most 22 bits and N at most 31). gate = step_r 2^(Eo - 25) N.
   Right means: every word of N equals the PC's N, worked out from the GGUF file's blocks, in both orders (fold beside the matrix unit, and layer first).
2. **Gate, turn and down.** SiLU on the chip will be an integer table (PSC's GateBytes kind): **approximate**, for this experiment only, never a production path.
   Right means, for down's output against a PC reference in double precision with the exact SiLU and no quantization: relative RMS error at most 3 %, and no
   element off by more than 10 % of its row's largest absolute value. The two orders must give identical bytes.

One weight layout is streamed: the affine2 file's 2-bit codes in the matrix unit's order, 32 bytes for 128 inputs of an output, with the 2-byte scale kept in a table
(the bias is its negative). One token through every ternary matrix (the token table left out: only looked-up rows are read) is 6,399,590,400 bytes of codes and
399,974,400 of scales, 6.80 GB; the same weights as PTQ1_0 are 5.60 GB.

### Stage 1: gate and up, folded on a second thread

`New-JoinedSlice.ps1`, `New-JoinedLibrary.ps1`, `RingStream.Joined.Host.ps1`, `Show-JoinedRun.ps1`; run with `Invoke-RingStream.ps1 -Joined <folder>`. One SM8550
phone, medians of 10 warm calls, 64 tiles (2 x 1,024 outputs by 5,120 inputs, 2.6 MB of weights), one 64-row group, the existing runner (with its `setenv` binding).

| Order | Call | Matrix unit at work | What the first thread waited for | Fold thread at work |
|---|---|---|---|---|
| fold beside the matrix unit | 1.204 ms | 8.4 % | a free place for planes 77.2 %, the fold's end 2.8 %, weights 2.4 % | 1.135 ms (94 %) |
| all matrix work, then the fold | 7.084 ms | 1.1 % | the fold's end 93.2 % | 6.601 ms (93 %) |

All 131,072 words of N are equal to the PC's in every call of both orders (22 calls). Against double precision on the unquantized activations the exact N gives a
relative RMS error of 0.69 %, from the 8-bit codes. The fold, on one thread and with one instruction to a packet, is now the limit; the matrix unit waits for it.
The layer-first call also reads its planes back from DDR through the cache, so its fold time is not the fold's arithmetic alone.

With four fold threads (each takes 4 of a tile's 16 groups of 4 rows; the first thread gives up its vector unit meanwhile) and then with the fold's inner loop grouped
into packets by PSC, the same run, again exact in every call of both orders:

| Fold | Depth first: call | Matrix unit | Waiting for a free place | Fold at work, one thread of four | Layer first: call |
|---|---|---|---|---|---|
| 1 thread, unpacked | 1.204 ms | 8.4 % | 77.2 % | 1.135 ms | 7.084 ms |
| 4 threads, unpacked | 0.691 ms | 15.1 % | 60.6 % | 0.602 ms | 2.396 ms |
| 4 threads, packed | 0.622 ms | 16.2 % | 57.6 % | 0.535 ms | 2.356 ms |

The matrix unit's 16.2 % is 0.101 ms: about twice the 0.051 ms of the earlier run of the same matrices with one readout a tile (0.150 ms call, 33.8 %), which is what
reading out every 128 inputs costs. The fold is still the limit. Four threads gave 1.9 times, not 4; each group takes four 16-by-16-bit multiplies that fill the
multiply units, since a coefficient has up to 22 bits and is taken in two halves. Not yet tried: one multiply pair where an output's coefficients fit 15 bits.

The gate and up coefficients of this slice are small (the largest is 2,694, so each fits int16): with one multiply pair a coefficient (`-Pairs 1`, which
`New-JoinedSlice.ps1` refuses where a coefficient does not fit) the same run is 0.434 ms depth first, matrix unit 22.8 %, waiting for a free place 45.1 %,
weights 6.1 %, a fold thread at work 0.366 ms; layer first 1.906 ms. All words equal the PC's in all 22 calls. The two-pair form stays for wider coefficients.

### Stage 2: the whole block in one call

`New-JoinedBlockLibrary.ps1`, `RingStream.Block.Host.ps1`, `Show-BlockRun.ps1`; run with `Invoke-RingStream.ps1 -Joined <folder> -Whole`. Gate and up (64 tiles), then
each of the four threads takes 16 rows through the row stage, then down over the 1,024 inner channels (160 tiles, 5,120 outputs), its fold on the same threads. The row
stage is **scalar float code with an APPROXIMATE SiLU** (the sigmoid from a table of 1,024 straight pieces), not PSC's integer kernel, which goes straight to bytes and
leaves no place for the transform. Its float operations are IEEE ones in a fixed order, so both orders give the same bytes. Gate's and up's N stays in fast memory, and
the codes are written there for down.

| Order | Call | Matrix unit | The first thread waited for | One thread's row stage |
|---|---|---|---|---|
| depth first | 4.604 ms | 4.4 % (0.201 ms) | the row stage 84.6 %, a free place 4.1 %, weights 1.9 % | 3.875 ms |
| layer first | 7.004 ms | 2.5 % | the row stage 74.4 %, the last folds 11.7 %, weights 1.3 % | 3.148 ms |

Down's output is the same word for word in all 22 calls of both orders. Against double precision with the exact SiLU and nothing quantized it is 0.87 % relative RMS
(allowed 3 %), the largest element off by 1.70 % of its row's largest (allowed 10 %): **pass**. A last call that copies gate's and up's N out finds all 131,072 words
exact. The first version of the row stage read N from fast memory and wrote codes there one word at a time and took 4.760 ms; both now move by vectors. The row stage
is where nearly all of the time goes: it is scalar, one instruction to a packet.

### Stage 3: the row stage on the vector unit

The row stage is now integer HVX, the same four threads, 16 rows each. SiLU follows PSC's `GateBytes` (int16 in steps of 1/512, the hump in 64 pieces by `vlut16`,
table as `RowKernels::GateTable`); the product with up is brought to up's largest exponent per column; the 1,024-point Walsh-Hadamard is five stages inside a vector
(a `vshuff`, add, subtract, `vshuff` per butterfly pair) and five between vectors; codes come from the top half of the word times a gain, and four rows' codes are
turned by `vshuff` into the matrix unit's order. Bits are dropped in two places besides the SiLU (the int16 SiLU input, the headroom shift before the transform).

| Row stage | Call, depth first | Matrix unit busy | One thread's row stage | Down: relative RMS | Worst element |
|---|---|---|---|---|---|
| scalar float | 4.604 ms | 4.4 % | 3.875 ms | 0.87 % | 1.70 % |
| integer HVX | 0.788 ms | 25.4 % | 0.053 ms | 1.31 % | 4.08 % |

Both pass the tolerance (3 % and 10 %). With HVX the first thread waits for a free place 25.3 %, weights 11.9 %, the row stage 8.0 %, first transfers 1.7 %. Layer first
is 3.171 ms (5.9 %; the row stage 42.9 %, the last folds 25.6 %). Down's output is the same word for word in all calls of both orders, and gate's and up's N is exact.

### Stage 4: a tighter fold and a closer SiLU, ready to run and NOT run yet

**No phone has run this.** The three forms below are built and their vector steps checked in QEMU, which has no matrix unit, DMA, fast memory or clock.
`New-JoinedBlockLibrary.ps1 -Which` makes them; the first form's library is the same bytes as before.

| `-Which` | Folds of a thread and tile of gate or up | One row of the row stage | Down: relative RMS | Worst element |
|---|---|---|---|---|
| `First`: the block as in stage 3 | not counted in this check | 1,326 packets | 1.03 % | 8.66 % |
| `Tight`: PSC's `FoldPlanes` | 474 packets, 0 wrong words | 1,326 packets | the same bits as `First` | the same |
| `Close`: also PSC's `SiluTimes` | 479 packets, 0 wrong words | 1,217 packets | 0.78 % | 5.08 % |

These are the rows of [bonsai-layer-reference](../bonsai-layer-reference/README.md), not the ones of stage 3, so 1.03 % and stage 3's 1.31 % don't compare.
QEMU counts packets. In PSC's kernel test the fold alone went from 1,088 packets to 441. What that is worth on the phone is what the runs are for.

**A guess that the first two runs settle.** `First`'s fold threads read their coefficients, 256 bytes a group, from main memory through the cache. In stage 1 one iteration
of about 5 packets took about 50 cycles and four threads were only 1.9 times as fast as one, which looks more like waiting than like work. `Tight` needs 64 bytes a group
and brings all of them into fast memory by DMA before the first tile. If the guess is wrong, `Tight` gains little over `First`.

Needs PSC with [`Folds.ps1`](https://github.com/MansfieldPlumbing/PSC/pull/125) and the values that `experiments/bonsai-layer-reference/New-LayerReference.ps1` writes. Then, on the PC with the phone:

```powershell
# the files of all three forms, first/, tight/ and close/: about 35 seconds once its assemblies are built
./experiments/ring-stream/New-BlockFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/fixture
# without a phone: the vector steps in QEMU, one form at a time; prints the digest that the phone has to give
./experiments/ring-stream/Test-BlockSteps.ps1 -Which Tight -Joined build/ring-stream/fixture/tight -Base build/ring-stream/base -PscPath <PSC.ps1> -Out build/ring-stream/steps
# the phone, one form after another: First, Tight, Close
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> `
    -Joined build/ring-stream/fixture/tight -Whole -Which Tight
# the form that wins, once more, with a minute of calls one after another at the end and the temperatures
... -Whole -Which Tight -Steady 60 -Temps
```

What counts as right: `gateup wrong=0`, no word differing from the first call, and this `results SHA-256` in the output (down's 327,680 numbers and the 64 steps):

| `-Which` | results SHA-256 |
|---|---|
| `First` and `Tight` | `3ED852F17AD9E7C64D9C78AACEAFE45D5C598CD0BF571465633752276AB785BA` |
| `Close` | `7D8EB7C338D1004E63456AAD58D1A5556F5030F37D5246B3556641520120622B` |

The digests hold for the fixture made on Linux with `jn-weights.bin` `063ff2340f27109b...` (`First`, `Tight`) and `cab43441d0e1468b...` (`Close`); if a PC's files differ,
`Test-BlockSteps.ps1` says the digest for them. `-Steady` prints a line for every five seconds: calls, their time, the matrix unit's share of a call and of the wall clock,
the core clock, and how many of the compared results were wrong. It reads about 5 MB a call, so it is not the 49 GB/s read of the section before; it shows what holds when
all three units work for a minute. `-Steady` has run only against a stand-in for the phone's interface.

### The rate over 72 seconds

`-Read -Buffers 8 -Passes 1400 -Temps`: 2 GiB a call, user DMA, 2 engines, sums checked in every call. 3,006.5 GB read in 72.2 s. In every five-second window the
median rate within a call is 48.8 or 48.9 GB/s (lowest single call 46.1), the core 1402 MHz, no wrong sums; over the wall clock, the gaps between calls counted,
40.8 to 42.3 GB/s. The highest temperatures the thermal service listed while it ran: nsp0 56.4 C, skin 39.9 C, battery 33.6 C; thermal status 0 before and after.
(The log mixes the service's cached and current entries, so only the highest values are used.) So about 49 GB/s is a rate that holds for a minute, not only a burst.
It does not show what holds when the matrix and vector units work at the same time for that long.

### The two weight layouts

The layout streamed in everything above is the 2-bit one (affine2 codes in the matrix unit's order): 6.80 GB of codes and scales for one full pass of the model
without `token_embd`. PTQ1_0 holds the same weights in 5.60 GB, five base-3 digits a byte, and the matrix unit cannot take it as it is.

A run now also times, in the same library (mode 4), getting the digits out of PTQ1_0 bytes on the four vector threads, fast memory to fast memory, their values
checked. This is only part of the unpacking: the codes are not put where the matrix unit wants them. The method is the plain one (times 3, take the carry, five times,
one vector at a time); table lookups were not tried, so it is what this kernel costs, not a proven least.

| | For a gate or up tile (32 outputs, 5,120 inputs) |
|---|---|
| matrix unit multiplies it (measured in stage 1) | about 1.6 us |
| 2-bit bytes read, 40,960 and 1,280 of scales, at 49 GB/s | 0.86 us (calculated) |
| PTQ1_0 bytes read, 35,840 | 0.73 us (calculated) |
| digit decode alone, one thread | 12.94 us |
| digit decode alone, four threads at once | 3.23 us |

So as written, decoding alone takes twice as long as the matrix unit needs for the tile, with all four vector threads and before any reordering, and these are the
threads that also fold and run the row stage. Calculated for a full pass: PTQ1_0 saves about 25 ms of reading (114 against 139 ms) and costs about 0.5 s of
decoding by this kernel. The 2-bit layout is the one to stream unless a much cheaper unpacking is found.

## Layer 0 on the chip

### Stage 1, matrix part: queries, keys, values and the gate. NOT run on a phone.

`New-Layer0Stage1.ps1` takes the codes of the layer reference (PowerML 59, `coded/n1-turned.i8`, block 0) and writes eight `-Joined` folders of 2,048 outputs each:
`qkv0` to `qkv4` (`in_proj_qkv`, 10,240 outputs) and `z0` to `z2` (`in_proj_z`, 6,144), 5,120 inputs, 64 rows. The kernel is `New-JoinedLibrary.ps1`'s, unchanged, with one
multiply pair a coefficient (largest coefficient 3,876). On the PC the chip's intended exact integers, from the weight bytes, equal the reference's N in all
1,048,576 words; `jn-expected.bin` holds the reference's N.

```powershell
./experiments/ring-stream/New-Layer0Stage1.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/stage1
foreach ($part in 'qkv0','qkv1','qkv2','qkv3','qkv4','z0','z1','z2') {
    ./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> `
        -Joined build/ring-stream/stage1/$part
}
```

Passes if, in every one of the eight runs, all calls of both modes give `rc=0` and `wrong=0`, the run ends with `finished=joined` and no `error=`, and the app's files are
as before. That is 64 x 16,384 words equal to double precision's N for these codes, to the bit.

**Not built yet:** the norm, signs, transform and quantization that make the codes (the chip has no kernel for a row of 5,120 floats), `ssm_alpha` and `ssm_beta`, and
stages 2 to 6. The runs above therefore do not connect to one another and say nothing about the layer's time.

### Stage 1, row step: gains, signs, transform, row peak, codes. NOT run on a phone.

`New-RowLibrary.ps1` makes the first norm's row step of layer 0 for 64 rows of 5,120 floats: each channel's gain and sign as whole numbers under the row's largest
exponent, a Walsh-Hadamard transform of each 1,024, the row's largest, and codes in the matrix unit's order. The norm's 1 / RMS is one number a row and cancels in the
codes; a row's step needs it and is not made. One vector thread, one instruction a packet, no fast memory: it is there to be right, and its time means nothing.
`Row.Arithmetic.ps1` is the PC model, the same whole-number steps. The transform and the code steps are the joined block's, but the gain carries 7 places more: with
the joined block's gain, 14 % of the codes were one off here.

Tolerance, set before the first run: the PC model differs from double precision's codes by at most 1 and in at most 1 % of them (measured on the PC: 708 of 327,680,
0.216 %, by 1); **the chip has to give the PC model's codes and each row's two words to the bit.**

```powershell
./experiments/ring-stream/New-RowFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/row
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> -Row build/ring-stream/row
```

Passes if all 11 calls give `rc=0 done=1 wrong=0 words_wrong=0`, the run ends with `finished=row` and no `error=`, and the app's files are as before.

### Stage 1, fade and rate matrices (in_proj_a, in_proj_b). NOT run on a phone.

`New-SsmLibrary.ps1` takes 64 normed rows of 5,120 floats times two dense matrices of 48 x 5,120 each. A row is whole numbers under its largest exponent E, a weight
row int16 under its own G, products rounded to their upper bits, sums in 32 bits: value = sum x 2^(E + G - 144). The input is the reference's normed rows
(`coded/n1.f32`): the norm's scale is not made on the chip yet, and neither is the sums' conversion to float. One vector thread; its time means nothing.
`Ssm.Arithmetic.ps1` is the PC model.

Tolerance, set before the first run: the PC model is no further from double precision than 0.001 of the largest of each row of 48 (measured on the PC: 0.000292
for the fade, 0.000214 for the rate); **the chip has to give the PC model's words to the bit.**

`RingStream.Check.Host.ps1` (`-Check <folder>`) is a host for any such one-call check: `check-run.txt` names the library and the sizes.

```powershell
./experiments/ring-stream/New-SsmFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/ssm
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> -Check build/ring-stream/ssm
```

Passes if all 11 calls give `rc=0 done=1 wrong=0 of=24832`, the run ends with `finished=check` and no `error=`, and the app's files are as before.

### Stage 2, the recurrence's four taps and their SiLU (conv1d). NOT run on a phone.

`New-ConvLibrary.ps1` takes block 1's 64 rows of 10,240 mixed products and the three rows before them, adds each channel's four rows by its four weights, and takes
the SiLU with PSC's `[GateKernels]::SiluTimes`, unchanged, its second factor at 2^30. All 67 rows are whole numbers under the block's largest exponent, so one block
is not yet a stream: a stream needs that exponent fixed ahead or the three kept rows rescaled. The head norms are left to the recurrence stage, where the numbers
the queries and keys are held in gets decided. One vector thread; its time means nothing. `Conv.Arithmetic.ps1` is the PC model.

Tolerance, set before the first run: the PC model is no further from double precision than 0.001 of the largest of each row (measured on the PC: 0.000017 for the
tap sums, 0.000018 for the SiLU); **the chip has to give the PC model's words to the bit.** The input is the reference's mixed products as floats.

```powershell
./experiments/ring-stream/New-ConvFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/conv
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> -Check build/ring-stream/conv
```

Passes if all 11 calls give `rc=0 done=1 wrong=0 of=5243008`, the run ends with `finished=check` and no `error=`, and the app's files are as before.

### Stage 3, the recurrence. NOT run on a phone.

`New-RecallLibrary.ps1` takes block 1 from the state after block 0: the keys' and queries' norms, the 48 tables' fade, look-up and write, the read, its norm, and
`SiLU(side) x read`. The format is fixed point, because HVX float add and multiply give zero on this phone and PSC has no qf32: state and bent rows 2^-24, keys
2^-30, queries 2^-17, side rows 2^-23, result 2^-18. The few numbers a row and a table have (softplus, exponentials, square roots) are scalar single precision.
`Recall.Arithmetic.ps1` is the PC model.

Tolerance, set before the first run: against double precision, relative RMS at most 3 % and nothing further off than 10 % of its row's largest, for the result and
the 48 tables. Measured on the PC: result 0.0019 and 0.0014, tables 0.00018 and 0.054. Two earlier formats failed it (16-bit keys: 121 table rows over; state at
2^-23: 1 row over by one unit); the format was changed, not the tolerance. The largest table number is 494,086,641 of 2,147,483,647, about four times of room, and
the sums wrap rather than saturate. **The chip has to give the PC model's words to the bit.** One vector thread, no fast memory; its time means nothing.

```powershell
./experiments/ring-stream/New-RecallFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/recall
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> -Check build/ring-stream/recall
```

Passes if all 11 calls give `rc=0 done=1 wrong=0 of=4718592`, the run ends with `finished=check` and no `error=`, and the app's files are as before.

### Layer 0 stages 1 to 3 on the phone (2026-12-31)

Run on the V73 phone after the sections above were written, so where they say unrun, this is the later fact. Every check passed over 11 calls with the app's files restored: the eight projection parts 0 wrong words of 1,441,792 each, depth first and layer first; the row step 0 wrong; fade and rate 0 of 24,832; taps and SiLU 0 of 5,243,008; the recurrence 0 of 4,718,592. This shows the chip equals the PC model of each stage on that stage's reference inputs. The stages are not chained, and their times mean nothing yet (one thread, no fast memory).

### Stages 4 and 5, matrix parts. NOT run on a phone.

`New-Layer0Stage1.ps1 -Stage 4` takes the reference's codes of the turned, gated heads (`coded/e-turned.i8`) and makes three `-Joined` folders of `out_proj` (6,144
inputs, 5,120 outputs; `out0`, `out1`, and `out2` with 32 tiles). `-Stage 5` takes the codes of the turned second norm and makes nine folders each of `gate_proj` and
`up_proj` at their full 17,408 outputs (`gate0` to `gate8`, `up0` to `up8`; the last of each has 32 tiles). The kernel is `New-JoinedLibrary.ps1`'s, unchanged; a
`jn-run.txt` with a third word gives its depth (192 for `out_proj`). `JoinedPlain.Tables` now makes a longer record above 40 groups and the same bytes up to 40.

On the PC the chip's intended integers equal the reference's N in every word of all 21 folders. Stage 1's 40 files and its library
(`A53D46C7...`) are the bytes that passed on the phone.

```powershell
./experiments/ring-stream/New-Layer0Stage1.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Stage 4 -Out build/ring-stream/stage4
./experiments/ring-stream/New-Layer0Stage1.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Stage 5 -Out build/ring-stream/stage5
foreach ($part in @(0..2 | ForEach-Object { "stage4/out$_" }) + @(0..8 | ForEach-Object { "stage5/gate$_"; "stage5/up$_" })) {
    ./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <adb native dll> -NativeSha256 <digest> -RegistryRoot <device class root> -Psc <PSC.ps1> `
        -Joined build/ring-stream/$part
}
```

Passes if, in every run, all calls of both modes give `rc=0` and `wrong=0`, the run ends with `finished=joined` and no `error=`, and the app's files are as before.
Like stage 1's, these runs do not connect to one another and say nothing about the layer's time.

**`down_proj` at its full width.** With the reference's codes the largest |N| of layer 0 is 0.072 of int32 (two blocks), but the bound from the scales alone (17,408
inputs, every weight and code at its extreme) is 2.16 times int32: it fits on this data and is not proven to fit for any input.

**Not built:** the codes of stages 4 and 5's inputs on the chip, `down_proj` at full width, both residual adds, the second norm, and stage 6, the chain. There is no
one-call layer and no whole-layer time. For a later joined layer, one pass reads at least 95.7 MB of 2-bit codes and 6.0 MB of scales (the same weights are 83.7 MB
as PTQ1_0); the tables as `New-JoinedLibrary.ps1` takes them would add 23.9 MB for those scales in place of the 6.0. Calculated from the shapes, not measured.

### Stages 4 and 5, input codes on the chip. NOT run on a phone.

Stage 5's is the row step with the second norm (`New-RowFixture.ps1 -Norm 2`, the same library). Stage 4's is `New-RowLibrary.ps1 -Turn`: 6,144 whole numbers a row
as stage 3 leaves them (2^-18), signs, no gain; `New-TurnFixture.ps1` makes the fixture, `Turn.Arithmetic.ps1` is the PC model. Tolerance as the row step's, set before
the first run. PC model against the reference, blocks 0 and 1: stage 4 codes differ in 0.203 and 0.201 %, by 1, steps within 0.0024 %; stage 5 in 0.603 and 0.718 %, by 1.

```powershell
./experiments/ring-stream/New-TurnFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/turn
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/turn
./experiments/ring-stream/New-RowFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Norm 2 -Out build/ring-stream/row-norm2
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Row build/ring-stream/row-norm2
```

Passes if all calls give `rc=0 done=1 wrong=0` (the row step also `words_wrong=0`) and the run ends with `finished=check` or `finished=row` and no `error=`.

### The chain on the PC: the output passes, the tables fail

`New-ChainModel.ps1` runs layer 0 on blocks 0 and 1 with every stage reading what the stage before it made, fixed units between them, `down_proj` at its full width
with one code step for all rows and all 1,024-column pieces (from block 0), and both residual adds. No chip kernel computes this chain, and the conversions between
units and the MLP's SiLU input are the PC's rounding. Within 3 % relative RMS and no element off by more than 10 % of its row's largest, against double precision:

| | Block 0 | Block 1 |
|---|---|---|
| layer output x2: relative RMS, worst, rows over | 0.39 %, 0.30 %, 0 | 0.37 %, 0.22 %, 0 |
| 48 tables, a row of 128: the same | 0.15 %, 117 %, **65** | 0.13 %, 89 %, **71** |
| the reference's own 8-bit set, tables | 0.15 %, 125 %, **65** | 0.13 %, 71 %, **67** |

**The check fails on the tables.** The last line has no chip arithmetic in it: it is the layer reference in double precision with only the matrices' 8-bit input codes,
so a check by rows of 128 is not met by 8-bit codes. The chain against that 8-bit set also has 11 and 8 rows over. The tolerance is unchanged.

MLP: no code was cut on either block (the step is from block 0); the largest |N| of `down_proj` was 0.049 and 0.015 of int32 (not proven for all inputs).

### Layer 0 stages 4 and 5 on the phone, and the open question on the state tables (2026-12-31)

On the V73 phone: all 21 matrix parts of stages 4 and 5 equal the PC model in every word; the stage 4 and 5 input kernel (`-Check turn`) 0 wrong of 393,728 and the second norm's row step (`-Row row-norm2`) 0 wrong. The joined layer is not built and has no time.

The chain's PC model (`New-ChainModel.ps1`) passes at the layer's output (relative RMS 0.39 and 0.37 % on two blocks). Its state tables are within 0.15 % relative RMS, but 65 and 71 rows of 128 are off by more than 10 % of the row's largest, and the reference's own 8-bit codes fail that row rule too (65 and 67 rows). The tolerance written above applies the 10 % rule to output elements; the earlier plan applied it to the tables as well. Which one binds is the owner's decision; nothing was changed.

### `down_proj` at its full width, matrix part. NOT run on a phone.

`New-Layer0Stage1.ps1 -Stage 5 -Down` makes three `-Joined` folders of `down_proj` (17,408 inputs, depth 544, 5,120 outputs: `down0`, `down1`, and `down2` with 32
tiles) on the reference's codes of `h`, with the same kernel. The PC integers equal the reference's N in all 327,680 words, and the fold fits int32 on these codes (not
proven for all inputs).

```powershell
./experiments/ring-stream/New-Layer0Stage1.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Stage 5 -Down -Out build/ring-stream/stage5down
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Joined build/ring-stream/stage5down/down0    # and down1, down2
```

Passes if all calls of both modes give `rc=0` and `wrong=0` and each run ends with `finished=joined` and no `error=`.

### The joins: residual add and the norm's scale. NOT run on a phone.

`New-JoinLibrary.ps1` adds what a stage gives back to the residual stream (whole numbers in 2^-20), makes the sum's floats for the next norm's row step, and works out
each row's 1 / RMS. `New-JoinFixture.ps1` makes its `-Check` folder; the PC model is `[ChainPlain]::Join`, which the chain model now uses for the same scale. PC
against the reference, both blocks: x1 within 0.000004 relative RMS, scales within 0.000002. One thread, no packets: its time means nothing.

```powershell
./experiments/ring-stream/New-JoinFixture.ps1 -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/join
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/join
```

Passes if all calls give `rc=0 done=1 wrong=0 of=2621696` and the run ends with `finished=check` and no `error=`.

**The chain on the chip is not built.** Every stage's kernel is a whole program with its own registers, buffer places and labels. One call needs them as parts that
take their places as arguments, and each conversion between two parts (N to the next format, the MLP's SiLU input) as exact chip steps; the PC model still rounds
those its own way.

### Two joined calls. NOT run on a phone.

`New-ChainLibrary.ps1` runs two stages in one call, the second reading what the first wrote: the parts are the other libraries' own steps (`-Part`), one after the other
on one thread, with only the three buffer pointers moved between them. The parts alone are the bytes they were.

| `-Which` | First | Second | Between them |
|---|---|---|---|
| `recallturn` | the recurrence, out_norm and gate | stage 4's input codes | nothing: `e` is int32 2^-18 in both |
| `joinrow` | residual add, floats, 1 / RMS | the second norm's row step | nothing: the floats are the row step's input |

`New-ChainFixture.ps1` makes the `-Check` folder from the two parts' fixtures and their PC models.

```powershell
./experiments/ring-stream/New-ChainFixture.ps1 -Which joinrow -First build/ring-stream/join -Second build/ring-stream/row-norm2 -PscPath <PSC.ps1> -Out build/ring-stream/joinrow
./experiments/ring-stream/New-ChainFixture.ps1 -Which recallturn -First build/ring-stream/recall -Second build/ring-stream/turn -PscPath <PSC.ps1> -Out build/ring-stream/recallturn
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/joinrow    # and recallturn
```

Passes if all calls give `rc=0 done=1 wrong=0` (`of=2953984` for joinrow, `of=5116416` for recallturn) and the run ends with `finished=check` and no `error=`.
Not yet joined: everything with the matrix unit (its kernel has its own threads and a results order the next stage cannot read as it is), the dense matrices and
taps before the recurrence, gate and up's SiLU, and `down_proj`.

### `down_proj` in 17 slices: a rounding shift before each addition. PC model only.

**This is a deliberate difference from the exact sum.** The whole-width fold of `down_proj` can pass int32 in the worst case, so each 1,024-input slice's exact sum is
shifted right with rounding (1 for layer 0) and then added with saturation; saturated additions are counted. The shift is a per-layer builder parameter
(`New-ChainModel.ps1 -DownShift`), and the chip has to match this model bit for bit. No chip kernel does it yet.

Layer 0 with shift 1 passes on blocks 0 and 1: x2 relative RMS 0.39 % and 0.37 %, no row over; state tables 0.15 % and 0.13 % relative RMS, with 65 and 71 rows
(1.06 % and 1.16 %) outside the 10 % mark, not passed. No saturation and no cut code; the largest sum was 0.025 of int32.

Worst case from the real weights and 8-bit codes (`Measure-DownBound.ps1`, all 64 layers), as parts of int32: one slice at most 0.196 (layer 34), so a slice fits
before its shift. The whole sum without a shift is 1.45 to 2.20. With shift 1 it fits in every layer but **21, 22 and 30** (1.101, 1.007, 1.002), which need shift 2.

```powershell
./experiments/ring-stream/Measure-DownBound.ps1 -Weights <weights .safetensors> -PscPath <PSC.ps1> -Out build/ring-stream/bound
```

### `down_proj` in 17 slices in one call, with the shifted saturating sum. NOT run on a phone.

`New-DownloopLibrary.ps1` does all of `down_proj` (17,408 inputs in 17 slices of 1,024, 5,120 outputs, 64 rows) in one call: the matrix pass of the joined block over
2,720 tiles, PSC's `FoldPlanes` with 64 bytes a group, and on the same thread the shift by 1 with rounding, the saturating add and the count. Buffer 2 holds, in call
order, the fold tables (1.74 MB) and then the weights (22.3 MB). The fold threads' steps have run nowhere (no QEMU here); the PC model is exact integer arithmetic.

On the reference's codes of `h`, the 17 exact slice sums add up to the reference's N in all 327,680 words. `downloop-high` and `downloop-low` start the sums 1,000,000
from the ends of int32 so that additions saturate (692,534 and 686,771 of them); they are tests of the saturation and count only.

```powershell
./experiments/ring-stream/New-DownloopFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/downloop    # and downloop-high, downloop-low
```

Passes if every call says `rc=0 done=1 wrong=0 of=1310848` and the run ends with `finished=check` and no `error=`. `-PscPath` needs a PSC with `Folds.ps1`.

### Down loop, join pairs and residual on the phone (2027-01-01)

Run on the V73 phone after the sections above were written, so where they say unrun, this is the later fact. All passed over 11 calls with the app's files restored: the 17-slice down loop (`downloop`, and the two saturation tests) 0 wrong of 1,310,848; the residual join, `joinrow` and `recallturn` 0 wrong; the full-width `down_proj` matrix part 0 wrong words. The first `downloop` run failed on the PC's USB link ("semaphore timeout") and passed when run again. Times are not reported: these kernels are not scheduled.

### The MLP half in the chip's arithmetic, and its one new part as a kernel. NOT run on a phone.

`MlpHalf.Arithmetic.ps1` states every conversion in whole numbers, from `x1` to `x2`. On the reference's `x1`, `x2` is within both limits on blocks 0 and 1: relative
RMS 0.25 % and 0.24 %, no row over; no code cut and no saturated addition (the one code gain is from block 0). No chip kernel computes the whole half yet. Its row step,
matrix passes and `down_proj` loop have run on the phone in other libraries.

`New-InnerLibrary.ps1` is the part that had no kernel: gate's and up's N of all 17 pieces to `down_proj`'s activations (each row's step, SiLU times up, the sign, the
transform, the fixed code gain with cut codes counted). `inner` is the real case; `inner-cut` has codes 8 times as large, so 90,088 are cut (a test of the count).

```powershell
./experiments/ring-stream/New-MlpHalfModel.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/mlphalf -Fixture build/ring-stream
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/inner    # and inner-cut
```

Passes if every call says `rc=0 done=1 wrong=0 of=1114240` and the run ends with `finished=check` and no `error=`. `-PscPath` needs a PSC with `Folds.ps1`.

### The MLP half's inner stage on the phone (2027-01-01)

Run on the V73 phone after the section above was written: `inner` and `inner-cut` (the cut-count test) both 0 wrong of 1,114,240 over 11 calls, app files restored.

### The MLP half in one call (2027-01-01)

`New-MlphalfLibrary.ps1` puts the pieces into one call for 64 rows: residual add, norm and row step on one thread; then 17 times gate and up (64 tiles), the inner stage on the four fold threads, down's slice (160 tiles); then x2 = x1 + down, by the same threads. **Built by PSC, NOT run on a phone, and no simulator was available, so the kernel code has never executed.** Rows per block is not yet a builder parameter; that waits until the 64-row call works.

- Checked on the PC: block 0 and block 1 are within both limits (relative RMS 0.25% and 0.24%, no row over a tenth). The fixture's gate and up tables equal `JoinedPlain`'s on all 1,088 tiles; down's tables and weights equal the down-slice fixture's, which passed on the phone.
- Bytes given a call: 71.8 MB (weights 66.8 MB, fold tables 4.7 MB, the rest 0.3 MB), each loaded once.
- From the Kokoro generator's kernels: planes, codes and down's sums stay in fast memory and go straight to their consumer, the residual add is folded into the last step, each thread has progress words, and the fold threads' loops are packed. Not taken: the matrix unit still waits while a piece's inner stage runs (`wait_codes` measures that), and the activations pass through DDR once after the row step.

```powershell
./experiments/ring-stream/New-MlpHalfModel.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/mlphalf -Fixture build/ring-stream
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/mlphalf    # then mlphalf-cut and mlphalf-block1
```

Passes if every call says `rc=0 done=1 wrong=0 of=1310976`, every `phases_ms` line says `timed_out=0`, and the run ends with `finished=check` and no `error=`.

#### First phone run: not exact

The kernel of 9804cd37 ran on the V73 phone (three fixtures, every call `rc=0 done=1`, no timeouts) and was **not exact**: 51 to 174 wrong of 1,310,976 bytes, a different count between calls of the same fixture. Its phase times were unusable.

- Cause found by reading, not yet proven on the phone: the words by which fold threads 2 and 3 say a piece's codes are ready stood in two DMA descriptors, so the matrix unit could start down's tiles before those threads had written their codes. The words are moved.
- The phase words are moved from record offset 64 to 1,024.
- A wrong call now also prints `wrong_words=` with the rows and output tiles. `-Serial` on `Invoke-RingStream.ps1` builds the kernel in which the matrix unit starts no tile before the one before it is folded.

### The one-call MLP half on the phone: exact, and its first time (2027-01-01)

Run on the V73 phone after the sections above: with the ready words moved, `mlphalf`, `mlphalf-cut` and `mlphalf-block1` give 0 wrong of 1,310,976 in all 22 calls each, no timeouts, app files restored. Call about 21.0 ms for 64 rows (about 402,000 ticks of the 19.2 MHz timer). Phases: input join 6.7 ms, row step 1.8, setup 0.17, the 17-slice loop 11.8 (matrix unit 3.43 ms, 29 % of the loop, 16 % of the call), residual 0.34. The join and row step are unscheduled, one thread. Weights and compact tables given per call: 71.8 MB against a minimum of about 71 MB (from the shapes, not measured).

#### Faster, step 1: each thread joins and steps its own rows (not yet run on the phone)

The exact run took about 21.0 ms a call, of which the residual add and norm (6.8 ms) and the row step (1.85 ms) ran on one thread in unpacked loops before anything else. Now each fold thread does both for its own 16 rows, in packed loops, with the activations written straight to fast memory (no cache clean and no transfer), while the first thread loads the tables. The matrix unit waits for all 64 rows (`acts_wait`): a row's 1 / RMS, largest and transform take the whole row, so its first activation cannot come sooner. The `phases_ms` line now ends with each thread's `join=` and `row=`.

The first phone run of step 1 (1f8e75e6) was wrong in every x2 word, with and without `-Serial`: the row part's steps were generated before the builder had set the fast-memory places they name, so each thread's row work and activations went to address 0. The parts are now generated after the places. The emitted, packed join and row steps of all four threads were then run on the PC, a packet reading the state before it, and compared with the PC model. Not yet run on the phone again.

### MLP half, first tuning step on the phone (2027-01-01)

Join and row step moved onto the four fold threads. Exact over 22 calls on each of the three fixtures, app files restored: about 14.4 ms for 64 rows (was 21.0). The matrix unit waits about 2.1 ms for the rows before its first multiply; the 17-slice loop is still 11.8 ms. The first build of this step was wrong in nearly every word (addresses read before they were set) and was not merged on its own.

#### Faster, step 2: a cheaper inner stage (not yet run on the phone)

Step 1 was exact on the phone at about 14.4 ms (inner about 5.0 ms and folds 2.72 ms a thread, matrix 3.43 ms). In the inner stage, per row: the convert and gated loops now work on four vectors a turn; the codes of four rows go into the activations together by shuffles, in place of 512 scalar reads and writes of fast memory a row; and the parameters, multipliers and signs stand in fast memory in place of DDR. One row goes from about 2,900 packets to about 2,060. On the PC, one thread's 16 rows give the same codes, work rows and cut counts from the new steps as from the steps that ran on the phone, on two random inputs (SiLU's kernel, which did not change, stepped over in both). `New-InnerLibrary.ps1`'s own library changed bytes with this (SHA-256 89E17218...) and has not been run again.

Running the inner stage a slice ahead was not built. The matrix unit's only consumers are the four threads that also do the inner stage, and the planes have two places, 163,840 bytes each: the matrix unit can be two tiles ahead and then waits. A gate and up pass makes 10 MB of planes a slice, so this needs another design: an inner stage that stops between tiles, or far more room for planes than fast memory has free (about 0.5 MB).

### MLP half, cheaper inner stage on the phone (2027-01-01)

Exact over 22 calls on each of the three fixtures, app files restored: about 10.4 ms for 64 rows (was 14.4). Inner stage about 1.0 ms a thread (was 5.0), folds 2.7 ms, matrix unit 3.43 ms (44 % of the 7.8 ms loop). The loop still waits about 1.6 ms for weights and 1.1 ms for codes, and 2.1 ms for the rows before it starts.

#### Faster, step 3: weights asked for ahead (not yet run on the phone)

- **Weights.** The ring has four places of 40,960 bytes (was two), after the parameters in fast memory. The first thread queues the tables and the first three tiles' weights as one linked chain while the rows are still being joined, and at each tile asks for the tile three turns on. Before, a tile was asked for one turn ahead and the first only after the tables had arrived.
- **Join.** The floats and their squares are made by the vector unit (each int32 as two exact halves, so one rounding, as the scalar conversion). The sum of the squares stays scalar and in the same order, eight loads and eight adds a turn.
- **Folds.** Down's shifted, saturating add takes two rows a turn.

Checked on the PC with the emitted, packed steps. Join and row steps of all four threads: x1, floats, scales, E and P, and activations all equal the PC model's. Down's add: fast memory equals step 2's steps' on random inputs. The first thread's transfers and tile loop, with transfers taken as immediate: 3,812 transfers, and at each of the 3,808 multiplies that tile's weights are whole in their place. That last check says nothing about the order of events in time.

#### Step 3 was wrong on the phone (2027-01-01), and what changed

b4c99c84 was wrong the same way on every call of all three fixtures (about 60 % of the bytes), so a fixed fault. By reading, the suspect is the join's vector floats: `vadd`, `vsub` and `vmpy` of `.sf` had not run on the chip in this repository or in PSC, and the PC check models them as ideal IEEE single precision, so it could not see them differ. This is not yet confirmed on the phone. They are now off unless `-VectorJoin` is given, and the default's join and row steps are step by step the ones that were exact at step 2. `-VectorJoin` builds b4c99c84's library byte for byte.

`-TwoPlaces` puts the weights back in two places at fast memory 0, one tile ahead; `-PlainAdd` puts back the one-row add. By reading, the ring (7,897,088 to 8,060,928) lies above every other part and below the 8,388,608 asked for.

### MLP half, weights fetched ahead through a ring (2027-01-01)

Exact over 22 calls on each of the three fixtures on the V73 phone, app files restored: about 10.25 ms for 64 rows (was 10.4). The four-place weight ring takes `wait_weights` from 1.59 to 1.28 ms and the loop from 7.81 to 7.58. A vector float join was built as well and is left off (`-VectorJoin`): with it nearly every result was wrong, the same on every call (call about 9.25 ms). The suspect, not confirmed here, is plain `.sf` vector arithmetic on this chip.

## Design, not built: the matrix unit and the row threads at once

**Why.** At step 3 the loop is 7.58 ms. Matrix work (3.46), fold and inner work on each row thread (2.4 and 1.0) and `wait_weights` (1.28) add to about 8.1, so the two sides hardly overlap: each slice goes up pass, inner stage, down pass, and the planes have only two places, so the matrix unit cannot go on while the row threads do the inner stage.

### Who owns what

| Owner | Does | Reads | Writes |
|---|---|---|---|
| Matrix thread (no vector unit) | weight and table DMA, matrix unit | weights ring; a pass's activations | planes ring |
| Row thread w of 4 (vector unit) | its fixed rows of every tile | planes ring, tables ring | N, codes, sums for its rows |

A call is a list of passes, each {weights, activations, tiles, groups a tile, which row counter it waits for}. Row work is of two kinds: **take a tile** (fold its planes, its rows only) and **row stage** (work on one row that needs whole tiles before it; here SiLU and gate). A row thread does one unit at a time: a tile if one is ready (this frees a place), else one row of the row stage if ready, else it pauses. Nothing in this names the MLP: attention supplies other passes and another row stage.

**Order of passes.** up(0), up(1), down(0), up(2), down(1), ... up(16), down(15), down(16). The row threads do the row stage of slice p between the tiles of up(p+1). This needs N and codes twice over (slice parity).

### Progress

As in the Kokoro generator (`src/jobs/Kokoro.Generator60x16Run.ps1`: tile-indexed rings, lockstep, a progress word after `syncht`, no lock between stages): every word only counts up and has one writer, 128 bytes apart.

- matrix thread: tiles multiplied;
- each row thread: tiles folded, and slices whose row stage is done.

The matrix thread starts tile t when every thread's folded count is above t - P (P places), and a down pass of slice p when every thread's row stage count is above p. A row thread takes tile t when the multiplied count is above t.

### Fast memory

N and codes twice need 589,824 bytes more; 409,600 are free. So the fold tables (4,665,344 bytes, now all resident) go through a ring of slices as the weights go through theirs. One slice of tables is 274,432 bytes.

| Part | Now | New |
|---|---|---|
| fold tables, up and down | 4,665,344 | 823,296 (3 slices) |
| column sums (down) | 1,310,720 | 1,310,720 |
| planes | 327,680 (2 places) | 1,310,720 (8 places) |
| N | 524,288 | 1,048,576 |
| codes | 65,536 | 131,072 |
| activations | 327,680 | 327,680 |
| parameters | 296,192 | 296,192 |
| threads' row and work rooms | 278,528 | 278,528 |
| weights ring | 163,840 | 163,840 |
| column tables | 4,096 | 4,096 |
| total, before alignment | about 7,964,000 | about 5,695,000 |

**How many places.** As the Kokoro layout does, the builder adds up the parts and stops if they pass 8 MiB. N and codes: 2 slices, fixed by the order above. Planes: the largest power of two that fits what is left, at least 2; with the table above, 8 (16 would also fit, about 7.0 MB, but is not expected to help: tiles are taken as they come).

**Bytes read.** Unchanged: every weight and table once, 71,812,352 bytes given.

### Estimate (not measured)

Assumed: matrix and fold time split 2 to 1 between up and down (as their plane counts, 2,560 to 1,280 a slice); the measured fold and inner times are work without waiting; DMA and the two sides do not slow each other.

Per slice: matrix up 136 us, down 68; row threads fold up 94, fold down 47, inner 59. A slice then takes max(136, 94 + 59) + max(68, 47) = 221 us, and the loop about **3.8 ms**.

`wait_weights` is the open point. 66.8 MB at 49 GB/s is 1.36 ms, which would hide under 3.5 ms of other work. But 1.28 ms over 3,808 tiles is 336 ns a tile, about one read of DDR, and the wait reads its descriptor from DDR each time (a guess at the cause, not measured). If it is that, it stays, the matrix thread sets the pace at about 4.7 to 5.1 ms, and one descriptor for several tiles is the next thing to try.

Outside the loop stays about 2.7 ms (10.25 - 7.58: join and row, setup, residual). **Call: about 6.5 ms if the wait hides, about 7.8 if not**, against 10.25. Both are clearly below 10.

### Risks

- The row thread's state (which tile, which row) must be kept in memory between units: the fold and the inner stage use nearly all registers.
- Units are not equal (a row about 3.7 us, an up tile about 2.1 us of matrix work), so 8 places do not cover a long run of rows; the order "tile first" does.
- The order of events in time cannot be checked on the PC. A `-Serial` switch and the present order should stay buildable.

### Vector join

It is independent (before the loop, about 1.7 ms of the 2.7), but I would not put it in the same change. Plain `.sf` arithmetic does not work on this chip. The qf forms are not known to round as the scalar `sfmpy` and `conv-w2sf` do, and the output must stay exact; that needs its own one-call probe comparing every value. An integer form (normalise and round int32 to float in vector integer operations) can be exact by construction, if PSC's catalog has the shift counts needed (not checked). If it works it saves perhaps 0.9 ms more (not in the estimate).

### The roles, built (not yet run on the phone)

Built as designed, in `MlpHalf.Roles.ps1`; `-OldRoles` builds the library that ran before (SHA-256 D378A96E..., byte for byte). Three differences from the design: the tables go through a ring of **4** slices for up and another for down (with 3, the matrix thread would have had to wait for the fourth slice's folds before queueing); fast memory used is 6.0 MB; and the codes' and N's two copies are by the slice's parity.

Checked on the PC with the emitted steps:

- The matrix thread and the four row threads run together in random interleavings (three runs completed, on the build before the `weight_looks_again` count was added: plain, transfers only when waited for, and that with one row thread slowed; runs with the matrix thread slowed, and of `-Serial`, did not finish). The matrix unit, folds and row stage are replaced by code that checks tags. In each all 3,808 tiles were multiplied and folded by all four threads and all 272 rows a thread done, each operand (weights, tables, planes, N, codes) being the one the order calls for, no planes place, N or descriptor reused early, and no wait gave up.
- The row stage's own steps (odd and even slice) and down's add give the same bytes as the old roles' steps on the same random inputs.
- Not covered: the folding kernels' own steps (unchanged from PSC), real transfer times, and the memory system's ordering between threads.

The `phases_ms` line now also has `weight_looks_again`: looks that found a weight tile not yet there. If it is near 0 while `wait_weights` is not, the time is the cost of the one look (a read of the descriptor in DDR) and not late transfers.

### New thread roles on the phone (2027-01-01)

Built as designed above and exact over 22 calls on each of the three fixtures on the V73 phone, app files restored: about 9.0 ms for 64 rows (was 10.25; the design's estimate of 6.5 to 7.8 was not reached). Loop 6.4 ms, matrix unit 3.12 ms (49 % of the loop), no wait for codes. `wait_weights` stays 1.32 ms with `weight_looks_again` 0: the weights are already there when asked, so by the builder's reading the time is the DMA descriptor read in DDR, not bandwidth (not yet tested). The sections above that say it is not built are earlier than this.

### Descriptors in fast memory (`-NearDescriptors`: the phone restarted in its one run; the runner refuses it)

With the roles on the phone (about 9.0 ms a call, loop 6.42, `wait_codes` 0.00) `wait_weights` was 1.32 ms with `weight_looks_again` 0: no look found a tile late, so the time is the looks themselves. The switch puts the 8 descriptors in fast memory, with no cache operations, so a look reads no DDR. Whether the DMA engine takes descriptors there on this chip is not known; if not, expect a fault or `timed_out=1`. On the PC: one interleaving run with the descriptors at their fast-memory addresses passed. Default library unchanged (D1E6CC97...); with the switch 6D3CC262... (built on the scalar join). In its one phone run (2027-01-01) the phone restarted while the check was running, with this library on it; very likely the cause. The app files were intact.

### Join in integer vector operations (the default since 2027-01-01; `-ScalarJoin` for the scalar join)

`Join.Integer.ps1`: |x| shifted up by 16, 8, 4, 2, 1 in place of a leading-zero count, the 24 bits rounded to nearest even by hand, 2^-20 as a subtraction from the exponent, and the square from the 24 bits' two halves (vector word by half-word multiplies), rounded the same way. The squares' sum stays scalar and in order, by `sfsub`. On the PC: the emitted, packed loop gives the same float and square bits as single-precision arithmetic on 15,360 values (ties, powers of two, both ends of int32, random). On the phone, exact over 22 calls on each of the three fixtures: about 8.5 to 8.6 ms for 64 rows, from about 9.0. The default library is now 6C6B29EA...; with `-ScalarJoin` D1E6CC97..., the one before. `-VectorJoin` (`.sf` operations, wrong on the chip) is left only as a record.

### How to reuse this layout for another layer (attention)

**The two roles** (`MlpHalf.Roles.ps1`). The matrix thread runs passes in a fixed order; four row threads each own 16 of the 64 rows. A pass is: kind (here 40 or 8 groups a tile), tiles, the activations' address, and whether it must wait for a row stage. To add a pass list, change three things together:

1. `Add-Ask`: the weights' order in buffer 2 (a pointer a kind, and what it skips at a pass's end). Weights are fetched three tiles ahead through 4 places of the largest tile.
2. `Add-MatrixRole`: the passes, each one `Add-Pass`. `Add-Pass` does, per tile: wait for the weights, ask ahead, wait for a planes place, (first tile of a pass that reads codes) wait for the row stage, multiply, publish.
3. `Add-RowRole`: the same order again, as kind and slice of tile k, what folding a tile of each kind does, what a row stage unit does, and the tile count at which a slice's row stage is ready.

**Rules that keep it right.**

- Progress words only count up and have one writer, 128 bytes apart: tiles multiplied; per row thread, tiles folded and row stages done. `syncht` comes before a word is written.
- A planes place is reused when all four threads have folded its tile (8 places, 163,840 bytes each).
- A buffer the row stage fills and the matrix unit reads (here codes, and N between folds and row stage) needs two copies, by slice parity, if the next slice's first pass goes before this slice's last.
- A table ring needs no wait of its own if its transfer is queued before the weights of the first tile that needs it: transfers finish in order.
- DMA descriptors: 8 slots; count what can be in the chain before the first wait (7 here).
- A row thread takes a tile before a row, so a matrix place is freed first.

**Fast memory** (8 MiB, bytes): weights ring 0 (163,840), column tables 163,840, parameters 167,936, activations 491,520, codes 819,200 (2 x 65,536), N 950,272 (2 x 524,288), row threads' work rooms 1,998,848 (4 x 24,576), column sums 2,097,152 (1,310,720), fold tables 3,407,872 (rings of 4 slices, up then down), row step rooms 4,505,600, planes 4,718,592 to 6,029,312. Free above that but for the descriptors of `-NearDescriptors` at 8,126,464.

**Check before the phone.** Dump the built steps and run matrix and row threads together on the PC with tags in place of the matrix unit and folds; compare each real step block (folds aside) with an exact model or with the steps that ran. The phone is the only test of transfers' timing and of instructions not yet run there: `.sf` vector arithmetic did not work.

## The recurrent half of layer 0 (norm1 to the residual add): the PC model

`New-RecurrentModel.ps1` (with `Recurrent.Arithmetic.ps1`) runs x to x1 on blocks 0 and 1 in the chip's arithmetic, block 1 on block 0's tables and kept rows. It is `New-ChainModel.ps1` up to x1 with the PC's double rounding between stages replaced: a matrix's N is exact from the 2-bit weights, and goes to fixed point by the row's factor as the MLP inner stage makes it (a 15-bit mantissa and a shift), but with the column's shift after the multiply: these matrices' columns are 3 to 5 places apart, and shifting N up first leaves int32. The taps' result goes to 2^-24 by one shift (2 places up on both blocks). It ends at out_proj's result in 2^-20, which is what the MLP half's join adds to x (that join and the second norm's row step are built and run).

| Block | What | Relative RMS | Worst, of its row's largest | Rows outside 10 % |
|---|---|---|---|---|
| 0 | x1 | 0.317 % | 0.289 % | 0 of 64 |
| 1 | x1 | 0.293 % | 0.195 % | 0 of 64 |
| 0 | 48 tables | 0.146 % | 115 % | 66 |
| 1 | 48 tables | 0.133 % | 89 % | 71 |

Both blocks are within the layer's marks (the tables' rows are printed, not judged). The largest converted number is 0.404 of int32. out_proj's result, which the chip has to give to the bit: SHA-256 `17BFF6D9...` on block 0, `E77613E1...` on block 1.

### Plan for the chip's code

**Reuse check.** PSC 127 (`26fde50`, `Heads.ps1`) and PowerML 69 (`4e63ee6`, the cloud track's full attention layer 3) were read. Their row kernels (`RowTimes`, `RowTurn`, `RowCodes`) and `AddRow`, `Align` are close to this half's steps but round differently from the models layer 0 was held against, and none has run on a phone; the plan does not take them. `FoldPlanes`, `SiluTimes` and the two roles (`MlpHalf.Roles.ps1`) are taken as they are.

| Step | Arithmetic proven on the chip by | What the one call needs |
|---|---|---|
| norm1 row step and codes | `New-RowLibrary.ps1` | built (as the MLP's row step) |
| qkv, z, out_proj products | matrix parts; `FoldPlanes` | new pass list: 320 + 192 + 160 tiles of 32 outputs (the MLP has 3,808). out_proj has 48 groups a tile, 196,608 bytes of planes: more than a place (163,840) |
| N to fixed point | the inner stage's factor and multiply | **new order**: multiply, then shift by the column's difference; other widths and scales |
| normed rows for the dense matrices | none (the checks were fed them) | **new**: two single-precision multiplies a number, scalar first |
| fade and rate sums | `New-SsmLibrary.ps1` | make callable on a thread's rows, packed, in fast memory |
| mixed to float | none in this form | **new**, small: int32 to float times 2^-24 (`Join.Integer.ps1`'s way, or scalar) |
| taps and SiLU | `New-ConvLibrary.ps1` | by channels on 4 threads; **its one exponent is the largest over all rows and channels**, so the threads meet once before it |
| taps' result to 2^-24 | none | **new**, small: one shift |
| recurrence and gate | `New-RecallLibrary.ps1` (one thread, no fast memory) | by heads, 12 a thread, rows in order; its 3 tables a thread in fast memory. The long part |
| turn to codes | `New-TurnLibrary.ps1` | by rows |

Order of work proposed: (1) the matrix passes with convert, qkv and z, checked against the model's words; (2) taps and recurrence by threads; (3) turn, out_proj, the join. The kernels proven so far are one thread, unpacked and without fast memory, so their being exact says nothing about time; no time is estimated here.

### The qkv and z passes (`-Projections`). NOT RUN on a phone

`New-MlphalfLibrary.ps1 -Projections` builds the first step of that order on the MLP half's roles: norm1's row step, then 8 slices of 64 tiles (qkv's 5, z's 3; the MLP's gate and up kind, so the same matrix pass, planes, fold tables ring and `FoldPlanes`), and in the place of the inner stage each row thread converts its 16 rows of the slice's 2,048 columns. No down passes; so before slice s the matrix thread waits until every thread has converted slice s - 2, which keeps N's two places apart. The result is 64 rows of 16,384 int32 (mixed's 10,240 in 2^-24, then side's 6,144 in 2^-23), 4 MiB from byte 3,035,520 of the output (`check-run.txt`'s fifth word). Writing it to main memory is for the check; the taps and the recurrence are to take it from fast memory. Without the switch the library is byte for byte the one before.

PC checks, in order:

```
New-RecurrentModel.ps1 -Weights <weights> -Values <values> -PscPath <PSC.ps1> -Out build/ring-stream/recurrent -Fixture build/ring-stream/recurrent-fixture
New-MlphalfLibrary.ps1 -Out <folder> -Base <base> -PscPath <PSC.ps1> -Projections -RowSteps build/ring-stream/project-row.clixml
Test-Projections.ps1 -Fixture build/ring-stream/recurrent-fixture/projections -Steps build/ring-stream/project-row.clixml
```

The last one runs the library's convert steps on the model's N: `projections row stage: 1048576 of 1048576 words equal to the model's`. The fixture builder also makes N again from the fold tables and the 2-bit weights on rows 0 and 63 and stops if a column differs. Not run on the PC as code: the folds, the row step and the DMA and matrix steps. On the phone: `Invoke-RingStream.ps1 -Check build/ring-stream/recurrent-fixture/projections -Projections`; right is `rc=0 done=1 wrong=0 of=4194304` on every call. The convert is the first use of a vector shift by a negative number of places on this chip; if the words are wrong there, look at that first.

### The recurrence on four threads (`recallfour`). Exact on the phone: 8.6 ms per 64 rows

On the V73 phone, 11 of 11 calls exact both times. First with the key and query words, the per-head numbers, the reduction's result word and the constants in fast memory: about 355,000 ticks of 19.2 MHz a call (18.5 ms). Then with all that a scalar step reads in cacheable memory (the bottom of each thread's stack, the constants where they are): about 164,000 (8.6 ms). About 400 scalar reads of fast memory a row and head had been the larger part of the time. Both calls' times include copying the tables in and out. The same pattern should be looked for in every kernel that keeps vectors in fast memory.

The second step of that order, the recurrence and gate, which the plan calls the long part. `New-RecallfourLibrary.ps1` is `New-RecallLibrary.ps1`'s arithmetic on four vector threads, and its scalar functions are that file's own. The split is by heads, not by rows (a row needs the table the row before left): 12 heads a thread, four groups of three, rows in order, the group's three tables in fast memory; a key and a query are made once a row and group instead of once a head. Loop bodies are in packets. It does not yet take the taps' result from the stage before: its input is `New-RecallFixture.ps1`'s.

```
New-RecallfourFixture.ps1 -Weights <weights> -Values <values> -PscPath <PSC.ps1> -Out build/ring-stream/recallfour
New-RecallfourLibrary.ps1 -Out <folder> -Base <base> -PscPath <PSC.ps1> -ThreadSteps build/ring-stream/recallfour-thread.clixml
Test-Recallfour.ps1 -Fixture build/ring-stream/recallfour -Steps build/ring-stream/recallfour-thread.clixml -PscPath <PSC.ps1>
```

The last one runs all four threads' whole code from the library's steps, packets included, and prints `recallfour threads: 1179648 of 1179648 words equal to the model's, nothing else written but 1280 bytes at the bottom of each stack`. PSC's `SiluTimes` is not interpreted there (the model's SiLU stands in its place), and the first thread's making and joining of the threads is not run. On the phone: `Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/recallfour`; right is all 11 calls with `rc=0 done=1 wrong=0 of=4718592`, `finished=check`, no `error=`, and the app's files as before. `call=` is the whole call, the tables' way in and out included. Each head and row still reads 384 scalar words of k and q from fast memory in its two long loops; if the time is poor, look at that first (not measured).

### The taps and their SiLU on four threads (`convfour`). Exact on the phone

`New-ConvfourLibrary.ps1` is `New-ConvLibrary.ps1`'s arithmetic on four vector threads. The split is by channels, 2,560 a thread (20 of `SiluTimes`' sets of 128). The one exponent is the largest over all rows and channels, so each thread finds its own channels' largest, writes it in its own word and waits, with a bound, for the four words; that is the only place the threads meet. Then row by row: the row's floats to whole numbers into a ring of four rows in fast memory, the taps into a row there, `SiluTimes` (unchanged) from it. Each thread uses 131,072 bytes of fast memory, 524,288 in all. Loop bodies are in packets. It does not yet take its input from the stage before: its input and expected words are `New-ConvFixture.ps1`'s, byte for byte.

On the reference's input all four threads reach the same largest exponent, so the run on it would be right even if the threads did not wait. The fixture builder therefore writes a second folder, `convfour-peak`: one number in the last thread's channels is raised, and the expected words are the PC model's on that input.

```
New-ConvfourFixture.ps1 -Weights <weights> -Values <values> -PscPath <PSC.ps1> -Out build/ring-stream/convfour
New-ConvfourLibrary.ps1 -Out <folder> -Base <base> -PscPath <PSC.ps1> -ThreadSteps build/ring-stream/convfour-thread.clixml
Test-Convfour.ps1 -Fixture build/ring-stream/convfour -Steps build/ring-stream/convfour-thread.clixml -PscPath <PSC.ps1>
```

The last one runs the four threads' whole code from the library's steps, taking turns, on the fixture and on four inputs with the largest number in one thread's channels alone; it ends with `convfour threads: all five runs equal to the model's`. It fails if the meeting's wait is taken out (the runs with one thread's largest) or if the conversion's shift is one off. `SiluTimes` is not interpreted there: what it is given and where it writes are held against the model, and the model's row stands in its place. The first thread's code, the give-up of a wait, the order of memory between threads on the chip and time are not checked.

On the phone, both folders: `Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/convfour`, then `-Check build/ring-stream/convfour-peak`. Right is, for each, all 11 calls with `rc=0 done=1 wrong=0 of=5243008`, `finished=check`, no `error=`, and the app's files as before. `done=2` means a thread gave up waiting. Library SHA-256 `7AE60E30...` with PSC.ps1 `A41FF567...` (PSC with `Folds.ps1`).

### The out_proj pass (`-OutProj`). Exact on the phone

`New-MlphalfLibrary.ps1 -OutProj` builds out_proj of the recurrent half on the roles of `-Projections`: 160 tiles of 32 outputs on 6,144 inputs (48 groups of 128), then the convert to 2^-20. A tile of 48 groups does not fit a place of the weight ring (40,960 bytes) or of the planes (163,840), so it goes as two half tiles of 24 groups and the places stay as they are. The first half folds into the thread's N, the second into its work room and is then added. `FoldPlanes`'s sums are int32 that wrap, and each column's coefficients are over one power of two for all 48 groups, so the two halves add to the whole tile's N to the bit; the fixture builder checks that on rows 0 and 63 from the tables and the 2-bit weights.

No norm row step runs: the call starts from out_proj's input codes (what the turn step gives, 393,216 bytes laid out as activations, taken from the tables file by DMA) and each row's places and largest sum (f is 1 and E is 152 - a). The result is `back`, 64 rows of 5,120 int32 before the add to x, from byte 3,035,520 of the output.

```
New-RecurrentModel.ps1 ... -Fixture build/ring-stream/recurrent-fixture
New-MlphalfLibrary.ps1 -Out <folder> -Base <base> -PscPath <PSC.ps1> -OutProj -RowSteps build/ring-stream/outproj-row.xml
Test-Projections.ps1 -Fixture build/ring-stream/recurrent-fixture/outproj -Steps build/ring-stream/outproj-row.xml -OutProj
```

The last gives `outproj row stage: 327680 of 327680 words equal to the model's`. Not run on the PC as code: the folds and the DMA and matrix steps. On the phone: `Invoke-RingStream.ps1 -Check build/ring-stream/recurrent-fixture/outproj -OutProj`; right is `rc=0 done=1 wrong=0 of=1310720` on every call. The phase line's row-step and join times mean nothing here.

## Reading the matrix unit's sums out every 128 inputs (2027-01-01). On the OnePlus 11

The MLP half reads the sums after every 128 inputs because each output's scale changes there. On the released weights (layers 0, 1, 3, 31, 63; `mlp.*.scales`) an output has about 38 different scales in 40 groups, neighbouring groups are equal in 0.3 % of cases, and in no case are all 32 outputs of a tile equal. So the readouts can't be summed together without changing numbers.

Tried in Qualcomm's v73 simulator, not on a phone:

- A store without `:retain` (`mxmem(..):after.ub`) empties the sums, so a group needs no `mxclracc` when its second plane is stored that way.
- The 16-bit stores (`after.uh = acc:2x1`, `:2x2`) exist in Qualcomm's assembler, but they join two neighbouring rows into one number (the even row's sum plus 256 times the odd row's) and drop bits, so they don't serve 64 rows of 8-bit activations.

`New-ReadoutLibrary.ps1` is the probe that times the ways: one thread, no DMA, 8 tiles of 40 groups in fast memory, 200 passes, `call=` in ticks of 19.2 MHz. One folder a form from `New-ReadoutFixture.ps1`. A call is 64,000 groups (200 × 8 × 40); `noreadout` reads out 1,600 times.

Measured on the OnePlus 11 (PowerML 73da933, PSC 4b9d4d6; 11 calls a form, every one `done=1 wrong=0 of=1310720`):

| form | what it does | ticks a call | ns a group | against `today` | use in a layer |
|---|---|---|---|---|---|
| `today` | clear, two stores that keep the sums, a column table for each | 33,160 | 27.0 | | |
| `noclear` | the second store empties the sums, no clear | 32,283 | 26.3 | -2.7 % | yes, same numbers |
| `onetable` | as `noclear`, the second table not loaded | 29,655 | 24.1 | -10.6 % | not as it is: both planes come out as the low byte. It is what one table load costs |
| `oneplane` | the low byte only | 26,140 | 21.3 | -21 % | no: a sum of 128 needs more than 8 bits, so one byte drops some |
| `noreadout` | one readout a tile | 19,766 | 16.1 | -40 % | no: the scales differ group to group. It is the floor |

The table load that `onetable` times can be saved without changing numbers by reading the planes in turns (low, high, then high, low), which PowerML 84's program already does. `turns` is that order with `noclear`. It ran later on the OnePlus 11 (PowerML 0615b28), exact: 29,222 to 29,239 ticks a call, against 33,148 to 33,172 for `today` and 32,275 to 32,299 for `noclear` in the same run, so about 23.8 ns a group. The loaded table lasts over a store that empties the sums. The check for `turns` holds both true planes, low and high: its expected bytes are the same as `today`'s. Only `onetable` expects the low byte twice.

```powershell
./experiments/ring-stream/New-ReadoutFixture.ps1 -PscPath <PSC.ps1> -Out build/ring-stream/readout
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Check build/ring-stream/readout/turns    # and today, noclear, onetable, oneplane, noreadout
```

Passes if every call says `rc=0 done=1 wrong=0 of=1310720` and the run ends with `finished=check` and no `error=`.
