# PowerML: read this first

The project is PowerML, and its speech model is called Kokoro. Code that any model uses carries the PowerML name, and code that only the speech model uses carries Kokoro. `Kokoroku` was an earlier name for the speech model; the names that still carry it, and why, are under Names below.

The speech model here is its own system. It is written in PowerShell, compiled by PSC, and speaks through a generator emitted from PowerShell for the Hexagon DSP. Its voice comes from the Kokoro-82M model, credited in `NOTICE` and `THIRD_PARTY_NOTICES.md`. This is not stock Kokoro. Don't bring in its Python package, PyTorch, ONNX or espeak. `Stock` here is only a reference to compare against.

This page names the current way to do each job. If a file, a result or your memory says otherwise, this page wins. When you replace something, remove the old one and change this page in the same commit.

## The current way

| Job | Use |
|---|---|
| Text to speech, front end | `PowerML.ps1`. Its default composition is `Preferred`. `PowerML.psd1` lists every stage, resource and digest. |
| Voices | `PowerML.psd1` `Voices`. Heart is the default. A new voice needs Scott's ear. |
| Generator | The live generator: one call from start to stop, any length. `tools/Export-LiveGenerator.ps1`, then `tools/Set-LiveRun.ps1`. The build checks that the state it keeps between spans misses nothing. `tools/New-LivePackage.ps1` puts all it runs with into one folder. To try a change to a kernel, `-KernelsOnly` with the last build's `-Work`: about 14 s instead of a minute. Two switches are off by default: `-PairAverages` leaves out 4 of 24 residual pairs and changes the sound, which is not approved yet; `-ProfileTiming` adds clock readings. Judge sound only with the voice levels the app makes: a test file with older ones baked in sounds clipped. |
| Feeding it | `src/runspace/Kokoro.LiveSession.ps1` and `Kokoro.LiveInput.ps1`. |
| Voice levels | One steady set per voice, in `student/voice-levels`. This is the default everywhere. `FollowPitch` (a session setting, and `-FollowPitch` on the live phone run) makes them follow the running pitch instead. Never one set for each passage or cut of the text. |
| Phone run | `tools/Invoke-GeneratorTailProbe.ps1 -Live -Composition Preferred -Silent`. |
| Build the pair | `./Restore-PowerMLAssets.ps1`, then `./Build-PowerML.ps1 -OutputDirectory <folder>`. |
| Tests | `./Test-PowerML.ps1 -Package <folder>`. For the live files, `tools/Test-LiveInput.ps1` and every part of `tools/Test-LiveSession.ps1`, each with and without `-FollowPitch`. |
| Reading a lyric: beats, rhymes, words that trip a singer | `yue2/song/Read-Lyric.ps1`, on the sounds from the front end in `PowerML.ps1`. `-Practice` scores it against written answers. Don't build a second one. |
| Splitting a song into six stems | `demucs/Split-Song.ps1`: one command, on a Windows graphics card (`demucs/directml/Demucs.ps1`) or a processor (`demucs/processor/Demucs-Processor.ps1`), with a mixer page. `demucs/Test-SplitSong.ps1` checks all but the model, and `demucs/processor/Test-Processor.ps1` the processor's model. Its own page is `demucs/README.md`; no part of the speech system. |
| Pictures: inpainting, outpainting, text to picture | `stable-diffusion/directml/StableDiffusion.ps1` on a Windows graphics card. Its own model and its own page, `stable-diffusion/README.md`; no part of the speech system. |
| Language model: Qwen3.5-4B, text in, text out | `qwen/Qwen.ps1`, on a CPU, with its arithmetic in `qwen/Layers.ps1`, which PSC compiles. Weights are packed as they are read, 8 bits at most. Results in `docs/results/qwen3.5-4b-first-text-20261228.md`. |
| Repository checks | `./Invoke-PowerMLDevelopment.ps1`, whose default is `Verify`. |
| DSP emitter | PSC's `Hexagon` faculty, loaded by `src/hexagon/PowerML.Psc.ps1`: instructions, packets, merging, the state check and the library writer. `Invoke-HexagonDevelopment.ps1` hands it the jobs in `src/jobs` and the kernels in `src/kernels`. Always today's PSC, never a pinned one. |
| Check a kernel without the phone | `tools/Invoke-HexagonSimulator.ps1`, on Linux. `Check` tests every packet with Qualcomm's assembler; `Run` runs the library in Qualcomm's simulator. Testing only: never commit Qualcomm's files. Its cycle counts are not phone timings. |

