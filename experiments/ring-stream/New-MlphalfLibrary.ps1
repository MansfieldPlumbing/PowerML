#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the MLP half of layer 0 in one call: x1's norm and row step, then 17 times gate and up (64 tiles), the inner stage and down_proj's slice
(160 tiles), then the residual add. 64 rows. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. The arithmetic is MlpHalf.Arithmetic.ps1's. Nothing here is new arithmetic: the residual add and the
norm are New-JoinLibrary.ps1's steps and the row step New-RowLibrary.ps1's (each fold thread for its own 16 rows, before its folds, loops packed), the matrix passes New-JoinedLibrary.ps1's, the folds
PSC's FoldPlanes, the inner stage Inner.Steps.ps1's (New-InnerLibrary.ps1), the shifted saturating sum New-DownloopLibrary.ps1's. What is new is how they are put
together. Fixed roles: the first thread moves weights by DMA and runs the matrix unit; four threads fold, each 16 of the 64 rows, do the inner stage of their rows and at
the end the residual add. The pieces run one after another: the matrix unit waits for a piece's codes before it starts on that piece's slice of down_proj.
The first thread's words: 16 the wait for the threads' activations, 18 threads and tables to fast memory; 34 to 37 each thread's join, 38 to 41 its row step.
The number of rows (64) is not yet a parameter of the builder: that waits until this call works.

