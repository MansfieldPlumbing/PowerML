#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that times ways to read the matrix unit's sums out every 128 inputs.

.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. One thread, no DMA: column tables, 64 rows of activations and 8 tiles of 2-bit weights are copied
into fast memory first, then the clock runs over -Repeats passes of the 8 tiles (32 outputs by 40 groups of 128 inputs each), then the planes of the last pass go out
for the check. Which form runs is word 0 of the tables file (New-ReadoutFixture.ps1 writes one folder a form):
  0  as the MLP half reads today: clear, 4 multiplies, then for each plane its column table and a store that keeps the sums
  1  no clear in the group: the second plane's store does not keep the sums, which empties them
  2  as 1 with one column table for both planes (both are the low byte): what loading the second table costs
  3  the low plane only, one table and one store: what the second 2,048 bytes cost
  4  no readout between groups, one at the tile's end: the multiplies alone
  5  as 1 with the planes in turns (low, high, then high, low), so a column table is loaded once a group and not twice: 1 and PowerML 84's order together
The record's words 0 and 8 are the ticks (19.2 MHz) before and after the passes, so RingStream.Check.Host.ps1's "call=" is the timed part only.
The buffers: 1: the activations, 327,680 bytes. 2, from 4,096: the form, then column tables at 4,096 more, weights at 8,192 more, then zeros for the planes' places.
4: record, from 4,096 the planes (163,840 bytes a tile).
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608, [int]$Repeats = 200)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"

[int]$Tiles = 8; [int]$Groups = 40; [int]$TileWeights = 40960; [int]$TilePlanes = 163840
# buffer 2 (offsets from its start) and fast memory
[long]$FormAt = 4096; [long]$ColsFrom = 8192; [long]$WeightsFrom = 12288; [long]$ZerosFrom = $WeightsFrom + $Tiles * $TileWeights
[long]$ActBytes = 327680; [long]$WeightBytes = $Tiles * $TileWeights; [long]$PlaneBytes = $Tiles * $TilePlanes
[long]$ColsAt = 0; [long]$ActsAt = 16384; [long]$WeightsAt = $ActsAt + $ActBytes; [long]$PlanesAt = $WeightsAt + $WeightBytes
if ($PlanesAt + $PlaneBytes -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
[long]$OutputBytes = 4096 + $PlaneBytes
$layout = [ordered]@{ Tiles = 1; InputBytes = $ActBytes; WeightBytes = $ZerosFrom + $PlaneBytes; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }

# r16 passes left, r17 tile, r18 fast memory, r20 activations, r21 buffer 2, r23 the record
$script:multiplies = 0
$multiply = {
    foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; $script:multiplies++; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 } }
}
# plane p from column table t: the store's name says whether the sums stay
$store = { param([int]$plane, [int]$table, [bool]$keep)
    & $op @{Op = 'imm'; d = 11; i = 0 }
    if ($table -ge 0) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $table) }; & $op @{Op = 'bias-mxmem2'; s = 6 } }
    & $op @{Op = 'addi'; d = 5; s = 9; i = (2048 * $plane) }
    & $op @{Op = ($keep ? 'mxmem-after-retain-ub' : 'mxmem-after-ub'); s = 5; t = 11 }
}

& $label 'connected_job'; & $enter 0
& $place 0 18 $ColsAt; & $place 1 21 $ColsFrom; & $imm 2 4096; & $copy
& $place 0 18 $ActsAt; & $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $imm 2 $ActBytes; & $copy
& $place 0 18 $WeightsAt; & $place 1 21 $WeightsFrom; & $imm 2 $WeightBytes; & $copy
& $place 0 18 $PlanesAt; & $place 1 21 $ZerosFrom; & $imm 2 $PlaneBytes; & $copy
& $op @{Op = 'syncht' }
& $place 1 21 $FormAt; & $read 19 1 0
& $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 4096; & $place 8 18 $ColsAt
& $imm 16 $Repeats
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
foreach ($form in 1..5) { & $when 19 $form "form_$form" }
foreach ($form in 0..5) {
    & $label "form_$form"
    & $label "pass_$form"; & $op @{Op = 'imm'; d = 17; i = 0 }
    & $label "tile_$form"
    & $place 10 18 $ActsAt
    & $imm 5 $TileWeights; & $op @{Op = 'mpyi'; d = 12; s = 17; t = 5 }; & $place 12 12 $WeightsAt; & $op @{Op = 'add'; d = 12; s = 12; t = 18 }
    & $imm 5 $TilePlanes; & $op @{Op = 'mpyi'; d = 9; s = 17; t = 5 }; & $place 9 9 $PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 18 }
    & $op @{Op = 'mxclracc' }
    # form 5: two groups a turn, and table 0 stands loaded when the turns begin
    if ($form -eq 5) { & $op @{Op = 'bias-mxmem2'; s = 8 } }
    & $imm 7 ($form -eq 5 ? $Groups / 2 : $Groups)
    & $op @{Op = 'loop0-r'; s = 7; Label = "groups_$form" }; & $label "groups_$form"
    if ($form -eq 0) { & $op @{Op = 'mxclracc' } }
    & $multiply
    if ($form -eq 0) { & $store 0 0 $true; & $store 1 1 $true }
    if ($form -eq 1) { & $store 0 0 $true; & $store 1 1 $false }
    if ($form -eq 2) { & $store 0 0 $true; & $store 1 -1 $false }
    if ($form -eq 3) { & $store 0 0 $false }
    if ($form -eq 5) {
        & $store 0 -1 $true; & $store 1 1 $false; & $op @{Op = 'add'; d = 9; s = 9; t = 4 }
        & $multiply
        & $store 1 -1 $true; & $store 0 0 $false
    }
    if ($form -ne 4) { & $op @{Op = 'add'; d = 9; s = 9; t = 4 } }
    & $op @{Op = 'endloop0' }
    if ($form -eq 4) { & $store 0 0 $true; & $store 1 1 $false }
    & $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $imm 1 $Tiles; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = "tile_$form" }
    & $op @{Op = 'addi'; d = 16; s = 16; i = -1 }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'gtu'; d = 0; s = 16; t = 0 }; & $op @{Op = 'jump-p'; u = 0; Label = "pass_$form" }
    & $jump 'timed'
}
& $label 'timed'
# the last store has to have landed before the clock is read
& $place 5 18 $PlanesAt; & $read 5 5 0; & $op @{Op = 'syncht' }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }
& $place 0 23 4096; & $place 1 18 $PlanesAt; & $imm 2 $PlaneBytes; & $copy
& $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_readout_skel.so', 'bg_readout_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)); [byte[]]$library = $made.Bytes
# every multiply's weight word, { activation; weight.n = mxmem(r12,r13) }, becomes weight.c (2-bit)
[uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $library.Length; $i += 4) { if ([BitConverter]::ToUInt32($library, $i) -eq $known) { $i } }
if ($where.Count -ne $script:multiplies) { throw "The weight.n word stands $($where.Count) times, not $($script:multiplies)." }
foreach ($at in $where) { $library[$at] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_readout_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_readout_skel.so").Hash) Bytes=$($library.Length) Repeats=$Repeats PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
