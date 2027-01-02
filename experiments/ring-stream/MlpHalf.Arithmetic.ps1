# The PC model of the MLP half of a layer in the chip's whole-number arithmetic, compiled by PSC after Recall.Arithmetic.ps1 and Chain.Arithmetic.ps1. The chip has to give
# these words to the bit. A matrix's N is exact: N = sum over groups of 128 inputs of (M << (E - Eo)) p, Eo the least E of the column, p = sum of t q.
# Times(a, h) = (a h + 2^14) >> 15, what the vector unit's multiply by the upper half of a word gives. Down(x, n) = (x + 2^(n - 1)) >> n, n at least 1.
# A row's step, with f its 1 / RMS and E, P from the norm's row step, in single precision, each operation rounded: s = ((f P) / 127 as f P times float(1 / 127)) 2^(E - 152).
# gate: g (2^-23) = Down(Times(N 2^(Eo - base + v), m), p), m 2^(-k) = s 2^(base - 2), p = max(1, k - 15), v = max(0, 1 - (k - 15)). up: u (2^-26) the same with s 2^(base + 1). base: the matrix's least Eo.
# h (2^-18) = u SiLU(g) / 2^31 as the recurrence's kernel does it, times down's sign, then the transform of each 1,024 in int32. Its code: Down(Times(h, G), t) kept within
# 127 either way, G and t one pair for all rows. down: each slice's N shifted by $shift with rounding and added saturating; then
# x2 = x1 + Down(Times(sum, R), 27 - Eo - shift - t) in 2^-20, R = round(2^29 / G).
class MlpHalfPlain {
    static [int] Down([long]$x, [int]$places) { return [int](($x + (1L -shl ($places - 1))) -shr $places) }
    # Eo of each column, and its coefficients
    static [int] Column([byte[]]$scales, [int]$groups, [int]$n, [long[]]$c) {
        [int[]]$m = [int[]]::new($groups); [int[]]$e = [int[]]::new($groups); [int]$eo = 99
        for ([int]$g = 0; $g -lt $groups; $g++) {
            [int]$half = [int]$scales[2 * ($groups * $n + $g)] + 256 * [int]$scales[2 * ($groups * $n + $g) + 1]
            [int]$x = ($half -shr 10) -band 31; [int]$y = $half -band 1023
            if ($x -eq 31 -or ($half -band 0x8000) -ne 0) { throw 'A scale is negative or not a number.' }
            if ($x -ne 0) { $y += 1024 } else { $x = 1 }
            if ($y -ne 0) { while (($y -band 1) -eq 0) { $y = $y -shr 1; $x++ }; if ($x -lt $eo) { $eo = $x } }
            $m[$g] = $y; $e[$g] = $x
        }
        if ($eo -eq 99) { $eo = 25 }
        for ([int]$g = 0; $g -lt $groups; $g++) { $c[$g] = 0; if ($m[$g] -ne 0) { $c[$g] = [long]$m[$g] -shl ($e[$g] - $eo) } }
        return $eo
    }
    # Columns $from to $to - 1 of a matrix on 64 rows of codes (each byte the code plus 128). two: 2-bit codes, 32 bytes a group. made: N, 64 rows of all columns.
    static [void] Matrix([byte[]]$two, [byte[]]$scales, [int]$outputs, [int]$groups, [byte[]]$codes, [int[]]$made, [int[]]$least, [int]$from, [int]$to) {
        [long[]]$c = [long[]]::new($groups); [int]$width = 128 * $groups; [int[]]$t = [int[]]::new($width); [int[]]$q = [int[]]::new(64 * $width)
        for ([int]$i = 0; $i -lt $q.Length; $i++) { $q[$i] = [int]$codes[$i] - 128 }
        for ([int]$n = $from; $n -lt $to; $n++) {
            $least[$n] = [MlpHalfPlain]::Column($scales, $groups, $n, $c)
            for ([int]$k = 0; $k -lt $width; $k++) { $t[$k] = (([int]$two[32 * $groups * $n + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [long]$sum = 0
                for ([int]$g = 0; $g -lt $groups; $g++) {
                    if ($c[$g] -eq 0) { continue }
                    [long]$p = 0; [int]$first = $width * $row; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $p += $t[$k] * $q[$first + $k] }
                    $sum += $c[$g] * $p
                }
                if ($sum -gt 2147483647L -or $sum -lt -2147483648L) { throw 'A fold does not fit in 32 bits.' }
                $made[$outputs * $row + $n] = [int]$sum
            }
        }
    }
    # each row's s, and for a matrix with this base, times 2^$power: made 0 m, 1 the places k - 15 but at least 1, 2 the places N goes up first to make up for that
    static [void] Factor([float]$f, [int]$top, [int]$peak, [int]$power, [int[]]$made) {
        [float]$s = [float]($f * [float]$peak); $s = [float]($s * [float](1.0 / 127.0))
        [int]$b = [BitConverter]::SingleToInt32Bits($s) + (($top - 152 + $power) -shl 23)
        $made[0] = (($b -band 0x007FFFFF) -bor 0x00800000) -shr 9; $made[1] = 141 - (($b -shr 23) -band 255) - 15
        $made[2] = [Math]::Max(0, 1 - $made[1]); $made[1] = [Math]::Max(1, $made[1])
    }
    # gate's and up's N to h before the transform; most: the largest |N| after the column's shift, over int32
    static [void] Gates([int[]]$gate, [int[]]$up, [int[]]$leastGate, [int[]]$leastUp, [int]$baseGate, [int]$baseUp, [float[]]$f, [int[]]$found, [int[]]$signs, [byte[]]$silu, [int[]]$made, [long[]]$most) {
        [int[]]$a = [int[]]::new(3); [int[]]$b = [int[]]::new(3)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [MlpHalfPlain]::Factor($f[$r], $found[2 * $r], $found[2 * $r + 1], $baseGate - 2, $a); [MlpHalfPlain]::Factor($f[$r], $found[2 * $r], $found[2 * $r + 1], $baseUp + 1, $b)
            for ([int]$i = 0; $i -lt 17408; $i++) {
                [int]$at = 17408 * $r + $i
                [long]$x = [long]$gate[$at] -shl ($leastGate[$i] - $baseGate + $a[2]); [long]$y = [long]$up[$at] -shl ($leastUp[$i] - $baseUp + $b[2])
                if ([Math]::Abs($x) -gt 2147483647L -or [Math]::Abs($y) -gt 2147483647L) { throw "N leaves int32 when it is brought to the matrix''s base." }
                if ([Math]::Abs($x) -gt $most[0]) { $most[0] = [Math]::Abs($x) }; if ([Math]::Abs($y) -gt $most[1]) { $most[1] = [Math]::Abs($y) }
                [int]$g = [MlpHalfPlain]::Down((($x * $a[0] + 16384) -shr 15), $a[1]); [int]$u = [MlpHalfPlain]::Down((($y * $b[0] + 16384) -shr 15), $b[1])
                [int]$h = [RecallPlain]::Gated($u, [RecallPlain]::Silu($g, $silu, $i % 1024))
                $made[$at] = ($h -bxor $signs[$i]) - $signs[$i]
            }
        }
    }
    # the transform of each 1,024 in place; most[0]: the largest |value| at the end. A sum that leaves int32 stops it.
    static [void] Transform([int[]]$v, [long[]]$most) {
        for ([int]$block = 0; $block -lt $v.Length; $block += 1024) {
            for ([int]$half = 1; $half -lt 1024; $half *= 2) {
                for ([int]$i = $block; $i -lt $block + 1024; $i += 2 * $half) {
                    for ([int]$k = $i; $k -lt $i + $half; $k++) {
                        [long]$a = $v[$k]; [long]$b = $v[$k + $half]; [long]$x = $a + $b; [long]$y = $a - $b
                        if ([Math]::Abs($x) -gt 2147483647L -or [Math]::Abs($y) -gt 2147483647L) { throw 'The transform leaves int32.' }
                        $v[$k] = [int]$x; $v[$k + $half] = [int]$y
                    }
                }
            }
        }
        for ([int]$i = 0; $i -lt $v.Length; $i++) { if ([Math]::Abs([long]$v[$i]) -gt $most[0]) { $most[0] = [Math]::Abs([long]$v[$i]) } }
    }
    # made: each byte the code plus 128; cut[0]: codes kept within 127
    static [void] Codes([int[]]$v, [int]$gain, [int]$places, [byte[]]$made, [long[]]$cut) {
        for ([int]$i = 0; $i -lt $v.Length; $i++) {
            [int]$q = [MlpHalfPlain]::Down(((([long]$v[$i] * $gain) + 16384) -shr 15), $places)
            if ($q -gt 127) { $q = 127; $cut[0]++ } elseif ($q -lt -127) { $q = -127; $cut[0]++ }
            $made[$i] = [byte]($q + 128)
        }
    }
    # the codes that Codes cuts, by column modulo 32: what the chip's 32 lanes count
    static [void] Lanes([int[]]$v, [int]$gain, [int]$places, [int[]]$made) {
        for ([int]$i = 0; $i -lt $v.Length; $i++) { [int]$q = [MlpHalfPlain]::Down(((([long]$v[$i] * $gain) + 16384) -shr 15), $places); if ($q -gt 127 -or $q -lt -127) { $made[$i % 32]++ } }
    }
    # PSC's FoldPlanes tables for gate's or up's columns $from to $to - 1: a tile of 32 outputs is 2,688 bytes, 40 groups of 64 (the step of output o at
    # 128 (g / 2) + 4 o + 2 (g % 2)) and the 32 seeds, -128 sum c z. Piece k has gate's tiles and then up's ($side 0 or 1), 64 in all.
    static [void] Tables([byte[]]$two, [byte[]]$scales, [int]$side, [byte[]]$made, [int]$at, [int]$from, [int]$to) {
        [long[]]$c = [long[]]::new(40)
        for ([int]$n = $from; $n -lt $to; $n++) {
            $null = [MlpHalfPlain]::Column($scales, 40, $n, $c)
            [int]$tile = $at + 2688 * (64 * ($n -shr 10) + 32 * $side + (($n -shr 5) -band 31)); [int]$o = $n -band 31; [long]$seed = 0
            for ([int]$g = 0; $g -lt 40; $g++) {
                if ($c[$g] -ge 32768) { throw 'A coefficient does not fit int16.' }
                [long]$z = 0; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $z += (([int]$two[1280 * $n + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
                $seed -= 128 * $c[$g] * $z
                [int]$p = $tile + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$p] = [byte]($c[$g] -band 255); $made[$p + 1] = [byte](($c[$g] -shr 8) -band 255)
            }
            if ($seed -gt 2147483647L -or $seed -lt -2147483648L) { throw 'A seed does not fit in 32 bits.' }
            for ([int]$b = 0; $b -lt 4; $b++) { $made[$tile + 2560 + 4 * $o + $b] = [byte](($seed -shr (8 * $b)) -band 255) }
        }
    }
    # the same for down's columns: 17 slices of 160 tiles of 640 bytes (8 groups and the seeds); least[n]: the column's Eo
    static [void] DownTables([byte[]]$two, [byte[]]$scales, [byte[]]$made, [int]$at, [int[]]$least, [int]$from, [int]$to) {
        [long[]]$c = [long[]]::new(136)
        for ([int]$n = $from; $n -lt $to; $n++) {
            $least[$n] = [MlpHalfPlain]::Column($scales, 136, $n, $c); [int]$o = $n -band 31
            for ([int]$s = 0; $s -lt 17; $s++) {
                [int]$tile = $at + 640 * (160 * $s + ($n -shr 5)); [long]$seed = 0
                for ([int]$g = 0; $g -lt 8; $g++) {
                    [long]$v = $c[8 * $s + $g]; if ($v -ge 32768) { throw 'A coefficient does not fit int16.' }
                    [long]$z = 0; [int]$first = 128 * (8 * $s + $g); for ([int]$k = $first; $k -lt $first + 128; $k++) { $z += (([int]$two[4352 * $n + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
                    $seed -= 128 * $v * $z
                    [int]$p = $tile + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$p] = [byte]($v -band 255); $made[$p + 1] = [byte](($v -shr 8) -band 255)
                }
                if ($seed -gt 2147483647L -or $seed -lt -2147483648L) { throw 'A seed does not fit in 32 bits.' }
                for ([int]$b = 0; $b -lt 4; $b++) { $made[$tile + 512 + 4 * $o + $b] = [byte](($seed -shr (8 * $b)) -band 255) }
            }
        }
    }

    # down's columns $from to $to - 1 in 17 slices of 8 groups, and the residual add. counts[n]: saturated additions of column n; most[n]: its largest |sum| after the adds
    static [void] Down2([byte[]]$two, [byte[]]$scales, [byte[]]$codes, [int]$shift, [int]$gain, [int]$places, [int[]]$x1, [int[]]$x2, [int[]]$counts, [long[]]$most, [int]$from, [int]$to) {
        [long[]]$c = [long[]]::new(136); [int[]]$t = [int[]]::new(17408); [int[]]$q = [int[]]::new(17408 * 64)
        for ([int]$i = 0; $i -lt $q.Length; $i++) { $q[$i] = [int]$codes[$i] - 128 }
        [long]$back = [Math]::Min(32767, [long][Math]::Floor(536870912.0 / $gain + 0.5))
        for ([int]$n = $from; $n -lt $to; $n++) {
            [int]$eo = [MlpHalfPlain]::Column($scales, 136, $n, $c); [int]$right = 27 - $eo - $shift - $places
            if ($right -lt 1 -or $right -gt 31) { throw 'A column of down_proj has no places.' }
            for ([int]$k = 0; $k -lt 17408; $k++) { $t[$k] = (([int]$two[4352 * $n + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [long]$total = 0
                for ([int]$s = 0; $s -lt 17; $s++) {
                    [long]$sum = 0
                    for ([int]$g = 8 * $s; $g -lt 8 * $s + 8; $g++) {
                        if ($c[$g] -eq 0) { continue }
                        [long]$p = 0; [int]$first = 17408 * $row; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $p += $t[$k] * $q[$first + $k] }
                        $sum += $c[$g] * $p
                    }
                    if ($sum -gt 2147483647L -or $sum -lt -2147483648L) { throw 'A slice sum leaves int32.' }
                    $total += ($sum + (1L -shl ($shift - 1))) -shr $shift
                    if ($total -gt 2147483647L) { $total = 2147483647L; $counts[$n]++ } elseif ($total -lt -2147483648L) { $total = -2147483648L; $counts[$n]++ }
                }
                if ([Math]::Abs($total) -gt $most[$n]) { $most[$n] = [Math]::Abs($total) }
                [long]$d = [MlpHalfPlain]::Down((($total * $back + 16384) -shr 15), $right)
                [long]$v = [long]$x1[5120 * $row + $n] + $d
                $x2[5120 * $row + $n] = [int]((($v + 2147483648L) -band 4294967295L) - 2147483648L)
            }
        }
    }
}
