#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the joined MLP block's first stage: the matrix unit over 2-bit weights with its sums read out every 128 inputs, and each output's
exact int32 fold of those sums made by a second thread on the vector unit while the matrix unit goes on.

.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. Fixed roles as in Kokoro's job: the first thread moves weights in by DMA and runs the matrix unit,
one more thread folds. Reused: the phone wrapper (Get-LowBitFront), the DMA ring and matrix multiply of New-HmxRunLibrary.ps1, Kokoro's thread attribute words and
QuRT imports (Kokoro.Generator60x16Run.ps1).

A tile is 32 outputs by 5,120 inputs, 64 rows. After every 4 multiplies (128 inputs) the two low byte planes of the sums are read out (a sum of 128 products fits
int16) and the unit's accumulators cleared. A tile's 40 planes pairs go to one of two places in fast memory.
The buffers: 2: word 0 repeats (1), word 1 groups (1), word 2 mode (0: the fold thread takes each tile as soon as it is there; 1: layer first, all tiles' planes
go to DDR and the fold thread starts after the last), then from 4096 the weights of all tiles, then each tile's table of 10,496 bytes. 1: activations. 3: column tables.
4: record (0 first tick, 8 last tick, 44 done, 112 multiplying, 116 waiting for weights, 120 for a free place for planes, 124 first transfers, 128 for the fold's
end, 132 the fold thread's time at work, 136 its time waiting, 176 something timed out), from 4096 the results (8,192 a tile: 64 rows of 32 int32), then 16 KiB of
stack, then in mode 1 the planes, 163,840 a tile.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath,
    [int]$Tiles = 64, [int]$Depth = 160, [long]$VtcmBytes = 8388608, [long]$ActAt = 131072, [long]$TablesAt = 458752, [long]$PlanesAt = 524288, [string]$LibraryName = 'joined',
    # fold threads (the chip has four vector units), each taking its share of a tile's 16 groups of 4 rows; their inner loop in packets by PSC's grouping
    [ValidateSet(1, 2, 4)][int]$FoldThreads = 4,
    # multiply pairs for a coefficient: must be what the tables were made with (New-JoinedSlice.ps1 -Pairs)
    [ValidateSet(1, 2)][int]$Pairs = 2)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"

