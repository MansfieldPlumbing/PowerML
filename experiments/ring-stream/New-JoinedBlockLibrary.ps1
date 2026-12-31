#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the whole joined MLP block, one call: gate and up, SiLU and the turn, 8-bit codes, down.

.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. Stage 1's matrix pass and fold (New-JoinedLibrary.ps1), twice, with between them the row stage on the
same four threads. Fixed roles: the first thread moves weights by DMA and runs the matrix unit; four threads fold each tile while the matrix unit goes on, then each
takes 16 of the 64 rows, then fold down's tiles.

The row stage is scalar float code and its SiLU is APPROXIMATE: the sigmoid comes from a table of 1,024 straight pieces over -16 to 16. It is not for a production path.
For each row: h = (gate's N x step x 2^(Eo - 25)) x sigmoid of it x (up's likewise) x down's sign; a Walsh-Hadamard transform of the 1,024; the row's peak; codes
q = chop(h 127 / peak + 128.5) written straight into fast memory in the matrix unit's order; step' = peak / (127 x 32). N of gate and up never leaves fast memory.

Buffers: 1: gate's and up's activations. 2: word 2 mode (bit 0: layer first; bit 1: at the end copy gate's and up's N out, for checking), then from 4,096: gate and up
weights (64 tiles x 40,960), their tables (x 10,496), down's weights (160 x 8,192), their tables (x 2,304), the row stage's numbers (New-JoinedSlice.ps1: jb-rows).
3: column tables. 4: record (0, 8 first and last tick, 44 done, 112 multiplying, 116 weights, 120 a free place, 124 first transfers, 128 the fold's end, 132 and 136 one
fold thread at work and waiting, 140 the first thread's wait for the row stage, 176 timed out, 180 one thread's row stage), from 4,096 down's N (160 x 8,192), then at
1,314,816 each row's step' (float), at 1,318,912 room for gate's and up's N, stacks, a buffer a thread, and in mode 1 the planes.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath,
    # multiply pairs a coefficient takes in gate and up, and in down: as their tables were made
    [ValidateSet(1, 2)][int]$Pairs = 1, [ValidateSet(1, 2)][int]$DownPairs = 1, [long]$VtcmBytes = 8388608, [string]$LibraryName = 'block',
    # Which: First is the block as it first ran. Tight folds with PSC's FoldPlanes, its tables brought into fast memory by DMA before the first tile; First's threads read
    # them from DDR through the cache. Close is Tight with PSC's SiluTimes in place of the table SiLU; gate and up then have one unit each and up's outputs have down's signs.
    # The files of a folder of New-BlockFixture.ps1 fit one of the three. Tight gives First's numbers to the bit.
    [ValidateSet('First', 'Tight', 'Close')][string]$Which = 'First')
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"

# fast memory: weights ring at 0 (two places, either pass), then
[long]$ActAt = 131072; [long]$TablesAt = 458752; [long]$PlanesAt = 524288; [long]$NAt = 1048576; [long]$DownActAt = 1572864; [long]$DownPlanesAt = 1703936
$one = @{ Name = 'up'; Tiles = 64; Depth = 160; Offset = 0; ActAt = $ActAt; PlanesAt = $PlanesAt; Pairs = $Pairs }
$two = @{ Name = 'down'; Tiles = 160; Depth = 32; Offset = 64; ActAt = $DownActAt; PlanesAt = $DownPlanesAt; Pairs = $DownPairs }
foreach ($pass in $one, $two) { $pass.Groups = $pass.Depth / 4; $pass.WeightBytes = 256 * $pass.Depth; $pass.PlaneBytes = 4096 * $pass.Groups; $pass.TableBytes = (256 * $pass.Groups + 128 + 255) -band -256 }
if ($Which -ne 'First') {
    if ($Pairs -ne 1 -or $DownPairs -ne 1) { throw 'The tight fold takes one multiply pair.' }
    # PSC's kernels are scripts on top of its compiled HexagonExecution faculty
    $kernels = Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Folds.ps1'; if (!(Test-Path -LiteralPath $kernels)) { throw "This PSC has no $(Split-Path -Leaf $kernels)." }
    . "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out; . $kernels
    # a table is 64 bytes a group and then the seed; both passes' tables one behind the other in fast memory
    [long]$tight = 2097152; foreach ($pass in $one, $two) { $pass.TightTile = 64 * $pass.Groups + 128; $pass.TightBytes = $pass.Tiles * $pass.TightTile; $pass.TightAt = $tight; $tight += $pass.TightBytes }
}
# a kernel's steps between its own Enter and Leave: here the thread's registers are already saved, and a kernel only takes r0 to r15
function Add-Kernel([hashtable[]]$Steps) { foreach ($step_ in $Steps[7..($Steps.Length - 8)]) { & $op $step_ } }
# buffer 2
[long]$at = 4096
foreach ($pass in $one, $two) { $pass.Weights = $at; $at += $pass.Tiles * $pass.WeightBytes; $pass.Tables = $at; $at += $pass.Tiles * $pass.TableBytes }
[long]$RowsAt = $at; [long]$GivenBytes = $at + 13312
# the output
[long]$StepsOut = 4096 + 160 * 8192; [long]$NOut = $StepsOut + 4096; [long]$Stacks = $NOut + 64 * 8192; [long]$RowBuffers = $Stacks + 32768; [long]$PlanesOut = $RowBuffers + 65536
$layout = [ordered]@{ Tiles = 1; InputBytes = 2048 * $one.Depth; WeightBytes = $GivenBytes; ParameterBytes = 4096; OutputBytes = $PlanesOut; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $PlanesOut / 2; ResidentPayloads = $true }
[int]$FoldThreads = 4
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

