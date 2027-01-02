# Heart Android qualification on SM8550

> The current way to speak on the phone is in [AGENTS.md](../AGENTS.md). The sections here are dated records. `Test-HeartOnDevice.ps1`
> was removed and is in git at `378e376`.

This branch recovers the Android probe from the unpublished Heart preview on top of release baseline `28b0db6563ea652165cd84e05979c07f732cb935`. The Windows reference and the release manifest remain the source of truth for the uncalibrated Heart model. The Android qualification uses a diagnostic APK, a frontend package, a separate resident generator, and PowerShell ADB.

## Reproduce the phone runs

Use the preserved Windows x64 PowerShell 7.7 runtime and a single USB-authorized SM8550 with the debuggable `dev.mansfieldplumbing.kokoro` host. Verify the installed base APK SHA-256 against the Android pin in [Heart.psd1](percepts/Heart.psd1). The probe stages files into the app's private storage, temporarily takes over startup, plays one copy of the valid PCM, pulls the receipt and PCM, then verifies restoration of startup and any replaced files. Keep the phone available for the duration. The actual device was OP594DL1, Android 17. Its installed APK matched the preserved APK.

Use the verified continuation baseline from the release build. The original `StudentVector.dll` is the input for reproducing the historic Android package identity. The six-sentence script constructs that package in a fresh directory and qualifies its frontend against all 30 archived tensors before invoking the phone.

```powershell
$assets = 'C:/Dev/Kokoroku-Heart-release-assets'
$reference = Join-Path $assets 'android-reference'
$baseline = Join-Path $assets 'reconstruction/baseline'
$generator = Join-Path $assets 'Android-Resident-Generator.dll'
$adb = Join-Path $reference 'adb.ps1'

./student/Test-HeartOnDevice.ps1 -Baseline $baseline `
    -StudentAssembly "$reference/StudentVector.dll" -GeneratorAssembly $generator `
    -ScaleFixture "$assets/Android-ScaleFixture.json" -Adb $adb `
    -OutputDirectory "$reference/six-$([guid]::NewGuid())" -Runs 8

