#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the recurrence's four taps down the rows and their SiLU, 64 rows of 10,240, on four vector threads. NOT RUN on a phone.
.DESCRIPTION
Experiment only. The arithmetic is New-ConvLibrary.ps1's, step for step, and Conv.Arithmetic.ps1's words are what it has to give; what is new is who does which part.
Thread w takes the channels 2,560 w to 2,560 w + 2,559 (20 sets of 128, so PSC's [GateKernels]::SiluTimes, unchanged, sees the same sets). The kernel's one exponent E
is the largest over all rows and channels: each thread finds the largest of its channels, writes it plus 1 in its own word (record + 1,280 + 128 w), and waits, with a
bound, for all four words; E is their largest less 1. That is the only place the threads meet. Then each thread goes row by row: the row's floats to whole numbers into
a ring of four rows in fast memory, the four taps over the ring into a row in fast memory, which also goes to the output, and SiluTimes from there to the output. The
first thread only makes the four and waits for them, as in New-RecallfourLibrary.ps1; loop bodies are packed by PSC's planner as there.

Buffers 1 and 2 and the words compared are New-ConvLibrary.ps1's, so New-ConvFixture.ps1's files serve (New-ConvfourFixture.ps1 names this library in them).
4: record (0 and 8 ticks, 44 done: 1, or 2 where a thread gave up waiting; 176 set by such a thread; threads' numbers at 768 to 3,327), from 4,096 the tap sums, their
SiLU and the word E, then four stacks.
Fast memory, a thread's 131,072 bytes: 0 its weights (40,960), 40,960 the ring of four rows (40,960), 81,920 the row of tap sums, 92,160 the row of 2^30s (10,240 each),
102,400 SiluTimes' record, 103,168 a vector of work room; 524,288 bytes in all.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608,
    # a file that gets a thread's steps as they stand in the library, for Test-Convfour.ps1
    [string]$ThreadSteps)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out; . (Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Folds.ps1')
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$load = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vload'; d = $v; s = $at; Offset = $offset } }
$store = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vstore'; t = $v; s = $at; Offset = $offset } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$splat = { param([int]$v, [long]$value) & $imm 8 $value; & $op @{Op = 'vsplat'; d = $v; s = 8 } }
$loop = { param([int]$times, [string]$name) & $imm 4 $times; & $op @{Op = 'loop0-r'; s = 4; Label = $name }; & $label $name }

[int]$Threads = 4; [int]$RowBytes = 40960; [int]$Share = 10240; [int]$Vectors = 80    # a thread's part of a row: bytes, and vectors of 32 numbers
# a thread's part of fast memory
[long]$Room = 131072; [long]$RingAt = 40960; [long]$SumsAt = 81920; [long]$OnesAt = 92160; [long]$RecordAt = 102400; [long]$ScratchAt = 103168
if ($Threads * $Room -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
[long]$TapsOut = 4096; [long]$BentOut = $TapsOut + 2621440; [long]$ExponentOut = $BentOut + 2621440; [long]$Stacks = 4096 + 5243008
[long]$OutputBytes = $Stacks + $Threads * 8192

# ---- the first thread: its HVX context given up, four threads made and joined. r18 fast memory, r20 input, r21 tables' buffer, r23 record and output
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; & $write 23 44 0; & $write 23 176 0; foreach ($w in 0..($Threads - 1)) { & $write 23 (1280 + 128 * $w) 0 }
& $op @{Op = 'syncht' }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
# a thread's numbers at record + 3,072 + 64 w: fast memory, record, w, tables, input (as New-RecallfourLibrary.ps1 makes its threads)
$script:pcSteps = @(); $script:loSteps = @(); $script:hiSteps = @()
foreach ($w in 0..($Threads - 1)) {
    & $place 1 23 (3072 + 64 * $w); & $write 1 0 18; & $write 1 4 23; & $imm 5 $w; & $write 1 8 5; & $place 5 21 4096; & $write 1 12 5; & $write 1 16 20
    & $place 6 23 (832 + 32 * $w); & $op @{Op = 'imm'; d = 5; i = 0 }; foreach ($o in 0, 4, 8, 12) { & $write 6 $o 5 }
    & $imm 5 0x007F0000L; & $write 6 16 5; & $imm 5 0xFFFEFF00L; & $write 6 20 5; & $imm 5 8192; & $write 6 24 5; & $place 5 23 ($Stacks + 8192 * $w); & $write 6 28 5
    & $op @{Op = 'syncht' }
    & $place 0 23 (768 + 4 * $w); & $op @{Op = 'addi'; d = 1; s = 6; i = 0 }; & $place 3 23 (3072 + 64 * $w)
    $script:pcSteps += $j.Count; & $op @{Op = 'add-pc'; d = 2; i = 0 }; $script:loSteps += $j.Count; & $op @{Op = 'lo'; x = 15; i = 0 }; $script:hiSteps += $j.Count; & $op @{Op = 'hi'; x = 15; i = 0 }; & $op @{Op = 'add'; d = 2; s = 2; t = 15 }
    & $op @{Op = 'got-call'; Import = 'qurt_thread_create'; d = 14 }
}
foreach ($w in 0..($Threads - 1)) { & $op @{Op = 'load'; d = 0; s = 23; Offset = (768 + 4 * $w) }; & $place 1 23 788; & $op @{Op = 'got-call'; Import = 'qurt_thread_join'; d = 14 } }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
# done is 1, and 2 where a thread gave up waiting for the others
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $read 0 23 176; & $more 0 1; & $write 23 44 0; & $leave

# ---- a thread. r0: its numbers. r16 E, r17 the row of the 67, r18 fast memory, r19 its part of it, r20 input, r21 tables' buffer, r22 where this row's tap sums go,
# r23 record and output, r24 this row's floats, r25 where its SiLU goes, r27 w, r28 its first byte in a row
$script:threadStep = $j.Count; & $label 'conv_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $read 23 16 4; & $read 20 16 16; & $read 27 16 8; & $read 21 16 12; & $read 18 16 0
& $imm 1 $Room; & $op @{Op = 'mpyi'; d = 1; s = 27; t = 1 }; & $r3 'add' 19 18 1
& $imm 1 $Share; & $op @{Op = 'mpyi'; d = 28; s = 27; t = 1 }
# ---- the largest exponent of its channels over the 67 rows, plus 1, into its own word
& $r3 'vxor' 24 24 24; & $splat 29 255; & $op @{Op = 'imm'; d = 2; i = 23 }; & $r3 'add' 9 20 28; & $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'top_row'
& $loop ($Vectors / 4) 'top'
foreach ($k in 0..3) { & $load $k 9 (128 * $k) }
foreach ($k in 0..3) { & $r3 'vasr-w' $k $k 2; & $r3 'vand' $k $k 29; & $r3 'vmax-w' 24 24 $k }
& $more 9 512
& $op @{Op = 'endloop0' }
& $place 9 9 ($RowBytes - $Share); & $more 17 1; & $imm 1 67; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'top_row' }
foreach ($n in 64, 32, 16, 8, 4) {
    if ($n -lt 8) { & $op @{Op = 'valign-imm'; d = 21; s = 24; t = 24; i = $n } } else { & $imm 7 $n; & $op @{Op = 'valign'; d = 21; s = 24; t = 24; r = 7 } }
    & $r3 'vmax-w' 24 24 21
}
& $place 26 19 $ScratchAt; & $store 24 26; & $read 1 26 0; & $more 1 1
& $op @{Op = 'asl-i'; d = 2; s = 27; i = 7 }; & $r3 'add' 2 23 2; & $op @{Op = 'syncht' }; & $write 2 1280 1
# ---- the meeting: all four words, then the largest less 1. A bound on the looks, as the other kernels' waits have
& $imm 7 33554432
& $label 'look'
& $read 1 23 1280; & $read 2 23 1408; & $read 3 23 1536; & $read 5 23 1664
& $r3 'max' 10 1 2; & $r3 'max' 10 10 3; & $r3 'max' 10 10 5; & $r3 'min' 1 1 2; & $r3 'min' 1 1 3; & $r3 'min' 1 1 5
& $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'gtu'; d = 0; s = 1; t = 0 }; & $op @{Op = 'jump-p'; u = 0; Label = 'met' }
& $more 7 -1; & $when 7 0 'gave'; & $op @{Op = 'pause'; i = 8 }; & $jump 'look'
& $label 'gave'; & $op @{Op = 'imm'; d = 1; i = 1 }; & $write 23 176 1; & $jump 'done'
& $label 'met'
& $op @{Op = 'addi'; d = 16; s = 10; i = -1 }
# thread 0 tells E
& $when 27 0 'tell'; & $jump 'told'
& $label 'tell'; & $imm 1 $ExponentOut; & $r3 'add' 1 23 1; & $write 1 0 16
& $label 'told'
# ---- its weights into fast memory, tap after tap
foreach ($k in 0..3) {
    & $place 9 21 ($RowBytes * $k); & $r3 'add' 9 9 28; & $place 10 19 ($Share * $k)
    & $loop ($Vectors / 4) "weights_$k"
    foreach ($i in 0..3) { & $load $i 9 (128 * $i) }
    foreach ($i in 0..3) { & $store $i 10 (128 * $i) }
    & $more 9 512; & $more 10 512
    & $op @{Op = 'endloop0' }
}
# the 2^30s, and SiluTimes' record: 20 sets of 128, the value of 1 = 2^(G + E - 154), its tables at 256
& $splat 0 0x40000000L; & $place 9 19 $OnesAt
& $loop ($Vectors / 4) 'ones'
foreach ($i in 0..3) { & $store 0 9 (128 * $i) }
& $more 9 512
& $op @{Op = 'endloop0' }
& $place 9 19 $RecordAt; & $imm 5 ($Vectors / 4); & $write 9 0 5; & $place 1 21 163840; & $read 5 1 448; & $r3 'add' 5 5 16; & $more 5 -27; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 23 }; & $write 9 4 5
foreach ($k in 0..2) { & $load $k 1 (128 * $k); & $store $k 9 (256 + 128 * $k) }
& $r3 'add' 24 20 28; & $place 22 23 $TapsOut; & $r3 'add' 22 22 28; & $place 25 23 $BentOut; & $r3 'add' 25 25 28
& $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'row'
# ---- row r17's floats to whole numbers into place r17 mod 4 of the ring: the mantissa shifted by E + 3 - e, at most 31, with the sign after
& $splat 31 0x007FFFFF; & $splat 30 0x00800000; & $splat 29 255; & $op @{Op = 'addi'; d = 8; s = 16; i = 3 }; & $op @{Op = 'vsplat'; d = 28; s = 8 }; & $splat 27 31; & $r3 'vxor' 26 26 26
& $op @{Op = 'imm'; d = 2; i = 23 }; & $op @{Op = 'imm'; d = 3; i = 31 }; & $op @{Op = 'imm'; d = 6; i = 7 }
& $op @{Op = 'addi'; d = 9; s = 24; i = 0 }
& $op @{Op = 'imm'; d = 1; i = 3 }; & $r3 'and' 1 17 1; & $imm 5 $Share; & $op @{Op = 'mpyi'; d = 1; s = 1; t = 5 }; & $place 13 19 $RingAt; & $r3 'add' 13 13 1
& $loop ($Vectors / 2) 'whole'
foreach ($i in 0, 1) { & $load (10 * $i) 9 (128 * $i) }
foreach ($i in 0, 1) {
    $v_ = 10 * $i
    & $r3 'vasr-w' ($v_ + 4) $v_ 3
    & $r3 'vand' ($v_ + 5) $v_ 31; & $r3 'vor' ($v_ + 5) ($v_ + 5) 30; & $r3 'vasl-w' ($v_ + 5) ($v_ + 5) 6
    & $r3 'vasr-w' ($v_ + 7) $v_ 2; & $r3 'vand' ($v_ + 7) ($v_ + 7) 29; & $r3 'vsub-w' ($v_ + 7) 28 ($v_ + 7); & $r3 'vsub-w' ($v_ + 8) 27 ($v_ + 7); & $r3 'vmax-w' ($v_ + 8) ($v_ + 8) 26; & $r3 'vsub-w' ($v_ + 7) 27 ($v_ + 8)
    & $r3 'vasr-wv' ($v_ + 5) ($v_ + 5) ($v_ + 7); & $r3 'vxor' ($v_ + 5) ($v_ + 5) ($v_ + 4); & $r3 'vsub-w' ($v_ + 5) ($v_ + 5) ($v_ + 4)
}
foreach ($i in 0, 1) { & $store (10 * $i + 5) 13 (128 * $i) }
& $more 9 256; & $more 13 256
& $op @{Op = 'endloop0' }
# the first three rows only fill the ring
& $op @{Op = 'imm'; d = 1; i = 2 }; & $op @{Op = 'gtu'; d = 0; s = 17; t = 1 }; & $op @{Op = 'jump-p'; u = 0; Label = 'sum' }
& $jump 'next'
& $label 'sum'
# ---- the four taps: r9 to r12 rows r17 - 3 to r17 of the ring, oldest first; r1, r2, r3, r13 their weights; r14 the row in fast memory, r15 the row of the output
foreach ($k in 0..3) {
    & $op @{Op = 'addi'; d = 5; s = 17; i = (1 + $k) }; & $op @{Op = 'imm'; d = 6; i = 3 }; & $r3 'and' 5 5 6; & $imm 6 $Share; & $op @{Op = 'mpyi'; d = 5; s = 5; t = 6 }
    & $place (9 + $k) 19 $RingAt; & $r3 'add' (9 + $k) (9 + $k) 5
}
& $op @{Op = 'addi'; d = 1; s = 19; i = 0 }; & $place 2 19 $Share; & $place 3 19 (2 * $Share); & $place 13 19 (3 * $Share)
& $place 14 19 $SumsAt; & $op @{Op = 'addi'; d = 15; s = 22; i = 0 }
& $loop $Vectors 'taps'
foreach ($k in 0..3) { & $load $k (9 + $k); & $load (4 + $k) ((1, 2, 3, 13)[$k]); & $r3 'vmpyo-w-h-rnd' (8 + $k) $k (4 + $k) }
& $r3 'vadd-w' 12 8 9; & $r3 'vadd-w' 13 10 11; & $r3 'vadd-w' 12 12 13; & $store 12 14; & $store 12 15
foreach ($k in 9, 10, 11, 12, 1, 2, 3, 13, 14, 15) { & $more $k 128 }
& $op @{Op = 'endloop0' }
# ---- their SiLU, PSC's kernel: r0 in, r1 the 2^30s, r2 its record, r3 out
& $place 0 19 $SumsAt; & $place 1 19 $OnesAt; & $place 2 19 $RecordAt; & $op @{Op = 'addi'; d = 3; s = 25; i = 0 }
& $label 'hook_silu'
[hashtable[]]$steps = [GateKernels]::SiluTimes('convfour_silu'); foreach ($step_ in $steps[7..($steps.Length - 8)]) { & $op $step_ }
& $label 'hook_silu_end'
& $place 22 22 $RowBytes; & $place 25 25 $RowBytes
& $label 'next'
& $place 24 24 $RowBytes; & $more 17 1; & $imm 1 67; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
& $label 'done'
& $op @{Op = 'syncht' }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'syncht' }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'got-call'; Import = 'qurt_thread_exit'; d = 14 }

