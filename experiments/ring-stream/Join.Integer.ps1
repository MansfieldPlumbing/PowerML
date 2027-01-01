# One row of the join by integer vector operations, for New-JoinLibrary.ps1 -Squares -Integer, which dot-sources this: x1 = x + added, its floats
# (float(x1) 2^-20, rounded to nearest, ties to even, as conv-w2sf and sfmpy by 2^-20), their squares (rounded the same way, as sfmpy), and the squares' sum,
# element after element by sfsub. No .sf vector operation and no vector conversion: on integers every rounding is written out, so the bits are the scalar ones.
# In: r12 20,480 bytes for the squares; r17, r18, r19, r24 the row's pointers. Lost: r0 to r11, r13, loop 0, vector registers, predicates. Out: r2 the sum,
# r12 where it was, r17, r18, r19, r24 at the next row
function Add-IntegerRow {
    & $Squares
    $vs = { param([int]$v, [long]$value) & $imm 4 $value; & $op @{Op = 'vsplat'; d = $v; s = 4 } }
    & $vs 31 0xFFFFFFFFL; & $vs 30 0L; & $vs 29 1L; & $vs 28 0xFFFL; & $vs 27 0xFFL; & $vs 26 158L; & $vs 25 ((20 -shl 23)); & $vs 24 0x80000000L; & $vs 23 0x7FFFFFL; & $vs 22 0x800000L; & $vs 21 0xFFFFFFL
    # the shift amounts, each in its own register
    $by = @{}; $n = 0; foreach ($amount in 1, 2, 4, 8, 12, 16, 23, 24, 28, 30, 31) { $register = (1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 13)[$n]; & $op @{Op = 'imm'; d = $register; i = $amount }; $by[$amount] = $register; $n++ }
    & $imm 4 160; & $op @{Op = 'loop0-r'; s = 4; Label = 'add' }; & $label 'add'
    & $op @{Op = 'vload'; d = 0; s = 17; Offset = 0 }; & $op @{Op = 'vload'; d = 1; s = 18; Offset = 0 }; & $r3 'vadd-w' 2 0 1; & $op @{Op = 'vstore'; t = 2; s = 19; Offset = 0 }
    # ---- v3 the sign (all ones or zero), v4 |x|, v5 the biased exponent of bit 31
    & $r3 'vasr-w' 3 2 $by[31]; & $r3 'vxor' 4 2 3; & $r3 'vsub-w' 4 4 3; & $r3 'vadd-w' 5 26 30
    # shift |x| up until bit 31 is set, by 16, 8, 4, 2, 1 where its top bits are clear
    foreach ($k in 16, 8, 4, 2, 1) {
        $top = 32 - $k
        & $vs 6 (([long]1 -shl $k) - 1); & $r3 'vasr-w' 7 4 $by[$top]; & $r3 'vand' 7 7 6
        & $r3 'vcmp-gt-w' 0 29 7
        & $r3 'vasl-w' 8 4 $by[$k]; & $r3 'vsub-w' 8 8 4; & $op @{Op = 'vadd-w-q'; u = 0; x = 4; s = 8 }
        & $vs 9 (-$k -band 0xFFFFFFFFL); & $op @{Op = 'vadd-w-q'; u = 0; x = 5; s = 9 }
    }
    # ---- the 24 bits and what is below them: up where the rest is above half, or half and the last bit 1; v10 = the float of x 2^-20, its sign set
    & $r3 'vasr-w' 10 4 $by[8]; & $r3 'vand' 10 10 21
    & $r3 'vand' 11 4 27; & $r3 'vand' 12 10 29; & $r3 'vadd-w' 11 11 12; & $vs 13 128L; & $r3 'vcmp-gt-w' 0 11 13; & $op @{Op = 'vadd-w-q'; u = 0; x = 10; s = 29 }
    & $r3 'vsub-w' 5 5 29; & $r3 'vasl-w' 5 5 $by[23]; & $r3 'vadd-w' 10 10 5; & $r3 'vsub-w' 10 10 25
    & $r3 'vand' 11 3 24; & $r3 'vadd-w' 10 10 11
    # where x is 0 (|x| shifted stays 0, every other has bit 31 set) the float is 0
    & $r3 'vcmp-gt-w' 1 4 31; & $r3 'vsub-w' 11 30 10; & $op @{Op = 'vadd-w-q'; u = 1; x = 10; s = 11 }
    & $op @{Op = 'vstore'; t = 10; s = 24; Offset = 0 }
    # ---- the square: m = the 24 bits (v13), a and b its halves of 12; m m = hi 2^24 + lo
    & $r3 'vasr-w' 12 10 $by[23]; & $r3 'vand' 12 12 27
    & $r3 'vand' 13 10 23; & $r3 'vadd-w' 13 13 22
    & $r3 'vasr-w' 14 13 $by[12]; & $r3 'vand' 15 13 28
    & $r3 'vmpyie-w-uh' 16 15 15
    & $r3 'vmpyie-w-uh' 17 14 15; & $r3 'vadd-w' 17 17 17; & $r3 'vasr-w' 18 16 $by[12]; & $r3 'vadd-w' 17 17 18
    & $r3 'vand' 18 17 28; & $r3 'vasl-w' 18 18 $by[12]; & $r3 'vand' 16 16 28; & $r3 'vadd-w' 18 18 16
    & $r3 'vmpyie-w-uh' 19 14 14; & $r3 'vasr-w' 17 17 $by[12]; & $r3 'vadd-w' 19 19 17
    # below 2^47: 24 bits = 2 hi + lo's top bit, the rest doubled, exponent 2 E - 127; from 2^47 (hi above 2^23 - 1): hi, lo, exponent one more. Half is 2^23 in both
    & $r3 'vcmp-gt-w' 0 19 23
    & $r3 'vasr-w' 20 18 $by[23]; & $r3 'vadd-w' 20 20 19; & $r3 'vadd-w' 20 20 19
    & $r3 'vadd-w' 16 18 18; & $r3 'vand' 16 16 21
    & $r3 'vadd-w' 12 12 12; & $vs 17 ((-128) -band 0xFFFFFFFFL); & $r3 'vadd-w' 12 12 17
    & $r3 'vsub-w' 17 19 20; & $op @{Op = 'vadd-w-q'; u = 0; x = 20; s = 17 }
    & $r3 'vsub-w' 17 18 16; & $op @{Op = 'vadd-w-q'; u = 0; x = 16; s = 17 }
    & $op @{Op = 'vadd-w-q'; u = 0; x = 12; s = 29 }
    # v12 is the exponent less 1; up as above
    & $r3 'vand' 17 20 29; & $r3 'vadd-w' 16 16 17; & $r3 'vcmp-gt-w' 0 16 22; & $op @{Op = 'vadd-w-q'; u = 0; x = 20; s = 29 }
    & $r3 'vasl-w' 12 12 $by[23]; & $r3 'vadd-w' 12 12 20
    & $r3 'vsub-w' 17 30 12; & $op @{Op = 'vadd-w-q'; u = 1; x = 12; s = 17 }
    & $op @{Op = 'vstore'; t = 12; s = 12; Offset = 0 }
    & $more 17 128; & $more 18 128; & $more 19 128; & $more 24 128; & $more 12 128
    & $op @{Op = 'endloop0' }
    # ---- the sum: s = s - (0 - x), element after element, four loads ahead of their adds
    & $more 12 -20480; & $op @{Op = 'imm'; d = 2; i = 0 }; & $op @{Op = 'imm'; d = 1; i = 0 }
    & $imm 4 1280; & $op @{Op = 'loop0-r'; s = 4; Label = 'float' }; & $label 'float'
    foreach ($k in 0..3) { & $read (@(3, 5, 7, 8)[$k]) 12 (4 * $k) }
    foreach ($k in 0..3) { & $r3 'sfsub' (@(9, 10, 11, 13)[$k]) 1 (@(3, 5, 7, 8)[$k]) }
    foreach ($k in 0..3) { & $r3 'sfsub' 2 2 (@(9, 10, 11, 13)[$k]) }
    & $more 12 16
    & $op @{Op = 'endloop0' }
    & $more 12 -20480
}
