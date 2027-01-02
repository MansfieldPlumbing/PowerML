# Taking over the phone runs (written 2027-01-01, evening)

> **Old record.** What has and hasn't run has changed since. For where Bonsai stands now, read [docs/bonsai-status.md](../../docs/bonsai-status.md).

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
- The phone is in daily use: check it is idle, not warm, and charging or charged.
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

## The handover to the second session (2027-01-01, 20:25 local)

**The phone is yours.** This session starts no further phone runs.

### Checkouts (all under the PC's Dev folder, written `<Dev>`)

| Folder | Branch or commit | Uncommitted | Use |
|---|---|---|---|
| `PowerML-attn69-20270101` | detached `264f3fc9` | nothing | phone runs; holds `build/ring-stream/{base,library}`, `build/qwen`, the fixtures |
| `PSC-127-run-20270101` | PSC detached `7c00d7a3` | nothing | the PSC for phone runs; check out what each run names |
| `PowerML-hand-20270101` | `experiment/bonsai-phone-words-20270102` | nothing | this note, the words host |
| `PowerML-small-20270101` | `experiment/bonsai-recur-block-20270101` `89849dce` | nothing | recurrence schedule, PC check, four-layer comparison data in `build/bonsai-layer-reference/group0-3` |
| `PowerML-layer-reference-20261231` | detached `5b2cb5ba` | nothing | weights and reference values |
| `Kokoroku-trace-20270101` | detached `0ff3f02` | a temporary cherry-pick for one profile build, with a conflict left marked | throwaway; its results are in PowerML PR 90 |

Open drafts of mine: PowerML 90 (generator profile), 93 (tonight's records).

### Files on the PC

- `<Dev>/PowerML-layer-reference-20261231/build/bonsai-gguf/`: `Ternary-Bonsai-2.5-27B-PTQ1_0.gguf` SHA-256 `929560ec9d37cf3cadd4b00cc87b51c570082a628dd830b4692dc0b2ed18dbbe`; `bonsai-2.5-27b-ptq1_0-from-gguf.safetensors` `a333d642a1eba08abf2fb3a611455d5b3665d8e9c642aafac4d83a0798029568`; `merges.txt` `a9d356d7bdf1ef4949e3e748e95b8e10ad9d4e2e838eddc38a0a7b6b94d1db8d`.
- Reference values: `<Dev>/PowerML-layer-reference-20261231/build/bonsai-layer-reference/values`. Fixtures are made again by each run's `New-...Fixture.ps1`.
- adb, its native library and its key: paths in Claude's project memory, `phone-handoff.md`. No compiler toolchain is needed beyond PSC; this PC has no QEMU.

### Phone run, and putting the phone back

```powershell
./experiments/ring-stream/Invoke-RingStream.ps1 -NativeArtifact <dll> -NativeSha256 <hash> -RegistryRoot <key> -Adb <adb.ps1> -Psc <PSC.ps1> -Check <fixture folder>
```

The runner saves the app's files to `build/ring-stream/phone-backup-<time>`, restores the startup files itself, removes what it staged and prints `changed or missing: 0; new: 0`. Nothing else has to be put back after a normal run. If a run is cut off (the app swiped away), stop only that run and copy `Start.ps1`, `PROFILE.PS1` and the other replaced files back from that backup folder. Timer words come out by a line put before `if ($name -eq 'mlphalf')` in `RingStream.Check.Host.ps1` for the run, then `git checkout` of that file.

### On the OnePlus now

- The app `dev.mansfieldplumbing.kokoro` holds `files/bonsai/` (the weights and `merges.txt`, about 6 GB, keep them) and, in `files/kokoro/generator-tail/`, the words host's staged `Bonsai.Phone.Host.ps1`, `Qwen.ps1` and eight DLLs (harmless; may be removed).
- The app is not running. Other files in `/data/local/tmp` are not from these runs: leave them.
- Battery 100 %, on the charger, 35.6 C, thermal status 0.
- The runner refuses above thermal status 0 or 41 C, with under 4 GB free, with the app running, or when the phone was used in the last 120 s. The words runner does not check these: look first.
- Never a DSP library with DMA descriptors in fast memory.

### bonsai-host

Works: `Invoke-BonsaiPhone.ps1` asks a question and prints the answer, on the processor. Next: find where the 9 s a token go (the prompt read at 8 s a token too), then replace layers with the DSP's as they come, in three processes (`experiments/ring-stream` handover, `experiments/bonsai-ends`, the weight pack branch `experiment/bonsai-weight-pack-20270101`). The coordinator wants the speed and version settings kept as settings: rows per block, pack order, groups per process, x's format.

### Traps

- `adb.ps1` reads a pushed file whole: over 2 GB fails. It sends about 4 MB/s. Split, push, `cat` on the phone.
- Calling the runner's `Invoke-GeneratorTailProbe.ps1` yourself needs `$global:PSDefaultParameterValues` for the three adb parameters.
- Every ring-stream run now hashes the 6 GB weight file before and after, so it takes longer.
- The device is chosen by model name; a second phone may be attached.
- Rebuild fixtures after checking out another commit: a stale folder runs and reports wrong words.

### Next in the queue

1. Table check `264f3fc9`: **done, results below.**
2. The line at PowerML `bc6c93cf`, PSC `0e1c7b75`: make the fixtures again with `New-FeedFixture.ps1 -Line`; exact cases first, then timed with `-Ahead 4`, `6` and `8`.
3. The ends (`-Rows 1`, `-Rows 4`, `-Timed`).

### Table check result

11 calls, every one `rc=0 done=1`, each with 204,659 of 655,360 bytes differing, the same every call. Per table of 81,920, in the order e = 24, 16, 8, 25, 17, 30, 24 with bias, 16 with bias: 14,089; 2,738; **0**; 29,537; 2,800; 74,555; 77,494; 3,446. So only e = 8 gave the expected bytes; e = 16 and 17 are off by one in about 3 %. No time was taken (the call is 49 to 62 ticks of setup scale). Restored: nothing changed or missing.
