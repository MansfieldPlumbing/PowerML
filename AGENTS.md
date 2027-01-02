# PowerML — AGENTS.md

## No interpreted builds

**We do NOT compile or build anything interpretively.**

**Scott refuses interpreted builds. Nothing of ours builds or runs through the PowerShell interpreter: not a builder, not a kernel script, not an on-chip program, not a fixture maker. PSC compiles it first.**

- Compile each one once, keep the result by the SHA-256 of its source and of `PSC.ps1`, and compile again only what changed.
- Compile time is no reason to leave something as a script. Neither is "it is only 2 seconds" or "it is only an experiment".
- The one bootstrap: `PSC.ps1` runs as a script to compile. It compiles, and does nothing else that way.
- A script here that still runs interpreted is a fault to fix, not a pattern to copy. Do not write a new one. If you cannot compile what you need, say so to Scott and stop.

**The compiled path already exists. Use it; do not design another.**

- PSC's kernel classes are compiled: `StepList`, `Weave`, `ProgramPlan`, `StepRunner` and `TernaryKernels` are in the `HexagonExecution` faculty. `experiments/ring-stream/Use-BuiltFaculties.ps1` builds the faculties once for each `PSC.ps1`.
- A builder of ours is compiled as `experiments/bonsai-resident` does it: its types and functions live in `PowerML.ps1`, `New-BonsaiGateNativeAssembly.ps1` compiles them with `PSC.ps1 -Mode Compile`, and `New-BonsaiGateResidentEmission.ps1` calls the result.
- The ring-stream, feed-forward and attention builders went around this: they dot-source kernel and program scripts. Move them onto the path, library bytes unchanged. Do not copy them.
- The path is not yet free of scripts: `New-BonsaiGateResidentEmission.ps1` still dot-sources `Invoke-HexagonDevelopment.ps1` and `src/jobs/PowerML.ResBlockRun.ps1`. Those are to be compiled too. Remove this line when they are.

## Before you write a Hexagon builder, look here

The fast path exists. **Build the library once and send the work as data.** Don't write a builder that is already here, and don't build a new library for each variant.

| You want to | Use |
| --- | --- |
| Try a change to a Kokoro kernel | `tools/Export-LiveGenerator.ps1 -KernelsOnly`: 14 s, where the whole library takes 52 s, and the same bytes ([docs/Kokoro.md](docs/Kokoro.md)) |
| Run a model, a layer or a new input | One library, and lists of 32-byte steps in the data file. PSC's `ProgramPlan` shares the steps among the threads and `StepRunner` walks them ([how](https://github.com/MansfieldPlumbing/PSC/blob/main/transfer/hexagon-kernels/README.md#many-calls-as-one-program)) |
| See it done | `chatterbox/hexagon/New-VocoderJob.ps1`: a new sentence fills places in the data, and nothing is built again. `yue2/phone-test/New-WriterProgram.ps1` writes the lists, `New-WriterTest.ps1` the library. `demucs/hexagon` and `mage/phone-test` do the same. All four put the phone wrapper around `StepRunner` with `New-PowerMLStepJob` (`src/jobs/PowerML.StepJob.ps1`) |
| Load PSC's compiled tools | `Import-PowerMLPsc` in `src/hexagon/PowerML.Psc.ps1`. It builds them once for each `PSC.ps1` and keeps them in `build/psc`. Then `Import-PowerMLExecution` in `src/hexagon/PowerML.Execution.ps1`, before PSC's kernel scripts: they need it since December 31 |
| Write or change a Bonsai builder | Compiled, as `experiments/bonsai-resident` does it (see "No interpreted builds"). `experiments/ring-stream/Use-BuiltFaculties.ps1 -Psc <PSC.ps1>` builds PSC's compiled parts once after each pull, about two minutes on a four-core Linux machine |
| A new vector or matrix kernel | PSC's `transfer/hexagon-kernels` first. Most exist |

- **These are data, not new libraries:** rows in a block, which layer, tiles ahead, timed or not. A new kernel or another division of the threads is a new library.
- **A list picks the work between passes, never inside one.** The inner loop stays compiled, as the reference pipeline below says.
- **On the OnePlus 11:** YuE2's writer, one Mage layer and an older Chatterbox build ran from lists, with their own walkers. `StepRunner` ran one Bonsai projection on six threads, exactly (`experiments/bonsai-resident`). Not run there yet: `StepRunner` with more than one phase, or with any of those four models.

