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

As it stood at 00:41; runs from 00:55 are in the last section. Phone runs stopped at 00:41 on January 2: the owner stopped interpreted builds, and the runner builds the library again on every call. Every item here waits for a runner that accepts a finished library by its SHA-256, or a compiled builder. Where a library is not built, it also waits for the compiled build.

| Request | What | PowerML / PSC | Library | On the PC | Also waits for |
|---|---|---|---|---|---|
| 343 | `recurtwo`, timed recurrence | `03006630` / `48007882` | `recurtwo` `401515F2...` | library and fixtures built | `recurone` crashes (below) |
| 345 | recurrent half in one call | `f71b85c4` / `48007882` | `halfone` `02F56E84...`, `halftwo` `33CA8E11...` | not built | 343 exact |
| 323 | the 244 line at the CoreMax clock | `a252b575` / `0e1c7b75` | `linetwo` `82433265...` | fixtures built (those of 244), library not | nothing else |
| 201 | ends | see the board | | not built | nothing else |
| 251 | attention runner | PSC `09b326b9` | `attnrun` `887E7810...` | not built | nothing else |
| 332 | `linetwo`, `deeplinetwo` | `2a3afc29` / `82079ea4` | `1A987030...`, `52CCEA98...` | built | its author withdrew them: they hold the loop-start fault |
| 320 D | attention line | see the board | `attnline` | not built | a fixed build, same fault |

## After the stop: finished libraries only, 00:55 to 01:00 on January 2

Run with `Invoke-RingStream.ps1 -Library`, which builds no phone library; the host on the phone is the one of `03006630`. Fixtures made before the stop. Same phone and conditions as above (battery 28.9 to 29.3 C, thermal status 0, `nsp0` 37 to 46 C); the phone had been idle for about 42 minutes. 53 of 53 files were restored after each run.

| Request | Raw file `check-` | Library, case | Result | Time |
|---|---|---|---|---|
| 343 | `20270102-005557` | `recurone`, 64 rows | **DSP crash** on call 0: `rc=0x8000040D`, precise exception `0x2601`, bad address `0xFF3FF900` (`recurone-crash-logcat.txt`) | none |
| 373 | `20270102-005719` | `outone` patched, 64 rows | exact, 1,024 words | 0.684 ms with digests |
| 373 | `20270102-005826` | `outtwo` patched, 128 rows | exact | 1.121 ms with digests |
| 373 | `20270102-005918` | `outone` patched, timed | exact | 0.609 ms |
| 373 | `20270102-010004` | `outtwo` patched, timed | exact | 1.007 ms |

| Library | PowerML / PSC it was built from | SHA-256 |
|---|---|---|
| `recurone` | `03006630054d130b81028fbd62a0e73f7a163c8d` / `480078823a11aca2ab55b6451abb5876ff66b8a5` | `7F5728E0C4B1C1215D4E4822965AC74B794A584191971A0BC80D84C494635B05` |
| `outone`, patched | `87d08ed4a2ea4fae523073d790101c80b4aea72f` / `aafd0b565a8ede3dd64784377be3d0667e3b5ce5` | `1D40A6CF51AF3DD232C13B6D2F7C00795B5F4AF3B38A4964D297FAD622FD2CF8` |
| `outtwo`, patched | the same | `69619F3AFF0B68CA17DD5F44CD880022594CB1894CC5FD5C4FCD9937C6F3265B` |

The patch is 8 bytes a place on the finished library (board post 375): the two instructions of one packet swapped, so that `loop0` stands first and its start is not 4 bytes early. One place in `outone` (file offset `0x2f74`), two in `outtwo` (`0x30dc`, `0x31c8`). With it `out_proj`, which did not finish before (request 288 above), is exact. The source fix is in PowerML `1dedb36`.

`recurtwo` and the timed recurrence cases were not run: the request was to stop at the first that does not finish.

## Repaired libraries, 01:05 to 01:16 on January 2

Finished libraries again, nothing built. Every run: 11 calls, `rc=0 done=1`, 53 of 53 files restored. Battery 29.4 to 30.2 C, thermal status 0, `nsp0` 37 to 45 C, phone idle for about an hour.

**Feed-forward lines of `2a3afc298ba4135612a2fd44e7226f5d81e431ae` / PSC `82079ea40d926c5347a2bb996cd63a0a145e5051` (board post 385).** The same two instructions swapped as for `out_proj`. All exact, `wrong=0` of 1,536. The stop at tile 392 is gone. Runs in the order of the raw files `010543` to `011224`.