## Defaults that are still old

Name the current choice yourself until these change:

- `student/Invoke-HeartUtterance.ps1` runs the generator by windows. Its levels are the steady ones.
- `hexagon-sound/Generator-default.dll` in the assets is the 208x window generator, not the live one.

## Kept only to compare against

These are never a starting point. Each stays until its replacement is proven.

- The 208x window generator: `tools/experiments/generator-throughput-20261119/Export-ExperimentGenerator.ps1 -ResidentPayloads -ValidPcmSpans -DocumentStream`. Its library's SHA-256 starts `29E08729`.
- The full-precision generator, `Android-Resident-Generator.dll` in the assets.
- Compositions `Shipping` and `Baseline`.
- The original model: composition `Stock`, `tools/Invoke-KokoroPrecomputedDecoder.ps1`, `tools/Kokoro.TextEncoder.psm1`, `src/frontend` and `src/runspace/Torch.Checkpoint.psm1`.

A script that a page or comment names and you can't find was removed on purpose. The history has it: `git show 378e376:<path>`. Don't bring it back or build on it. The dated files in `docs/results` and `student/*.md` are records, not instructions.

## Names

Renamed on December 28, 2026, with `git mv`, so `git log --follow` reaches the old history. Older results, notes and commits use the old names.

| Old | New |
|---|---|
| `Kokoroku.ps1`, `Kokoroku.psd1` | `PowerML.ps1`, `PowerML.psd1` |
| `Build-Kokoroku.ps1`, `Test-Kokoroku.ps1`, `Restore-KokorokuAssets.ps1` | `Build-PowerML.ps1`, `Test-PowerML.ps1`, `Restore-PowerMLAssets.ps1` |
| `Invoke-KokoroDevelopment.ps1` | `Invoke-PowerMLDevelopment.ps1` |
| `src/hexagon/Kokoro.Psc.ps1`, `src/hexagon/Kokoro.DmaCopy.ps1` | `src/hexagon/PowerML.Psc.ps1`, `src/hexagon/PowerML.DmaCopy.ps1` |
| `src/jobs/Kokoro.ResBlockRun.ps1`, `src/jobs/Kokoro.ResidentPayload.ps1` | `src/jobs/PowerML.ResBlockRun.ps1`, `src/jobs/PowerML.ResidentPayload.ps1` |
| `tools/Kokoro.Evaluator.psm1` | `tools/PowerML.Evaluator.psm1` |
| `docs/Kokoroku.md` | `docs/Kokoro.md` |
| `Read-KokorokuResource`, `Test-KokorokuResource`, `Use-KokorokuPart`, `Get-KokorokuParts`, `Use-KokorokuTable`, `Open-KokorokuKernel`, `Open-KokorokuPackage`, `Get-KokorokuPath` | the same with `PowerML` |
| Every other `Verb-Kokoroku…` function, such as `Open-Kokoroku`, `Invoke-KokorokuStages`, `Open-KokorokuTalk` | the same with `Kokoro` |
| Functions of the renamed shared files, such as `Import-KokoroPsc`, `Get-KokoroPsc`, `Get-KokoroAdbClient`, `New-KokoroResBlockRunSteps`, `Test-KokoroJsonCensus` | the same with `PowerML` |
| `-KokorokuMode` and the other parameters of the main script (their short names `-Mode`, `-Text`, `-Out`, `-Composition`, `-Assets` are unchanged) | `-PowerMLMode` and so on |
| `$env:KOKOROKU_PSC`, `$env:KOKOROKU_ASSETS` | `$env:POWERML_PSC`, `$env:POWERML_ASSETS`; the old names are still read after the new ones |
| Type names `Kokoroku.System`, `Kokoroku.Voice`, `Kokoroku.Speech`; the live session's `.Kokoroku` | `Kokoro.System`, `Kokoro.Voice`, `Kokoro.Speech`; `.Kokoro` |

