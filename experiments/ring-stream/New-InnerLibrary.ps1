#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of what stands between the MLP's two matrix passes: gate's and up's N to down_proj's 8-bit activations, all 17 pieces. NOT RUN on a phone.
.DESCRIPTION
Experiment only. PSC emits everything; SiLU is PSC's [GateKernels]::SiluTimes, used as the recurrence's kernel uses it. One thread, no packets, no fast memory: it is
there to be right, and says nothing about speed. The steps are MlpHalf.Arithmetic.ps1's (Factor, Gates, Transform, Codes).

Buffers: 1: N in the matrix pass's tiles, 17 pieces of 64 tiles (32 of gate, 32 of up), a tile 64 rows of 32 int32. 2, from 4,096: words Kg (gate's base - 154),
Ku (up's base - 151), the code gain 2^16, the code's places; at 128 the rows' 1 / RMS, at 384 their E and P, at 896 SiLU's tables, at 1,280 and 70,912 gate's and up's
2^(Eo - base) a column, at 140,544 the signs (0 or -1). 4: record (0, 8 ticks, 44 done), from 4,096 the activations (65,536 a piece), then the codes cut by column
modulo 32, then work room.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out; . (Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Folds.ps1')
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$load = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vload'; d = $v; s = $at; Offset = $offset } }
$store = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vstore'; t = $v; s = $at; Offset = $offset } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$splat = { param([int]$v, [long]$value) & $imm 8 $value; & $op @{Op = 'vsplat'; d = $v; s = 8 } }
$set = { param([int]$r, [double]$value) & $imm $r ([BitConverter]::SingleToUInt32Bits([float]$value)) }
$loop = { param([int]$times, [string]$name) & $imm 4 $times; & $op @{Op = 'loop0-r'; s = 4; Label = $name }; & $label $name }
[long]$CodesOut = 4096; [long]$CutOut = 4096 + 1114112; [long]$Work = $CutOut + 128; [long]$OutputBytes = $Work + 32768
# in the work room
[long]$GAt = 0; [long]$UAt = 4096; [long]$SAt = 8192; [long]$HAt = 12288; [long]$OnesAt = 16384; [long]$RecordAt = 20480; [long]$PackAt = 21248; [long]$CountAt = 21376

$RowWords = {
    & $op @{Op = 'asl-i'; d = 1; s = 16; i = 2 }; & $r3 'add' 1 18 1; & $read 2 1 128
    & $op @{Op = 'asl-i'; d = 1; s = 16; i = 3 }; & $r3 'add' 1 18 1; & $read 3 1 384; & $read 5 1 388
}
$CodesBase = { & $place 25 23 $CodesOut; & $op @{Op = 'asl-i'; d = 1; s = 17; i = 16 }; & $r3 'add' 25 25 1 }
. "$PSScriptRoot/Inner.Steps.ps1"
# r16 the row, r17 the piece, r18 the tables, r19 the work room, r20 the input, r22 the piece's N, r23 the record, r24 H, r25 where the row's codes go
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $place 18 21 4096; & $place 19 23 $Work; & $place 24 19 $HAt
& $r3 'vxor' 0 0 0; & $place 9 19 $CountAt; & $store 0 9
# SiluTimes' second factor (2^30) and record (8 sets of 128, the value of 1 = 2^-23, its tables at 256)
& $splat 0 0x40000000L; & $place 9 19 $OnesAt
& $loop 32 'ones'
& $store 0 9; & $more 9 128
& $op @{Op = 'endloop0' }
& $place 9 19 $RecordAt; & $imm 5 8; & $write 9 0 5; & $imm 5 (104 -shl 23); & $write 9 4 5; & $place 10 18 896
foreach ($k in 0..2) { & $load $k 10 (128 * $k); & $store $k 9 (256 + 128 * $k) }
& $op @{Op = 'imm'; d = 17; i = 0 }; & $op @{Op = 'addi'; d = 22; s = 20; i = 0 }
& $label 'piece'
& $op @{Op = 'imm'; d = 16; i = 0 }
& $label 'row'
Add-InnerRow
& $more 16 1; & $imm 1 64; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
& $imm 1 524288; & $r3 'add' 22 22 1; & $more 17 1; & $imm 1 17; & $op @{Op = 'gtu'; d = 0; s = 1; t = 17 }; & $op @{Op = 'jump-p'; u = 0; Label = 'piece' }
& $place 9 19 $CountAt; & $load 0 9; & $place 9 23 $CutOut; & $store 0 9
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# the Check host gives a weight buffer of the header and the tables rounded up to 4,096
$layout = [ordered]@{ Tiles = 1; InputBytes = 8912896; WeightBytes = 4096 + 210176; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_inner_skel.so', 'bg_inner_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_inner_skel.so", [byte[]]$made.Bytes)
"Inner Library SHA256=$((Get-FileHash "$Out/libbg_inner_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"