Buffers: 1: x in 2^-20 (64 rows of 5,120 int32), then what is added to it before the norm (the fixtures give zeros). 2, from 4,096: the inner stage's parameters
(210,176 bytes, and in words 4 and 5 down's shift and R 2^16), column tables at 210,176, the row step's tables at 214,272, down's places a column at 275,712, gate's and
up's fold tables at 296,192, down's at 3,220,736, and from 4,961,536 the weights in call order: 64 tiles of 40,960 bytes and 160 of 8,192, 17 times. 3: unused.
4: record (0 and 8 ticks, 44 done, 1,024 to 1,095 the phases' ticks, 176 something timed out), from 4,096 x2 (int32), then 32 counts of codes cut and 32 of saturated
additions, by column modulo 32; further on the parts' work.

The phases, in record words (ticks of 19.2 MHz; each word is 960 further on than named here): 16 the wait for activations, 18 threads and transfers to fast memory, 19 the tiles' loop, and of that 20
multiplying, 21 waiting for weights, 22 waiting for a free place for planes, 23 waiting for codes; 24 after the loop until the threads end; 25 to 28 each thread's inner
stage, 29 to 32 each thread's folds, 33 the first thread's residual add.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608,
    # a test of the handoffs: the matrix unit starts no tile until all four threads have folded the one before (no overlap of the matrix unit and the folds)
    [switch]$Serial,
    # to find the fault of b4c99c84 on the phone: two places at fast memory 0 and a tile asked for one turn ahead, as before step 3
    [switch]$TwoPlaces,
    # down's shifted add one row a turn, as before step 3
    [switch]$PlainAdd,
    # the join's floats and squares by the vector unit (vadd, vsub and vmpy of .sf: not used on the chip before b4c99c84, and the suspected fault), off unless asked for
    [switch]$VectorJoin,
    # the roles before "the matrix unit and the row threads at once" (README): a slice at a time, gate and up's tiles, then the row stage, then down's
    [switch]$OldRoles,
    # not the MLP half: the recurrent half's norm1 row step, then in_proj_qkv and in_proj_z (512 tiles of the MLP's gate and up kind) in the same roles, each row's N
    # brought to fixed point (Recurrent.Arithmetic.ps1). New-RecurrentModel.ps1 -Fixture writes what it runs on.
    [switch]$Projections,
    # not the MLP half: out_proj of the recurrent half, 160 tiles of 32 outputs on 48 groups, in the roles of -Projections. A tile does not fit a place of the weight
    # ring or of the planes, so it goes as two half tiles of 24 groups; the second's fold is added to the first's N (the same int32 sum as one fold of 48 groups). The
    # result is out_proj's, in 2^-20, before it is added to x. New-RecurrentModel.ps1 -Fixture writes what it runs on, in <Fixture>/outproj.
    [switch]$OutProj,
    # a file that gets the row stage's steps as they stand in the library, for Test-Projections.ps1
    [string]$RowSteps,
    # the 8 DMA descriptors in fast memory (at 8,126,464, free in both layouts) in place of the record, with no cache operations: the done check then reads no DDR
    [switch]$NearDescriptors,
    # the join's floats and squares by scalar operations, as before the integer vector operations (Join.Integer.ps1, the same bits) became the way
    [switch]$ScalarJoin)
$ErrorActionPreference = 'Stop'
if ($OutProj) { if ($Projections) { throw '-OutProj and -Projections are two libraries.' }; $Projections = $true }
if ($Projections -and $OldRoles) { throw '-Projections and -OutProj are for the new roles only.' }
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
$with = @{ Out = $Out; Base = $Base; PscPath = $PscPath; Part = $true }
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out; . (Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Folds.ps1')

$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$load = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vload'; d = $v; s = $at; Offset = $offset } }
$store = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vstore'; t = $v; s = $at; Offset = $offset } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$splat = { param([int]$v, [long]$value) & $imm 8 $value; & $op @{Op = 'vsplat'; d = $v; s = 8 } }
$set = { param([int]$r, [double]$value) & $imm $r ([BitConverter]::SingleToUInt32Bits([float]$value)) }
$loop = { param([int]$times, [string]$name) & $imm 4 $times; & $op @{Op = 'loop0-r'; s = 4; Label = $name }; & $label $name }
function Add-Kernel([hashtable[]]$Kernel) { foreach ($step_ in $Kernel[7..($Kernel.Length - 8)]) { & $op $step_ } }

[int]$Behind = $Serial ? 1 : 2; [int]$Pieces = 17; [int]$Threads = 4; [int]$UpTiles = 64; [int]$DownTiles = 160; [int]$Total = $Pieces * ($UpTiles + $DownTiles)
if ($Projections) { $Pieces = 8; $Total = $Pieces * $UpTiles }
[int]$UpWeights = 40960; [int]$DownWeights = 8192; [int]$UpPlanes = 163840; [int]$UpTable = 2688; [int]$DownTable = 640; [int]$SumBytes = $DownTiles * 8192
# out_proj: 320 half tiles of 24 groups, 64 a slice (32 tiles of 32 outputs); a half tile's table is 24 groups of 64 bytes and the 32 seeds
if ($OutProj) { $Pieces = 5; $Total = $Pieces * $UpTiles; $UpWeights = 24576; $UpTable = 1664 }
[long]$UpTotal = $Pieces * $UpTiles * $UpTable; [long]$DownTotal = $Pieces * $DownTiles * $DownTable
# fast memory: the weights ring at 0 (two places of the larger tile), then
[long]$ColsAt = 81920; [long]$PlanesAt = 98304; [long]$ActsAt = 425984; [long]$CodesAt = 753664; [long]$NAt = 819200; [long]$WorkAt = 1343488; [int]$WorkBytes = 24576
[long]$SumAt = 1441792; [long]$UpTablesAt = $SumAt + $SumBytes; [long]$DownTablesAt = $UpTablesAt + $UpTotal
# after the tables, each thread's room for the row step
[long]$ThreadRowAt = $DownTablesAt + $DownTotal; [long]$RowRoom = 45056
# then the inner stage's parameters, multipliers, signs and down's places a column (buffer 2's first bytes), which were read from DDR row by row
[long]$ParamsAt = $ThreadRowAt + 4 * $RowRoom; [long]$ParamsBytes = 296192
# then the weights ring: four places of the larger tile
[long]$RingAt = ($ParamsAt + $ParamsBytes + 4095) -band -4096; [int]$Places = 4
if ($TwoPlaces) { if (!$OldRoles) { throw '-TwoPlaces is for -OldRoles only.' }; $RingAt = 0; $Places = 2 }
# The roles of README's "the matrix unit and the row threads at once": the planes have 8 places, N and the codes two slices each (the slice's parity), the fold
# tables a ring of 4 slices; every place is set again here, before the parts' blocks name any
[int]$PlanePlaces = 8; [int]$TableSlices = 4; [int]$UpSlice = $UpTiles * $UpTable; [int]$DownSlice = $DownTiles * $DownTable
if (!$OldRoles) {
    $Behind = $Serial ? 1 : $PlanePlaces
    $RingAt = 0; $ColsAt = 163840; $ParamsAt = 167936; $ActsAt = 491520; $CodesAt = 819200; $NAt = 950272; $WorkAt = 1998848; $SumAt = 2097152
    $UpTablesAt = 3407872; $DownTablesAt = $UpTablesAt + $TableSlices * $UpSlice; $ThreadRowAt = $DownTablesAt + $TableSlices * $DownSlice; $PlanesAt = 4718592
    if ($ParamsAt + $ParamsBytes -gt $ActsAt -or $ThreadRowAt + 4 * $RowRoom -gt $PlanesAt -or $PlanesAt + $PlanePlaces * $UpPlanes -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
}if ($RingAt + $Places * $UpWeights -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
# (after the places above: the parts' blocks name them, and read an undefined one as 0)
# the residual add, floats and 1 / RMS, then the row step, each fold thread for its own 16 rows (r27 its number, r22 its numbers; r28 is neither part's). A row's sum,
# largest and transform take the whole row, so all of it stands before the row's first activation: no less can be done up front.
$first_ = { & $op @{Op = 'asl-i'; d = 16; s = 27; i = 4 }; & $imm 1 20480; & $r3 'mpyi' 2 16 1; foreach ($r in 17, 18, 19, 24) { & $r3 'add' $r $r 2 }; & $op @{Op = 'asl-i'; d = 2; s = 16; i = 2 }; & $r3 'add' 25 25 2 }
$last_ = { & $op @{Op = 'asl-i'; d = 1; s = 27; i = 4 }; & $op @{Op = 'addi'; d = 1; s = 1; i = 16 } }
[long]$FloatsOut = 1314816; [long]$ScalesOut = 2625536; [long]$RowOut = 2625792; [long]$FoundOut = $RowOut + 331776
[long]$CountOut = $FloatsOut; [long]$Stacks = $RowOut + 376960; [long]$OutputBytes = $Stacks + 32768
# the squares of a thread's row stand where the row step alone would put the activations, which go to fast memory here
if ($VectorJoin -and $ScalarJoin) { throw '-VectorJoin or -ScalarJoin, not both.' }
$IntegerJoin = !$ScalarJoin -and !$VectorJoin -and !$OldRoles -and !$Projections
$vector_ = @{}; if ($IntegerJoin) { $vector_.Integer = $true }; if ($VectorJoin -or $IntegerJoin) { $vector_.Squares = { if (!$RowOut) { throw 'RowOut is not set.' }; & $imm 1 20480; & $r3 'mpyi' 12 27 1; & $r3 'add' 12 12 23; & $place 12 12 ($RowOut + 4096) } }
$joinPart = & "$PSScriptRoot/New-JoinLibrary.ps1" @with -Begin $first_ -End $last_ @vector_
$rowPart = & "$PSScriptRoot/New-RowLibrary.ps1" @with -End $last_ -Begin { & $op @{Op = 'asl-i'; d = 19; s = 27; i = 4 } } `
    -Work { if (!$ThreadRowAt -or !$RowRoom) { throw 'The row room is not placed yet.' }; & $read 24 22 0; & $imm 1 $RowRoom; & $r3 'mpyi' 1 27 1; & $r3 'add' 24 24 1; & $place 24 24 $ThreadRowAt; & $place 25 24 20480; & $place 26 24 40960 } `
    -Acts { if (!$ActsAt) { throw 'The activations are not placed yet.' }; & $read 3 22 0; & $place 3 3 $ActsAt }
# in a thread's work room (Inner.Steps.ps1 names the first seven)
[long]$GAt = 0; [long]$UAt = 4096; [long]$SAt = 8192; [long]$HAt = 12288; [long]$OnesAt = 16384; [long]$RecordAt = 20480; [long]$PackAt = 21248; [long]$CountAt = 21376; [long]$SatAt = 21504; [long]$FoldAt = 22528
# The record's shared words. DMA descriptors take 2,048 to 2,303 and the threads' numbers 3,072 to 3,327: the code-ready words were at 1,792 + 128 w, and w = 2 and 3
# stood in descriptors 0 and 2, so a descriptor's next pointer read as "codes ready" and the threads wrote into the DMA chain.
[int]$CodedWords = 3584
# the phases' words are named 64 to 132 below and stand $Phases further on: at 64 to 79 two 64-bit times that this job does not write came back from the phone
[int]$Phases = 960
# each thread's word that its rows' activations are in fast memory
[int]$ActsWords = 2560
# buffer 2, from its byte 4,096
[long]$ColsFrom = 210176; [long]$RowFrom = 214272; [long]$PlacesFrom = 275712; [long]$UpTablesFrom = 296192; [long]$DownTablesFrom = 3220736; [long]$WeightsFrom = 4961536
[long]$WeightsEnd = $WeightsFrom + $Pieces * ($UpTiles * $UpWeights + $DownTiles * $DownWeights)
# the projections' tables and weights are shorter, and their result stands behind everything else the job writes: 64 rows of 16,384 (mixed's 10,240, side's 6,144)
[long]$ProjectOut = $Stacks + 32768; [long]$ProjectBytes = 4194304
if ($Projections) { $WeightsFrom = 1675264; $WeightsEnd = $WeightsFrom + $Total * $UpWeights; $OutputBytes = $ProjectOut + $ProjectBytes }
# out_proj's codes, 64 rows of 6,144 laid out as the row step lays activations, come from the tables file and take the activations' place in fast memory
[long]$CodesFrom = 831488; [long]$CodesBytes = 393216
if ($OutProj) {
    $ProjectBytes = 1310720; $WeightsFrom = 1224704; $WeightsEnd = $WeightsFrom + $Total * $UpWeights; $OutputBytes = $ProjectOut + $ProjectBytes
    if ($ActsAt + $CodesBytes -gt $NAt) { throw 'The codes do not fit in fast memory.' }
}
# the output: the join's x1, floats and 1 / RMS, then the row step's, then the stacks

$RowWords = {
    & $op @{Op = 'asl-i'; d = 1; s = 16; i = 2 }; & $r3 'add' 1 21 1; & $place 1 1 $ScalesOut; & $read 2 1 0
    & $op @{Op = 'asl-i'; d = 1; s = 16; i = 3 }; & $r3 'add' 1 21 1; & $place 1 1 $FoundOut; & $read 3 1 0; & $read 5 1 4
}
# out_proj's row has no norm: its codes' places a and largest sum P stand with the parameters (from byte 1,280), so f is 1 and E is 152 - a
if ($OutProj) {
    $RowWords = {
        & $op @{Op = 'asl-i'; d = 1; s = 16; i = 3 }; & $r3 'add' 1 18 1; & $read 3 1 1280; & $read 5 1 1284
        & $imm 1 0; & $r3 'sub' 3 1 3; & $set 2 1.0
    }
}
# a piece's codes are down_proj's activations in fast memory, one piece's room
$CodesBase = { & $place 25 20 $CodesAt; if (!$OldRoles) { & $imm 5 1; & $r3 'and' 5 17 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 16 }; & $r3 'add' 25 25 5 } }# the loops four vectors a turn; the codes of a row are kept, and every fourth row the four rows' codes go into the activations together, turned by shuffles as the row
# step turns its own (New-RowLibrary.ps1): the thread's room for the row step is free by then
$InnerUnroll = 4
$CodesStart = { & $imm 1 $RowRoom; & $r3 'mpyi' 1 27 1; & $r3 'add' 10 20 1; & $place 10 10 $ThreadRowAt; & $imm 1 3; & $r3 'and' 1 16 1; & $op @{Op = 'asl-i'; d = 1; s = 1; i = 7 }; & $r3 'add' 10 10 1 }
$CodesEach = { & $store 8 10; & $more 10 512 }
$CodesEnd = {
    & $imm 1 3; & $r3 'and' 1 16 1; & $when 1 3 'four'; & $jump 'kept'
    & $label 'four'
    & $imm 1 $RowRoom; & $r3 'mpyi' 1 27 1; & $r3 'add' 1 20 1; & $place 1 1 $ThreadRowAt
    & $CodesBase; & $op @{Op = 'addi'; d = 2; s = 16; i = -3 }; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 5 }; & $r3 'add' 2 25 2
    & $imm 5 2048; & $imm 6 32; & $imm 7 64
    & $loop 8 'give'
    foreach ($k in 0..3) { & $load $k 1 (128 * $k) }
    & $op @{Op = 'vshuff'; d = 4; s = 1; t = 0; r = 6 }; & $op @{Op = 'vshuff'; d = 6; s = 3; t = 2; r = 6 }
    & $op @{Op = 'vshuff'; d = 8; s = 6; t = 4; r = 7 }; & $op @{Op = 'vshuff'; d = 10; s = 7; t = 5; r = 7 }
    foreach ($v_ in 8, 10, 9, 11) { & $store $v_ 2; & $r3 'add' 2 2 5 }
    & $more 1 512
    & $op @{Op = 'endloop0' }
    & $label 'kept'
}
. "$PSScriptRoot/Inner.Steps.ps1"
# One row of one slice's 2,048 columns to fixed point, in the place of the inner stage: r16 the row, r17 the slice (0 to 4 qkv's, 5 to 7 z's), r18 the parameters
# (words 0 and 1: K of qkv and of z; from byte 4,096 each column's E less its matrix's least, slice after slice), r22 the slice's N. t = (N 2^v m + 2^14) >> 15, then
# down by p - d with rounding; where that is not positive the same two shifts go up (a vector shift by a negative number of places) and the rounding bit is 0.
function Add-ProjectRow {
    & $imm 1 5; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'mixed' }
    Add-Factor 1
    & $jump 'factored'
    & $label 'mixed'
    Add-Factor 0
    & $label 'factored'
    & $splat 29 1; & $op @{Op = 'vsplat'; d = 28; s = 6 }
    & $op @{Op = 'asl-i'; d = 9; s = 16; i = 7 }; & $r3 'add' 9 22 9
    # a slice is 2,048 columns and a row of the result 65,536 bytes; for out_proj 1,024 and 20,480
    & $op @{Op = 'asl-i'; d = 10; s = 17; i = ($OutProj ? 12 : 13) }; & $r3 'add' 10 10 18; & $imm 1 4096; & $r3 'add' 10 10 1
    if ($OutProj) { & $imm 1 20480; & $r3 'mpyi' 11 16 1 } else { & $op @{Op = 'asl-i'; d = 11; s = 16; i = 16 } }
    & $op @{Op = 'asl-i'; d = 1; s = 17; i = ($OutProj ? 12 : 13) }; & $r3 'add' 11 11 1; & $r3 'add' 11 11 21; & $imm 1 $ProjectOut; & $r3 'add' 11 11 1
    & $imm 1 8192
    & $loop ($OutProj ? 8 : 16) 'project'
    # five vector registers a group (v28 p, v29 1 and v30 m stay): N then t, E - base then the rounding bit, down, down less 1, the result
    foreach ($k in 0..3) { & $load (5 * $k) 9; & $r3 'add' 9 9 1; & $load (5 * $k + 1) 10 (128 * $k) }
    foreach ($k in 0..3) {
        $v_ = 5 * $k
        & $r3 'vasl-w' $v_ $v_ 7; & $r3 'vmpyo-w-h-rnd' $v_ $v_ 30
        & $r3 'vsub-w' ($v_ + 2) 28 ($v_ + 1); & $r3 'vsub-w' ($v_ + 3) ($v_ + 2) 29
        & $r3 'vasr-wv' ($v_ + 4) $v_ ($v_ + 2); & $r3 'vasr-wv' ($v_ + 1) $v_ ($v_ + 3); & $r3 'vand' ($v_ + 1) ($v_ + 1) 29; & $r3 'vadd-w' ($v_ + 4) ($v_ + 4) ($v_ + 1)
        & $store ($v_ + 4) 11 (128 * $k)
    }
    & $more 10 512; & $more 11 512
    & $op @{Op = 'endloop0' }
}

[long]$DescAt = 8126464
$descriptor = { if ($NearDescriptors) { & $r3 'add' 4 4 18; & $place 4 4 $DescAt } else { & $r3 'add' 4 4 23; & $op @{Op = 'addi'; d = 4; s = 4; i = 2048 } } }
# ---- the first thread's transfers. r1 the descriptor's number, r2 from, r3 to, r6 bytes; r23 record
$script:labels = 0
$send = {
    $n = $script:labels++
    & $op @{Op = 'imm'; d = 4; i = 7 }; & $op @{Op = 'and'; d = 4; s = 1; t = 4 }; & $op @{Op = 'asl-i'; d = 4; s = 4; i = 6 }; & $descriptor
    & $op @{Op = 'imm'; d = 5; i = 0 }; & $write 4 0 5; & $imm 5 0x30000000L; & $op @{Op = 'or'; d = 5; s = 5; t = 6 }; & $write 4 4 5; & $write 4 8 2; & $write 4 12 3; if ($NearDescriptors) { & $op @{Op = 'syncht' } } else { & $op @{Op = 'dccleana'; s = 4 }; & $op @{Op = 'syncht' }; & $op @{Op = 'release-at'; s = 4 } }
    & $read 5 23 256; & $when 5 1 "link_$n"; & $op @{Op = 'dmstart'; s = 4 }; & $op @{Op = 'imm'; d = 5; i = 1 }; & $write 23 256 5; & $jump "sent_$n"
    & $label "link_$n"; & $read 5 23 260; & $op @{Op = 'dmlink'; s = 5; t = 4 }; & $op @{Op = 'dmpoll'; d = 0 }; & $label "sent_$n"; & $write 23 260 4
}
$wait = {
    $n = $script:labels++
    & $op @{Op = 'imm'; d = 4; i = 7 }; & $op @{Op = 'and'; d = 4; s = 1; t = 4 }; & $op @{Op = 'asl-i'; d = 4; s = 4; i = 6 }; & $descriptor; & $imm 7 16777216
    & $label "look_$n"; & $op @{Op = 'dmpoll'; d = 0 }; if (!$NearDescriptors) { & $op @{Op = 'dcinva'; s = 4 } }; & $op @{Op = 'syncht' }; & $read 2 4 4; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 31 }; & $when 2 1 "here_$n"
    # the new roles count the looks that found the tile not there (phase word 68, as a count): none, and the wait's time is the cost of looking
    if (!$OldRoles) { & $read 3 23 (68 + $Phases); & $more 3 1; & $write 23 (68 + $Phases) 3 }
    & $op @{Op = 'addi'; d = 7; s = 7; i = -1 }; & $when 7 0 "lost_$n"; & $op @{Op = 'pause'; i = 8 }; & $jump "look_$n"
    & $label "lost_$n"; & $op @{Op = 'imm'; d = 1; i = 1 }; & $write 23 176 1; & $label "here_$n"
}
$next = { & $read 1 23 160; & $op @{Op = 'addi'; d = 5; s = 1; i = 1 }; & $write 23 160 5 }
# spin until word $at of the record is above r{d}; $by is added to it first. r2, r3, r7 are lost
$above = { param([int]$at, [int]$d, [int]$by, [int]$lostAt, [int]$record = 23)
    $n = $script:labels++
    & $imm 7 33554432; & $label "spin_$n"; & $read 2 $record $at; if ($by) { & $op @{Op = 'addi'; d = 2; s = 2; i = $by } }
    & $op @{Op = 'gtu'; d = 0; s = 2; t = $d }; & $op @{Op = 'jump-p'; u = 0; Label = "spun_$n" }
    & $op @{Op = 'addi'; d = 7; s = 7; i = -1 }; & $when 7 0 "gave_$n"; & $op @{Op = 'pause'; i = 8 }; & $jump "spin_$n"
    & $label "gave_$n"; & $op @{Op = 'imm'; d = 3; i = 1 }; & $write $record $lostAt 3; & $label "spun_$n"
}
# the first thread's clock: r25 since; $to adds to record word at $at. r14 and r15 are lost
$from = { & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'addi'; d = 25; s = 14; i = 0 } }
$to = { param([int]$at) & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 23 ($at + $Phases); & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 23 ($at + $Phases) 15 }
# around a part, which takes r25: the clock in record word 140
$mark = { & $op @{Op = 'hwticks'; d = 14 }; & $write 23 140 14 }
$since = { param([int]$at) & $op @{Op = 'hwticks'; d = 14 }; & $read 15 23 140; & $r3 'sub' 14 14 15; & $write 23 ($at + $Phases) 14 }
# a fold thread's clock: r28 since (no calls in the threads' work, and no kernel takes r28)
$mine = { & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'addi'; d = 28; s = 14; i = 0 } }
$spent = { param([int]$at) & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 28 }; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 2 }; & $r3 'add' 1 21 1; & $read 15 1 ($at + $Phases); & $r3 'add' 15 15 14; & $write 1 ($at + $Phases) 15 }
function Add-Part([string]$prefix, [hashtable[]]$steps) {
    foreach ($step_ in $steps) { $copy_ = $step_.Clone(); if ($copy_.Op -eq 'label') { $copy_.Name = "$prefix$($copy_.Name)" } elseif ($copy_.ContainsKey('Label')) { $copy_.Label = "$prefix$($copy_.Label)" }; $j.Add($copy_) }
}

