# The PC model of New-RecallLibrary.ps1's kernel, the same steps on one value at a time: whole numbers for the tables and vectors, single precision for the few
# numbers a row and a table have, every float operation rounded on its own. The chip has to give these words to the bit.
# The format is fixed point (HVX float add and multiply give zero on this phone, and PSC has no qf32): state and v in 2^-24, k in 2^-30 (32 bits: a small key channel's row of a table is only as good as its k), q in 2^-17, what is read in
# 2^-26 (before and after the norm), side in 2^-23, e in 2^-18.
class RecallPlain {
    static [int] Bits([float]$v) { return [BitConverter]::SingleToInt32Bits($v) }
    static [float] Float([int]$b) { return [BitConverter]::Int32BitsToSingle($b) }
    static [float] Mul([float]$a, [float]$b) { return [float]($a * $b) }
    static [float] Sub([float]$a, [float]$b) { return [float]($a - $b) }
    static [float] Add([float]$a, [float]$b) { return [float]($a - [float]([float]0.0 - $b)) }
    # 1 / x for x above 0: four Newton steps
    static [float] Inverse([float]$x) {
        [float]$y = [RecallPlain]::Float(0x7EF311C3 - [RecallPlain]::Bits($x))
        for ([int]$n = 0; $n -lt 4; $n++) { $y = [RecallPlain]::Mul($y, [RecallPlain]::Sub(2.0, [RecallPlain]::Mul($x, $y))) }
        return $y
    }
    # 1 / sqrt(x): three Newton steps
    static [float] InverseRoot([float]$x) {
        [float]$y = [RecallPlain]::Float(0x5F3759DF - ([RecallPlain]::Bits($x) -shr 1)); [float]$half = [RecallPlain]::Mul($x, 0.5)
        for ([int]$n = 0; $n -lt 3; $n++) { $y = [RecallPlain]::Mul($y, [RecallPlain]::Sub(1.5, [RecallPlain]::Mul([RecallPlain]::Mul($half, $y), $y))) }
        return $y
    }
    # 2^x: the whole part into the exponent, the rest by its series to the seventh power
    static [float] Power([float]$x, [float[]]$c) {
        [int]$n = [int][Math]::Truncate([double][RecallPlain]::Add($x, 1024.0)) - 1024
        [float]$r = [RecallPlain]::Sub($x, [float]$n); [float]$p = $c[7]
        for ([int]$k = 6; $k -ge 0; $k--) { $p = [RecallPlain]::Add([RecallPlain]::Mul($p, $r), $c[$k]) }
        $n = [Math]::Min([Math]::Max($n, -126), 126)
        return [RecallPlain]::Float([RecallPlain]::Bits($p) + ($n -shl 23))
    }
    # ln(y) for y of at least 1
    static [float] Log([float]$y) {
        [int]$b = [RecallPlain]::Bits($y); [int]$e = ($b -shr 23) - 127; [int]$m = ($b -band 0x007FFFFF) -bor 0x3F800000
        if ($m -gt 0x3FB504F3) { $m = $m - 0x00800000; $e = $e + 1 }
        [float]$f = [RecallPlain]::Float($m)
        [float]$z = [RecallPlain]::Mul([RecallPlain]::Sub($f, 1.0), [RecallPlain]::Inverse([RecallPlain]::Add($f, 1.0))); [float]$t = [RecallPlain]::Mul($z, $z)
        [float]$p = [float](1.0 / 9.0)
        $p = [RecallPlain]::Add([RecallPlain]::Mul($p, $t), [float](1.0 / 7.0)); $p = [RecallPlain]::Add([RecallPlain]::Mul($p, $t), [float](1.0 / 5.0))
        $p = [RecallPlain]::Add([RecallPlain]::Mul($p, $t), [float](1.0 / 3.0)); $p = [RecallPlain]::Add([RecallPlain]::Mul($p, $t), 1.0)
        return [RecallPlain]::Add([RecallPlain]::Mul([float]$e, [float]0.6931471805599453), [RecallPlain]::Mul([RecallPlain]::Add($z, $z), $p))
    }
    # what a table loses at this row, d = 1 - exp(-speed softplus(a)), as m 2^(-15 - s): made 0 m, 1 s
    static [void] Fade([float]$fade, [float]$shift, [float]$speed, [float[]]$c, [int[]]$made) {
        [float]$t = [RecallPlain]::Power([RecallPlain]::Mul([RecallPlain]::Add($fade, $shift), [float]1.4426950408889634), $c)
        [float]$soft = 0.0
        if ([RecallPlain]::Bits($t) -lt 0x3A800000) { $soft = [RecallPlain]::Mul($t, [RecallPlain]::Sub(1.0, [RecallPlain]::Mul($t, 0.5))) }
        else { $soft = [RecallPlain]::Log([RecallPlain]::Add(1.0, $t)) }
        [float]$x = [RecallPlain]::Mul($speed, $soft); [float]$d = 0.0
        if ([RecallPlain]::Bits($x) -lt 0x3C800000) { $d = [RecallPlain]::Mul($x, [RecallPlain]::Sub(1.0, [RecallPlain]::Mul($x, [RecallPlain]::Sub(0.5, [RecallPlain]::Mul($x, [float](1.0 / 6.0)))))) }
        else { $d = [RecallPlain]::Sub(1.0, [RecallPlain]::Power([RecallPlain]::Mul($x, [float]-1.4426950408889634), $c)) }
        [int]$b = [RecallPlain]::Bits($d); [int]$e = $b -shr 23
        $made[0] = (($b -band 0x007FFFFF) -bor 0x00800000) -shr 9; $made[1] = [Math]::Min(126 - $e, 31)
        if ($e -ge 127) { $made[0] = 32767; $made[1] = 0 }
        if ($e -eq 0) { $made[0] = 0 }
    }
    static [int] Gate([float]$rate, [float[]]$c) {
        [float]$t = [RecallPlain]::Power([RecallPlain]::Mul($rate, [float]-1.4426950408889634), $c)
        [float]$g = [RecallPlain]::Inverse([RecallPlain]::Add(1.0, $t))
        return [Math]::Min(32767, [int][Math]::Truncate([double][RecallPlain]::Add([RecallPlain]::Mul($g, 32768.0), 0.5)))
    }
    static [int] Times([int]$a, [int]$half) { return [int]((((([long]$a * $half) -shr 14) + 1) -shr 1)) }
    # the largest of 128, brought to 2^29 or more: w = v << p, and s, the sum of u h / 2^15 with u = w >> 3 and h the upper half of u, rounded. made: 0 p, 1 s
    static [void] Measure([int[]]$v, [int]$from, [int[]]$w, [int[]]$made) {
        [int]$most = 0; for ([int]$i = 0; $i -lt 128; $i++) { $most = [Math]::Max($most, [Math]::Abs($v[$from + $i])) }
        [int]$p = [Math]::Max(0, 156 - (([RecallPlain]::Bits([float]([Math]::Max($most, 1))) -shr 23) -band 255))
        [int]$s = 0
        for ([int]$i = 0; $i -lt 128; $i++) { $w[$i] = $v[$from + $i] -shl $p; [int]$u = $w[$i] -shr 3; $s += [RecallPlain]::Times($u, ($u + 32768) -shr 16) }
        $made[0] = $p; $made[1] = $s
    }
    # 2^k as a float
    static [float] Two([int]$k) { return [RecallPlain]::Float((127 + $k) -shl 23) }
    # a factor f = m 2^(e - 14): made 0 m, 1 e + 1, the places up
    static [void] Split([float]$f, [int[]]$made) { [int]$b = [RecallPlain]::Bits($f); $made[0] = (($b -band 0x007FFFFF) -bor 0x00800000) -shr 9; $made[1] = ($b -shr 23) - 126 }
    static [int] Half([int]$a, [int]$b) { return [Math]::Clamp(($a * $b + 16384) -shr 15, -32768, 32767) }
    # SiLU of a side number (2^-23), PSC's [GateKernels]::SiluTimes with its second factor at 2^30, as in Conv.Arithmetic.ps1: (g + |g| T) / 2
    static [int] Silu([int]$g, [byte[]]$tables, [int]$column) {
        [long]$size = [Math]::Abs([long]$g); [int]$unit = (127 - 23) -shl 23; [int]$p = (($unit -shr 23) -band 511) - 100
        [int]$factor = [Math]::Min(32767, (($unit -band 8388607) + 8388864) -shr 9) -shr [Math]::Max(0 - $p, 0); $p = [Math]::Max($p, 0)
        [int]$t = [int][Math]::Min(((($size * $factor) -shr 14) + 1) -shr 1, [long](1073741823 -shr $p))
        [int]$piece = ($t -shl $p) -shr 24; [int]$f = (($t -shl ($p + 7)) -shr 16) -band 32767
        [int]$at = $piece -lt 32 ? 4 * $piece : 4 * ($piece - 32) + 2
        [int]$a = [BitConverter]::ToInt16($tables, $at); [int]$b = [BitConverter]::ToInt16($tables, 128 + $at); [int]$d = [BitConverter]::ToInt16($tables, 256 + $at)
        [int]$rise = $b + [RecallPlain]::Half($f, $d); $rise = (($rise + 32768) -band 65535) - 32768
        [int]$reach = [Math]::Clamp($a + [RecallPlain]::Half($f, $rise), -32768, 32767)
        [int]$part = 0
        if ((($column -shr 5) -band 1) -eq 1) { $part = [int](((($size * $reach) -shr 14) + 1) -shr 1) }
        else { $part = 2 * [int](($size * ($reach -band 65535)) -shr 16) }
        return [int](([long]($g + $part) + 1) -shr 1)
    }
    # out x SiLU(side) / 2^31: the two halves of the second factor
    static [int] Gated([int]$out, [int]$silu) { return [RecallPlain]::Times($out, $silu -shr 16) + [int]((([long]$out * ($silu -band 65535)) -shr 16) -shr 15) }

