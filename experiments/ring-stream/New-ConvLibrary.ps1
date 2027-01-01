#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the recurrence's four taps down the rows and their SiLU, 64 rows of 10,240. NOT RUN on a phone.
.DESCRIPTION
Experiment only. PSC emits everything; the SiLU is PSC's [GateKernels]::SiluTimes, unchanged, with its second factor at 2^30. One vector thread, no fast memory:
it is there to be right, and says nothing about speed. The steps are Conv.Arithmetic.ps1's.

Buffers: 1: 67 rows of 10,240 floats, the three before the block first. 2: a 4,096-byte header, then 4 x 10,240 weight words, then SiLU's tables and G. 3: unused.
4: record (0, 8 first and last tick, 44 done), from 4,096 the tap sums (64 x 10,240 words), then their SiLU (the same), then the word E, then work room.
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
$loop = { param([int]$times, [string]$name) & $imm 4 $times; & $op @{Op = 'loop0-r'; s = 4; Label = $name }; & $label $name }

# r16 E, r19 the row, r18 the weights, r22 the taps' row, r27 the SiLU's row, r23 the record, r24 the rows as whole numbers, r25 the 2^30s, r26 SiluTimes' record
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $place 18 21 4096; & $place 22 23 4096; & $place 27 23 2625536; & $place 24 23 5247104; & $place 25 23 7991424; & $place 26 23 8032384
# ---- E
& $r3 'vxor' 24 24 24; & $splat 29 255; & $op @{Op = 'imm'; d = 2; i = 23 }; & $op @{Op = 'addi'; d = 9; s = 20; i = 0 }
& $loop 21440 'top'
& $load 0 9; & $r3 'vasr-w' 0 0 2; & $r3 'vand' 0 0 29; & $r3 'vmax-w' 24 24 0; & $more 9 128
& $op @{Op = 'endloop0' }
foreach ($n in 64, 32, 16, 8, 4) {
    if ($n -lt 8) { & $op @{Op = 'valign-imm'; d = 21; s = 24; t = 24; i = $n } } else { & $imm 7 $n; & $op @{Op = 'valign'; d = 21; s = 24; t = 24; r = 7 } }
    & $r3 'vmax-w' 24 24 21
}
& $store 24 26; & $read 16 26 0; & $place 2 23 5246976; & $write 2 0 16
# ---- whole numbers: the mantissa shifted by E + 3 - e, at most 31, with the sign after
& $splat 31 0x007FFFFF; & $splat 30 0x00800000; & $splat 29 255; & $op @{Op = 'addi'; d = 8; s = 16; i = 3 }; & $op @{Op = 'vsplat'; d = 28; s = 8 }; & $splat 27 31
& $op @{Op = 'imm'; d = 2; i = 23 }; & $op @{Op = 'imm'; d = 3; i = 31 }; & $op @{Op = 'imm'; d = 6; i = 7 }
& $op @{Op = 'addi'; d = 9; s = 20; i = 0 }; & $op @{Op = 'addi'; d = 13; s = 24; i = 0 }
& $loop 21440 'whole'
& $load 0 9
& $r3 'vasr-w' 4 0 3
& $r3 'vand' 5 0 31; & $r3 'vor' 5 5 30; & $r3 'vasl-w' 5 5 6
& $r3 'vasr-w' 7 0 2; & $r3 'vand' 7 7 29; & $r3 'vsub-w' 7 28 7; & $r3 'vsub-w' 8 27 7; & $r3 'vxor' 9 9 9; & $r3 'vmax-w' 8 8 9; & $r3 'vsub-w' 7 27 8
& $r3 'vasr-wv' 5 5 7; & $r3 'vxor' 5 5 4; & $r3 'vsub-w' 5 5 4
& $store 5 13; & $more 9 128; & $more 13 128
& $op @{Op = 'endloop0' }
# ---- the 2^30s, and SiluTimes' record: 80 sets of 128, the value of 1 = 2^(G + E - 154), its tables at 256
& $splat 0 0x40000000L; & $op @{Op = 'addi'; d = 9; s = 25; i = 0 }
& $loop 320 'ones'
& $store 0 9; & $more 9 128
& $op @{Op = 'endloop0' }
& $imm 5 80; & $write 26 0 5; & $place 1 18 163840; & $read 5 1 448; & $r3 'add' 5 5 16; & $more 5 -27; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 23 }; & $write 26 4 5
foreach ($k in 0..2) { & $load $k 1 (128 * $k); & $store $k 26 (256 + 128 * $k) }
& $op @{Op = 'imm'; d = 19; i = 0 }
& $label 'row'
# ---- the four taps
& $imm 5 40960; & $imm 6 40960
& $op @{Op = 'addi'; d = 9; s = 24; i = 0 }; foreach ($k in 10, 11, 12) { & $r3 'add' $k ($k - 1) 5 }
& $op @{Op = 'addi'; d = 1; s = 18; i = 0 }; foreach ($k in 2, 3, 13) { & $r3 'add' $k ($k -eq 13 ? 3 : $k - 1) 6 }
& $op @{Op = 'addi'; d = 14; s = 22; i = 0 }
& $loop 320 'taps'
foreach ($k in 0..3) { & $load $k (9 + $k); & $load (4 + $k) ((1, 2, 3, 13)[$k]); & $r3 'vmpyo-w-h-rnd' (8 + $k) $k (4 + $k) }
& $r3 'vadd-w' 12 8 9; & $r3 'vadd-w' 13 10 11; & $r3 'vadd-w' 12 12 13; & $store 12 14
foreach ($k in 9, 10, 11, 12, 1, 2, 3, 13, 14) { & $more $k 128 }
& $op @{Op = 'endloop0' }
# ---- their SiLU, PSC's kernel: r0 in, r1 the 2^30s, r2 its record, r3 out
& $op @{Op = 'addi'; d = 0; s = 22; i = 0 }; & $op @{Op = 'addi'; d = 1; s = 25; i = 0 }; & $op @{Op = 'addi'; d = 2; s = 26; i = 0 }; & $op @{Op = 'addi'; d = 3; s = 27; i = 0 }
[hashtable[]]$steps = [GateKernels]::SiluTimes('conv_silu'); foreach ($step_ in $steps[7..($steps.Length - 8)]) { & $op $step_ }
& $place 22 22 40960; & $place 27 27 40960; & $place 24 24 40960; & $more 19 1; & $imm 1 64; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$layout = [ordered]@{ Tiles = 1; InputBytes = 2744320; WeightBytes = 172032; ParameterBytes = 4096; OutputBytes = 8033536; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = 4016768; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_conv_skel.so', 'bg_conv_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_conv_skel.so", [byte[]]$made.Bytes)
"Conv Library SHA256=$((Get-FileHash "$Out/libbg_conv_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"
