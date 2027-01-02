#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the recurrence over 64 rows on four vector threads, the tables in fast memory. NOT RUN on a phone.
.DESCRIPTION
Experiment only. The arithmetic is Recall.Arithmetic.ps1's and the scalar steps are New-RecallLibrary.ps1's own functions, taken from that file; what is new is who does
which part. The rows of one head depend on the rows before (the table), heads do not depend on each other, so the split is by heads and not by rows: thread w takes the
heads 12w to 12w+11 in four groups of three (one key and query a group, made once a row and not once a head), rows in order, the group's three tables in fast memory
while it runs. SiLU(side) is PSC's [GateKernels]::SiluTimes on the group's 384 columns. The first thread only makes the four and waits for them, as in
New-MlphalfLibrary.ps1. Loop bodies are packed by PSC's planner as that file's row threads are. Integer vector operations and scalar single precision only.

Buffers 1 and 2 and the words compared are New-RecallLibrary.ps1's, so New-RecallFixture.ps1's files serve (New-RecallfourFixture.ps1 names this library in them).
4: record (0 and 8 ticks, 44 done, threads' numbers at 768 to 3,327), from 4,096 the gated rows, then the 48 tables (as New-RecallLibrary.ps1), then four stacks.
Fast memory: from 0 each thread's three tables (196,608 bytes), then each thread's work room (16,384 bytes); 851,968 bytes in all.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608,
    # a file that gets a thread's steps as they stand in the library, for Test-Recallfour.ps1
    [string]$ThreadSteps)
$ErrorActionPreference = 'Stop'
# New-RecallLibrary.ps1 up to its job: its short names, offsets and scalar functions (Add-Measure and the rest), as Test-BlockSteps.ps1 takes another builder's
$text_ = [IO.File]::ReadAllText("$PSScriptRoot/New-RecallLibrary.ps1").Replace("`r`n", "`n"); $end_ = $text_.IndexOf("`n# r16 the row, r17 the table"); if ($end_ -lt 0) { throw 'New-RecallLibrary.ps1 has changed.' }
. ([scriptblock]::Create($text_.Substring(0, $end_).Replace('$PSScriptRoot', $PSScriptRoot))) -Out $Out -Base $Base -PscPath $PscPath -VtcmBytes $VtcmBytes
$Out = (Resolve-Path -LiteralPath $Out).Path