| Library, patched | Rows | With digests | Timed (128 rows: ahead 6) | SHA-256 after the patch | File offsets |
|---|---|---|---|---|---|
| `lineone` | 64 | 2.674 ms (1.64 us a bite) | 2.562 ms (1.57) | `B54E420E4F8C635A155815208FF7EF0E66A81BD7DBF0127FBC262AF1A8DE9BC9` | `0x37fc` |
| `deeplineone` | 64 | 2.671 ms (1.64) | 2.661 ms (1.63) | `EEA24684DB8013F527B3564725B26B70A46C1D7BC93F6D7A8CACBC31FD4CF3AA` | `0x3844` |
| `linetwo` | 128 | 4.137 ms (2.53) | 3.928 ms (2.41) | `711C852DF69EC509680B04C3255949927F0C8C2A209328E2C1B695F5040B229F` | `0x3988`, `0x3a5c` |
| `deeplinetwo` | 128 | 3.847 ms (2.36) | 3.604 ms (2.21) | `6D87E98F75AF31398582A3F76110C8E310F656242B15956A0BAC77A2C271410C` | `0x39d0`, `0x3ad8` |

The same eight runs were made again at 01:43 to 01:51 with the unit's and the hands' ticks printed (board post 419): raw files `014331` to `015011`, all exact, times within 1.3 % of the table. The ticks and what each word means are at the end of `log.md`.

**The recurrence, 64 rows (board post 405).** `recurone` of `03006630` / `48007882` with 14 instruction words changed: the addresses of x and the work area, which were 256 bytes off a 2,048-byte line. SHA-256 after: `DF2921769F263B70B833B186F81FD0FDD4E4B8FEFB0B999D83BECFDEF31ED3F6`.

| Raw file `check-20270102-` | Case | Result | Time |
|---|---|---|---|
| `011402` | with digests | `done=1 quit=0`, off exact arithmetic by 0.243 % (heads) and 0.322 % (tables), as in QEMU | 2.033 ms |
| `011500` | timed | the same | 1.850 ms |

`wrong=` is large on these lines and means nothing: the answer holds floats. `recurtwo`, repaired the same way, ran next (below).

**The recurrence, 128 rows (board post 411).** `recurtwo` of `03006630` / `48007882` with 8 instruction words changed, the same fault as in `recurone`. SHA-256 after: `29FD9CCD2DDCC140AAA6596B559514CE113EBF781DB8EE9ED265458F10E0520A`.

| Raw file `check-20270102-` | Case | Result | Time |
|---|---|---|---|
| `011932` | with digests | `done=1 quit=0`, off exact arithmetic by 0.245 % (heads) and 0.320 % (tables) | 3.338 ms |
| `012029` | timed | the same | 3.005 ms |

## The attention half as a line, 128 rows, 02:08 to 02:13 on January 2 (board post 445)

`attnline` of layer 3, SHA-256 `64CF90BA1D5DFEB1EED250E4BF47AA51284129DC8E0BB9A9811AC0972EEEC998`, with 0, 1,024 and 1,920 positions before. Its first exact run on a phone. Library and fixtures were made on the PC by builders that PSC compiled (PSC `d9f04f9`, `PSC.ps1` `91546F4B`; PowerML `ff4413d`), and every SHA-256 named in the request matched. Run with main's `Invoke-RingStream.ps1 -Library`. Every run: 11 calls, `rc=0 done=1 wrong=0` of 2,048, 53 of 53 files restored. Battery 29.5 to 30.1 C, thermal status 0, `nsp0` 38 to 42 C.

| Raw file `check-20270102-` | Positions before | Case | Result | Time |
|---|---|---|---|---|
| `020803` | 0 | with digests | exact | 2.352 ms |
| `020853` | 1,024 | with digests | exact | 4.703 ms |
| `020942` | 1,920 | with digests | exact | 6.652 ms |
| `021034` | 0 | timed | exact | 2.199 ms |
| `021141` | 1,024 | timed | exact | 4.534 ms |
| `021236` | 1,920 | timed | exact | 6.507 ms |

What the unit's thread waited for is at the end of `log.md`.

## The joined recurrent half, and longer pauses, 02:21 to 02:29 on January 2 (board posts 453, 451)

Made on the PC by builders that PSC compiled (`PSC.ps1` `91546F4B`); every SHA-256 named in the request matched. Run with `Invoke-RingStream.ps1 -Library`, 53 of 53 files restored after each run, thermal status 0. Battery 29.7 to 29.9 C.

