# Speed history

The measurements that led to the current generator, newest first, moved here from the README. Each names its device, input and boundary; none of them describes today's build. The current figures are on the [Kokoroku page](../Kokoroku.md#performance).

## December 21 to 24: document stream and live generator

**200.1× real time from text to sound on a OnePlus 11, once warmed up; 131× on the first pass after opening** (December 24, commit `8206a70`, one run each): the live generator, which starts and stops on command, is fed text as it goes and is never restarted between passages. A repeat with the quicker start (commit `2e21a00`, one run on a phone that was already warm) gave 197.3×, and 136.1× on the first pass. By itself it runs at 215×. `tools/Export-LiveGenerator.ps1` builds it, and the same source gives the same library, byte for byte (SHA-256 `8DA42660…`). The ready-made generator in `assets/` is still the document stream below.

**Before it, the document stream: 153× peak, 147–153× sustained, end to end from text on the same phone** (December 23): the 86-passage story chapter 1 as one document stream with three workers, silent, five passes per run, at the same phone temperature (clock limits 1.90/2.46/2.09 GHz). With the December 21 front end (commit `98aaaf4`, the first with the ARM64 field decoder) the chapter is 592.25 seconds of speech and its warm passes took 3,870–4,026 ms; every pass gave the same PCM (`466FA1A1…`), the same as the December 20 front end with the 128× generator. With the front end on main (`4f76ace`, newer text rules and the learned melody) it is 597.4 seconds and took 4,045–4,114 ms (145–148×, `D5EA3EEE…` on every pass); it uses about 17% more CPU, but at three workers the DSP sets the pace. Five workers were no faster. The DSP is now the limit: the generator restarts for every passage, which costs about 12 ms each (about a second a chapter); the live generator above does not. The December 22 figure of 130× used an older December 20 front end without the ARM64 field decoder. [Thread plan results](generator-one-pass-planes-sm8550-20261221.md).

**208× real time for the generator alone** (December 22, commit `a0b2c27`): 35.325 seconds of speech (847,800 samples) in one DSP call in 169.4 ms, and one window (11.775 s) in 58.9 ms, with the PCM unchanged. The builds before it took 180.2 ms (196×, `798a484`) and 198.5 and 199.3 ms (178×, median of 5 runs each, `AA80928E…`). Without the thread plan that build takes 211.9 and 212.3 ms (167×, `420869B6…`), and at full precision 339.3 ms (104×, `F13B0C72…`). These figures leave out the front end and the restarts between passages, which is why end to end is lower.

The ready-made generator in `assets/` is this generator, built with the document stream.

**124.15× peak, 122.82× sustained on Alice** (December 21): the experimental document stream rendered the 64-passage first chapter of *Alice's Adventures in Wonderland* (661.600 seconds of speech) in 5.329 and 5.444 seconds across two warm runs with `-Workers 5`, using one DSP invocation per run. All three passes, including the cold pass, produced identical PCM SHA-256 hashes. The earlier 571.425-second fixture reached 118.2× peak. [Generator study](generator-150x-study-sm8550-20261221.md).

## December 21: full-chapter document streaming

OnePlus 11 (SM8550 / Hexagon v73), preferred Heart procedural frontend, five frontend workers, resident payloads and overlapping experimental document stream. Each pass rendered 661.600 seconds of speech in one DSP invocation.

| Pass | Wall time | Real-time throughput | DSP input wait |
| --- | ---: | ---: | ---: |
| Cold | 14,441.477 ms | 45.81× | 4,239.260 ms |
| Warm 1 | 5,329.144 ms | 124.15× | 66.135 ms |
| Warm 2 | 5,444.143 ms | 121.53× | 0.046 ms |
| Warm aggregate | 10,773.287 ms | **122.82×** | 66.181 ms |

All passes reported the same PCM SHA-256: `0C68EF0DC6FD44BC0B08BCDD3F524FABEF8AA5542A3E911A0F8167DAD8DED381`. Validation passed and startup was restored. This establishes repeatability across these passes, not independent parity with a previous reference. The warm aggregate excludes cold startup.

## December 21 generator study