[int]$Threads = 4; [long]$TablesBytes = 196608; [long]$RoomsAt = $Threads * $TablesBytes; [long]$Room = 16384
# a thread's work room (the functions name KAt, QAt, WAt and ScratchAt)
$KAt = 0; $QAt = 512; $NumbersAt = 1024; $ScratchAt = 1152; $WAt = 1280; $ReadAt = 1792; $NormedAt = 2304; $SiluAt = 3840; $OnesAt = 5376; $RecordAt = 6912; [long]$EndAt = 7552; [long]$ParamsCopy = 8192
if ($RoomsAt + $Threads * $Room -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
$CachedK = 0; $CachedQ = 512; $CachedNumbers = 1024; $CachedScratch = 1152
[long]$Stacks = 4722688; $OutputBytes = $Stacks + $Threads * 8192
if ($EOut -ne 4096 -or $StateOut -ne $EOut + 1572864 -or $Stacks -ne $StateOut + 3145728) { throw 'New-RecallLibrary.ps1''s output has changed.' }

# ---- the first thread: its HVX context given up, four threads made and joined. r18 fast memory, r20 input, r21 tables' buffer, r23 record and output
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; & $write 23 44 0
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
# a thread's numbers at record + 3,072 + 64 w: fast memory, record, w, tables, input (as New-MlphalfLibrary.ps1 makes its threads)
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
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# ---- a thread. r0: its numbers. r16 the row, r17 the head, r18 the numbers (speed, shift, series, gains, SiLU's tables), r19 its work room, r20 input, r21 the group
# of three heads, r22 this row's bent, r23 output, r24 this head's table, r25 this row's fades, r26 a vector of work room, r27 512 times the group, r28 its tables
function Get-Times3 { & $imm 1 3; & $op @{Op = 'mpyi'; d = 1; s = 21; t = 1 } }    # r1 = 3 r21, the group's first head
# the place, in the thread's own stack (its bottom, far below anything the stack holds), of what is stored and then read one word at a time
function Get-Cached([int]$to, [int]$at) { & $ri 'lsr-i' $to 21 2; & $ri 'asl-i' $to $to 13; & $r3 'add' $to $to 23; & $place $to $to ($Stacks + $at) }
function Add-Copy([string]$name) {
    & $loop 384 $name
    foreach ($k in 0..3) { & $load $k 9 (128 * $k) }
    foreach ($k in 0..3) { & $store $k 10 (128 * $k) }
    & $more 9 512; & $more 10 512
    & $op @{Op = 'endloop0' }
}
$script:threadStep = $j.Count; & $label 'recall_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $read 23 16 4; & $read 20 16 16; & $read 2 16 0; & $read 3 16 8
& $imm 1 $TablesBytes; & $op @{Op = 'mpyi'; d = 1; s = 3; t = 1 }; & $r3 'add' 28 2 1
& $imm 1 $Room; & $op @{Op = 'mpyi'; d = 1; s = 3; t = 1 }; & $r3 'add' 1 2 1; & $place 19 1 $RoomsAt
& $op @{Op = 'asl-i'; d = 21; s = 3; i = 2 }
& $op @{Op = 'addi'; d = 1; s = 21; i = 4 }; & $place 2 19 $EndAt; & $write 2 0 1
Get-Cached 26 $CachedScratch
# the numbers into fast memory
# the numbers are read where they are: a scalar read of fast memory costs several times one of cacheable memory
& $read 18 16 12
# SiluTimes' second factor and record: 3 sets of 128, the value of 1 = 2^-23, its tables at 256
& $splat 0 0x40000000L; & $place 9 19 $OnesAt
& $loop 12 'ones'
& $store 0 9; & $more 9 128
& $op @{Op = 'endloop0' }
& $place 9 19 $RecordAt; & $imm 5 3; & $write 9 0 5; & $imm 5 (104 -shl 23); & $write 9 4 5; & $place 10 18 1024
foreach ($k in 0..2) { & $load $k 10 (128 * $k); & $store $k 9 (256 + 128 * $k) }

& $label 'group'
# its three tables come in
& $imm 1 $TablesBytes; & $op @{Op = 'mpyi'; d = 1; s = 21; t = 1 }; & $place 9 20 $StateIn; & $r3 'add' 9 9 1; & $op @{Op = 'addi'; d = 10; s = 28; i = 0 }
Add-Copy 'tables_in'
& $op @{Op = 'asl-i'; d = 27; s = 21; i = 9 }
& $op @{Op = 'imm'; d = 16; i = 0 }
& $label 'row'
& $imm 1 40960; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $r3 'add' 22 20 1
# ---- the key, then the query, once for the three heads (New-RecallLibrary.ps1's steps)
& $place 9 22 8192; & $r3 'add' 9 9 27
Add-Measure 14 15
Add-Sum 15 14 116; Add-InverseRoot; Add-Scale 14 133; Add-Split
& $place 6 19 $WAt; foreach ($k in 0..3) { & $load $k 6 (128 * $k) }
Add-Apply 0 4; Get-Cached 6 $CachedK; foreach ($k in 0..3) { & $store (4 + $k) 6 (128 * $k) }
& $r3 'add' 9 22 27
Add-Measure 14 15
Add-Sum 15 14 116; & $set 1 128.0; & $r3 'sfmpy' 0 0 1; Add-InverseRoot; Add-Scale 14 120; Add-Split
& $place 6 19 $WAt; foreach ($k in 0..3) { & $load $k 6 (128 * $k) }
Add-Apply 0 4; Get-Cached 6 $CachedQ; & $imm 7 16; foreach ($k in 0..3) { & $r3 'vasl-w' (4 + $k) (4 + $k) 7; & $store (4 + $k) 6 (128 * $k) }
Get-Times3; & $op @{Op = 'addi'; d = 17; s = 1; i = 0 }
& $label 'head'
# ---- d = 1 - exp(-speed softplus(fade + shift)); r9 = the fade's place
& $imm 1 192; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $ri 'asl-i' 2 17 2; & $r3 'add' 1 1 2; & $r3 'add' 25 20 1
& $place 9 25 $FadeAt; & $read 0 9 0
& $place 9 18 256; & $r3 'add' 9 9 2; & $read 1 9 0; & $imm 3 0; & $r3 'sfsub' 1 3 1; & $r3 'sfsub' 0 0 1
& $set 1 1.4426950408889634; & $r3 'sfmpy' 0 0 1
Add-Power
& $imm 1 0x3A800000; & $r3 'gtu' 0 1 0; & $op @{Op = 'jump-p'; u = 0; Label = 'small_t' }
& $set 1 -1.0; & $r3 'sfsub' 0 0 1
Add-Log 'f'
& $jump 'soft'
& $label 'small_t'
& $set 1 0.5; & $r3 'sfmpy' 1 0 1; & $set 2 1.0; & $r3 'sfsub' 1 2 1; & $r3 'sfmpy' 0 0 1
& $label 'soft'
& $ri 'asl-i' 2 17 2; & $r3 'add' 9 18 2; & $read 1 9 0; & $r3 'sfmpy' 0 1 0
& $imm 1 0x3C800000; & $r3 'gtu' 0 1 0; & $op @{Op = 'jump-p'; u = 0; Label = 'small_x' }
& $set 1 -1.4426950408889634; & $r3 'sfmpy' 0 0 1
Add-Power
& $set 1 1.0; & $r3 'sfsub' 0 1 0
& $jump 'lost'
& $label 'small_x'
& $set 1 (1.0 / 6.0); & $r3 'sfmpy' 1 0 1; & $set 2 0.5; & $r3 'sfsub' 1 2 1; & $r3 'sfmpy' 1 0 1; & $set 2 1.0; & $r3 'sfsub' 1 2 1; & $r3 'sfmpy' 0 0 1
& $label 'lost'
# d = m 2^(-15 - s): r10 = m 2^16, r11 = s
& $imm 1 0x007FFFFF; & $r3 'and' 10 0 1; & $imm 1 0x00800000; & $r3 'or' 10 10 1; & $ri 'lsr-i' 10 10 9
& $ri 'lsr-i' 3 0 23; & $imm 1 126; & $r3 'sub' 11 1 3; & $imm 1 31; & $r3 'min' 11 11 1
& $imm 1 126; & $r3 'gtu' 0 3 1; & $op @{Op = 'jump-p'; u = 0; Label = 'all_lost' }; & $jump 'some_lost'
& $label 'all_lost'; & $imm 10 32767; & $imm 11 0
& $label 'some_lost'
& $imm 1 0; & $r3 'eq' 0 3 1; & $op @{Op = 'jump-p'; u = 0; Label = 'none_lost' }; & $jump 'kept'
& $label 'none_lost'; & $imm 10 0
& $label 'kept'
& $ri 'asl-i' 10 10 16; Get-Cached 9 $CachedNumbers; & $write 9 0 10; & $write 9 4 11
# ---- g = 1 / (1 + exp(-rate)), as Q15
& $place 9 25 $RateAt; & $read 0 9 0; & $set 1 -1.4426950408889634; & $r3 'sfmpy' 0 0 1
Add-Power
& $set 1 -1.0; & $r3 'sfsub' 0 0 1
Add-Inverse
& $set 1 32768.0; & $r3 'sfmpy' 0 0 1; & $set 1 -0.5; & $r3 'sfsub' 0 0 1; & $r2 'conv-sf2w-chop' 0 0; & $imm 1 32767; & $r3 'min' 0 0 1; & $ri 'asl-i' 0 0 16
Get-Cached 9 $CachedNumbers; & $write 9 8 0
# ---- fade the table and look the key up: four vectors with registers of their own, so that the packets overlap
Get-Times3; & $r3 'sub' 1 17 1; & $ri 'asl-i' 1 1 16; & $r3 'add' 24 28 1
Get-Cached 9 $CachedNumbers; & $read 1 9 0; & $r2 'vsplat' 30 1; & $read 6 9 4
foreach ($k in 8..11) { & $r3 'vxor' $k $k $k }
Get-Cached 1 $CachedK; & $ri 'addi' 2 24 0
& $loop 128 'look'
& $read 3 1 0; & $more 1 4; & $r2 'vsplat' 31 3
foreach ($c in 0..3) { & $load $c 2 (128 * $c) }
foreach ($c in 0..3) { & $r3 'vmpyo-w-h-rnd' (4 + $c) $c 30; & $r3 'vasr-w' (4 + $c) (4 + $c) 6; & $r3 'vsub-w' $c $c (4 + $c); & $store $c 2 (128 * $c); & $r3 'vmpyo-w-h-rnd' (20 + $c) $c 31; & $r3 'vadd-w' (8 + $c) (8 + $c) (20 + $c) }
& $more 2 512
& $op @{Op = 'endloop0' }
# ---- what is missing, halved: ((v >> 1) - found) g
& $ri 'asl-i' 1 17 9; & $place 9 22 16384; & $r3 'add' 9 9 1; & $imm 7 1
Get-Cached 10 $CachedNumbers; & $read 1 10 8; & $r2 'vsplat' 29 1
foreach ($c in 0..3) { & $load $c 9 (128 * $c); & $r3 'vasr-w' $c $c 7; & $r3 'vsub-w' $c $c (8 + $c); & $r3 'vmpyo-w-h-rnd' (12 + $c) $c 29 }
# ---- write it and read with the query
foreach ($k in 16..19) { & $r3 'vxor' $k $k $k }
Get-Cached 1 $CachedK; Get-Cached 5 $CachedQ; & $ri 'addi' 2 24 0; & $imm 6 2; & $imm 7 13
& $loop 128 'write'
& $read 3 1 0; & $more 1 4; & $r2 'vsplat' 31 3; & $read 3 5 0; & $more 5 4; & $r2 'vsplat' 30 3
foreach ($c in 0..3) { & $load $c 2 (128 * $c) }
foreach ($c in 0..3) { & $r3 'vmpyo-w-h-rnd' (4 + $c) (12 + $c) 31; & $r3 'vasl-w' (4 + $c) (4 + $c) 6; & $r3 'vmpye-w-uh' (20 + $c) (12 + $c) 31; & $r3 'vasr-w' (20 + $c) (20 + $c) 7; & $r3 'vadd-w' $c $c (4 + $c); & $r3 'vadd-w' $c $c (20 + $c); & $store $c 2 (128 * $c); & $r3 'vmpyo-w-h-rnd' (24 + $c) $c 30; & $r3 'vadd-w' (16 + $c) (16 + $c) (24 + $c) }
& $more 2 512
& $op @{Op = 'endloop0' }
# ---- the norm of what was read, times its gains
& $place 9 19 $ReadAt; foreach ($k in 0..3) { & $store (16 + $k) 9 (128 * $k) }
Add-Measure 14 15
Add-Sum 15 14 105; Add-InverseRoot; Add-Scale 14 127; Add-Split
& $place 6 19 $WAt; & $place 9 18 512; & $imm 7 16
foreach ($k in 0..3) { & $load $k 6 (128 * $k); & $load (4 + $k) 9 (128 * $k); & $r3 'vasl-w' (4 + $k) (4 + $k) 7; & $r3 'vmpyo-w-h-rnd' (4 + $k) $k (4 + $k) }
Add-Apply 4 8
Get-Times3; & $r3 'sub' 1 17 1; & $ri 'asl-i' 1 1 9; & $place 6 19 $NormedAt; & $r3 'add' 6 6 1; foreach ($k in 0..3) { & $store (8 + $k) 6 (128 * $k) }
& $more 17 1; Get-Times3; & $more 1 3; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'head' }
# ---- SiLU(side) of the three heads, PSC's kernel: r0 in, r1 the 2^30s, r2 its record, r3 out
& $imm 1 24576; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $r3 'add' 1 1 27; & $r3 'add' 1 1 27; & $r3 'add' 1 1 27; & $place 0 20 $SideAt; & $r3 'add' 0 0 1
& $place 1 19 $OnesAt; & $place 2 19 $RecordAt; & $place 3 19 $SiluAt
& $label 'hook_silu'
[hashtable[]]$steps = [GateKernels]::SiluTimes('recall_silu'); foreach ($step_ in $steps[7..($steps.Length - 8)]) { & $op $step_ }
& $label 'hook_silu_end'
# ---- e = normed x SiLU(side) / 2^31, by the second factor's two halves
& $imm 1 24576; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $r3 'add' 1 1 27; & $r3 'add' 1 1 27; & $r3 'add' 1 1 27; & $place 11 23 $EOut; & $r3 'add' 11 11 1
& $place 9 19 $NormedAt; & $place 10 19 $SiluAt; & $imm 7 15
& $loop 3 'gate'
foreach ($k in 0..3) { & $load (4 * $k) 9 (128 * $k); & $load (4 * $k + 1) 10 (128 * $k) }
foreach ($k in 0..3) { $v_ = 4 * $k; & $r3 'vmpyo-w-h-rnd' ($v_ + 2) $v_ ($v_ + 1); & $r3 'vmpye-w-uh' ($v_ + 3) $v_ ($v_ + 1); & $r3 'vasr-w' ($v_ + 3) ($v_ + 3) 7; & $r3 'vadd-w' ($v_ + 2) ($v_ + 2) ($v_ + 3); & $store ($v_ + 2) 11 (128 * $k) }
& $more 9 512; & $more 10 512; & $more 11 512
& $op @{Op = 'endloop0' }
& $more 16 1
& $label 'hook_rows'
& $imm 1 64; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
# the three tables go out
& $imm 1 $TablesBytes; & $op @{Op = 'mpyi'; d = 1; s = 21; t = 1 }; & $place 10 23 $StateOut; & $r3 'add' 10 10 1; & $op @{Op = 'addi'; d = 9; s = 28; i = 0 }
Add-Copy 'tables_out'
& $label 'hook_group_end'
& $more 21 1; & $place 2 19 $EndAt; & $read 1 2 0; & $op @{Op = 'gtu'; d = 0; s = 1; t = 21 }; & $op @{Op = 'jump-p'; u = 0; Label = 'group' }
& $op @{Op = 'syncht' }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'syncht' }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'got-call'; Import = 'qurt_thread_exit'; d = 14 }