## 1. Authority and purpose

Read `C:\Dev\AGENTS.md`. This is additional PowerML policy, not an exception to governing invariants. Only Scott may authorize exceptions or policy changes. Follow applicable NIST standards.

**Parameterize reusable work; use or improve existing general-purpose engineering scripts in `C:\Bin\Scripts` for routine cross-project operations, and clean up temporary files, artifacts and worktrees.** Mature general facilities migrate into PSC's API.

PowerML is a native computational system, not a reimplementation of the conventional ML stack. Prioritize low-bit computation, edge devices, hardware utilization, composability and control over execution through typed PowerShell and PSC.

`PSC.ps1` is the architectural archetype. Converge production logic toward a coherent, self-contained `PowerML.ps1`, following PSC's typed object model, semantic organization and compilation facilities. Preserve required platform-native and managed artifacts. Concatenation or a façade over unrelated runtimes is not convergence.

Keep model selections, versions, inventories and paths in code, manifests, tests and records, not AGENTS.md.

## 2. Discovery, currency and ownership

Inspect PSC, PowerML, Subsystem, active branches/worktrees and relevant historical donors before proposing a facility. Trace callers, bindings and ownership. Record revisions and symbols; reuse canonical facilities first.

**Before recommending a model, method, algorithm, representation, quantization or execution strategy, investigate the latest available alternatives.** Familiarity, training-cutoff knowledge, memory, old benchmarks and existing integrations are not substitutes for current research.

- Search current primary sources: papers, repositories, releases, specifications, model cards, original weights and measurements. Verify dates, revisions and availability. Search beyond ML.
- Compare serious alternatives against actual workloads, hardware, resource budgets and architecture. Establish obtainability and compatibility. Distinguish original weights from third-party quantizations, conversions and repacks.
- Qualify benchmarks by task, precision, context length, prompts, sampling, reasoning budget, tools, agent scaffold, execution framework and hardware. Model scores are not agent scores; framework-supported scores are not native-device evidence.
- Record survey date, alternatives, sources, measurements, limitations and recommendation rationale. Distinguish verified findings, reported claims, estimates and hypotheses. If current discovery is unavailable, mark the recommendation provisional; do not treat it as an established implementation decision.
- Refresh discovery when revisiting consequential recommendations. Prior adoption proves neither suitability nor authority to continue. Latest does not mean best; select on evidence and do not initiate unrelated migrations without authorization.

**PSC owns all reusable compilation and lowering**: binding, layout, instruction selection, encoding, emission, scheduling, linking, loading, native execution, memory and synchronization. Consolidate downstream lowering into PSC; no second compiler/emitter. PowerML owns domain semantics, composition, numerical algorithms, inference and weight interpretation. Evaluate host/runspace ownership according to PSC and Subsystem capabilities; present boundaries are not permanent. Escalate ownership changes rather than duplicate facilities. Cross-device Direct3D and WinUSB remain in their designated repository until Scott authorizes consolidation.

## 3. Governing research space

**Investigate computation according to its intrinsic mathematical structure, information requirements and physical capabilities, not the discipline that named it.** No published model architecture, ML operator vocabulary, tensor representation, training convention or graph format dictates our implementation.

- Graphics, signal processing, numerical analysis, scientific computing, information theory, compression, control, compilers, databases, operating systems, telecommunications and hardware architecture are equally legitimate sources of mature mechanisms.
- Discover cross-domain relationships: recurrence, rotation, phase, periodicity, modulation, filtering, transforms, interpolation, reduction, indexing, dependency, locality, lifetime, synchronization and feedback. Search for mechanisms solving the problem, not similarly named operators.
- Reuse, compose, specialize and transform established primitives before inventing new ones. Adopt the useful mechanism in its canonical native owner, not its foreign stack.
- Establish semantic compatibility: dimensions, axes, domains, invariants, precision, boundary conditions, state and error propagation. An analogy is not equivalence; compatible arithmetic does not imply compatible learned representations.
- Learned weights, procedural algorithms, relations, lookup structures, explicit state and feedback may coexist or replace one another when the intended result is established. Not every problem requires a neural network.
- Explore alternate representations, decompositions, fusion, reordering, depth-first execution, streaming, incremental computation, recurrence, conditional execution, alternate bases and quantization. Preserve causal dependencies; qualify semantic changes.
- Do not manufacture a universal IR, operator registry, graph interpreter, scheduler, mutation framework or abstraction layer just because domains share a concept. Establish a concrete missing capability.