# ---- one matrix pass of the first thread. r14, r15 clocks; r16 layer first; r17 tile; r18 fast memory, r20 activations, r21 buffer 2, r22 column tables, r23 record
function Add-MatrixPass($pass) {
    $n = $pass.Name; $tiles = $pass.Tiles; $groups = $pass.Groups
    & $place 2 21 $pass.Weights; & $place 3 18 0; & $imm 6 $pass.WeightBytes; & $next; & $write 23 144 1; & $send
    & $op @{Op = 'imm'; d = 17; i = 0 }
    & $label "tile_$n"
    & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $read 1 5 144
    & $from; & $wait
    & $imm 1 1; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = "first_$n" }
    & $to 116; & $jump "have_$n"
    & $label "first_$n"; & $to 124
    & $label "have_$n"
    & $op @{Op = 'addi'; d = 8; s = 17; i = 1 }; & $imm 1 $tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 8 }; & $op @{Op = 'jump-p'; u = 0; Label = "ask_$n" }; & $jump "asked_$n"
    & $label "ask_$n"; & $imm 5 $pass.WeightBytes; & $op @{Op = 'mpyi'; d = 2; s = 8; t = 5 }; & $place 1 21 $pass.Weights; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
    & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 3; s = 8; t = 5 }; & $imm 5 $pass.WeightBytes; & $op @{Op = 'mpyi'; d = 3; s = 3; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 18 }
    & $imm 6 $pass.WeightBytes; & $next; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 8; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $write 5 144 1; & $send
    & $label "asked_$n"
    & $when 16 1 "free_$n"
    & $from; & $place 6 17 $pass.Offset; foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 6 2 176 }; & $to 120
    & $label "free_$n"
    & $from
    & $place 10 18 $pass.ActAt; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 12; s = 17; t = 5 }; & $imm 5 $pass.WeightBytes; & $op @{Op = 'mpyi'; d = 12; s = 12; t = 5 }; & $op @{Op = 'add'; d = 12; s = 12; t = 18 }
    & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 9; s = 17; t = 5 }; & $imm 5 $pass.PlaneBytes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 18 $pass.PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
    & $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 4096; & $place 8 18 $TablesAt; & $imm 7 $groups
    & $op @{Op = 'loop0-r'; s = 7; Label = "groups_$n" }; & $label "groups_$n"
    & $op @{Op = 'mxclracc' }
    foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; $script:emitted++; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 } }
    & $op @{Op = 'imm'; d = 11; i = 0 }
    foreach ($p in 0..1) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 5; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 5; t = 11 } }
    & $op @{Op = 'add'; d = 9; s = 9; t = 4 }
    & $op @{Op = 'endloop0' }
    & $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $to 112
    & $when 16 0 "publish_$n"
    & $imm 6 $pass.PlaneBytes; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 2; s = 17; t = 5 }; & $op @{Op = 'mpyi'; d = 2; s = 2; t = 6 }; & $place 1 18 $pass.PlanesAt; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
    & $op @{Op = 'mpyi'; d = 3; s = 17; t = 6 }; & $place 1 23 $PlanesOut; & $op @{Op = 'add'; d = 3; s = 3; t = 1 }
    & $next; & $send; & $read 1 23 160; & $op @{Op = 'addi'; d = 1; s = 1; i = -1 }; & $wait
    & $label "publish_$n"
    & $place 5 17 ($pass.Offset + 1); & $op @{Op = 'syncht' }; & $write 23 512 5
    & $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = "tile_$n" }
}

