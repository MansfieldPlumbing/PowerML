# The PC's side of the joined MLP block, compiled by PSC. Gate and up of layer 0: 2 x Inner outputs by 5,120 inputs, weights s t with t in -1, 0, 1 and one FP16 scale s
# for every 128 inputs of an output (the bias is -s). Inputs are 8-bit codes q per row (step = peak / 127, ties to even); the matrix unit sees a = q + 128.
# s = M 2^(E - 25) with M odd or zero. With Eo the least E of an output, gate[r, o] = step_r 2^(Eo - 25) N[r, o], and
# N[r, o] = sum over g of (M_g << (E_g - Eo)) p[r, o, g] - C[o], p = sum over the group of t a, C[o] = 128 sum over g of (M_g << (E_g - Eo)) sum over the group of t.
# N is an int32 and exact. The expected N is worked out from the GGUF file's PTQ1_0 blocks; the tables the chip reads are made from the safetensors file.
class JoinedPlain {
    static [void] Quantize([float[]]$x, [int]$rows, [int]$width, [byte[]]$acts, [double[]]$steps) {
        [int]$depth = $width / 32
        for ([int]$r = 0; $r -lt $rows; $r++) {
            [double]$peak = 0.0
            for ([int]$i = 0; $i -lt $width; $i++) { [double]$v = [Math]::Abs([double]$x[$r * $width + $i]); if ($v -gt $peak) { $peak = $v } }
            [double]$step = $peak / 127.0; $steps[$r] = $step
            for ([int]$i = 0; $i -lt $width; $i++) {
                [int]$q = 0
                if ($step -ne 0.0) { $q = [int][Math]::Clamp([Math]::Round([double]$x[$r * $width + $i] / $step), -127.0, 127.0) }
                $acts[2048 * ($i -shr 5) + 32 * $r + ($i -band 31)] = [byte]($q + 128)
            }
        }
    }
    # M odd or zero, and E, of an FP16 number that is not negative
    static [void] Split([int]$half, [int[]]$made) {
        [int]$e = ($half -shr 10) -band 31; [int]$m = $half -band 1023
        if ($e -eq 31 -or ($half -band 0x8000) -ne 0) { throw 'A scale is negative or not a number.' }
        if ($e -ne 0) { $m += 1024 } else { $e = 1 }
        if ($m -ne 0) { while (($m -band 1) -eq 0) { $m = $m -shr 1; $e++ } }
        $made[0] = $m; $made[1] = $e
    }
    static [int] Code([byte[]]$rows, [int]$rowBytes, [int]$n, [int]$k) { return (([int]$rows[$n * $rowBytes + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
    # rows: 2-bit codes, rowBytes a row; scales: FP16, 40 a row; record bytes for a tile: 40 groups of two vectors of 64 int16 (c and 2,047, then c >> 11, each output
    # twice), then C as 32 int32; padded to 10,496 (more than 40 groups: C right after them, padded to 256 bytes). least: Eo of each output. With pairs = 1 every coefficient has to fit int16 and the first vector holds it whole.
    # most[0] gets the largest coefficient.
    static [byte[]] Tables([byte[]]$rows, [int]$rowBytes, [byte[]]$scales, [int]$outputs, [int]$groups, [int[]]$least, [int]$pairs, [long[]]$most) {
        [int]$size = [Math]::Max(10496, (256 * $groups + 128 + 255) -band -256); [int]$seedAt = [Math]::Max(10240, 256 * $groups)
        [byte[]]$made = [byte[]]::new($size * ($outputs / 32)); [int[]]$pair = [int[]]::new(2); [int[]]$m = [int[]]::new($groups); [int[]]$e = [int[]]::new($groups)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            [int]$eo = 99
            for ([int]$g = 0; $g -lt $groups; $g++) { [JoinedPlain]::Split([BitConverter]::ToUInt16($scales, 2 * ($groups * $n + $g)), $pair); $m[$g] = $pair[0]; $e[$g] = $pair[1]; if ($pair[0] -ne 0 -and $pair[1] -lt $eo) { $eo = $pair[1] } }
            if ($eo -eq 99) { $eo = 25 }
            $least[$n] = $eo
            [long]$seed = 0; [int]$tile = $size * ($n -shr 5); [int]$o = $n % 32
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [long]$c = 0; if ($m[$g] -ne 0) { $c = [long]$m[$g] -shl ($e[$g] - $eo) }
                if ($c -ge 4194304) { throw 'A coefficient needs more than 22 bits.' }
                if ($pairs -eq 1 -and $c -ge 32768) { throw 'A coefficient does not fit int16.' }
                if ($c -gt $most[0]) { $most[0] = $c }
                [long]$low = $c; [long]$high = 0
                if ($pairs -eq 2) { $low = $c -band 2047; $high = $c -shr 11 }
                [int]$z = 0; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $z += [JoinedPlain]::Code($rows, $rowBytes, $n, $k) }
                $seed += 128 * $c * $z
                for ([int]$half = 0; $half -lt 2; $half++) {
                    [int]$at = $tile + 256 * $g + 4 * $o + 2 * $half
                    $made[$at] = [byte]($low -band 255); $made[$at + 1] = [byte](($low -shr 8) -band 255)
                    $made[$at + 128] = [byte]($high -band 255); $made[$at + 129] = [byte](($high -shr 8) -band 255)
                }
            }
            [byte[]]$word = [BitConverter]::GetBytes([int]((($seed + 2147483648L) -band 4294967295L) - 2147483648L))
            [Array]::Copy($word, 0, $made, $tile + $seedAt + 4 * $o, 4)
        }
        return $made
    }
    # raw: PTQ1_0 rows (28 bytes a 128 inputs). Adds N for these outputs into made (64 rows of 32 int32 a tile), checks each block's scale against the safetensors one,
    # and gives the double-precision float answer beside it.
    static [void] Expected([byte[]]$raw, [byte[]]$scales, [int]$outputs, [int]$groups, [byte[]]$acts, [float[]]$x, [double[]]$steps, [int[]]$least, [int[]]$made, [double[]]$error, [double[]]$floats) {
        [int]$width = 128 * $groups; [int[]]$pair = [int[]]::new(2); [int[]]$t = [int[]]::new($width)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            for ([int]$k = 0; $k -lt $width; $k++) {
                [int]$r = 28 * ($groups * $n + ($k -shr 7)); [int]$i = $k -band 127; [int]$lane = 0; [int]$digit = 0
                if ($i -lt 80) { $lane = $i % 16; $digit = $i -shr 4 }
                elseif ($i -lt 120) { $lane = 16 + (($i - 80) % 8); $digit = ($i - 80) -shr 3 }
                else { $lane = 24 + (($i - 120) % 2); $digit = ($i - 120) -shr 1 }
                [int]$power = 1; for ([int]$j = 0; $j -lt $digit; $j++) { $power *= 3 }
                $t[$k] = ((((([int]$raw[$r + $lane]) * $power) -band 255) * 3) -shr 8) - 1
            }
            for ([int]$g = 0; $g -lt $groups; $g++) { if ([BitConverter]::ToUInt16($raw, 28 * ($groups * $n + $g) + 26) -ne [BitConverter]::ToUInt16($scales, 2 * ($groups * $n + $g))) { throw 'The two files have different scales.' } }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [long]$sum = 0; [double]$float = 0.0
                for ([int]$g = 0; $g -lt $groups; $g++) {
                    [JoinedPlain]::Split([BitConverter]::ToUInt16($scales, 2 * ($groups * $n + $g)), $pair)
                    [long]$p = 0; [double]$f = 0.0
                    for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $p += $t[$k] * ([int]$acts[2048 * ($k -shr 5) + 32 * $row + ($k -band 31)] - 128); $f += $t[$k] * [double]$x[$row * $width + $k] }
                    if ($pair[0] -ne 0) { $sum += ([long]$pair[0] -shl ($pair[1] - $least[$n])) * $p; $float += $f * $pair[0] * [Math]::Pow(2.0, $pair[1] - 25) }
                }
                if ($sum -gt 2147483647L -or $sum -lt -2147483648L) { throw 'A fold does not fit in 32 bits.' }
                $made[2048 * ($n -shr 5) + 32 * $row + ($n % 32)] = [int]$sum
                [double]$got = $steps[$row] * [Math]::Pow(2.0, $least[$n] - 25) * $sum
                $floats[64 * $n + $row] = $float
                $error[0] += ($got - $float) * ($got - $float); $error[1] += $float * $float
                if ([Math]::Abs($got - $float) -gt $error[2]) { $error[2] = [Math]::Abs($got - $float) }
            }
        }
    }
    # PTQ1_0 blocks as 2-bit codes, 32 bytes a block, 0, 1, 2 for -1, 0, 1
    static [byte[]] Two([byte[]]$raw) {
        [int]$blocks = $raw.Length / 28; [byte[]]$made = [byte[]]::new(32 * $blocks)
        for ([int]$b = 0; $b -lt $blocks; $b++) {
            for ([int]$j = 0; $j -lt 26; $j++) {
                [int]$first = $j; [int]$apart = 16; [int]$count = 5
                if ($j -ge 24) { $first = 96 + $j; $apart = 2; $count = 4 } elseif ($j -ge 16) { $first = 64 + $j; $apart = 8 }
                [int]$v = [int]$raw[28 * $b + $j]
                for ([int]$n = 0; $n -lt $count; $n++) { $v = 3 * $v; [int]$k = $first + $apart * $n; [int]$at = 32 * $b + ($k -shr 2); $made[$at] = [byte]([int]$made[$at] -bor (($v -shr 8) -shl (2 * ($k -band 3)))); $v = $v -band 255 }
            }
        }
        return $made
    }
    static [byte[]] Steps([byte[]]$raw) {
        [int]$blocks = $raw.Length / 28; [byte[]]$made = [byte[]]::new(2 * $blocks)
        for ([int]$b = 0; $b -lt $blocks; $b++) { $made[2 * $b] = $raw[28 * $b + 26]; $made[2 * $b + 1] = $raw[28 * $b + 27] }
        return $made
    }
    # Tables' record of a tile for PSC's FoldPlanes: 64 bytes a group, group g's step of output o at 128 (g / 2) + 4 o + 2 (g % 2), then minus C. An output's steps and C
    # move left by $move places; $turn -1 changes the sign of an output, whose weights then have to change theirs.
    static [byte[]] Tight([byte[]]$wide, [int]$tile, [int]$groups, [int]$outputs, [int[]]$move, [int[]]$turn) {
        [int]$size = 64 * $groups + 128; [byte[]]$made = [byte[]]::new($size * ($outputs / 32))
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            [int]$from = $tile * ($n -shr 5); [int]$to = $size * ($n -shr 5); [int]$o = $n % 32
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [int]$c = [int][BitConverter]::ToInt16($wide, $from + 256 * $g + 4 * $o) -shl $move[$n]; if ($c -gt 32767) { throw 'A step does not fit int16 with one power for the matrix.' }
                [int]$at = $to + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$at] = [byte]($c -band 255); $made[$at + 1] = [byte](($c -shr 8) -band 255)
            }
            [long]$seed = -[long][BitConverter]::ToInt32($wide, $from + 10240 + 4 * $o) * $turn[$n] * (1L -shl $move[$n])
            [byte[]]$word = [BitConverter]::GetBytes([int]((($seed + 2147483648L) -band 4294967295L) - 2147483648L)); [Array]::Copy($word, 0, $made, $to + 64 * $groups + 4 * $o, 4)
        }
        return $made
    }
    # the codes with the sign of some outputs changed: 0 and 2 change places
    static [byte[]] Turned([byte[]]$rows, [int]$rowBytes, [int[]]$turn) {
        [byte[]]$made = [byte[]]$rows.Clone()
        for ([int]$k = 0; $k -lt $rows.Length; $k++) { if ($turn[[int][Math]::Floor([double]$k / $rowBytes)] -lt 0) { $made[$k] = [byte](0xAA - [int]$rows[$k]) } }
        return $made
    }
    # Expected's tiles as rows of all outputs in one piece, moved and turned
    static [byte[]] Rows([int[]]$sums, [int]$outputs, [int[]]$move, [int[]]$turn) {
        [byte[]]$made = [byte[]]::new(4 * $sums.Length)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$n = 0; $n -lt $outputs; $n++) {
                [long]$v = [long]$sums[2048 * ($n -shr 5) + 32 * $r + ($n % 32)] * $turn[$n] * (1L -shl $move[$n]); if ($v -gt 2147483647L -or $v -lt -2147483648L) { throw 'A fold does not fit in 32 bits.' }
                [byte[]]$word = [BitConverter]::GetBytes([int]$v); [Array]::Copy($word, 0, $made, 4 * ($outputs * $r + $n), 4)
            }
        }
        return $made
    }
    # What the matrix unit leaves for a tile of 32 outputs: each sum of t (q + 128) over 128 inputs, 16 bits, low bytes and high bytes apart. A stand-in for tests.
    # of: where the 256 bytes of 32 inputs have the weight of input i and output o, at 32 i + o, counted in weights
    static [void] Planes([byte[]]$weights, [int]$from, [int[]]$of, [byte[]]$acts, [int]$first, [int]$groups, [byte[]]$made, [int]$to) {
        [int[]]$t = [int[]]::new(128)
        for ([int]$g = 0; $g -lt $groups; $g++) {
            for ([int]$o = 0; $o -lt 32; $o++) {
                for ([int]$k = 0; $k -lt 128; $k++) { [int]$q = $of[32 * ($k -band 31) + $o]; $t[$k] = ((([int]$weights[$from + 1024 * $g + 256 * ($k -shr 5) + ($q -shr 2)] -shr (2 * ($q -band 3))) -band 3) -shl 30) -shr 30 }
                for ([int]$r = 0; $r -lt 64; $r++) {
                    [int]$sum = 0; for ([int]$k = 0; $k -lt 128; $k++) { $sum += $t[$k] * [int]$acts[$first + 2048 * (4 * $g + ($k -shr 5)) + 32 * $r + ($k -band 31)] }
                    [int]$at = $to + 4096 * $g + 128 * ($r -shr 2) + 4 * $o + ($r -band 3); $made[$at] = [byte]($sum -band 255); $made[$at + 2048] = [byte](($sum -shr 8) -band 255)
                }
            }
        }
    }
    # The fold of such planes with FoldPlanes' table: N, 64 rows of 32
    static [void] Fold([byte[]]$planes, [byte[]]$tables, [int]$from, [int]$groups, [int[]]$made, [int]$to) {
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$o = 0; $o -lt 32; $o++) {
                [long]$sum = [BitConverter]::ToInt32($tables, $from + 64 * $groups + 4 * $o)
                for ([int]$g = 0; $g -lt $groups; $g++) {
                    [int]$at = 4096 * $g + 128 * ($r -shr 2) + 4 * $o + ($r -band 3); [int]$p = (([int]$planes[$at] -bor ([int]$planes[$at + 2048] -shl 8)) -shl 16) -shr 16
                    $sum += [long]$p * [BitConverter]::ToInt16($tables, $from + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1))
                }
                $made[$to + 32 * $r + $o] = [int]$sum
            }
        }
    }
}
# The PC's answer for the whole block in double precision, with the exact SiLU and nothing quantized: gate and up as above (64 rows an output, one after the other),
# SiLU(gate) up, times the signs, each row's 1,024 through a Walsh-Hadamard transform over 32, and down (weights s t, from the PTQ1_0 rows of its first 1,024 inputs).
class JoinedBlockPlain {
    static [double[]] Turned([double[]]$gate, [double[]]$up, [float[]]$signs) {
        [double[]]$made = [double[]]::new(64 * 1024); [double[]]$one = [double[]]::new(1024)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$i = 0; $i -lt 1024; $i++) { [double]$g = $gate[64 * $i + $r]; $one[$i] = ($g / (1.0 + [Math]::Exp(-$g))) * $up[64 * $i + $r] * $signs[$i] }
            for ([int]$half = 1; $half -lt 1024; $half += $half) {
                for ([int]$from = 0; $from -lt 1024; $from += 2 * $half) {
                    for ([int]$i = $from; $i -lt $from + $half; $i++) { [double]$a = $one[$i]; [double]$b = $one[$i + $half]; $one[$i] = $a + $b; $one[$i + $half] = $a - $b }
                }
            }
            for ([int]$i = 0; $i -lt 1024; $i++) { $made[1024 * $r + $i] = $one[$i] / 32.0 }
        }
        return $made
    }
    static [void] Down([byte[]]$raw, [int]$outputs, [double[]]$x, [double[]]$made) {
        [int[]]$t = [int[]]::new(1024); [int[]]$pair = [int[]]::new(2); [double[]]$s = [double[]]::new(8)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            for ([int]$k = 0; $k -lt 1024; $k++) {
                [int]$r = 28 * (8 * $n + ($k -shr 7)); [int]$i = $k -band 127; [int]$lane = 0; [int]$digit = 0
                if ($i -lt 80) { $lane = $i % 16; $digit = $i -shr 4 }
                elseif ($i -lt 120) { $lane = 16 + (($i - 80) % 8); $digit = ($i - 80) -shr 3 }
                else { $lane = 24 + (($i - 120) % 2); $digit = ($i - 120) -shr 1 }
                [int]$power = 1; for ([int]$j = 0; $j -lt $digit; $j++) { $power *= 3 }
                $t[$k] = ((((([int]$raw[$r + $lane]) * $power) -band 255) * 3) -shr 8) - 1
            }
            for ([int]$g = 0; $g -lt 8; $g++) { [JoinedPlain]::Split([BitConverter]::ToUInt16($raw, 28 * (8 * $n + $g) + 26), $pair); $s[$g] = $pair[0] * [Math]::Pow(2.0, $pair[1] - 25) }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [double]$sum = 0.0
                for ([int]$g = 0; $g -lt 8; $g++) {
                    [double]$f = 0.0
                    for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $f += $t[$k] * $x[1024 * $row + $k] }
                    $sum += $s[$g] * $f
                }
                $made[5120 * $row + $n] = $sum
            }
        }
    }
    # got: the chip's N, a tile of 32 outputs after the other, 64 rows of 32; steps: each row's; least: Eo of each output.
    # error: squares of the differences, squares of the reference, the largest difference over its row's largest reference value
    static [void] Compare([int[]]$got, [float[]]$steps, [int[]]$least, [double[]]$want, [double[]]$error) {
        for ([int]$row = 0; $row -lt 64; $row++) {
            [double]$peak = 0.0; for ([int]$n = 0; $n -lt 5120; $n++) { if ([Math]::Abs($want[5120 * $row + $n]) -gt $peak) { $peak = [Math]::Abs($want[5120 * $row + $n]) } }
            for ([int]$n = 0; $n -lt 5120; $n++) {
                [double]$v = [double]$steps[$row] * [Math]::Pow(2.0, $least[$n] - 25) * $got[2048 * ($n -shr 5) + 32 * $row + ($n % 32)]
                [double]$off = $v - $want[5120 * $row + $n]
                $error[0] += $off * $off; $error[1] += $want[5120 * $row + $n] * $want[5120 * $row + $n]
                if ($peak -gt 0.0 -and [Math]::Abs($off) / $peak -gt $error[2]) { $error[2] = [Math]::Abs($off) / $peak }
            }
        }
    }
}