A study toward a faster generator, with the shipping generator unchanged. Every candidate is an isolated patch under
`tools/experiments/generator-throughput-20261119/` and must give the approved PCM byte for byte. On SM8550 the
generator region went from about 91 ms to **86.5–87.8 ms** for 11.775 s of speech, **134–136x real time**
(against 107x for the November 19 candidate and 128x for the default generator of that date), across three emitter changes that stack.
Before document streaming, on a whole 571 s chapter, end to end from text, that is 74.1x against 70.3x with identical PCM:

| Change | What it does |
| --- | --- |
| `emitter-packet-classes` | The packer now knows every HVX operation's unit class, so more operations share a packet. |
| `emitter-latency-model` | Multiplies and shifts wait two packets for a vector they read, as V73's pipeline requires. |
| `section-pipelined-fill` | The activation fill keeps four vectors in flight at different stages, the method of the September R0Sub0 kernel that beat Hexagon Clang 2.2x. It reaches 13.06 packets per vector, the floor its 13 multiplies set. |

What was found on the way:

- **Five-unit packets.** A vector load or store also takes one of the four HVX units. The packer did not count that,
  and the shipping generator holds 180 such packets, all in combine bodies. They still give the approved audio, but an
  independent check with the pinned Hexagon assembler should decide them before a release. `emitter-unit-rule` fixes
  the count.
- **Cycles per packet is the next limit.** After pipelining, register-order stalls rose from 1.2 M to 7.0 M cycles. More
  lanes in flight and more distinct registers are the next step.
- **Testing uses real text.** Candidates are judged end to end on chosen text with `student/Invoke-HeartUtterance.ps1`,
  such as a whole chapter, with the per-sentence levels. The old lighthouse fixture is retired.
  `tools/Invoke-GeneratorTailProbe.ps1 -Silent` checks and times without playing.

The emitter fixes are meant as reusable infrastructure for other models on Hexagon, not as fixes to one kernel. Details
and every measurement: [generator study](generator-150x-study-sm8550-20261221.md).

## December 16 frontend milestone

The experimental **Heart indexed procedural frontend** is now banked on main. On warm Linux x64 / PowerShell 7.7, its text-to-FP32 acoustic-field path processed 222.45 speech seconds in 229.5082 ms (**969.25× real time**); a subsequent preloaded verification run measured **771.82×**. Direct text-to-packed DSP activation measured **409.53×** (543.1782 ms for the same speech duration), without allocating a full FP32 field. The 40-case suite matched the compact reference tensors exactly, with 6,814,592 byte-identical packed activation bytes.

These are frontend-only aggregate throughput figures, not speedups relative to the compact reference or end-to-end Snapdragon performance. Heart coverage, private generated resources, current resident-generator calibration, native coefficient admission, and device integration remain separate gates. See the indexed checkpoint and verification receipts (removed since; in the git history).

The next research objective is independent procedural acoustic generation without repeatedly executing AdaIN and Snake. Nine-voice reference-derived harmonic/noise resynthesis has produced encouraging informal listening results, but the acoustic controls still depend on teacher PCM; replay is not independent generation. See the December 15–16 consolidated generator handoff (removed since; in the git history). The existing qualified generator and default execution paths are unchanged.

## November 19: generator qualification

The qualified November 19, 2026 **`section-front-pack`** candidate generated **11.775 seconds of 24 kHz speech** with the harmonic source on the DSP:

| Measurement | Result | Boundary |
| --- | ---: | --- |
| DSP generator | **106.93–107.02× real time** | **110.027–110.119 ms** warm median |
| DSP generator RTF | **~0.00935** | Generator only; lower is better |
| Host-visible invocation | **80.4–80.8× real time** | **145.721–146.407 ms** |
| Waveform correctness | **Exact PCM** | 26 confirmation runs plus 5 runs with a second seed |

The benchmark starts with supplied acoustic representation and controls; it **does not include text normalization, phonemization, the stock linguistic front end, or the decoder**. Exact PCM means byte-for-byte agreement with the *integer layer-by-layer generator reference under the same weights and supplied normalization*, **not** bit identity with upstream PyTorch's floating-point output.

The qualified candidate is preserved as a **reproducible experimental patch**, not silently substituted for the repository's default generator. Faster diagnostic variants exceeding 120× bypass learned source residuals or change activation arithmetic and **do not preserve the same audio**; they are not equivalent-quality benchmark claims.

Read the [November 19 throughput report](generator-depth-first-throughput-sm8550-20261119.md) for candidate/control comparisons, SHA-256 checks, per-run timing, negative results, and reproduction steps.
