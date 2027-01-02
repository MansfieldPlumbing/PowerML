#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the layer's first row step: 64 rows of 5,120 floats to the matrix unit's 8-bit activations. NOT RUN on a phone.
.DESCRIPTION
Experiment only. PSC emits everything. One vector thread, no packets, no fast memory: it is there to be right, and says nothing about speed. The steps are Row.Arithmetic.ps1's,
vector instruction by vector instruction: a gain and a sign for each channel as whole numbers under the row's largest exponent, a Walsh-Hadamard transform of each 1,024
(the joined block's), the row's largest, codes (the joined block's), four rows at a time turned into the matrix unit's order (the joined block's).

Buffers: 1: the rows, float32, row after row. 2: a 4,096-byte header, then the tables (61,440 bytes). 3: unused. 4: record (0, 8 first and last tick, 44 done),
from 4,096 the activations (160 blocks of 32 inputs, each 64 rows of 32 bytes), at 331,776 two words a row (E and P), then work room.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608,
    # Turn: the rows are whole numbers (int32) of the recurrence's gated heads, 6,144 wide, with a sign a channel and no gain (Turn.Arithmetic.ps1); the two words a row
    # are the places moved and P, and the tables are 6,144 words 0 or -1
    [switch]$Turn,
    # give New-ChainLibrary.ps1 the job's steps and build nothing
    [switch]$Part,
    # the rows done and where they work: $Begin leaves the first row's number in r19 (r20 gives that row), $End the one past the last in r1; $Work leaves the row's words,
    # four rows' codes and the work vector in r24, r25, r26; $Acts leaves the activations' start in r3. New-MlphalfLibrary.ps1 gives each thread its own
    [scriptblock]$Begin = { & $op @{Op = 'imm'; d = 19; i = 0 } }, [scriptblock]$End = { & $imm 1 64 },
    [scriptblock]$Work = { & $place 24 23 $RowAt; & $place 25 23 $CodesAt; & $place 26 23 $ScratchAt }, [scriptblock]$Acts = { & $place 3 23 4096 })
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
# the row's width; where the two words a row, the row's numbers, four rows' codes and the work vector stand in buffer 4
[int]$width = $Turn ? 6144 : 5120; [int]$vectors = $width / 32; [int]$blocks = $width / 1024
[long]$WordsAt = 4096 + 64 * $width; [long]$RowAt = $WordsAt + 4096; [long]$CodesAt = $RowAt + 4 * $width; [long]$ScratchAt = $CodesAt + 4 * $width; [long]$OutBytes = $ScratchAt + 128
$library = $Turn ? 'turn' : 'row'
# what the entry asks of the weight buffer at least: -Rows host gives 65,536, -Checks host gives the header and the tables rounded up to 4,096
[long]$WeightBytes = $Turn ? (4096 + 4 * $width + 4095) -band -4096 : 65536
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
$r3 = { param([string]$o, [int]$d, [int]$s, [int]$t) & $op @{Op = $o; d = $d; s = $s; t = $t } }
$load = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vload'; d = $v; s = $at; Offset = $offset } }
$store = { param([int]$v, [int]$at, [int]$offset = 0) & $op @{Op = 'vstore'; t = $v; s = $at; Offset = $offset } }
$more = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by } }
$splat = { param([int]$v, [long]$value) & $imm 8 $value; & $op @{Op = 'vsplat'; d = $v; s = 8 } }
# the largest word of v24 into lane 0 and into r{d}
function Get-Largest([int]$d) {
    foreach ($n in 64, 32, 16, 8, 4) {
        if ($n -lt 8) { & $op @{Op = 'valign-imm'; d = 21; s = 24; t = 24; i = $n } } else { & $imm 7 $n; & $op @{Op = 'valign'; d = 21; s = 24; t = 24; r = 7 } }
        & $r3 'vmax-w' 24 24 21
    }
    & $store 24 26; & $read $d 26 0
}