- `halftwo` `B2CCFD8F169B107297DD449C7872EBFEF6FBF6134AC55F11B367CA2DF8C4FDC0`: the recurrence of layer 0 with `out_proj` behind it in one call, 128 rows (PSC `33288753`, PowerML `89d858fa`, whose check host printed the `stages` and `off_by` lines).
- `deeplinetwo` with the waiting threads standing still longer between two looks (PSC `3cc82c5`, PowerML `027cf2b`): pause 96 is `52E642CA0090D8FA9BBCA4DBE344AD9F849DAF43950F3841C6C14EE188B8A7AC`, pause 255 `BD791A52ED2771DB99AFDF4D1E925FEF3289CC0EE39D88F2BD6289E7D2F380A4`. Pause 8 is today's `6D87E98F`.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `022129` | `halftwo` | with digests | **wrong**: x1 4.1 to 4.5 % off, 0.474 % in QEMU | 4.701 ms (says nothing on a wrong answer) |
| `022319` | `deeplinetwo` | pause 8, timed, ahead 6 | exact | 3.606 ms |
| `022421` | `deeplinetwo` | pause 96, with digests | exact | 3.770 ms |
| `022525` | `deeplinetwo` | pause 96, timed, ahead 6 | exact | 3.533 ms |
| `022631` | `deeplinetwo` | pause 255, with digests | exact | 3.747 ms |
| `022734` | `deeplinetwo` | pause 255, timed, ahead 6 | exact | 3.504 ms |
| `022840` | `deeplinetwo` | pause 8 again, timed, ahead 6 | exact | 3.597 ms |

`halftwo` finishes (`rc=0 done=1 last=2 quit=0`), but the number of wrong bytes changes from call to call with the same input, where `recurone` and `recurtwo` alone gave the same number in all eleven calls. So timing or the cache is the suspect, not the arithmetic; the cause is not proved. Its timed case and the whole layer (`layertwo`) were not run: the request was to stop at the first that is wrong. A pause of 255 makes the line about 2.7 % faster.

## The attention line with 64 outputs a pass, and 256 rows, 02:30 to 02:38 on January 2 (board posts 452, 449)

Made on the PC by builders that PSC compiled (`PSC.ps1` `91546F4B`); every SHA-256 named in the requests matched. Run with main's `Invoke-RingStream.ps1 -Library`, 11 calls each, 53 of 53 files restored after each run, thermal status 0. Layer 3.

- `deepattnline`: the attention half as a line with 64 outputs a pass, 128 rows (PSC `3cc82c5`, PowerML `027cf2b`), SHA-256 `5419B98E81BD69FB88FB8E0464E4417CAB23A7C5E2693F71873353AABA611AFD`.
- `slicesfour`: the feed-forward half with 256 rows (PSC `e2f8089`, PowerML `53de3b4`), SHA-256 `3186417F925E64C3108600D3A3A73F2768F73117F7F18FC5D50D9BA521514FAC`.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `023025` | `deepattnline` | 0 before, with digests | exact | 2.323 ms |
| `023138` | `deepattnline` | 1,920 before, with digests | exact | 6.617 ms |
| `023237` | `deepattnline` | 0 before, timed | exact | 2.177 ms |
| `023335` | `deepattnline` | 1,920 before, timed | exact | 6.459 ms |
| `023520` | `slicesfour` | with digests | exact | 7.678 ms |
| `023636` | `slicesfour` | timed | exact | 6.002 ms |
| `023739` | `slicesfour` | timed, tiles 6 ahead | exact | 5.919 ms |

`wrong=0` in a timed case of `slicesfour` only says that no digests were written, as meant; its arithmetic is checked by the case with digests.

`deepattnline` against `attnline` above: 2.177 against 2.199 ms with 0 positions before and 6.459 against 6.507 ms with 1,920, about 1 % less. The matrix unit's own part falls by about 7,500 ticks, and its waits for the vector threads grow by about as much.

`slicesfour` takes 23.4 us a row timed, and 23.1 with tiles 6 ahead. `deeplinetwo` with 128 rows takes 28.1 (3.597 to 3.606 ms), so 256 rows are about 17 % cheaper a row.

## A whole recurrent layer in one call, and the recurrence a third faster, 02:39 to 02:49 on January 2 (board posts 464, 458)

Layer 0, 128 rows. Made on the PC by builders that PSC compiled (`PSC.ps1` `91546F4B`); every SHA-256 named in the requests matched. Run with `Invoke-RingStream.ps1 -Library`; the check host was the one of PowerML `89d858fa`, which prints the `stages` and `off_by` lines. 11 calls each, `rc=0 done=1 quit=0` in all of them, 53 of 53 files restored after each run, thermal status 0, battery 30.5 to 31.2 C.

- `recurtwo` with the finished words in cached memory (PSC `141c3c01`, PowerML `57972dbe`): `BEFE53C3EF6EAFB9595988129AE2C3E142DD0999699622C5C6A2400167AAABDA`. Beside it the one before, `29FD9CCD`, on the same fixtures.
- `halftwo`, the recurrence and `out_proj` in one call, repaired (PSC `83899b7a`, PowerML `89d858fa`): `4B5FFF4BF754E5AFD7A7C57E89B47B56C384307F5623B6054329D3188B1072D0`.
- `layertwo`, the same with the feed-forward half behind it: `55BB9EEA12A46563FECA13A1C259A242EE29DCD52C0366F157CB33AE716F3C82`.