# the threads' loop bodies in packets (PSC's planner), as New-MlphalfLibrary.ps1 does for its row threads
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

$layout = [ordered]@{ Tiles = 1; InputBytes = 7364608; WeightBytes = 8192; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$at = $front.IndexOf($j[$script:threadStep]); $pcs = @(foreach ($n in $script:pcSteps) { $front.IndexOf($j[$n]) })
if ($at -lt 0 -or $pcs -contains -1) { throw 'The wrapper changed the job steps.' }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_recallfour_skel.so', 'bg_recallfour_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)) }
$made = Build
[long[]]$deltas = foreach ($pc in $pcs) { [long]$made.Layout.At[$at] - [long]$made.Layout.At[$pc] }
foreach ($w in 0..($Threads - 1)) { $front[$front.IndexOf($j[$script:loSteps[$w]])].i = $deltas[$w] -band 65535; $front[$front.IndexOf($j[$script:hiSteps[$w]])].i = ($deltas[$w] -shr 16) -band 65535 }
$made = Build; foreach ($w in 0..($Threads - 1)) { if ([long]$made.Layout.At[$at] - [long]$made.Layout.At[$pcs[$w]] -ne $deltas[$w]) { throw 'The layout moved.' } }
[IO.File]::WriteAllBytes("$Out/libbg_recallfour_skel.so", [byte[]]$made.Bytes)
"Recallfour Library SHA256=$((Get-FileHash "$Out/libbg_recallfour_skel.so").Hash) Bytes=$($made.Bytes.Length) VtcmUsed=$($RoomsAt + $Threads * $Room) PackedLoops=$packedLoops PscSHA256=$($script:Psc.SHA256)"
