# YuE2 on the phone: the reading-speed probe and the token writer's test

This builds and runs `YuE2-phone-test-3`: how fast the Hexagon V73 of a Snapdragon 8 Gen 2 reads main memory while it computes, then how fast YuE2's token writer runs there at 4 bits. The zip's own README says how to run it. Nothing here has run on a phone yet.

| File | What it does |
|---|---|
| `Test-OnPhone.ps1` | The one command on the PC: runs both parts through `tools/Invoke-GeneratorTailProbe.ps1` and writes `phone-result.txt` |
| `New-MemoryProbe.ps1` | The probe as one Hexagon program, six threads: copies, four vector threads with PSC's `NibbleRow`, the matrix unit. `-Emulate` makes the same program for QEMU |
| `New-ProbeLibrary.ps1` | The probe's four folders: the library and its lists of measurements |

Build the probe, with PSC beside this checkout:

```powershell
./New-ProbeLibrary.ps1 -Out <zip>/library/probe -PowerML ../.. -PscKernels ../../../PSC/transfer/hexagon-kernels
```

It makes the libraries of the zip byte for byte (PSC `claude/row-kernels` 5fbc75e, December 26, 2026).

## Not here yet

- **The writer's job.** Its lists of steps and the place of every weight are still worked out by a throwaway script on a PC, outside this repository. It has to be written in PowerShell before the writer's part can be rebuilt from here.
- **Weights.** None are in the repository. The test downloads them itself: YuE2-3B by M-A-P, 4-bit file `yue2-3b-q4_0.gguf` from `audio-cpp/Yue2-3B-GGUF` at commit `d4cc8d8747278ddc5fc702d54ceb577c6a36e0cb`. **CC BY-NC 4.0:** not for commercial use, and keep the credit.

## Checked, December 26, 2026, in QEMU 8.2

- Simulated: the probe fills 1.5 GB and 2.15 GB on the chip and reads them back with no wrong 2 MB block. QEMU makes plain copies, has no matrix unit and gives no timing, so speed, heat and page faults are not checked.
- `Test-OnPhone.ps1` ran from start to end against a stand-in for the phone.