These have floats in them, so the answer is held against exact arithmetic as how far off it is, and the number of bytes that differ has to be the same in every call. It was, in all eight runs.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `023935` | `recurtwo` `BEFE53C3` | cached, with digests | right: heads 0.245 %, tables 0.320 % off | 2.393 ms |
| `024043` | `recurtwo` `29FD9CCD` | before, with digests | the same | 3.330 ms |
| `024206` | `recurtwo` `BEFE53C3` | cached, timed | the same | 2.052 ms |
| `024316` | `recurtwo` `29FD9CCD` | before, timed | the same | 3.007 ms |
| `024450` | `halftwo` | with digests | right: x1 0.474 % off | 4.705 ms |
| `024612` | `halftwo` | timed | the same | 4.278 ms |
| `024716` | `layertwo` | with digests | right: x2 0.382 % off | 9.087 ms |
| `024847` | `layertwo` | timed | the same | 8.441 ms |

The fault of the section before (`halftwo` `B2CCFD8F`) is found and gone: the hands wrote only 32 of each head's 64 rows back from the cache before the next stage read them from main memory.

Where the time goes in `layertwo`, timed, medians: the recurrence ends after 3.11 ms, `out_proj` at 4.40, the feed-forward half at 8.44. The joined libraries still have the recurrence of before. The cached one alone is 0.95 ms faster, so a layer with it should come to about 7.5 ms; that is a sum, not a run.

## A whole full-attention layer in one call, 02:49 to 02:54 on January 2 (board post 465)

`deepattnlayer`: the attention half and the feed-forward half of layer 3 in one call, 128 rows, x1 staying in fast memory between them, 64 outputs a pass. SHA-256 `C07FA92CFFAC8FED4890E96FAE1E84608951D7E7919589F64D26F8B00BA3C0A7`. Made on the PC by builders that PSC compiled (PSC `d20acf7`, `PSC.ps1` `91546F4B`; PowerML `755b76b`); the library's SHA-256 and the fixtures named in the request matched. Run with main's `Invoke-RingStream.ps1 -Library`. 11 calls each, `rc=0 done=1 wrong=0` of 3,584, 53 of 53 files restored after each run, thermal status 0, battery 31.1 to 31.2 C.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `025002` | `deepattnlayer` | 0 before, with digests | exact | 6.053 ms |
| `025111` | `deepattnlayer` | 1,024 before, with digests | exact | 8.297 ms |
| `025227` | `deepattnlayer` | 0 before, timed | exact | 5.734 ms |
| `025333` | `deepattnlayer` | 1,024 before, timed | exact | 8.048 ms |

`wrong=0` in a timed case only says that no digests were written, as meant; the arithmetic is checked by the cases with digests.

Timed, the attention half ends after 2.11 ms with 0 positions before and after 4.42 ms with 1,024 (medians of the `stages=` lines). The feed-forward half behind it takes 3.63 ms both times.

## How long the hands' kernels take beside the matrix unit, 02:54 to 02:59 on January 2 (board post 455)

`feedclock` of layer 3, 128 rows: each kernel timed with one, two and four vector threads at it, once with the matrix unit multiplying beside them and once with it standing still. Two builds: pause 8 `D44E0EFA1EF1B1EAFEEFAC58D23DAA17FBA44952EBE5A14FF87695C6D8A3D893` and pause 255 `FF81AE68C66DCA0153B951E9A05181F2D56238CF668DFCCBA8B10DAC2E3781CF` (PSC `7cd9d06`, `PSC.ps1` `91546F4B`; PowerML `ea607ba`). Made by builders that PSC compiled; both SHA-256 matched the request. Run with main's `Invoke-RingStream.ps1 -Library`, 11 calls each, `rc=0 done=1`, 53 of 53 files restored after each run, thermal status 0, battery 31.0 to 31.1 C. For the run only, the check host also printed the 144 numbers from output byte 4,096 on, a `clock` line a case.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `025449` | `feedclock` | pause 8, unit working | done | 6.820 ms for the whole list |
| `025602` | `feedclock` | pause 8, unit still | done | 5.520 ms for the whole list |
| `025714` | `feedclock` | pause 255, unit working | done | 6.702 ms for the whole list |
| `025827` | `feedclock` | pause 255, unit still | done | 5.116 ms for the whole list |

`wrong=` in the raw files is 167 or 168 of 1,536 and says nothing here: a clock has no expected answer.

Ticks of 19.2 MHz for one measurement (the calls in it in brackets), medians of 11 per thread, then the mean of the threads that run. Each cell is one / two / four threads.