# ---- ask for the next tile of the call, if there is one: r20 its number, r16 its place in its piece (0 to 223), r26 its bytes in buffer 2. It goes to place r20 mod 4 of
# the ring, whose tile three turns ago has been multiplied. r1 to r6, r15 and predicate 0 are lost
function Add-Ask {
    $n = $script:labels++
    & $imm 1 $Total; & $op @{Op = 'gtu'; d = 0; s = 1; t = 20 }; & $op @{Op = 'jump-p'; u = 0; Label = "more_$n" }; & $jump "none_$n"
    & $label "more_$n"
    & $imm 6 $UpWeights; & $imm 1 $UpTiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = "sized_$n" }; & $imm 6 $DownWeights
    & $label "sized_$n"
    & $imm 5 ($Places - 1); & $r3 'and' 3 20 5; & $imm 5 $UpWeights; & $r3 'mpyi' 3 3 5; & $r3 'add' 3 3 18; & $place 3 3 $RingAt
    & $op @{Op = 'addi'; d = 2; s = 26; i = 0 }; & $r3 'add' 26 26 6; & $next
    & $imm 5 ($Places - 1); & $r3 'and' 5 20 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $r3 'add' 5 5 23; & $write 5 144 1; & $send
    & $more 16 1; & $when 16 ($UpTiles + $DownTiles) "round_$n"; & $jump "counted_$n"
    & $label "round_$n"; & $op @{Op = 'imm'; d = 16; i = 0 }
    & $label "counted_$n"; & $more 20 1
    & $label "none_$n"
}

