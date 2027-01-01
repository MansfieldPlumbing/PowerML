#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of down_proj in one call: 17 slices of 1,024 inputs over 5,120 outputs, each slice's exact sum shifted right with rounding and added into
an int32 that saturates, the saturated additions counted.

.DESCRIPTION
Experiment only; not part of PowerML.ps1. NOT RUN on a phone, and its fold threads' steps not run anywhere. PSC emits everything. The matrix pass is
New-JoinedLibrary.ps1's over 2,720 tiles (17 slices of 160, 32 depth each), the fold PSC's FoldPlanes (64 bytes a group), and behind it a thread's 16 rows are shifted,
added and counted. RingStream.Check.Host.ps1 runs it (Invoke-RingStream.ps1 -Check) on New-DownloopFixture.ps1's files.
The buffers: 1: the activations, 65,536 bytes a slice. 2, from 4,096: column tables (4,096), at 8,192 the shift (1 to 8) and the sums' start value, from 8,320 the fold
tables (640 a tile, all slices), then the weights (8,192 a tile), both in call order. 4: record (0 and 8 ticks, 44 done), from 4,096 the sums (160 tiles of 64 rows of
32 int32), then 32 saturation counts by output modulo 32, then stacks.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
$kernels = Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Folds.ps1'; if (!(Test-Path -LiteralPath $kernels)) { throw 'This PSC has no Folds.ps1.' }
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out; . $kernels

[int]$Slices = 17; [int]$SliceTiles = 160; [int]$Tiles = $Slices * $SliceTiles; [int]$Depth = 32; [int]$FoldThreads = 4; [string]$LibraryName = 'downloop'
[int]$groups = $Depth / 4; [int]$tileWeights = 256 * $Depth; [int]$sliceActs = 2048 * $Depth; [int]$planeBytes = 4096 * $groups; [int]$tableBytes = 64 * $groups + 128
[int]$sumBytes = $SliceTiles * 8192; [long]$TableTotal = $Tiles * $tableBytes
# fast memory: the weights ring at 0 (two places), then
[long]$ColsAt = 16384; [long]$PlanesAt = 20480; [long]$ScratchAt = 86016; [long]$CountAt = 94208; [long]$SumAt = 131072; [long]$ActsAt = $SumAt + $sumBytes; [long]$TablesAt = $ActsAt + $Slices * $sliceActs
if ($TablesAt + $TableTotal -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
# buffer 2
[long]$ParamsAt = 8192; [long]$TablesFrom = 8320; [long]$WeightsAt = $TablesFrom + $TableTotal
[long]$CountOut = 4096 + $sumBytes; [long]$Stacks = $CountOut + 128; [long]$OutputBytes = $Stacks + 32768
$layout = [ordered]@{ Tiles = 1; InputBytes = $Slices * $sliceActs; WeightBytes = $WeightsAt + [long]$Tiles * $tileWeights; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
# a kernel's steps between its own Enter and Leave: a kernel only takes r0 to r15
function Add-Kernel([hashtable[]]$Steps) { foreach ($step_ in $Steps[7..($Steps.Length - 8)]) { & $op $step_ } }
# ---- the first thread. r14, r15 clocks; r16 the mode; r17 tile; r18 fast memory, r20 activations, r21 weights buffer, r22 column tables, r23 record; r25 a clock.
$script:labels = 0
$send = {
    $n = $script:labels++
    & $op @{Op = 'imm'; d = 4; i = 3 }; & $op @{Op = 'and'; d = 4; s = 1; t = 4 }; & $op @{Op = 'asl-i'; d = 4; s = 4; i = 6 }; & $op @{Op = 'add'; d = 4; s = 4; t = 23 }; & $op @{Op = 'addi'; d = 4; s = 4; i = 2048 }
    & $op @{Op = 'imm'; d = 5; i = 0 }; & $write 4 0 5; & $imm 5 0x30000000L; & $op @{Op = 'or'; d = 5; s = 5; t = 6 }; & $write 4 4 5; & $write 4 8 2; & $write 4 12 3; & $op @{Op = 'dccleana'; s = 4 }; & $op @{Op = 'syncht' }; & $op @{Op = 'release-at'; s = 4 }
    & $read 5 23 256; & $when 5 1 "link_$n"; & $op @{Op = 'dmstart'; s = 4 }; & $op @{Op = 'imm'; d = 5; i = 1 }; & $write 23 256 5; & $jump "sent_$n"
    & $label "link_$n"; & $read 5 23 260; & $op @{Op = 'dmlink'; s = 5; t = 4 }; & $op @{Op = 'dmpoll'; d = 0 }; & $label "sent_$n"; & $write 23 260 4
}
$wait = {
    $n = $script:labels++
    & $op @{Op = 'imm'; d = 4; i = 3 }; & $op @{Op = 'and'; d = 4; s = 1; t = 4 }; & $op @{Op = 'asl-i'; d = 4; s = 4; i = 6 }; & $op @{Op = 'add'; d = 4; s = 4; t = 23 }; & $op @{Op = 'addi'; d = 4; s = 4; i = 2048 }; & $imm 7 16777216
    & $label "look_$n"; & $op @{Op = 'dmpoll'; d = 0 }; & $op @{Op = 'dcinva'; s = 4 }; & $op @{Op = 'syncht' }; & $read 2 4 4; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 31 }; & $when 2 1 "here_$n"
    & $op @{Op = 'addi'; d = 7; s = 7; i = -1 }; & $when 7 0 "lost_$n"; & $op @{Op = 'pause'; i = 8 }; & $jump "look_$n"
    & $label "lost_$n"; & $op @{Op = 'imm'; d = 1; i = 1 }; & $write 23 176 1; & $label "here_$n"
}
$from = { & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'addi'; d = 25; s = 14; i = 0 } }
$to = { param([int]$at) & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 23 $at; & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 23 $at 15 }
$next = { & $read 1 23 160; & $op @{Op = 'addi'; d = 5; s = 1; i = 1 }; & $write 23 160 5 }
# spin until word $at of the record is above r{d} (signed values stay small); $by is added to it first. r2, r3, r7 are lost
$above = { param([int]$at, [int]$d, [int]$by, [int]$lostAt, [int]$record = 23)
    $n = $script:labels++
    & $imm 7 33554432; & $label "spin_$n"; & $read 2 $record $at; if ($by) { & $op @{Op = 'addi'; d = 2; s = 2; i = $by } }
    & $op @{Op = 'gtu'; d = 0; s = 2; t = $d }; & $op @{Op = 'jump-p'; u = 0; Label = "spun_$n" }
    & $op @{Op = 'addi'; d = 7; s = 7; i = -1 }; & $when 7 0 "gave_$n"; & $op @{Op = 'pause'; i = 8 }; & $jump "spin_$n"
    & $label "gave_$n"; & $op @{Op = 'imm'; d = 3; i = 1 }; & $write $record $lostAt 3; & $label "spun_$n"
}

& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; foreach ($o in 44, 112, 116, 120, 124, 128, 132, 136, 160, 176, 256, 260, 512, 1280, 1408, 1536, 1664) { & $write 23 $o 0 }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
# r16 the shift, r19 the sums' start value
& $place 1 21 $ParamsAt; & $read 16 1 0; & $read 19 1 4
# each fold thread's numbers at record + 3,072 + 64 w: fast memory, record, w, shift, start value, its counter
$script:pcSteps = @(); $script:loSteps = @(); $script:hiSteps = @()
foreach ($w in 0..($FoldThreads - 1)) {
    & $place 1 23 (3072 + 64 * $w); & $write 1 0 18; & $write 1 4 23; & $imm 5 $w; & $write 1 8 5; & $write 1 12 16; & $write 1 16 19
    & $place 5 23 (1280 + 128 * $w); & $write 1 20 5
    & $place 6 23 (832 + 32 * $w); & $op @{Op = 'imm'; d = 5; i = 0 }; foreach ($o in 0, 4, 8, 12) { & $write 6 $o 5 }
    & $imm 5 0x007F0000L; & $write 6 16 5; & $imm 5 0xFFFEFF00L; & $write 6 20 5; & $imm 5 8192; & $write 6 24 5; & $place 5 23 ($Stacks + 8192 * $w); & $write 6 28 5
    & $op @{Op = 'syncht' }
    & $place 0 23 (768 + 4 * $w); & $op @{Op = 'addi'; d = 1; s = 6; i = 0 }; & $place 3 23 (3072 + 64 * $w)
    $script:pcSteps += $j.Count; & $op @{Op = 'add-pc'; d = 2; i = 0 }; $script:loSteps += $j.Count; & $op @{Op = 'lo'; x = 15; i = 0 }; $script:hiSteps += $j.Count; & $op @{Op = 'hi'; x = 15; i = 0 }; & $op @{Op = 'add'; d = 2; s = 2; t = 15 }
    & $op @{Op = 'got-call'; Import = 'qurt_thread_create'; d = 14 }
}
& $from
# into fast memory: column tables, every fold table, every slice's activations; then the first tile's weights
& $place 2 21 4096; & $place 3 18 $ColsAt; & $imm 6 4096; & $next; & $send
& $place 2 21 $TablesFrom; & $place 3 18 $TablesAt; & $imm 6 $TableTotal; & $next; & $send
& $op @{Op = 'addi'; d = 2; s = 20; i = 0 }; & $place 3 18 $ActsAt; & $imm 6 ($Slices * $sliceActs); & $next; & $send
& $place 2 21 $WeightsAt; & $place 3 18 0; & $imm 6 $tileWeights; & $next; & $write 23 144 1; & $send
& $op @{Op = 'upcycle'; d = 26 }
# r17 the tile, r24 the tile within its slice, r27 the slice's activations
& $op @{Op = 'imm'; d = 17; i = 0 }; & $op @{Op = 'imm'; d = 24; i = 0 }; & $place 27 18 $ActsAt
& $label 'tile'
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $read 1 5 144
& $from; & $wait
& $imm 1 1; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'first' }
& $to 116; & $jump 'have'
& $label 'first'; & $to 124
& $label 'have'
& $op @{Op = 'addi'; d = 8; s = 17; i = 1 }; & $imm 1 $Tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 8 }; & $op @{Op = 'jump-p'; u = 0; Label = 'ask' }; & $jump 'asked'
& $label 'ask'; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 2; s = 8; t = 5 }; & $place 1 21 $WeightsAt; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 3; s = 8; t = 5 }; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 3; s = 3; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 18 }
& $imm 6 $tileWeights; & $next; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 8; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $write 5 144 1; & $send
& $label 'asked'
# the place for this tile's planes is free when every fold thread has taken the tile two back
& $from; foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 17 2 176 }; & $to 120
& $from
& $op @{Op = 'addi'; d = 10; s = 27; i = 0 }; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 12; s = 17; t = 5 }; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 12; s = 12; t = 5 }; & $op @{Op = 'add'; d = 12; s = 12; t = 18 }
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 9; s = 17; t = 5 }; & $imm 5 $planeBytes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 18 $PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
& $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 4096; & $place 8 18 $ColsAt; & $imm 7 $groups
$script:emitted = 0
& $op @{Op = 'loop0-r'; s = 7; Label = 'groups' }; & $label 'groups'
& $op @{Op = 'mxclracc' }
foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; $script:emitted++; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 } }
& $op @{Op = 'imm'; d = 11; i = 0 }
foreach ($p in 0..1) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 5; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 5; t = 11 } }
& $op @{Op = 'add'; d = 9; s = 9; t = 4 }
& $op @{Op = 'endloop0' }
& $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $to 112
& $op @{Op = 'addi'; d = 5; s = 17; i = 1 }; & $op @{Op = 'syncht' }; & $write 23 512 5
# the next slice's activations after its 160th tile
& $op @{Op = 'addi'; d = 24; s = 24; i = 1 }; & $imm 1 $SliceTiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 24 }; & $op @{Op = 'jump-p'; u = 0; Label = 'same_slice' }
& $op @{Op = 'imm'; d = 24; i = 0 }; & $place 27 27 $sliceActs
& $label 'same_slice'
& $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $Tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'tile' }
& $op @{Op = 'dmwait'; d = 0 }
& $from; & $imm 17 ($Tiles - 1); foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 17 0 176 }; & $to 128
foreach ($w in 0..($FoldThreads - 1)) { & $op @{Op = 'load'; d = 0; s = 23; Offset = (768 + 4 * $w) }; & $place 1 23 788; & $op @{Op = 'got-call'; Import = 'qurt_thread_join'; d = 14 } }
& $place 0 23 4096; & $place 1 18 $SumAt; & $imm 2 $sumBytes; & $copy
# the four threads' counts, added lane by lane
& $place 6 18 $CountAt; & $place 7 23 $CountOut
foreach ($l in 0..31) {
    & $read 1 6 (4 * $l); foreach ($w in 1..($FoldThreads - 1)) { & $read 2 6 (128 * $w + 4 * $l); & $op @{Op = 'add'; d = 1; s = 1; t = 2 } }
    & $write 7 (4 * $l) 1
}
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'upcycle'; d = 2 }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'sub-d'; d = 2; s = 2; t = 26 }; & $op @{Op = 'store-d'; s = 23; t = 2; Offset = 104 }
& $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# ---- a fold thread. r0: its numbers. r16 them, r17 fast memory, r18 record, r19 w, r20 shift, r21 start value, r22 its counts, r23 tile, r24 its rows of the tile's
# sums, r25 the tile within its slice, r26 its counter, r27 room for a tile's N of its 16 rows
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$script:threadStep = $j.Count; & $label 'fold_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $read 17 16 0; & $read 18 16 4; & $read 19 16 8; & $read 20 16 12; & $read 21 16 16; & $read 26 16 20
& $op @{Op = 'asl-i'; d = 1; s = 19; i = 11 }; & $place 27 17 $ScratchAt; & $r3 'add' 27 27 1; & $place 24 17 $SumAt; & $r3 'add' 24 24 1
& $op @{Op = 'asl-i'; d = 1; s = 19; i = 7 }; & $place 22 17 $CountAt; & $r3 'add' 22 22 1
& $r3 'vxor' 0 0 0; & $op @{Op = 'vstore'; t = 0; s = 22; Offset = 0 }
# its 16 rows of every tile's sums start at the start value
& $op @{Op = 'vsplat'; d = 0; s = 21 }; & $op @{Op = 'addi'; d = 1; s = 24; i = 0 }; & $imm 2 $SliceTiles; & $imm 3 1024; & $imm 4 7168
& $op @{Op = 'loop0-r'; s = 2; Label = 'start' }; & $label 'start'
foreach ($half in 0, 1) { foreach ($k in 0..7) { & $op @{Op = 'vstore'; t = 0; s = 1; Offset = (128 * $k) } }; & $r3 'add' 1 1 $(if ($half) { 4 } else { 3 }) }
& $op @{Op = 'endloop0' }
& $op @{Op = 'imm'; d = 23; i = 0 }; & $op @{Op = 'imm'; d = 25; i = 0 }
& $label 'fold_tile'
& $above 512 23 0 176 18
# FoldPlanes: r0 p of the thread's first row, r1 the tile's table, r2 its seeds, r3 N, r4 groups, r5 sets of 16 rows
& $op @{Op = 'imm'; d = 5; i = 1 }; & $r3 'and' 0 23 5; & $op @{Op = 'asl-i'; d = 0; s = 0; i = 15 }; & $op @{Op = 'asl-i'; d = 1; s = 19; i = 9 }; & $r3 'add' 0 0 1; & $place 1 17 $PlanesAt; & $r3 'add' 0 0 1
& $imm 5 $tableBytes; & $r3 'mpyi' 1 23 5; & $place 2 17 $TablesAt; & $r3 'add' 1 1 2; & $op @{Op = 'addi'; d = 2; s = 1; i = (64 * $groups) }
& $op @{Op = 'addi'; d = 3; s = 27; i = 0 }; & $imm 4 $groups; & $imm 5 1
Add-Kernel ([FoldKernels]::FoldPlanes('down'))
# its 16 rows: v = (N >> shift) + ((N >> (shift - 1)) & 1); sum' = sum + v; where that overflows, the largest or smallest int32, by the sum's sign, and one more count
& $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $op @{Op = 'addi'; d = 2; s = 20; i = -1 }; & $imm 3 31
& $imm 5 1; & $op @{Op = 'vsplat'; d = 30; s = 5 }; & $imm 5 2147483647L; & $op @{Op = 'vsplat'; d = 29; s = 5 }; & $r3 'vxor' 31 31 31
& $op @{Op = 'addi'; d = 6; s = 27; i = 0 }; & $op @{Op = 'addi'; d = 7; s = 24; i = 0 }; & $op @{Op = 'vload'; d = 20; s = 22; Offset = 0 }; & $imm 9 16
& $op @{Op = 'loop0-r'; s = 9; Label = 'add_rows' }; & $label 'add_rows'
& $op @{Op = 'vload'; d = 0; s = 6; Offset = 0 }; & $op @{Op = 'vload'; d = 1; s = 7; Offset = 0 }
& $r3 'vasr-w' 2 0 1; & $r3 'vasr-w' 3 0 2; & $r3 'vand' 3 3 30; & $r3 'vadd-w' 2 2 3
& $r3 'vadd-w' 4 1 2; & $r3 'vxor' 5 1 4; & $r3 'vxor' 6 2 4; & $r3 'vand' 5 5 6
& $r3 'vcmp-gt-w' 0 31 5
& $r3 'vasr-w' 7 1 3; & $r3 'vxor' 7 7 29; & $r3 'vsub-w' 7 7 4
& $op @{Op = 'vadd-w-q'; u = 0; x = 4; s = 7 }; & $op @{Op = 'vadd-w-q'; u = 0; x = 20; s = 30 }
& $op @{Op = 'vstore'; t = 4; s = 7; Offset = 0 }
& $op @{Op = 'addi'; d = 6; s = 6; i = 128 }; & $op @{Op = 'addi'; d = 7; s = 7; i = 128 }
& $op @{Op = 'endloop0' }
& $op @{Op = 'vstore'; t = 20; s = 22; Offset = 0 }
& $op @{Op = 'syncht' }
& $op @{Op = 'addi'; d = 23; s = 23; i = 1 }; & $write 26 0 23
# the next tile's sums, or the first tile's again after a slice
& $imm 5 8192; & $r3 'add' 24 24 5; & $op @{Op = 'addi'; d = 25; s = 25; i = 1 }; & $imm 5 $SliceTiles; & $op @{Op = 'gtu'; d = 0; s = 5; t = 25 }; & $op @{Op = 'jump-p'; u = 0; Label = 'same_rows' }
& $op @{Op = 'imm'; d = 25; i = 0 }; & $imm 5 $sumBytes; & $r3 'sub' 24 24 5
& $label 'same_rows'
& $imm 5 $Tiles; & $op @{Op = 'gtu'; d = 0; s = 5; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = 'fold_tile' }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'syncht' }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'got-call'; Import = 'qurt_thread_exit'; d = 14 }
$front = @(Get-LowBitFront $j.ToArray() $layout)
# the thread's start, from where its add-pc stands: found in the built library, then built again with it
$at = $front.IndexOf($j[$script:threadStep]); $pcs = @(foreach ($n in $script:pcSteps) { $front.IndexOf($j[$n]) })
if ($at -lt 0 -or $pcs -contains -1) { throw 'The wrapper changed the job steps.' }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${LibraryName}_skel.so", "bg_${LibraryName}_skel_handle_invoke", [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)) }
$made = Build
[long[]]$deltas = foreach ($pc in $pcs) { [long]$made.Layout.At[$at] - [long]$made.Layout.At[$pc] }
foreach ($w in 0..($FoldThreads - 1)) { $front[$front.IndexOf($j[$script:loSteps[$w]])].i = $deltas[$w] -band 65535; $front[$front.IndexOf($j[$script:hiSteps[$w]])].i = ($deltas[$w] -shr 16) -band 65535 }
$made = Build; foreach ($w in 0..($FoldThreads - 1)) { if ([long]$made.Layout.At[$at] - [long]$made.Layout.At[$pcs[$w]] -ne $deltas[$w]) { throw 'The layout moved.' } }
[byte[]]$library = $made.Bytes
[uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $library.Length; $i += 4) { if ([BitConverter]::ToUInt32($library, $i) -eq $known) { $i } }
[int]$loops = $script:emitted
if ($where.Count -ne $loops) { throw "The weight.n word stands $($where.Count) times, not $loops." }
foreach ($spot in $where) { $library[$spot] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_${LibraryName}_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_${LibraryName}_skel.so").Hash) Bytes=$($library.Length) GivenBytes=$($layout.WeightBytes) ThreadDeltas=$($deltas -join ',') PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
