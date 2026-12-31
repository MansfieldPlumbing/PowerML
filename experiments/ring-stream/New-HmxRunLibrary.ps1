#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that times a long run of the matrix unit over 2-bit weights with its sums held.

.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. Reused from branch bonsai-phone-test (the folder given as -Base):
the phone wrapper (Get-LowBitFront), the multiply loop, the four-plane read of the sums and the one patched instruction word that
turns the 4-bit weight load into the 2-bit one (yue2/phone-test/New-LowBitCheck.ps1, LowBit.Common.ps1).

One output tile is 32 outputs by 5,120 inputs: 160 multiplies add up in the unit before its sums are read out, once. 96 tiles
(3,932,160 bytes of weights) stay in fast memory. A group is 64 rows of activations; -groups 2 is 128 rows.
The buffers: 2 (weights): word 0 repeats, word 1 groups, word 2 order (0: each tile runs both groups before the next tile;
1: the first group runs over all tiles, then the second), then the weights from byte 4096. 1: the activations, 327,680 bytes a group.
3: the column tables. 4: the record (0 first tick, 8 last tick, 96 ticks of the repeats, 104 cycles of the repeats), then from
byte 4096 the sums of the last repeat, 8,192 bytes for each tile and group, tile first.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath,
    # Tiles of 32 outputs; Depth blocks of 32 inputs; the most groups of 64 rows one weight load serves (the number in a call is word 1 of the weights buffer)
    [int]$Tiles = 96, [int]$Depth = 160, [int]$Groups = 2, [long]$VtcmBytes = 8388608,
    # where things stand in fast memory
    [long]$ActAt = 4194304, [long]$TablesAt = 5242880, [long]$PlanesAt = 6291456, [string]$LibraryName = 'hmx',
    # No processor copy: DMA brings the tables, the activations and then one tile's weights ahead of the matrix unit, and takes each tile's sums out behind it, through
    # rings of -Slots pieces in fast memory (weights at 0, sums at PlanesAt). One pass, every group of a tile before the next tile. The ticks spent multiplying, and waiting
    # for weights, for a free place for sums, at the start and at the end, are words 112 to 128 of the record; word 176 says a transfer never landed.
    [switch]$Dma, [int]$Slots = 2)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"

if ($Dma -and $Slots -ne 2) { throw 'The chain of four descriptors is worked out for two slots.' }
[long]$held = if ($Dma) { $Slots } else { $Tiles }
if ($held * 256 * $Depth -gt $ActAt -or $ActAt + $Groups * 2048 * $Depth -gt $TablesAt -or $TablesAt + 4096 -gt $PlanesAt -or $PlanesAt + $held * $Groups * 8192 -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
[int]$tileWeights = 256 * $depth; [int]$groupBytes = 2048 * $depth
$fast = @{ Weights = 0; Act = $ActAt; Tables = $TablesAt; Planes = $PlanesAt }
$layout = [ordered]@{ Tiles = 1; InputBytes = $Groups * $groupBytes; WeightBytes = 4096 + $tiles * $tileWeights; ParameterBytes = 4096; OutputBytes = [long](4096 + $tiles * $Groups * 8192); VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = (4096 + $tiles * $Groups * 8192) / 2; ResidentPayloads = $true }

# r16 repeats left, r17 tile, r19 group, r24 and r26 the clocks; r18 fast memory, r20 activations, r21 weights, r22 tables, r23 the record
# One output tile for one group of rows: clear, 160 multiplies, the sums out in four byte planes
$script:emitted = 0
$one = {
    $n = $script:emitted++
    & $op @{Op = 'mxclracc' }
    & $imm 5 $groupBytes; & $op @{Op = 'mpyi'; d = 10; s = 19; t = 5 }; & $place 1 18 $fast.Act; & $op @{Op = 'add'; d = 10; s = 10; t = 1 }
    if ($Dma) { & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 12; s = 17; t = 5 }; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 12; s = 12; t = 5 } }
    else { & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 12; s = 17; t = 5 } }
    & $op @{Op = 'add'; d = 12; s = 12; t = 18 }
    & $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 $depth
    & $op @{Op = 'loop0-r'; s = 4; Label = "multiply_$n" }; & $label "multiply_$n"; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 }; & $op @{Op = 'endloop0' }
    # where this tile's sums go: (tile x the call's groups + group) x 8,192
    & $read 1 21 4
    if ($Dma) { & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'mpyi'; d = 5; s = 5; t = 1 } } else { & $op @{Op = 'mpyi'; d = 5; s = 17; t = 1 } }
    & $op @{Op = 'add'; d = 5; s = 5; t = 19 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 13 }; & $place 9 18 $fast.Planes; & $op @{Op = 'add'; d = 9; s = 9; t = 5 }
    & $place 8 18 $fast.Tables; & $op @{Op = 'imm'; d = 11; i = 0 }
    foreach ($p in 0..3) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 7; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 7; t = 11 } }
}