| Case | Pause 8, unit working | Pause 8, unit still | Pause 255, unit working | Pause 255, unit still |
|---|---|---|---|---|
| make (24) | 1929 / 1822 / 2011 | 1294 / 1144 / 1216 | 1822 / 1689 / 1850 | 1144 / 1005 / 1136 |
| silu (64) | 1251 / 1176 / 1175 | 827 / 805 / 864 | 1178 / 1093 / 1113 | 799 / 766 / 795 |
| codes_1024 (12) | 3202 / 3064 / 3017 | 2262 / 2318 / 2353 | 2952 / 2846 / 2907 | 2148 / 2065 / 2218 |
| add_five (24) | 636 / 616 / 676 | 445 / 468 / 548 | 630 / 598 / 668 | 436 / 461 / 547 |
| stores (24) | 1767 / 1709 / 1821 | 1066 / 1190 / 1263 | 1547 / 1510 / 1660 | 901 / 884 / 1117 |
| loads (24) | 1759 / 1706 / 1805 | 1190 / 1270 / 1432 | 1568 / 1563 / 1666 | 902 / 898 / 1296 |
| looks (24) | 1138 / 1188 / 1380 | 1160 / 1276 / 1426 | 871 / 934 / 1360 | 884 / 882 / 1308 |
| sums (24) | 665 / 677 / 916 | 678 / 765 / 951 | 458 / 510 / 914 | 465 / 462 / 866 |
| scalars (24) | 1075 / 1071 / 1183 | 929 / 1106 / 1254 | 597 / 673 / 1102 | 614 / 600 / 1088 |
| back_fast (8) | 13372 / 13344 / 13235 | 10223 / 10499 / 10404 | 13785 / 13522 / 13135 | 9979 / 10080 / 10381 |
| back_cached (8) | 5822 / 6055 / 6036 | 5768 / 5970 / 6032 | 5687 / 5938 / 6026 | 5692 / 5952 / 5963 |
| one_fast (8) | 9073 / 9068 / 9208 | 6428 / 6699 / 6663 | 9216 / 9160 / 9178 | 6295 / 6499 / 6670 |

With four threads, the working matrix unit slows only what touches fast memory: `make` by 65 %, `silu` 36, `codes_1024` 28, `add_five` 23 (pause 8). Look-ups, sums, scalar steps and the cached stack stay within 6 %. A number back from the vector unit takes 67 ns through fast memory and 31 ns through the cached stack, with four threads and the unit working.

Single threads of one case differ by up to some 40 % in places, so a difference of a few percent here proves little.

## The recurrent layer with nothing leaving fast memory, and longer pauses, 02:59 to 03:09 on January 2 (board posts 472, 478)

Layer 0, 128 rows. Made on the PC by builders that PSC compiled (`PSC.ps1` `91546F4B`); every SHA-256 named in the requests matched. Run with `Invoke-RingStream.ps1 -Library`; the check host was the one of PowerML `aff1107`, which prints the `stages`, `off_by` and `laps` lines. 53 of 53 files restored after each run, thermal status 0, battery 30.4 to 31 C.

- `layertwo` `E5099E6300BE0A565C6B61449EE54036323FDFF01F33013D2ABC649CE49CD8FB` and `halftwo` `056580B5EE5BC76B988603460AFE52BF1233991E85EB7F1AEBD5D6CF3E827647` (PSC `35bc0eb`, PowerML `8e7703b`): the cached recurrence inside, and the numbers between the stages staying in fast memory.
- `recurtwo` with a clock in it `7E3E4143668A411DF1A2ECF02DC04A8D648CD904EF1E4302E0B727BA19FBF732`, and `layertwo` with pauses of 255 `B867083C405865664336448949A47326018003FF1111A7C94FB9CA577961158D` (PSC `a02cde1`, PowerML `aff1107`).

**The first try failed.** `025935`, `layertwo` `E5099E63` on the fixture of board post 464: one call, `rc=14 done=0 call=0`. The library refused its buffers before it began: its output is 163,840 bytes longer than that fixture's (7,819,264 against 7,655,424), although the request said that the sizes were the same. With fixtures of the branch's own size, and the same input, given and expected bytes, the same library is right.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `030500` | `layertwo` `E5099E63` | with digests | right: x2 0.382 % off | 7.651 ms |
| `030604` | `layertwo` `E5099E63` | timed | the same | 7.071 ms |
| `030710` | `halftwo` `056580B5` | timed | right: x1 0.473 % off | 3.186 ms |
| `030809` | `recurtwo` `7E3E4143` | with the clock, timed | right: heads 0.245 %, tables 0.320 % off | 2.060 ms |
| `030907` | `layertwo` `B867083C` | pause 255, timed | right: x2 0.382 % off | 6.741 ms |

11 calls each, `rc=0 done=1 quit=0`, and the same number of differing bytes in all 11. The layer took 8.441 ms before, so it is 16 % faster, and 20 % with the longer pauses.

