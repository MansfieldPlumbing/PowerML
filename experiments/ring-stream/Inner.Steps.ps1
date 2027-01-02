# One row of one piece between the MLP's two matrix passes, as steps, for New-InnerLibrary.ps1 and New-MlphalfLibrary.ps1 (which dot-source it). r16 the row, r17 the piece,
# r18 the parameters (New-InnerLibrary.ps1's buffer 2), r19 a work room, r22 the piece's N, r24 = r19 + HAt. $RowWords puts the row's 1 / RMS into r2 and its E and P into
# r3 and r5; $CodesBase puts the piece's activations' address into r25. r0 to r15, r25, loop 0, every vector register and predicates are lost.
# What a caller may set before dot-sourcing this: $InnerUnroll, the vectors a turn of the convert and gated loops works on (1, 2 or 4: more to overlap in packets, the same
# words), and $CodesStart, $CodesEach and $CodesEnd, where the row's codes go. Unset, one vector a turn and the codes placed by scalar words, for New-InnerLibrary.ps1.
if (!$InnerUnroll) { $InnerUnroll = 1 }
if (!$CodesStart) {
    # r25: the row's place in the piece's activations, 65,536 r17 + 32 r16; a vector of 128 codes is four blocks of 32 inputs, 2,048 apart there
    $CodesStart = { & $CodesBase; & $op @{Op = 'asl-i'; d = 1; s = 16; i = 5 }; & $r3 'add' 25 25 1; & $place 10 19 $PackAt }
    $CodesEach = {
        & $store 8 10
        & $op @{Op = 'addi'; d = 11; s = 25; i = 0 }
        foreach ($q in 0..3) { foreach ($w in 0..7) { & $read 1 10 (32 * $q + 4 * $w); & $write 11 (4 * $w) 1 }; & $more 11 2048 }
        & $more 25 8192
    }
    $CodesEnd = { }
}
# One matrix's row into 1,024 contiguous numbers: r9 the row in its first tile, r10 its columns' multipliers, r11 where; Kx the word of its base. The row is r16,
# r18 the tables, r19 the work room.
# A row's factor, K read from word $word of the parameters: r2 to r7, r12 and r30 (v) set. r16 the row.
function Add-Factor([int]$word) {
    # s = (f P) / 127, its exponent raised by E + K; m its mantissa in 15 bits, p = 126 - exponent; where p < 1 N goes up 1 - p places first
    # r2 the row's 1 / RMS, r3 its E, r5 its P
    & $RowWords
    & $op @{Op = 'conv-w2sf'; d = 5; s = 5 }; & $r3 'sfmpy' 2 2 5; & $set 5 ([float](1.0 / 127.0)); & $r3 'sfmpy' 2 2 5
    & $read 5 18 (4 * $word); & $r3 'add' 3 3 5; & $op @{Op = 'asl-i'; d = 3; s = 3; i = 23 }; & $r3 'add' 2 2 3
    & $imm 1 0x007FFFFF; & $r3 'and' 5 2 1; & $imm 1 0x00800000; & $r3 'or' 5 5 1; & $op @{Op = 'lsr-i'; d = 5; s = 5; i = 9 }; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 16 }; & $op @{Op = 'vsplat'; d = 30; s = 5 }
    # r6 = p, r7 = max(0, 1 - p), r6 = max(1, p)
    & $op @{Op = 'lsr-i'; d = 3; s = 2; i = 23 }; & $imm 6 126; & $r3 'sub' 6 6 3; & $imm 1 1; & $r3 'sub' 7 1 6; & $imm 3 0; & $r3 'max' 7 7 3; & $r3 'max' 6 6 1; & $op @{Op = 'addi'; d = 12; s = 6; i = -1 }
}
function Add-Convert([int]$word, [string]$name) {
    Add-Factor $word
    & $splat 29 1
    # the N stand 8,192 apart (a tile after another); the multipliers and the row side by side
    & $imm 1 8192
    & $loop (32 / $InnerUnroll) $name
    foreach ($k in 0..($InnerUnroll - 1)) { & $load (6 * $k) 9; & $r3 'add' 9 9 1; & $load (6 * $k + 1) 10 (128 * $k) }
    foreach ($k in 0..($InnerUnroll - 1)) {
        $v_ = 6 * $k
        & $r3 'vmpyie-w-uh' ($v_ + 2) $v_ ($v_ + 1); & $r3 'vasl-w' ($v_ + 2) ($v_ + 2) 7; & $r3 'vmpyo-w-h-rnd' ($v_ + 3) ($v_ + 2) 30
        & $r3 'vasr-w' ($v_ + 4) ($v_ + 3) 6; & $r3 'vasr-w' ($v_ + 5) ($v_ + 3) 12; & $r3 'vand' ($v_ + 5) ($v_ + 5) 29; & $r3 'vadd-w' ($v_ + 4) ($v_ + 4) ($v_ + 5)
        & $store ($v_ + 4) 11 (128 * $k)
    }
    & $more 10 (128 * $InnerUnroll); & $more 11 (128 * $InnerUnroll)
    & $op @{Op = 'endloop0' }
}


function Add-InnerRow {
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
& $loop (32 / $InnerUnroll) 'gated'
foreach ($k in 0..($InnerUnroll - 1)) {
    $v_ = 5 * $k; $o_ = 128 * $k
    & $load $v_ 9 $o_; & $load ($v_ + 1) 10 $o_; & $load ($v_ + 4) 12 $o_; & $r3 'vmpyo-w-h-rnd' ($v_ + 2) $v_ ($v_ + 1); & $r3 'vmpye-w-uh' ($v_ + 3) $v_ ($v_ + 1); & $r3 'vasr-w' ($v_ + 3) ($v_ + 3) 7; & $r3 'vadd-w' ($v_ + 2) ($v_ + 2) ($v_ + 3)
    & $r3 'vxor' ($v_ + 2) ($v_ + 2) ($v_ + 4); & $r3 'vsub-w' ($v_ + 2) ($v_ + 2) ($v_ + 4); & $store ($v_ + 2) 11 $o_
}
foreach ($r in 9, 10, 11, 12) { & $more $r (128 * $InnerUnroll) }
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
& $CodesStart
& $op @{Op = 'addi'; d = 9; s = 24; i = 0 }
& $loop 8 'codes'
foreach ($k in 0..3) {
    & $load $k 9 (128 * $k); & $r3 'vmpyo-w-h-rnd' $k $k 30; & $r3 'vasr-w' 8 $k 6; & $r3 'vasr-w' 9 $k 7; & $r3 'vand' 9 9 29; & $r3 'vadd-w' $k 8 9
    & $r3 'vcmp-gt-w' 0 $k 28; & $op @{Op = 'vadd-w-q'; u = 0; x = 25; s = 29 }; & $r3 'vcmp-gt-w' 1 27 $k; & $op @{Op = 'vadd-w-q'; u = 1; x = 25; s = 29 }
    & $r3 'vmin-w' $k $k 28; & $r3 'vmax-w' $k $k 27
}
& $r3 'vshuffe-h' 4 1 0; & $r3 'vshuffe-h' 5 3 2
& $op @{Op = 'vdeal-h'; d = 6; s = 4 }; & $op @{Op = 'vdeal-h'; d = 7; s = 5 }; & $r3 'vpacke-b' 8 7 6; & $r3 'vxor' 8 8 26
& $CodesEach; & $more 9 512
& $op @{Op = 'endloop0' }
& $place 9 19 $CountAt; & $store 25 9
& $CodesEnd
}