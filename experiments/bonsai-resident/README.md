# Bonsai gate projection evidence

This experiment covers one 64 by 32 projection from the first gate panel. The 64 rows are independent inputs from two documents. The replay already contains the rotated activations, so no additional Hadamard transform is applied. The original archive and the three extracted tensors remain external to the repository.

## Status

The component ran on an SM8550 device in diagnostic and diagnostic-disabled modes. Both passes in each mode completed in one invocation per pass, with identical output bits across modes. The diagnostic pass verifies every unpacked weight byte, raw group sum, quartet fold and applied correction against the independent scalar reference. The output is returned to the host because no downstream Bonsai consumer has been connected.

The source here remains an isolated native composition experiment. `PowerML.ps1` owns the validated gate quantization, payload preparation, native unpack and rescale steps, and bounded composition builder. The test emitter calls that builder as compiled by PSC, against PSC's compiled `HexagonExecution` faculty. With PSC commit `79cb8a8` it emitted the diagnostic and diagnostic-disabled libraries with the SHA-256 values of the libraries tested on the device, `2593745B3E859DED35B501E7F1D5114A60C306C406DEAD358A918D574C2A921F` and `B80EFC774B3FC060A2E49294BDA56460B53C55258B9C6BE611F5667FBF5E755A`. With the wrapper compiled as well, PSC.ps1 `F3088FA002CB940DEAA1162A910830713CCEE5134070EE973FA809BD5B759286` emits the same two libraries, byte for byte. These are host emission checks, not new device runs. Production integration awaits the PSC-owned contract on PSC's main branch. The device test harness also cannot currently locate the skel without the native `setenv` binding used in the successful historical test. That binding is an existing documented PowerML defect and is not copied into this source. A managed environment update and parent-shell environment export both failed to establish the native search path. The documented FastRPC path control returned 20 on the tested device. This limitation prevents a clean rerun through the current harness.

Full-model host registration remains unresolved. The 128 KiB requested VTCM workspace and bounded panel handoff do not establish that the full model fits the host IOVA aperture. The earlier retained-allocation deregistration experiment is separate.

## Reuse and lifetime

The emitter uses the same resource acquisition wrapper as Kokoro (`New-PowerMLResBlockRunSteps -WrapperOnly`), from PSC's `transfer/hexagon-kernels/PhoneWrapper.ps1`, compiled by PSC. It uses PSC `ProgramPlan`, `StepRunner`, `HexagonMatrixBuilder`, packet grouping and `TernaryKernels.TwinSteps` and `AddSteps`. The Kokoro generator's backward and chunked schedules are tied to its convolution geometry. Its folded tables and continuous combine clip or saturate values and cannot perform the exact Bonsai weighted sum. The model-specific native operations are unpacking the four 2-bit fields and rescaling the integer folds. PSC's PTQ1_0 unpacker accepts five trits per byte and is incompatible with the original Bonsai packing.

One quartet at a time loads activations, packed weights, coefficients, correction seed and scale. HVX unpacks into the reusable W8 slot. HMX writes low and high planes into reusable VTCM, then the PSC twin and add steps consume them. Rescale updates the live output. The next quartet reuses the slots after the preceding consumers finish. PSC's declared spans encode read-after-write, write-after-read and write-after-write dependencies. Diagnostic copies capture the slots before reuse. Without diagnostics only the final output is copied out. HMX and HVX exchange data through VTCM, not registers.

## Arithmetic and acceptance

Each activation row uses the existing PowerML symmetric quantization rule with 8 bits, peak divided by 127, ties to even, and no power-of-two rounding. Zero rows clear their codes. The gate scales and biases are exact FP16 opposites on the pinned slice. For each output and four groups, the scale is `m[j] * 2^e` with exact integer coefficients. The measured maximum is 8191. The source rejects incompatible scale/bias pairs or coefficients outside signed INT16.

For signed activation `q`, weight `t = code - 1`, and `z = sum(t)`, the HMX raw sum is `p = sum((q + 128) * t)`. The fold is `sum(m[j] * (p[j] - 128*z[j]))`. The seed is calculated in 64 bits before checked conversion. With the surveyed maximum coefficient, `abs(p) <= 32640`, `abs(weighted raw) <= 1069416960`, `abs(seed) <= 536805376`, and `abs(centered fold) <= 532611584`. The integer acceptance tolerance is zero.

The independent reference decodes source words separately, checks every group and exact dyadic quartet, and directly sums quantized products in double precision. Its quantized output tolerance is `1e-10 + 1e-10 * abs(reference)`. The FP reference uses the original FP32 inputs and decoded weights with a separate FP32 accumulation. The native FP32 rescale and sum use the predeclared bound `gamma20 * sum(abs(exact quartet terms)) + 1e-12`, where `gamma20 = (20 / 2^24) / (1 - 20 / 2^24)`. Relative FP RMS and maximum FP error are reported separately.

## Device evidence

The pinned replay SHA-256 is `2E06DD67C5FFD99D74B0158D04ABB07F35F70D478CA7AB4CEE644C9876B4E020`. The gate input SHA-256 is `287D9A8E8EC8769E2704AC2D849A0FC4AFCCEFBB0275AA63438C97F7CA055BAD`. The source weight, scale and bias digests are checked by `Bonsai.GateFixture.ps1`.

