#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that asks whether the matrix unit's output table can hold an output's real scale: 40 sets of sums, each read eight times through tables of its own. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. One thread, no DMA. A set is 128 inputs of 2-bit weights by 64 rows and 32 outputs, as in Bonsai. After its four multiplies the eight tables are loaded one by
one, and the unit writes a byte of each sum through each. New-TablescaleFixture.ps1 makes the numbers and says what should come back. Ticks around the 40 sets: record words 0 and 8.
The buffers: 1: activations, 327,680 bytes. 2, from 4,096: tables (40 x 8 x 256 bytes), then the weights (40,960). 4: record, from 4,096 the bytes, 2,048 a table and 16,384 a set.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"

[int]$Sets = 40; [int]$Each = 8; [long]$ActBytes = 327680; [long]$TableBytes = 256 * $Each * $Sets; [long]$WeightBytes = 40960; [long]$PlaneBytes = 2048 * $Each * $Sets
[long]$TablesAt = 0; [long]$ActsAt = 131072; [long]$WeightsAt = $ActsAt + $ActBytes; [long]$PlanesAt = ($WeightsAt + $WeightBytes + 2047) -band -2048
if ($PlanesAt + $PlaneBytes -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
[long]$OutputBytes = 4096 + $PlaneBytes
$layout = [ordered]@{ Tiles = 1; InputBytes = $ActBytes; WeightBytes = 4096 + $TableBytes + $WeightBytes; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }

# r18 fast memory, r20 activations, r21 buffer 2, r23 the record
& $label 'connected_job'; & $enter 0
& $place 0 18 $TablesAt; & $place 1 21 4096; & $imm 2 $TableBytes; & $copy
& $place 0 18 $ActsAt; & $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $imm 2 $ActBytes; & $copy
& $place 0 18 $WeightsAt; & $place 1 21 (4096 + $TableBytes); & $imm 2 $WeightBytes; & $copy
& $op @{Op = 'syncht' }
& $imm 13 128; & $imm 2 2048; & $imm 3 256; & $place 8 18 $TablesAt; & $place 9 18 $PlanesAt; & $place 10 18 $ActsAt; & $place 12 18 $WeightsAt
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $imm 7 $Sets; & $op @{Op = 'loop0-r'; s = 7; Label = 'sets' }; & $label 'sets'; & $op @{Op = 'mxclracc' }
foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; & $op @{Op = 'add'; d = 10; s = 10; t = 2 }; & $op @{Op = 'add'; d = 12; s = 12; t = 3 } }
& $op @{Op = 'imm'; d = 11; i = 0 }
foreach ($p in 1..$Each) { & $op @{Op = 'bias-mxmem2'; s = 8 }; & $op @{Op = 'mxmem-after-retain-ub'; s = 9; t = 11 }; & $op @{Op = 'add'; d = 8; s = 8; t = 3 }; & $op @{Op = 'add'; d = 9; s = 9; t = 2 } }
& $op @{Op = 'endloop0' }
# the last store has to have landed before the clock is read
& $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }
& $place 0 23 4096; & $place 1 18 $PlanesAt; & $imm 2 $PlaneBytes; & $copy
& $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_tablescale_skel.so', 'bg_tablescale_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)); [byte[]]$library = $made.Bytes
# the four multiplies' weight word becomes weight.c (2-bit)
[uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $library.Length; $i += 4) { if ([BitConverter]::ToUInt32($library, $i) -eq $known) { $i } }
if ($where.Count -ne 4) { throw "The weight.n word stands $($where.Count) times, not 4." }
foreach ($at in $where) { $library[$at] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_tablescale_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_tablescale_skel.so").Hash) Bytes=$($library.Length) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