[int]$groups = $Depth / 4; [int]$tileWeights = 256 * $Depth; [int]$groupBytes = 2048 * $Depth
[int]$planeBytes = 4096 * $groups; [int]$tableBytes = 256 * $groups + 128; $tableBytes = ($tableBytes + 255) -band -256
if (2 * $tileWeights -gt $ActAt -or $ActAt + $groupBytes -gt $TablesAt -or $TablesAt + 4096 -gt $PlanesAt -or $PlanesAt + 2 * $planeBytes -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
$layout = [ordered]@{ Tiles = 1; InputBytes = $groupBytes; WeightBytes = 4096 + $Tiles * ($tileWeights + $tableBytes); ParameterBytes = 4096; OutputBytes = [long](4096 + $Tiles * 8192 + 32768); VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = (4096 + $Tiles * 8192 + 32768) / 2; ResidentPayloads = $true }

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
& $read 16 21 8
# each fold thread's numbers at record + 3,072 + 64 w: fast memory, record, tiles, mode, results, planes in DDR, tables, first and past-last group of 4 rows, its
# counter; its times come back at +40 and +44. Its attributes are at record + 832 + 32 w, its handle at 768 + 4 w, its stack after the results.
$script:pcSteps = @(); $script:loSteps = @(); $script:hiSteps = @()
foreach ($w in 0..($FoldThreads - 1)) {
    & $place 1 23 (3072 + 64 * $w); & $write 1 0 18; & $write 1 4 23; & $imm 5 $Tiles; & $write 1 8 5; & $write 1 12 16
    & $place 5 23 4096; & $write 1 16 5
    & $place 5 23 (4096 + $Tiles * 8192 + 32768); & $write 1 20 5
    & $place 5 21 (4096 + $Tiles * $tileWeights); & $write 1 24 5
    & $imm 5 ($w * (16 / $FoldThreads)); & $write 1 28 5; & $imm 5 (($w + 1) * (16 / $FoldThreads)); & $write 1 32 5
    & $place 5 23 (1280 + 128 * $w); & $write 1 36 5
    & $place 6 23 (832 + 32 * $w); & $op @{Op = 'imm'; d = 5; i = 0 }; foreach ($o in 0, 4, 8, 12) { & $write 6 $o 5 }
    & $imm 5 0x007F0000L; & $write 6 16 5; & $imm 5 0xFFFEFF00L; & $write 6 20 5; & $imm 5 8192; & $write 6 24 5; & $place 5 23 (4096 + $Tiles * 8192 + 8192 * $w); & $write 6 28 5
    & $op @{Op = 'syncht' }
    & $place 0 23 (768 + 4 * $w); & $op @{Op = 'addi'; d = 1; s = 6; i = 0 }; & $place 3 23 (3072 + 64 * $w)
    # where the fold thread starts: filled in after the library's layout is known
    $script:pcSteps += $j.Count; & $op @{Op = 'add-pc'; d = 2; i = 0 }; $script:loSteps += $j.Count; & $op @{Op = 'lo'; x = 15; i = 0 }; $script:hiSteps += $j.Count; & $op @{Op = 'hi'; x = 15; i = 0 }; & $op @{Op = 'add'; d = 2; s = 2; t = 15 }
    & $op @{Op = 'got-call'; Import = 'qurt_thread_create'; d = 14 }
}
& $from
& $op @{Op = 'addi'; d = 2; s = 22; i = 0 }; & $place 3 18 $TablesAt; & $imm 6 4096; & $next; & $send
& $imm 6 $groupBytes; & $op @{Op = 'addi'; d = 2; s = 20; i = 0 }; & $place 3 18 $ActAt; & $next; & $send
& $place 2 21 4096; & $place 3 18 0; & $imm 6 $tileWeights; & $next; & $write 23 144 1; & $send
& $op @{Op = 'upcycle'; d = 26 }
& $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'tile'
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $read 1 5 144
& $from; & $wait
& $imm 1 1; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'first' }
& $to 116; & $jump 'have'
& $label 'first'; & $to 124
& $label 'have'
# the next tile's weights, on their way while this one is multiplied
& $op @{Op = 'addi'; d = 8; s = 17; i = 1 }; & $imm 1 $Tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 8 }; & $op @{Op = 'jump-p'; u = 0; Label = 'ask' }; & $jump 'asked'
& $label 'ask'; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 2; s = 8; t = 5 }; & $place 1 21 4096; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 3; s = 8; t = 5 }; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 3; s = 3; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 18 }
& $imm 6 $tileWeights; & $next; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 8; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $write 5 144 1; & $send
& $label 'asked'
# mode 0: the place for this tile's planes is free when the fold has taken the tile two back (fold count + 2 > tile)
& $when 16 1 'free'
& $from; foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 17 2 176 }; & $to 120
& $label 'free'
& $from
# the multiply: 40 runs of 4 blocks, after each the two low planes out
& $place 10 18 $ActAt; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 12; s = 17; t = 5 }; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 12; s = 12; t = 5 }; & $op @{Op = 'add'; d = 12; s = 12; t = 18 }
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 9; s = 17; t = 5 }; & $imm 5 $planeBytes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 18 $PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
& $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 4096; & $place 8 18 $TablesAt; & $imm 7 $groups
$script:emitted = 0
& $op @{Op = 'loop0-r'; s = 7; Label = 'groups' }; & $label 'groups'
& $op @{Op = 'mxclracc' }
foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; $script:emitted++; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 } }
& $op @{Op = 'imm'; d = 11; i = 0 }
foreach ($p in 0..1) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 5; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 5; t = 11 } }
& $op @{Op = 'add'; d = 9; s = 9; t = 4 }
& $op @{Op = 'endloop0' }
# the last plane has to have landed before anyone else reads it
& $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $to 112
& $when 16 0 'publish'
# layer first: the planes go to DDR
& $imm 6 $planeBytes; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 2; s = 17; t = 5 }; & $op @{Op = 'mpyi'; d = 2; s = 2; t = 6 }; & $place 1 18 $PlanesAt; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
& $op @{Op = 'mpyi'; d = 3; s = 17; t = 6 }; & $place 1 23 (4096 + $Tiles * 8192 + 32768); & $op @{Op = 'add'; d = 3; s = 3; t = 1 }
& $next; & $send
# every chain request must have landed before the fold thread may look: wait for this one
& $read 1 23 160; & $op @{Op = 'addi'; d = 1; s = 1; i = -1 }; & $wait
& $label 'publish'
& $op @{Op = 'addi'; d = 5; s = 17; i = 1 }; & $op @{Op = 'syncht' }; & $write 23 512 5
& $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $Tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'tile' }
& $op @{Op = 'dmwait'; d = 0 }
& $from; & $imm 17 ($Tiles - 1); foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 17 0 176 }; & $to 128
foreach ($w in 0..($FoldThreads - 1)) { & $op @{Op = 'load'; d = 0; s = 23; Offset = (768 + 4 * $w) }; & $place 1 23 788; & $op @{Op = 'got-call'; Import = 'qurt_thread_join'; d = 14 } }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $place 1 23 3072; & $read 2 1 40; & $write 23 132 2; & $read 2 1 44; & $write 23 136 2
& $op @{Op = 'upcycle'; d = 2 }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'sub-d'; d = 2; s = 2; t = 26 }; & $op @{Op = 'store-d'; s = 23; t = 2; Offset = 104 }
& $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# ---- the fold thread. r0: its numbers. r17 fast memory, r18 record, r19 tiles, r20 mode, r21 results, r22 planes in DDR, r24 tables; r23 tile; r25, r26 clocks
$script:threadStep = $j.Count; & $label 'fold_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $read 17 16 0; & $read 18 16 4; & $read 19 16 8; & $read 20 16 12; & $read 21 16 16; & $read 22 16 20; & $read 24 16 24; & $read 26 16 36
& $op @{Op = 'imm'; d = 0; i = 0 }; & $write 16 40 0; & $write 16 44 0
& $op @{Op = 'imm'; d = 23; i = 0 }
& $label 'fold_tile'
& $from
& $when 20 0 'fold_next'
# layer first: all of the planes first
& $imm 1 ($Tiles - 1); & $above 512 1 0 176 18; & $jump 'fold_there'
& $label 'fold_next'; & $above 512 23 0 176 18
& $label 'fold_there'
& $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 16 44; & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 16 44 15
& $from
# r9 planes (0), r11 the same + 2,048; r10 the table; r8 the results
& $when 20 0 'planes_fast'
& $imm 5 $planeBytes; & $op @{Op = 'mpyi'; d = 9; s = 23; t = 5 }; & $op @{Op = 'add'; d = 9; s = 9; t = 22 }
# what the engine wrote round the cache must not be read from it
& $op @{Op = 'addi'; d = 1; s = 9; i = 0 }; & $imm 2 ($planeBytes / 128); & $op @{Op = 'loop0-r'; s = 2; Label = 'fold_drop' }; & $label 'fold_drop'; & $op @{Op = 'dcinva'; s = 1 }; & $op @{Op = 'addi'; d = 1; s = 1; i = 128 }; & $op @{Op = 'endloop0' }
& $op @{Op = 'syncht' }; & $jump 'planes_set'
& $label 'planes_fast'; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 9; s = 23; t = 5 }; & $imm 5 $planeBytes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 17 $PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
& $label 'planes_set'
& $imm 5 $tableBytes; & $op @{Op = 'mpyi'; d = 6; s = 23; t = 5 }; & $op @{Op = 'add'; d = 6; s = 6; t = 24 }
& $imm 5 8192; & $op @{Op = 'mpyi'; d = 8; s = 23; t = 5 }; & $op @{Op = 'add'; d = 8; s = 8; t = 21 }
& $read 13 16 28; & $read 12 16 32; & $op @{Op = 'asl-i'; d = 5; s = 13; i = 9 }; & $op @{Op = 'add'; d = 8; s = 8; t = 5 }
& $place 1 6 (256 * $groups); & $op @{Op = 'vload'; d = 31; s = 1; Offset = 0 }
& $op @{Op = 'imm'; d = 7; i = 11 }; & $imm 4 $groups
& $label 'fold_rows'
foreach ($v in 0..7) { & $op @{Op = 'vxor'; d = $v; s = $v; t = $v } }
# p of these four rows: group g at planes + 4,096 g + 128 (rows / 4)
& $op @{Op = 'asl-i'; d = 1; s = 13; i = 7 }; & $op @{Op = 'add'; d = 2; s = 9; t = 1 }; & $place 3 2 2048; & $op @{Op = 'addi'; d = 10; s = 6; i = 0 }; & $imm 5 4096
& $op @{Op = 'loop0-r'; s = 4; Label = 'fold_groups' }; & $label 'fold_groups'
$inner = $j.Count
& $op @{Op = 'vload'; d = 8; s = 2; Offset = 0 }; & $op @{Op = 'vload'; d = 9; s = 3; Offset = 0 }
& $op @{Op = 'vload'; d = 10; s = 10; Offset = 0 }; if ($Pairs -eq 2) { & $op @{Op = 'vload'; d = 11; s = 10; Offset = 128 } }
& $op @{Op = 'vshuffe-b'; d = 12; s = 9; t = 8 }; & $op @{Op = 'vshuffo-b'; d = 13; s = 9; t = 8 }
& $op @{Op = 'vmpy-acc-ww-h-h'; d = 0; s = 12; t = 10 }; & $op @{Op = 'vmpy-acc-ww-h-h'; d = 2; s = 13; t = 10 }
if ($Pairs -eq 2) { & $op @{Op = 'vmpy-acc-ww-h-h'; d = 4; s = 12; t = 11 }; & $op @{Op = 'vmpy-acc-ww-h-h'; d = 6; s = 13; t = 11 } }
& $op @{Op = 'add'; d = 2; s = 2; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 5 }; & $op @{Op = 'addi'; d = 10; s = 10; i = 256 }
# the loop body in packets
$body = $j.GetRange($inner, $j.Count - $inner).ToArray(); $plan = [HexagonPackets]::Plan($script:Hexagon, [HexagonStep]::FromTables($script:Hexagon, [object[]]$body), [HexagonPacketOptions]::Create(4, 15, $true))
$j.RemoveRange($inner, $j.Count - $inner); for ($k = 0; $k -lt $body.Length; $k++) { $one = $body[$plan.Order[$k]]; if ($plan.Join[$k]) { $one = $one.Clone(); $one.Pack = 1 }; $j.Add($one) }
& $op @{Op = 'endloop0' }
foreach ($v in 0..3) { if ($Pairs -eq 2) { & $op @{Op = 'vasl-w'; d = (4 + $v); s = (4 + $v); t = 7 }; & $op @{Op = 'vadd-w'; d = $v; s = $v; t = (4 + $v) } }; & $op @{Op = 'vsub-w'; d = $v; s = $v; t = 31 } }
# v0 rows +0, v2 rows +1, v1 rows +2, v3 rows +3
& $op @{Op = 'vstore'; t = 0; s = 8; Offset = 0 }; & $op @{Op = 'vstore'; t = 2; s = 8; Offset = 128 }; & $op @{Op = 'vstore'; t = 1; s = 8; Offset = 256 }; & $op @{Op = 'vstore'; t = 3; s = 8; Offset = 384 }
& $op @{Op = 'addi'; d = 8; s = 8; i = 512 }; & $op @{Op = 'addi'; d = 13; s = 13; i = 1 }; & $op @{Op = 'gtu'; d = 0; s = 12; t = 13 }; & $op @{Op = 'jump-p'; u = 0; Label = 'fold_rows' }
& $op @{Op = 'syncht' }
& $op @{Op = 'addi'; d = 23; s = 23; i = 1 }; & $write 26 0 23
& $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 16 40; & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 16 40 15
& $op @{Op = 'gtu'; d = 0; s = 19; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = 'fold_tile' }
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
"Library SHA256=$((Get-FileHash "$Out/libbg_${LibraryName}_skel.so").Hash) Bytes=$($library.Length) FoldThreads=$FoldThreads Pairs=$Pairs ThreadDeltas=$($deltas -join ',') PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
