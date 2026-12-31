# One recurrent and one full attention layer of Bonsai in double precision, for the PC to hold the chip's steps against; compiled by PSC.
# The order of the steps is qwen/Layers.ps1's (Recall or Attend, then Feed). Begun by the PC track as Layer0.Arithmetic.ps1.
# A ternary matrix: y[n] = sum over g of s[n, g] times (sum over group g's 128 inputs of t z), with z the inputs times signs, each 1,024 of
# them through a Walsh-Hadamard transform over 32. Rows are always 64, the matrix unit's block.
class BonsaiPlain {
    # PTQ1_0 rows, 28 bytes a group, as -1, 0 and 1
    static [void] Codes([byte[]]$raw, [int]$groups, [sbyte[]]$t, [int]$first, [int]$last) {
        for ([int]$b = $first * $groups; $b -lt $last * $groups; $b++) {
            [int]$at = 28 * $b; [int]$to = 128 * $b
            for ([int]$j = 0; $j -lt 26; $j++) {
                [int]$from = $j; [int]$apart = 16; [int]$count = 5
                if ($j -ge 24) { $from = 96 + $j; $apart = 2; $count = 4 } elseif ($j -ge 16) { $from = 64 + $j; $apart = 8 }
                [int]$v = [int]$raw[$at + $j]
                for ([int]$n = 0; $n -lt $count; $n++) { $v = 3 * $v; $t[$to + $from + $apart * $n] = [sbyte](($v -shr 8) - 1); $v = $v -band 255 }
            }
        }
    }
    static [double] Half([int]$h) {
        [int]$e = ($h -shr 10) -band 31; [int]$m = $h -band 1023; if ($e -eq 31 -or ($h -band 0x8000) -ne 0) { throw 'A step is negative or not a number.' }
        if ($e -ne 0) { $m += 1024 } else { $e = 1 }
        return [double]$m * [Math]::Pow(2.0, [double]($e - 25))
    }
    static [double[]] Scales([byte[]]$raw, [int]$blocks) {
        [double[]]$s = [double[]]::new($blocks)
        for ([int]$b = 0; $b -lt $blocks; $b++) { $s[$b] = [BonsaiPlain]::Half([int]$raw[28 * $b + 26] + 256 * [int]$raw[28 * $b + 27]) }
        return $s
    }
    # z: 64 rows, turned about (input by input, 64 rows each). y: 64 rows of $outputs. Outputs from $first up to $last.
    # Whole numbers in z (8-bit codes) give exact sums: a step has 11 bits and all steps of an output lie within a few powers of two.
    static [void] Ternary([sbyte[]]$t, [double[]]$s, [int]$outputs, [int]$inputs, [double[]]$z, [double[]]$y, [int]$first, [int]$last) {
        [int]$groups = $inputs -shr 7; [double[]]$row = [double[]]::new(64)
        for ([int]$n = $first; $n -lt $last; $n++) {
            [System.Runtime.Intrinsics.Vector512[double]]$a0 = [System.Runtime.Intrinsics.Vector512[double]]::Zero; [System.Runtime.Intrinsics.Vector512[double]]$a1 = $a0; [System.Runtime.Intrinsics.Vector512[double]]$a2 = $a0; [System.Runtime.Intrinsics.Vector512[double]]$a3 = $a0
            [System.Runtime.Intrinsics.Vector512[double]]$a4 = $a0; [System.Runtime.Intrinsics.Vector512[double]]$a5 = $a0; [System.Runtime.Intrinsics.Vector512[double]]$a6 = $a0; [System.Runtime.Intrinsics.Vector512[double]]$a7 = $a0
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [System.Runtime.Intrinsics.Vector512[double]]$p0 = [System.Runtime.Intrinsics.Vector512[double]]::Zero; [System.Runtime.Intrinsics.Vector512[double]]$p1 = $p0; [System.Runtime.Intrinsics.Vector512[double]]$p2 = $p0; [System.Runtime.Intrinsics.Vector512[double]]$p3 = $p0
                [System.Runtime.Intrinsics.Vector512[double]]$p4 = $p0; [System.Runtime.Intrinsics.Vector512[double]]$p5 = $p0; [System.Runtime.Intrinsics.Vector512[double]]$p6 = $p0; [System.Runtime.Intrinsics.Vector512[double]]$p7 = $p0
                [int]$w = $n * $inputs + 128 * $g; [int]$x = 64 * 128 * $g
                for ([int]$i = 0; $i -lt 128; $i++) {
                    [System.Runtime.Intrinsics.Vector512[double]]$v = [System.Runtime.Intrinsics.Vector512]::Create([double]$t[$w + $i]); [int]$k = $x + 64 * $i
                    $p0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k), $p0); $p1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 8), $p1)
                    $p2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 16), $p2); $p3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 24), $p3)
                    $p4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 32), $p4); $p5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 40), $p5)
                    $p6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 48), $p6); $p7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($z, $k + 56), $p7)
                }
                [System.Runtime.Intrinsics.Vector512[double]]$f = [System.Runtime.Intrinsics.Vector512]::Create($s[$n * $groups + $g])
                $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p0, $a0); $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p1, $a1); $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p2, $a2); $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p3, $a3)
                $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p4, $a4); $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p5, $a5); $a6 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p6, $a6); $a7 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($f, $p7, $a7)
            }
            [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $row, 0); [System.Runtime.Intrinsics.Vector512]::CopyTo($a1, $row, 8); [System.Runtime.Intrinsics.Vector512]::CopyTo($a2, $row, 16); [System.Runtime.Intrinsics.Vector512]::CopyTo($a3, $row, 24)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($a4, $row, 32); [System.Runtime.Intrinsics.Vector512]::CopyTo($a5, $row, 40); [System.Runtime.Intrinsics.Vector512]::CopyTo($a6, $row, 48); [System.Runtime.Intrinsics.Vector512]::CopyTo($a7, $row, 56)
            for ([int]$r = 0; $r -lt 64; $r++) { $y[$r * $outputs + $n] = $row[$r] }
        }
    }
    static [double[]] About([double[]]$x) {
        [int]$width = $x.Length / 64; [double[]]$y = [double[]]::new($x.Length)
        for ([int]$r = 0; $r -lt 64; $r++) { for ([int]$i = 0; $i -lt $width; $i++) { $y[64 * $i + $r] = $x[$width * $r + $i] } }
        return $y
    }
    static [double[]] Spin([double[]]$x, [double[]]$signs) {
        [double[]]$made = [double[]]::new($x.Length); [int]$width = $signs.Length
        for ([int]$k = 0; $k -lt $x.Length; $k++) { $made[$k] = $x[$k] * $signs[$k % $width] / 32.0 }
        for ([int]$from = 0; $from -lt $x.Length; $from += 1024) { [BonsaiPlain]::Walsh($made, $from) }
        return $made
    }
    static [void] Walsh([double[]]$x, [int]$at) {
        for ([int]$half = 1; $half -lt 1024; $half += $half) {
            for ([int]$from = $at; $from -lt $at + 1024; $from += 2 * $half) {
                for ([int]$i = $from; $i -lt $from + $half; $i++) { [double]$a = $x[$i]; [double]$b = $x[$i + $half]; $x[$i] = $a + $b; $x[$i + $half] = $a - $b }
            }
        }
    }
    # A row as the matrix unit takes it: whole numbers from -127 to 127, ties to even, and the row's step, its largest over 127
    static [double[]] Coded([double[]]$x, [double[]]$steps) {
        [int]$width = $x.Length / 64; [double[]]$made = [double[]]::new($x.Length)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [double]$peak = 0.0; for ([int]$i = 0; $i -lt $width; $i++) { $peak = [Math]::Max($peak, [Math]::Abs($x[$r * $width + $i])) }
            [double]$step = $peak / 127.0; $steps[$r] = $step
            if ($step -ne 0.0) { for ([int]$i = 0; $i -lt $width; $i++) { $made[$r * $width + $i] = [Math]::Clamp([Math]::Round($x[$r * $width + $i] / $step), -127.0, 127.0) } }
        }
        return $made
    }
    static [double[]] Stepped([double[]]$sums, [double[]]$steps) {
        [int]$width = $sums.Length / 64; [double[]]$made = [double[]]::new($sums.Length)
        for ([int]$k = 0; $k -lt $sums.Length; $k++) { $made[$k] = $sums[$k] * $steps[[int][Math]::Floor([double]$k / $width)] }
        return $made
    }
    # 64 tokens' embeddings: weights t s, then the transform over 32 and the signs, as the released table is turned back
    static [double[]] Embed([sbyte[]]$t, [double[]]$s, [double[]]$signs) {
        [double[]]$made = [double[]]::new(64 * 5120)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$i = 0; $i -lt 5120; $i++) { $made[$r * 5120 + $i] = $t[$r * 5120 + $i] * $s[$r * 40 + ($i -shr 7)] / 32.0 }
            for ([int]$from = 0; $from -lt 5120; $from += 1024) { [BonsaiPlain]::Walsh($made, $r * 5120 + $from) }
            for ([int]$i = 0; $i -lt 5120; $i++) { $made[$r * 5120 + $i] *= $signs[$i] }
        }
        return $made
    }
    # each row over the root of (share times its sum of squares + 1e-6), times a gain for each channel
    static [double[]] Norm([double[]]$x, [double[]]$gains, [double]$share) {
        [double[]]$made = [double[]]::new($x.Length)
        for ([int]$from = 0; $from -lt $x.Length; $from += $gains.Length) { [BonsaiPlain]::NormOne($x, $from, $gains, $share, $made, $from) }
        return $made
    }
    static [void] NormOne([double[]]$x, [int]$from, [double[]]$gains, [double]$share, [double[]]$made, [int]$to) {
        [double]$sum = 0.0; for ([int]$i = 0; $i -lt $gains.Length; $i++) { $sum += $x[$from + $i] * $x[$from + $i] }
        [double]$f = 1.0 / [Math]::Sqrt($sum * $share + 1e-6)
        for ([int]$i = 0; $i -lt $gains.Length; $i++) { $made[$to + $i] = $x[$from + $i] * $f * $gains[$i] }
    }
    static [double[]] Dense([double[]]$w, [int]$outputs, [int]$inputs, [double[]]$x) {
        [double[]]$made = [double[]]::new(64 * $outputs)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$n = 0; $n -lt $outputs; $n++) { [double]$sum = 0.0; for ([int]$i = 0; $i -lt $inputs; $i++) { $sum += $w[$n * $inputs + $i] * $x[$r * $inputs + $i] }; $made[$r * $outputs + $n] = $sum }
        }
        return $made
    }
    static [double] Silu([double]$v) { return $v / (1.0 + [Math]::Exp(-$v)) }
    # Each channel's row and the three before it by its four weights, oldest first. $bent also gets the SiLU of that. kept: the three rows before the first
    static [double[]] Taps([double[]]$x, [double[]]$weights, [double[]]$kept, [double[]]$bent) {
        [int]$channels = $x.Length / 64; [double[]]$made = [double[]]::new($x.Length)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$c = 0; $c -lt $channels; $c++) {
                [double]$sum = 0.0
                for ([int]$k = 0; $k -lt 4; $k++) {
                    [int]$at = $r - 3 + $k; [double]$v = 0.0
                    if ($at -ge 0) { $v = $x[$at * $channels + $c] } else { $v = $kept[($at + 3) * $channels + $c] }
                    $sum += $v * $weights[4 * $c + $k]
                }
                $made[$r * $channels + $c] = $sum; $bent[$r * $channels + $c] = [BonsaiPlain]::Silu($sum)
            }
        }
        [Array]::Copy($x, 61 * $channels, $kept, 0, 3 * $channels)
        return $made
    }
    # The recurrence of table $h over the rows, and what it reads, normed (read) and gated (e), rows of 6,144.
    # y: the rows after the taps (10,240: 16 queries, 16 keys, 48 values, 128 each). fade, rate: rows of 48 from the dense matrices.
    # state: 48 tables of 128 keys by 128 values, all that has been read is written in. kept: 48 fades and then 48 rates a row, as used.
    static [void] Recall([int]$h, [double[]]$y, [double[]]$side, [double[]]$fade, [double[]]$rate, [double[]]$speed, [double[]]$shift, [double[]]$gains, [double[]]$state, [double[]]$used, [double[]]$out, [double[]]$e) {
        [double[]]$k = [double[]]::new(128); [double[]]$q = [double[]]::new(128); [double[]]$recalled = [double[]]::new(128); [double[]]$read = [double[]]::new(128)
        [int]$table = 16384 * $h; [int]$qh = [int][Math]::Floor($h / 3.0)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [int]$row = 10240 * $r; [double]$qq = 0.0; [double]$kk = 0.0
            for ([int]$i = 0; $i -lt 128; $i++) { $q[$i] = $y[$row + 128 * $qh + $i]; $k[$i] = $y[$row + 2048 + 128 * $qh + $i]; $qq += $q[$i] * $q[$i]; $kk += $k[$i] * $k[$i] }
            [double]$fq = 1.0 / [Math]::Sqrt(128.0 * ($qq + 1e-6)); [double]$fk = 1.0 / [Math]::Sqrt($kk + 1e-6)
            for ([int]$i = 0; $i -lt 128; $i++) { $q[$i] *= $fq; $k[$i] *= $fk; $recalled[$i] = 0.0; $read[$i] = 0.0 }
            [double]$a = $fade[48 * $r + $h] + $shift[$h]; [double]$soft = $a; if ($a -lt 40.0) { $soft = [Math]::Log(1.0 + [Math]::Exp($a)) }
            [double]$f = [Math]::Exp(-$speed[$h] * $soft); [double]$g = 1.0 / (1.0 + [Math]::Exp(-$rate[48 * $r + $h]))
            $used[96 * $r + $h] = $f; $used[96 * $r + 48 + $h] = $g
            # fade the table and look the key up; write what is missing; read with the query
            for ([int]$i = 0; $i -lt 128; $i++) { for ([int]$j = 0; $j -lt 128; $j++) { [double]$s = $f * $state[$table + 128 * $i + $j]; $state[$table + 128 * $i + $j] = $s; $recalled[$j] += $k[$i] * $s } }
            for ([int]$j = 0; $j -lt 128; $j++) { $recalled[$j] = $g * ($y[$row + 4096 + 128 * $h + $j] - $recalled[$j]) }
            for ([int]$i = 0; $i -lt 128; $i++) { for ([int]$j = 0; $j -lt 128; $j++) { [double]$s = $state[$table + 128 * $i + $j] + $k[$i] * $recalled[$j]; $state[$table + 128 * $i + $j] = $s; $read[$j] += $q[$i] * $s } }
            [BonsaiPlain]::NormOne($read, 0, $gains, 1.0 / 128.0, $out, 6144 * $r + 128 * $h)
            for ([int]$j = 0; $j -lt 128; $j++) { [int]$at = 6144 * $r + 128 * $h + $j; $e[$at] = [BonsaiPlain]::Silu($side[$at]) * $out[$at] }
        }
    }
    # Of a head's 256 numbers the first 64 turn with the position: number i with number i + 32
    static [void] Turn([double[]]$x, [int]$at, [int]$position) {
        for ([int]$i = 0; $i -lt 32; $i++) {
            [double]$angle = [Math]::Pow(1e7, -2.0 * $i / 64.0) * $position; [double]$c = [Math]::Cos($angle); [double]$s = [Math]::Sin($angle); [double]$a = $x[$at + $i]; [double]$b = $x[$at + 32 + $i]
            $x[$at + $i] = $a * $c - $b * $s; $x[$at + 32 + $i] = $b * $c + $a * $s
        }
    }
    # Keys, normed and turned, of key head $h. $kept: 4 heads, $room positions, 256 numbers
    static [void] Keep([int]$h, [double[]]$keys, [double[]]$gains, [int]$past, [int]$room, [double[]]$kept) {
        for ([int]$r = 0; $r -lt 64; $r++) { [int]$to = 256 * ($room * $h + $past + $r); [BonsaiPlain]::NormOne($keys, 1024 * $r + 256 * $h, $gains, 1.0 / 256.0, $kept, $to); [BonsaiPlain]::Turn($kept, $to, $past + $r) }
    }
    static [void] KeepValues([int]$h, [double[]]$values, [int]$past, [int]$room, [double[]]$kept) { for ([int]$r = 0; $r -lt 64; $r++) { [Array]::Copy($values, 1024 * $r + 256 * $h, $kept, 256 * ($room * $h + $past + $r), 256) } }
    # Query head $h of 24, six to a key head. asks: rows of 12,288, each head's 256 queries and then its 256 gates. turned: the queries as used.
    # shares: 24 heads, 64 rows, $room positions, after the softmax. read: rows of 6,144 before the gate, e after it.
    static [void] Look([int]$h, [double[]]$asks, [double[]]$gains, [double[]]$keys, [double[]]$values, [int]$past, [int]$room, [double[]]$turned, [double[]]$shares, [double[]]$read, [double[]]$e) {
        [int]$base = 256 * $room * [int][Math]::Floor($h / 6.0)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [int]$q = 6144 * $r + 256 * $h; [int]$p = $room * (64 * $h + $r); [int]$seen = $past + $r + 1; [double]$top = [double]::NegativeInfinity; [double]$sum = 0.0
            [BonsaiPlain]::NormOne($asks, 12288 * $r + 512 * $h, $gains, 1.0 / 256.0, $turned, $q); [BonsaiPlain]::Turn($turned, $q, $past + $r)
            for ([int]$j = 0; $j -lt $seen; $j++) { [double]$dot = 0.0; for ([int]$i = 0; $i -lt 256; $i++) { $dot += $turned[$q + $i] * $keys[$base + 256 * $j + $i] }; $shares[$p + $j] = $dot / 16.0; $top = [Math]::Max($top, $dot / 16.0) }
            for ([int]$j = 0; $j -lt $seen; $j++) { $shares[$p + $j] = [Math]::Exp($shares[$p + $j] - $top); $sum += $shares[$p + $j] }
            for ([int]$j = 0; $j -lt $seen; $j++) { [double]$w = $shares[$p + $j] / $sum; $shares[$p + $j] = $w; for ([int]$i = 0; $i -lt 256; $i++) { $read[$q + $i] += $w * $values[$base + 256 * $j + $i] } }
            for ([int]$i = 0; $i -lt 256; $i++) { $e[$q + $i] = $read[$q + $i] / (1.0 + [Math]::Exp(-$asks[12288 * $r + 512 * $h + 256 + $i])) }
        }
    }
    static [double[]] Plus([double[]]$a, [double[]]$b) { [double[]]$made = [double[]]::new($a.Length); for ([int]$i = 0; $i -lt $a.Length; $i++) { $made[$i] = $a[$i] + $b[$i] }; return $made }
    static [double[]] Gate([double[]]$gate, [double[]]$up) { [double[]]$made = [double[]]::new($gate.Length); for ([int]$i = 0; $i -lt $gate.Length; $i++) { $made[$i] = [BonsaiPlain]::Silu($gate[$i]) * $up[$i] }; return $made }
    static [float[]] Single([double[]]$x) { [float[]]$made = [float[]]::new($x.Length); for ([int]$i = 0; $i -lt $x.Length; $i++) { $made[$i] = [float]$x[$i] }; return $made }
    static [double[]] Wide([float[]]$x) { [double[]]$made = [double[]]::new($x.Length); for ([int]$i = 0; $i -lt $x.Length; $i++) { $made[$i] = [double]$x[$i] }; return $made }
    # How far $got is from $want: relative RMS, and the largest difference over its row's largest number
    static [double[]] Off([double[]]$want, [double[]]$got, [int]$width) {
        [double]$signal = 0.0; [double]$off = 0.0; [double]$worst = 0.0
        for ([int]$from = 0; $from -lt $want.Length; $from += $width) {
            [double]$peak = 0.0; [double]$most = 0.0
            for ([int]$i = 0; $i -lt $width; $i++) { [double]$v = $want[$from + $i]; [double]$d = [Math]::Abs($v - $got[$from + $i]); $peak = [Math]::Max($peak, [Math]::Abs($v)); $most = [Math]::Max($most, $d); $off += $d * $d; $signal += $v * $v }
            if ($peak -gt 0.0) { $worst = [Math]::Max($worst, $most / $peak) }
        }
        return [double[]]@([Math]::Sqrt($off / $signal), $worst)
    }
    # Of each output's steps: s = M 2^(E - 25), M odd or zero. least: the smallest E of an output. Returns the largest M << (E - least).
    static [long] Least([double[]]$s, [int]$groups, [int[]]$least) {
        [long]$most = 0
        for ([int]$n = 0; $n -lt $least.Length; $n++) {
            [int]$low = 99
            for ([int]$g = 0; $g -lt $groups; $g++) { [long]$m = [long]($s[$n * $groups + $g] * 33554432.0); if ($m -ne 0) { $low = [Math]::Min($low, [System.Numerics.BitOperations]::TrailingZeroCount($m)) } }
            if ($low -eq 99) { $low = 25 }
            $least[$n] = $low
            for ([int]$g = 0; $g -lt $groups; $g++) { $most = [Math]::Max($most, [long]($s[$n * $groups + $g] * 33554432.0) -shr $low) }
        }
        return $most
    }
    # A coded product as the chip's fold has it: N = sum / 2^(least - 25), exact. Returns the largest |N|. A sum that is not whole stops it.
    static [double] Whole([double[]]$sums, [int[]]$least, [byte[]]$made) {
        [double]$most = 0.0
        for ([int]$k = 0; $k -lt $sums.Length; $k++) {
            [double]$v = $sums[$k] * [Math]::Pow(2.0, 25.0 - $least[$k % $least.Length]); if ($v -ne [Math]::Floor($v)) { throw 'A fold is not a whole number.' }
            $most = [Math]::Max($most, [Math]::Abs($v)); [int]$w = 0; if ([Math]::Abs($v) -lt 2147483648.0) { $w = [int]$v }
            $made[4 * $k] = [byte]($w -band 255); $made[4 * $k + 1] = [byte](($w -shr 8) -band 255); $made[4 * $k + 2] = [byte](($w -shr 16) -band 255); $made[4 * $k + 3] = [byte](($w -shr 24) -band 255)
        }
        return $most
    }
    # smallest, largest, root of the mean square
    static [double[]] Range([double[]]$x) {
        [double]$low = 0.0; [double]$high = 0.0; [double]$sum = 0.0
        for ([int]$i = 0; $i -lt $x.Length; $i++) { $low = [Math]::Min($low, $x[$i]); $high = [Math]::Max($high, $x[$i]); $sum += $x[$i] * $x[$i] }
        return [double[]]@($low, $high, [Math]::Sqrt($sum / $x.Length))
    }
}