# the threads' loop bodies in packets (PSC's planner), as New-RecallfourLibrary.ps1 does for its threads
$k = $script:threadStep; $packedLoops = 0
while ($k -lt $j.Count) {
    if ($j[$k].Op -ne 'loop0-r') { $k++; continue }
    $first = $k + 2; $end = $first; while ($j[$end].Op -ne 'endloop0') { $end++ }
    $body = $j.GetRange($first, $end - $first)
    if (!@($body.Where({ $_.Op -eq 'label' -or $_.ContainsKey('Label') -or $_.ContainsKey('Pack') })).Count) {
        $steps = $body.ToArray(); $plan = [HexagonPackets]::Plan($script:Hexagon, [HexagonStep]::FromTables($script:Hexagon, [object[]]$steps), [HexagonPacketOptions]::Create(4, 15, $true))
        $j.RemoveRange($first, $steps.Length); $new = for ($i = 0; $i -lt $steps.Length; $i++) { $one_ = $steps[$plan.Order[$i]]; if ($plan.Join[$i]) { $one_ = $one_.Clone(); $one_.Pack = 1 }; $one_ }
        $j.InsertRange($first, [hashtable[]]$new); $packedLoops++
    }
    $k = $end + 1
}
if ($ThreadSteps) { [IO.File]::WriteAllText($ThreadSteps, ([Management.Automation.PSSerializer]::Serialize($j.GetRange($script:threadStep, $j.Count - $script:threadStep).ToArray(), 4))) }