# ---- one matrix pass of a piece. r17 the tile of all, r18 fast memory, r19 the piece, r21 buffer 2, r23 record, r24 the tile in the pass, r26 the next tile's weights
$script:emitted = 0
function Add-MatrixPass([string]$n, [int]$count, [int]$groups, [long]$passActsAt, [bool]$down) {
    & $op @{Op = 'imm'; d = 24; i = 0 }
    & $label "tile_$n"
    & $imm 5 ($Places - 1); & $r3 'and' 5 17 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $r3 'add' 5 5 23; & $read 1 5 144
    & $from; & $wait; & $to 84
    Add-Ask
    & $from; foreach ($w in 0..($Threads - 1)) { & $above (1280 + 128 * $w) 17 $Behind 176 }; & $to 88
    if ($down) {
        # the piece's codes: every thread has done its inner stage of this piece
        & $when 24 0 "first_$n"; & $jump "coded_$n"
        & $label "first_$n"; & $from; foreach ($w in 0..($Threads - 1)) { & $above ($CodedWords + 128 * $w) 19 0 176 }; & $to 92
        & $label "coded_$n"
    }
    & $from
    & $place 10 18 $passActsAt; & $imm 5 ($Places - 1); & $r3 'and' 12 17 5; & $imm 5 $UpWeights; & $op @{Op = 'mpyi'; d = 12; s = 12; t = 5 }; & $r3 'add' 12 12 18; & $place 12 12 $RingAt
    & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 9; s = 17; t = 5 }; & $imm 5 $UpPlanes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 18 $PlanesAt; & $r3 'add' 9 9 1
    & $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 4096; & $place 8 18 $ColsAt; & $imm 7 $groups
    & $op @{Op = 'loop0-r'; s = 7; Label = "groups_$n" }; & $label "groups_$n"
    & $op @{Op = 'mxclracc' }
    foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; $script:emitted++; & $r3 'add' 10 10 2; & $r3 'add' 12 12 3 }
    & $op @{Op = 'imm'; d = 11; i = 0 }
    foreach ($p in 0..1) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 5; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 5; t = 11 } }
    & $r3 'add' 9 9 4
    & $op @{Op = 'endloop0' }
    & $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $to 80
    & $op @{Op = 'addi'; d = 5; s = 17; i = 1 }; & $op @{Op = 'syncht' }; & $write 23 512 5
    & $more 17 1; & $more 24 1; & $imm 1 $count; & $op @{Op = 'gtu'; d = 0; s = 1; t = 24 }; & $op @{Op = 'jump-p'; u = 0; Label = "tile_$n" }
}

& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; foreach ($o in @(44, 160, 176, 256, 260, 512) + @(0..25 | ForEach-Object { 64 + $Phases + 4 * $_ }) + @(0..3 | ForEach-Object { 1280 + 128 * $_; $CodedWords + 128 * $_; $ActsWords + 128 * $_ })) { & $write 23 $o 0 }
& $from
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
# a fold thread's numbers at record + 3,072 + 64 w: fast memory, record, w, parameters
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
# column tables and fold tables and gate's and up's activations into fast memory, then the first tile's weights
if ($OldRoles) {
& $place 2 21 (4096 + $ColsFrom); & $place 3 18 $ColsAt; & $imm 6 4096; & $next; & $send
& $place 2 21 (4096 + $UpTablesFrom); & $place 3 18 $UpTablesAt; & $imm 6 $UpTotal; & $next; & $send
& $place 2 21 (4096 + $DownTablesFrom); & $place 3 18 $DownTablesAt; & $imm 6 $DownTotal; & $next; & $send
& $place 2 21 4096; & $place 3 18 $ParamsAt; & $imm 6 $ParamsBytes; & $next; & $send
& $place 26 21 (4096 + $WeightsFrom); & $op @{Op = 'imm'; d = 20; i = 0 }; & $op @{Op = 'imm'; d = 16; i = 0 }
foreach ($one in 1..($Places - 1)) { Add-Ask }
& $to 72
# every row's activations, from all four threads, before the first multiply
& $from; & $op @{Op = 'imm'; d = 17; i = 0 }; foreach ($w in 0..($Threads - 1)) { & $above ($ActsWords + 128 * $w) 17 0 176 }; & $to 64
& $op @{Op = 'hwticks'; d = 14 }; & $write 23 136 14
& $op @{Op = 'imm'; d = 17; i = 0 }; & $op @{Op = 'imm'; d = 19; i = 0 }
& $label 'piece'
Add-MatrixPass 'up' $UpTiles 40 $ActsAt $false
Add-MatrixPass 'down' $DownTiles 8 $CodesAt $true
& $more 19 1; & $imm 1 $Pieces; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'piece' }
} else {
. "$PSScriptRoot/MlpHalf.Roles.ps1"
Add-MatrixRole
}
& $op @{Op = 'dmwait'; d = 0 }
& $op @{Op = 'hwticks'; d = 14 }; & $read 15 23 136; & $r3 'sub' 14 14 15; & $write 23 (76 + $Phases) 14
& $from; & $imm 17 ($Total - 1); foreach ($w in 0..($Threads - 1)) { & $above (1280 + 128 * $w) 17 0 176 }
foreach ($w in 0..($Threads - 1)) { & $op @{Op = 'load'; d = 0; s = 23; Offset = (768 + 4 * $w) }; & $place 1 23 788; & $op @{Op = 'got-call'; Import = 'qurt_thread_join'; d = 14 } }
& $to 96
# the four threads' counts, lane by lane: 32 of codes cut, then 32 of saturated additions
& $place 6 18 ($WorkAt + $CountAt); & $place 7 23 $CountOut
foreach ($part in 0, 1) {
    foreach ($l in 0..31) {
        & $read 1 6 (4 * $l); foreach ($w in 1..($Threads - 1)) { & $place 2 6 ($w * $WorkBytes); & $read 2 2 (4 * $l); & $r3 'add' 1 1 2 }
        & $write 7 (128 * $part + 4 * $l) 1
    }
    & $place 6 6 ($SatAt - $CountAt)
}
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# ---- a fold thread. r0: its numbers. r16 a row, r17 the piece, r18 the parameters, r19 its work room, r20 fast memory, r21 record and output, r22 the piece's N,
# r23 the tile of all, r24 H, r25 codes' place, r26 the tile in the pass, r27 w, r28 its clock
function Add-Wait { & $above 512 23 0 176 21 }
function Add-Folded { & $op @{Op = 'syncht' }; & $more 23 1; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 7 }; & $r3 'add' 1 21 1; & $write 1 1280 23 }
# FoldPlanes's r0: the planes of tile r23 and this thread's rows
function Add-Planes { & $op @{Op = 'imm'; d = 5; i = ($OldRoles ? 1 : $PlanePlaces - 1) }; & $r3 'and' 0 23 5; & $imm 5 $UpPlanes; & $r3 'mpyi' 0 0 5; & $place 1 20 $PlanesAt; & $r3 'add' 0 0 1; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 9 }; & $r3 'add' 0 0 1 }
$script:threadStep = $j.Count; & $label 'fold_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'addi'; d = 22; s = 16; i = 0 }; & $read 27 22 8
# its rows: residual add, floats, 1 / RMS (x1 stays in the output for the end)
if (!$OutProj) {
& $mine; & $read 21 22 4; & $read 20 22 16; & $op @{Op = 'addi'; d = 23; s = 21; i = 0 }
Add-Part 'a_' $joinPart
& $spent 136
# its rows' step: floats from the join, tables from buffer 2, activations straight into fast memory
& $mine; & $place 23 21 $RowOut; & $place 20 21 $FloatsOut; & $op @{Op = 'asl-i'; d = 16; s = 27; i = 4 }; & $imm 1 20480; & $r3 'mpyi' 1 16 1; & $r3 'add' 20 20 1
& $read 21 22 12; & $place 21 21 ($RowFrom - 4096)
Add-Part 'b_' $rowPart
} else { & $mine }
& $read 21 22 4; & $op @{Op = 'syncht' }; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 7 }; & $r3 'add' 1 21 1; & $imm 5 1; & $write 1 $ActsWords 5
& $spent 152
& $read 20 22 0; & $read 18 22 12
& $imm 1 $WorkBytes; & $r3 'mpyi' 19 27 1; & $place 1 20 $WorkAt; & $r3 'add' 19 19 1
& $place 22 20 $NAt; & $place 24 19 $HAt
# its counts, SiluTimes' second factor (2^30) and record (8 sets of 128, the value of 1 = 2^-23, its tables at 256)
& $r3 'vxor' 0 0 0; & $place 9 19 $CountAt; & $store 0 9; & $place 9 19 $SatAt; & $store 0 9
& $splat 0 0x40000000L; & $place 9 19 $OnesAt
& $loop 32 'ones'
& $store 0 9; & $more 9 128
& $op @{Op = 'endloop0' }
& $place 9 19 $RecordAt; & $imm 5 8; & $write 9 0 5; & $imm 5 (104 -shl 23); & $write 9 4 5; & $place 10 18 896
foreach ($k in 0..2) { & $load $k 10 (128 * $k); & $store $k 9 (256 + 128 * $k) }
# from here on the parameters are the copy in fast memory: it is used only after the first up tile, which the first thread multiplies after the copy is done
& $place 18 20 $ParamsAt
# its 16 rows of every tile's sums start at 0
& $r3 'vxor' 0 0 0; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 11 }; & $place 2 20 $SumAt; & $r3 'add' 1 1 2; & $imm 2 $DownTiles; & $imm 3 1024; & $imm 4 7168
& $op @{Op = 'loop0-r'; s = 2; Label = 'start' }; & $label 'start'
foreach ($half in 0, 1) { foreach ($k in 0..7) { & $store 0 1 (128 * $k) }; & $r3 'add' 1 1 $(if ($half) { 4 } else { 3 }) }
& $op @{Op = 'endloop0' }
$addDown = {
# v = (N >> shift) + ((N >> (shift - 1)) & 1); sum' = sum + v; where that overflows, the largest or smallest int32, by the sum's sign, and one more count
& $read 1 18 16; & $op @{Op = 'addi'; d = 2; s = 1; i = -1 }; & $imm 3 31
& $splat 30 1; & $splat 29 2147483647L; & $r3 'vxor' 31 31 31
& $place 6 19 $FoldAt; & $op @{Op = 'asl-i'; d = 7; s = 26; i = 13 }; & $op @{Op = 'asl-i'; d = 5; s = 27; i = 11 }; & $r3 'add' 7 7 5; & $place 5 20 $SumAt; & $r3 'add' 7 7 5
if ($PlainAdd) {
& $place 10 19 $SatAt; & $load 20 10; & $imm 9 16
& $op @{Op = 'loop0-r'; s = 9; Label = 'add_rows' }; & $label 'add_rows'
& $load 0 6; & $load 1 7
& $r3 'vasr-w' 2 0 1; & $r3 'vasr-w' 3 0 2; & $r3 'vand' 3 3 30; & $r3 'vadd-w' 2 2 3
& $r3 'vadd-w' 4 1 2; & $r3 'vxor' 5 1 4; & $r3 'vxor' 6 2 4; & $r3 'vand' 5 5 6
& $r3 'vcmp-gt-w' 0 31 5
& $r3 'vasr-w' 7 1 3; & $r3 'vxor' 7 7 29; & $r3 'vsub-w' 7 7 4
& $op @{Op = 'vadd-w-q'; u = 0; x = 4; s = 7 }; & $op @{Op = 'vadd-w-q'; u = 0; x = 20; s = 30 }
& $store 4 7
& $more 6 128; & $more 7 128
& $op @{Op = 'endloop0' }
} else {
& $place 10 19 $SatAt; & $load 20 10; & $imm 9 8
& $op @{Op = 'loop0-r'; s = 9; Label = 'add_rows' }; & $label 'add_rows'
foreach ($k in 0, 1) { & $load (8 * $k) 6 (128 * $k); & $load (8 * $k + 1) 7 (128 * $k) }
foreach ($k in 0, 1) {
    $v_ = 8 * $k
    & $r3 'vasr-w' ($v_ + 2) $v_ 1; & $r3 'vasr-w' ($v_ + 3) $v_ 2; & $r3 'vand' ($v_ + 3) ($v_ + 3) 30; & $r3 'vadd-w' ($v_ + 2) ($v_ + 2) ($v_ + 3)
    & $r3 'vadd-w' ($v_ + 4) ($v_ + 1) ($v_ + 2); & $r3 'vxor' ($v_ + 5) ($v_ + 1) ($v_ + 4); & $r3 'vxor' ($v_ + 6) ($v_ + 2) ($v_ + 4); & $r3 'vand' ($v_ + 5) ($v_ + 5) ($v_ + 6)
    & $r3 'vcmp-gt-w' $k 31 ($v_ + 5)
    & $r3 'vasr-w' ($v_ + 7) ($v_ + 1) 3; & $r3 'vxor' ($v_ + 7) ($v_ + 7) 29; & $r3 'vsub-w' ($v_ + 7) ($v_ + 7) ($v_ + 4)
    & $op @{Op = 'vadd-w-q'; u = $k; x = ($v_ + 4); s = ($v_ + 7) }; & $op @{Op = 'vadd-w-q'; u = $k; x = 20; s = 30 }
    & $store ($v_ + 4) 7 (128 * $k)
}
& $more 6 256; & $more 7 256
& $op @{Op = 'endloop0' }
}
& $store 20 10
}
if ($OldRoles) {
& $op @{Op = 'imm'; d = 23; i = 0 }; & $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'fold_piece'
# ---- gate's and up's 64 tiles: N of its rows
& $op @{Op = 'imm'; d = 26; i = 0 }
& $label 'fold_up'
Add-Wait; & $mine
Add-Planes
& $op @{Op = 'asl-i'; d = 5; s = 17; i = 6 }; & $r3 'add' 5 5 26; & $imm 1 $UpTable; & $r3 'mpyi' 1 5 1; & $place 2 20 $UpTablesAt; & $r3 'add' 1 1 2; & $op @{Op = 'addi'; d = 2; s = 1; i = 2560 }
& $op @{Op = 'asl-i'; d = 3; s = 26; i = 13 }; & $r3 'add' 3 3 22; & $op @{Op = 'asl-i'; d = 5; s = 27; i = 11 }; & $r3 'add' 3 3 5; & $imm 4 40; & $imm 5 1
Add-Kernel ([FoldKernels]::FoldPlanes('up'))
Add-Folded; & $spent 116
& $more 26 1; & $imm 5 $UpTiles; & $op @{Op = 'gtu'; d = 0; s = 5; t = 26 }; & $op @{Op = 'jump-p'; u = 0; Label = 'fold_up' }
# ---- the inner stage of its 16 rows
& $mine
& $op @{Op = 'asl-i'; d = 16; s = 27; i = 4 }
& $label 'inner_row'
Add-InnerRow
& $more 16 1; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 4 }; & $more 1 16; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = 'inner_row' }
& $op @{Op = 'syncht' }; & $op @{Op = 'asl-i'; d = 1; s = 27; i = 7 }; & $r3 'add' 1 21 1; & $op @{Op = 'addi'; d = 5; s = 17; i = 1 }; & $write 1 $CodedWords 5
& $spent 100
# ---- down's 160 tiles: N of its rows, shifted and added
& $op @{Op = 'imm'; d = 26; i = 0 }
& $label 'fold_down'
Add-Wait; & $mine
Add-Planes
& $imm 1 $DownTiles; & $r3 'mpyi' 5 17 1; & $r3 'add' 5 5 26; & $imm 1 $DownTable; & $r3 'mpyi' 1 5 1; & $place 2 20 $DownTablesAt; & $r3 'add' 1 1 2; & $op @{Op = 'addi'; d = 2; s = 1; i = 512 }
& $place 3 19 $FoldAt; & $imm 4 8; & $imm 5 1
Add-Kernel ([FoldKernels]::FoldPlanes('down'))
& $addDown
Add-Folded; & $spent 116
& $more 26 1; & $imm 5 $DownTiles; & $op @{Op = 'gtu'; d = 0; s = 5; t = 26 }; & $op @{Op = 'jump-p'; u = 0; Label = 'fold_down' }
& $more 17 1; & $imm 5 $Pieces; & $op @{Op = 'gtu'; d = 0; s = 5; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'fold_piece' }
} else {
    Add-RowRole
}
# ---- x2 = x1 + ((sum R + 2^14) >> 15, shifted down by the column's places with rounding), in place, its 16 rows: a tile's row is 32 columns in a row
if (!$Projections) {
& $mine
& $read 5 18 20; & $op @{Op = 'vsplat'; d = 30; s = 5 }; & $splat 29 1
& $op @{Op = 'asl-i'; d = 16; s = 27; i = 4 }; & $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'residual_row'
& $imm 1 20480; & $r3 'mpyi' 1 16 1; & $r3 'add' 7 21 1; & $place 7 7 4096
& $op @{Op = 'asl-i'; d = 6; s = 16; i = 7 }; & $place 5 20 $SumAt; & $r3 'add' 6 6 5
& $place 8 18 $PlacesFrom
& $loop 160 'residual'
& $load 0 6; & $load 1 7; & $load 2 8
& $r3 'vmpyo-w-h-rnd' 3 0 30; & $r3 'vsub-w' 4 2 29; & $r3 'vasr-wv' 5 3 2; & $r3 'vasr-wv' 6 3 4; & $r3 'vand' 6 6 29; & $r3 'vadd-w' 5 5 6; & $r3 'vadd-w' 5 5 1
& $store 5 7
& $imm 1 8192; & $r3 'add' 6 6 1; & $more 7 128; & $more 8 128
& $op @{Op = 'endloop0' }
& $more 16 1; & $more 17 1; & $imm 1 16; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'residual_row' }
& $op @{Op = 'syncht' }
# the first thread's residual time alone is kept
& $when 27 0 'timed'; & $jump 'done'
& $label 'timed'; & $spent 132
& $label 'done'
} else { & $op @{Op = 'syncht' } }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $op @{Op = 'syncht' }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'got-call'; Import = 'qurt_thread_exit'; d = 14 }