# ---- one fold pass of a fold thread. r16 its numbers, r17 fast memory, r18 record, r19 w, r20 layer first, r21 buffer 2, r23 tile, r26 its counter
function Add-FoldPass($pass) {
    $n = $pass.Name; $tiles = $pass.Tiles; $groups = $pass.Groups; $pairs = $pass.Pairs
    & $op @{Op = 'imm'; d = 23; i = 0 }
    & $label "fold_tile_$n"
    & $from
    & $when 20 0 "fold_next_$n"
    & $imm 1 ($pass.Offset + $tiles - 1); & $above 512 1 0 176 18; & $jump "fold_there_$n"
    & $label "fold_next_$n"; & $place 1 23 $pass.Offset; & $above 512 1 0 176 18
    & $label "fold_there_$n"
    & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 16 44; & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 16 44 15
    & $from
    & $when 20 0 "planes_fast_$n"
    & $imm 5 $pass.PlaneBytes; & $op @{Op = 'mpyi'; d = 9; s = 23; t = 5 }; & $place 1 18 $PlanesOut; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
    & $op @{Op = 'addi'; d = 1; s = 9; i = 0 }; & $imm 2 ($pass.PlaneBytes / 128); & $op @{Op = 'loop0-r'; s = 2; Label = "fold_drop_$n" }; & $label "fold_drop_$n"; & $op @{Op = 'dcinva'; s = 1 }; & $op @{Op = 'addi'; d = 1; s = 1; i = 128 }; & $op @{Op = 'endloop0' }
    & $op @{Op = 'syncht' }; & $jump "planes_set_$n"
    & $label "planes_fast_$n"; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 9; s = 23; t = 5 }; & $imm 5 $pass.PlaneBytes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 17 $pass.PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
    & $label "planes_set_$n"
    & $imm 5 $pass.TableBytes; & $op @{Op = 'mpyi'; d = 6; s = 23; t = 5 }; & $place 1 21 $pass.Tables; & $op @{Op = 'add'; d = 6; s = 6; t = 1 }
    if ($Which -ne 'First') { Add-TightFold $pass; return }
    # gate's and up's N stays in fast memory, down's goes to the output
    & $imm 5 8192; & $op @{Op = 'mpyi'; d = 8; s = 23; t = 5 }
    if ($pass.Name -eq 'up') { & $place 1 17 $NAt } else { & $place 1 18 4096 }
    & $op @{Op = 'add'; d = 8; s = 8; t = 1 }
    & $read 13 16 28; & $read 12 16 32; & $op @{Op = 'asl-i'; d = 5; s = 13; i = 9 }; & $op @{Op = 'add'; d = 8; s = 8; t = 5 }
    & $place 1 6 (256 * $groups); & $op @{Op = 'vload'; d = 31; s = 1; Offset = 0 }
    & $op @{Op = 'imm'; d = 7; i = 11 }; & $imm 4 $groups
    & $label "fold_rows_$n"
    foreach ($v in 0..7) { & $op @{Op = 'vxor'; d = $v; s = $v; t = $v } }
    & $op @{Op = 'asl-i'; d = 1; s = 13; i = 7 }; & $op @{Op = 'add'; d = 2; s = 9; t = 1 }; & $place 3 2 2048; & $op @{Op = 'addi'; d = 10; s = 6; i = 0 }; & $imm 5 4096
    & $op @{Op = 'loop0-r'; s = 4; Label = "fold_groups_$n" }; & $label "fold_groups_$n"
    $inner = $j.Count
    & $op @{Op = 'vload'; d = 8; s = 2; Offset = 0 }; & $op @{Op = 'vload'; d = 9; s = 3; Offset = 0 }
    & $op @{Op = 'vload'; d = 10; s = 10; Offset = 0 }; if ($pairs -eq 2) { & $op @{Op = 'vload'; d = 11; s = 10; Offset = 128 } }
    & $op @{Op = 'vshuffe-b'; d = 12; s = 9; t = 8 }; & $op @{Op = 'vshuffo-b'; d = 13; s = 9; t = 8 }
    & $op @{Op = 'vmpy-acc-ww-h-h'; d = 0; s = 12; t = 10 }; & $op @{Op = 'vmpy-acc-ww-h-h'; d = 2; s = 13; t = 10 }
    if ($pairs -eq 2) { & $op @{Op = 'vmpy-acc-ww-h-h'; d = 4; s = 12; t = 11 }; & $op @{Op = 'vmpy-acc-ww-h-h'; d = 6; s = 13; t = 11 } }
    & $op @{Op = 'add'; d = 2; s = 2; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 5 }; & $op @{Op = 'addi'; d = 10; s = 10; i = 256 }
    Group-Body $inner
    & $op @{Op = 'endloop0' }
    foreach ($v in 0..3) { if ($pairs -eq 2) { & $op @{Op = 'vasl-w'; d = (4 + $v); s = (4 + $v); t = 7 }; & $op @{Op = 'vadd-w'; d = $v; s = $v; t = (4 + $v) } }; & $op @{Op = 'vsub-w'; d = $v; s = $v; t = 31 } }
    & $op @{Op = 'vstore'; t = 0; s = 8; Offset = 0 }; & $op @{Op = 'vstore'; t = 2; s = 8; Offset = 128 }; & $op @{Op = 'vstore'; t = 1; s = 8; Offset = 256 }; & $op @{Op = 'vstore'; t = 3; s = 8; Offset = 384 }
    & $op @{Op = 'addi'; d = 8; s = 8; i = 512 }; & $op @{Op = 'addi'; d = 13; s = 13; i = 1 }; & $op @{Op = 'gtu'; d = 0; s = 12; t = 13 }; & $op @{Op = 'jump-p'; u = 0; Label = "fold_rows_$n" }
    Add-FoldEnd $pass
}
function Add-FoldEnd($pass) {
    $n = $pass.Name; $tiles = $pass.Tiles
    & $op @{Op = 'syncht' }
    & $op @{Op = 'addi'; d = 23; s = 23; i = 1 }; & $place 5 23 $pass.Offset; & $write 26 0 5
    & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 16 40; & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 16 40 15
    & $imm 5 $tiles; & $op @{Op = 'gtu'; d = 0; s = 5; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = "fold_tile_$n" }
}
# One tile by FoldPlanes: r9 has its planes, r23 its number.
function Add-TightFold($pass) {
    $n = $pass.Name
    & $imm 5 $pass.TightTile; & $op @{Op = 'mpyi'; d = 6; s = 23; t = 5 }; & $place 1 17 $pass.TightAt; & $op @{Op = 'add'; d = 6; s = 6; t = 1 }
    & $read 13 16 28; & $op @{Op = 'asl-i'; d = 1; s = 13; i = 7 }; & $op @{Op = 'add'; d = 0; s = 9; t = 1 }
    if ($n -eq 'down') { & $place 1 18 4096 } else { & $place 1 17 $NAt }
    if ($Which -eq 'Close' -and $n -eq 'up') {
        # a row of gate's 1,024 numbers in one piece, 4,096 bytes a row, and up's behind all of gate's
        & $op @{Op = 'imm'; d = 5; i = 31 }; & $op @{Op = 'and'; d = 3; s = 23; t = 5 }; & $op @{Op = 'asl-i'; d = 3; s = 3; i = 7 }; & $op @{Op = 'lsr-i'; d = 5; s = 23; i = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 18 }
        & $op @{Op = 'add'; d = 3; s = 3; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 13; i = 14 }
    } else { & $imm 5 8192; & $op @{Op = 'mpyi'; d = 3; s = 23; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 13; i = 9 } }
    & $op @{Op = 'add'; d = 3; s = 3; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 1 }
    & $op @{Op = 'addi'; d = 1; s = 6; i = 0 }; & $op @{Op = 'addi'; d = 2; s = 6; i = (64 * $pass.Groups) }; & $imm 4 $pass.Groups; & $op @{Op = 'imm'; d = 5; i = 1 }
    if ($Which -eq 'Close' -and $n -eq 'up') { & $imm 6 4096; Add-Kernel ([FoldKernels]::FoldPlanes("tight_$n", $true)) } else { Add-Kernel ([FoldKernels]::FoldPlanes("tight_$n")) }
    Add-FoldEnd $pass
}

