# Bonsai kernels on the phone, the night of January 1 to 2, 2027

Every run from 21:33 on January 1 to 00:34 on January 2 (US Eastern), failures included. OnePlus 11 (SM8550, Hexagon V73). Earlier runs of January 1 are in `../bonsai-phone-runs-20270101`. Numbers in the first column are the request numbers on the agents' shared board, topic `bonsai`.

**Exact** means that on every call the function returned (`rc=0`), every thread finished (`done=1`) and `wrong=0`, against what the PC computed for the same input. Nothing here is a model run, a tokens-a-second figure or a comparison with another runtime.

## Conditions

- Phone on AC power at 100 %, thermal status 0 throughout, battery 28 to 33 C, `nsp0` sensor 35 to 47 C.
- The DSP clock could not be read. The libraries vote `HvxPower`, `CoreTurbo`, `HmxPower`. CPU cluster clocks before and after are in `log.md` for the calls from 22:44 on.
- Each call started with the phone awake, idle and without the app process running. PC builds for later runs may have run on the PC at the same time.
- 11 calls with the same input in each run, unless said. Times are the median of a run; the phone's timer counts 19,200 a millisecond.
- The `ticks` lines were printed by a line added to `RingStream.Check.Host.ps1` for the run and removed afterwards; it was never committed.

## Runs

"us a bite" divides the feed line's time by 1.632.

| Request | Raw file `check-` | Library, case | Result | Time |
|---|---|---|---|---|
| 263 | `20270101-213351` | `deep`, as today | exact, 98,304 words | 2.388 ms (1.49 us a bite, ms / 1.6) |
| 263 | `20270101-213831` | `deep`, single | exact | 1.804 ms (1.13) |
| 263 | `20270101-213928` | `deep`, cm | exact | 1.804 ms (1.13) |
| 263 | `20270101-214408` | `deep`, sm | **wrong** 84,820 of 98,304, every call | 3.326 ms |
| 268 | `20270101-214033` | `halfproduct`, 4 tiles | **wrong** 2,219 of 32,768 (these bytes are the answer asked for) | 1.891 ms |
| 268 | `20270101-214134` | `halfproduct`, 64 tiles | **wrong** 2,586 of 32,768 (the same) | 1.849 ms |
| 270 | `20270101-214238` | `vectorfloat` | **wrong**: call 0 137,767, calls 1 to 10 72,696 of 180,224 | 1.154 ms |
| 270 | `20270101-214554` | `vectorfloat`, step lines for two calls | **wrong**: in steps 0 to 6 the phone gave 0 where a value was due; steps 7 to 10 exact | 1.155 ms |
| 244 | `20270101-215051` | `lineone`, 64 rows | exact | 2.960 ms (1.81) |
| 244 | `20270101-215252` | `linetwo`, 128 rows | exact | 4.578 ms (2.81) |
| 244 | `20270101-220146` | 64 rows, timed | exact | 2.873 ms (1.76) |
| 244 | `20270101-215421` | 128 rows, timed, ahead 4 | exact | 4.383 ms (2.69) |
| 244 | `20270101-215547` | 128 rows, timed, ahead 6 | exact | 4.354 ms (2.67) |
| 244 | `20270101-215705` | 128 rows, timed, ahead 8 | exact | 4.389 ms (2.69) |
| 265 | `220508`, `220853`, `222721` (January 1) | `lineone`, 64 rows | **hangs**: `done=2`, `quit=99 why=4`, stopped at tile 392 | about 4.59 s, the watchdog |
| 265 | `220735`, `222534` | `linetwo`, 128 rows | **DSP crash**, `rc=0x8000040D` on call 0 | none |
| 293 | `221956` | `lineone`, 64 rows | **hangs**, as 265 | about 4.58 s |
| 293 | `222201` | `linetwo`, 128 rows | **DSP crash**, as 265 | none |
| 320 A | `20270101-224531` | `lineone` of 244, control | exact | 2.951 ms (1.81) |
| 320 B | `225329`, `225539`, `230518` | `lineone`, new build | **hangs** at tile 392; three runs | about 4.59 s |
| 257 | `20270101-230923` | `tablesone`, 64 rows | exact, 2,560 words | 1.101 ms with digests |
| 257 | `20270101-231022` | `tablestwo`, 128 rows | exact | 1.652 ms with digests |
| 257 | `20270101-231146` | 64 rows, timed | exact | 0.944 ms (1.83 us a tile) |
| 257 | `20270101-231248` | 128 rows, timed | exact | 1.348 ms (2.62 us a tile) |
| 332 | `20270102-002834` | `lineone` | **hangs**: wrong 1,536 of 1,536 | 4.594 s |
| 332 | `20270102-003057` | `deeplineone` | **hangs**, the same | 4.593 s |
| 288 | `20270102-003410` | `outone`, 64 rows | **hangs**: `done=2`, wrong 1,016 of 1,024 | 4.812 s |

What the records show about the failures:

- **128-row crash (265, 293):** TLB miss on a write to address 0, error `0x7003`, in the matrix routine (`forensics-265.txt`). `Mov 7 14` follows an `IfMoreThan` that overwrites register 14 in `ByteTiles` of `experiments/bonsai-feed/Line.Program.ps1`.
- **64-row hang (265, 293, 320 B):** no DSP or kernel fault was logged (`b-lineone-392-logcat-excerpt.txt`). The author of these lines has since reported a loop start encoded 4 bytes early; no fixed build has run, so this is not confirmed on the phone.
- **`out_proj` (288):** does not finish; cause not known.

