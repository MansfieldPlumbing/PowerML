#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the recurrence's two dense matrices (fade, rate), 48 x 5,120 each, over 64 rows. NOT RUN on a phone.
.DESCRIPTION
Experiment only. PSC emits everything. One vector thread, no packets, no fast memory: it is there to be right, and says nothing about speed. The steps are
Ssm.Arithmetic.ps1's.

Buffers: 1: the normed rows, float32, row after row. 2: a 4,096-byte header, then 96 weight rows of 5,120 words h 2^16. 3: unused. 4: record (0, 8 first and last
tick, 44 done), from 4,096 the sums (64 x 96 words), at 28,672 each row's E (64 words), then work room.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$load = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vload'; d = $v; s = $at; Offset = $offset } }
$store = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vstore'; t = $v; s = $at; Offset = $offset } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$splat = { param([int]$v, [long]$value) & $imm 8 $value; & $op @{Op = 'vsplat'; d = $v; s = 8 } }
# v24's 32 words into lane 0 by 'vmax-w' or 'vadd-w', and into r{d}
function Get-One([string]$how, [int]$d) {
    foreach ($n in 64, 32, 16, 8, 4) {
        if ($n -lt 8) { & $op @{Op = 'valign-imm'; d = 21; s = 24; t = 24; i = $n } } else { & $imm 7 $n; & $op @{Op = 'valign'; d = 21; s = 24; t = 24; r = 7 } }
        & $r3 $how 24 24 21
    }
    & $store 24 26; & $read $d 26 0
}

# r16 E, r17 the row, r18 the weights, r19 the row's number, r22 where the sum goes, r23 the record, r24 the row as whole numbers, r26 a vector of work room, r27 outputs left
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $op @{Op = 'addi'; d = 17; s = 20; i = 0 }; & $op @{Op = 'imm'; d = 19; i = 0 }
& $place 22 23 4096; & $place 24 23 28928; & $place 26 23 49408
& $label 'row'
& $r3 'vxor' 24 24 24; & $splat 29 255; & $op @{Op = 'imm'; d = 2; i = 23 }
& $op @{Op = 'addi'; d = 9; s = 17; i = 0 }
& $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'top' }; & $label 'top'
& $load 0 9; & $r3 'vasr-w' 0 0 2; & $r3 'vand' 0 0 29; & $r3 'vmax-w' 24 24 0; & $more 9 128
& $op @{Op = 'endloop0' }
Get-One 'vmax-w' 16
# E of this row
& $op @{Op = 'asl-i'; d = 1; s = 19; i = 2 }; & $place 2 23 28672; & $r3 'add' 2 2 1; & $write 2 0 16
# whole numbers: the mantissa shifted by E + 13 - e, at most 31, with the sign after
& $splat 31 0x007FFFFF; & $splat 30 0x00800000; & $splat 29 255; & $op @{Op = 'addi'; d = 8; s = 16; i = 13 }; & $op @{Op = 'vsplat'; d = 28; s = 8 }; & $splat 27 31
& $op @{Op = 'imm'; d = 2; i = 23 }; & $op @{Op = 'imm'; d = 3; i = 31 }; & $op @{Op = 'imm'; d = 6; i = 7 }
& $op @{Op = 'addi'; d = 9; s = 17; i = 0 }; & $op @{Op = 'addi'; d = 13; s = 24; i = 0 }
& $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'whole' }; & $label 'whole'
& $load 0 9
& $r3 'vasr-w' 4 0 3
& $r3 'vand' 5 0 31; & $r3 'vor' 5 5 30; & $r3 'vasl-w' 5 5 6
& $r3 'vasr-w' 7 0 2; & $r3 'vand' 7 7 29; & $r3 'vsub-w' 7 28 7; & $r3 'vsub-w' 8 27 7; & $r3 'vxor' 9 9 9; & $r3 'vmax-w' 8 8 9; & $r3 'vsub-w' 7 27 8
& $r3 'vasr-wv' 5 5 7; & $r3 'vxor' 5 5 4; & $r3 'vsub-w' 5 5 4
& $store 5 13; & $more 9 128; & $more 13 128
& $op @{Op = 'endloop0' }
# 96 sums
& $place 18 21 4096; & $op @{Op = 'imm'; d = 27; i = 96 }
& $label 'out'
& $r3 'vxor' 24 24 24; & $op @{Op = 'addi'; d = 9; s = 24; i = 0 }
& $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'sum' }; & $label 'sum'
& $load 0 9; & $load 1 18; & $r3 'vmpyo-w-h-rnd' 2 0 1; & $r3 'vadd-w' 24 24 2; & $more 9 128; & $more 18 128
& $op @{Op = 'endloop0' }
Get-One 'vadd-w' 1
& $write 22 0 1; & $more 22 4; & $more 27 -1; & $imm 1 0; & $op @{Op = 'gtu'; d = 0; s = 27; t = 1 }; & $op @{Op = 'jump-p'; u = 0; Label = 'out' }
& $place 17 17 20480; & $more 19 1; & $imm 1 64; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$layout = [ordered]@{ Tiles = 1; InputBytes = 1310720; WeightBytes = 1970176; ParameterBytes = 4096; OutputBytes = 49536; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = 24768; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_ssm_skel.so', 'bg_ssm_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_ssm_skel.so", [byte[]]$made.Bytes)
"Ssm Library SHA256=$((Get-FileHash "$Out/libbg_ssm_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"
