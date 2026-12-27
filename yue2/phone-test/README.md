# YuE2 on the phone: the reading-speed probe and the token writer's test

This builds and runs `YuE2-phone-test-3`: how fast the Hexagon V73 of a Snapdragon 8 Gen 2 reads main memory while it computes, then how fast YuE2's token writer runs there at 4 bits. The zip's own README says how to run it. The probe ran on a OnePlus 11 on December 26, 2026: about 50 GB/s, and 45 to 46 with the chip hot and everything busy. The writer has run on a OnePlus 11 too, by Scott's notes, but that run's log isn't in any repository, so its speed is not in here yet.

| File | What it does |
|---|---|
| `Test-OnPhone.ps1` | The one command on the PC: runs both parts through `tools/Invoke-GeneratorTailProbe.ps1` and writes `phone-result.txt` |
| `New-MemoryProbe.ps1` | The probe as one Hexagon program, six threads: copies, four vector threads with PSC's `NibbleRow`, the matrix unit. `-Emulate` makes the same program for QEMU |
| `New-ProbeLibrary.ps1` | The probe's four folders: the library and its lists of measurements |
| `New-WriterProgram.ps1` | The writer's lists of steps for one copying thread and four vector threads, `program.clixml`, and `weights.bin` with `pieces.clixml`: which byte ranges of the published 4-bit file make up the weights |
| `New-WriterTest.ps1` | The writer's job for the phone runner from those: `front.bin`, `test.clixml`, `runner-layout.clixml`. `-Kept 4992` makes the stretch with 4,992 kept tokens, `-Emulate` the same job for QEMU |
| `New-LowBitProbe.ps1`, `New-LowBitCheck.ps1`, `New-FeedTest.ps1` | Weights of 2 bits and 1 bit straight into the matrix unit: what the loads do, whether they are exact, and how long the unit waits for weights. Results in `low-bit/` |
| `reference.psd1` | The reference song the test checks against: its prompt and its 750 music codes, written on a PC with the original weights (sampling seed 831001), and for each layer 4 times the largest kept value. Token numbers only, no weights |

Build the probe, with PSC beside this checkout:

```powershell
./New-ProbeLibrary.ps1 -Out <zip>/library/probe -PowerML ../.. -PscKernels ../../../PSC/transfer/hexagon-kernels
```

It makes the libraries of the zip byte for byte (PSC 5fbc75e, December 26, 2026). That was the branch `claude/row-kernels`, which is in PSC's main since December 27, with the same `Rows.ps1`. Use main.

Build the writer's part from the published 4-bit file (about 2 GB, see below), 836 turns:

```powershell
./New-WriterProgram.ps1 -Out <work> -Gguf yue2-3b-q4_0.gguf -Reference reference.psd1 -PscKernels ../../../PSC/transfer/hexagon-kernels -Turns 836
./New-WriterTest.ps1 -Out <zip>/library/song -Data <work> -PowerML ../.. -PscKernels ../../../PSC/transfer/hexagon-kernels -Queue
```

The first makes `weights.bin` byte for byte as the zip was built (about 30 seconds), the second the song job's `front.bin`. The zip has the lists beside them as JSON; here they are the same lists as `.clixml`, which the phone runner reads too. `weights.bin` stays out of the repository and the zip: the phone fetches the same bytes from the published file by the ranges in `pieces.clixml`.

## Not here yet

- **The expected tokens.** `expected-*.bin` in the zip came from running the job in QEMU with a C loader outside this repository. A PowerShell way to make them is not written yet.
- **Weights.** None are in the repository. The test downloads them itself: YuE2-3B by M-A-P, 4-bit file `yue2-3b-q4_0.gguf` from `audio-cpp/Yue2-3B-GGUF` at commit `d4cc8d8747278ddc5fc702d54ceb577c6a36e0cb`. **CC BY-NC 4.0:** not for commercial use, and keep the credit.

## Checked, December 26, 2026, in QEMU 8.2

- Simulated: the probe fills 1.5 GB and 2.15 GB on the chip and reads them back with no wrong 2 MB block. QEMU makes plain copies, has no matrix unit and gives no timing, so speed, heat and page faults are not checked.
- `Test-OnPhone.ps1` ran from start to end against a stand-in for the phone.
