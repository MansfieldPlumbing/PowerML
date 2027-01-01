# The PC's side of down_proj in 17 slices, compiled by PSC. A column of down_proj has 136 groups of 128 inputs, each with weights t in -1, 0, 1 and one FP16 scale
# M 2^(E - 25), M odd or zero; Eo is the least E of the whole column. A slice is 8 groups. Its sum is exact: N = sum over its groups of (M << (E - Eo)) p, p = sum of
# t q over the group, q the 8-bit code of the input. The chip's fold makes N from the matrix unit's p' = sum of t (q + 128): N = sum c p' + seed, seed = -128 sum c z,
# z = sum of t. Then N is shifted right by $shift with rounding, (N + 2^(shift - 1)) >> shift, and added into an int32 that saturates.
class DownloopPlain {
    # Columns $from to $to - 1. two: 2-bit codes, 4,352 bytes a column. scales: FP16, 136 a column. codes: 64 rows of 17,408 signed bytes. tables: 640 bytes a tile,
    # 160 tiles a slice: 64 bytes a group (the step of output o at 128 (g / 2) + 4 o + 2 (g % 2)), then the 32 seeds. sums: for each start value, 160 tiles of 64 rows
    # of 32. counts: for each start value, 32 saturated additions by output modulo 32, for each column. reference: 64 rows of 5,120 int32, the exact sums;
    # bad[n]: words of column n whose 17 slices do not add up to it. most[n]: the largest |N| of a slice.
    static [void] Columns([byte[]]$two, [byte[]]$scales, [byte[]]$codes, [int]$shift, [int[]]$starts, [byte[]]$tables, [int[]]$sums, [int[]]$counts, [int[]]$reference, [int[]]$bad, [long[]]$most, [int]$from, [int]$to) {
        [int[]]$m = [int[]]::new(136); [int[]]$e = [int[]]::new(136); [long[]]$c = [long[]]::new(136); [int[]]$t = [int[]]::new(17408); [int[]]$q = [int[]]::new(17408 * 64)
        for ([int]$i = 0; $i -lt $q.Length; $i++) { [int]$b = $codes[$i]; if ($b -gt 127) { $b -= 256 }; $q[$i] = $b }
        for ([int]$n = $from; $n -lt $to; $n++) {
            [int]$eo = 99
            for ([int]$g = 0; $g -lt 136; $g++) {
                [int]$half = [int]$scales[2 * (136 * $n + $g)] + 256 * [int]$scales[2 * (136 * $n + $g) + 1]
                [int]$x = ($half -shr 10) -band 31; [int]$y = $half -band 1023
                if ($x -eq 31 -or ($half -band 0x8000) -ne 0) { throw 'A scale is negative or not a number.' }
                if ($x -ne 0) { $y += 1024 } else { $x = 1 }
                if ($y -ne 0) { while (($y -band 1) -eq 0) { $y = $y -shr 1; $x++ }; if ($x -lt $eo) { $eo = $x } }
                $m[$g] = $y; $e[$g] = $x
            }
            if ($eo -eq 99) { $eo = 25 }
            for ([int]$k = 0; $k -lt 17408; $k++) { $t[$k] = (([int]$two[4352 * $n + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
            [int]$o = $n -band 31; [int]$tile = $n -shr 5
            for ([int]$g = 0; $g -lt 136; $g++) {
                $c[$g] = 0; if ($m[$g] -ne 0) { $c[$g] = [long]$m[$g] -shl ($e[$g] - $eo) }
                if ($c[$g] -ge 32768) { throw 'A coefficient does not fit int16.' }
                [int]$at = 640 * (160 * ($g -shr 3) + $tile) + 128 * (($g -band 7) -shr 1) + 4 * $o + 2 * ($g -band 1)
                $tables[$at] = [byte]($c[$g] -band 255); $tables[$at + 1] = [byte](($c[$g] -shr 8) -band 255)
            }
            for ([int]$s = 0; $s -lt 17; $s++) {
                [long]$seed = 0
                for ([int]$g = 8 * $s; $g -lt 8 * $s + 8; $g++) { [long]$z = 0; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $z += $t[$k] }; $seed -= 128 * $c[$g] * $z }
                if ($seed -gt 2147483647L -or $seed -lt -2147483648L) { throw 'A seed does not fit in 32 bits.' }
                [int]$at = 640 * (160 * $s + $tile) + 512 + 4 * $o
                for ([int]$b = 0; $b -lt 4; $b++) { $tables[$at + $b] = [byte](($seed -shr (8 * $b)) -band 255) }
            }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [long]$total = 0; [long[]]$acc = [long[]]::new($starts.Length); for ([int]$a = 0; $a -lt $starts.Length; $a++) { $acc[$a] = $starts[$a] }
                for ([int]$s = 0; $s -lt 17; $s++) {
                    [long]$sum = 0
                    for ([int]$g = 8 * $s; $g -lt 8 * $s + 8; $g++) {
                        if ($c[$g] -eq 0) { continue }
                        [long]$p = 0; [int]$first = 17408 * $row; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $p += $t[$k] * $q[$first + $k] }
                        $sum += $c[$g] * $p
                    }
                    if ($sum -gt 2147483647L -or $sum -lt -2147483648L) { throw 'A slice sum leaves int32.' }
                    $total += $sum; if ([Math]::Abs($sum) -gt $most[$n]) { $most[$n] = [Math]::Abs($sum) }
                    [long]$v = ($sum + (1L -shl ($shift - 1))) -shr $shift
                    for ([int]$a = 0; $a -lt $starts.Length; $a++) {
                        [long]$w = $acc[$a] + $v
                        if ($w -gt 2147483647L) { $w = 2147483647L; $counts[32 * (5120 * $a + $n) + $o]++ } elseif ($w -lt -2147483648L) { $w = -2147483648L; $counts[32 * (5120 * $a + $n) + $o]++ }
                        $acc[$a] = $w
                    }
                }
                if ($total -ne $reference[5120 * $row + $n]) { $bad[$n]++ }
                for ([int]$a = 0; $a -lt $starts.Length; $a++) { $sums[327680 * $a + 2048 * $tile + 32 * $row + $o] = [int]$acc[$a] }
            }
        }
    }
}