Kept on purpose, because files already built or installed depend on them:

- The phone app's package ID, `dev.mansfieldplumbing.kokoro`. It is installed on the test phones; a new ID needs a new app on every one of them.
- `Kokoroku.dll` and the names inside it: the assembly name `Kokoroku`, the type `Kokoroku.Generator`, resources such as `Kokoroku.Weights`, and the packed manifest's resource name `Kokoroku.psd1`. The prebuilt files in `assets` carry them, and a new build keeps them so that old and new packs read alike.
- The sibling assets folder, `Kokoroku-Heart-release-assets`, named by `Assets` in `PowerML.psd1`.
- The manifest schema `Kokoroku/1`, the `Kokoroku.Speaker…/1` record schemas, and every pinned SHA-256. Files whose digest is recorded (such as `student/voice-rules.txt`) keep their old wording, since a change would change their digest.
- The DSP library names and the entry they share, `libkokoro_generator_tail_skel.so` and `kokoro_generator_tail_skel_handle_invoke`, and the other `libkokoro…` and `libkokoroku_…` names: Kokoro, YuE2 and Demucs phone tests call them, and every built library would change.
- Packages packed before the rename hold `Kokoroku.ps1`. `student/Invoke-HeartUtterance.ps1` takes either name. For the phone runner, pack a fixture again with this checkout.
- Paths on Scott's PC (`C:/Dev/Kokoroku…`), branch names, and links to the old repository.

## Rules

- Listen to Scott. Follow applicable NIST standards.
- PowerShell is our SDK and runtime. Author shipping logic in typed PowerShell and compile through PSC. Preserve STS contracts. Do not add C#, Python, PyTorch or a second compiler to the shipping path.
- Ship speech from arbitrary text. The target is one `PowerML.ps1` and one managed `Kokoroku.dll` per platform. A target is not a claim that we already meet it.
- Quality comes before speed. A speedup gives the same sound to the byte, or Scott hears it first.
- Extend the existing path. Avoid parallel implementations and new harnesses.
- Before every commit, stage the files and run `./Invoke-PowerMLDevelopment.ps1 Files`. It fails on weights, pictures, video, face-swap names, C# and Python. GitHub runs it too, but only after a push, when the file is already public.
- C# and Python stay out of the whole repository, tests and experiments included. That covers C# text handed to `Add-Type` and workflow steps that run Python. Three older scripts still hold C#, listed in `Invoke-PowerMLDevelopment.ps1`; add none to them or to the list.
- For now, cross-device work lives only in the V340L-Enablement repository: Direct3D 12 between adapters, and WinUSB between a PC and attached devices. It is meant to move into PSC and PowerML later, when Scott says so. Until then, don't start that move or a second copy here. For reference only: `assets/android-reference/adb.ps1.1` is Scott's existing WinUSB client.

## The generator