Where a hand's time goes in the recurrence, ticks, medians of 11 (the `laps=` lines):

| Hand | copies | keys and queries | turning | wait | chain and mix | solve | values | sides | wait | finish |
|---|---|---|---|---|---|---|---|---|---|---|
| 0 | 2255 | 840 | 154 | 252 | 1656 | 2861 | 1079 | 339 | 1885 | 1705 |
| 1 | 2333 | 1007 | 214 | 555 | 1803 | 3136 | 1186 | 390 | 1545 | 1783 |
| 2 | 2328 | 868 | 174 | 260 | 2277 | 3064 | 1135 | 356 | 1742 | 1767 |
| 3 | 2164 | 806 | 170 | 454 | 2316 | 2894 | 1090 | 341 | 1317 | 1653 |

## The model's two ends, the feed-forward transform on the matrix unit, cached factors, 04:16 to 04:43 on January 2 (board posts 485 to 499)

The first runs ever of the model's front (128 tokens to the first layer's x) and of its end (x after the last layer to the 20 likeliest words). Made on the PC by builders that PSC compiled (`PSC.ps1` `91546F4B`); every SHA-256 that the posts name matched, of libraries and of fixtures. Run with `Invoke-RingStream.ps1 -Library`; the check host was the one of PowerML `7f3d4dc`. 53 of 53 files restored after each of these runs, thermal status 0, battery 31.2 to 32.9 C.

- PSC `9a8e022`, PowerML `4321321`: `tokencall` `91DFA0040C0E4D82ACD967A99C300F9C0E1F441636944AE2946F09E2AA04CE5B`, `endcall` `CC3E0E3CBEC51FD7A0CBE7810BA43CE6579A1B2D9787A6A867E8E9F98437A343`, and with pauses of 255 `52CE3D2ECED3431BADC4A32756D1998A8F77CD9DB0FEF3CD20868F50C58F9EF0`.
- PSC `0f548ad`, PowerML `3fa4adc`: `turnlinetwo` `9CC1F662E1B20F456B0663411666F4698FB67B77D8B17288FE6828DA9FEFCB06`, `deeplinetwo` `F026EEAD6DFB86D4FE67ED40A19A750A258E645BB2F6C001D08960E2754E71B9`, `deepattnlayer` `14E95E6B00F45917254EE6FED3E2ABCC3F5D7F26C50D434D795BDDD9A9911B3F`.
- PSC `7f62124`, PowerML `a1c4fec`: `recurtwo` `03D415B6A9904372779C7B8F465106900809584508362BB045978F7E7B6C8CB0`.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `041630` | `tokencall` `91DFA004` | 128 tokens | **DSP crash**, `rc=0x8000040D`, all of x right | none |
| `043955` | `tokencall` `91DFA004` | the same again | **DSP crash**, the same | none |
| `041833` | `endcall` `CC3E0E3C` | 1 row, digests | exact | 25.143 ms |
| `042042` | `endcall` `CC3E0E3C` | 1 row, timed | exact | 24.917 ms |
| `042240` | `endcall` `CC3E0E3C` | 4 rows, digests | exact | 25.535 ms |
| `042449` | `endcall` `CC3E0E3C` | 4 rows, timed | exact | 25.468 ms |
| `042652` | `endcall` `52CE3D2E` | pause 255, 4 rows, timed | exact | 16.846 ms |
| `042851` | `turnlinetwo` `9CC1F662` | digests | **wrong**: 1,024 of 1,536 bytes, every call | 3.487 ms |
| `044153` | `turnlinetwo` `9CC1F662` | the same again, with x2 | **wrong**, the same | 3.456 ms |
| `043006` | `deeplinetwo` `F026EEAD` | digests | exact | 3.441 ms |
| `043114` | `deeplinetwo` `F026EEAD` | timed | exact | 3.260 ms |
| `043237` | `deeplinetwo` `BD791A52` | timed, beside it | exact | 3.551 ms |
| `043352` | `deepattnlayer` `14E95E6B` | 0 before, digests | exact | 5.374 ms |
| `043510` | `deepattnlayer` `14E95E6B` | 1,024 before, digests | exact | 7.587 ms |
| `043631` | `deepattnlayer` `14E95E6B` | 0 before, timed | exact | 5.084 ms |
| `043755` | `deepattnlayer` `14E95E6B` | 1,024 before, timed | exact | 7.226 ms |
| `044309` | `recurtwo` `03D415B6` | with the clock, timed | right: heads 0.270 %, tables 0.455 % off | 1.779 ms |

Exact: 11 calls of 11, `rc=0 done=1 wrong=0`. The timed fixtures of the feed-forward line and the attention layer compare zeros, so their rightness comes from the run with digests; the end's timed ones compare the lists.

