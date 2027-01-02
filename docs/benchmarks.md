# Benchmarks: definitions and inventory

What each published number measured, how PowerML reports numbers from now on, and what can be rerun. Checked against the logs, commits and scripts on December 27, 2026. Nothing below was run again on a phone for this page.

The benchmark script and the results file it should write are **not here yet**. Until they are, the tables on this page are copied by hand from the sources they name.

## Definitions

| Term | Meaning here | Follows |
| --- | --- | --- |
| Real-time factor (RTF) | Processing time divided by audio duration. **Lower is better**; below 1 is faster than real time | MS-iSTFT-VITS and most speech papers |
| × real time (xRT) | The inverse, audio duration divided by processing time. **Higher is better** | Vocos, Table 6 |
| Latency | Median (p50) and 90th percentile (p90, nearest rank) over the timed runs. No p90 from fewer than 10 runs. Best-of-N is never the headline | MLPerf Mobile scores single-stream latency at the 90th percentile, over at least 60 seconds |
| Cold and warm | The first run after opening is reported by itself and left out of the warm figures | llama-bench and LiteRT also warm up before timing |
| Sustained | Back-to-back runs for at least 10 minutes, with the temperature before and after. Report the last minutes against the first | MLPerf Inference runs for 600 seconds |
| Time to first audio (TTFA) | From the text being given to the first samples being ready | Streaming speech |
| Peak memory | Largest resident memory of the process, with DSP buffers and VTCM listed beside it | LiteRT's peak footprint |
| Energy | Joules per second of audio, measured with the phone unplugged. Otherwise "not measured" | |
| Tokens per second | Mean and standard deviation, with prompt and generation apart, and the context length | llama-bench |

RTF is stated both ways up in the field, so always write "RTF 0.0047 (214× real time)", never a bare "214 RTF".

Every number also names its **boundary**:

- **End to end**: text to PCM in memory.
- **Generator only**: prepared acoustic features to PCM. No text processing.
- **Vocoder only**: mel to waveform.

And it names the device, chip, precision, commit, input, audio length and run count.

### Quality

| Task | Report | Data |
| --- | --- | --- |
| Speech | Word error rate with a named recognizer, and predicted MOS (UTMOS) with its uncertainty. Mel-cepstral distortion and F0 error against the reference model | A fixed, published list of sentences |
| Vocoder | UTMOS, PESQ, voiced/unvoiced F1, periodicity | As in Vocos |
| Stems | SDR in dB. Say whether it is cSDR (median over 1 s windows, then over songs) or uSDR (whole song, mean over songs) | MUSDB18-HQ for four stems, MoisesDB for guitar and piano |
| Pictures | Seconds per image end to end, and by part, with steps and resolution. FID-30K and CLIP score | COCO 2014 validation |
| Parity with the reference model | SNR in dB, or "bit-exact", and against what: the original model, or our own simulator | The same input |

**None of the standard quality scores has been measured yet for any model here.** What exists is parity in dB and listening.

## Inventory

All phone figures are from one OnePlus 11 (Snapdragon 8 Gen 2, SM8550, Hexagon V73).

"Holds" means the raw timings are recorded and support the number. "One run" means the number was measured, but once.

### Kokoro

| Number | Boundary | What was timed | Verdict |
| --- | --- | --- | --- |
| **214.5×** | Generator only | 35.3 s of speech, median of 15 runs, live generator, December 24. [Raw timings](results/generator-leave-out-pairs-sm8550-20261224.md) | **Holds.** Best number to quote |
| 215× | Generator only | The same library, commit `8206a70` | One run. Use 214.5× |
| 200.1× | End to end, warm | Live generator, `8206a70`, December 24 | One run. A repeat gave 197.3× |
| 131× | End to end, cold | First pass of the same run | One run. The repeat gave 136.1× |
| 239.7× | Generator only | A build without 4 of 24 residual pairs, median of 15 | Holds, but **it changes the sound** and is off by default. The 248.6× beside it is a best run |
| 209×, 205× | Generator only | An earlier live build, December 23: OnePlus 11, and Snapdragon 8 Gen 3. [Source](results/newer-snapdragon-chips-20261223.md) | Superseded |
| 208× | Generator only | The document stream build, `a0b2c27`, 35.3 s in one call | Superseded |
| 145 to 148× | End to end, warm | 597 s chapter, document stream, `4f76ace` | Superseded |
| 122.82×, 124.15× | End to end, warm | 661.6 s chapter, two warm runs of 5.329 and 5.444 s, documented in `e666cfd`. The first is both runs together, the second the faster one. The cold pass was 45.8× | Holds for that build. Superseded |
| 116.3× | End to end, warm | 571.4 s chapter, the second warm pass of an earlier four-worker stream. [Source](results/generator-150x-study-sm8550-20261221.md) | One pass. Superseded |
| 134 to 136× | Generator only | An experimental build, 11.8 s, December 21 | Superseded |
| 128× | Generator only | The default generator before that study | Superseded. Raw timings not traced |
| 107× | Generator only | 11.8 s, November 19. [Source](results/generator-depth-first-throughput-sm8550-20261119.md) | Holds for that build. Superseded |