# the steps from $from_ on, in packets by PSC's grouping
function Group-Body([int]$from_) {
    $body = $j.GetRange($from_, $j.Count - $from_).ToArray(); $plan = [HexagonPackets]::Plan($script:Hexagon, [HexagonStep]::FromTables($script:Hexagon, [object[]]$body), [HexagonPacketOptions]::Create(4, 15, $true))
    $j.RemoveRange($from_, $j.Count - $from_); for ($k = 0; $k -lt $body.Length; $k++) { $one_ = $body[$plan.Order[$k]]; if ($plan.Join[$k]) { $one_ = $one_.Clone(); $one_.Pack = 1 }; $j.Add($one_) }
}
$float = { param([int]$r, [double]$v) & $imm $r ([BitConverter]::SingleToUInt32Bits([float]$v)) }
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }

# ---- the row stage of a fold thread, all on the vector unit, integers; APPROXIMATE (the SiLU, and two places where bits are dropped). r19 w; r22 the row stage's
# numbers; r23 row; r24 one past the last; r27 the thread's buffer: the row's 1,024 int32 at 0, a scratch vector at 8,192, the codes of four rows at 12,288.
#   1. g = N_gate step 2^(Eo-25) in steps of 1/512, int16, saturated at 64; SiLU by PSC's table (GateBytes' steps); h = SiLU(g) N_up, each column brought to up's
#      largest exponent, times down's sign; the row's largest |h|
#   2. h shifted so that the transform's 1,024 terms fit in 32 bits; Walsh-Hadamard: five stages inside a vector (vshuff pairs), five between vectors
#   3. the row's peak; int16 = the top half of h << a; codes = round(int16 x gain) + 128; four rows' codes are turned from [4 blocks of 32] to [4 rows of 32] a block
#   4. step' = peak x the value of one unit / (127 x 32)
function Add-Fold-Lanes([int]$v, [int]$t_, [string]$o) {
    foreach ($n in 64, 32, 16, 8, 4) {
        if ($n -lt 8) { & $op @{Op = 'valign-imm'; d = $t_; s = $v; t = $v; i = $n } } else { & $imm 7 $n; & $op @{Op = 'valign'; d = $t_; s = $v; t = $v; r = 7 } }
        & $r3 $o $v $v $t_
    }
}
function Add-RowStage {
    & $op @{Op = 'asl-i'; d = 23; s = 19; i = 4 }; & $op @{Op = 'addi'; d = 24; s = 23; i = 16 }
    & $place 22 21 $RowsAt
    & $op @{Op = 'asl-i'; d = 1; s = 19; i = 14 }; & $place 27 18 $RowBuffers; & $r3 'add' 27 27 1
    & $label 'row'
    if ($Which -eq 'Close') { Add-CloseGate } else { Add-TableGate }
    Add-RowRest
}
# part 1 as it first ran
function Add-TableGate {
    # the row's step: M its mantissa in 15 bits, r8 its exponent es (step = M 2^-15 2^es), r12 the float itself
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 2 }; & $r3 'add' 1 22 1; & $read 12 1 0
    & $op @{Op = 'lsr-i'; d = 8; s = 12; i = 23 }; & $op @{Op = 'addi'; d = 8; s = 8; i = -126 }
    & $imm 1 0x7FFFFFL; & $r3 'and' 1 12 1; & $imm 2 0x800100L; & $r3 'add' 1 1 2; & $op @{Op = 'lsr-i'; d = 1; s = 1; i = 9 }; & $imm 2 32767; & $r3 'min' 1 1 2
    & $op @{Op = 'vsplat-h'; d = 31; s = 1 }; & $imm 1 4095; & $op @{Op = 'vsplat-h'; d = 30; s = 1 }; & $imm 1 63; & $op @{Op = 'vsplat-h'; d = 29; s = 1 }
    & $op @{Op = 'addi'; d = 1; s = 22; i = 512 }; & $op @{Op = 'vload'; d = 28; s = 1; Offset = 0 }; & $op @{Op = 'vload'; d = 27; s = 1; Offset = 128 }
    & $r3 'vxor' 26 26 26; & $r3 'vxor' 24 24 24; & $op @{Op = 'vsplat'; d = 25; s = 8 }
    # ---- 1: eight times 128 columns
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 7 }; & $place 9 17 $NAt; & $r3 'add' 9 9 1; & $imm 3 262144; & $r3 'add' 4 9 3
    & $op @{Op = 'addi'; d = 11; s = 22; i = 1024 }; & $op @{Op = 'addi'; d = 10; s = 27; i = 0 }; & $imm 5 8192
    foreach ($s in 0..3) { & $imm $s $s }
    & $imm 8 6; & $imm 12 9; & $imm 13 16; & $imm 6 8; & $op @{Op = 'loop0-r'; s = 6; Label = 'row_silu' }; & $label 'row_silu'
    $inner = $j.Count
    foreach ($q in 0, 1) {
        & $op @{Op = 'vload'; d = 0; s = 9; Offset = 0 }; & $r3 'add' 9 9 5; & $op @{Op = 'vload'; d = 1; s = 9; Offset = 0 }; & $r3 'add' 9 9 5
        & $op @{Op = 'vload'; d = 2; s = 11; Offset = (256 * $q) }; & $op @{Op = 'vload'; d = 3; s = 11; Offset = (256 * $q + 128) }
        & $r3 'vmpyo-w-h-rnd' 0 0 31; & $r3 'vmpyo-w-h-rnd' 1 1 31; & $r3 'vsub-w' 2 2 25; & $r3 'vsub-w' 3 3 25; & $r3 'vasr-wv' 0 0 2; & $r3 'vasr-wv' 1 1 3
        & $r3 'vsat-h-w' (4 + $q) 1 0; & $op @{Op = 'vabs-h-sat'; d = (6 + $q); s = (4 + $q) }; & $r3 'vmin-h' (6 + $q) (6 + $q) 30; & $r3 'vasr-h' (8 + $q) (6 + $q) 8
        & $r3 'vand' (6 + $q) (6 + $q) 29; & $r3 'vasl-h' (6 + $q) (6 + $q) 12
    }
    & $r3 'vshuffe-b' 8 9 8
    foreach ($s in 0..3) { $o = if ($s) { 'vlut16-or' } else { 'vlut16' }; & $op @{Op = $o; d = 16; s = 8; v = 28; x = $s }; & $op @{Op = $o; d = 18; s = 8; v = 27; x = $s } }
    foreach ($q in 0, 1) {
        & $r3 'vmpy-h-rnd-sat' (6 + $q) (6 + $q) (18 + $q); & $r3 'vadd-h-sat' (6 + $q) (6 + $q) (16 + $q); & $r3 'vasr-h' (6 + $q) (6 + $q) 8
        & $r3 'vmax-h' (4 + $q) (4 + $q) 26; & $r3 'vsub-h' (4 + $q) (4 + $q) (6 + $q)
        & $op @{Op = 'vload'; d = 10; s = 4; Offset = 0 }; & $r3 'add' 4 4 5; & $op @{Op = 'vload'; d = 11; s = 4; Offset = 0 }; & $r3 'add' 4 4 5
        & $imm 7 4096; & $r3 'add' 7 11 7; & $op @{Op = 'vload'; d = 12; s = 7; Offset = (256 * $q) }; & $op @{Op = 'vload'; d = 13; s = 7; Offset = (256 * $q + 128) }
        & $imm 7 8192; & $r3 'add' 7 11 7; & $op @{Op = 'vload'; d = 14; s = 7; Offset = (256 * $q) }; & $op @{Op = 'vload'; d = 15; s = 7; Offset = (256 * $q + 128) }
        # the first 32 columns' SiLU stands in the low halves of the words: up to the high halves; the other's are there
        & $r3 'vasl-w' 20 (4 + $q) 13; & $r3 'vmpyo-w-h-rnd' 10 10 20; & $r3 'vmpyo-w-h-rnd' 11 11 (4 + $q)
        foreach ($k in 0, 1) { & $r3 'vasr-wv' (10 + $k) (10 + $k) (12 + $k); & $r3 'vxor' (10 + $k) (10 + $k) (14 + $k); & $r3 'vsub-w' (10 + $k) (10 + $k) (14 + $k); & $op @{Op = 'vabs-w'; d = 21; s = (10 + $k) }; & $r3 'vmax-w' 24 24 21 }
        & $op @{Op = 'vstore'; t = 10; s = 10; Offset = (256 * $q) }; & $op @{Op = 'vstore'; t = 11; s = 10; Offset = (256 * $q + 128) }
    }
    & $op @{Op = 'addi'; d = 11; s = 11; i = 512 }; & $op @{Op = 'addi'; d = 10; s = 10; i = 512 }
    Group-Body $inner
    & $op @{Op = 'endloop0' }
}
# part 1 by PSC's SiluTimes: h = SiLU(g) u in steps of 2^30 of g's unit times u's. Its record stands behind the row in the thread's buffer.
function Add-CloseGate {
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 2 }; & $r3 'add' 1 22 1; & $read 12 1 0; & $read 4 22 260; & $r3 'sfmpy' 4 4 12
    & $place 2 27 4096; & $imm 5 8; & $write 2 0 5; & $write 2 4 4
    foreach ($k in 0..2) { & $op @{Op = 'vload'; d = $k; s = 22; Offset = (512 + 128 * $k) }; & $op @{Op = 'vstore'; t = $k; s = 2; Offset = (256 + 128 * $k) } }
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 12 }; & $place 0 17 $NAt; & $r3 'add' 0 0 1; & $imm 1 262144; & $r3 'add' 1 0 1; & $op @{Op = 'addi'; d = 3; s = 27; i = 0 }
    [hashtable[]]$steps = [GateKernels]::SiluTimes('close_gate'); $from_ = $j.Count; Add-Kernel $steps
    # its loop in packets, as the others here
    $first = -1; $last = -1; for ($k = $from_; $k -lt $j.Count; $k++) { if ($j[$k].Op -eq 'label') { $first = $k + 1 } elseif ($j[$k].Op -eq 'endloop0') { $last = $k } }
    $rest = $j.GetRange($last, $j.Count - $last).ToArray(); $j.RemoveRange($last, $j.Count - $last); Group-Body $first; $j.AddRange([hashtable[]]$rest)
    & $r3 'vor' 24 25 25
}
function Add-RowRest {
    # ---- 2: r9 = p, the places dropped: the largest |h| stays under 2^20
    Add-Fold-Lanes 24 21 'vmax-w'
    & $place 1 27 8192; & $op @{Op = 'vstore'; t = 24; s = 1; Offset = 0 }; & $read 2 1 0; & $imm 3 1; & $r3 'max' 2 2 3; & $op @{Op = 'conv-w2sf'; d = 2; s = 2 }; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 23 }
    & $op @{Op = 'addi'; d = 9; s = 2; i = -146 }; & $op @{Op = 'imm'; d = 3; i = 0 }; & $r3 'max' 9 9 3; & $place 3 27 8320; & $write 3 0 9
    # eight vectors at a time: inside each pair of vectors five stages, then three between the eight
    & $op @{Op = 'addi'; d = 10; s = 27; i = 0 }; & $imm 4 4; & $imm 5 1024
    $far = 1, 2, 3, 6, 7; foreach ($s in 0..4) { & $imm $far[$s] (4 -shl $s) }
    & $op @{Op = 'loop0-r'; s = 4; Label = 'row_turn' }; & $label 'row_turn'
    $inner = $j.Count
    foreach ($k in 0..7) { & $op @{Op = 'vload'; d = $k; s = 10; Offset = (128 * $k) }; & $r3 'vasr-w' $k $k 9 }
    foreach ($s in 0..4) {
        foreach ($k in 0, 2, 4, 6) {
            & $op @{Op = 'vshuff'; d = 20; s = ($k + 1); t = $k; r = $far[$s] }; & $r3 'vadd-w' 22 20 21; & $r3 'vsub-w' 23 20 21; & $op @{Op = 'vshuff'; d = $k; s = 23; t = 22; r = $far[$s] }
        }
    }
    foreach ($k in 0, 2, 4, 6) { & $r3 'vadd-w' (8 + $k) $k ($k + 1); & $r3 'vsub-w' (9 + $k) $k ($k + 1) }
    foreach ($k in 0, 4) { foreach ($i in 0, 1) { & $r3 'vadd-w' ($k + $i) (8 + $k + $i) (10 + $k + $i); & $r3 'vsub-w' ($k + $i + 2) (8 + $k + $i) (10 + $k + $i) } }
    foreach ($i in 0..3) { & $r3 'vadd-w' (8 + $i) $i (4 + $i); & $r3 'vsub-w' (12 + $i) $i (4 + $i) }
    foreach ($k in 0..7) { & $op @{Op = 'vstore'; t = (8 + $k); s = 10; Offset = (128 * $k) } }
    & $r3 'add' 10 10 5
    Group-Body $inner
    & $op @{Op = 'endloop0' }
    # then the two stages of 8 and 16 vectors, and the row's peak in v24
    & $op @{Op = 'addi'; d = 10; s = 27; i = 0 }; & $imm 4 8; & $imm 5 1024; & $r3 'add' 11 10 5; & $r3 'add' 12 11 5; & $r3 'add' 13 12 5; & $r3 'vxor' 24 24 24
    & $op @{Op = 'loop0-r'; s = 4; Label = 'row_cross' }; & $label 'row_cross'
    $inner = $j.Count
    foreach ($k in 0..3) { & $op @{Op = 'vload'; d = $k; s = (10 + $k); Offset = 0 } }
    & $r3 'vadd-w' 4 0 1; & $r3 'vsub-w' 5 0 1; & $r3 'vadd-w' 6 2 3; & $r3 'vsub-w' 7 2 3
    & $r3 'vadd-w' 0 4 6; & $r3 'vadd-w' 1 5 7; & $r3 'vsub-w' 2 4 6; & $r3 'vsub-w' 3 5 7
    foreach ($k in 0..3) { & $op @{Op = 'vstore'; t = $k; s = (10 + $k); Offset = 0 }; & $op @{Op = 'vabs-w'; d = (8 + $k); s = $k }; & $r3 'vmax-w' 24 24 (8 + $k) }
    foreach ($k in 0..3) { & $op @{Op = 'addi'; d = (10 + $k); s = (10 + $k); i = 128 } }
    Group-Body $inner
    & $op @{Op = 'endloop0' }
    Add-Fold-Lanes 24 21 'vmax-w'
    # ---- 3: r8 the peak P, r10 places a that bring it under 2^31, r11 the gain = 127 x 32,768 / (P << a >> 16), at most 32,767
    & $place 1 27 8192; & $op @{Op = 'vstore'; t = 24; s = 1; Offset = 0 }; & $read 8 1 0; & $imm 3 1; & $r3 'max' 8 8 3
    & $op @{Op = 'conv-w2sf'; d = 2; s = 8 }; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 23 }; & $imm 10 157; & $r3 'sub' 10 10 2; & $op @{Op = 'imm'; d = 3; i = 0 }; & $r3 'max' 10 10 3
    # P << a >> 16 = P >> (16 - a), from the vector unit's copy to save a register shift
    & $r3 'vasl-w' 24 24 10; & $op @{Op = 'vstore'; t = 24; s = 1; Offset = 0 }; & $read 2 1 0; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 16 }; & $op @{Op = 'conv-w2sf'; d = 2; s = 2 }
    & $imm 4 0x7EF311C3L; & $r3 'sub' 9 4 2; & $float 5 2.0
    foreach ($k in 1..4) { & $r3 'sfmpy' 4 2 9; & $r3 'sfsub' 4 5 4; & $r3 'sfmpy' 9 9 4 }
    & $float 4 4161536.0; & $r3 'sfmpy' 9 9 4; & $op @{Op = 'conv-sf2w-chop'; d = 11; s = 9 }; & $imm 3 32767; & $r3 'min' 11 11 3
    # ---- 4: step' = P x step x 2^(Emax - 19 + p) / 4,064; p is found again, r9 was used
    & $read 3 22 256
    & $op @{Op = 'vsplat-h'; d = 30; s = 11 }; & $imm 4 0x80808080L; & $op @{Op = 'vsplat'; d = 29; s = 4 }
    # codes of this row: eight times four vectors into 128 bytes, at 12,288 + 512 q + 128 (row mod 4)
    & $op @{Op = 'addi'; d = 1; s = 27; i = 0 }; & $op @{Op = 'imm'; d = 2; i = 3 }; & $r3 'and' 2 23 2; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 7 }; & $place 5 27 12288; & $r3 'add' 2 5 2; & $imm 4 8; & $imm 5 512
    & $op @{Op = 'loop0-r'; s = 4; Label = 'row_codes' }; & $label 'row_codes'
    $inner = $j.Count
    foreach ($k in 0..3) { & $op @{Op = 'vload'; d = $k; s = 1; Offset = (128 * $k) }; & $r3 'vasl-w' $k $k 10 }
    & $r3 'vshuffo-h' 4 1 0; & $r3 'vshuffo-h' 5 3 2; & $r3 'vmpy-h-rnd-sat' 4 4 30; & $r3 'vmpy-h-rnd-sat' 5 5 30
    & $op @{Op = 'vdeal-h'; d = 6; s = 4 }; & $op @{Op = 'vdeal-h'; d = 7; s = 5 }; & $r3 'vpacke-b' 8 7 6; & $r3 'vxor' 8 8 29
    & $op @{Op = 'vstore'; t = 8; s = 2; Offset = 0 }; & $op @{Op = 'addi'; d = 1; s = 1; i = 512 }; & $r3 'add' 2 2 5
    Group-Body $inner
    & $op @{Op = 'endloop0' }
    # step', with p from the first peak: it is kept at 8,320
    & $place 1 27 8320; & $read 9 1 0
    & $r3 'add' 3 3 9; & $op @{Op = 'addi'; d = 3; s = 3; i = 108 }; & $op @{Op = 'asl-i'; d = 3; s = 3; i = 23 }
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 2 }; & $r3 'add' 1 22 1; & $read 12 1 0; & $op @{Op = 'conv-w2sf'; d = 8; s = 8 }; & $r3 'sfmpy' 8 8 12; if ($Which -eq 'Close') { & $r3 'sfmpy' 8 8 12 }; & $r3 'sfmpy' 8 8 3; & $float 4 (1.0 / 4064.0); & $r3 'sfmpy' 8 8 4
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 2 }; & $place 2 18 $StepsOut; & $r3 'add' 2 2 1; & $write 2 0 8
    # after every fourth row, the four rows' codes into fast memory
    & $op @{Op = 'imm'; d = 1; i = 3 }; & $r3 'and' 1 23 1; & $op @{Op = 'imm'; d = 0; i = 3 }; & $r3 'eq' 0 1 0; & $op @{Op = 'jump-p'; u = 0; Label = 'row_put' }; & $jump 'row_next'
    & $label 'row_put'
    & $place 1 27 12288; & $op @{Op = 'addi'; d = 2; s = 23; i = -3 }; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 5 }; & $place 3 17 $DownActAt; & $r3 'add' 2 3 2
    & $imm 4 8; & $imm 5 2048; & $imm 6 32; & $imm 7 64
    & $op @{Op = 'loop0-r'; s = 4; Label = 'row_give' }; & $label 'row_give'
    $inner = $j.Count
    foreach ($k in 0..3) { & $op @{Op = 'vload'; d = $k; s = 1; Offset = (128 * $k) } }
    & $op @{Op = 'vshuff'; d = 4; s = 1; t = 0; r = 6 }; & $op @{Op = 'vshuff'; d = 6; s = 3; t = 2; r = 6 }
    & $op @{Op = 'vshuff'; d = 8; s = 6; t = 4; r = 7 }; & $op @{Op = 'vshuff'; d = 10; s = 7; t = 5; r = 7 }
    foreach ($v in 8, 10, 9, 11) { & $op @{Op = 'vstore'; t = $v; s = 2; Offset = 0 }; & $r3 'add' 2 2 5 }
    & $op @{Op = 'addi'; d = 1; s = 1; i = 512 }
    Group-Body $inner
    & $op @{Op = 'endloop0' }
    & $label 'row_next'
    & $op @{Op = 'addi'; d = 23; s = 23; i = 1 }; & $r3 'gtu' 0 24 23; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
}
# ---- what part of unpacking PTQ1_0 costs on the vector unit, not the whole unpacking: only the base-3 digits of the bytes are got out (five a byte, the work every
# block needs), a vector at a time, from fast memory to fast memory. Putting the codes where the matrix unit wants them would come on top. 2,800 vectors a thread:
# the bytes of ten gate tiles of 32 outputs by 5,120 inputs (35,840 each).
function Add-Decode {
    & $op @{Op = 'hwticks'; d = 14 }; & $write 16 56 14
    & $imm 1 1; & $imm 2 8; & $imm 3 255; & $op @{Op = 'vsplat-h'; d = 30; s = 3 }; & $r3 'vxor' 31 31 31
    & $op @{Op = 'addi'; d = 4; s = 17; i = 0 }; & $imm 5 (1835008 + 0); & $r3 'add' 5 17 5; & $imm 6 1024; & $r3 'mpyi' 6 19 6; & $r3 'add' 5 5 6
    & $imm 7 2800; & $op @{Op = 'loop0-r'; s = 7; Label = 'decode' }; & $label 'decode'
    $inner = $j.Count
    & $op @{Op = 'vload'; d = 0; s = 4; Offset = 0 }; & $r3 'vshuffe-b' 1 31 0; & $r3 'vshuffo-b' 2 31 0
    foreach ($n in 0..4) {
        foreach ($y in 1, 2) { & $r3 'vasl-h' (2 + $y) $y 1; & $r3 'vadd-h' $y $y (2 + $y); & $r3 'vasr-h' (4 + $y) $y 2; & $r3 'vand' $y $y 30 }
        & $r3 'vshuffe-b' 7 6 5; & $op @{Op = 'vstore'; t = 7; s = 5; Offset = (128 * $n) }
    }
    & $op @{Op = 'addi'; d = 4; s = 4; i = 128 }
    Group-Body $inner
    & $op @{Op = 'endloop0' }
    & $op @{Op = 'hwticks'; d = 14 }; & $read 15 16 56; & $r3 'sub' 14 14 15; & $write 16 56 14
    # for the PC's check: the last input vector and its five digit vectors, to this thread's buffer at 9,216
    & $op @{Op = 'addi'; d = 4; s = 4; i = -128 }; & $op @{Op = 'asl-i'; d = 1; s = 19; i = 14 }; & $place 6 18 ($RowBuffers + 9216); & $r3 'add' 6 6 1
    & $op @{Op = 'vload'; d = 0; s = 4; Offset = 0 }; & $op @{Op = 'vstore'; t = 0; s = 6; Offset = 0 }
    foreach ($n in 0..4) { & $op @{Op = 'vload'; d = 0; s = 5; Offset = (128 * $n) }; & $op @{Op = 'vstore'; t = 0; s = 6; Offset = (128 * ($n + 1)) } }
}