# as in the Kokoro generator and the joined block: the fold threads' loop bodies in packets (PSC's planner), a body that has a label, a jump or packets already left as it is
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
if ($RowSteps) {
    $a_ = 0; while ($j[$a_].Op -ne 'label' -or $j[$a_].Name -ne 'hook_row') { $a_++ }; $b_ = $a_; while ($j[$b_].Op -ne 'label' -or $j[$b_].Name -ne 'hook_row_end') { $b_++ }
    [IO.File]::WriteAllText($RowSteps, ([Management.Automation.PSSerializer]::Serialize($j.GetRange($a_, $b_ - $a_ + 1).ToArray(), 4)))
}
$layout = [ordered]@{ Tiles = 1; InputBytes = 2621440; WeightBytes = 4096 + $WeightsEnd; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$at = $front.IndexOf($j[$script:threadStep]); $pcs = @(foreach ($n in $script:pcSteps) { $front.IndexOf($j[$n]) })
if ($at -lt 0 -or $pcs -contains -1) { throw 'The wrapper changed the job steps.' }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_mlphalf_skel.so', 'bg_mlphalf_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)) }
$made = Build
[long[]]$deltas = foreach ($pc in $pcs) { [long]$made.Layout.At[$at] - [long]$made.Layout.At[$pc] }
foreach ($w in 0..($Threads - 1)) { $front[$front.IndexOf($j[$script:loSteps[$w]])].i = $deltas[$w] -band 65535; $front[$front.IndexOf($j[$script:hiSteps[$w]])].i = ($deltas[$w] -shr 16) -band 65535 }
$made = Build; foreach ($w in 0..($Threads - 1)) { if ([long]$made.Layout.At[$at] - [long]$made.Layout.At[$pcs[$w]] -ne $deltas[$w]) { throw 'The layout moved.' } }
[byte[]]$library = $made.Bytes
[uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $library.Length; $i += 4) { if ([BitConverter]::ToUInt32($library, $i) -eq $known) { $i } }
if ($where.Count -ne $script:emitted) { throw "The weight.n word stands $($where.Count) times, not $($script:emitted)." }
foreach ($spot in $where) { $library[$spot] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_mlphalf_skel.so", $library)
"Mlphalf Library SHA256=$((Get-FileHash "$Out/libbg_mlphalf_skel.so").Hash) Bytes=$($library.Length) GivenBytes=$($layout.WeightBytes) VtcmUsed=$($OldRoles ? $RingAt + $Places * $UpWeights : $PlanesAt + $PlanePlaces * $UpPlanes) PackedLoops=$packedLoops Serial=$([int][bool]$Serial) TwoPlaces=$([int][bool]$TwoPlaces) PlainAdd=$([int][bool]$PlainAdd) VectorJoin=$([int][bool]$VectorJoin) OldRoles=$([int][bool]$OldRoles) NearDescriptors=$([int][bool]$NearDescriptors) IntegerJoin=$([int][bool]$IntegerJoin) Projections=$([int][bool]$Projections) PscSHA256=$($script:Psc.SHA256)"