The 214.5× run in standard form, leaving out the cold run and working from its DSP ticks:

| Warm runs | p50 | p90 | RTF at p50 | × real time at p50 | × real time at p90 | Cold run |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 14 | 164.6 ms | 173.6 ms | 0.00466 | 214.7× | 203.5× | 199.5× |

This generator uses integer arithmetic with rounded activations. It is not bit-exact with the original PyTorch model.

### Other models

| Model | Number | Boundary | Verdict |
| --- | --- | --- | --- |
| Chatterbox Turbo | 102× | Vocoder only, 5.12 s, best of 5 runs. The final inverse transform ran on the PC and isn't in the time | One session, on an older build patched by hand. The median is 50.5 ms, 101×. [Raw log](results/phone-page-fix-sm8550-20261225/chatterbox-vocoder/phone-chatterbox-result.txt) |
| Chatterbox Turbo | 33.7 s for 27.3 s of speech | Text to sound on four shared cloud CPU cores, RTF 1.23, after the weights are open | One run on a noisy machine. [Results](results/chatterbox-cpu-20261229.md) |
| Demucs v4, six stems | 15× | 5.85 s of new music a step, 16-bit samples to stems, best of 5 runs | One session, on an older build patched by hand. The median is 390.4 ms, 15.0×. The current source has only run in a simulator. [Raw log](results/phone-page-fix-sm8550-20261225/demucs/phone-whole-result.txt) |
| Demucs v4, six stems | About 1.0 s for 7.8 s of music | DirectML on a Radeon Pro V340L held at 300 MHz | [Source](../demucs/directml/README.md). The card gave wrong answers at higher clocks |
| YuE2 writer, 4-bit | 54.1 tokens a second on a 30 s song, 31.6 near the end of a full one | Token writer only, no sound. Playback needs 25 | Medians of 5 runs of each build, December 26, every token the expected one. [Table](../yue2/phone-test/README.md). The raw phone log isn't in this repository |
| 2-bit and 1-bit weights on HMX | 201 and 250 million multiplies a second at 64 rows | Matrix unit only, no model | Holds. Medians of 5 rounds, about 3 million outputs checked, none wrong. [Source](../yue2/phone-test/low-bit/README.md) |
| Mage-Flow | None | One layer is estimated at 36 ms | Not measured |
| Stable Diffusion 1.5 | None | | Not measured on a real graphics card |
| RIFE | About 81 ms a frame | Built with Qualcomm's tools, not PSC | **Not traced.** Quoted in notes |

### Parity on record

| Model | Result | Against |
| --- | --- | --- |
| Demucs on Hexagon | 39.9 to 43.2 dB over five pieces of music, in the simulator | The original model in floating point |
| Chatterbox vocoder on a PC | 96.7 dB | The original code |
| Chatterbox vocoder on Hexagon | 53.4 dB, in the simulator | The original code. The phone matched the simulator exactly |

## What can be rerun today

- **Kokoro on a PC: yes.** Checked on December 27 at `5fded31` in PowerShell 7.7.1 on Linux, four cores of a 2.1 GHz Xeon. The assets were restored and the pair was built from a fresh clone. One 3.175 s sentence took 6,309 ms cold, then 2,357, 1,953 and 1,995 ms, with the same audio hash each time. That is four runs to see that it works, not a benchmark.
- **Kokoro on the phone: with work.** The generator's source, the phone runner and the live test are in main. The input folder for the live test (`weights.bin`, `tables.bin`, `scales.bin`) has no written recipe that I found, and the library was not rebuilt for this page.
- **Low-bit HMX tests: the commands are in main** and need the phone.
- **Chatterbox and Demucs: from main**, on a PC and, for the phone, as tests. Their weights are downloaded by the commands, not kept here.

## Still to do

1. One benchmark script that uses `tools/Invoke-GeneratorTailProbe.ps1`, not a second phone runner.
2. One results file, a plain CSV with a row for each timed run: commit, model checksum, device, OS, precision, input, run number and raw time. CSV, because this repository doesn't store JSON of its own.
3. Tables written by the script from that file.
4. A Hugging Face model card for Kokoro from those results. Phone runs that are missing are marked as pending.
5. Repeat the end-to-end runs at least 10 times, add a 10-minute sustained run, and measure peak memory and energy.

## Conventions read for this page

- [MLPerf Mobile rules](https://github.com/mlcommons/mobile_open/blob/main/rules/mobile_inference_rules.adoc) and [MLPerf Inference rules](https://github.com/mlcommons/inference_policies/blob/master/inference_rules.adoc)
- [llama-bench](https://github.com/ggml-org/llama.cpp/blob/master/tools/llama-bench/README.md)
- [Vocos](https://arxiv.org/abs/2306.00814), [MS-iSTFT-VITS](https://arxiv.org/abs/2210.15975), [MoisesDB](https://arxiv.org/abs/2307.15913), [MobileDiffusion](https://arxiv.org/abs/2311.16567)
- [Responsible evaluation for text to speech](https://arxiv.org/abs/2510.06927)
- [Hugging Face model cards](https://huggingface.co/docs/hub/model-cards) and [evaluation results](https://huggingface.co/docs/hub/eval-results)
