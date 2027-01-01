#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the recurrence over 64 rows: the keys' and queries' norms, the 48 tables' fade, look-up and write, the read, its norm and the gate.
NOT RUN on a phone.
.DESCRIPTION
Experiment only. PSC emits everything; SiLU(side) is PSC's [GateKernels]::SiluTimes with its second factor at 2^30. One vector thread, no fast memory: it is there to
be right, and says nothing about speed. The steps are Recall.Arithmetic.ps1's: fixed point for the tables and vectors, single precision scalar multiplies and
subtractions for the numbers a row and a table have.

Buffers: 1: the bent rows (64 x 10,240), the side rows (64 x 6,144), the fades and the rates (64 x 48 each), the 48 tables (128 x 128 each). 2: a 4,096-byte header,
then speed, shift, the series, the gains and SiLU's tables. 3: unused. 4: record (0, 8 first and last tick, 44 done), from 4,096 the gated rows, then the 48 tables,
then work room.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608,
    # give New-ChainLibrary.ps1 the job's steps and build nothing; where it wants the work room, out of the way of the parts after
    [switch]$Part, [long]$WorkAt = 0)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out; . (Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Folds.ps1')
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$r2 = { param([string]$o, [int]$d, [int]$s) & $op @{Op = $o; d = $d; s = $s } }
$ri = { param([string]$o, [int]$d, [int]$s, [int]$i) & $op @{Op = $o; d = $d; s = $s; i = $i } }
$load = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vload'; d = $v; s = $at; Offset = $offset } }
$store = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vstore'; t = $v; s = $at; Offset = $offset } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$splat = { param([int]$v, [long]$value) & $imm 8 $value; & $op @{Op = 'vsplat'; d = $v; s = 8 } }
$set = { param([int]$r, [double]$value) & $imm $r ([BitConverter]::SingleToUInt32Bits([float]$value)) }
$loop = { param([int]$times, [string]$name) & $imm 4 $times; & $op @{Op = 'loop0-r'; s = 4; Label = $name }; & $label $name }
[long]$YAt = 0; [long]$SideAt = 2621440; [long]$FadeAt = 4194304; [long]$RateAt = 4206592; [long]$StateIn = 4218880
[long]$EOut = 4096; [long]$StateOut = 1576960; [long]$Work = $WorkAt ? $WorkAt : 4722688
[long]$KAt = 0; [long]$QAt = 512; [long]$NumbersAt = 1024; [long]$NormedAt = 1280; [long]$SiluAt = 25856; [long]$RecordAt = 50432; [long]$OnesAt = 51456
[long]$WAt = 76032; [long]$ScratchAt = 76544; [long]$RecAt = 76672; [long]$ReadAt = 77184; [long]$OutputBytes = $Work + 77696

# ---- the scalar functions: in and out in r0. Inverse uses r1 to r3, InverseRoot r1 to r4, Power r1 to r5, Log r10 to r13 and Inverse
function Add-Inverse {
    & $imm 1 0x7EF311C3L; & $r3 'sub' 1 1 0; & $set 3 2.0
    foreach ($n in 1..4) { & $r3 'sfmpy' 2 0 1; & $r3 'sfsub' 2 3 2; & $r3 'sfmpy' 1 1 2 }
    & $ri 'addi' 0 1 0
}
function Add-InverseRoot {
    & $ri 'lsr-i' 2 0 1; & $imm 1 0x5F3759DFL; & $r3 'sub' 1 1 2; & $set 4 0.5; & $r3 'sfmpy' 2 0 4; & $set 4 1.5
    foreach ($n in 1..3) { & $r3 'sfmpy' 3 2 1; & $r3 'sfmpy' 3 3 1; & $r3 'sfsub' 3 4 3; & $r3 'sfmpy' 1 1 3 }
    & $ri 'addi' 0 1 0
}
# r = r0 - float(n), n the floor of r0; the series from the seventh power down (a + b is a - (0 - b)); n, kept within 126, into the exponent
function Add-Power {
    & $set 2 -1024.0; & $r3 'sfsub' 1 0 2; & $r2 'conv-sf2w-chop' 1 1; & $more 1 -1024
    & $r2 'conv-w2sf' 2 1; & $r3 'sfsub' 0 0 2
    & $place 3 18 448; & $read 2 3 28; & $imm 5 0
    foreach ($k in 6..0) { & $r3 'sfmpy' 2 2 0; & $read 4 3 (4 * $k); & $r3 'sfsub' 4 5 4; & $r3 'sfsub' 2 2 4 }
    & $imm 3 126; & $r3 'min' 1 1 3; & $imm 3 -126; & $r3 'max' 1 1 3; & $ri 'asl-i' 1 1 23; & $r3 'add' 0 2 1
}
function Add-Log([string]$n) {
    & $ri 'lsr-i' 10 0 23; & $more 10 -127; & $imm 1 0x007FFFFF; & $r3 'and' 11 0 1; & $imm 1 0x3F800000; & $r3 'or' 11 11 1
    & $imm 1 0x3FB504F3; & $r3 'gtu' 0 11 1; & $op @{Op = 'jump-p'; u = 0; Label = "halve$n" }; & $jump "halved$n"
    & $label "halve$n"; & $imm 1 -8388608; & $r3 'add' 11 11 1; & $more 10 1
    & $label "halved$n"
    # z = (m - 1) / (m + 1)
    & $set 1 -1.0; & $r3 'sfsub' 0 11 1; Add-Inverse; & $set 1 1.0; & $r3 'sfsub' 1 11 1; & $r3 'sfmpy' 12 1 0
    & $r3 'sfmpy' 13 12 12
    & $set 0 (1.0 / 9.0)
    foreach ($term in (1.0 / 7.0), (1.0 / 5.0), (1.0 / 3.0), 1.0) { & $r3 'sfmpy' 0 0 13; & $set 1 (0.0 - $term); & $r3 'sfsub' 0 0 1 }
    # e ln 2 + 2 z p
    & $imm 1 0; & $r3 'sfsub' 1 1 12; & $r3 'sfsub' 1 12 1; & $r3 'sfmpy' 0 1 0
    & $r2 'conv-w2sf' 10 10; & $set 1 0.6931471805599453; & $r3 'sfmpy' 10 10 1
    & $imm 1 0; & $r3 'sfsub' 1 1 0; & $r3 'sfsub' 0 10 1
}
# the largest of the 128 numbers at r9, brought to 2^29 or more: w at the work room's place, p into r{p}, the sum of u h / 2^15 into r{s}
function Add-Measure([int]$p, [int]$s) {
    foreach ($k in 0..3) { & $load $k 9 (128 * $k); & $op @{Op = 'vabs-w'; d = (4 + $k); s = $k } }
    & $r3 'vmax-w' 24 4 5; & $r3 'vmax-w' 24 24 6; & $r3 'vmax-w' 24 24 7; Get-One 'vmax-w' 5
    & $imm 6 1; & $r3 'max' 5 5 6; & $r2 'conv-w2sf' 5 5; & $ri 'lsr-i' 5 5 23; & $imm 6 156; & $r3 'sub' $p 6 5; & $imm 6 0; & $r3 'max' $p $p 6
    & $place 6 19 $WAt; & $imm 5 3; & $splat 9 32768; & $r3 'vxor' 24 24 24
    foreach ($k in 0..3) { & $r3 'vasl-w' $k $k $p; & $store $k 6 (128 * $k); & $r3 'vasr-w' $k $k 5; & $r3 'vadd-w' (4 + $k) $k 9; & $r3 'vmpyo-w-h-rnd' 4 $k (4 + $k); & $r3 'vadd-w' 24 24 4 }
    Get-One 'vadd-w' $s
}
# v24's 32 words into lane 0 by 'vmax-w' or 'vadd-w', and into r{d}; r7 is lost
function Get-One([string]$how, [int]$d) {
    foreach ($n in 64, 32, 16, 8, 4) {
        if ($n -lt 8) { & $op @{Op = 'valign-imm'; d = 21; s = 24; t = 24; i = $n } } else { & $imm 7 $n; & $op @{Op = 'valign'; d = 21; s = 24; t = 24; r = 7 } }
        & $r3 $how 24 24 21
    }
    & $store 24 26; & $read $d 26 0
}
# f = m 2^(e - 14) from the float in r0: m 2^16 into v30, -(e + 1) kept within 0 and 31 into r12, e + 1 where above 0 into r13
function Add-Split {
    & $imm 1 0x007FFFFF; & $r3 'and' 2 0 1; & $imm 1 0x00800000; & $r3 'or' 2 2 1; & $ri 'lsr-i' 2 2 9; & $ri 'asl-i' 2 2 16; & $r2 'vsplat' 30 2
    & $ri 'lsr-i' 3 0 23; & $more 3 -126; & $imm 1 0; & $r3 'sub' 12 1 3; & $r3 'max' 12 12 1; & $imm 2 31; & $r3 'min' 12 12 2; & $r3 'max' 13 3 1
}
# v{from}.. times v30 into v{to}.., down by r12 and up by r13
function Add-Apply([int]$from, [int]$to) { foreach ($k in 0..3) { & $r3 'vmpyo-w-h-rnd' ($to + $k) ($from + $k) 30; & $r3 'vasr-w' ($to + $k) ($to + $k) 12; & $r3 'vasl-w' ($to + $k) ($to + $k) 13 } }
# 2^(r{k} - 127) as a float into r1, then 1e-6 added: sum = float(s) 2^(top - 127 - 2 p) + 1e-6 into r0
function Add-Sum([int]$s, [int]$p, [int]$top) {
    & $r2 'conv-w2sf' 0 $s; & $ri 'asl-i' 1 $p 1; & $imm 2 $top; & $r3 'sub' 1 2 1; & $ri 'asl-i' 1 1 23; & $r3 'sfmpy' 0 0 1; & $set 1 -1e-6; & $r3 'sfsub' 0 0 1
}
# r0 times 2^(top - 127 - p)
function Add-Scale([int]$p, [int]$top) { & $imm 2 $top; & $r3 'sub' 1 2 $p; & $ri 'asl-i' 1 1 23; & $r3 'sfmpy' 0 0 1 }

# r16 the row, r17 the table, r18 the numbers, r19 the work room, r22 this row's bent, r23 the record, r24 this table's state, r25 this row's fades, r26 a vector of work
# room, r27 s or p kept over a function
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }; $first = $j.Count
& $place 18 21 4096; & $place 19 23 $Work; & $place 26 19 $ScratchAt
# the tables come in, are changed where they go out
& $place 9 20 $StateIn; & $place 10 23 $StateOut
& $loop 24576 'copy'
& $load 0 9; & $store 0 10; & $more 9 128; & $more 10 128
& $op @{Op = 'endloop0' }
# SiluTimes' second factor and record: 48 sets of 128, the value of 1 = 2^-23, its tables at 256
& $splat 0 0x40000000L; & $place 9 19 $OnesAt
& $loop 192 'ones'
& $store 0 9; & $more 9 128
& $op @{Op = 'endloop0' }
& $place 9 19 $RecordAt; & $imm 5 48; & $write 9 0 5; & $imm 5 (104 -shl 23); & $write 9 4 5; & $place 10 18 1024
foreach ($k in 0..2) { & $load $k 10 (128 * $k); & $store $k 9 (256 + 128 * $k) }
& $op @{Op = 'imm'; d = 16; i = 0 }
& $label 'row'
& $imm 1 40960; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $r3 'add' 22 20 1
& $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'table'
# r9 = the key's place, qh = h / 3 as (h 171) >> 9
& $imm 1 171; & $op @{Op = 'mpyi'; d = 1; s = 17; t = 1 }; & $ri 'lsr-i' 1 1 9; & $ri 'asl-i' 27 1 9
& $place 9 22 8192; & $r3 'add' 9 9 27
Add-Measure 14 15
Add-Sum 15 14 116; Add-InverseRoot; Add-Scale 14 133; Add-Split
& $place 6 19 $WAt; foreach ($k in 0..3) { & $load $k 6 (128 * $k) }
Add-Apply 0 4; & $place 6 19 $KAt; foreach ($k in 0..3) { & $store (4 + $k) 6 (128 * $k) }
& $r3 'add' 9 22 27
Add-Measure 14 15
Add-Sum 15 14 116; & $set 1 128.0; & $r3 'sfmpy' 0 0 1; Add-InverseRoot; Add-Scale 14 120; Add-Split
& $place 6 19 $WAt; foreach ($k in 0..3) { & $load $k 6 (128 * $k) }
Add-Apply 0 4; & $place 6 19 $QAt; & $imm 7 16; foreach ($k in 0..3) { & $r3 'vasl-w' (4 + $k) (4 + $k) 7; & $store (4 + $k) 6 (128 * $k) }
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
& $ri 'asl-i' 10 10 16; & $place 9 19 $NumbersAt; & $write 9 0 10; & $write 9 4 11
# ---- g = 1 / (1 + exp(-rate)), as Q15
& $place 9 25 $RateAt; & $read 0 9 0; & $set 1 -1.4426950408889634; & $r3 'sfmpy' 0 0 1
Add-Power
& $set 1 -1.0; & $r3 'sfsub' 0 0 1
Add-Inverse
& $set 1 32768.0; & $r3 'sfmpy' 0 0 1; & $set 1 -0.5; & $r3 'sfsub' 0 0 1; & $r2 'conv-sf2w-chop' 0 0; & $imm 1 32767; & $r3 'min' 0 0 1; & $ri 'asl-i' 0 0 16
& $place 9 19 $NumbersAt; & $write 9 8 0
# ---- fade the table and look the key up
& $imm 1 65536; & $op @{Op = 'mpyi'; d = 1; s = 17; t = 1 }; & $place 24 23 $StateOut; & $r3 'add' 24 24 1
& $place 9 19 $NumbersAt; & $read 1 9 0; & $r2 'vsplat' 30 1; & $read 6 9 4
foreach ($k in 8..11) { & $r3 'vxor' $k $k $k }
& $place 1 19 $KAt; & $ri 'addi' 2 24 0
& $loop 128 'look'
& $read 3 1 0; & $more 1 4; & $r2 'vsplat' 31 3
foreach ($c in 0..3) { & $load 0 2; & $r3 'vmpyo-w-h-rnd' 1 0 30; & $r3 'vasr-w' 1 1 6; & $r3 'vsub-w' 0 0 1; & $store 0 2; & $r3 'vmpyo-w-h-rnd' 2 0 31; & $r3 'vadd-w' (8 + $c) (8 + $c) 2; & $more 2 128 }
& $op @{Op = 'endloop0' }
# ---- what is missing, halved: ((v >> 1) - found) g
& $ri 'asl-i' 1 17 9; & $place 9 22 16384; & $r3 'add' 9 9 1; & $imm 7 1
& $place 10 19 $NumbersAt; & $read 1 10 8; & $r2 'vsplat' 29 1
foreach ($c in 0..3) { & $load 0 9 (128 * $c); & $r3 'vasr-w' 0 0 7; & $r3 'vsub-w' 0 0 (8 + $c); & $r3 'vmpyo-w-h-rnd' (12 + $c) 0 29 }
# ---- write it and read with the query
foreach ($k in 16..19) { & $r3 'vxor' $k $k $k }
& $place 1 19 $KAt; & $place 5 19 $QAt; & $ri 'addi' 2 24 0; & $imm 6 2; & $imm 7 13
& $loop 128 'write'
& $read 3 1 0; & $more 1 4; & $r2 'vsplat' 31 3; & $read 3 5 0; & $more 5 4; & $r2 'vsplat' 30 3
foreach ($c in 0..3) { & $load 0 2; & $r3 'vmpyo-w-h-rnd' 1 (12 + $c) 31; & $r3 'vasl-w' 1 1 6; & $r3 'vmpye-w-uh' 2 (12 + $c) 31; & $r3 'vasr-w' 2 2 7; & $r3 'vadd-w' 0 0 1; & $r3 'vadd-w' 0 0 2; & $store 0 2; & $r3 'vmpyo-w-h-rnd' 3 0 30; & $r3 'vadd-w' (16 + $c) (16 + $c) 3; & $more 2 128 }
& $op @{Op = 'endloop0' }
# ---- the norm of what was read, times its gains
& $place 9 19 $ReadAt; foreach ($k in 0..3) { & $store (16 + $k) 9 (128 * $k) }
Add-Measure 14 15
Add-Sum 15 14 105; Add-InverseRoot; Add-Scale 14 127; Add-Split
& $place 6 19 $WAt; & $place 9 18 512; & $imm 7 16
foreach ($k in 0..3) { & $load $k 6 (128 * $k); & $load (4 + $k) 9 (128 * $k); & $r3 'vasl-w' (4 + $k) (4 + $k) 7; & $r3 'vmpyo-w-h-rnd' (4 + $k) $k (4 + $k) }
Add-Apply 4 8
& $ri 'asl-i' 1 17 9; & $place 6 19 $NormedAt; & $r3 'add' 6 6 1; foreach ($k in 0..3) { & $store (8 + $k) 6 (128 * $k) }
& $more 17 1; & $imm 1 48; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'table' }
# ---- SiLU(side), PSC's kernel: r0 in, r1 the 2^30s, r2 its record, r3 out
& $imm 1 24576; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $place 0 20 $SideAt; & $r3 'add' 0 0 1; & $place 1 19 $OnesAt; & $place 2 19 $RecordAt; & $place 3 19 $SiluAt
[hashtable[]]$steps = [GateKernels]::SiluTimes('recall_silu'); foreach ($step_ in $steps[7..($steps.Length - 8)]) { & $op $step_ }
# ---- e = normed x SiLU(side) / 2^31, by the second factor's two halves
& $imm 1 24576; & $op @{Op = 'mpyi'; d = 1; s = 16; t = 1 }; & $place 11 23 $EOut; & $r3 'add' 11 11 1
& $place 9 19 $NormedAt; & $place 10 19 $SiluAt; & $imm 7 15
& $loop 192 'gate'
& $load 0 9; & $load 1 10; & $r3 'vmpyo-w-h-rnd' 2 0 1; & $r3 'vmpye-w-uh' 3 0 1; & $r3 'vasr-w' 3 3 7; & $r3 'vadd-w' 2 2 3; & $store 2 11; & $more 9 128; & $more 10 128; & $more 11 128
& $op @{Op = 'endloop0' }
& $more 16 1; & $imm 1 64; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
# New-ChainLibrary.ps1 takes the steps between entry and timing
if ($Part) { return , $j.GetRange($first, $j.Count - $first).ToArray() }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$layout = [ordered]@{ Tiles = 1; InputBytes = 7364608; WeightBytes = 8192; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_recall_skel.so', 'bg_recall_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_recall_skel.so", [byte[]]$made.Bytes)
"Recall Library SHA256=$((Get-FileHash "$Out/libbg_recall_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"