Research broadly; integrate only with evidence and authorization. Preserve objectives, defaults and acceptance criteria.

## 4. Hardware and execution

Treat physical resources as complementary capabilities, not fixed workload categories.

- Investigate mature hardware primitives. Retained graphics state, tiling, visibility, compaction, reductions, indirect execution, texture-oriented operations and pipeline overlap may be useful outside rendering; DSP and accelerator mechanisms can likewise transfer across domains. Establish applicability.
- Characterize throughput, occupancy, bandwidth, transfer latency, cache behavior, on-chip storage, residency, alignment, synchronization, dispatch overhead, energy and sustained thermal behavior. Peak arithmetic throughput is not end-to-end performance.
- Treat data movement as a cost. Investigate packing, retention, reuse, procedural generation, overlap and transformation at transfer boundaries. Optimize the whole producer/consumer chain.
- Execute depth-first. The reference pipeline below is binding.
- Prioritize low bits and edge devices. Select precision by measured quality, stability, arithmetic behavior and total cost; fewer bits do not establish speed or quality.
- An authorized heterogeneous design is not a fallback. Never silently transfer required native accelerator work to another backend to pass a test. Distinguish reference, experimental and production execution.
- Use permitted platform and hardware facilities directly through PSC. DirectML is not an implementation backend. Do not reintroduce it or another external ML runtime to bypass missing native capabilities.

### Reference pipeline for Hexagon model execution

**Kokoro's depth-first streaming generator is the reference pipeline for running models on Hexagon, Bonsai included. This section is binding.** When in doubt, and before designing anything, read `src/jobs/Kokoro.Generator60x16Run.ps1`.

- **Before any Bonsai work, read [docs/bonsai-on-hexagon-design.md](docs/bonsai-on-hexagon-design.md).** llama.cpp and other runtimes may be read for facts about the chip, never as the design.
- Each result goes straight to its consumer and its space is reused. No whole-layer intermediate inside a layer, no layer-first path outside test oracles, no copying weights through staging buffers, no scatter/gather.
- Live state stays in VTCM, in one long call with fixed thread roles. Keep HMX fed and queue weights in sweep order. No generic list runner in the inner loop.
- Language models have two schedules, prefill and generation.
- **The yardstick is keeping HMX fed.** Lead every timing with the share of wall time HMX is busy, then name what it waited on when it was not: weights, vector work or a handoff.
- Do not fall back on common ML-runtime designs. A departure needs a measurement and Scott's approval.
- Why this pipeline: it measured 214.5 times real time for the generator alone (median of 15 runs) and 200.1 times end to end, warm (one run; a repeat gave 197.3). The numbers and their conditions live in [docs/benchmarks.md](docs/benchmarks.md).

## 5. Formats, representation and native ownership

**SafeTensors is the default model-weight interchange format. PowerML owns the computational contract.** Weights are data, not an executable program or an obligation to reproduce another framework's semantics.

- Interpret the necessary model semantics explicitly in typed PowerShell. Separate source weights, typed objects, native numerical/storage layouts, emitted instructions, transient state and application behavior.
- Existing GGUF and ONNX parsing facilities may be used only for offline inspection, extraction, conversion, provenance and authorized reference analysis. Do not execute either format, interpret its graph as a runtime program, implement its operator compatibility contract or undertake support for its layout, scheduling, quantization or lifecycle conventions. These are not supported runtime model formats.
- Seek original SafeTensors weights before converting another distribution. Establish the meaning, provenance and precision of extracted data; a lossy repack of quantized weights is not the original model.
- Define native packing, calibration, scaling, alignment, residency and state according to the computation and hardware. Verify the representation against its source values and intended numerical behavior. Do not let a file format dictate execution.
- All implementation source, including experiments and tests, must be typed PowerShell under PSC's STS contract. No C, C++, C#, Python, Add-Type, foreign executable strings, external compilers or ML runtimes.
- **No runtime interpretation.** Compile all executable behavior through PSC before invocation, including dynamic or modified source, scriptblocks, ASTs, bytecode, IL, operators and graphs. No eval, interpreter, interpreted fallback or second execution engine. Native APIs, typed data processing, compiled dispatch and PSC compilation before invocation are not interpretation. A compiled wrapper around an interpreter is still prohibited. This covers builds: see "No interpreted builds" at the top.
- External tools may be studied or used as explicitly authorized independent test oracles, out of the production path. Extend PSC for genuinely missing general-purpose facilities; do not create a second compiler or interpreter.

