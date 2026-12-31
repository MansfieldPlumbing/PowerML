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
    [ValidateSet(1, 2)][int]$Pairs = 1, [ValidateSet(1, 2)][int]$DownPairs = 1, [long]$VtcmBytes = 8388608, [string]$LibraryName = 'block')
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
# buffer 2
[long]$at = 4096
foreach ($pass in $one, $two) { $pass.Weights = $at; $at += $pass.Tiles * $pass.WeightBytes; $pass.Tables = $at; $at += $pass.Tiles * $pass.TableBytes }
[long]$RowsAt = $at; [long]$GivenBytes = $at + 4 * (64 + 5 * 1024)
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
    & $op @{Op = 'syncht' }
    & $op @{Op = 'addi'; d = 23; s = 23; i = 1 }; & $place 5 23 $pass.Offset; & $write 26 0 5
    & $op @{Op = 'hwticks'; d = 14 }; & $op @{Op = 'sub'; d = 14; s = 14; t = 25 }; & $read 15 16 40; & $op @{Op = 'add'; d = 15; s = 15; t = 14 }; & $write 16 40 15
    & $imm 5 $tiles; & $op @{Op = 'gtu'; d = 0; s = 5; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = "fold_tile_$n" }
}

# the steps from $from_ on, in packets by PSC's grouping
function Group-Body([int]$from_) {
    $body = $j.GetRange($from_, $j.Count - $from_).ToArray(); $plan = [HexagonPackets]::Plan($script:Hexagon, [HexagonStep]::FromTables($script:Hexagon, [object[]]$body), [HexagonPacketOptions]::Create(4, 15, $true))
    $j.RemoveRange($from_, $j.Count - $from_); for ($k = 0; $k -lt $body.Length; $k++) { $one_ = $body[$plan.Order[$k]]; if ($plan.Join[$k]) { $one_ = $one_.Clone(); $one_.Pack = 1 }; $j.Add($one_) }
}
$float = { param([int]$r, [double]$v) & $imm $r ([BitConverter]::SingleToUInt32Bits([float]$v)) }
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }

# ---- the row stage of a fold thread, APPROXIMATE (the SiLU). r19 w; r22 the row stage's numbers; r23 row; r24 one past the last; r27 the thread's buffer: 1,024
# floats, then gate's N of the row, up's, and the codes of four rows, 4,096 bytes each. A scalar access to fast memory is slow, so N is brought out and the codes are
# put back by the vector unit.
function Add-RowStage {
    & $op @{Op = 'asl-i'; d = 23; s = 19; i = 4 }; & $op @{Op = 'addi'; d = 24; s = 23; i = 16 }
    & $place 22 21 $RowsAt
    & $op @{Op = 'asl-i'; d = 1; s = 19; i = 14 }; & $place 27 18 $RowBuffers; & $r3 'add' 27 27 1
    & $label 'row'
    # r8 step; r9 gate's N of this row, tile 0; r10 the buffer; r11 the scales; r12 outputs left; up's N is 262,144 bytes on, its scales 4,096
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 2 }; & $r3 'add' 1 22 1; & $read 8 1 0
    & $op @{Op = 'asl-i'; d = 1; s = 23; i = 7 }; & $place 9 17 $NAt; & $r3 'add' 9 9 1
    # the row's 32 vectors of gate's N, 8,192 bytes apart, to the buffer at 4,096; up's to 8,192
    & $place 2 27 4096; & $place 3 27 8192; & $imm 4 262144; & $r3 'add' 4 9 4; & $imm 5 8192; & $imm 6 32
    & $op @{Op = 'loop0-r'; s = 6; Label = 'row_bring' }; & $label 'row_bring'
    & $op @{Op = 'vload'; d = 0; s = 9; Offset = 0 }; & $op @{Op = 'vload'; d = 1; s = 4; Offset = 0 }; & $op @{Op = 'vstore'; t = 0; s = 2; Offset = 0 }; & $op @{Op = 'vstore'; t = 1; s = 3; Offset = 0 }
    & $r3 'add' 9 9 5; & $r3 'add' 4 4 5; & $op @{Op = 'addi'; d = 2; s = 2; i = 128 }; & $op @{Op = 'addi'; d = 3; s = 3; i = 128 }
    & $op @{Op = 'endloop0' }
    & $place 9 27 4096
    & $op @{Op = 'addi'; d = 10; s = 27; i = 0 }; & $place 11 22 256; & $imm 12 32
    & $label 'row_tile'
    & $imm 13 32; & $op @{Op = 'loop0-r'; s = 13; Label = 'row_silu' }; & $label 'row_silu'
    $inner = $j.Count
    # g = N_gate E_gate step
    & $read 1 9 0; & $read 2 11 0; & $op @{Op = 'conv-w2sf'; d = 1; s = 1 }; & $r3 'sfmpy' 1 1 2; & $r3 'sfmpy' 1 1 8
    # u likewise
    & $imm 3 4096; & $r3 'add' 3 9 3; & $read 3 3 0; & $imm 4 4096; & $r3 'add' 4 11 4; & $read 4 4 0; & $op @{Op = 'conv-w2sf'; d = 3; s = 3 }; & $r3 'sfmpy' 3 3 4; & $r3 'sfmpy' 3 3 8
    # idx = the piece of the sigmoid table, frac how far into it
    & $float 5 16.0; & $r3 'sfadd' 5 1 5; & $float 6 32.0; & $r3 'sfmpy' 5 5 6; & $op @{Op = 'conv-sf2w-chop'; d = 6; s = 5 }
    & $op @{Op = 'imm'; d = 7; i = 0 }; & $r3 'max' 6 6 7; & $imm 7 1023; & $r3 'min' 6 6 7
    & $op @{Op = 'conv-w2sf'; d = 7; s = 6 }; & $r3 'sfsub' 5 5 7
    # sign at 8,192 from the scales, table at 12,288, rises at 16,384 (E_gate at 0 of r11)
    & $op @{Op = 'asl-i'; d = 6; s = 6; i = 2 }; & $place 7 22 (256 + 12288); & $r3 'add' 7 7 6; & $read 14 7 0; & $imm 15 4096; & $r3 'add' 15 7 15; & $read 15 15 0; & $r3 'sfmpy' 15 15 5; & $r3 'sfadd' 14 14 15
    & $r3 'sfmpy' 1 1 14; & $r3 'sfmpy' 1 1 3; & $imm 7 8192; & $r3 'add' 7 11 7; & $read 7 7 0; & $r3 'sfmpy' 1 1 7
    & $write 10 0 1; & $op @{Op = 'addi'; d = 9; s = 9; i = 4 }; & $op @{Op = 'addi'; d = 11; s = 11; i = 4 }; & $op @{Op = 'addi'; d = 10; s = 10; i = 4 }
    & $op @{Op = 'endloop0' }
    & $op @{Op = 'addi'; d = 12; s = 12; i = -1 }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $r3 'gtu' 0 12 0; & $op @{Op = 'jump-p'; u = 0; Label = 'row_tile' }
    # Walsh-Hadamard: ten stages; r1, r2 the two halves' places, r3 the distance in bytes
    foreach ($s in 0..9) {
        $half = 1 -shl $s
        & $op @{Op = 'addi'; d = 1; s = 27; i = 0 }; & $imm 3 (4 * $half); & $r3 'add' 2 1 3; & $imm 4 (512 / $half); & $imm 5 $half
        & $op @{Op = 'loop1-r'; s = 4; Label = "turn_blocks_$s" }; & $label "turn_blocks_$s"
        & $op @{Op = 'loop0-r'; s = 5; Label = "turn_$s" }; & $label "turn_$s"
        & $read 6 1 0; & $read 7 2 0; & $r3 'sfadd' 8 6 7; & $r3 'sfsub' 9 6 7; & $write 1 0 8; & $write 2 0 9; & $op @{Op = 'addi'; d = 1; s = 1; i = 4 }; & $op @{Op = 'addi'; d = 2; s = 2; i = 4 }
        & $op @{Op = 'endloop0' }
        & $r3 'add' 1 1 3; & $r3 'add' 2 2 3
        & $op @{Op = 'endloop1' }
    }
    # the peak (r8), then 127 over it (r10) by Newton's steps from a first guess made of its bits
    & $op @{Op = 'addi'; d = 1; s = 27; i = 0 }; & $imm 2 1024; & $op @{Op = 'imm'; d = 8; i = 0 }; & $imm 3 0x7FFFFFFFL
    & $op @{Op = 'loop0-r'; s = 2; Label = 'row_peak' }; & $label 'row_peak'; & $read 4 1 0; & $r3 'and' 4 4 3; & $r3 'sfmax' 8 8 4; & $op @{Op = 'addi'; d = 1; s = 1; i = 4 }; & $op @{Op = 'endloop0' }
    & $imm 4 0x7EF311C3L; & $r3 'sub' 9 4 8; & $float 5 2.0
    foreach ($k in 1..4) { & $r3 'sfmpy' 4 8 9; & $r3 'sfsub' 4 5 4; & $r3 'sfmpy' 9 9 4 }
    & $float 4 127.0; & $r3 'sfmpy' 10 9 4
    # step' = peak / (127 x 32)
    & $float 4 (1.0 / 4064.0); & $r3 'sfmpy' 4 8 4; & $op @{Op = 'asl-i'; d = 1; s = 23; i = 2 }; & $place 2 18 $StepsOut; & $r3 'add' 2 2 1; & $write 2 0 4
    # codes into fast memory: block i / 32 at 2,048 (i / 32) + 32 row
    & $op @{Op = 'addi'; d = 1; s = 27; i = 0 }; & $op @{Op = 'imm'; d = 2; i = 3 }; & $r3 'and' 2 23 2; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 5 }; & $place 3 27 12288; & $r3 'add' 2 3 2; & $imm 3 32; & $float 11 128.5; & $op @{Op = 'imm'; d = 12; i = 1 }; & $imm 13 255
    & $label 'row_block'
    & $imm 4 8; & $op @{Op = 'loop0-r'; s = 4; Label = 'row_codes' }; & $label 'row_codes'
    $inner = $j.Count
    foreach ($b in 0..3) { $r = 5 + $b; & $read $r 1 (4 * $b); & $r3 'sfmpy' $r $r 10; & $r3 'sfadd' $r $r 11; & $op @{Op = 'conv-sf2w-chop'; d = $r; s = $r }; & $r3 'max' $r $r 12; & $r3 'min' $r $r 13 }
    & $op @{Op = 'asl-i'; d = 6; s = 6; i = 8 }; & $op @{Op = 'asl-i'; d = 7; s = 7; i = 16 }; & $op @{Op = 'asl-i'; d = 8; s = 8; i = 24 }; & $r3 'or' 5 5 6; & $r3 'or' 7 7 8; & $r3 'or' 5 5 7
    & $write 2 0 5; & $op @{Op = 'addi'; d = 2; s = 2; i = 4 }; & $op @{Op = 'addi'; d = 1; s = 1; i = 16 }
    & $op @{Op = 'endloop0' }
    & $imm 4 (128 - 32); & $r3 'add' 2 2 4; & $op @{Op = 'addi'; d = 3; s = 3; i = -1 }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $r3 'gtu' 0 3 0; & $op @{Op = 'jump-p'; u = 0; Label = 'row_block' }
    # after every fourth row, the four rows' codes into fast memory: block b at 2,048 b + 32 (row - 3)
    & $op @{Op = 'imm'; d = 1; i = 3 }; & $r3 'and' 1 23 1; & $op @{Op = 'imm'; d = 0; i = 3 }; & $r3 'eq' 0 1 0; & $op @{Op = 'jump-p'; u = 0; Label = 'row_put' }; & $jump 'row_next'
    & $label 'row_put'
    & $place 1 27 12288; & $op @{Op = 'addi'; d = 2; s = 23; i = -3 }; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 5 }; & $place 3 17 $DownActAt; & $r3 'add' 2 3 2; & $imm 4 32; & $imm 5 2048
    & $op @{Op = 'loop0-r'; s = 4; Label = 'row_give' }; & $label 'row_give'
    & $op @{Op = 'vload'; d = 0; s = 1; Offset = 0 }; & $op @{Op = 'vstore'; t = 0; s = 2; Offset = 0 }; & $op @{Op = 'addi'; d = 1; s = 1; i = 128 }; & $r3 'add' 2 2 5
    & $op @{Op = 'endloop0' }
    & $label 'row_next'
    & $op @{Op = 'addi'; d = 23; s = 23; i = 1 }; & $r3 'gtu' 0 24 23; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
}

