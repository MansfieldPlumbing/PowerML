# Can the phone hold Bonsai 2.5 27B?

Tries the two risky parts of running Ternary Bonsai 2.5 27B on a Snapdragon 8 Gen 2 phone (SM8550, Hexagon V73) before any of the model is built. The weights are made up from seeds. Nothing of the model is downloaded and nothing of it is in here.

1. **Memory.** The model is 7.25 GB, and one session on the Hexagon chip reaches less than 4 GB. The test holds all of it, by two routes: several sessions that hand a row of numbers on, and one session that swaps pieces in and out.
2. **Scales.** The model has a scale for every 128 weights of every output, so the matrix unit's sums must be taken apart every 128 inputs. The test times the plain way against a quicker one, and compares every output with plain arithmetic.

## Run it

Needs Windows with PowerShell 7.7 and Git, the phone on USB with debugging allowed and the screen unlocked, and Kokoro's debuggable app (`dev.mansfieldplumbing.kokoro`) on the phone, which PowerML's runner borrows. About 200 MB free on the PC and on the phone.

```powershell
git clone -b bonsai-phone-test https://github.com/MansfieldPlumbing/PowerML
git clone https://github.com/MansfieldPlumbing/PSC
cd PowerML
./bonsai/phone-test/Test-BonsaiPhone.ps1
```

About ten minutes (a guess). If it stops, the same command goes on where it stopped. The file to send back is `build/bonsai/bonsai-result.txt`, unedited; git ignores that folder.

- `-Again hold` (or `limit`, or `kernels`) runs one part anew.
- `-CloseApps` first asks Android to end apps that only wait in the background. Use it, after a restart of the phone, if part 4 holds less than 7.25 GB and a line says `guard`.
- `-BuildOnly` builds everything without a phone.

**It is careful with the phone.** Memory is only taken while 1.2 GB stay free, and all of it goes back when the part ends or the app dies. An 8 GB phone skips part 4. The app's startup files are put back, and the result file says so. The test's own files come off the phone again. Nothing is installed, nothing plays.

## What the result file says

| Part | Pass | What it means |
|---|---|---|
| 1. Memory | none, just the figures | 16 GB is needed for the 27B |
| 2. Scales | `wrong: 0` | The times are for a whole matrix. The figure in brackets is the words a second that rate would give for all 25.6 thousand million weights |
| 3. One session | `wrong blocks: 0` | The size decides how many sessions or windows the model needs |
| 4. 7.25 GB | held with no wrong block, and every row `PASS` | The rows prove that the weights were read and multiplied right across sessions and windows |
| 5. Estimate | a number | Measured, estimated and not measured are kept apart |

**Going on with the 27B:** parts 2 to 4 pass by at least one route, and part 5 measures 5 words a second or more for the matrices. **Falling back to the 9B:** 7.25 GB cannot be held, the outputs are wrong both ways, or the matrices alone stay under about 3 words a second. Between 3 and 5 is a choice about patience.

## The quicker scales

The matrix unit always multiplies 64 rows of 32 bytes. One word with 16-bit numbers needs 2 of them, a row of low bytes and a row of high ones. So each group of 128 inputs gets rows of its own, with zeros in all the others. One pass over the weights then returns 32 groups' sums apart, 16 with two words, 8 with four. A vector thread multiplies them by their scales and adds them. The number of multiplies is the same as before; the sums are read out 2, 3 or 5 times for 5,120 inputs instead of 40.

A number goes in as itself plus 32,768, and one 32-bit constant for each output takes that out again. An output is the sum over the groups of scale x (sum of weight x number), divided by 256 and rounded down, in 32 bits.

A panel of 32 outputs: 256 bytes of 2-bit weights for each 32 inputs, 64 bytes of 16-bit scales for each 128 inputs, 128 bytes of constants, zeros up to the next 256. That is 43,776 bytes for 5,120 inputs, 2.14 bits a weight. **The published file's own order of weights is not read here.** Turning it into this one comes later.

## Files

| File | What it does |
|---|---|
| `Test-BonsaiPhone.ps1` | The command. Builds, runs, compares, writes the result |
| `New-BonsaiLibrary.ps1`, `BonsaiKernels.ps1` | The Hexagon library: fill, check, read and multiply. PSC emits it |
| `Bonsai.Sessions.ps1` | Runs on the phone: opens sessions, maps and unmaps memory, hands rows on |
| `BonsaiArithmetic.ps1` | The PC's plain arithmetic, compiled by PSC. It knows nothing of the matrix unit's rows |
| `BonsaiTasks.ps1` | How a task is written and a record is read |

Changed for this: `tools/Invoke-GeneratorTailProbe.ps1` and `src/runspace/KokoroGeneratorTailProbe.ps1` can hand the phone's bindings to a script staged beside the job (`-HostScript`), and `yue2/phone-test/LowBit.Common.ps1` gives its wrapper to other jobs (`Get-LowBitFront`). The 2-bit check in `yue2/phone-test` still builds the same library, byte for byte.

## Sources and hashes

| What | Version |
|---|---|
| PSC | `010036c8fb3e5ae13fe4dc05ba23926cfc12d271` |
| The library, 12,536 bytes | SHA-256 `553EA0BF7901B10B2BC0ECD2BB1932EA4F0F54DF0587ABE3A73970E1DCB2AF3E` |
| The 2-bit weight load | found exact on this phone by `yue2/phone-test/New-LowBitCheck.ps1` (`-Load c`) |
| Session and memory calls | `inc/remote.h` and `inc/rpcmem.h` of [qualcomm/fastrpc](https://github.com/qualcomm/fastrpc); the order of the calls is the one [llama.cpp](https://github.com/ggml-org/llama.cpp)'s Hexagon backend uses |
| Made-up weights and numbers | `[Random]` with the seeds 1, 2, 3 and 7 on the PC; xorshift32 on the chip, `Blocks` in `BonsaiArithmetic.ps1` has the same |

Another PSC may build another library. The result file has the hash of the one that ran.

## Checked, December 29, 2026

Without a phone:

- **The library's own bytes in QEMU 8.2.2 (`-cpu v73`)**, with a stand-in for the matrix unit and the copying engine: all three matrices, 1, 2 and 4 words, both ways, one and two threads. 616,448 outputs, 0 wrong. Filling, checking and a chain of four matrices were right too, and a wrong seed was noticed in every block.
- **Every packet but the matrix unit's own five** went through LLVM 18's disassembler and assembler for V73, which know the rules for what may stand together.
- **The whole command from start to end** against a stand-in for the phone: a pass, wrong answers, no second session, memory running short, an 8 GB phone, and the app dying halfway.

Not checked, because only the phone can:

- The matrix unit's real behavior in this job, and every time.
- Whether this phone's driver gives an ordinary app more than one session, how much a session takes, and what a swap costs.
- Qualcomm's own packet checker (`tools/Invoke-HexagonSimulator.ps1 -Mode Check`) was not run. It needs their SDK license accepted.
- What the rest of the model costs: attention, norms, the word table, the last matrix. Part 5 says so again.
