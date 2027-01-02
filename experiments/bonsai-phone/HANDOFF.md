# Taking over the phone runs (written 2027-01-01, evening)

Exact local paths are not here (this repository is public). The session on the same PC finds them in Claude's project memory, `phone-handoff.md`.

## State

- **Real words: done.** `qwen/Qwen.ps1` + `Layers.ps1` on the OnePlus 11's processor answered "What is the capital of France?" with "The capital of France is **Paris**." Loading 16 s, the 19-token prompt 155 s, then about 8 to 9 s a token (0.11 a second). Resident memory 8.4 GB, Android let it hold that. The same program writes 1.3 tokens a second on the PC. Why the phone is this much slower is not measured: Vector512 run as 128-bit pieces, five threads across unequal cores, and 1.6 GB swapped while loading are guesses.
- **The weights are on the phone**, complete and checked: `files/bonsai/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors` in the app `dev.mansfieldplumbing.kokoro` (5,982,857,216 bytes, SHA-256 `a333d642...98029568`), with `merges.txt` beside it. The pieces in `/data/local/tmp` are gone. Do not uninstall the app or clear its data.
- Records of tonight's kernel runs: draft PR 93.
- The self-writing run record that Scott asked for (commits, hashes, command, every call, clocks, temperatures, charging) is not written yet.

## The adb

The platform-tools `adb.ps1` (a holder copy that takes `-NativeArtifact`, `-NativeSha256`, `-RegistryRoot`), with `PLATFORM_TOOLS_ADB_KEY` set. Not Google's `adb`. It sends about 4 MB a second and reads a whole file into memory, so files over 2 GB go in pieces.

## Phone rules

- Never run a DSP library that keeps DMA descriptors in fast memory (VTCM). It very likely restarted the phone.
- The phone is also the PC's internet and Scott's daily phone: check it is idle, not warm, and charging or charged.
- A run is right only if every call has `rc=0 done=1 wrong=0` and the restore line says nothing changed or missing.

## Commands

Words (from this branch; the compiled layers and readers are those `Qwen.ps1` makes in `build/qwen`, and the runner and emission folder those `Invoke-RingStream.ps1` leaves in `build/ring-stream`):

```powershell
./experiments/bonsai-phone/Invoke-BonsaiPhone.ps1 -Prompt 'What is the capital of France?' -Runner <build/ring-stream/base/tools/Invoke-GeneratorTailProbe.ps1> -Emission <build/ring-stream/library> -Layers <build/qwen/8BC358B0...dll> -Readers <build/qwen/readers-...> -Merges <merges.txt> -Adb <adb.ps1> -Most 16
```

Set `$global:PSDefaultParameterValues['adb.ps1:...']` for the three adb parameters first. The runner stops a run after 600 s; `-Seconds` (default 480) stops the writing before that.

Table check (PowerML `experiment/bonsai-table-scale-20270102` at `264f3fc9`, PSC `7c00d7a3`):

```powershell
./experiments/ring-stream/New-TablescaleFixture.ps1 -PscPath <PSC.ps1> -Out build/ring-stream/tablescale
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc <PSC.ps1> -Check build/ring-stream/tablescale
```

The ends (PowerML main; library `53219843...677AB`, with the layer reference's values and the PSC `experiments/bonsai-ends/README.md` names):

```powershell
./experiments/bonsai-ends/New-EndCallFixture.ps1 -Weights <weights folder> -Values <values> -Psc <PSC.ps1> -Rows 1
./experiments/ring-stream/Invoke-RingStream.ps1 <phone arguments> -Psc <PSC.ps1> -Check build/bonsai-ends/end-1
```

Then `-Rows 4`, then `-Timed`.

`<phone arguments>` are `-NativeArtifact -NativeSha256 -RegistryRoot -Adb`. Prism's deep two-output matrix pass is not to be probed on the phone until main/duet has checked it in the simulator. The 13 unpack cases are off.
