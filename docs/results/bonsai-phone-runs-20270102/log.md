# Bonsai feed line phone runs, 2027-01-01

PowerML bc6c93cfe5d66dad38fdc48e93f166bc79388acc, PSC 0e1c7b75b7b093e8b711faeda0699e0120495b71 (both clean at start). PSC.ps1 SHA-256 2F9CE20F939F52FB21832AF5FF7C3C08B08E1F1E92067DD3AE0FDD2285E7BB28.
Temporary print-only line added to experiments/ring-stream/RingStream.Check.Host.ps1 (prints record words 1024..1060 and each hand's 1296/1300 + 128h; as the earlier phone session did). To be restored with git checkout after the runs.

## Fixtures (layer 3, -Line), made 21:03
layer3-1-line, layer3-2-line, layer3-1-line-timed, layer3-2-line-timed, layer3-2-line-ahead6-timed, layer3-2-line-ahead8-timed

## Library builds (Invoke-RingStream.ps1 -Check build/bonsai-feed/<folder> -BuildOnly): both MATCH
lineone E0C823C5DD23E59FE9DFB1B3FB91276F1D0D692191DE0FA1D61F9CDF3BB18AD2
linetwo 87073747EAEBC0BA90DAFBDBC4468A81A61F6F7459E8FD9243D1017015979F01

## Phone state (read-only), about 21:08
CPH2451; AC powered, level 100, battery 30.4 C, thermal status 0; current readings skin 39.7 / nsp0 56.8 / battery 36.2 in one thermalservice section, skin 33.3 / nsp0 36.7 in the other (cached vs current, not told apart here); cpu0 2016000, cpu3 729600, cpu7 864000 kHz.
Screen: mWakefulness=Dozing, last sleep reason power_button, about 30 min before 21:11. The runner requires Awake, so it refuses. Not woken by me.

## Checks for the screen
21:11:09, 21:12:09, 21:13:10: Dozing (later checks below)

## Runner calls
21:17:42 command: ./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-line (with the task's -NativeArtifact, -NativeSha256, -RegistryRoot, -Psc, -Adb)
refused: The phone may be in use or asleep: awake False, idle 2174 s.

## Preparation timings (from file and task-output times; steps not timed separately are given as intervals)
- Six fixtures, one command: 20:56:24 to 21:03:28 (7 min 4 s).
  - AttentionCallPlain DLL written 20:57:06 (42 s after start); AttentionPlain DLL and BonsaiPlain DLL were already built and reused.
  - First fixture (layer3-1-line) done 21:03:08: 6 min 2 s after that DLL. It covers loading PSC's kernels (including BuildFaculty) and making the layer record; not separable.
  - Then layer3-2-line +4 s, 1-line-timed +5 s, 2-line-timed +5 s, ahead6 +3 s, ahead8 +3 s.
- Two library builds (-BuildOnly, one command): 21:03:38 to 21:10:36 (6 min 58 s). linetwo .so written 21:10:34. The split between the two is not recorded (lineone .so was rewritten by the later runner call).
- The runner rebuilds the library on each call; the refused call at about 21:17 wrote lineone again at 21:17:41.
screen check 21:18:14 mWakefulness=Dozing
screen check 21:19:26 mWakefulness=Dozing
screen check 21:20:36 mWakefulness=Dozing

## Stop
21:21. Phone still Dozing (put to sleep with the power button about 20:41); no test ran on the phone, nothing was staged or changed on it. Needed: the screen woken (awake) and then left idle 120 s.
The print-only edit to RingStream.Check.Host.ps1 was undone (git checkout); checkout clean. Reapply it before timed runs (without it the ticks and hands words are not printed):
after the wrong_words block, before the "a kernel that reports its phases" comment, for lineone/linetwo print 10 uint32 at output byte 1024 and, per hand h of 4, two uint32 at 1296 + 128h.
Fixtures and libraries are ready. Order: layer3-1-line, layer3-2-line, then layer3-2-line-timed, -ahead6-timed, -ahead8-timed, layer3-1-line-timed.

## Probes deep / halfproduct / vectorfloat, 2027-01-01 21:22-21:47
PowerML 1f1149603ad611bd8a06e4a1087ffc1429d12ea4, PSC ff481fc5275e98bb1e59bc7812502199a722ea39 (tip of feat/hexagon-taps-20270102; the named a41ff567 is not on GitHub or in any local checkout), PSC.ps1 SHA-256 289A113E7F3E7864A682F4EB835F6060DD153114A310433E040A4955259132E2. Both checkouts left detached there, clean.
Libraries (all MATCH): deep B5E0C8E87AA37693D63A99AB2540167D51D5F8621F35B5C7ED25EA02D443668A; halfproduct 576A8ACED0CDD894A6DCD8C384C5F295CC7B4B747809FCEA5F493105D347EBC7; vectorfloat C41F0709BF7B7969746F46BC7B2640A611C62742BDAD0AE2D5A736D28A6915AE. Each re-hashed before and after its run.
Timings: fixtures 21:22:39-21:25:02 (deep-today 67 s, other deep forms 5-6 s, halfproduct 20 s and 34 s, vectorfloat 3 s); first library build (deep) 408 s, the other two 1 s each in the same process; each phone run about 60 s.
Command: ./experiments/ring-stream/Invoke-RingStream.ps1 -Check build/ring-stream/<case> -Adb <adb client> -Psc <PSC>\PSC.ps1 -NativeArtifact <adb native library> -RegistryRoot 'HKLM:/SYSTEM/CurrentControlSet/Control/DeviceClasses'
. Every call, its phone state (AC powered, level 100, battery, clocks, nsp0) and all result lines: probes-20270101-runs.txt beside this file.

### Result files (build/ring-stream/check-20270101-<time>.txt; phone-backup-20270101-<time> has the same time)
213351 deep-today
213443 NO RESULT FILE: deep-single, first try. The runner made its backup, then refused at the check before the run (awake, idle 2 s: the phone was touched). Nothing was staged or run. Its own closing comparison: 53 files before, 53 after, changed or missing 0, new 0. So the files were proven restored.
213831 deep-single (second process; one earlier try refused before any backup, idle 50 s)
213928 deep-cm
214033 halfproduct-4
214134 halfproduct-64
214238 vectorfloat (step lines for call 0 only)
214408 deep-sm
214554 vectorfloat again, step lines for calls 0 and 1 (temporary print condition "$pass -le 1" in RingStream.Check.Host.ps1, undone with git checkout)
Every run that ran: StartupRestored=True, BackupRemoved=True, 53 files before and after, 0 changed, 0 new.

### Results (medians of 11 calls)
deep-today 2.388 ms (1.49 us a bite), single 1.804 ms (1.13), cm 1.804 ms (1.13): rc=0 done=1 wrong=0. sm 3.326 ms, wrong=84820 of 98304 on every call: the guessed word is not right.
halfproduct-4 call 1.891 ms, wrong=2219; halfproduct-64 call 1.849 ms, wrong=2586; set lines in 214033 and 214134.
vectorfloat call about 1.155 ms, loops_ticks about 5480 5480 5487 5479. Call 0 wrong=137767 (137800 on the rerun), calls 1-10 wrong=72696. Use the call 1 step lines (214554): steps 7-10 match the guess exactly; in steps 0-6 the samples shown are all 0 where a value was expected.
Host script bug: after the vectorfloat step lines, $one stays typed [int], so "foreach ($one in $mapped)" at line 82 throws; no "finished=check", and the two buffers are not unmapped or freed by the script (the app process ends). All 11 calls had completed.

## Line builds 244 / 265 / 293, 2027-01-01 21:50-22:29 (all commands: run.ps1 = Invoke-RingStream.ps1 -Check build/bonsai-feed/<case> with the task's -Adb/-Psc/-Native*/-RegistryRoot)
Every run: StartupRestored=True, BackupRemoved=True, 53/53 files unchanged. AC power, level 100, battery 32.8-33.0 C, thermal 0, nsp0 40-46 C, clocks in scratch logs (cpu0 0.56-1.9, cpu3 0.6-2.5, cpu7 0.86 GHz).
PSC 0e1c7b75 and ae659304 have PSC.ps1 2F9CE20F...; bde0a8ec D64D7A52... . Faculties: Use-BuiltFaculties.ps1 of 14091f0e.
Temporary print line in RingStream.Check.Host.ps1 (244, first 265/293 runs; plus a diag/digest line for 265, 293), undone with git checkout.
244 (bc6c93cf), lineone E0C823C5.., linetwo 87073747.. ; ms median of 11, us/bite = ms/1.632:
  1-line exact 2.96 (1.81); 2-line exact 4.578 (2.81); 1-line-timed 2.873 (1.76); 2-line-timed 4.383 (2.69); ahead6 4.354 (2.67); ahead8 4.389 (2.69). Result files check-20270101-215051, 215252, 220146, 215421, 215547, 215705.
  21:59:50 first 1-line-timed call: "No connected Android ADB USB interfaces detected" during the PC backup (17 of 31 files), nothing staged; phone answered seconds later, no reboot; user-idle had reset at about that time.
265 (c9aa8b30), lineone 262575FA.., linetwo AB72FC88..: NOT exact; 64 rows done=2 quit=99 why=4 multiplied=cleared=392 (220508, 220853, 222721); 128 rows rc=0x8000040D after one call (220735, 222534). No timed cases.
293 (132c1b6d), lineone B1D185AD.., linetwo 9C4CF50C..: same two failures (221956, 222201). No timed cases.
Fixtures kept apart: build/bonsai-feed/layer3-*-244 and -265; the unsuffixed -line folders are 293's.
Forensics (forensics-265.txt): adb root 22:23-22:25 (PC internet on Wi-Fi), reading only, then unroot (uid 2000 confirmed). 128 rows: CDSP user-PD exception TLBMISS RW, Bad VA 0, in the call thread, matrix routine, first bias-mxmem2 [r7] of the second 64-row group; r7=r14, which IfMoreThan overwrites with its constant (Imm 14).
22:26:1x: one large logcat pull failed with "A device attached to the system is not functioning"; the phone answered at once.
Checkouts left detached as found: PowerML 1f1149603, PSC ff481fc, clean.

- 22:44:57 BuildOnly (A-244-lineone-build), PowerML bc6c93cfe5, PSC 0e1c7b75b7, -Check build/bonsai-feed/layer3-1-line-244, 3 s: build\ring-stream\lineonelib\libbg_lineone_skel.so E0C823C5DD23E59FE9DFB1B3FB91276F1D0D692191DE0FA1D61F9CDF3BB18AD2; build\ring-stream\library\libkokoro_generator_tail_skel.so 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02
- 22:45:21 A-244-64rows-exact; PowerML bc6c93cfe5, PSC 0e1c7b75b7; command: Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-line-244 (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=31.5 C, thermal=0, battery=31.5 nsp0=39.8 skin=35.772, cpu0/3/7 kHz=787200/844800/864000
  after: Awake, AC=true, level=100, batt=31.5 C, thermal=0, battery=31.5 nsp0=46.5 skin=36.226, cpu0/3/7 kHz=1017600/614400/864000
  result file: check-20270101-224531.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 Bytes=8424 Steps=828 PscCommit=0e1c7b75b7b093e8b711faeda0699e0120495b71 PscSHA256=2F9CE20F939F52FB21832AF5FF7C3C08B08E1F1E92067DD3AE0FDD2285E7BB28 Imports=HAP_power_set,compute_resource_attr_init,compute_resource_attr_set_vtcm_param_v2,compute_resource_attr_set_hmx_param,compute_resource_acquire,compute_resource_attr_get_vtcm_ptr_v2,qurt_hvx_lock,compute_resource_hmx_lock,compute_resource_hmx_unlock,qurt_hvx_unlock,compute_resource_release lineone Library SHA256=E0C823C5DD23E59FE9DFB1B3FB91276F1D0D692191DE0FA1D61F9CDF3BB18AD2 Bytes=37108 Steps=7956 GivenBytes=69988352 and more VtcmUsed=5103616 ThreadDeltas=1480,1304,1128,952,580 PscSHA256=2F9CE20F939F52FB21832AF5FF7C3C08B08E1F1E92067DD3AE0FDD2285E7BB28
  calls=11 rc=0 done=1 wrong=0 of=1536 median=2.951 ms (min 2.927, max 2.964)
  A: StartupRestored=True BackupRemoved=True (runner file); ticks lines in the result file. Before B: unsuffixed -line fixture folders (build 293's) renamed with -293, nothing deleted.

- 22:53:09 BuildOnly (B-lineone-build), PowerML 15125c4e96, PSC 53fe33d473, -Check build/bonsai-feed/layer3-1-line, 4 s: build\ring-stream\lineonelib\libbg_lineone_skel.so BDF4E089E92D6D4D7B076BAF2B858E61E6B82D3A94C4CCC26B50A34A8CC05C8B; build\ring-stream\library\libkokoro_generator_tail_skel.so 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02
- 22:53:20 B-lineone-exact; PowerML 15125c4e96, PSC 53fe33d473; command: Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-line (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=31.7 C, thermal=0, battery=31.7 nsp0=39.0 skin=35.998, cpu0/3/7 kHz=672000/729600/864000
  after: Awake, AC=true, level=100, batt=31.7 C, thermal=0, battery=31.7 nsp0=45.3 skin=36.511, cpu0/3/7 kHz=2016000/940800/864000
  result file: check-20270101-225329.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 lineone Library SHA256=BDF4E089E92D6D4D7B076BAF2B858E61E6B82D3A94C4CCC26B50A34A8CC05C8B StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=2 wrong=1536 of=1536 median=4596.362 ms (min 4561.569, max 4604.854)
    ticks 664 3085 0 0 0 334 0 176491036 646 3 0 0 hands 6424,2789,0 6510,2490,0 6775,2262,0 6734,2536,0
    ticks 670 3434 0 0 0 425 0 176711861 670 3 0 0 hands 6571,2587,0 6473,2662,0 6910,2336,0 6788,2617,0
    ticks 666 3415 0 0 0 468 0 175814301 691 3 0 0 hands 6531,2772,0 6199,3204,0 7051,2212,0 6834,2360,0
    ticks 655 3491 0 0 0 413 0 175999493 668 3 0 0 hands 6169,3149,0 6726,2473,0 6725,2515,0 6905,2577,0
    ticks 1044 3424 0 0 0 417 0 176684425 648 3 0 0 hands 6611,2715,0 6697,2563,0 6621,2610,0 6630,2680,0
    ticks 1120 3395 0 0 0 445 0 176480919 666 4 0 0 hands 6984,2490,0 6430,2830,0 6244,2859,0 7147,2435,0
    ticks 807 3674 0 0 0 467 0 175144942 658 2 0 0 hands 6711,2663,0 6420,2823,0 6803,2723,0 6956,2399,0
    ticks 774 3449 0 0 0 372 0 176498125 650 3 0 0 hands 7036,2451,0 6313,2841,0 6790,2595,0 6607,2564,0
    ticks 628 3461 0 0 0 407 0 175551306 656 2 0 0 hands 6835,2224,0 6391,2834,0 6870,2605,0 6307,2898,0
    ticks 917 3449 0 0 0 423 0 176807403 660 3 0 0 hands 6636,2658,0 6485,2892,0 7331,2097,0 6402,2920,0
    ticks 1240 3452 0 0 0 480 0 176454473 664 2 0 0 hands 6371,2825,0 7398,2103,0 6500,2954,0 6227,2749,0
    finished=check
- 22:55:30 B-lineone-exact-diag; PowerML 15125c4e96, PSC 53fe33d473; command: Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-line (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=31.7 C, thermal=0, battery=31.7 nsp0=40.2 skin=36.717, cpu0/3/7 kHz=1017600/614400/864000
  after: Awake, AC=true, level=100, batt=31.8 C, thermal=0, battery=31.8 nsp0=44.6 skin=36.805, cpu0/3/7 kHz=1900800/614400/864000
  result file: check-20270101-225539.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 lineone Library SHA256=BDF4E089E92D6D4D7B076BAF2B858E61E6B82D3A94C4CCC26B50A34A8CC05C8B StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=2 wrong=1536 of=1536 median=4577.049 ms (min 4572.618, max 4602.803)
    ticks 676 3194 0 0 0 334 0 175655649 691 3 0 0 hands 7106,1963,0 6489,2560,0 6397,2727,0 6229,2745,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 641 3295 0 0 0 430 0 176729803 637 2 0 0 hands 6352,2840,0 6262,2980,0 7011,2451,0 7013,2206,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 667 3520 0 0 0 400 0 176159157 656 3 0 0 hands 6492,2735,0 6640,2714,0 6857,2649,0 6759,2740,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 665 3475 0 0 0 392 0 176040838 644 2 0 0 hands 6727,2710,0 6457,2727,0 6854,2621,0 6833,2543,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 739 3700 0 0 0 459 0 175681900 698 3 0 0 hands 6417,2792,0 6866,2657,0 6711,2708,0 6509,2706,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 943 3518 0 0 0 411 0 175794131 695 4 0 0 hands 6472,2864,0 7147,2414,0 6509,2999,0 6770,2612,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 1096 3485 0 0 0 439 0 175700792 651 3 0 0 hands 6515,2884,0 6939,2315,0 6734,2704,0 6592,2714,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 673 3445 0 0 0 409 0 175570093 656 3 0 0 hands 6210,3011,0 6553,2800,0 6811,2585,0 7158,2362,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 633 3553 0 0 0 427 0 175732080 657 3 0 0 hands 6075,3102,0 6716,2559,0 7061,2595,0 6941,2460,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 670 3414 0 0 0 439 0 176398798 645 3 0 0 hands 6896,2491,0 6282,2945,0 6462,2780,0 6900,2510,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    ticks 638 3516 0 0 0 415 0 175740198 632 3 0 0 hands 6926,2563,0 6745,2512,0 6936,2584,0 6238,3027,0
    diag quit=99 layer=3 started=1 tail=540019136 head=0 finish=0 ahead=4 wants=1 askat=560254976 ends=-14954496 stood=0 why=4 multiplied=392 given=1 cleared=392 fed=1
    finished=check

  B result: NOT exact, call doesn't finish (quit=99 why=4 multiplied=cleared=392, as 265/293). A-D stopped here: no timed B, no C, no D. Temporary diag lines in the check host, undone below.
- 23:05:07 B-lineone-exact-logrun; PowerML 15125c4e96, PSC 53fe33d473; command: Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-line (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=31.9 C, thermal=0, battery=31.9 nsp0=39.8 skin=36.375, cpu0/3/7 kHz=1344000/2457600/864000
  after: Awake, AC=true, level=100, batt=31.9 C, thermal=0, battery=31.9 nsp0=44.9 skin=37.436, cpu0/3/7 kHz=1785600/1056000/864000
  result file: check-20270101-230518.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 lineone Library SHA256=BDF4E089E92D6D4D7B076BAF2B858E61E6B82D3A94C4CCC26B50A34A8CC05C8B StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=2 wrong=1536 of=1536 median=4588.363 ms (min 4553.240, max 4604.603)
    ticks 694 3200 0 0 0 393 0 175671897 701 3 0 0 hands 6721,2538,0 6343,2722,0 7145,2122,0 6275,2620,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 644 3400 0 0 0 432 0 176364455 624 3 0 0 hands 7060,2317,0 6562,2680,0 6343,2786,0 6889,2502,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 685 3568 0 0 0 429 0 174825689 663 2 0 0 hands 7033,2358,0 6525,2864,0 6836,2659,0 6516,2815,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 689 3598 0 0 0 435 0 176174301 638 3 0 0 hands 6840,2530,0 6583,2742,0 6081,3077,0 7055,2318,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 1244 3643 0 0 0 473 0 176796849 659 3 0 0 hands 7212,2227,0 6029,3155,0 7099,2206,0 6320,2968,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 833 3625 0 0 0 417 0 176162200 654 3 0 0 hands 6876,2437,0 6917,2419,0 6713,2635,0 6031,3167,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 770 3574 0 0 0 436 0 176680444 666 4 0 0 hands 6276,2926,0 7011,2413,0 6740,2677,0 6573,2764,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 674 3623 0 0 0 438 0 175991762 653 3 0 0 hands 6367,2860,0 6981,2284,0 6587,2729,0 6833,2716,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 939 3481 0 0 0 395 0 176763221 657 2 0 0 hands 6544,2757,0 6657,2709,0 7071,2327,0 6363,2930,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 669 3420 0 0 0 446 0 176767117 647 4 0 0 hands 6694,2484,0 6414,2787,0 6885,2587,0 6671,2796,0
    diag quit=99 why=4 multiplied=392 cleared=392
    ticks 1079 3446 0 0 0 504 0 175110674 670 4 0 0 hands 6279,3119,0 6557,2631,0 7405,2035,0 6437,2916,0
    diag quit=99 why=4 multiplied=392 cleared=392
    finished=check
  B rerun for logs (coordinator, board 320): 23:05:07, same result (quit=99 why=4 multiplied=cleared=392). adb root for reading only 23:06:5x-23:07:1x (PC internet on Wi-Fi), logcat -b all and dmesg, then unroot, uid 2000 confirmed. In both: no smmu / arm-smmu / context fault / iova / page fault / TLB / bad VA / remoteproc / subsystem restart lines, and no kernel adsprpc/cdsp lines in the call window. App side: library opened 23:05:57.930, closed 23:06:48.742 (the 11 calls); only a thread-exit 0x8000040d at the close. Excerpt: b-lineone-392-logcat-excerpt.txt. Full dumps deleted.

- 23:08:53 BuildOnly (E-tablesone-build), PowerML 4fd59e8f2e, PSC eafdd33122, -Check build/bonsai-recur-tables/layer0-1, 9 s: build\ring-stream\tablesonelib\libbg_tablesone_skel.so 1C633C1FC8EE97B92C3C7BB424656317194836641A9271F5683E47649AF4612E; build\ring-stream\library\libkokoro_generator_tail_skel.so 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02

- 23:08:59 BuildOnly (E-tablestwo-build), PowerML 4fd59e8f2e, PSC eafdd33122, -Check build/bonsai-recur-tables/layer0-2, 5 s: build\ring-stream\tablesonelib\libbg_tablesone_skel.so 1C633C1FC8EE97B92C3C7BB424656317194836641A9271F5683E47649AF4612E; build\ring-stream\tablestwolib\libbg_tablestwo_skel.so B6BA369A527A32B0E0F32ADE8A88141B36FDDEC2F3CA2DFAA731E771BAFB6E84; build\ring-stream\library\libkokoro_generator_tail_skel.so 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02
- 23:09:07 E-tablesone-exact; PowerML 4fd59e8f2e, PSC eafdd33122; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer0-1 (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=32.2 C, thermal=0, battery=32.2 nsp0=42.2 skin=38.015, cpu0/3/7 kHz=1344000/614400/864000
  after: Awake, AC=true, level=100, batt=32.4 C, thermal=0, battery=32.4 nsp0=45.7 skin=38.313, cpu0/3/7 kHz=1344000/614400/864000
  result file: check-20270101-230923.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 tablesone Library SHA256=1C633C1FC8EE97B92C3C7BB424656317194836641A9271F5683E47649AF4612E StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=1 wrong=0 of=2560 median=1.101 ms (min 1.095, max 1.109)
    ticks 664 7612 0 0 0 1452 0 10650 670 3 0 0 hands 7125,5178,3065 8375,5494,1555 7328,4536,3922 7711,4540,4109
    ticks 681 7977 0 0 0 1470 0 10512 675 3 0 0 hands 7580,5620,3422 7027,4843,3797 8760,4895,2284 7479,4868,3158
    ticks 677 7875 0 0 0 1425 0 10653 605 2 0 0 hands 9968,5162,717 7136,5413,3059 6065,4980,4562 7767,4655,4388
    ticks 660 8179 0 0 0 1451 0 10372 598 4 0 0 hands 7066,5341,3162 8468,5134,2307 7761,4817,3172 7581,5038,4099
    ticks 673 7759 0 0 0 1439 0 10587 593 2 0 0 hands 7778,6105,1511 7822,3920,4978 6784,4839,3988 8113,5207,2327
    ticks 657 8166 0 0 0 1471 0 10282 605 2 0 0 hands 6669,4900,4993 8953,5113,1579 7626,5574,2394 7477,4676,3762
    ticks 668 7964 0 0 0 1459 0 10374 594 3 0 0 hands 7168,4495,5019 6788,5147,3871 8196,4991,2383 8447,5289,1607
    ticks 665 7955 0 0 0 1436 0 10523 588 3 0 0 hands 8353,5600,1594 8594,4813,2318 8517,4776,2381 5322,5023,6371
    ticks 654 7792 0 0 0 1457 0 10571 589 2 0 0 hands 5547,4227,6120 8507,5316,1527 8966,5804,1841 7649,4654,3295
    ticks 670 7949 0 0 0 1463 0 10493 584 4 0 0 hands 7307,4908,3270 9707,5087,798 6916,5145,3889 6821,4958,4883
    ticks 659 7980 0 0 0 1444 0 10456 587 2 0 0 hands 8194,5657,1623 7105,4846,3768 7243,5232,4226 7962,4487,3186
    finished=check
- 23:10:12 E-tablestwo-exact; PowerML 4fd59e8f2e, PSC eafdd33122; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer0-2 (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=32.4 C, thermal=0, battery=32.4 nsp0=45.3 skin=38.331, cpu0/3/7 kHz=1555200/2457600/864000
  after: Awake, AC=true, level=100, batt=32.6 C, thermal=0, battery=32.6 nsp0=45.7 skin=38.723, cpu0/3/7 kHz=1344000/940800/864000
  result file: check-20270101-231022.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 tablestwo Library SHA256=B6BA369A527A32B0E0F32ADE8A88141B36FDDEC2F3CA2DFAA731E771BAFB6E84 StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=1 wrong=0 of=2560 median=1.652 ms (min 1.647, max 1.656)
    ticks 1174 8776 0 0 0 2366 0 18768 678 3 0 0 hands 7739,8798,6516 7426,8812,8078 8684,7655,6705 9043,9943,4540
    ticks 1171 8851 0 0 0 2375 0 18770 677 3 0 0 hands 8751,9422,6625 6865,8034,8046 7551,6937,9501 9963,11039,1563
    ticks 1157 8944 0 0 0 2349 0 18569 659 3 0 0 hands 8132,9748,4855 8819,8474,6177 8045,8558,6391 7897,8510,8352
    ticks 1167 8889 0 0 0 2346 0 18755 636 3 0 0 hands 6436,8635,8147 10533,10519,3289 10317,9446,3248 6091,6817,10946
    ticks 1155 8784 0 0 0 2368 0 18752 639 3 0 0 hands 5279,6576,11422 8888,10373,3324 9211,8957,6607 9665,9318,4495
    ticks 1166 8814 0 0 0 2316 0 18738 631 3 0 0 hands 7467,8748,6783 7185,9372,6248 9104,7499,8229 9328,9537,4520
    ticks 1130 8760 0 0 0 2324 0 18832 634 4 0 0 hands 7933,9797,6653 10860,10345,1618 8064,8460,6575 6255,6829,10771
    ticks 1149 9095 0 0 0 2402 0 18555 625 3 0 0 hands 8126,7136,9648 7190,8360,7977 8881,9415,4789 8972,10657,3157
    ticks 1168 8813 0 0 0 2379 0 18760 648 4 0 0 hands 7726,10238,6453 8657,8812,6146 7499,7301,8365 9034,9184,4846
    ticks 1155 8860 0 0 0 2345 0 18755 634 3 0 0 hands 9643,9970,3126 6319,6882,11386 8742,9459,4875 8341,9235,6282
    ticks 1221 8794 0 0 0 2351 0 18871 650 7 0 0 hands 6920,9526,6333 7734,6719,9531 11044,10152,1813 7466,9127,8011
    finished=check
- 23:11:32 E-tablesone-timed; PowerML 4fd59e8f2e, PSC eafdd33122; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer0-1-timed (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=32.7 C, thermal=0, battery=32.7 nsp0=41.8 skin=38.711, cpu0/3/7 kHz=1459200/614400/864000
  after: Awake, AC=true, level=100, batt=32.7 C, thermal=0, battery=32.7 nsp0=44.6 skin=38.201, cpu0/3/7 kHz=556800/614400/864000
  result file: check-20270101-231146.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 tablesone Library SHA256=1C633C1FC8EE97B92C3C7BB424656317194836641A9271F5683E47649AF4612E StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=1 wrong=0 of=2560 median=0.944 ms (min 0.928, max 0.958)
    ticks 663 5418 0 0 0 427 0 10680 654 4 0 0 hands 7907,5227,15 8074,4776,136 7962,5082,3 7988,4947,30
    ticks 676 5762 0 0 0 429 0 10648 731 4 0 0 hands 8439,4745,20 7684,5297,150 7826,5406,20 7971,5044,29
    ticks 659 5764 0 0 0 451 0 10556 674 3 0 0 hands 8507,4629,11 8013,4972,33 7527,5505,152 7998,5179,22
    ticks 654 5645 0 0 0 463 0 10742 655 3 0 0 hands 7582,5544,174 8008,4888,14 8382,4772,17 7935,5079,12
    ticks 681 5869 0 0 0 465 0 10598 682 4 0 0 hands 7866,5444,86 7479,5622,45 8557,4590,6 8168,5051,49
    ticks 675 5919 0 0 0 440 0 10718 667 7 0 0 hands 8367,5041,20 8145,5073,99 8115,5134,70 8135,5196,9
    ticks 649 5699 0 0 0 399 0 10658 633 3 0 0 hands 8169,4991,87 8012,5063,63 8113,4897,17 7692,5486,13
    ticks 664 5746 0 0 0 445 0 10660 655 4 0 0 hands 7877,5283,102 8335,4657,58 7742,5377,18 7967,5254,11
    ticks 672 5954 0 0 0 431 0 10447 658 7 0 0 hands 7102,5933,102 8571,4643,22 8476,4770,10 8027,5129,61
    ticks 654 5819 0 0 0 452 0 10635 634 3 0 0 hands 6902,6007,110 8314,4920,13 8171,4997,71 8702,4441,6
    ticks 651 5750 0 0 0 405 0 10613 635 7 0 0 hands 8172,5014,139 7610,5254,30 7915,5173,22 8093,5152,5
    finished=check
- 23:12:36 E-tablestwo-timed; PowerML 4fd59e8f2e, PSC eafdd33122; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/layer0-2-timed (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=32.7 C, thermal=0, battery=32.7 nsp0=43.8 skin=38.214, cpu0/3/7 kHz=556800/729600/864000
  after: Awake, AC=true, level=100, batt=32.8 C, thermal=0, battery=32.8 nsp0=44.6 skin=38.109, cpu0/3/7 kHz=1113600/614400/864000
  result file: check-20270101-231248.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 tablestwo Library SHA256=B6BA369A527A32B0E0F32ADE8A88141B36FDDEC2F3CA2DFAA731E771BAFB6E84 StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=1 wrong=0 of=2560 median=1.348 ms (min 1.339, max 1.350)
    ticks 1159 4760 0 0 0 392 0 18867 693 5 0 0 hands 9516,9002,148 8103,9896,9 9303,9207,24 9029,9129,16
    ticks 1162 4912 0 0 0 435 0 20078 650 3 0 0 hands 8817,9713,25 8636,9564,123 10312,8251,28 8088,10085,47
    ticks 1177 4753 0 0 0 434 0 19428 659 3 0 0 hands 8728,9558,21 8603,9522,14 8916,9625,149 9756,8779,18
    ticks 1171 4726 0 0 0 377 0 19239 635 3 0 0 hands 9345,9140,13 9274,9008,33 7733,10518,36 9678,8763,120
    ticks 1156 4739 0 0 0 413 0 19311 654 3 0 0 hands 8757,9485,25 10289,8231,21 8967,9494,32 8081,10079,123
    ticks 1144 4659 0 0 0 408 0 19179 630 3 0 0 hands 7079,10880,123 10980,7488,10 10300,8033,52 7636,10672,25
    ticks 1144 4729 0 0 0 440 0 19203 654 3 0 0 hands 8928,9416,105 9895,8666,21 8676,9872,11 8501,9594,50
    ticks 1199 4689 0 0 0 416 0 19260 627 2 0 0 hands 9298,9166,24 7836,10340,32 8599,9394,55 10256,8239,104
    ticks 1210 4700 0 0 0 431 0 20512 623 3 0 0 hands 8672,9408,36 8264,10026,9 9445,9075,151 9633,8853,10
    ticks 1208 4794 0 0 0 401 0 19164 636 3 0 0 hands 7444,10744,5 9576,8823,113 10510,7953,56 8373,9665,19
    ticks 1199 4743 0 0 0 429 0 19141 638 3 0 0 hands 9520,8922,23 7888,10149,125 9534,8890,66 8940,9356,10
    finished=check

- 23:23:57 BuildOnly (F-outone-build), PowerML 87d08ed4a2, PSC aafd0b565a, -Check build/bonsai-recur-tables/out-layer0-1, 3 s: build\ring-stream\outonelib\libbg_outone_skel.so 4E66432E73AECA2125A5D3C6568CFEDFBFA7930214EE6574563D436F050A4445; build\ring-stream\library\libkokoro_generator_tail_skel.so 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02

- 23:23:59 BuildOnly (F-outtwo-build), PowerML 87d08ed4a2, PSC aafd0b565a, -Check build/bonsai-recur-tables/out-layer0-2, 2 s: build\ring-stream\outonelib\libbg_outone_skel.so 4E66432E73AECA2125A5D3C6568CFEDFBFA7930214EE6574563D436F050A4445; build\ring-stream\outtwolib\libbg_outtwo_skel.so 70B694B6015B0DA60C66F2D1FF2F781B8E5775FDA3A395962AA942F5914EC7A7; build\ring-stream\library\libkokoro_generator_tail_skel.so 1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02
- 23:24:12 F-outone-exact refused: THROWN: The phone may be in use or asleep: awake True, idle 41 s.
- 23:25:17 F-outone-exact refused: THROWN: The phone may be in use or asleep: awake True, idle 105 s.
- 23:26:18 F-outone-exact; PowerML 87d08ed4a2, PSC aafd0b565a; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/out-layer0-1 (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=30.9 C, thermal=0, battery=30.9 nsp0=38.2 skin=35.483, cpu0/3/7 kHz=787200/614400/864000
  after: Awake, AC=true, level=100, batt=30.9 C, thermal=0, battery=30.9 nsp0=39.0 skin=35.453, cpu0/3/7 kHz=556800/2803200/864000
  result file: ; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 outone Library SHA256=4E66432E73AECA2125A5D3C6568CFEDFBFA7930214EE6574563D436F050A4445
    Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 Bytes=8424 Steps=828 PscCommit=87858ecf20652e28fbff84365738521347c4e9fe PscSHA256=BB0433AD02A0542E52EE997AAFE334FBF2079943C605598AFD578948DD5FD8AE Imports=HAP_power_set,compute_resource_attr_init,compute_resource_attr_set_vtcm_param_v2,compute_resource_attr_set_hmx_param,compute_resource_acquire,compute_resource_attr_get_vtcm_ptr_v2,qurt_hvx_lock,compute_resource_hmx_lock,compute_resource_hmx_unlock,qurt_hvx_unlock,compute_resource_release
    outone Library SHA256=4E66432E73AECA2125A5D3C6568CFEDFBFA7930214EE6574563D436F050A4445 Bytes=24820 Steps=5003 GivenBytes=8364032 and more VtcmUsed=4575232 ThreadDeltas=1528,1352,1176,1000,580 PscSHA256=BB0433AD02A0542E52EE997AAFE334FBF2079943C605598AFD578948DD5FD8AE
    THROWN: The app is running.
- 23:26:23 F-outtwo-exact; PowerML 87d08ed4a2, PSC aafd0b565a; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/out-layer0-2 (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=30.9 C, thermal=0, battery=30.9 nsp0=38.2 skin=35.506, cpu0/3/7 kHz=1113600/614400/864000
  after: Awake, AC=true, level=100, batt=30.8 C, thermal=0, battery=30.8 nsp0=39.0 skin=35.488, cpu0/3/7 kHz=2016000/614400/864000
  result file: ; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 outtwo Library SHA256=70B694B6015B0DA60C66F2D1FF2F781B8E5775FDA3A395962AA942F5914EC7A7
    Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 Bytes=8424 Steps=828 PscCommit=87858ecf20652e28fbff84365738521347c4e9fe PscSHA256=BB0433AD02A0542E52EE997AAFE334FBF2079943C605598AFD578948DD5FD8AE Imports=HAP_power_set,compute_resource_attr_init,compute_resource_attr_set_vtcm_param_v2,compute_resource_attr_set_hmx_param,compute_resource_acquire,compute_resource_attr_get_vtcm_ptr_v2,qurt_hvx_lock,compute_resource_hmx_lock,compute_resource_hmx_unlock,qurt_hvx_unlock,compute_resource_release
    outtwo Library SHA256=70B694B6015B0DA60C66F2D1FF2F781B8E5775FDA3A395962AA942F5914EC7A7 Bytes=24820 Steps=5143 GivenBytes=8364032 and more VtcmUsed=7958528 ThreadDeltas=1624,1448,1272,1096,580 PscSHA256=BB0433AD02A0542E52EE997AAFE334FBF2079943C605598AFD578948DD5FD8AE
    THROWN: The app is running.
- 00:28:25 332-lineone-exact; PowerML 2a3afc298b, PSC 82079ea40d; command: Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-line (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=28 C, thermal=0, battery=28.0 nsp0=35.5 skin=32.25, cpu0/3/7 kHz=2016000/1056000/864000
  after: Awake, AC=true, level=100, batt=28.1 C, thermal=0, battery=28.1 nsp0=41.4 skin=32.969, cpu0/3/7 kHz=1228800/729600/864000
  result file: check-20270102-002834.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 lineone Library SHA256=A36AEDE0DFE7C785DFA89D185EF815E15F4295428D5B0F395EDBEFD17CA8C88A StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=2 wrong=1536 of=1536 median=4594.321 ms (min 4566.863, max 4607.200)
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6796,2433,0 6549,2394,0 6820,2313,0 6385,2764,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6576,2710,0 5863,3293,0 7662,1572,0 6416,2677,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6513,2499,0 6085,3099,0 6999,2414,0 6780,2556,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6669,2523,0 6054,3137,0 7242,1938,0 6456,2840,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6566,2750,0 7168,2177,0 6299,2937,0 6687,2684,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6960,2365,0 6111,3065,0 6740,2713,0 6820,2522,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 7009,2209,0 6062,3326,0 6012,3287,0 7402,1718,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6333,2819,0 6975,2272,0 6591,2563,0 6596,2841,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6553,2732,0 6599,2554,0 6695,2461,0 6415,2860,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6483,2753,0 6980,2243,0 6590,2749,0 6479,2816,0
    ticks 392 192 200 385 17084416 0 -1342177280 540018816 16388096 4 0 0 hands 6981,2320,0 6281,2830,0 6883,2516,0 6378,2998,0
    finished=check
- 00:30:45 332-deeplineone-exact; PowerML 2a3afc298b, PSC 82079ea40d; command: Invoke-RingStream.ps1 -Check build/bonsai-feed/layer3-1-deep (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=28.2 C, thermal=0, battery=28.2 nsp0=36.3 skin=33.101, cpu0/3/7 kHz=1459200/614400/864000
  after: Awake, AC=true, level=100, batt=28.4 C, thermal=0, battery=28.4 nsp0=39.4 skin=33.572, cpu0/3/7 kHz=672000/729600/864000
  result file: check-20270102-003057.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 deeplineone Library SHA256=50C74BF691D5BEAA02DB0A50E7ECCCEBA8AE2E786E8CEF30E6A321C267F20AD4 StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=2 wrong=1536 of=1536 median=4593.151 ms (min 4564.075, max 4605.296)
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6695,2562,0 6492,2771,0 6422,2818,0 7496,1923,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6891,2493,0 6963,2541,0 6498,2876,0 7072,2344,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6849,2696,0 6236,3214,0 6883,2530,0 7513,2143,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6591,2899,0 7141,2572,0 6853,2698,0 6928,2547,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6605,2876,0 7163,2325,0 6521,2993,0 7514,2325,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6803,2613,0 7107,2411,0 6984,2617,0 6584,2968,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6893,2737,0 7584,1965,0 6777,2731,0 6388,3275,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 7447,2100,0 6642,2923,0 7357,2218,0 6153,3359,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 7144,2318,0 6708,2933,0 7413,2076,0 6262,3196,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 7112,2297,0 6279,3243,0 7196,2330,0 6701,2611,0
    ticks 392 192 200 385 17084416 0 -1342177280 609224832 16388096 4 0 0 hands 6976,2519,0 6022,3263,0 7481,2195,0 7024,2578,0
    finished=check
- 00:34:00 288-outone-exact; PowerML 87d08ed4a2, PSC aafd0b565a; command: Invoke-RingStream.ps1 -Check build/bonsai-recur-tables/out-layer0-1 (task's -Adb/-Psc/-Native*/-RegistryRoot)
  before: Awake, AC=true, level=100, batt=28.6 C, thermal=0, battery=28.6 nsp0=37.1 skin=33.295, cpu0/3/7 kHz=2016000/614400/864000
  after: Awake, AC=true, level=100, batt=28.8 C, thermal=0, battery=28.8 nsp0=43.0 skin=33.855, cpu0/3/7 kHz=902400/614400/864000
  result file: check-20270102-003410.txt; Library SHA256=1916BD55FDF1F879A2221FB2BE9B2E03E73ADA294B06D5E3DCDC65BF95205A02 outone Library SHA256=4E66432E73AECA2125A5D3C6568CFEDFBFA7930214EE6574563D436F050A4445 StartupRestored=True BackupRemoved=True
  calls=11 rc=0 done=2 wrong=1016 of=1024 median=4812.343 ms (min 4811.907, max 4812.430)
    ticks 1327 1337 0 0 0 283 0 184789696 627 3 0 0 hands 235,0,1754 347,0,1673 0,0,2123 34,0,1988
    ticks 1331 1332 0 0 0 448 0 184782124 612 3 0 0 hands 282,0,1709 0,0,2139 85,0,1885 193,0,1966
    ticks 1500 1387 0 0 0 439 0 184785981 642 3 0 0 hands 36,0,2079 282,0,1745 0,0,2149 310,0,1709
    ticks 1736 1277 0 0 0 427 0 184787582 647 3 0 0 hands 238,0,1774 224,0,2016 0,0,2150 323,0,1633
    ticks 1365 1365 0 0 0 377 0 184787873 638 3 0 0 hands 303,0,1685 0,0,2072 271,0,1752 33,0,2188
    ticks 1363 1340 0 0 0 432 0 184769606 644 3 0 0 hands 0,0,2049 35,0,2144 302,0,1737 289,0,1799
    ticks 1727 1325 0 0 0 423 0 184781724 632 3 0 0 hands 283,0,1791 35,0,2077 78,0,1838 207,0,1970
    ticks 1635 1336 0 0 0 455 0 184787286 638 3 0 0 hands 279,0,1802 0,0,2084 298,0,1732 35,0,2131
    ticks 1495 1336 0 0 0 427 0 184789448 654 3 0 0 hands 0,0,2055 290,0,1790 109,0,1875 228,0,1968
    ticks 1415 1342 0 0 0 437 0 184772479 618 3 0 0 hands 282,0,1793 35,0,2137 0,0,2059 332,0,1735
    ticks 1454 1393 0 0 0 427 0 184783602 632 3 0 0 hands 0,0,2135 35,0,2085 268,0,1748 309,0,1726
    finished=check

## Board 419: the four repaired lines again, with the ticks, 01:43 to 01:51 on January 2

The ticks lines of `check-20270102-010543` to `011224` were not kept: they are in no saved output of those runs. So the same four finished libraries (SHA-256 checked, as in README.md), fixtures and host ran again, with the print-only line in `RingStream.Check.Host.ps1`, taken out again afterwards. PowerML main `e8fa76740`, `Invoke-RingStream.ps1 -Library`, nothing built for the phone. Every run: 11 calls, `rc=0 done=1 wrong=0`, 53 of 53 files restored. Battery 29.3 to 30.1 C, thermal status 0, `nsp0` 37 to 48 C, phone idle for about 90 minutes.

Medians of 11 calls. Call in ms; everything after it in ticks of 19.2 MHz. "Before" is the same case at 01:05 to 01:12.

| File | Library | Case | Call, ms | Before, ms | 0 start | 1 tile not bytes yet | 2 no free place | 3 codes missing | 5 end | 7 unit at work | 8 before first | A hand: making tiles | A hand: finishing |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `014331` | `lineone` | with digests | 2.682 | 2.674 | 676 | 10974 | 1079 | 311 | 2531 | 34963 | 731 | 26502 | 14902 |
| `014436` | `lineone` | timed | 2.595 | 2.562 | 690 | 11276 | 1056 | 295 | 846 | 34926 | 707 | 26536 | 14890 |
| `014538` | `deeplineone` | with digests | 2.704 | 2.671 | 672 | 24661 | 1066 | 0 | 2400 | 22219 | 707 | 27515 | 14854 |
| `014638` | `deeplineone` | timed | 2.629 | 2.661 | 791 | 24604 | 1155 | 294 | 785 | 22304 | 697 | 27555 | 14850 |
| `014730` | `linetwo` | with digests | 4.110 | 4.137 | 1205 | 5041 | 6561 | 595 | 4463 | 60331 | 742 | 27327 | 30520 |
| `014823` | `linetwo` | timed, ahead 6 | 3.908 | 3.928 | 1192 | 3830 | 6959 | 597 | 1565 | 60192 | 747 | 27607 | 30801 |
| `014916` | `deeplinetwo` | with digests | 3.844 | 3.847 | 1165 | 13908 | 10923 | 611 | 4648 | 41623 | 735 | 30024 | 30300 |
| `015011` | `deeplinetwo` | timed, ahead 6 | 3.601 | 3.604 | 1152 | 9251 | 13892 | 592 | 1558 | 41824 | 737 | 29758 | 30384 |

The words, read from `Line.Program.ps1` of `2a3afc29`: 0 until the first data is in fast memory; 1 to 3 what the matrix unit's thread waited for before a job could begin (a weight tile not yet turned into bytes by the hands, no free place for sums, x's codes); 5 after the last tile; 7 everything between two timed waits, which is the unit's work and the steps around it; 8 before the first timed part; 9 after the last. Words 4 and 6 are not counted in this build, and 10 and 11 are not ticks of the line. Hands: ticks making tiles, ticks finishing answers, and a word this program leaves at 0; averages of the four hands in the table.

All ticks lines:

- check-20270102-014331.txt lineone, with digests: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 634 10523 1299 344 0 2347 0 34436 620 6 0 0 hands 26905,14483,0 26339,14927,0 26964,14412,0 25962,14969,0
    ticks 674 10934 863 311 0 2365 0 34532 708 6 0 0 hands 25988,15140,0 27161,14356,0 26850,14637,0 26184,14898,0
    ticks 676 11138 1016 327 0 2512 0 34770 739 5 0 0 hands 26808,14733,0 25341,16087,0 25934,15173,0 27647,13824,0
    ticks 679 10918 1330 317 0 2547 0 35132 749 6 0 0 hands 27098,14677,0 26632,14754,0 26998,14564,0 25374,15613,0
    ticks 694 11441 962 281 0 2589 0 34963 731 6 0 0 hands 26767,14551,0 27127,14428,0 25900,15671,0 26212,15227,0
    ticks 676 11614 899 297 0 2426 0 34640 706 5 0 0 hands 26227,15104,0 27158,14218,0 27332,14506,0 25744,15699,0
    ticks 682 11090 1208 280 0 2512 0 35151 742 5 0 0 hands 26457,15198,0 26130,15020,0 27587,14040,0 25824,15607,0
    ticks 666 10525 1226 332 0 2549 0 35274 756 6 0 0 hands 26588,14848,0 26912,14419,0 25361,15778,0 26910,14346,0
    ticks 701 10974 1079 288 0 2562 0 35187 720 6 0 0 hands 25871,15593,0 26031,15129,0 26383,15144,0 27836,13667,0
    ticks 681 10957 1203 357 0 2591 0 35072 730 9 0 0 hands 26273,14777,0 27438,14253,0 27272,14379,0 24703,16411,0
    ticks 676 11832 1016 0 0 2531 0 34799 734 6 0 0 hands 26059,15159,0 26399,15046,0 27768,13798,0 25431,15702,0
- check-20270102-014436.txt lineone, timed: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 680 11507 802 275 0 790 0 35131 662 6 0 0 hands 26763,14887,0 26196,15134,0 27410,13962,0 25757,15457,0
    ticks 667 11055 729 288 0 847 0 34503 664 5 0 0 hands 25435,15649,0 27587,13988,0 26799,14780,0 26783,14705,0
    ticks 690 11424 1055 301 0 781 0 34781 715 6 0 0 hands 26928,14480,0 25648,15320,0 25637,15607,0 27231,14453,0
    ticks 670 11138 1328 351 0 766 0 35270 714 3 0 0 hands 25604,15994,0 27226,14330,0 26953,14484,0 26727,14841,0
    ticks 1002 10868 1244 282 0 882 0 34926 722 5 0 0 hands 25359,16083,0 26074,15248,0 27491,13987,0 26885,14716,0
    ticks 861 11349 828 295 0 846 0 34950 755 3 0 0 hands 27099,14282,0 25275,15801,0 26205,15458,0 27826,13683,0
    ticks 816 11438 861 318 0 894 0 35042 745 3 0 0 hands 27438,14353,0 26856,14539,0 25049,16243,0 26799,14600,0
    ticks 1490 11276 1056 291 0 872 0 34780 660 3 0 0 hands 25216,15852,0 26857,14582,0 27587,13886,0 26350,15170,0
    ticks 759 11052 1282 300 0 855 0 34628 699 3 0 0 hands 27857,13877,0 25954,15122,0 27484,13966,0 24921,16581,0
    ticks 682 11052 1250 309 0 791 0 34926 707 3 0 0 hands 27075,14449,0 25614,16003,0 26712,14799,0 26656,14331,0
    ticks 672 11545 1263 0 0 830 0 34664 691 6 0 0 hands 25649,15487,0 26110,15084,0 27094,14449,0 27296,14542,0
- check-20270102-014538.txt deeplineone, with digests: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 687 24204 702 295 0 2303 0 22199 627 6 0 0 hands 28317,14172,0 26646,15057,0 27503,15075,0 27114,14720,0
    ticks 654 24284 987 0 0 2304 0 22025 704 6 0 0 hands 28185,14328,0 26881,15366,0 27907,14299,0 26730,15185,0
    ticks 680 23633 1190 332 0 2287 0 22067 693 5 0 0 hands 26667,15497,0 25416,16398,0 29420,13148,0 28499,13836,0
    ticks 682 24407 1335 0 0 2414 0 22396 707 5 0 0 hands 27392,15147,0 28853,13542,0 27570,15012,0 26439,15727,0
    ticks 682 24684 981 327 0 2450 0 22248 733 5 0 0 hands 27283,15172,0 26656,15635,0 28898,13344,0 27222,15627,0
    ticks 684 24661 1184 0 0 2463 0 22219 716 5 0 0 hands 27244,15522,0 25790,16437,0 27492,14800,0 29627,12917,0
    ticks 643 25288 1066 0 0 2400 0 22044 745 8 0 0 hands 27531,15102,0 28179,14380,0 28424,14363,0 26034,16335,0
    ticks 659 25161 872 0 0 2377 0 22360 731 6 0 0 hands 28116,14736,0 27384,14676,0 26554,15789,0 28549,13934,0
    ticks 672 24872 781 0 0 2365 0 22357 682 6 0 0 hands 28518,13939,0 26651,15573,0 27027,15123,0 27770,14760,0
    ticks 668 24683 1245 322 0 2432 0 22071 714 8 0 0 hands 27397,14788,0 28905,13909,0 27051,15288,0 26603,15627,0
    ticks 655 24300 1377 0 0 2458 0 22469 707 6 0 0 hands 26939,15474,0 27320,15029,0 27532,14861,0 28553,14051,0
- check-20270102-014638.txt deeplineone, timed: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 698 25022 771 0 0 845 0 22416 697 3 0 0 hands 27362,15170,0 26809,15355,0 29197,13243,0 26738,15343,0
    ticks 675 23319 1340 313 0 807 0 22148 656 5 0 0 hands 28700,13761,0 26446,15579,0 28005,14362,0 26877,15357,0
    ticks 686 24196 1257 311 0 813 0 22492 729 6 0 0 hands 26378,16354,0 29006,13453,0 28872,13775,0 26444,16090,0
    ticks 677 24784 974 0 0 801 0 22584 700 5 0 0 hands 28722,13825,0 26939,14995,0 26861,15675,0 27865,14650,0
    ticks 801 24442 1270 294 0 763 0 22171 665 5 0 0 hands 27533,14873,0 28272,14273,0 26483,15722,0 27514,14861,0
    ticks 1042 24644 868 353 0 755 0 22304 686 5 0 0 hands 28293,14196,0 26943,15308,0 26344,15787,0 28716,14002,0
    ticks 979 24604 1424 307 0 738 0 22065 706 5 0 0 hands 28266,13956,0 28640,13959,0 27081,15495,0 26233,16488,0
    ticks 791 24897 1155 308 0 785 0 22103 731 6 0 0 hands 27979,14846,0 27136,15091,0 27623,14909,0 27480,15210,0
    ticks 984 25058 918 0 0 770 0 21985 689 6 0 0 hands 27401,15142,0 27441,14969,0 28751,13757,0 26833,15530,0
    ticks 945 24356 1219 282 0 753 0 22320 702 5 0 0 hands 26094,16057,0 28050,14610,0 29378,13245,0 26780,15342,0
    ticks 706 24450 1011 288 0 789 0 22399 690 6 0 0 hands 26686,15789,0 27765,14497,0 27188,15215,0 28371,14208,0
- check-20270102-014730.txt linetwo, with digests: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 1137 4745 6460 590 0 4637 0 59481 638 7 0 0 hands 27343,29983,0 26778,30191,0 26204,31096,0 28664,29124,0
    ticks 1130 4908 6561 600 0 4391 0 59797 683 7 0 0 hands 27701,29532,0 26247,30907,0 28688,29571,0 26761,31064,0
    ticks 1182 4900 6479 599 0 4474 0 60592 757 6 0 0 hands 27506,30082,0 26614,31646,0 27496,30446,0 27615,30540,0
    ticks 1226 5272 6536 582 0 4463 0 60034 743 5 0 0 hands 27452,30378,0 27420,30903,0 27435,30244,0 27038,30577,0
    ticks 1186 5041 6942 600 0 4441 0 60090 767 8 0 0 hands 27000,30861,0 26279,31456,0 27687,29774,0 28385,30260,0
    ticks 1205 5048 6437 578 0 4398 0 59962 730 6 0 0 hands 27287,30608,0 27379,30466,0 28239,29781,0 26525,30630,0
    ticks 1238 4930 6600 595 0 4452 0 60444 769 7 0 0 hands 26914,30756,0 27192,30351,0 27684,30633,0 27369,30338,0
    ticks 1382 5276 6680 601 0 4470 0 60331 800 6 0 0 hands 26388,31314,0 27173,30507,0 27916,30229,0 27809,30421,0
    ticks 1407 5317 6568 587 0 4494 0 60470 725 5 0 0 hands 26711,31678,0 28025,29663,0 28114,29455,0 26544,31620,0
    ticks 1283 4942 6602 586 0 4411 0 60469 742 6 0 0 hands 28091,29935,0 27504,30179,0 26947,30034,0 26766,31336,0
    ticks 1176 5069 6357 597 0 4487 0 60413 722 6 0 0 hands 27055,30445,0 27886,29815,0 28068,29899,0 26180,31553,0
- check-20270102-014823.txt linetwo, timed, ahead 6: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 1140 3563 6776 597 0 1633 0 60051 645 5 0 0 hands 28054,29420,0 26454,31169,0 27928,30074,0 27377,30684,0
    ticks 1121 3806 6725 592 0 1477 0 59795 688 6 0 0 hands 28920,29607,0 27253,30732,0 26759,30660,0 27740,30617,0
    ticks 1192 3728 6959 600 0 1559 0 60558 747 6 0 0 hands 28654,29790,0 27418,30709,0 26050,32246,0 28305,30625,0
    ticks 1169 4061 7064 599 0 1606 0 59919 745 6 0 0 hands 27656,31000,0 26388,31802,0 27757,30498,0 28785,29903,0
    ticks 1256 3694 6828 601 0 1545 0 60147 813 6 0 0 hands 27800,30440,0 27169,31191,0 28053,29734,0 27568,30934,0
    ticks 1186 3820 7030 580 0 1525 0 60867 826 7 0 0 hands 27211,31955,0 28776,30398,0 26919,30782,0 27220,30664,0
    ticks 1212 4191 7089 598 0 1566 0 60671 821 8 0 0 hands 28201,30491,0 28027,30847,0 26753,32102,0 27541,30476,0
    ticks 1334 4204 7129 577 0 1522 0 60192 803 5 0 0 hands 28274,29851,0 27581,31349,0 27347,31362,0 27149,30947,0
    ticks 1235 3980 7060 597 0 1580 0 60472 800 7 0 0 hands 27379,31307,0 27642,30329,0 28711,29625,0 26433,32505,0
    ticks 1234 3883 6912 585 0 1639 0 59999 736 8 0 0 hands 26568,31485,0 26846,31239,0 29244,29475,0 28105,30343,0
    ticks 1181 3830 6903 597 0 1565 0 60195 747 8 0 0 hands 27837,30373,0 26998,31554,0 26437,31238,0 29046,28974,0
- check-20270102-014916.txt deeplinetwo, with digests: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 1152 13679 10818 608 0 4442 0 41231 611 7 0 0 hands 29303,30319,0 30016,29528,0 30846,29531,0 29686,30586,0
    ticks 1138 13723 10634 610 0 4655 0 41511 704 7 0 0 hands 29771,30426,0 30661,29472,0 30487,29528,0 29177,30685,0
    ticks 1153 14256 10962 575 0 4648 0 41623 716 8 0 0 hands 29251,30762,0 29739,30824,0 32210,28527,0 28691,31315,0
    ticks 1165 13049 11499 611 0 4683 0 41759 730 8 0 0 hands 29224,30720,0 29816,30503,0 31152,29320,0 30097,30452,0
    ticks 1160 14034 10923 573 0 4650 0 41750 743 8 0 0 hands 29409,30575,0 30934,30031,0 30606,30149,0 29405,30537,0
    ticks 1226 14622 10649 601 0 4539 0 41861 749 8 0 0 hands 29968,30558,0 30418,30325,0 31050,29535,0 28705,31743,0
    ticks 1213 13908 11016 613 0 4646 0 41613 797 8 0 0 hands 29500,30512,0 29870,30507,0 30679,29829,0 29833,30450,0
    ticks 1212 14329 10695 631 0 4728 0 41553 742 6 0 0 hands 29598,30276,0 29476,30682,0 30621,29888,0 30381,30282,0
    ticks 1165 14055 10895 614 0 4641 0 41749 763 17 0 0 hands 30730,29911,0 29049,31186,0 30734,30028,0 29804,30140,0
    ticks 1161 13519 11280 622 0 4633 0 41921 724 7 0 0 hands 30348,29741,0 29567,30794,0 29356,31288,0 30898,29307,0
    ticks 1183 13459 11373 616 0 4681 0 41573 735 8 0 0 hands 29074,30943,0 31396,29134,0 29763,30555,0 29751,30568,0
- check-20270102-015011.txt deeplinetwo, timed, ahead 6: calls=11 rc=0 done=1 wrong=0 of=1536
    ticks 1165 9449 13439 605 0 1504 0 41709 661 7 0 0 hands 31030,28965,0 28660,30965,0 29527,30411,0 29779,30015,0
    ticks 1159 9251 13646 572 0 1514 0 41676 698 6 0 0 hands 28901,30873,0 29154,30986,0 30105,29955,0 30797,28966,0
    ticks 1146 8770 14107 594 0 1539 0 41824 705 8 0 0 hands 29125,30814,0 30973,29134,0 28540,31453,0 30397,29602,0
    ticks 1183 9120 13948 585 0 1564 0 42021 760 8 0 0 hands 30117,30081,0 29473,30668,0 31664,28510,0 27780,32484,0
    ticks 1138 8774 14473 628 0 1553 0 41980 729 5 0 0 hands 28568,31271,0 28518,31569,0 29300,31072,0 32433,27499,0
    ticks 1153 10459 13146 613 0 1558 0 41786 782 5 0 0 hands 29981,30367,0 29069,31400,0 31072,29320,0 29308,31114,0
    ticks 1152 9041 14274 561 0 1502 0 41907 761 8 0 0 hands 29555,30741,0 30691,29551,0 29357,30996,0 29252,30907,0
    ticks 1148 9512 13892 562 0 1688 0 42254 808 7 0 0 hands 29593,30611,0 32332,28308,0 29959,30430,0 27426,32897,0
    ticks 1152 8718 14380 616 0 1564 0 41696 742 8 0 0 hands 30172,29891,0 29516,30654,0 29614,30477,0 29710,30531,0
    ticks 1167 9549 13781 587 0 1590 0 41533 737 8 0 0 hands 30684,29568,0 29072,30963,0 29773,30203,0 29536,30544,0
    ticks 1147 9629 13492 592 0 1608 0 42166 729 6 0 0 hands 29320,30779,0 28959,31323,0 29771,30263,0 31051,29170,0

## Board 445: attnline, 02:08 to 02:13 on January 2

Runs, hashes and times are in README.md. The raw files hold a `ticks` line a call, printed by a line added to `RingStream.Check.Host.ps1` for the runs and taken out afterwards. Medians of 11 calls; call in ms, the rest in ticks of 19.2 MHz. Words in the order of PSC's `AttentionLine.Program.ps1`. The `hands` numbers in the raw files are counts of older chunks there, not ticks. The `ms call=` lines name the words in another program's order: don't read those names here.

| File | Before | Case | Call, ms | start | tile not bytes yet | no free place | codes missing | end | scores and reads | between timed waits | before first |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `020803` | 0 | with digests | 2.352 | 1233 | 5228 | 7248 | 0 | 4282 | 2505 | 23957 | 784 |
| `020853` | 1,024 | with digests | 4.703 | 1260 | 3712 | 33752 | 0 | 4468 | 21427 | 24910 | 776 |
| `020942` | 1,920 | with digests | 6.652 | 1254 | 3695 | 54501 | 0 | 4389 | 37680 | 25467 | 789 |
| `021034` | 0 | timed | 2.199 | 1247 | 5118 | 6801 | 0 | 1711 | 2568 | 23948 | 752 |
| `021141` | 1,024 | timed | 4.534 | 1290 | 3282 | 33465 | 0 | 1775 | 21441 | 24894 | 785 |
| `021236` | 1,920 | timed | 6.507 | 1265 | 3357 | 54514 | 0 | 1734 | 37745 | 25428 | 793 |

## The joined recurrent half, and longer pauses, 02:21 to 02:29 on January 2 (board posts 453, 451)

Medians of the raw files' ticks lines, 19.2 MHz. For `deeplinetwo`: 0 start, 1 tile not bytes yet, 2 no free place, 3 codes missing, 5 end, 7 between timed waits, 8 before the first; a hand's words are making tiles, finishing answers, and 0.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `022319` | `deeplinetwo` | pause 8, timed, ahead 6 | 1226 | 9605 | 13797 | 610 | 0 | 1607 | 0 | 41938 | 757 | 29781 / 30507 / 0 |
| `022421` | `deeplinetwo` | pause 96, with digests | 1138 | 12674 | 10686 | 561 | 0 | 4729 | 0 | 41704 | 725 | 29030 / 29745 / 0 |
| `022525` | `deeplinetwo` | pause 96, timed, ahead 6 | 1187 | 9100 | 12890 | 566 | 0 | 1553 | 0 | 41852 | 716 | 28932 / 30058 / 0 |
| `022631` | `deeplinetwo` | pause 255, with digests | 1141 | 13652 | 9835 | 551 | 0 | 4655 | 0 | 41271 | 700 | 28732 / 29505 / 0 |
| `022734` | `deeplinetwo` | pause 255, timed, ahead 6 | 1150 | 9482 | 12423 | 543 | 0 | 1567 | 0 | 41394 | 703 | 28715 / 29648 / 0 |
| `022840` | `deeplinetwo` | pause 8 again, timed, ahead 6 | 1154 | 9101 | 14029 | 604 | 0 | 1594 | 0 | 41814 | 728 | 29752 / 30386 / 0 |

## The attention line with 64 outputs a pass, and 256 rows, 02:30 to 02:38 on January 2 (board posts 452, 449)

Medians of the raw files' ticks lines, 19.2 MHz. Columns as above; for `deepattnline` column 6 is scores and reads, and the hands' words are counts of chunks, not ticks.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `023025` | `deepattnline` | 0 before, with digests | 1228 | 7858 | 11626 | 0 | 0 | 4246 | 2563 | 16330 | 781 | 0 / 48 / 48 |
| `023138` | `deepattnline` | 1,920 before, with digests | 1272 | 6230 | 58624 | 0 | 0 | 4290 | 37768 | 18009 | 782 | 0 / 768 / 768 |
| `023237` | `deepattnline` | 0 before, timed | 1230 | 7625 | 11481 | 0 | 0 | 1712 | 2550 | 16475 | 778 | 0 / 48 / 48 |
| `023335` | `deepattnline` | 1,920 before, timed | 1240 | 6044 | 58525 | 0 | 0 | 1703 | 37666 | 17977 | 806 | 0 / 768 / 768 |
| `023520` | `slicesfour` | with digests | 2158 | 12030 | 20220 | 1175 | 0 | 32808 | 0 | 78747 | 769 | 30552 / 62296 / 0 |
| `023636` | `slicesfour` | timed | 2155 | 11883 | 20149 | 1184 | 0 | 850 | 0 | 78595 | 622 | 30526 / 62104 / 0 |
| `023739` | `slicesfour` | timed, tiles 6 ahead | 2154 | 7959 | 22314 | 1178 | 0 | 822 | 0 | 78746 | 637 | 30668 / 62498 / 0 |

## A whole recurrent layer in one call, and the recurrence a third faster, 02:39 to 02:49 on January 2 (board posts 464, 458)

Medians of the raw files' ticks lines, 19.2 MHz. For `recurtwo`, the words as that program has them.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `023935` | `recurtwo` `BEFE53C3` | cached, with digests | 1155 | 14299 | 0 | 0 | 0 | 549 | 4297 | 24664 | 714 | 7984 / 8798 / 19554 |
| `024043` | `recurtwo` `29FD9CCD` | before, with digests | 1152 | 28683 | 0 | 0 | 0 | 528 | 4109 | 28686 | 718 | 7241 / 8344 / 37601 |
| `024206` | `recurtwo` `BEFE53C3` | cached, timed | 1151 | 9019 | 0 | 0 | 0 | 208 | 4500 | 23656 | 701 | 8262 / 8795 / 13712 |
| `024316` | `recurtwo` `29FD9CCD` | before, timed | 1149 | 24097 | 0 | 0 | 0 | 205 | 4125 | 27454 | 707 | 7272 / 8318 / 31764 |

## A whole full-attention layer in one call, 02:49 to 02:54 on January 2 (board post 465)

Medians of the raw files' ticks lines, 19.2 MHz. The attention half's words only; the feed-forward half's are in the raw files' `clock feed-forward ticks` lines. Column 6 is scores and reads, and the hands' words are counts of chunks, not ticks.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `025002` | `deepattnlayer` | 0 before, with digests | 1172 | 7804 | 11615 | 0 | 0 | 3223 | 2630 | 16403 | 768 | 0 / 48 / 48 |
| `025111` | `deepattnlayer` | 1,024 before, with digests | 1164 | 6226 | 37316 | 0 | 0 | 3174 | 21238 | 17281 | 749 | 0 / 432 / 432 |
| `025227` | `deepattnlayer` | 0 before, timed | 1150 | 7277 | 11520 | 0 | 0 | 642 | 2601 | 16390 | 778 | 0 / 48 / 48 |
| `025333` | `deepattnlayer` | 1,024 before, timed | 1186 | 5794 | 37786 | 0 | 0 | 635 | 21394 | 17219 | 787 | 0 / 432 / 432 |

## The recurrent layer with nothing leaving fast memory, and longer pauses, 02:59 to 03:09 on January 2 (board posts 472, 478)

Medians of the raw files' ticks lines, 19.2 MHz. For `recurtwo`, the words as that program has them.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `030809` | `recurtwo` `7E3E4143` | with the clock, timed | 1142 | 9073 | 0 | 0 | 0 | 211 | 4486 | 23972 | 704 | 8220 / 8745 / 13867 |

## The model's two ends, the feed-forward transform on the matrix unit, cached factors, 04:16 to 04:43 on January 2 (board posts 485 to 499)

Medians of the raw files' ticks lines, 19.2 MHz. The two crashed calls wrote only the first five words.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `041630` | `tokencall` `91DFA004` | 128 tokens | 503 | 3583 | 3470 | 3474 | 3423 | 0 | 0 | 0 | 0 | 0 / 0 / 0 |
| `043955` | `tokencall` `91DFA004` | the same again | 514 | 3625 | 3517 | 3516 | 3529 | 0 | 0 | 0 | 0 | 0 / 0 / 0 |
| `041833` | `endcall` `CC3E0E3C` | 1 row, digests | 329 | 91359 | 7657 | 0 | 315370 | 403 | 0 | 67103 | 737 | 0 / 0 / 0 |
| `042042` | `endcall` `CC3E0E3C` | 1 row, timed | 207 | 87772 | 7602 | 0 | 314857 | 360 | 0 | 66828 | 708 | 0 / 0 / 0 |
| `042240` | `endcall` `CC3E0E3C` | 4 rows, digests | 298 | 90022 | 17533 | 0 | 313805 | 782 | 0 | 66510 | 757 | 0 / 0 / 0 |
| `042449` | `endcall` `CC3E0E3C` | 4 rows, timed | 201 | 89919 | 17341 | 0 | 313323 | 749 | 0 | 66856 | 722 | 0 / 0 / 0 |
| `042652` | `endcall` `52CE3D2E` | pause 255, 4 rows, timed | 260 | 62193 | 15370 | 0 | 187230 | 744 | 0 | 57092 | 703 | 0 / 0 / 0 |
| `042851` | `turnlinetwo` `9CC1F662` | digests | 1149 | 11241 | 1348 | 10 | 0 | 4432 | 0 | 49280 | 719 | 29938 / 19362 / 0 |
| `044153` | `turnlinetwo` `9CC1F662` | the same again, with x2 | 1145 | 11530 | 800 | 10 | 0 | 4428 | 0 | 48750 | 677 | 29929 / 19005 / 0 |
| `043006` | `deeplinetwo` `F026EEAD` | digests | 1176 | 15005 | 2521 | 559 | 0 | 4428 | 0 | 41749 | 701 | 29498 / 22764 / 0 |
| `043114` | `deeplinetwo` `F026EEAD` | timed | 1139 | 15576 | 1754 | 545 | 0 | 1483 | 0 | 41444 | 670 | 29492 / 22478 / 0 |
| `043237` | `deeplinetwo` `BD791A52` | timed, beside it | 1144 | 13444 | 9427 | 539 | 0 | 1734 | 0 | 41195 | 673 | 28670 / 29112 / 0 |
| `043352` | `deepattnlayer` `14E95E6B` | 0 before, digests | 1163 | 8343 | 6871 | 0 | 0 | 3036 | 2515 | 16395 | 707 | 0 / 48 / 48 |
| `043510` | `deepattnlayer` `14E95E6B` | 1,024 before, digests | 1202 | 6654 | 32359 | 0 | 0 | 3057 | 19856 | 17130 | 722 | 0 / 432 / 432 |
| `043631` | `deepattnlayer` `14E95E6B` | 0 before, timed | 1150 | 8250 | 6927 | 0 | 0 | 495 | 2458 | 16648 | 689 | 0 / 48 / 48 |
| `043755` | `deepattnlayer` `14E95E6B` | 1,024 before, timed | 1171 | 6363 | 31866 | 0 | 0 | 495 | 19813 | 17140 | 686 | 0 / 432 / 432 |
| `044309` | `recurtwo` `03D415B6` | with the clock, timed | 1139 | 4584 | 0 | 0 | 0 | 221 | 5592 | 21846 | 687 | 8342 / 8550 / 8849 |

## The repaired front, a whole recurrent layer, four layers in one call, and the highest clock, 04:49 to 05:21 on January 2 (board posts 495 to 521)

Medians of the raw files' ticks lines, 19.2 MHz. The layers print theirs as `from` and `stages=` lines in their raw files.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `044912` | `tokencall` `039C0F21` | 128 tokens, digests | 557 | 3502 | 3424 | 3383 | 3364 | 3983 | 0 | 0 | 0 | 0 / 0 / 0 |
| `045829` | `recurtwo` `001C4893` | timed | 1142 | 4378 | 0 | 0 | 0 | 233 | 5356 | 20527 | 678 | 8300 / 8422 / 7644 |
| `050230` | `deeplinetwo` `317604C6` | highest clock, digests | 1136 | 13940 | 3013 | 517 | 0 | 4184 | 0 | 39587 | 677 | 28038 / 21837 / 0 |
| `050347` | `deeplinetwo` `317604C6` | highest clock, timed | 1195 | 14342 | 2839 | 531 | 0 | 1414 | 0 | 39487 | 683 | 27892 / 21904 / 0 |
| `050456` | `deeplinetwo` `F026EEAD` | timed, beside it | 1137 | 15817 | 2172 | 535 | 0 | 1460 | 0 | 41713 | 697 | 29498 / 22838 / 0 |
| `050609` | `deepattnlayer` `C4AE05CE` | highest clock, 0 before, digests | 1163 | 7904 | 6530 | 0 | 0 | 2899 | 2413 | 15768 | 721 | 0 / 48 / 48 |
| `050727` | `deepattnlayer` `C4AE05CE` | highest clock, 1,024 before, digests | 1181 | 6195 | 31090 | 0 | 0 | 2897 | 18848 | 16298 | 700 | 0 / 432 / 432 |
| `050846` | `deepattnlayer` `C4AE05CE` | highest clock, 0 before, timed | 1181 | 8047 | 6699 | 0 | 0 | 500 | 2442 | 15696 | 711 | 0 / 48 / 48 |
| `051004` | `deepattnlayer` `14E95E6B` | 0 before, timed, beside it | 1170 | 8645 | 6689 | 0 | 0 | 526 | 2507 | 16419 | 745 | 0 / 48 / 48 |
| `051118` | `deepattnlayer` `C4AE05CE` | highest clock, 1,024 before, timed | 1166 | 5923 | 30949 | 0 | 0 | 488 | 18786 | 16413 | 722 | 0 / 432 / 432 |
| `051237` | `deepattnlayer` `14E95E6B` | 1,024 before, timed, beside it | 1190 | 6207 | 32803 | 0 | 0 | 522 | 19846 | 17118 | 732 | 0 / 432 / 432 |
| `051355` | `slicesfour` `78B54A4C` | digests | 2141 | 11175 | 8492 | 1094 | 0 | 31887 | 0 | 79307 | 701 | 30626 / 47388 / 0 |
| `051507` | `slicesfour` `78B54A4C` | timed | 2149 | 11133 | 8466 | 1099 | 0 | 588 | 0 | 79301 | 602 | 30589 / 47487 / 0 |
| `051621` | `slicesfour` `78B54A4C` | 6 tiles ahead, timed | 2185 | 8271 | 9680 | 1106 | 0 | 607 | 0 | 79576 | 610 | 30673 / 48243 / 0 |
| `051735` | `endcall` `A1161A5F` | 4 rows, digests | 316 | 173956 | 15928 | 0 | 124373 | 794 | 0 | 56346 | 700 | 0 / 0 / 0 |
| `051920` | `endcall` `A1161A5F` | 4 rows, timed | 238 | 174470 | 15445 | 0 | 124305 | 748 | 0 | 56117 | 706 | 0 / 0 / 0 |
| `052103` | `endcall` `52CE3D2E` | 4 rows, timed, beside it | 214 | 63370 | 15315 | 0 | 187273 | 740 | 0 | 56918 | 716 | 0 / 0 / 0 |

## Early x, tiles ahead, the gate in halves and one crew of threads, 05:29 to 05:55 on January 2 (board posts 532 to 546)

Medians of the raw files' ticks lines, 19.2 MHz. The layers print theirs in their raw files.

| File | Library | Case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | an average hand's three words |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `052940` | `recurtwo` `E1AB881A` | early x | 4343 | 582 | 0 | 0 | 0 | 224 | 5014 | 20846 | 652 | 8255 / 8347 / 7617 |
| `053057` | `recurtwo` `001C4893` | beside it | 1146 | 4322 | 0 | 0 | 0 | 229 | 5176 | 20670 | 647 | 8288 / 8362 / 7561 |
| `054550` | `recurtwo` `90FA0CF4` | gate in halves | 4295 | 527 | 0 | 0 | 0 | 221 | 5042 | 20667 | 669 | 8369 / 8008 / 7591 |
| `054709` | `recurtwo` `E1AB881A` | beside it | 4302 | 558 | 0 | 0 | 0 | 221 | 5009 | 20643 | 653 | 8290 / 8340 / 7532 |