$script:emitted = 0
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; foreach ($o in 44, 112, 116, 120, 124, 128, 132, 136, 140, 160, 176, 180, 256, 260, 512, 1280, 1408, 1536, 1664, 3584, 3712, 3840, 3968) { & $write 23 $o 0 }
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
& $place 1 23 3072; & $read 2 1 40; & $write 23 132 2; & $read 2 1 44; & $write 23 136 2; & $read 2 1 52; & $write 23 180 2
& $op @{Op = 'upcycle'; d = 2 }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'sub-d'; d = 2; s = 2; t = 26 }; & $op @{Op = 'store-d'; s = 23; t = 2; Offset = 104 }
& $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# ---- a fold thread
$script:threadStep = $j.Count; & $label 'fold_thread'
& $op @{Op = 'allocframe'; Bytes = 16 }
& $op @{Op = 'addi'; d = 16; s = 0; i = 0 }
& $op @{Op = 'imm'; d = 0; i = 1 }; & $op @{Op = 'imm'; d = 5; i = 0 }; & $op @{Op = 'trap0'; i = 0x55 }
& $read 17 16 0; & $read 18 16 4; & $read 19 16 8; & $read 20 16 12; & $read 21 16 16; & $read 26 16 36
& $op @{Op = 'imm'; d = 0; i = 0 }; & $write 16 40 0; & $write 16 44 0
Add-FoldPass $one
# every thread's gate and up must be there before any row
& $imm 1 63; foreach ($w in 0..($FoldThreads - 1)) { & $above (1280 + 128 * $w) 1 0 176 18 }
& $op @{Op = 'hwticks'; d = 14 }; & $write 16 52 14
Add-RowStage
& $op @{Op = 'hwticks'; d = 14 }; & $read 15 16 52; & $r3 'sub' 14 14 15; & $write 16 52 14
& $op @{Op = 'syncht' }; & $read 5 16 24; & $op @{Op = 'imm'; d = 6; i = 1 }; & $write 5 0 6
Add-FoldPass $two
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
"Library SHA256=$((Get-FileHash "$Out/libbg_${LibraryName}_skel.so").Hash) Bytes=$($library.Length) Pairs=$Pairs DownPairs=$DownPairs GivenBytes=$GivenBytes ThreadDeltas=$($deltas -join ',') PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