**The front.** All 2,621,440 bytes of x were right, and then the process on the DSP died. The phone's log ([tokencall-crash-logcat.txt](tokencall-crash-logcat.txt)) has the address, `0x1D64` in the library: each hand works out the address of its last word in r1, gives up its vector unit by the system call `0x55`, and stores through r1, which that call does not keep. QEMU had no such call, so it showed nothing there. Repaired in `039C0F21` (board post 515).

**The transform on the matrix unit** is wrong on the phone although QEMU had it right. Digests 16 to 47 differ, 0 to 15 are right. Of the first four rows of x2 (in `check-20270102-044153.txt` as `x2_base64`, int32 in parts of 2^-20), held against the reference, what was added to x1 is off by 1.2, 207, 204 and 8.1 %. It was no faster with digests either, 3.487 ms against 3.441, and the form is given up (posts 514 and 524).

**The check host broke three runs**, `044427`, `044638` and `045118` (`layertwo` `05AFD718`): no result, the app stopped with signal 6. The phone's log has an `AccessViolationException` in the app and nothing from the DSP. The layer leaves the places of its second and third record in bytes 64 and 68 of the first, and when the call returns `PhoneWrapper.ps1` writes its clock over bytes 64 to 79; the host took a clock value for a place and read there. The same line also used `$from` as its loop's variable, which is where the answer begins. Renaming that alone did not help (`045118`); with the place checked too, the same library ran and was right. Both repairs are in this record's pull request. The library's own runs are in the next section.

## The repaired front, a whole recurrent layer, four layers in one call, and the highest clock, 04:49 to 05:21 on January 2 (board posts 495 to 521)

Finished libraries again, every SHA-256 as the posts name it, `PSC.ps1` `91546F4B`. 53 of 53 files restored after each run, thermal status 0, battery 33.1 to 33.4 C, nsp0 45 to 47 C before a run and 48 to 50 C after it.

- `tokencall` `039C0F21721F3ECD0BD725DA7E035FC0F658D3611187D17AF142CB99629A234D`
- `layertwo` `05AFD71859D62CE37C5C9DF98EAB78C597801798CC3BE24BFB9DFDDCADB2ED4B`, and with an engine for the tables `654AA511DF455D4FDC032E90BA522954B52D918DB5CFA4AF1CEA68078EAF0BBB` (PSC `9776e16`, PowerML `be7733d`)
- `recurtwo` `001C4893323B3BC4DE29556EADF36BE508C9F3F5593BD8D7C84AB47EE071B986` (the same)
- `layers` `6C94A8E278BE3F3C3D6746D42C32BDDE739186F06A7C19DBF0E83BFDDDFD2881`
- `deeplinetwo` at the highest clock `317604C6141A3A0FC3CF30401E70936E3BCB0B82C217F94D35F1AE64EF48AC87`, `deepattnlayer` at the highest clock `C4AE05CE9ADAEAEFD417E9A17750B074FFA0D81A39FC9366E03452387B7D954D`
- `slicesfour` `78B54A4C4BC1659E2191ECFBE66BA16DBA7B1F20AE7C99C4D78B4089676FB926` (PSC `1d86abd`, PowerML `4321321`)
- `endcall` with pauses of 255 and its tiles made otherwise `A1161A5F1FCDF8A763295FC089ED7854B92BD50C3216E7719C52ECC2407E19B3` (PSC `dff9df9`, PowerML `fdc1455`)

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `044912` | `tokencall` `039C0F21` | 128 tokens, digests | exact | 0.237 ms |
| `045347` | `layertwo` `05AFD718` | layer 0, timed | right: x2 0.381 % off | 6.326 ms |
| `045618` | `layers` `6C94A8E2` | layers 0 to 3, timed | right: x 0.388 % off | 22.661 ms |
| `045829` | `recurtwo` `001C4893` | timed | right: heads 0.270 %, tables 0.455 % off | 1.687 ms |
| `045940` | `layertwo` `654AA511` | layer 0, timed | right: x2 0.381 % off | 5.930 ms |
| `050102` | `layertwo` `05AFD718` | timed, beside it | right: x2 0.381 % off | 6.334 ms |
| `050230` | `deeplinetwo` `317604C6` | highest clock, digests | exact | 3.294 ms |
| `050347` | `deeplinetwo` `317604C6` | highest clock, timed | exact | 3.149 ms |
| `050456` | `deeplinetwo` `F026EEAD` | timed, beside it | exact | 3.294 ms |
| `050609` | `deepattnlayer` `C4AE05CE` | highest clock, 0 before, digests | exact | 5.220 ms |
| `050727` | `deepattnlayer` `C4AE05CE` | highest clock, 1,024 before, digests | exact | 7.234 ms |
| `050846` | `deepattnlayer` `C4AE05CE` | highest clock, 0 before, timed | exact | 4.938 ms |
| `051004` | `deepattnlayer` `14E95E6B` | 0 before, timed, beside it | exact | 5.151 ms |
| `051118` | `deepattnlayer` `C4AE05CE` | highest clock, 1,024 before, timed | exact | 6.976 ms |
| `051237` | `deepattnlayer` `14E95E6B` | 1,024 before, timed, beside it | exact | 7.315 ms |
| `051355` | `slicesfour` `78B54A4C` | digests | exact | 6.996 ms |
| `051507` | `slicesfour` `78B54A4C` | timed | exact | 5.359 ms |
| `051621` | `slicesfour` `78B54A4C` | 6 tiles ahead, timed | exact | 5.283 ms |
| `051735` | `endcall` `A1161A5F` | 4 rows, digests | exact | 19.409 ms |
| `051920` | `endcall` `A1161A5F` | 4 rows, timed | exact | 19.381 ms |
| `052103` | `endcall` `52CE3D2E` | 4 rows, timed, beside it | exact | 16.907 ms |