Not run in the sessions above: the timed cases of 265 and 293, 320 C and D, 332's `linetwo` and `deeplinetwo`, 288's `outtwo` and timed cases.

The app process refused two `outone`/`outtwo` calls at 23:26 (`The app is running`, nothing run). Other refused calls (phone asleep or in use) and one USB drop before anything was staged are in `log.md`.

## Builds

| Request | PowerML | PSC | Library SHA-256 |
|---|---|---|---|
| 263 | `1f1149603ad611bd8a06e4a1087ffc1429d12ea4` | `ff481fc5275e98bb1e59bc7812502199a722ea39` | `deep` `B5E0C8E87AA37693D63A99AB2540167D51D5F8621F35B5C7ED25EA02D443668A` |
| 268 | the same | the same | `halfproduct` `576A8ACED0CDD894A6DCD8C384C5F295CC7B4B747809FCEA5F493105D347EBC7` |
| 270 | the same | the same | `vectorfloat` `C41F0709BF7B7969746F46BC7B2640A611C62742BDAD0AE2D5A736D28A6915AE` |
| 244, 320 A | `bc6c93cfe5d66dad38fdc48e93f166bc79388acc` | `0e1c7b75b7b093e8b711faeda0699e0120495b71` | `lineone` `E0C823C5DD23E59FE9DFB1B3FB91276F1D0D692191DE0FA1D61F9CDF3BB18AD2`, `linetwo` `87073747EAEBC0BA90DAFBDBC4468A81A61F6F7459E8FD9243D1017015979F01` |
| 265 | `c9aa8b305471bff8916869c4840c83558901b31c` | `ae6593049f518d79b1195842e683e20fac4d7b28` | `lineone` `262575FACE5C6B0C5799D17DA5CD9A5526D7B5A8D20A87AFB523CCDD01BBFE75`, `linetwo` `AB72FC8811F4ABEDC292AA310B7E8329167FA5C82064AB85B0958041A798EFF7` |
| 293 | `132c1b6ddb121eabcd5d789a61f4794c5974bf9b` | `bde0a8ec1de02481c69338d1f8b20a091995a99d` | `lineone` `B1D185ADF3E2D898EA7C278647F29037EA322CB9C3F5CDE6D142721A14CDDA16`, `linetwo` `9C4CF50C77E95D21DBADBD02DECF59CD9CEA8875CD0F697A9B255DBDA7913FE7` |
| 320 B | `15125c4e96d1bb839ceab566af97dfcb63f7822e` | `53fe33d4735d66a9843ef9cf4f04d4e29ef85a88` | `lineone` `BDF4E089E92D6D4D7B076BAF2B858E61E6B82D3A94C4CCC26B50A34A8CC05C8B` |
| 257 | `4fd59e8f2eaf1aef7a620ab3bb00f663f0f1d128` | `eafdd331222cfc943a592eaa8b37dd05e0d74ab6` | `tablesone` `1C633C1FC8EE97B92C3C7BB424656317194836641A9271F5683E47649AF4612E`, `tablestwo` `B6BA369A527A32B0E0F32ADE8A88141B36FDDEC2F3CA2DFAA731E771BAFB6E84` |
| 332 | `2a3afc298ba4135612a2fd44e7226f5d81e431ae` | `82079ea40d926c5347a2bb996cd63a0a145e5051` | `lineone` `A36AEDE0DFE7C785DFA89D185EF815E15F4295428D5B0F395EDBEFD17CA8C88A`, `deeplineone` `50C74BF691D5BEAA02DB0A50E7ECCCEBA8AE2E786E8CEF30E6A321C267F20AD4` |
| 288 | `87d08ed4a2ea4fae523073d790101c80b4aea72f` | `aafd0b565a8ede3dd64784377be3d0667e3b5ce5` | `outone` `4E66432E73AECA2125A5D3C6568CFEDFBFA7930214EE6574563D436F050A4445` |

## Not run yet

Phone runs stopped at 00:41 on January 2: the owner stopped interpreted builds, and the runner builds the library again on every call. Every item here waits for a runner that accepts a finished library by its SHA-256, or a compiled builder. Where a library is not built, it also waits for the compiled build.

| Request | What | PowerML / PSC | Library | On the PC | Also waits for |
|---|---|---|---|---|---|
| 343 | recurrence | `03006630` / `48007882` | `recurone` `7F5728E0...`, `recurtwo` `401515F2...` | libraries and fixtures built | nothing else |
| 345 | recurrent half in one call | `f71b85c4` / `48007882` | `halfone` `02F56E84...`, `halftwo` `33CA8E11...` | not built | 343 exact |
| 323 | the 244 line at the CoreMax clock | `a252b575` / `0e1c7b75` | `linetwo` `82433265...` | fixtures built (those of 244), library not | nothing else |
| 201 | ends | see the board | | not built | nothing else |
| 251 | attention runner | PSC `09b326b9` | `attnrun` `887E7810...` | not built | nothing else |
| 288 | `outtwo`, timed | `87d08ed4` / `aafd0b56` | `outtwo` `70B694B6...` | built | `outone` does not finish |
| 332 | `linetwo`, `deeplinetwo` | `2a3afc29` / `82079ea4` | `1A987030...`, `52CCEA98...` | built | its author withdrew them: they hold the loop-start fault |
| 320 D | attention line | see the board | `attnline` | not built | a fixed build, same fault |
