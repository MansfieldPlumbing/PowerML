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