# r16 E, r17 the row, r18 the tables, r19 the row's number, r23 the record, r24 the row's 5,120 words, r25 four rows' codes, r26 a vector of work room
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }; $first = $j.Count
& $op @{Op = 'addi'; d = 17; s = 20; i = 0 }; & $place 18 21 4096; & $Begin
& $Work
& $label 'row'
if ($Turn) {
# ---- the row's largest |v| (v24); places a = 19 - floor(log2) bring it under 2^20, to the left or the right
& $r3 'vxor' 24 24 24; & $op @{Op = 'addi'; d = 9; s = 17; i = 0 }
& $imm 4 $vectors; & $op @{Op = 'loop0-r'; s = 4; Label = 'top' }; & $label 'top'
& $load 0 9; & $op @{Op = 'vabs-w'; d = 1; s = 0 }; & $r3 'vmax-w' 24 24 1; & $more 9 128
& $op @{Op = 'endloop0' }
Get-Largest 8
& $imm 3 1; & $r3 'max' 8 8 3; & $op @{Op = 'conv-w2sf'; d = 2; s = 8 }; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 23 }; & $imm 16 146; & $r3 'sub' 16 16 2
# r16 a (kept for the row's word), r10 left, r8 right
& $op @{Op = 'imm'; d = 3; i = 0 }; & $r3 'max' 10 16 3; & $r3 'sub' 8 3 16; & $r3 'max' 8 8 3
# ---- (v, moved) with the channel's sign
& $op @{Op = 'addi'; d = 9; s = 17; i = 0 }; & $op @{Op = 'addi'; d = 10; s = 10; i = 0 }; & $op @{Op = 'addi'; d = 11; s = 18; i = 0 }; & $op @{Op = 'addi'; d = 13; s = 24; i = 0 }
& $imm 4 $vectors; & $op @{Op = 'loop0-r'; s = 4; Label = 'whole' }; & $label 'whole'
& $load 0 9; & $load 2 11; & $r3 'vasl-w' 0 0 10; & $r3 'vasr-w' 0 0 8; & $r3 'vxor' 0 0 2; & $r3 'vsub-w' 0 0 2; & $store 0 13
& $more 9 128; & $more 11 128; & $more 13 128
& $op @{Op = 'endloop0' }
} else {
# ---- the row's largest exponent
& $r3 'vxor' 24 24 24; & $splat 29 255; & $op @{Op = 'imm'; d = 1; i = 1 }; & $op @{Op = 'imm'; d = 2; i = 24 }
& $op @{Op = 'addi'; d = 9; s = 17; i = 0 }; & $place 11 18 40960
& $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'top' }; & $label 'top'
& $load 0 9; & $load 1 11; & $r3 'vasl-w' 0 0 1; & $r3 'vasr-w' 0 0 2; & $r3 'vand' 0 0 29; & $r3 'vadd-w' 0 0 1; & $r3 'vmax-w' 24 24 0; & $more 9 128; & $more 11 128
& $op @{Op = 'endloop0' }
Get-Largest 16
# ---- whole numbers: p = mantissa x gain, shifted by E + 10 - e, at most 31, with the sign after
& $splat 31 0x007FFFFF; & $splat 30 0x00800000; & $splat 29 255; & $op @{Op = 'addi'; d = 8; s = 16; i = 10 }; & $op @{Op = 'vsplat'; d = 28; s = 8 }; & $splat 27 31; & $r3 'vxor' 26 26 26
& $op @{Op = 'imm'; d = 1; i = 1 }; & $op @{Op = 'imm'; d = 2; i = 24 }; & $op @{Op = 'imm'; d = 3; i = 31 }; & $op @{Op = 'imm'; d = 6; i = 7 }
& $op @{Op = 'addi'; d = 9; s = 17; i = 0 }; & $op @{Op = 'addi'; d = 10; s = 18; i = 0 }; & $place 11 18 20480; & $place 12 18 40960; & $op @{Op = 'addi'; d = 13; s = 24; i = 0 }
& $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'whole' }; & $label 'whole'
& $load 0 9; & $load 1 12; & $load 2 10; & $load 3 11
& $r3 'vasr-w' 4 0 3; & $r3 'vxor' 4 4 3
& $r3 'vand' 5 0 31; & $r3 'vor' 5 5 30; & $r3 'vasl-w' 5 5 6; & $r3 'vmpyo-w-h-rnd' 6 5 2
& $r3 'vasl-w' 7 0 1; & $r3 'vasr-w' 7 7 2; & $r3 'vand' 7 7 29; & $r3 'vadd-w' 7 7 1
& $r3 'vsub-w' 7 28 7; & $r3 'vsub-w' 8 27 7; & $r3 'vmax-w' 8 8 26; & $r3 'vsub-w' 7 27 8
& $r3 'vasr-wv' 6 6 7; & $r3 'vxor' 6 6 4; & $r3 'vsub-w' 6 6 4
& $store 6 13; foreach ($r in 9, 10, 11, 12, 13) { & $more $r 128 }
& $op @{Op = 'endloop0' }
}
# ---- the transform of each 1,024: five stages inside pairs of vectors, three among eight vectors, two among 32; v24 keeps the largest of all five
& $r3 'vxor' 24 24 24
foreach ($block in 0..($blocks - 1)) {
    & $place 10 24 (4096 * $block); & $imm 4 4; & $imm 5 1024
    $far = 1, 2, 3, 6, 7; foreach ($s in 0..4) { & $imm $far[$s] (4 -shl $s) }
    & $op @{Op = 'loop0-r'; s = 4; Label = "turn$block" }; & $label "turn$block"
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
    & $place 10 24 (4096 * $block); & $imm 4 8; & $imm 5 1024; & $r3 'add' 11 10 5; & $r3 'add' 12 11 5; & $r3 'add' 13 12 5
    & $op @{Op = 'loop0-r'; s = 4; Label = "cross$block" }; & $label "cross$block"
    foreach ($k in 0..3) { & $load $k (10 + $k) }
    & $r3 'vadd-w' 4 0 1; & $r3 'vsub-w' 5 0 1; & $r3 'vadd-w' 6 2 3; & $r3 'vsub-w' 7 2 3
    & $r3 'vadd-w' 0 4 6; & $r3 'vadd-w' 1 5 7; & $r3 'vsub-w' 2 4 6; & $r3 'vsub-w' 3 5 7
    foreach ($k in 0..3) { & $store $k (10 + $k); & $op @{Op = 'vabs-w'; d = (8 + $k); s = $k }; & $r3 'vmax-w' 24 24 (8 + $k) }
    foreach ($k in 0..3) { & $more (10 + $k) 128 }
    & $op @{Op = 'endloop0' }
}
Get-Largest 8
# ---- the peak P (r8), the places a that bring it under 2^31 (r10), the gain 127 x 2^22 / (P << a >> 16) (r11): the joined block's steps, with 7 places more
& $imm 3 1; & $r3 'max' 8 8 3
# E and P of this row
& $op @{Op = 'asl-i'; d = 1; s = 19; i = 3 }; & $place 2 23 $WordsAt; & $r3 'add' 2 2 1; & $write 2 0 16; & $write 2 4 8
& $op @{Op = 'conv-w2sf'; d = 2; s = 8 }; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 23 }; & $imm 10 157; & $r3 'sub' 10 10 2; & $op @{Op = 'imm'; d = 3; i = 0 }; & $r3 'max' 10 10 3
& $r3 'vasl-w' 24 24 10; & $store 24 26; & $read 2 26 0; & $op @{Op = 'lsr-i'; d = 2; s = 2; i = 16 }; & $op @{Op = 'conv-w2sf'; d = 2; s = 2 }
& $imm 4 0x7EF311C3L; & $r3 'sub' 9 4 2; & $imm 5 ([BitConverter]::SingleToUInt32Bits([float]2.0))
foreach ($k in 1..4) { & $r3 'sfmpy' 4 2 9; & $r3 'sfsub' 4 5 4; & $r3 'sfmpy' 9 9 4 }
& $imm 4 ([BitConverter]::SingleToUInt32Bits([float]532676608.0)); & $r3 'sfmpy' 9 9 4; & $op @{Op = 'conv-sf2w-chop'; d = 11; s = 9 }; & $imm 3 32767; & $r3 'min' 11 11 3
# ---- codes: 40 times four vectors into 128 bytes, at 512 c + 128 (row mod 4) of the four rows' place
& $op @{Op = 'vsplat-h'; d = 30; s = 11 }; & $splat 29 0x80808080L; & $imm 8 64; & $op @{Op = 'vsplat-h'; d = 28; s = 8 }; & $op @{Op = 'imm'; d = 6; i = 7 }
& $op @{Op = 'addi'; d = 1; s = 24; i = 0 }; & $op @{Op = 'imm'; d = 2; i = 3 }; & $r3 'and' 2 19 2; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 7 }; & $r3 'add' 2 25 2; & $imm 4 ($width / 128); & $imm 5 512
& $op @{Op = 'loop0-r'; s = 4; Label = 'codes' }; & $label 'codes'
foreach ($k in 0..3) { & $load $k 1 (128 * $k); & $r3 'vasl-w' $k $k 10 }
& $r3 'vshuffo-h' 4 1 0; & $r3 'vshuffo-h' 5 3 2; & $r3 'vmpy-h-rnd-sat' 4 4 30; & $r3 'vmpy-h-rnd-sat' 5 5 30; & $r3 'vadd-h-sat' 4 4 28; & $r3 'vadd-h-sat' 5 5 28; & $r3 'vasr-h' 4 4 6; & $r3 'vasr-h' 5 5 6
& $op @{Op = 'vdeal-h'; d = 6; s = 4 }; & $op @{Op = 'vdeal-h'; d = 7; s = 5 }; & $r3 'vpacke-b' 8 7 6; & $r3 'vxor' 8 8 29
& $store 8 2; & $more 1 512; & $r3 'add' 2 2 5
& $op @{Op = 'endloop0' }
# after every fourth row, the four rows' codes into the matrix unit's order
& $op @{Op = 'imm'; d = 1; i = 3 }; & $r3 'and' 1 19 1; & $op @{Op = 'imm'; d = 0; i = 3 }; & $r3 'eq' 0 1 0; & $op @{Op = 'jump-p'; u = 0; Label = 'put' }; & $jump 'next'
& $label 'put'
& $op @{Op = 'addi'; d = 1; s = 25; i = 0 }; & $op @{Op = 'addi'; d = 2; s = 19; i = -3 }; & $op @{Op = 'asl-i'; d = 2; s = 2; i = 5 }; & $Acts; & $r3 'add' 2 3 2
& $imm 4 ($width / 128); & $imm 5 2048; & $imm 6 32; & $imm 7 64
& $op @{Op = 'loop0-r'; s = 4; Label = 'give' }; & $label 'give'
foreach ($k in 0..3) { & $load $k 1 (128 * $k) }
& $op @{Op = 'vshuff'; d = 4; s = 1; t = 0; r = 6 }; & $op @{Op = 'vshuff'; d = 6; s = 3; t = 2; r = 6 }
& $op @{Op = 'vshuff'; d = 8; s = 6; t = 4; r = 7 }; & $op @{Op = 'vshuff'; d = 10; s = 7; t = 5; r = 7 }
foreach ($v in 8, 10, 9, 11) { & $store $v 2; & $r3 'add' 2 2 5 }
& $more 1 512
& $op @{Op = 'endloop0' }
& $label 'next'
& $place 17 17 (4 * $width); & $more 19 1; & $End; & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'row' }
# New-ChainLibrary.ps1 takes the steps between entry and timing
if ($Part) { return , $j.GetRange($first, $j.Count - $first).ToArray() }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$layout = [ordered]@{ Tiles = 1; InputBytes = 256 * $width; WeightBytes = $WeightBytes; ParameterBytes = 4096; OutputBytes = $OutBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${library}_skel.so", "bg_${library}_skel_handle_invoke", [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_${library}_skel.so", [byte[]]$made.Bytes)
"$library Library SHA256=$((Get-FileHash "$Out/libbg_${library}_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"