## 6. Computational mutability and composition

A stored model is not the agent or its entire live computation.

Preserve the ability to inspect, intervene in and recompose computation at meaningful semantic boundaries where contracts and scope permit. Representation, execution, composition and retained state are independently investigable aspects of the system.

Research directions include:

- **Execution mutation:** alter placement, movement, packing, routing, residency, synchronization, scheduling, fusion and order while preserving specified semantics.
- **Composition mutation:** select, share, substitute, specialize, combine, omit or repeat computational stages. Investigate conditional paths, recurrent depth, procedural participation and composition across domains.
- **Weight and parameter mutation:** choose compatible weight versions, change representations or precision, apply corrections or adapters, modify selected parameters or transform data at existing loading and transfer boundaries. Keep original artifacts intact.
- **Activation and state mutation:** intervene in intermediate values, masks, recurrence, attention or other meaningful retained state. Distinguish altering computation from choosing a different output.
- **External control:** investigate tokenization, context construction, memory, cache selection, output constraints, sampling and orchestration. An agent may change its effective computation across turns without changing the underlying weights or retraining a model.
- **Cross-domain reuse:** use mature computational primitives for different purposes where the mechanism's contract can be established, rather than assume identical learned behavior.

For any intervention:

1. Identify the actual semantic boundary, owner, producers, consumers, types, identities, layout, precision, lifetime and state dependencies. A convenient callback or buffer address does not establish semantic identity: storage may be reused, operations fused and schedules changed.
2. State whether the experiment preserves computation, approximates it within declared tolerances, or intentionally changes behavior. These have different acceptance requirements.
3. Establish compatibility beyond shape equality: embeddings, learned feature spaces, vocabulary mappings, normalization, conditioning, recurrence, quantization and positional semantics as applicable. Tokenization changes may require correspondingly different embeddings, output rows, positions and history.
4. Account for all affected state. Rebuild, invalidate or migrate caches, recurrent state, generated bindings, packed buffers or downstream representations as required. Mixed-version computation histories are valid only as explicitly specified experiments, not claims of parity with a consistently executed model.
5. Establish a safe transition boundary. Respect buffer ownership, leases, fences, memory visibility, aliasing, alignment, asynchronous transfers and device lifetime. Complete prior readers and writers and publish new state only when ready. Never mistake corruption or a race for useful emergent behavior.
6. Keep interventions attributable and reversible where practicable. Record artifact identities, input, intervention location and timing, parameter versions, state disposition, device and emitted implementation. Use a fixed control, paired comparisons and reproducible conditions.
7. Demonstrate intended behavior, quality, continuity, numerical consequences and actual execution cost on meaningful tasks. A changed output proves a change, not improvement. State whether further learning or calibration is required.

Use existing typed facilities; research directions do not authorize new subsystems or production mutations.

## 7. Protected production paths

- Trace actual execution through entry points, manifests, resources and callers. Artifact identity, not an old measurement or file date, establishes the baseline.
- Extend the canonical implementation. Keep historical controls until replacements are proven and authorized; records are evidence, not instructions to revive removed paths.
- Preserve public APIs, ABIs, installed package identifiers, resource schemas, pinned digests and artifact compatibility unless Scott authorizes a change. Preserve history through renames. Shared code uses the PowerML namespace; domain-specific code retains its domain identity.
- Preserve arbitrary-input and streaming operation, continuity and state across spans. Do not add passage-specific patches or resets to improve fixtures. Preserve speech conditioning, voice levels and phase/state contracts.
- Keep tests, documentation, evidence, CI and assets separate as appropriate. Give every experiment a disposition: integrate, retain as isolated evidence, or remove. No permanent transitional wrappers or parallel production paths. Preserve notices, attribution and provenance.

## 8. Verification and release

### General

Quality precedes speed. Exact, approximate and intentionally changed computations have distinct acceptance criteria.

