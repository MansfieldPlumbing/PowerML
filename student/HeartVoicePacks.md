# Kokoro v1.0 voice packs on Windows

The Windows launcher accepts one original Kokoro v1.0 voice pack by literal path. Heart is the default. An external pack supplies the generator's acoustic style while the Student continues to supply Heart's duration, F0, signed N and generator input field. The launcher identifies that mode when a pack is selected.

```powershell
./PowerML.ps1 -VoicePack ./voices/am_michael.pt -Text 'Three silver spoons slipped into the sink.' -NoPlayback
```

In the interactive console, `/voice <path>` selects a pack and `/voice` restores Heart. A failed selection preserves the current voice. The next render reuses the loaded Student and generator. The package DLL is the existing Windows release DLL `86469EE83815131A83C4C5BD0C98F3784538A4F7484086B6440344FFC28D2097`. The launcher that pinned it was removed from the repository; `PowerML.ps1 -Mode Api` offers the same packs under `Voices`.

## Original voice contract

Voice packs from model revision `f3ff3571791e39611d31c381e3a41a3af07b4987` store a single contiguous little-endian FP32 tensor of shape `[510, 1, 256]`, with strides `[256, 256, 1]` and offset zero. Each row is 1,024 bytes. Stock `KPipeline` selects row `len(phonemes) - 1` before vocabulary filtering or adding boundary tokens. The row is based on the phone string for the actual chunk and includes its spaces and punctuation. With one compatible pack and a fixed US English G2P configuration, the pack does not enter phonemization. A named voice prefix can signal a language mismatch in the stock pipeline. Language and pronunciation policy belong to the pipeline, while `KModel` consumes the phone IDs and style row. Stock also supports averaging multiple packs. The Windows entry admits one original archive and retains the existing Student pronunciation policy and its explicit unsupported-input failures.

The archive descriptor is matched as bounded bytes for the original protocol-2 CPU `FloatStorage` representation. The launcher reads `data/0` through the same FP32 vector reader as embedded tensors. It validates the storage extent and byte order, rejects duplicate entries, checks every coefficient for finiteness, and retains the acoustic half. This validates representation compatibility. Model identity still comes from asset provenance, since the tensor has no checkpoint identifier.

| Operation | Stock dependency |
| --- | --- |
| Vocabulary, tokenization, PL-BERT, BERT projection and unaligned text encoder | Phone IDs, sequence length, masks and shared checkpoint weights. No style input. |
| Prosody encoder and duration | Row elements 128–255 are concatenated before the predictor recurrent layers and drive the adaptive layer-normalization affines in all three stages. The duration LSTM and projection see the conditioned sequence. Stock applies sigmoid, sums, divides by speed, rounds and clamps each duration to at least one 40 Hz frame. |
| F0 and signed N | Duration alignment expands the conditioned sequence. The shared recurrent trunk feeds two branches. Their 12 AdaIN sites consume the prosodic half. F0 and N are native 80 Hz arrays. |
| Decoder and 512-channel generator input | The independent text encoding is expanded on the conditioned duration clock. Decoder convolutions incorporate F0 and signed N. Ten AdaIN sites consume row elements 0–127. The field therefore depends on both halves. |
| Generator and waveform | The 512-channel field, F0 and acoustic half enter the generator. Forty-eight AdaIN sites project acoustic style across source residual and main residual branches. The source uses F0, seeded draws and shared harmonic mixing. Signed N affects the generator through the decoder field. The generator produces 300 samples per field tick at 24 kHz. |

Shared stock weights include the text and predictor encoders, duration and F0/N heads, decoder, generator, learned normalization affines, style projection matrices and biases. Stock and Windows compute instance moments from the live activations. The moments can change with speaker or utterance even when weights are identical. Windows loads all 303 generator tensors from the one pinned checkpoint. It has no resident per-voice normalization bank or activation quantizer. A voice switch changes the affine inputs and downstream live moments. The resource and convolution caches hold shared coefficients.

## Speaker invariance