if ($Dma) {
# ---- The same job with DMA. r14, r15 a clock; r25 the clock at the start of a timed stretch. In the record: 144 the two weight requests' numbers, 152 the two sum
# requests', 160 the next number; 256 the chain's state, 2048 its four descriptors. r1 a request's number, r2 from, r3 to, r6 bytes.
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
# request number: the next one, into r1
$next = { & $read 1 23 160; & $op @{Op = 'addi'; d = 5; s = 1; i = 1 }; & $write 23 160 5 }
$bytes = { param([int]$d, [long]$per) & $read $d 21 4; & $imm 5 $per; & $op @{Op = 'mpyi'; d = $d; s = $d; t = 5 } }

& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'imm'; d = 0; i = 0 }; foreach ($o in 112, 116, 120, 124, 128, 160, 176, 256, 260) { & $write 23 $o 0 }
& $from
& $op @{Op = 'addi'; d = 2; s = 22; i = 0 }; & $place 3 18 $fast.Tables; & $imm 6 4096; & $next; & $send
& $bytes 6 $groupBytes; & $op @{Op = 'addi'; d = 2; s = 20; i = 0 }; & $place 3 18 $fast.Act; & $next; & $send
& $place 2 21 4096; & $place 3 18 $fast.Weights; & $imm 6 $tileWeights; & $next; & $write 23 144 1; & $send
& $op @{Op = 'upcycle'; d = 26 }
& $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'tile'
# this tile's weights: the number kept for its place
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $read 1 5 144
& $wait
& $imm 1 1; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'first' }
& $to 116
& $imm 1 2; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'ready' }
# and the place for its sums: the transfer that last read it, two tiles back
& $from; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $read 1 5 152; & $wait; & $to 120
& $jump 'ready'
& $label 'first'; & $to 124
& $label 'ready'
# the next tile's weights, on their way while this one is multiplied
& $op @{Op = 'addi'; d = 8; s = 17; i = 1 }; & $imm 1 $tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 8 }; & $op @{Op = 'jump-p'; u = 0; Label = 'ask' }; & $jump 'asked'
& $label 'ask'; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 2; s = 8; t = 5 }; & $place 1 21 4096; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
& $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 3; s = 8; t = 5 }; & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 3; s = 3; t = 5 }; & $op @{Op = 'add'; d = 3; s = 3; t = 18 }
& $imm 6 $tileWeights; & $next; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 8; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $write 5 144 1; & $send
& $label 'asked'
& $from
& $op @{Op = 'imm'; d = 19; i = 0 }
& $label 'group_a'; & $one
& $op @{Op = 'addi'; d = 19; s = 19; i = 1 }; & $read 1 21 4; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'group_a' }
# the last plane's store has to have landed before the engine reads the place
& $op @{Op = 'addi'; d = 5; s = 9; i = 6144 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $to 112
# this tile's sums out: place (tile & 1) x groups x 8,192, to 4,096 + tile x groups x 8,192
& $bytes 6 8192; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 2; s = 17; t = 5 }; & $op @{Op = 'mpyi'; d = 2; s = 2; t = 6 }; & $place 1 18 $fast.Planes; & $op @{Op = 'add'; d = 2; s = 2; t = 1 }
& $op @{Op = 'mpyi'; d = 3; s = 17; t = 6 }; & $place 1 23 4096; & $op @{Op = 'add'; d = 3; s = 3; t = 1 }
& $next; & $op @{Op = 'imm'; d = 5; i = 1 }; & $op @{Op = 'and'; d = 5; s = 17; t = 5 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $op @{Op = 'add'; d = 5; s = 5; t = 23 }; & $write 5 152 1; & $send
& $from; & $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'tile' }
# the last sums, then the chain is put to rest
& $from; & $read 1 23 160; & $op @{Op = 'addi'; d = 1; s = 1; i = -1 }; & $wait; & $op @{Op = 'dmwait'; d = 0 }; & $to 128
& $op @{Op = 'upcycle'; d = 2 }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'sub-d'; d = 2; s = 2; t = 26 }; & $op @{Op = 'store-d'; s = 23; t = 2; Offset = 104 }
& $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave
} else {
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $place 0 18 $fast.Tables; & $op @{Op = 'addi'; d = 1; s = 22; i = 0 }; & $imm 2 4096; & $copy
& $place 0 18 $fast.Act; & $read 2 21 4; & $imm 5 $groupBytes; & $op @{Op = 'mpyi'; d = 2; s = 2; t = 5 }; & $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $copy
& $place 0 18 $fast.Weights; & $place 1 21 4096; & $imm 2 ($tiles * $tileWeights); & $copy
& $op @{Op = 'syncht' }
& $op @{Op = 'hwticks'; d = 24 }; & $op @{Op = 'upcycle'; d = 26 }
& $read 16 21 0
& $label 'repeat'
& $read 1 21 8; & $when 1 1 'by_group'
# each tile: every group, then the next tile
& $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'tile_a'; & $op @{Op = 'imm'; d = 19; i = 0 }
& $label 'group_a'; & $one
& $op @{Op = 'addi'; d = 19; s = 19; i = 1 }; & $read 1 21 4; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'group_a' }
& $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'tile_a' }
& $jump 'repeated'
# each group: every tile, then the next group
& $label 'by_group'; & $op @{Op = 'imm'; d = 19; i = 0 }
& $label 'group_b'; & $op @{Op = 'imm'; d = 17; i = 0 }
& $label 'tile_b'; & $one
& $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'tile_b' }
& $op @{Op = 'addi'; d = 19; s = 19; i = 1 }; & $read 1 21 4; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'group_b' }
& $label 'repeated'
& $op @{Op = 'addi'; d = 16; s = 16; i = -1 }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'gtu'; d = 0; s = 16; t = 0 }; & $op @{Op = 'jump-p'; u = 0; Label = 'repeat' }
# the last store has to have landed before the clocks are read
& $read 5 9 0; & $op @{Op = 'syncht' }
& $op @{Op = 'upcycle'; d = 2 }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'sub-d'; d = 2; s = 2; t = 26 }; & $op @{Op = 'sub-d'; d = 0; s = 0; t = 24 }
& $op @{Op = 'store-d'; s = 23; t = 0; Offset = 96 }; & $op @{Op = 'store-d'; s = 23; t = 2; Offset = 104 }
& $place 0 23 4096; & $read 2 21 4; & $imm 5 ($tiles * 8192); & $op @{Op = 'mpyi'; d = 2; s = 2; t = 5 }; & $place 1 18 $fast.Planes; & $copy
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

}

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${LibraryName}_skel.so", "bg_${LibraryName}_skel_handle_invoke", [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)); [byte[]]$library = $made.Bytes
# Both multiply loops' weight word, { activation; weight.n = mxmem(r12,r13) }, becomes weight.c
[uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $library.Length; $i += 4) { if ([BitConverter]::ToUInt32($library, $i) -eq $known) { $i } }
[int]$loops = $script:emitted
if ($where.Count -ne $loops) { throw "The weight.n word stands $($where.Count) times, not $loops." }
foreach ($at in $where) { $library[$at] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_${LibraryName}_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_${LibraryName}_skel.so").Hash) Bytes=$($library.Length) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
