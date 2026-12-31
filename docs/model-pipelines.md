# How the models get onto a chip today: keep, fix, drop

Read on December 30, 2026: PowerML main `bc9b9a4` and the branches `bonsai-27b`, `mage-layer-test` (`2839cc5`) and `bank-switch` (`ad91124`), PSC `5ea5576`, Subsystem `fe44940`. Nothing in shared code was changed. This is a list to decide from.

One path was followed through each model: weights in, layout, kernels, fast-memory plan, the program that walks the steps, how it reaches the phone, and how it is proven.

## Each step, and who does it best

| Step | Best today | The others |
|---|---|---|
| Weights in | **Qwen and Bonsai**: PSC's `Safetensors` reader, compiled, with hashes pinned in the script (`qwen/Qwen.ps1`) | Chatterbox has two readers of its own that look through the header with patterns (`Chatterbox.Generator.ps1:33`, `Chatterbox.Speech.ps1:82`). Demucs has one in `Demucs.ps1:744` and another in `directml/Demucs.ps1`, copied from Stable Diffusion. YuE2 reads GGUF while it builds (`New-WriterProgram.ps1:27`), which `AGENTS.md` allows only for looking. Kokoro reads `.pt` |
| Weights to the chip's order | **Mage**: one compiled class, exact on every PC, a hash at each stage (`mage/phone-test/MageWeights.ps1`) | Each of the others has its own |
| Kernels | **PSC's `transfer/hexagon-kernels`**, used by Demucs, Chatterbox, YuE2 and Mage, with a test for them all | Kokoro has its own in `src/kernels`, older and further tuned |
| Fast-memory plan | **Chatterbox**: PSC's `ProgramBuilder` finds room, brings weights in, and refuses a matrix read across a page (`New-VocoderJob.ps1:31`) | Demucs has a planner of its own of about 3,600 lines. YuE2 has a small one. Mage's steps came from throwaway code outside the repository, so `layer.br` can't be made again. Kokoro is placed by hand |
| Depth first | **Kokoro**: tiles of 32 frames, state kept between spans, memory that doesn't grow with the text (`Kokoro.Generator60x16Run.ps1`) | Chatterbox goes in windows. YuE2, Mage and Demucs go layer by layer |
| Who does what when | **PSC's `ProgramPlan`**: made ahead, no lock on the chip | Demucs, YuE2 and Mage each have a plan of their own |
| The program that walks the steps | None. It exists four times: `New-VocoderJob.ps1:105`, `DemucsPhoneJob.ps1:111`, `New-WriterTest.ps1:56`, `New-MageLayer.ps1` (Mage). 27 of the 41 lines of Chatterbox's are in Demucs's word for word | Kokoro's workers are part of its generator |
| Giving up when a thread waits for ever | **Kokoro**: a limit of one second (`Kokoro.Generator60x16Run.ps1:93`) | The other four have none. Their wait goes round until the number comes (`wait_more`) |
| Getting onto the phone | **`tools/Test-PhoneRoot.ps1`** on branch `phone-root-test`: PSC writes the arm64 program, no app. Only tried on a stand-in | All the others go through `tools/Invoke-GeneratorTailProbe.ps1`, which borrows the Kokoro app, swaps its two startup scripts and puts them back |
| Proof against the original | **Bonsai and Qwen**: every next-token chance against the published code | All have a reference. Demucs and Chatterbox compare sound in dB, Mage and YuE2 compare hashes and tokens |
| Proof on a phone | **Kokoro**, and Mage's one layer: the same numbers as expected, with logs in the repository | YuE2's writer ran with every token right. Demucs and Chatterbox ran as older builds, patched by hand; the current ones only in a simulator. Bonsai and Qwen never |

## Keep

1. **PSC's kernels, `ProgramBuilder` and `ProgramPlan`.** They are the shared pipeline already. Chatterbox shows a whole model on them.
2. **Kokoro's generator as it is**, with its state check. It is the best proven thing here. Moving it onto the shared parts would risk that for no speed.
3. **PSC's `Safetensors` reader**, and hashes pinned in the script.
4. **Asking the phone for 4 MB pages.** Not asking crashed the first phone builds of Demucs and Chatterbox.
5. **ADB as root, with PSC writing the program**, once the phone agrees.
6. **Drift against the published code** as the pass mark for language models.

## Fix, in this order

| | What | What it touches | Why here |
|---|---|---|---|
| 1 | **One program that walks the steps, in PSC**, with the one-second limit in its wait | New in PSC beside `Programs.ps1`. Then Chatterbox, Demucs, YuE2 and Mage call it and lose their copies | Everything new needs it, and it is the only one of these that can hang a phone |
| 2 | **One way onto the phone**: `Test-PhoneRoot.ps1` grows from its test into the runner | `tools/`. The old runner stays for Kokoro's app | Needs the phone test's answer first |
| 3 | **One table for big buffers**, below | PSC's `HandleTable`, and the program from 2 | Bonsai, YuE2 and Mage together don't fit without it |
| 4 | **One reader**: Chatterbox, Demucs and YuE2 move to PSC's | Their opening functions. YuE2 needs its weights as SafeTensors, as was done for Bonsai | Small and easy to check: the same numbers must come out |
| 5 | **Mage's planner in PowerShell**, on `ProgramBuilder` | `mage/phone-test` | Without it nobody can change that layer |
| 6 | **Demucs onto `ProgramBuilder`** | `DemucsPhone.ps1` | Biggest change, least gain. It works, so it goes last or never |
| 7 | **Bonsai and Qwen on the phone** | New, on 1 to 3 | Row kernels exist from YuE2; the Hadamard step and three-to-the-byte weights are new |