Matched runs used original Heart, Michael and Bella packs, two newly authored prompts, the shipped phonemizer, the existing stock `Invoke-OfflineSpeech` reference with text recomputation, speed 1, seed 17, four threads, Direct convolution and PowerShell 7.7.1. The reference's CLR worker has SHA-256 `BBEC406C4BF75ABA9CDFDE90FA7DF64037C5A3AF9192C2F79ED92DF8FF2688AD`. The shared checkpoint hash is `496DBA118D1A58F5F3DB2EFC88DBDC216E0483FC89FE6E47EE1F2C53F18AD1E4`. `stock/runs.csv` records the exact text, phone strings, duration vectors and per-run sample counts. `stock-matrix.csv` records tensor lengths and SHA-256 for each voice and prompt. Raw arrays, site observations and WAVs are preserved alongside the matrix under `C:/Dev/Kokoroku-Heart-release-assets/native-voices`.

| Boundary | Stock, Michael and Bella compared to Heart | Windows Student with the selected pack |
| --- | --- | --- |
| Phone strings, padded IDs | Identical with the shared pronunciation policy | Same policy, text controls the IDs |
| PL-BERT, BERT projection, unaligned text encoding | Byte-identical for both alternates on both prompts | Context lookup has no pack input. Its training target needs the distinction below. |
| Prosody style and duration features | Both differ on every matched pair | Heart tables drive the clock and curves |
| Duration, F0, signed N | Each differs on every pair | Byte-identical between voices |
| Aligned text and 512-channel field | Each differs on every pair | Same Heart field between voices |
| Acoustic style and predictor, decoder and generator affine projections | Each differs on every pair | Selected 128 coefficients match stock byte for byte in all six selections. The generator uses that acoustic style. |
| Generator source | Nine uniform draws are identical. Excitation and valid extent differ. | Same F0, extent and deterministic seed between voices. |
| Float waveform | Differs on every pair | Distinct for each voice. Michael repeats and Heart resets reproduce full WAV bytes. |

| Prompt | Heart stock ticks | Michael stock ticks | Bella stock ticks | Student ticks for each voice |
| --- | ---: | ---: | ---: | ---: |
| Three silver spoons slipped into the sink. | 224 | 256 | 250 | 220 |
| Will the sleepy fox follow us home? | 202 | 234 | 214 | 204 |

The prompts have 42 and 35 phones, selecting rows 41 and 34. On the first prompt, the mean raw F0 was 126.885 Hz for Heart, 67.018 Hz for Michael, and 121.735 Hz for Bella. All six signed N captures contained positive and negative values. Their combined range was −10.033 to 9.261. `stock-ranges.csv` retains the individual ranges and means. At all 48 generator sites, the observed mean/variance pair and projected affine pair differed on every comparison. Learned normalization weights and biases were identical at all 48 sites. See `normalization-matrix.csv`.

The crossed Michael control held Heart's duration, F0, signed N and aligned text bytes fixed. Michael's acoustic half changed every field element in both prompts. Field RMSE was 0.961 and 0.951, about 31% of the Heart field's L2 norm. A second control fed the exact Heart field into the generator with Michael's acoustic half and changed the WAV, isolating the generator route. This establishes two acoustic routes and identifies the decoder field as a missing speaker dependency even with correct prosody supplied.

## Acquisition boundaries

| Classification | Boundary |
| --- | --- |
| Shared | Vocabulary, token IDs, stock PL-BERT and text encoder, checkpoint weights, style projection matrices, live-normalization arithmetic, source algorithm and generator arithmetic. Retain one copy. Pronunciation rules can be shared for the same language and dialect configuration. |
| Speaker-conditioned | Selected row, predictor and generator affines, adaptive normalization outputs, duration, signed F0/N and alignment, decoder field, live generator moments and waveform. In stock, these are computed from the pack with shared weights and the current utterance. |
| Speaker-specific in the current Student | The FPR duration and motion tables were fitted to Heart targets, so current Student needs evidence for alternate clocks, signed pitch/noise trajectories and expression. Its sparse field projection, including centering/scales, bias, coordinate selection and weights, was built against a Heart decoder field. Nothing in the Student can remove that dependence merely by substituting the 128 acoustic coefficients. |
| Unresolved | How much of the context fit transfers as measured, the smallest corrections that recover stock timing and held-out expression, dialect coverage outside the shipped pronunciation policy, and cross-speaker support for fixed-point Android scales and precomputed moments. |

