# What stands between the stages of the recurrent half of layer 0, in the chip's whole-number arithmetic, compiled by PSC after Recall.Arithmetic.ps1,
# Chain.Arithmetic.ps1 and MlpHalf.Arithmetic.ps1. The stages themselves are the models the chip was held against (Row, Ssm, Conv, Recall, Turn, and
# MlpHalfPlain.Matrix for the exact N of a matrix). The chip has to give these words to the bit.
# A matrix's N to fixed point: the row's factor s = (f P / 127) 2^(E - 152 + power) as the MLP inner stage makes it (MlpHalfPlain.Factor: a 15-bit mantissa m, p
# places down, v places N goes up first when p would be below 1), N m's upper half, then down by p less the column's E above the matrix's least, with rounding
# (or up by what is left over). The column's shift comes after the multiply, where the MLP's comes before: these matrices' columns are too far apart to shift first.
class RecurrentPlain {
    # N (64 rows by columns) to made; f, top, peak: one a row. most[0]: the largest |N| shifted by v, most[1] the largest |result|; both have to stay in int32.
    static [void] Fixed([int[]]$n, [int[]]$least, [int]$base, [float[]]$f, [int[]]$top, [int[]]$peak, [int]$power, [int[]]$made, [long[]]$most) {
        [int]$width = $n.Length / 64; [int[]]$a = [int[]]::new(3)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [MlpHalfPlain]::Factor($f[$r], $top[$r], $peak[$r], $power, $a)
            for ([int]$i = 0; $i -lt $width; $i++) {
                [int]$at = $width * $r + $i; [long]$x = [long]$n[$at] -shl $a[2]
                if ([Math]::Abs($x) -gt 2147483647L) { throw 'N leaves int32 before the multiply.' }
                if ([Math]::Abs($x) -gt $most[0]) { $most[0] = [Math]::Abs($x) }
                [long]$t = ($x * $a[0] + 16384) -shr 15
                [int]$down = $a[1] - ($least[$i] - $base)
                [long]$y = 0
                if ($down -gt 31) { $y = 0 } elseif ($down -gt 0) { $y = ($t + (1L -shl ($down - 1))) -shr $down } else { if ($t -ne 0 -and $down -lt -31) { throw 'A converted number leaves int32.' }; $y = $t -shl (0 - $down) }
                if ([Math]::Abs($y) -gt 2147483647L) { throw 'A converted number leaves int32.' }
                if ([Math]::Abs($y) -gt $most[1]) { $most[1] = [Math]::Abs($y) }
                $made[$at] = [int]$y
            }
        }
    }
    # FoldPlanes' tables for a projection's columns $from to $to - 1, as MlpHalfPlain.Tables lays a tile of 32 outputs out (2,688 bytes: 40 groups of 64 bytes of
    # steps, then the 32 seeds); the tiles stand one after another from tile $first of the fold tables at $at
    static [void] Tables([byte[]]$two, [byte[]]$scales, [byte[]]$made, [int]$at, [int]$first, [int]$from, [int]$to) {
        [long[]]$c = [long[]]::new(40)
        for ([int]$n = $from; $n -lt $to; $n++) {
            $null = [MlpHalfPlain]::Column($scales, 40, $n, $c)
            [int]$tile = $at + 2688 * ($first + ($n -shr 5)); [int]$o = $n -band 31; [long]$seed = 0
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
    # N of row $row again, from a column's table entry and the 2-bit weights on the row's codes: how many of the columns differ from the model's N
    static [int] Differ([byte[]]$two, [byte[]]$made, [int]$at, [int]$first, [byte[]]$codes, [int[]]$n, [int]$outputs, [int]$row) {
        [int]$wrong = 0
        for ([int]$o = 0; $o -lt $outputs; $o++) {
            [int]$tile = $at + 2688 * ($first + ($o -shr 5)); [int]$lane = $o -band 31
            [long]$sum = [BitConverter]::ToInt32($made, $tile + 2560 + 4 * $lane)
            for ([int]$g = 0; $g -lt 40; $g++) {
                [long]$p = 0
                for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $p += ((([int]$two[1280 * $o + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1) * [int]$codes[5120 * $row + $k] }
                $sum += [long][BitConverter]::ToInt16($made, $tile + 128 * ($g -shr 1) + 4 * $lane + 2 * ($g -band 1)) * $p
            }
            if ($sum -ne $n[$outputs * $row + $o]) { $wrong++ }
        }
        return $wrong
    }
    # out_proj's tables: a tile of 32 outputs on 48 groups as two half tiles of 24, each 1,664 bytes (24 groups of 64 bytes of steps, then its own 32 seeds, -128 sum
    # c z over its groups), half tile 2 t + h. The column's E is the least over all 48 groups, so the halves' N add to the whole one's.
    static [void] HalfTables([byte[]]$two, [byte[]]$scales, [byte[]]$made, [int]$at, [int]$from, [int]$to) {
        [long[]]$c = [long[]]::new(48)
        for ([int]$n = $from; $n -lt $to; $n++) {
            $null = [MlpHalfPlain]::Column($scales, 48, $n, $c); [int]$o = $n -band 31
            for ([int]$h = 0; $h -lt 2; $h++) {
                [int]$tile = $at + 1664 * (2 * ($n -shr 5) + $h); [long]$seed = 0
                for ([int]$g = 0; $g -lt 24; $g++) {
                    [long]$v = $c[24 * $h + $g]; if ($v -ge 32768) { throw 'A coefficient does not fit int16.' }
                    [long]$z = 0; [int]$first = 128 * (24 * $h + $g); for ([int]$k = $first; $k -lt $first + 128; $k++) { $z += (([int]$two[1536 * $n + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
                    $seed -= 128 * $v * $z
                    [int]$p = $tile + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$p] = [byte]($v -band 255); $made[$p + 1] = [byte](($v -shr 8) -band 255)
                }
                if ($seed -gt 2147483647L -or $seed -lt -2147483648L) { throw 'A seed does not fit in 32 bits.' }
                for ([int]$b = 0; $b -lt 4; $b++) { $made[$tile + 1536 + 4 * $o + $b] = [byte](($seed -shr (8 * $b)) -band 255) }
            }
        }
    }
    # N of row $row again from the two half tiles' entries, each half in 32 bits that wrap and then added the same way: how many columns differ from the model's N
    static [int] HalfDiffer([byte[]]$two, [byte[]]$made, [int]$at, [byte[]]$codes, [int[]]$n, [int]$row) {
        [int]$wrong = 0
        for ([int]$o = 0; $o -lt 5120; $o++) {
            [int]$lane = $o -band 31; [long]$sum = 0
            for ([int]$h = 0; $h -lt 2; $h++) {
                [int]$tile = $at + 1664 * (2 * ($o -shr 5) + $h); $sum += [BitConverter]::ToInt32($made, $tile + 1536 + 4 * $lane)
                for ([int]$g = 0; $g -lt 24; $g++) {
                    [long]$p = 0; [int]$first = 128 * (24 * $h + $g)
                    for ([int]$k = 0; $k -lt 128; $k++) { $p += ((([int]$two[1536 * $o + (($first + $k) -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1) * [int]$codes[6144 * $row + $first + $k] }
                    $sum += [long][BitConverter]::ToInt16($made, $tile + 128 * ($g -shr 1) + 4 * $lane + 2 * ($g -band 1)) * $p
                }
            }
            [long]$w = $sum -band 4294967295L; if ($w -ge 2147483648L) { $w -= 4294967296L }
            if ($w -ne $n[5120 * $row + $o]) { $wrong++ }
        }
        return $wrong
    }
    # x times 2^places: up exactly (it has to stay in int32), or down with rounding, halves upward
    static [int[]] Shifted([int[]]$x, [int]$places) {
        [int[]]$made = [int[]]::new($x.Length)
        for ([int]$i = 0; $i -lt $x.Length; $i++) {
            if ($places -ge 0) { [long]$v = [long]$x[$i] -shl $places; if ($v -gt 2147483647L -or $v -lt -2147483648L) { throw 'A shifted number leaves int32.' }; $made[$i] = [int]$v }
            else { $made[$i] = [MlpHalfPlain]::Down($x[$i], -$places) }
        }
        return $made
    }
    # the residual add in 2^-20, as the join's kernel adds: 32 bits, wrapping
    static [int[]] Added([int[]]$x, [int[]]$back) {
        [int[]]$made = [int[]]::new($x.Length)
        for ([int]$i = 0; $i -lt $x.Length; $i++) { $made[$i] = [int](((([long]$x[$i] + $back[$i]) + 2147483648L) -band 4294967295L) - 2147483648L) }
        return $made
    }
}