foreach ($case in 'styled1', 'styled2') {
    $text = [IO.File]::ReadAllText("$reference/$case/heart.txt").Trim()
    ./student/Invoke-HeartUtterance.ps1 -Text $text -HeartDirectory "$reference/vector" `
        -CpuPackage "$reference/compiled/Kokoroku.dll" -GeneratorAssembly $generator `
        -PackingPath "$reference/packing.json" -Adb $adb `
        -OutputDirectory "$reference/$case-$([guid]::NewGuid())" -Runs 3
}
```

| Request | Calls | Valid samples | Packed input SHA-256 | Selected style SHA-256 | PCM SHA-256 |
| --- | ---: | ---: | --- | --- | --- |
| Six sentences, original fixed fixture conditioning | 8 | 282600 | `F618B5462753AB702B7507ED54EF999EA322E5ED4AE3C5A1DC96F6EA0BFAF18A` | Fixture K/M/S | `5D236669C2B6464CAD6726E308588C1FE060C020BAD386617B574B4652B8CAE5` |
| Big data makes amortization possible. | 3 | 74400 | `70334EB186F17CCD01E633C627E597BB8B166D33BFC121E947F3F4DE70273F12` | `3CDB5E2AFF0D2ACEF03C8DC0344B618E389B6BFC27321C6535740DCDE9CD7B02` | `6CACDC43704551D64A38576BE7413F863AD853A626C07D4ADE0B11B356970FD5` |
| Why did you leave so early? | 3 | 48000 | `79340C021884A42A6515C5083ACA8B6071CB5915981E779DE00910B813EAACC7` | `3A70FF996AD4E3BFFC676ABB8ABC8C29E1965521E4A638F60A1914EF1279CC49` | `1B1DF967FC350A97DDEFE6406FD89F59D90C77607CBEC30E97F4630728429867` |

All three live sessions matched the pinned or archived hashes on every call. Both styled K/M/S transport blobs and WAVs also matched their archived bytes. All three sessions reported zero AAudio underruns, two successful payload unmaps and restored startup. The six-sentence run had 67 provisional contexts. On this handset its first text-to-PCM call took 1860.942 ms and the median of seven warm calls was 260.795 ms. The request time includes packing, workspace reset, FastRPC, and PCM validation. One-time mapping, process startup, deployment, and playback are measured separately.

## Speak on the phone from a fresh clone

On Windows, `./Speak-OnPhone.ps1 -Text 'Yes, of course.'` does all of the steps below, builds the app with `./Build-PhoneApp.ps1` and installs it when the phone has none. `-Benchmark` times ten minutes of speech and plays nothing. Both commands came back on January 1, 2027 and have not run on a phone in this form. They use the default generator named below, not the live one.

Everything this needs is in the repository. You need PowerShell 7.7 and the phone with the debug build of the `dev.mansfieldplumbing.kokoro` app installed, attached over USB and unlocked. Building that app is described in the sections below. The big files are kept under `assets/` in parts under 45 MiB, and joining them gives the same bytes, checked against `PowerML.psd1`.

```powershell
git clone https://github.com/MansfieldPlumbing/Kokoroku.git
cd Kokoroku
./Restore-PowerMLAssets.ps1                                   # into ../Kokoroku-Heart-release-assets
./Build-PowerML.ps1 -OutputDirectory ../Kokoro-pair          # PowerML.ps1 and Kokoroku.dll
./Test-PowerML.ps1 -Package ../Kokoro-pair
$a = '../Kokoroku-Heart-release-assets'
./student/Invoke-HeartUtterance.ps1 -Text 'Yes, of course.' -Composition Preferred -HeartDirectory ../Kokoro-pair `
    -CpuPackage ../Kokoro-pair/Kokoroku.dll -ScalesPath "$a/android-reference/vector/scales.bin" `
    -PackingPath "$a/android-reference/packing.json" -Adb "$a/android-reference/adb.ps1" `
    -GeneratorAssembly "$a/hexagon-sound/Generator-default.dll" -OutputDirectory ../phone-yes
```

That is the default generator, rounded and with every speedup. `-GeneratorAssembly "$a/Android-Resident-Generator.dll"` uses the full-precision reference. With `-Silent -StreamDocument` the default renders a document in one DSP call. Several passages, one per line, are said as one document with `-Document 4 -Workers 4`. A whole chapter needs `-TimeoutSeconds 420`. The PC still prepares each passage's coefficients, so the phone is not standalone yet. The heard result is `Heart.wav` in the output folder.

## The packed Kokoro on the phone, 2026-12-20

`Invoke-HeartUtterance.ps1 -Composition <name>` stages the two files from `Build-PowerML.ps1` and runs every stage before the generator on the phone. `-Document <passes>` takes several passages in `-Text` and says them as one document. `-Workers` runspaces prepare the coming passages while the DSP renders the current one, and each second pass takes turns instead, as the control. All passes must give the same PCM.

Warm, text to PCM in memory, SM8550, stock resident generator (942 ticks, 11.775 s at most per call):

| Text | Composition | How | Speech | Time | Real time |
|---|---|---|---|---|---|
| Six sentences in one call | Old shipping front end | one call | 11.78 s | 240.9 ms | 49x |
| One sentence | Baseline | one call | 11.45 s | 140.3 ms | 82x |
| One sentence | Preferred | one call | 11.45 s | 277.4 ms | 41x |
| One short sentence | Baseline | one call | 3.13 s | 123.5 ms | 25x |
| Alice, first 6 passages | Baseline | 1 worker ahead | 65.7 s | 666 ms | 99x |
| Alice, first 6 passages | Preferred | 4 workers ahead | 65.7 s | 920 ms | 71x |
| Alice, chapter 1, 64 passages | Baseline | taking turns | 661.4 s | 9.0 s | 73x |
| Alice, chapter 1, 64 passages | Baseline | 1 worker ahead | 661.4 s | 6.82 s | **97x** |
| Alice, chapter 1, 64 passages | Preferred | taking turns | 661.6 s | 17.5 s | 38x |
| Alice, chapter 1, 64 passages | Preferred | 4 workers ahead | 661.6 s | 7.15 s | **92x** |

What these leave out or assume:

- Each passage's generator coefficients for its voice row were prepared on the PC, as in the runs above. The phone checks the row and copies them in.
- The chapter was split at punctuation beforehand, to fit the window. Passages fill 88% of it on average, and every call costs a full window, about 105 ms. A full window at that rate would be about 110x, so the fill is what keeps this under 100x.
- The chapter rows are two warm passes each in one session. Opening, the first utterance (about 3.5 s for Baseline) and playback are separate.
- Eleven clauses were left out because they could not be said: dashes, brackets, and "pleasure", whose sound has no example in the tables in that place. Hyphens inside words were replaced by spaces and brackets around clauses by commas.
- The small decoder uses 512-bit vectors, which this processor does not have. It takes 147 ms of the 277.
- Not clearing the 123 MB workspace between calls gave the same PCM and saved about 2 ms a call.

USB dropped in the middle of several runs and left the app's startup file replaced. It was put back from the backup and checked. Phone operations are now repeated after a drop. The scripts, logs and recordings are in `phone-20261220` in the assets.

## Why the phone was loud and distorted, 2026-12-20

The generator normalizes 48 places by levels it reads from a table. It cannot measure them as it goes, because it renders depth first. The table in use was made in October from eight 1.6 second stretches out of the middle of sentences, with no pauses. Real sentences have lower levels, so the sound came out about 4 dB loud, and 7 to 21 dB loud in pauses.

The PC generator goes wrong in the same way when it is given the same table: 4.17 dB loud, against 4.08 on the phone, and the two then agree to 17.5 dB. So the defect is the table. It is not mainly the int8 weights or the rounding.

A better fixed table fixes long passages and breaks short ones, because the right levels change with length. "Yes, of course" came out 30 dB too quiet with it. `-LevelsPath student/heart-levels.f32` works the levels out for each sentence from six numbers: one, the log of its length, its inverse length, the voiced share, and the mean and spread of the pitch. It was learned from 164 sentences in the Preferred voice and checked on ones it had not seen. It is 110,592 multiply-adds a sentence, done on the PC together with the voice row's coefficients, so the phone does no extra work.

Phone against the PC generator using each sentence's true levels, Preferred:

| Text | Levels | Loudness | Agreement |
|---|---|---|---|
| Alice, passage 41, unseen | October table | +3.64 dB | -2.9 dB |
| Alice, passage 41, unseen | `heart-levels.f32` | +0.03 dB | 15.8 dB |
| "Yes, of course." | October table | -4.32 dB | -0.5 dB |
| "Yes, of course." | `heart-levels.f32` | -0.03 dB | 7.5 dB |
| "Are you coming with us tonight?" | `heart-levels.f32` | +1.41 dB | 10.2 dB |
| Alice, first minute | October table | +3.86 dB | -3.5 dB |
| Alice, first minute | `heart-levels.f32` | +0.08 dB | 14.5 dB |

What is left:

- With the same levels on both sides, the phone agrees with the PC to 29.3 dB on passage 41. That is all of the number-precision error. Pauses have 1 to 8 dB extra above about 1 kHz from it, at a very low level.
- Baseline was only tried on the PC. Four short sentences came within 1.3 dB of the right loudness. The levels were learned from Preferred.
- The short sentences' agreement is limited by predicting the levels, not by the phone.
- Scott listened on 2026-12-20 to the minute and to "Yes, of course.": "the hexagon generator sounds just like the pc generator". `heart-levels.f32` is now the phone script's default. `-LevelsPath ''` gives the October table back, for comparison.

A faster generator from November, the `section-rounded-high` variant, was rebuilt and works with the same levels. It takes 94 ms a call against 104, and agrees with the PC to 16.4 dB where the current one reaches 29.3. The first minute, Preferred, four workers ahead: 71x with the October table, 73x with the new levels, 77x with the faster generator. Chapter 1, 64 passages, four workers ahead: 92x with the October table earlier in the day, 90 and 91x with the new levels on a warmer phone, and 106x with the new levels and the faster generator. The phone stops a run after 180 s by default, and the warm chapter runs needed `-TimeoutSeconds 420`.

The scripts and recordings are in `hexagon-sound` in the assets.

## Rebuild the resident program and package

The historical experiment scripts at `de4e6ca03400abf573c2f301933376a5f3f87b8c` reconstruct the effective implementation from base `1ebca4f4160cce87b962ae9f62409d52b6405ac2` and the `section-hmx-group-loop` ancestry in `parents.json`. The export uses 56521 frames, four batch tiles and HVX threads, constant AdaIN, tail/front/whole/source stages, backward scheduling, span 120, seeded noise, one weight plane, resident source channels 128 and 256, async weights, host coefficients, vector packets and the HVX, core-max and HMX power votes. Use the resident adapter without PMU profiling. The exported ELF and layout matched the embedded resources byte-for-byte.

```powershell
git worktree add --detach C:/Dev/heart-dsp-recipe de4e6ca03400abf573c2f301933376a5f3f87b8c
$recipe = 'C:/Dev/heart-dsp-recipe/tools/experiments/generator-throughput-20261119'
$rebuild = Join-Path $reference ([guid]::NewGuid().ToString())
& "$recipe/New-ExperimentCheckout.ps1" -Variant section-hmx-group-loop -Destination "$rebuild-source"
New-Item -ItemType Directory "$rebuild-source/build" | Out-Null
Copy-Item "$reference/dsp-toolchain/*" "$rebuild-source/build" -Recurse
& "$recipe/Export-ExperimentGenerator.ps1" -Checkout "$rebuild-source" `
    -OutputDirectory "$rebuild" -ResidentPayloads
& ./tools/experiments/generator-throughput-20261119/New-ManagedGeneratorAssembly.ps1 -EmissionDirectory $rebuild `
    -FixtureDirectory "$reference/resources" -OutputPath "$rebuild/Kokoroku.dll"
```

The preserved toolchain cache contains the hash-verified Pwsh source inputs from `e215a963295eda290599840366b51cbd99bb6d57` and the historical PSC lowering script from `bb0f67a2bf16e54086c35ff96c0d8a5e523f0519`. It contains source inputs only. The export compiles the encoder as needed.

The managed assembly exposes `Kokoroku.Generator.OpenProgram`, `OpenWeights`, `OpenTables` and `OpenLayout`. The original direct-resource package used the primary lighthouse fixture under `lighthouse-60x-20261119T092441/fixture`. Its weight and table files were verified against the resources. The existing managed packager verifies each resource on readback but uses a nondeterministic PE content identity. Two repacks of identical resources emitted different full-file hashes. Preserve the original managed DLL to retain its release identity. The public interface and embedded resource bytes can be reproduced with the existing packager.

The APK receipt identifies the host's Pwsh revision `8dc04b1f4284f0a229e3f0daa45a0372fdb7d8e4`, PowerShell `7.7.0-preview.5`, Profile startup and the debug vendor RPC path. `Invoke-PowerMLDevelopment.ps1 BuildHost -OutputDirectory <fresh-path-under-build>` is the existing host packaging path. The exact engine-version check blocks that path under the desktop qualification runtime. The preserved receipt pins the upstream base APK, setup source, and retained native libraries. The ADB client is the single `adb.ps1` file pinned by `lib/manifest.json` at Pwsh `7398372d14c9fac8e32268ce7f4b622eb2a1535f`. The tested copy came from checkout `b9b7db19c19adbcb818a364dfd77186fcdabae09`.

## Memory and numeric contracts

- **Startup and ownership.** The Android runspace loads the managed assembly, writes the resident ELF under a unique session name and opens one CDSP FastRPC handle. It copies 37,994,496 weight bytes and 1,703,936 table bytes into separate page-rounded, uncached heap-25 rpcmem allocations. The manifest stream stays live through direct copy and then closes. The buffered copy is the fallback. Each allocation maps statically once on domain 3. The adapter checks that the remote spans fit in the 32-bit DSP address space. Cleanup unmaps before freeing each payload, retains a failed-unmap allocation until process exit, closes the handle and frees workspace and argument owners.
- **Invocation.** The resident ABI sends a 20-byte little-endian config of five UInt32 values in order: tiles, weight remote address, weight length, table remote address, and table length. A 16-byte native pointer/length pair describes each of config, activations, and output. Config and activations are pinned managed arrays. Output is one 123,560,128-byte uncached heap-25 rpcmem workspace, zeroed before each probe invocation. Each request invokes `remote_handle64_invoke` with scalar `0x03020100` on the open handle. The runspace copies the 1,024-byte header and the valid PCM from offset 67,567,872. It checks completion, PCM hashes and frame counts. PCM is mono signed little-endian 16-bit at 24 kHz.
- **Activation scaling.** Student runs on every request. Its FP32 field is channel-major, with 512 channels over native 80 Hz ticks. The fixture supplies 512 positive little-endian FP64 channel scales. The packer divides by the channel scale, rounds ties to even, silently clamps to `[-32767,32767]`, then adds 32768. It stores unsigned little-endian halfwords in the generator's 32-channel, 32-tick tile layout. F0 is rounded to signed little-endian Q16 at byte 983040. The input buffer is 1,552,128 bytes. A shorter utterance leaves the remainder in its neutral initialized state (biased field 32768, pitch zero). Seed and noise-scale Int32 words 1 and 5417 start at byte 986880. The DSP still computes 942 ticks (1767 output tiles), at 300 samples per tick. Only valid samples are captured and played.
- **Styled coefficients.** The laptop chooses the 128 FP32 style row indexed by the phone count minus one. It verifies the original packed K/M/S byte-for-byte, projects the style through 48 existing CPU generator sites, and reuses the existing integer coefficient routine. Each site lays out little-endian signed Int32 arrays K, M, and S by channel at its `KmOffset`. K derives from Ka and the stored ratio, M from Mb minus the rounded ratio product with signed 32-bit wrap, and S from the record at byte 12. The transport blob contains the 32-byte style digest followed by 110,592 packed coefficient bytes. Android copies the suffix to table offset 1,593,344 **after the static mapping**, before the first invocation. This violates the mapping's immutability contract even though no DSP call is in flight. Android verifies the selected style digest before invoking. Receipts bind the transport bytes, style identity, input and output hashes. They provide no intermediate readback of the DSP table.
- **Excitation.** The desktop reference uses seed 17 and float draws. The resident Hexagon job uses seed 1 with DSP noise arithmetic. The on-device checks compare each path to its existing Hexagon reference. They establish no desktop PCM equivalence.

The fixed extent, laptop style preparation, post-map mutation, silent saturation and distinct excitation remain part of this reference. The integration branch carries the two probe changes and the two Heart entry points from the preview. It excludes the separate calibration experiment, table-recovery helper and other historical generator implementations.