- The Hexagon generator stays depth-first, with the same arithmetic on every device. Do not swap in a layer-first or approximate generator, and do not change the default 8 MiB layout to make room for a smaller chip.
- The default build is the current one, whatever its commit's date. On December 27, 2026, `19bcf10` with PSC `0e54776` built the same library as `8206a70` from December 24, byte for byte (SHA-256 `8DA42660...`). The generator commits in between added switches that are off by default and changed how the library is built. So compare the library's SHA-256, not only the commit.
- Open work, 4 MiB VTCM phones such as the SM8635 (Hexagon v73, moto razr 2024+): the program loads and an app's unsigned DSP session opens, but the chip grants 4,194,304 bytes of VTCM (probed on a Razr+ 2024, December 27, 2026) and the live generator asks for 8,126,464. A smaller `SpanTiles` is not enough: with the live settings, 40 and 80 both still need 7,208,960. Older pages say 7.6 and 5.4 MiB; don't use those figures. On December 27 Scott said that depth first should be able to work there, only more slowly. A 4 MiB layout has not been started and waits for Scott's go. It would be a setting of its own, with the same arithmetic and byte-identical sound, and the 8 MiB default unchanged. `tools/Invoke-GeneratorTailProbe.ps1 -Soc SM8635` and `student/Invoke-HeartUtterance.ps1 -Soc SM8635` already target that chip.

## Testing the generator

- One agent at a time changes generator code. Ask before you start.
- Judge a candidate on text Scott can choose, end to end, with a pair built from the current `PowerML.ps1`. Check its PCM against the control's before timing counts.
- `tools/Invoke-GeneratorTailProbe.ps1` plays its PCM unless given `-Silent`. Pass `-Silent`, and `-ExpectedPcmSHA256` for anything that may change output, so wrong audio never reaches the speaker.
- Do not promote a candidate to the default without Scott. Bank every gain that stacks.
- The packer, scheduler and emitter are shared infrastructure, meant for other models on Hexagon. They are in PSC now: fix them there, not in one kernel, and keep speech out of PSC.
- A vector load or store also occupies one of the four HVX units. The 208x generator has 180 packets that break this; run `tools/Invoke-HexagonSimulator.ps1 -Mode Check` on a library before a release.
- The October lighthouse recording is retired. Do not test against it or play it.

## Before you edit

1. Check `git status --short --branch`, `git rev-parse --show-toplevel HEAD` and `git worktree list --porcelain`. Identify the requested branch and any uncommitted work. Never overwrite local work or switch someone else's branch. To find the newest code, run `git fetch origin` first and compare with `origin/main` (`git log --oneline HEAD..origin/main`); a folder's name or date says nothing. Update PSC beside the checkout too (`git -C ../PSC fetch origin`, then compare with its `origin/main`): `Unknown PSC faculty: Hexagon` means that copy is older than December 24, 2026.
2. Follow the requested operation from its caller to the code and resources it actually uses. If Scott recalls a faster or working path, check history and artifact identity before rebuilding or benchmarking.
3. For relationships use PSC, with PSC beside the checkout, in a clean PowerShell 7.7 session:

```powershell
$psc = & ../PSC/PSC.ps1 -Mode Api
try {
    $project = $psc.EnterProject((Resolve-Path ./PowerML.ps1).Path)
    $unit = $psc.SelectUnit('ConvertTo-StudentHeartInput')
    $unit.Callees() | Select-Object To, Resolution, Reason
} finally { $psc.CloseSession() }
```

Check unresolved calls against generated bindings, delegates and loading sites before declaring code unused. Respect PSC's own AGENTS.md.

## What counts as done

- Work is done when it is committed and pushed. Commit and push as you go. A file in a chat, a zip or a local folder doesn't count, and Scott doesn't carry files between agents.
- Anything built from something else says how: the source and its exact version, the SHA-256 of what went in and what came out, and a script in this repository that makes it again. A new agent should be able to pull, run one command and get the same result.
- Weights, pictures and recordings stay out of the repository. Commit the script that fetches or makes them, with the SHA-256 to check.
- If you can't push, say so at once and name what is unpushed. Don't call it finished.
- For changes to precision, excitation, style, padding or rounding, state which outputs may change. Keep exact and approximate results separate. Matching inputs alone cannot establish PCM or listening parity.
- Label timings by device, revision, input, cold or warm state and measured boundary. Separate DSP, host invocation and text to PCM. Never present prepared inputs, estimates or old measurements as live end-to-end results.
- State what ran, what remains blocked and the next concrete action. Keep reports short. Do not publish without Scott's authorization.