The restored `Native-Prosody/prior/ContextEncoder.cs` assigns coordinates 0–511 to the text encoder target and 512–1,023 to the first 512 channels of the post-style duration target. In the stock reference that duration tensor has width 640, with the final 128 channels holding the repeated prosodic style. The sparse field consumes the predicted duration-state channels with the independent text branch, phase, token and motion coordinates. The first context block has a shared stock target. The second already absorbs Heart style through its training target. Neither block receives an external pack at Student inference. The transfer error of the independent block on broader text is open.

A fixed-clock correction fitted one Michael-minus-Heart offset per field channel using the first prompt. The 2,048 bytes of offsets reduced RMSE on the second prompt from 0.951 to 0.851, about 10.5%. This measures a transferable mean shift under one fixed-clock intervention and leaves substantial time-varying error. It establishes no listening gain or sufficient correction size.

For Astra, the next acquisition boundary is paired fixed-token evidence at three seams. First, compare pre-style text states and post-style predictor states, keeping invariants by identity and collecting only the deltas. Second, separate duration from signed F0/N by collecting native clocks and same-clock predictor trajectories. Third, hold text alignment and prosody fixed when collecting acoustic-style decoder residuals, then replay with the already shared generator and identical draws. Test style-conditioned corrections to the existing sparse relationship on held-out texts and an unseen voice before considering any new voice-specific tables. Report support failures and listening results alongside clock, field and PCM comparisons.

## Storage and listening

| Original pack | File bytes | SHA-256 |
| --- | ---: | --- |
| `af_heart.pt` | 523,425 | `0AB5709B8FFAB19BFD849CD11D98F75B60AF7733253AD0D67B12382A102CB4FF` |
| `am_michael.pt` | 523,435 | `9A443B79A4B22489A5B0AB7C651A0BCD1A30BEF675C28333F06971ABBD47BD37` |
| `af_bella.pt` | 523,425 | `8CB64E02FCC8DE0327A8E13817E49C76C945ECF0052CEAC97D3081480E8E48D6` |

Each pack carries exactly 522,240 tensor bytes. The active external acoustic table retains 261,120 FP32 payload bytes plus its array header. Switching replaces that one table. Each utterance copies a 512-byte style row, the same extent as the default path. The shared DLL requires no per-voice copy. The reader temporarily holds the raw tensor and FP32 validation array. Playback uses the same 24 kHz mono float WAV format as the stock exports.

| Prompt | Heart | Michael | Bella |
| --- | --- | --- | --- |
| Three silver spoons slipped into the sink. | [Stock](C:/Dev/Kokoroku-Heart-release-assets/native-voices/stock/0-af_heart/Stock.wav) · [Student](C:/Dev/Kokoroku-Heart-release-assets/native-voices/student/0-af_heart.wav) | [Stock](C:/Dev/Kokoroku-Heart-release-assets/native-voices/stock/0-am_michael/Stock.wav) · [Student](C:/Dev/Kokoroku-Heart-release-assets/native-voices/student/0-am_michael.wav) | [Stock](C:/Dev/Kokoroku-Heart-release-assets/native-voices/stock/0-af_bella/Stock.wav) · [Student](C:/Dev/Kokoroku-Heart-release-assets/native-voices/student/0-af_bella.wav) |
| Will the sleepy fox follow us home? | [Stock](C:/Dev/Kokoroku-Heart-release-assets/native-voices/stock/1-af_heart/Stock.wav) · [Student](C:/Dev/Kokoroku-Heart-release-assets/native-voices/student/1-af_heart.wav) | [Stock](C:/Dev/Kokoroku-Heart-release-assets/native-voices/stock/1-am_michael/Stock.wav) · [Student](C:/Dev/Kokoroku-Heart-release-assets/native-voices/student/1-am_michael.wav) | [Stock](C:/Dev/Kokoroku-Heart-release-assets/native-voices/stock/1-af_bella/Stock.wav) · [Student](C:/Dev/Kokoroku-Heart-release-assets/native-voices/student/1-af_bella.wav) |

Both Student prompts rendered through provisional context backoff with 14 of 44 and 14 of 37 contexts below the support threshold. The paired examples are for listening review. Speaker similarity and naturalness remain unqualified.

## Windows qualification

The retained PSC `8b172f98` build under PowerShell 7.7.1 reported `Resolve`, `Duration`, `Motion`, `Encode`, `Predict`, `PackHeart` and `Calibrate`. `StudentProsody.dll` reproduced SHA-256 `FB2651A9A14AA453D6E3D52AE286D215BC286CAE46DCEE71C5EEBEB11592A741`. The host reader is typed PowerShell included by the existing launcher exporter. The compiled Student arithmetic and preserved generator artifact keep their original identities.

