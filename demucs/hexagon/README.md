# Demucs v4 on a phone's Hexagon chip

One command takes 7.8 seconds of a song, splits it into six stems on the phone's Hexagon chip (V73) over USB, compares them with the PC's, and times it. It is a test, not an app: whole songs on the phone still need one.

**This version hasn't run on a phone yet.** It has run to its end in a simulator with two songs, all stems at least 39 dB under the song away from the PC's. An older build of the same plan [took 384 ms on a OnePlus 11](../../docs/results/phone-page-fix-sm8550-20261225/demucs/README.md) for 5.85 seconds of new music. By its own count of the chip's cycles this one should take about 240 ms, but an estimate isn't a measurement.

> **The weights have terms of their own.** They are Meta's, and [their author says](https://github.com/adefossez/demucs#license) that they are likely CC BY-NC (no commercial use). The command shows the terms and asks before it downloads them. No weights and no songs are in this repository.

## Run it

You need [PowerShell 7.7](https://github.com/PowerShell/PowerShell/releases), a OnePlus 11 or another phone with the Snapdragon 8 Gen 2 (SM8550), USB debugging, and the [Kokoro app](../../student/HeartOnDevice.md#speak-on-the-phone-from-a-fresh-clone) on the phone. The test borrows that app for a minute and puts its files back.

```powershell
pwsh -ExecutionPolicy Bypass -File .\demucs\Test-DemucsPhone.ps1 song.mp3
```

- **Pass:** the first line starts with `PASS`. Every stem is then at least 35 dB under the song away from the PC's.
- **Stop:** the first line starts with `STOP` and says why. Don't run it again before reading it. `-Alone` runs everything on one thread, which tells a wrong step from threads that don't wait for each other.

The PC works for a few minutes first, most of it listening. Beside the song you get a folder called `song phone`, with `phone-result.txt` and the phone's six stems as WAV files at a quarter of their volume.

## How it works

1. **Listen.** The PC splits pieces of the song, as it is and at six other speeds, and keeps the largest value at every place in the model. The phone works with whole numbers, and these values set their scales.
2. **Plan.** `DemucsPhone.ps1` turns the author's weights and those scales into about 230,000 calls to [PSC's kernels](https://github.com/MansfieldPlumbing/PSC/tree/main/transfer/hexagon-kernels), gives each tensor a place in the chip's 8 MB of fast memory, and shares the calls among six threads: one for the matrix unit, four for vectors and one for copies.
3. **Build.** `DemucsPhoneJob.ps1` has PSC write the library that goes through those lists. All of it is typed PowerShell, compiled by PSC. The calls themselves are data, so another song needs new scales but no new program.

## What was checked

| What | Against | Result |
|---|---|---|
| The list of calls, for the same scales | The Python version this was carried over from | The same 232,315 calls, tensor places and thread lists. 218 of 43,987 tables of weights differ in the last digit |
| The scales, for one passage | The authors' own program | All 526 within 0.015% |
| Six stems from the simulator, the middle of two songs | This repository's version for the PC | The furthest stem is 39.5 dB under the song in one and 40.6 dB in the other |
| The six threads | The one-thread list, with made-up weights | Each step done exactly once (`../Test-Layers.ps1 -Phone`) |

The simulator has no matrix unit, so its part was worked out by separate code. It can miss faults that a phone shows.