$script:emitted = 0
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; foreach ($o in 44, 112, 116, 120, 124, 128, 132, 136, 140, 160, 176, 180, 184, 256, 260, 512, 1280, 1408, 1536, 1664, 3584, 3712, 3840, 3968) { & $write 23 $o 0 }
& $op @{Op = 'imm'; d = 0; i = 3 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
# r16: layer first
& $read 16 21 8; & $op @{Op = 'imm'; d = 5; i = 1 }; & $r3 'and' 16 16 5
$script:pcSteps = @(); $script:loSteps = @(); $script:hiSteps = @()
foreach ($w in 0..($FoldThreads - 1)) {
    & $place 1 23 (3072 + 64 * $w); & $write 1 0 18; & $write 1 4 23; & $imm 5 $w; & $write 1 8 5; & $write 1 12 16; & $write 1 16 21
    & $place 5 23 (3584 + 128 * $w); & $write 1 24 5
    & $imm 5 (4 * $w); & $write 1 28 5; & $imm 5 (4 * $w + 4); & $write 1 32 5
    & $place 5 23 (1280 + 128 * $w); & $write 1 36 5
    & $place 6 23 (832 + 32 * $w); & $op @{Op = 'imm'; d = 5; i = 0 }; foreach ($o in 0, 4, 8, 12) { & $write 6 $o 5 }
    & $imm 5 0x007F0000L; & $write 6 16 5; & $imm 5 0xFFFEFF00L; & $write 6 20 5; & $imm 5 8192; & $write 6 24 5; & $place 5 23 ($Stacks + 8192 * $w); & $write 6 28 5
    & $op @{Op = 'syncht' }
    & $place 0 23 (768 + 4 * $w); & $op @{Op = 'addi'; d = 1; s = 6; i = 0 }; & $place 3 23 (3072 + 64 * $w)
    $script:pcSteps += $j.Count; & $op @{Op = 'add-pc'; d = 2; i = 0 }; $script:loSteps += $j.Count; & $op @{Op = 'lo'; x = 15; i = 0 }; $script:hiSteps += $j.Count; & $op @{Op = 'hi'; x = 15; i = 0 }; & $op @{Op = 'add'; d = 2; s = 2; t = 15 }
    & $op @{Op = 'got-call'; Import = 'qurt_thread_create'; d = 14 }
}
& $from
& $op @{Op = 'addi'; d = 2; s = 22; i = 0 }; & $place 3 18 $TablesAt; & $imm 6 4096; & $next; & $send
& $imm 6 (2048 * $one.Depth); & $op @{Op = 'addi'; d = 2; s = 20; i = 0 }; & $place 3 18 $ActAt; & $next; & $send
if ($Which -ne 'First') { foreach ($pass in $one, $two) { & $place 2 21 $pass.Tables; & $place 3 18 $pass.TightAt; & $imm 6 $pass.TightBytes; & $next; & $send; & $wait } }
& $op @{Op = 'upcycle'; d = 26 }
Add-MatrixPass $one
# the row stage is the fold threads'
& $from; & $op @{Op = 'imm'; d = 6; i = 0 }; foreach ($w in 0..($FoldThreads - 1)) { & $above (3584 + 128 * $w) 6 0 176 }; & $to 140
Add-MatrixPass $two
& $op @{Op = 'dmwait'; d = 0 }
& $from; & $imm 6 (64 + 160 - 1); foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 6 0 176 }; & $to 128
& $read 5 21 8; & $op @{Op = 'imm'; d = 6; i = 2 }; & $r3 'and' 5 5 6; & $when 5 0 'no_copy'
& $place 0 23 $NOut; & $place 1 18 $NAt; & $imm 2 (64 * 8192); & $copy
& $label 'no_copy'
foreach ($w in 0..($FoldThreads - 1)) { & $op @{Op = 'load'; d = 0; s = 23; Offset = (768 + 4 * $w) }; & $place 1 23 788; & $op @{Op = 'got-call'; Import = 'qurt_thread_join'; d = 14 } }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $place 1 23 3072; & $read 2 1 40; & $write 23 132 2; & $read 2 1 44; & $write 23 136 2; & $read 2 1 52; & $write 23 180 2; & $read 2 1 56; & $write 23 184 2
& $op @{Op = 'upcycle'; d = 2 }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'sub-d'; d = 2; s = 2; t = 26 }; & $op @{Op = 'store-d'; s = 23; t = 2; Offset = 104 }
& $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# ---- a fold thread
$script:threadStep = $j.Count; & $label 'fold_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $read 17 16 0; & $read 18 16 4; & $read 19 16 8; & $read 20 16 12; & $read 21 16 16; & $read 26 16 36
& $op @{Op = 'imm'; d = 0; i = 0 }; & $write 16 40 0; & $write 16 44 0; & $write 16 56 0
Add-FoldPass $one
# every thread's gate and up must be there before any row
& $imm 1 63; foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 1 0 176 18 }
& $op @{Op = 'hwticks'; d = 14 }; & $write 16 52 14
Add-RowStage
& $op @{Op = 'hwticks'; d = 14 }; & $read 15 16 52; & $r3 'sub' 14 14 15; & $write 16 52 14
& $op @{Op = 'syncht' }; & $read 5 16 24; & $op @{Op = 'imm'; d = 6; i = 1 }; & $write 5 0 6
Add-FoldPass $two
& $read 5 21 8; & $op @{Op = 'imm'; d = 6; i = 4 }; & $r3 'and' 5 5 6; & $when 5 0 'no_decode'
Add-Decode
& $label 'no_decode'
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
"Which=$Which Library SHA256=$((Get-FileHash "$Out/libbg_${LibraryName}_skel.so").Hash) Bytes=$($library.Length) Pairs=$Pairs DownPairs=$DownPairs GivenBytes=$GivenBytes ThreadDeltas=$($deltas -join ',') PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