    # w m 2^(e - 14) with f from Split, whole: down by -(e + 1) and up by e + 1
    static [int] Apply([int]$w, [int[]]$f) { return ([RecallPlain]::Times($w, $f[0]) -shr [Math]::Min([Math]::Max(-$f[1], 0), 31)) -shl [Math]::Max($f[1], 0) }
    # y: 64 rows of 10,240 whole numbers (2^-24); side: 64 rows of 6,144 (2^-23); fade, rate: 64 rows of 48; speed, shift: 48; gains: 128 (2^-15)
    # state: 48 tables of 128 x 128 (2^-24), changed in place. e: 64 rows of 6,144 (2^-18), SiLU(side) times the normed read. c: the series' eight numbers.
    # silu: SiluTimes' three tables.
    static [void] Run([int[]]$y, [float[]]$fade, [float[]]$rate, [float[]]$speed, [float[]]$shift, [int[]]$gains, [float[]]$c, [int[]]$state, [int[]]$side, [byte[]]$silu, [int[]]$e) {
        [int[]]$k = [int[]]::new(128); [int[]]$q = [int[]]::new(128); [int[]]$w = [int[]]::new(128); [int[]]$rec = [int[]]::new(128); [int[]]$read = [int[]]::new(128); [int[]]$m = [int[]]::new(2); [int[]]$f = [int[]]::new(2); [int[]]$d = [int[]]::new(2)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$h = 0; $h -lt 48; $h++) {
                [int]$row = 10240 * $r; [int]$table = 16384 * $h; [int]$qh = [int][Math]::Floor($h / 3.0)
                # the key: v / sqrt(sum + 1e-6)
                [RecallPlain]::Measure($y, $row + 2048 + 128 * $qh, $w, $m)
                [float]$sum = [RecallPlain]::Add([RecallPlain]::Mul([float]$m[1], [RecallPlain]::Two(-11 - 2 * $m[0])), [float]1e-6)
                [RecallPlain]::Split([RecallPlain]::Mul([RecallPlain]::InverseRoot($sum), [RecallPlain]::Two(6 - $m[0])), $f)
                for ([int]$i = 0; $i -lt 128; $i++) { $k[$i] = [RecallPlain]::Apply($w[$i], $f) }
                # the query: v / sqrt(128 (sum + 1e-6))
                [RecallPlain]::Measure($y, $row + 128 * $qh, $w, $m)
                $sum = [RecallPlain]::Add([RecallPlain]::Mul([float]$m[1], [RecallPlain]::Two(-11 - 2 * $m[0])), [float]1e-6)
                [RecallPlain]::Split([RecallPlain]::Mul([RecallPlain]::InverseRoot([RecallPlain]::Mul($sum, 128.0)), [RecallPlain]::Two(-7 - $m[0])), $f)
                for ([int]$i = 0; $i -lt 128; $i++) { $q[$i] = [RecallPlain]::Apply($w[$i], $f) }
                [RecallPlain]::Fade($fade[48 * $r + $h], $shift[$h], $speed[$h], $c, $d)
                [int]$g = [RecallPlain]::Gate($rate[48 * $r + $h], $c)
                # fade the table and look the key up
                for ([int]$j = 0; $j -lt 128; $j++) { $rec[$j] = 0; $read[$j] = 0 }
                for ([int]$i = 0; $i -lt 128; $i++) {
                    for ([int]$j = 0; $j -lt 128; $j++) {
                        [int]$at = $table + 128 * $i + $j; [int]$s = $state[$at] - ([RecallPlain]::Times($state[$at], $d[0]) -shr $d[1]); $state[$at] = $s
                        $rec[$j] += [RecallPlain]::Times($s, $k[$i] -shr 16)
                    }
                }
                # what is missing, halved
                for ([int]$j = 0; $j -lt 128; $j++) { $rec[$j] = [RecallPlain]::Times(($y[$row + 4096 + 128 * $h + $j] -shr 1) - $rec[$j], $g) }
                # write it and read with the query
                for ([int]$i = 0; $i -lt 128; $i++) {
                    for ([int]$j = 0; $j -lt 128; $j++) {
                        [int]$at = $table + 128 * $i + $j; [int]$s = $state[$at] + ([RecallPlain]::Times($rec[$j], $k[$i] -shr 16) -shl 2) + [int]((([long]$rec[$j] * ($k[$i] -band 65535)) -shr 16) -shr 13); $state[$at] = $s
                        $read[$j] += [RecallPlain]::Times($s, $q[$i])
                    }
                }
                # the norm of what was read, times its gains
                [RecallPlain]::Measure($read, 0, $w, $m)
                $sum = [RecallPlain]::Add([RecallPlain]::Mul([float]$m[1], [RecallPlain]::Two(-22 - 2 * $m[0])), [float]1e-6)
                [RecallPlain]::Split([RecallPlain]::Mul([RecallPlain]::InverseRoot($sum), [RecallPlain]::Two(-$m[0])), $f)
                for ([int]$j = 0; $j -lt 128; $j++) {
                    [int]$at = 6144 * $r + 128 * $h + $j; [int]$normed = [RecallPlain]::Apply([RecallPlain]::Times($w[$j], $gains[$j]), $f)
                    $e[$at] = [RecallPlain]::Gated($normed, [RecallPlain]::Silu($side[$at], $silu, $j))
                }
            }
        }
    }
}