- The Windows package passed the six uncalibrated reference cases and all 30 tensor comparisons. All 510 acoustic rows in the external Heart pack matched the embedded acoustic table.
- The blue kettle prompt kept WAV SHA-256 `CE6451590D08EDDE452E20D1327445E9CF12A05EB852E3BF507D1CD5BA635892`. The quokka prompt kept `F9C28D0AEFB13C32325211C1632392AB90CE3C239185915674CAE5D66A6CA648`.
- Three warm rerenders per speaker reproduced all waveform bytes. Heart → Michael → Bella → Heart restored the original Heart WAV. A corrupt switch preserved the active Michael WAV. A separate process using the relative Michael pack path reproduced the interactive Michael WAV.
- Invalid shape, storage type, byte order, storage extent, offset, nonfinite prosodic coefficient, extra descriptor opcode, and duplicate ZIP entry all failed. An incompatible one-shot request returned a nonzero exit code before synthesis.

For timing, the host was Windows x64, Intel Core i7-1185G7, PowerShell 7.7.1, candidate `79f18ee` based on `06d446b`, Direct convolution, four renderer threads, seed 17. The input was the silver spoons prompt with 220 ticks and 2.75 seconds of audio. One clean process took 9,926 ms for shared package loading and bindings, excluding PowerShell startup. Its first text-to-PCM render took 15,688 ms. The application call including WAV write and peak validation took 20,048 ms. The first external switch to Michael took 97.13 ms, including first-use reader overhead. The subsequent switch to Bella took 11.40 ms. The warm reader measurements include file open, ZIP entries, validation and extraction. The warmed synthesis timing starts before phonemization and ends when PCM is returned. These are small sequential runs on one Windows host. The ordering and system load limit comparisons between speakers.

| Voice | Median warm pack admission, ms (5) | Median warm text-to-PCM, ms (3) | Median warm application call including WAV, ms (3) | Audio / warm text-to-PCM |
| --- | ---: | ---: | ---: | ---: |
| Heart | 12.81 | 6,755 | 8,882 | 0.41× |
| Michael | 9.38 | 4,277 | 6,094 | 0.64× |
| Bella | 9.84 | 6,145 | 7,893 | 0.45× |

The Windows run is below the 100× objective. `performance-final.csv` retains the individual load and wall measurements, `performance-final.log` retains the text-to-PCM timings, and `performance-wavs.csv` binds the repeated audio identities. The stock timings in `stock/runs.csv` cover the traced reference invocation and have a different measurement boundary.

Run `student/Build-StudentAcousticField.ps1` with the qualified PSC, then `student/Test-StudentAcousticField.ps1` against the preserved `production-consolidation/strict-rebuild-3/baseline` and the Windows package. The durable `native-voices` directory contains the Windows pair, `Measure-Stock.ps1` and `Measure-Crossed.ps1` for reference capture, `Test-VoicePacks.ps1` and `Measure-Student.ps1` for the application gates, and `Measure-Performance-Final.ps1` for timings. The capture scripts use the original packs in the cached checkpoint revision and the existing source and renderer. Use a fresh output root to retain the recorded run.

## Android requirements

Use [the existing resident contract](HeartOnDevice.md). For each utterance, select the same FP32 acoustic row and project it through the shared checkpoint affines at the existing 48 sites. Use the existing style digest and 110,592-byte K/M/S suffix. Qualify the retained ratios and reference moments on alternate speakers before treating them as reusable, and record packed saturation against the resident channel scales when introducing a speaker-conditioned field. The scale fixture cites a Heart sentence capture and a separate weight-calibration capture. The resident table resource comes from the lighthouse fixture. The tables are statically mapped and the historical styled wrapper mutates them after mapping. A production switch needs a new valid table owner or a verified remap with the style applied before mapping. The resident ABI, transport, workspace, excitation and playback path are outside this Windows change. Require exact host packing, neutral padding, style identity, same-seed device PCM determinism, valid sample count, Heart → alternate → Heart replay, zero underruns and successful cleanup. Device timings must distinguish setup, packing, FastRPC and text-to-PCM.