Fix 1 changes the libraries of four models, so each needs its simulator check again, and the phone after that. Kokoro isn't touched by any of these.

## Drop

- Borrowing the Kokoro app for models that aren't Kokoro, once fix 2 has run on the phone.
- The second and third SafeTensors readers, after fix 4.
- Several DSP sessions as a way round the 2 GB. One session is decided, and the phone refused to reserve a second one anyway (code 20, `evidence/reservation-final.txt`).
- The mapper in `experiments/bank-switch/BankSwitch.Mapper.ps1`: `HandleTable` already does that, with more care. The measurements stay.

## One table for big buffers (proposal)

The question was whether mapping, changing the runspace and issuing handles are different things. They are different jobs that can share one record:

- **The handle is the name.** PSC's `HandleTable` already gives one with a generation number, so an old name can't reach a new thing. It counts who is using it, and it can wait for a fence before it lets go.
- **Mapped is a state.** The cell holds a buffer: its file number, its size, its address for the processor, and its address for the chip, 0 while it isn't mapped. Asking to use it maps it. When nobody uses it, it may be unmapped to make room.
- **The runspace owns the table.** When the runspace goes, so does everything it owns.

What is missing is one class for the buffer and the rule for which one leaves when room is short. For a model the order is known ahead, so the plan can say it: map the next one while this one is read. That overlap is unproven. The one phone run that tried it stopped at its first swap (`bank-switch`, `evidence/overlap-device.txt`).

What it would cost for Bonsai, from the phone's own numbers: with windows of 256 MB the median switch took 2.8 to 3.6 ms. 5.98 GB is 23 of those, so about 65 to 80 ms for each word if nothing overlaps. Reading those bytes takes about 120 ms at 50 GB/s. So overlap matters.

What isn't known: whether one session can go through 6 GB at all. Two GB in at once is the most seen, as eight pieces and as twelve. A run that kept only one window in at a time was refused too, once 3 GB of buffers existed (`evidence/window-only-limit.txt`). `Test-PhoneRoot.ps1 -Runs turns` asks exactly that.

## Gemini's review, point by point

| Its point | Holds? | What the code or a test shows |
|---|---|---|
| The packet packer should use a compiled table of legal combinations | **No** | Every combination of units and slots in PSC's catalog was tried, 9,086 legal ones. The greedy filler found a place for all of them. A table would change nothing |
| Loops need a formal lower bound on their length | **Already there** | PSC's `PacketIssue` works out the bound from resources, overlaps loops and replays the result. The plain list packer doesn't, and only straight code uses it |
| The state check should say where an unknown byte came from | **Half** | It names the kernels and addresses that wrote unknown bytes. It doesn't name the step that forgot to save. A small, real fix in PSC |
| The state check needs finer rules for comparisons | **No** | It marks whole 64-byte lines and carries real scalar values, so those rules have nothing to work on |
| Fast memory should be placed by a method, not by hand | **Yes, for Kokoro only** | `Kokoro.Generator60x16Run.ps1` and `Kokoro.DecoderRun16.ps1:57` place it by hand, with 1 MB guards. PSC's `ProgramBuilder` already does it for new models |
| A thread stuck inside a matrix instruction isn't covered by the time limit | **Yes** | Known and written down. Worse: four of the five step programs have no limit at all (fix 1) |
| Frame ring has no proven order between threads | **Yes** | `modules/Console.psm1:14` says so itself: plain reads and writes, for now |
| Style keys are joined into text and split again | **Yes, small** | `ConsoleDiff` in the same file |
| The build graph should skip steps whose inputs didn't change | **Yes, small** | `Resolve-StepOrder` in `setup.ps1` only remembers what ran in this process |
| Handles should put "empty" into the generation number | **Not needed** | `HandleTable` keeps a state beside the generation and checks both |
| Clearing `_labelInfo` is a workaround | **Yes** | Described in Subsystem's `docs/lowering.md:87`. It goes away as PSC takes those calls over |
| Check the emitted code with Microsoft's verifier | **Not checked** | Reasonable as an outside check, never as part of the product |
| Defender events should be joined by detection ID | **Not checked** | No code for it was found in PSC, PowerML or Subsystem |

Gemini read an older export: several files it names (`FrameRing.cs`, `BuildGraph.cs`, `NativeSurface.cs`, `ILStackAudit.cs`) are not in Subsystem's main any more. Nothing in the review changes the order above.

ChatGPT's roadmap agrees on the first steps: one session, a list like this one before any shared change, and a handle that isn't the same thing as a mapping. Its draft head, attention and cache plans come after fix 7 and weren't checked here.