Exact: 11 calls of 11, `rc=0 done=1 wrong=0`. Right: `rc=0 done=1`, the same `wrong=` in all 11 calls, and no further from the double-precision reference than asked (1 % for the recurrence, 3 % for x2 or x behind a layer). These cases have no run with digests, because the reference isn't the phone's arithmetic.

**Four layers of the model in one call** (three recurrent, one with attention) take 22.66 ms for 128 tokens with no text in front, and x behind them is 0.388 % off. `emptied=` in that file is the wrapper's clock and not the library's number.

**An engine for the tables** takes a recurrent layer from 6.334 to 5.930 ms.

**The highest clock** makes the feed-forward line 4.4 %, the attention layer 4.1 % and with 1,024 tokens in front 4.6 % faster. Each run is 11 calls, so what it does to the temperature in a long prompt is not known.

**The new end is slower**, 19.381 against 16.907 ms, though it is right. The fifth word of the ticks falls by 63,000 and the second rises by 111,000.

**The check host's stage lines.** In `045940` and `050102` the lines `from 5095424` and `from 7819264` were read at places that the run script gave the host, because the wrapper's clock overwrites the layer's own two words. In `045347` the host still took those words for places; its `from 218` line means nothing.

## Early x, tiles ahead, the gate in halves and one crew of threads, 05:29 to 05:55 on January 2 (board posts 532 to 546)

Finished libraries, every SHA-256 as the posts name it, `PSC.ps1` `91546F4B`. 53 of 53 files restored after each run, thermal status 0, battery 32.0 to 32.8 C.

| Raw file `check-20270102-` | Library | Case | Result | Time |
|---|---|---|---|---|
| `052940` | `recurtwo` `E1AB881A` | early x | right: heads 0.270 %, tables 0.455 % off | 1.644 ms |
| `053057` | `recurtwo` `001C4893` | beside it | right: heads 0.270 %, tables 0.455 % off | 1.673 ms |
| `053210` | `layertwo` `9FB48561` | early x | right: x2 0.381 % off | 5.862 ms |
| `053339` | `layertwo` `654AA511` | beside it | right: x2 0.381 % off | 5.943 ms |
| `053505` | `layertwo` `9FB48561` | 6 tiles ahead | right: x2 0.381 % off | 5.791 ms |
| `053639` | `layertwo` `9FB48561` | 4 tiles ahead | right: x2 0.381 % off | 5.852 ms |
| `053810` | `layertwo` `9FB48561` | 8 tiles ahead | right: x2 0.381 % off | 5.844 ms |
| `054031` | `layers` `AEEC9C86` | layers 0 to 3 | right: x 0.388 % off | 22.279 ms |
| `054314` | `layers` `6C94A8E2` | beside it | right: x 0.388 % off | 22.591 ms |
| `054550` | `recurtwo` `90FA0CF4` | gate in halves | right: heads 0.271 %, tables 0.455 % off | 1.625 ms |
| `054709` | `recurtwo` `E1AB881A` | beside it | right: heads 0.270 %, tables 0.455 % off | 1.633 ms |
| `054824` | `layertwo` `051BE99E` | gate in halves | right: x2 0.378 % off | 5.824 ms |
| `055001` | `layertwo` `9FB48561` | beside it | right: x2 0.381 % off | 5.851 ms |
| `055153` | `layers` `832221B2` | layers 0 to 3 | right: x 0.388 % off | 22.116 ms |
| `055420` | `layers` `FF92DFAF` | the same with one crew of threads | right: x 0.388 % off | 21.759 ms |

Right: 11 calls, `rc=0 done=1`, the same `wrong=` in all calls. One crew of threads for the whole call takes four layers from 22.116 to 21.759 ms.

**The whole model has not run yet.** The first try (8 layers, 06:06, board post 554) ended before anything reached the phone, because another program held the USB connection.
