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

# One matrix's row into 1,024 contiguous numbers: r9 the row in its first tile, r10 its columns' multipliers, r11 where; Kx the word of its base. The row is r16,
# r18 the tables, r19 the work room.
function Add-Convert([int]$word, [string]$name) {
    # s = (f P) / 127, its exponent raised by E + K; m its mantissa in 15 bits, p = 126 - exponent; where p < 1 N goes up 1 - p places first
    & $op @{Op = 'asl-i'; d = 1; s = 16; i = 2 }; & $r3 'add' 1 18 1; & $read 2 1 128
    & $op @{Op = 'asl-i'; d = 1; s = 16; i = 3 }; & $r3 'add' 1 18 1; & $read 3 1 384; & $read 5 1 388
    & $op @{Op = 'conv-w2sf'; d = 5; s = 5 }; & $r3 'sfmpy' 2 2 5; & $set 5 ([float](1.0 / 127.0)); & $r3 'sfmpy' 2 2 5
    & $read 5 18 (4 * $word); & $r3 'add' 3 3 5; & $op @{Op = 'asl-i'; d = 3; s = 3; i = 23 }; & $r3 'add' 2 2 3
    & $imm 1 0x007FFFFF; & $r3 'and' 5 2 1; & $imm 1 0x00800000; & $r3 'or' 5 5 1; & $op @{Op = 'lsr-i'; d = 5; s = 5; i = 9 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 16 }; & $op @{Op = 'vsplat'; d = 30; s = 5 }
    # r6 = p, r7 = max(0, 1 - p), r6 = max(1, p)
    & $op @{Op = 'lsr-i'; d = 3; s = 2; i = 23 }; & $imm 6 126; & $r3 'sub' 6 6 3; & $imm 1 1; & $r3 'sub' 7 1 6; & $imm 3 0; & $r3 'max' 7 7 3; & $r3 'max' 6 6 1; & $op @{Op = 'addi'; d = 12; s = 6; i = -1 }
    & $splat 29 1
    & $loop 32 $name
    & $load 0 9; & $load 1 10
    & $r3 'vmpyie-w-uh' 2 0 1; & $r3 'vasl-w' 2 2 7; & $r3 'vmpyo-w-h-rnd' 3 2 30
    & $r3 'vasr-w' 4 3 6; & $r3 'vasr-w' 5 3 12; & $r3 'vand' 5 5 29; & $r3 'vadd-w' 4 4 5
    & $store 4 11
    & $imm 1 8192; & $r3 'add' 9 9 1; & $more 10 128; & $more 11 128
    & $op @{Op = 'endloop0' }
}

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
# ---- gate's and up's row, converted
& $op @{Op = 'asl-i'; d = 9; s = 16; i = 7 }; & $r3 'add' 9 22 9; & $place 10 18 1280; & $op @{Op = 'asl-i'; d = 1; s = 17; i = 12 }; & $r3 'add' 10 10 1; & $place 11 19 $GAt
Add-Convert 0 'gate'
& $op @{Op = 'asl-i'; d = 9; s = 16; i = 7 }; & $r3 'add' 9 22 9; & $imm 1 262144; & $r3 'add' 9 9 1; & $place 10 18 70912; & $op @{Op = 'asl-i'; d = 1; s = 17; i = 12 }; & $r3 'add' 10 10 1; & $place 11 19 $UAt
Add-Convert 1 'up'
# ---- SiLU(g)
& $place 0 19 $GAt; & $place 1 19 $OnesAt; & $place 2 19 $RecordAt; & $place 3 19 $SAt
[hashtable[]]$steps = [GateKernels]::SiluTimes('inner_silu'); foreach ($step_ in $steps[7..($steps.Length - 8)]) { & $op $step_ }
# ---- h = u SiLU(g) / 2^31 by the second factor's two halves, with down's sign
& $place 9 19 $UAt; & $place 10 19 $SAt; & $op @{Op = 'addi'; d = 11; s = 24; i = 0 }; & $place 12 18 140544; & $op @{Op = 'asl-i'; d = 1; s = 17; i = 12 }; & $r3 'add' 12 12 1; & $imm 7 15
& $loop 32 'gated'
& $load 0 9; & $load 1 10; & $load 4 12; & $r3 'vmpyo-w-h-rnd' 2 0 1; & $r3 'vmpye-w-uh' 3 0 1; & $r3 'vasr-w' 3 3 7; & $r3 'vadd-w' 2 2 3
& $r3 'vxor' 2 2 4; & $r3 'vsub-w' 2 2 4; & $store 2 11
& $more 9 128; & $more 10 128; & $more 11 128; & $more 12 128
& $op @{Op = 'endloop0' }
# ---- the transform of the 1,024 (New-RowLibrary.ps1's)
& $op @{Op = 'addi'; d = 10; s = 24; i = 0 }; & $imm 4 4; & $imm 5 1024
$far = 1, 2, 3, 6, 7; foreach ($s in 0..4) { & $imm $far[$s] (4 -shl $s) }
& $op @{Op = 'loop0-r'; s = 4; Label = 'turn' }; & $label 'turn'
foreach ($k in 0..7) { & $load $k 10 (128 * $k) }
foreach ($s in 0..4) {
    foreach ($k in 0, 2, 4, 6) { & $op @{Op = 'vshuff'; d = 20; s = ($k + 1); t = $k; r = $far[$s] }; & $r3 'vadd-w' 22 20 21; & $r3 'vsub-w' 23 20 21; & $op @{Op = 'vshuff'; d = $k; s = 23; t = 22; r = $far[$s] } }
}
foreach ($k in 0, 2, 4, 6) { & $r3 'vadd-w' (8 + $k) $k ($k + 1); & $r3 'vsub-w' (9 + $k) $k ($k + 1) }
foreach ($k in 0, 4) { foreach ($i in 0, 1) { & $r3 'vadd-w' ($k + $i) (8 + $k + $i) (10 + $k + $i); & $r3 'vsub-w' ($k + $i + 2) (8 + $k + $i) (10 + $k + $i) } }
foreach ($i in 0..3) { & $r3 'vadd-w' (8 + $i) $i (4 + $i); & $r3 'vsub-w' (12 + $i) $i (4 + $i) }
foreach ($k in 0..7) { & $store (8 + $k) 10 (128 * $k) }
& $r3 'add' 10 10 5
& $op @{Op = 'endloop0' }
& $op @{Op = 'addi'; d = 10; s = 24; i = 0 }; & $imm 4 8; & $imm 5 1024; & $r3 'add' 11 10 5; & $r3 'add' 12 11 5; & $r3 'add' 13 12 5
& $op @{Op = 'loop0-r'; s = 4; Label = 'cross' }; & $label 'cross'
foreach ($k in 0..3) { & $load $k (10 + $k) }
& $r3 'vadd-w' 4 0 1; & $r3 'vsub-w' 5 0 1; & $r3 'vadd-w' 6 2 3; & $r3 'vsub-w' 7 2 3
& $r3 'vadd-w' 0 4 6; & $r3 'vadd-w' 1 5 7; & $r3 'vsub-w' 2 4 6; & $r3 'vsub-w' 3 5 7
foreach ($k in 0..3) { & $store $k (10 + $k) }
foreach ($k in 0..3) { & $more (10 + $k) 128 }
& $op @{Op = 'endloop0' }
# ---- codes: (v G + 2^14) >> 15, shifted by the places with rounding, kept within 127 and counted where cut; 128 columns at a time into 128 bytes plus 128
& $read 5 18 8; & $op @{Op = 'vsplat'; d = 30; s = 5 }; & $read 6 18 12; & $op @{Op = 'addi'; d = 7; s = 6; i = -1 }
& $splat 29 1; & $splat 28 127; & $splat 27 -127; & $splat 26 0x80808080L; & $place 9 19 $CountAt; & $load 25 9
# r25: the row's place in the piece's activations, 65,536 r17 + 32 r16
& $place 25 23 $CodesOut; & $op @{Op = 'asl-i'; d = 1; s = 17; i = 16 }; & $r3 'add' 25 25 1; & $op @{Op = 'asl-i'; d = 1; s = 16; i = 5 }; & $r3 'add' 25 25 1
& $op @{Op = 'addi'; d = 9; s = 24; i = 0 }; & $place 10 19 $PackAt
& $loop 8 'codes'
foreach ($k in 0..3) {
    & $load $k 9 (128 * $k); & $r3 'vmpyo-w-h-rnd' $k $k 30; & $r3 'vasr-w' 8 $k 6; & $r3 'vasr-w' 9 $k 7; & $r3 'vand' 9 9 29; & $r3 'vadd-w' $k 8 9
    & $r3 'vcmp-gt-w' 0 $k 28; & $op @{Op = 'vadd-w-q'; u = 0; x = 25; s = 29 }; & $r3 'vcmp-gt-w' 1 27 $k; & $op @{Op = 'vadd-w-q'; u = 1; x = 25; s = 29 }
    & $r3 'vmin-w' $k $k 28; & $r3 'vmax-w' $k $k 27
}
& $r3 'vshuffe-h' 4 1 0; & $r3 'vshuffe-h' 5 3 2
& $op @{Op = 'vdeal-h'; d = 6; s = 4 }; & $op @{Op = 'vdeal-h'; d = 7; s = 5 }; & $r3 'vpacke-b' 8 7 6; & $r3 'vxor' 8 8 26
& $store 8 10
# the 128 bytes are four blocks of 32 inputs, 2,048 apart in the activations
& $op @{Op = 'addi'; d = 11; s = 25; i = 0 }
foreach ($q in 0..3) { foreach ($w in 0..7) { & $read 1 10 (32 * $q + 4 * $w); & $write 11 (4 * $w) 1 }; & $more 11 2048 }
& $more 25 8192; & $more 9 512
& $op @{Op = 'endloop0' }
& $place 9 19 $CountAt; & $store 25 9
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