$layout = [ordered]@{ Tiles = 1; InputBytes = 2744320; WeightBytes = 172032; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$at = $front.IndexOf($j[$script:threadStep]); $pcs = @(foreach ($n in $script:pcSteps) { $front.IndexOf($j[$n]) })
if ($at -lt 0 -or $pcs -contains -1) { throw 'The wrapper changed the job steps.' }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_convfour_skel.so', 'bg_convfour_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)) }
$made = Build
[long[]]$deltas = foreach ($pc in $pcs) { [long]$made.Layout.At[$at] - [long]$made.Layout.At[$pc] }
foreach ($w in 0..($Threads - 1)) { $front[$front.IndexOf($j[$script:loSteps[$w]])].i = $deltas[$w] -band 65535; $front[$front.IndexOf($j[$script:hiSteps[$w]])].i = ($deltas[$w] -shr 16) -band 65535 }
$made = Build; foreach ($w in 0..($Threads - 1)) { if ([long]$made.Layout.At[$at] - [long]$made.Layout.At[$pcs[$w]] -ne $deltas[$w]) { throw 'The layout moved.' } }
[IO.File]::WriteAllBytes("$Out/libbg_convfour_skel.so", [byte[]]$made.Bytes)
"Convfour Library SHA256=$((Get-FileHash "$Out/libbg_convfour_skel.so").Hash) Bytes=$($made.Bytes.Length) VtcmUsed=$($Threads * $Room) PackedLoops=$packedLoops PscSHA256=$($script:Psc.SHA256)"
