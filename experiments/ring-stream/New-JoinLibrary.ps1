#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of what joins two parts of a layer: the residual add, the sum as floats for the next norm's row step, and each row's 1 / RMS. NOT RUN on a phone.
.DESCRIPTION
Experiment only. PSC emits everything. One thread, no packets, no fast memory: it is there to be right, and says nothing about speed. The steps are
Chain.Arithmetic.ps1's [ChainPlain]::Join. 64 rows of 5,120, whole numbers in 2^-20.

Buffers: 1: x, then what is added to it. 2 and 3: unused. 4: record (0, 8 first and last tick, 44 done), from 4,096 x1 (int32), its floats, then 64 scales (float).
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608,
    # give New-ChainLibrary.ps1 the job's steps and build nothing
    [switch]$Part,
    # the rows done: $Begin leaves the first in r16 with the row pointers at it, $End leaves the one past the last in r1 (New-MlphalfLibrary.ps1 gives each thread its own)
    # $Squares, a block that leaves in r12 the address of 20,480 bytes in memory: the rows' floats and their squares are then made by the vector unit, the same words, and
    # only the squares' sum, in the same order, is scalar (New-MlphalfLibrary.ps1; the library of this file by itself is unchanged)
    [scriptblock]$Squares,
    # with -Squares: the same floats and squares by integer operations only (Join.Integer.ps1), the squares' sum by scalar sfsub as without -Squares
    [switch]$Integer,
    [scriptblock]$Begin = { & $op @{Op = 'imm'; d = 16; i = 0 } }, [scriptblock]$End = { & $imm 1 64 })
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$set = { param([int]$r, [double]$value) & $imm $r ([BitConverter]::SingleToUInt32Bits([float]$value)) }

# r16 the row, r17 x, r18 what is added, r19 x1, r24 the floats, r25 the scales, r23 the record
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }; $first = $j.Count
& $op @{Op = 'addi'; d = 17; s = 20; i = 0 }; & $place 18 20 1310720; & $place 19 23 4096; & $place 24 23 1314816; & $place 25 23 2625536
& $Begin
if ($Integer) { . "$PSScriptRoot/Join.Integer.ps1" }
if ($Squares -and !$Integer) {
    # float(x) = float(x >> 16) 65,536 + float(x & 65,535): both terms exact, so one rounding, as conv-w2sf. float(h) for an int16 h is (bits of 1.5 2^23) + h, less 1.5 2^23
    $vs = { param([int]$v, [long]$value) & $imm 5 $value; & $op @{Op = 'vsplat'; d = $v; s = 5 } }
    & $vs 30 0x4B400000L; & $vs 28 0xFFFFL; & $vs 27 0x4B000000L; & $vs 26 0x47800000L; & $vs 25 0x35800000L; & $imm 6 16
}
& $label 'row'
if ($Integer) { Add-IntegerRow } elseif ($Squares) {
    & $Squares
    & $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'add' }; & $label 'add'
    & $op @{Op = 'vload'; d = 0; s = 17; Offset = 0 }; & $op @{Op = 'vload'; d = 1; s = 18; Offset = 0 }; & $r3 'vadd-w' 2 0 1; & $op @{Op = 'vstore'; t = 2; s = 19; Offset = 0 }
    & $r3 'vasr-w' 3 2 6; & $r3 'vand' 4 2 28; & $r3 'vadd-w' 3 3 30; & $r3 'vsub-sf' 3 3 30; & $r3 'vmpy-sf' 3 3 26; & $r3 'vor' 4 4 27; & $r3 'vsub-sf' 4 4 27; & $r3 'vadd-sf' 3 3 4; & $r3 'vmpy-sf' 3 3 25
    & $op @{Op = 'vstore'; t = 3; s = 24; Offset = 0 }; & $r3 'vmpy-sf' 5 3 3; & $op @{Op = 'vstore'; t = 5; s = 12; Offset = 0 }
    & $more 17 128; & $more 18 128; & $more 19 128; & $more 24 128; & $more 12 128
    & $op @{Op = 'endloop0' }
    # the sum of the squares, element after element as before
    & $more 12 -20480; & $op @{Op = 'imm'; d = 2; i = 0 }
    & $imm 4 640; & $op @{Op = 'loop0-r'; s = 4; Label = 'float' }; & $label 'float'
    $into = 3, 5, 7, 8, 9, 10, 11, 13
    for ($k = 0; $k -lt 8; $k++) { & $read $into[$k] 12 (4 * $k) }
    for ($k = 0; $k -lt 8; $k++) { & $r3 'sfadd' 2 2 $into[$k] }
    & $more 12 32
    & $op @{Op = 'endloop0' }
} else {
& $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'add' }; & $label 'add'
& $op @{Op = 'vload'; d = 0; s = 17; Offset = 0 }; & $op @{Op = 'vload'; d = 1; s = 18; Offset = 0 }; & $r3 'vadd-w' 2 0 1; & $op @{Op = 'vstore'; t = 2; s = 19; Offset = 0 }
& $more 17 128; & $more 18 128; & $more 19 128
& $op @{Op = 'endloop0' }
# floats and the sum of their squares (a + b is a - (0 - b))
& $op @{Op = 'addi'; d = 9; s = 19; i = -20480 }; & $set 11 (1.0 / 1048576.0); & $op @{Op = 'imm'; d = 12; i = 0 }; & $op @{Op = 'imm'; d = 2; i = 0 }
& $imm 4 5120; & $op @{Op = 'loop0-r'; s = 4; Label = 'float' }; & $label 'float'
& $read 1 9 0; & $op @{Op = 'conv-w2sf'; d = 1; s = 1 }; & $r3 'sfmpy' 1 1 11; & $write 24 0 1; & $r3 'sfmpy' 3 1 1; & $r3 'sfsub' 3 12 3; & $r3 'sfsub' 2 2 3
& $more 9 4; & $more 24 4
& $op @{Op = 'endloop0' }
}
# the mean, 1e-6 added, and its inverse root into r1
& $set 1 (1.0 / 5120.0); & $r3 'sfmpy' 0 2 1; & $set 1 -1e-6; & $r3 'sfsub' 0 0 1
& $op @{Op = 'lsr-i'; d = 2; s = 0; i = 1 }; & $imm 1 0x5F3759DFL; & $r3 'sub' 1 1 2; & $set 4 0.5; & $r3 'sfmpy' 2 0 4; & $set 4 1.5
foreach ($n in 1..3) { & $r3 'sfmpy' 3 2 1; & $r3 'sfmpy' 3 3 1; & $r3 'sfsub' 3 4 3; & $r3 'sfmpy' 1 1 3 }
& $write 25 0 1; & $more 25 4
& $more 16 1; & $End; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
# New-ChainLibrary.ps1 takes the steps between entry and timing
if ($Part) { return , $j.GetRange($first, $j.Count - $first).ToArray() }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

# the Check host gives a weight buffer of the header and the 128 bytes of unused table rounded up to 4,096
$layout = [ordered]@{ Tiles = 1; InputBytes = 2621440; WeightBytes = 8192; ParameterBytes = 4096; OutputBytes = 2625792; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = 1312896; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_join_skel.so', 'bg_join_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_join_skel.so", [byte[]]$made.Bytes)
"Join Library SHA256=$((Get-FileHash "$Out/libbg_join_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"