The diagnostic ELF SHA-256 is `2593745B3E859DED35B501E7F1D5114A60C306C406DEAD358A918D574C2A921F`. The diagnostic payload SHA-256 is `2D00E7945861D740F82B2A3733173E3AF5881F327794AD49D9D884476B93921A`. The diagnostic-disabled ELF SHA-256 is `B80EFC774B3FC060A2E49294BDA56460B53C55258B9C6BE611F5667FBF5E755A`. Its payload SHA-256 is `CA6683A29DB032D212221E0F4F413CEAEBCE96934E76E79AB9792DF59BF94CC9`. Re-emission after moving host preparation into `PowerML.ps1` produced the same bytes in both cases.

Both modes verified 2048 outputs. Each diagnostic pass verified 81920 raw groups, 20480 quartets, 20480 applied corrections and 327680 unpacked bytes including padding. Maximum native-versus-quantized error was `3.4640605051095e-8`. Relative FP RMS was `0.00739741932210228`, and maximum FP error was `0.00365152955055237`.

| Measurement | Diagnostic cold | Diagnostic warm | No diagnostics cold | No diagnostics warm |
| --- | ---: | ---: | ---: | ---: |
| Host invoke ms | 8.7858 | 3.1690 | 8.2588 | 3.2076 |
| DSP ticks | 43787 | 43796 | 43799 | 43778 |
| HMX marked service ticks | 323 | 296 | 287 | 290 |

The DSP clock is 19.2 MHz. The HMX marked interval includes its completion barrier and is a service proxy. Hardware utilization was not measured. The first invoke is cold only with respect to this session's first invocation. It excludes session setup, allocation and host payload preparation. Warm is the second invoke in the same open session. Worker threads live within each invocation.

| Mode and pass | Worker 1 elapsed / wait / nonwait | Worker 2 | Worker 3 | Worker 4 |
| --- | --- | --- | --- | --- |
| Diagnostic cold | 42951 / 42514 / 437 | 42913 / 602 / 42311 | 42829 / 42501 / 328 | 42744 / 42721 / 23 |
| Diagnostic warm | 43057 / 42661 / 396 | 43027 / 608 / 42419 | 42945 / 42622 / 323 | 42856 / 42832 / 24 |
| No diagnostics cold | 42990 / 42575 / 415 | 42937 / 632 / 42305 | 42855 / 42512 / 343 | 42755 / 42733 / 22 |
| No diagnostics warm | 43027 / 42632 / 395 | 42992 / 623 / 42369 | 42916 / 42536 / 380 | 42827 / 42805 / 22 |

These are worker elapsed and recorded wait ticks. Nonwait includes scalar rescale and scheduler overhead as well as vector work. It is not pure HVX hardware time. No hardware PMU measurement was available.

The emitted diagnostic plan has 40 matrix calls, 40 vector calls, 93 DMA copies, 186 DMA descriptors, 1125376 scheduled DMA bytes, 201 waits, 106 tells and 40 matrix completion barriers. The no-diagnostic plan has 40 matrix calls, 40 vector calls, 53 DMA copies, 106 descriptors, 551936 scheduled bytes, 189 waits, 105 tells and 40 barriers. These are scheduled operation counts, not measured physical traffic or poll iterations.

Each device session made one open, one control, two invokes and one close. It allocated, obtained an FD for, registered, deregistered and freed five buffers. No explicit remote memory map call was made. Implicit FastRPC mappings and copies are unknown. Each invoke copies one output page to the host and clears one page before invocation. Setup copies the 1132544-byte given buffer and 12 configuration bytes. The page is 679936 bytes with diagnostics and 106496 bytes without. The historical harness made two native environment updates before open.

## Reproducing host checks

Supply the archive, tensor directory and a PSC checkout through local paths. The PSC source used for these receipts had SHA-256 `90CC3A6ABCD5E687A865541C1C9843FBCAE62E6E656531703CAE4B1C09836DBB` and last file commit `11381be36aef41caa45f2d9fa7b6b6a48b2434f4`.

```powershell
& ./New-BonsaiGateHostAssembly.ps1 -Psc $psc -OutputPath $mathAssembly
& $psc -Mode Compile -SourcePath ./Bonsai.GateIndependentReference.ps1 `
    -ClassName BonsaiGateIndependentReference -ClassNames @('BonsaiGateIndependentReference') `
    -DeclarationsOnly -Deterministic -OutputPath $referenceAssembly
& ./Test-BonsaiGateReplay.ps1 -ReplayArchive $archive -TensorDirectory $tensors `
    -CompiledAssembly $mathAssembly -ReferenceAssembly $referenceAssembly
# $faculties holds PSC's NativeEncoding, ElfEncoding, Hexagon and HexagonExecution, built with -Mode BuildFaculty.
$native = & ./New-BonsaiGateNativeAssembly.ps1 -Psc $psc -FacultyDirectory $faculties -OutputDirectory $builder
& ./New-BonsaiGateResidentEmission.ps1 -Psc $psc -FacultyDirectory $faculties -NativeAssembly $native -OutputDirectory $diagnostic -DiagnosticReadback
& ./New-BonsaiGateResidentPayload.ps1 -ReplayArchive $archive -TensorDirectory $tensors `
    -MathAssembly $mathAssembly -ReferenceAssembly $referenceAssembly -EmissionDirectory $diagnostic
```

Emit the second plan without `-DiagnosticReadback`. `Test-BonsaiGateResidentReadback.ps1` accepts the emission and device directories plus the same archive, tensor and assembly paths. For the second plan supply `-DiagnosticDirectory` to check output parity. Device capture requires the Android host setup described above. Do not treat a successful host test as a new device run.
