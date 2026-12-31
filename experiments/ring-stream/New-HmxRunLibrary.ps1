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
    [long]$ActAt = 4194304, [long]$TablesAt = 5242880, [long]$PlanesAt = 6291456, [string]$LibraryName = 'hmx')
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"

if ($Tiles * 256 * $Depth -gt $ActAt -or $ActAt + $Groups * 2048 * $Depth -gt $TablesAt -or $TablesAt + 4096 -gt $PlanesAt -or $PlanesAt + [long]$Tiles * $Groups * 8192 -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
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
    & $imm 5 $tileWeights; & $op @{Op = 'mpyi'; d = 12; s = 17; t = 5 }; & $op @{Op = 'add'; d = 12; s = 12; t = 18 }
    & $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 $depth
    & $op @{Op = 'loop0-r'; s = 4; Label = "multiply_$n" }; & $label "multiply_$n"; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 }; & $op @{Op = 'endloop0' }
    # where this tile's sums go: (tile x the call's groups + group) x 8,192
    & $read 1 21 4; & $op @{Op = 'mpyi'; d = 5; s = 17; t = 1 }; & $op @{Op = 'add'; d = 5; s = 5; t = 19 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 13 }; & $place 9 18 $fast.Planes; & $op @{Op = 'add'; d = 9; s = 9; t = 5 }
    & $place 8 18 $fast.Tables; & $op @{Op = 'imm'; d = 11; i = 0 }
    foreach ($p in 0..3) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 7; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 7; t = 11 } }
}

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

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${LibraryName}_skel.so", "bg_${LibraryName}_skel_handle_invoke", [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)); [byte[]]$library = $made.Bytes
# Both multiply loops' weight word, { activation; weight.n = mxmem(r12,r13) }, becomes weight.c
[uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $library.Length; $i += 4) { if ([BitConverter]::ToUInt32($library, $i) -eq $known) { $i } }
if ($where.Count -ne 2) { throw "The weight.n word stands $($where.Count) times, not 2." }
foreach ($at in $where) { $library[$at] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_${LibraryName}_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_${LibraryName}_skel.so").Hash) Bytes=$($library.Length) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