- For parity-preserving changes use the established reference, exact input and output artifacts and the required bit-for-bit or numerical comparison. Matching inputs and successful compilation alone do not establish output parity.
- For changes to precision, excitation, conditioning, style, padding, rounding or observable semantics, identify the affected outputs and follow the appropriate quality gate. Obtain Scott's approval before promoting any changed default.
- Label results by device, revision, input, actual backend, precision, workload, state/cache conditions and measured boundary. Separate kernel/DSP, invocation, transfer, synchronization and actual end-to-end results. Distinguish simulator results, estimates, prepared inputs and historical measurements from live results.
- Restore assets using the authorized restoration script; build from the current `PowerML.ps1` against the applicable current PSC checkout. Verify actual emitted artifact identities and test the package.
- Use `./Invoke-PowerMLDevelopment.ps1` in verification mode and `./Test-PowerML.ps1 -Package <folder>` as applicable. Discover current commands from the checkout rather than invent another harness. Require physical-device acceptance for hardware work. Authorized simulator/assembler checks are independent oracles, not physical-device timings; their proprietary files stay out of Git.

### Protected depth-first streaming generator

These existing requirements remain binding independently of model selection.

- Only one agent at a time may change generator code; ask Scott before starting.
- Preserve the depth-first producer/consumer architecture, arithmetic and continuation state. Do not replace it with a layer-first or approximate generator or sacrifice its default to fit smaller hardware.
- Preserve the approved default 8 MiB VTCM layout. A smaller-capacity device requires an independently authorized layout with proven residency, identical arithmetic and byte-identical sound; changing one span or tile setting does not establish that it fits.
- Establish the control by its actual emitted library SHA-256 and executable path, not simply its Git revision. Historical windowed builds are reference controls, not the current live generator. The retired October lighthouse recording must not be reused for testing or playback.
- Test arbitrary text Scott can choose, end to end, with the current paired build. Compare PCM before accepting timing. Judge sound with the application's actual voice levels. Require exact sound or Scott's listening approval; do not promote an unapproved candidate or switch to the default. Bank verified cumulative gains.
- Use `tools/Invoke-GeneratorTailProbe.ps1` with `-Silent` and, for output-changing candidates, `-ExpectedPcmSHA256`; do not play unverified PCM. Use the live path for live throughput claims.
- Test `tools/Test-LiveInput.ps1` and every part of `tools/Test-LiveSession.ps1` both with and without `-FollowPitch` for affected live paths. Verify continuity of state across spans; steady per-voice levels must never be replaced by per-passage levels.
- Run `tools/Invoke-HexagonSimulator.ps1 -Mode Check` before releasing a library. Respect issue-unit constraints, including HVX loads and stores. Prior performance does not excuse illegal packets.
- Fix general packer, emitter, scheduler and instruction defects in PSC, not in one kernel. Keep domain-specific computation out of PSC.

## 9. Repository operation and completion

Generate README.md from docs/README.template.md with `tools/Update-Readme.ps1`. Edit the template and regenerate the committed README; CI checks it on pull requests and main.

- Before edits, inspect Git status, repository root, HEAD and worktrees. Fetch and compare relevant upstream branches, including PSC. Respect concurrent work. Use PSC's project API to analyze relationships; check generated bindings, delegates and loading sites before declaring a unit unused.
- Before commits, run `./Invoke-PowerMLDevelopment.ps1 Files` on staged changes. Inspect files and diffs for credentials, private data, prohibited source and local paths before publication. Never rely on post-push checks. Do not extend historical prohibited-source exceptions or allowlists.
- Keep weights, media, private assets and prohibited material out of Git. Record original sources, versions, input/output SHA-256 digests and reproducible authorized acquisition or build commands. Preserve historical evidence. Do not weaken CI or guards.
- Follow parent coordination, security, CI, integration and cleanup policies. Push alone is not completion; never discard dirty, unmerged or local-only work.
- Report actual results, limitations, consequential decisions, reuse evidence, changed symbols and commits, test and CI receipts, integration and cleanup status. Escalate blockers; no surrogate successes. Do not publish beyond authorization.

Re-read governing instructions after compaction or handoff.

## Repository hygiene

- Keep secrets, credentials, private identifiers and workstation-specific absolute paths out of tracked code, documentation and comments. Keep private data out of logs and artifacts.
- Discover paths portably or accept explicit parameters. Use portable examples and document supported defaults.
- Scan staged changes and the pull request diff for secrets and local paths. Run the repository checks before committing and publishing.
- Preserve published history. Do not rewrite it or force-push. If exposure is detected, stop publication and notify Scott. Removing a file does not remove it from history.
