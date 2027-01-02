# The shipping Student's field (StudentAcousticField::Predict) with each product done as often as its inputs change.
# The field is a weighted sum, so it splits without loss: a constant, the symbol and its context once for each phone,
# the context four ticks to each side when that phone changes, and seventeen numbers every tick.
# The context is itself a sum of table rows. Its product with the weights can be kept as rows (Rows) and added (Add),
# or done once for each phone (Gather). Both give 1,536 sums for a phone: its own share, then what it adds as the left and the right neighbour.
# Realized through PSC and admitted to Providence by identity and revision. It holds no coefficients.
# A change here needs a new revision that names this one as its predecessor.

[PscDefinitionRevision('9f30c6be-71d4-4c0a-a5e8-2b6d81f47701', '3ad8e915-c2b7-4f46-8d03-95e1b07c7701')]
class StudentFieldOperation {
    # weights over scale, and the constant that the means leave.
    static [double[]] Scale([float[]] $mean, [float[]] $scale, [float[]] $bias, [int[]] $indices, [float[]] $weights, [float[]] $steady) {
        [double[]] $gains = [double[]]::new(65536)
        for ([int] $c = 0; $c -lt 512; $c++) {
            [double] $sum = $bias[$c]
            for ([int] $j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                [double] $g = [double]$weights[$j] / [double]$scale[$indices[$j]]
                $gains[$j] = $g
                $sum = $sum - $g * [double]$mean[$indices[$j]]
            }
            $steady[$c] = [float]$sum
        }
        return $gains
    }

    # The first 528 inputs as whole columns of 512: 256 symbols, 256 symbols by phase, 16 controls.
    static [float[]] Columns([int[]] $indices, [double[]] $gains) {
        [float[]] $columns = [float[]]::new(512 * 528)
        for ([int] $c = 0; $c -lt 512; $c++) {
            for ([int] $j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                if ($indices[$j] -lt 528) { [int] $at = 512 * $indices[$j] + $c; $columns[$at] = [float]($columns[$at] + $gains[$j]) }
            }
        }
        return $columns
    }

    # The weights that read a context, brought together by channel and share: own, left, right. starts has 1,537 places.
    static [int] Sort([int[]] $indices, [double[]] $gains, [int[]] $starts, [int[]] $places, [float[]] $values) {
        [int] $n = 0
        for ([int] $c = 0; $c -lt 512; $c++) {
            for ([int] $share = 0; $share -lt 3; $share++) {
                $starts[3 * $c + $share] = $n
                for ([int] $j = 128 * $c; $j -lt 128 * ($c + 1); $j++) {
                    [int] $k = $indices[$j]
                    if ($k -lt 528) { continue }
                    [int] $kind = 0
                    [int] $place = $k - 528
                    if ($k -ge 2064) { $kind = 2; $place = $k - 2064 } elseif ($k -ge 1552) { $kind = 1; $place = $k - 1552 }
                    if ($kind -eq $share) { $places[$n] = $place; $values[$n] = [float]$gains[$j]; $n++ }
                }
            }
        }
        $starts[1536] = $n
        return $n
    }

    # Contexts are 1,024 numbers each, taken four lanes of phones at a time. A difference from a neighbour is the
    # neighbour's share less the same product of this phone.
    static [float[]] Gather([float[]] $contexts, [int] $count, [int[]] $starts, [int[]] $places, [float[]] $values) {
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int] $block = 4 * $lane
        [float[]] $turned = [float[]]::new(1024 * $block)
        [float[]] $three = [float[]]::new(3 * $block)
        [float[]] $sums = [float[]]::new(1536 * $count)
        for ([int] $first = 0; $first -lt $count; $first += $block) {
            [int] $have = [Math]::Min($block, $count - $first)
            for ([int] $i = 0; $i -lt $have; $i++) { for ([int] $k = 0; $k -lt 1024; $k++) { $turned[$k * $block + $i] = $contexts[1024 * ($first + $i) + $k] } }
            for ([int] $c = 0; $c -lt 512; $c++) {
                for ([int] $share = 0; $share -lt 3; $share++) {
                    [System.Numerics.Vector[float]] $a = [System.Numerics.Vector[float]]::Zero
                    [System.Numerics.Vector[float]] $b = $a
                    [System.Numerics.Vector[float]] $d = $a
                    [System.Numerics.Vector[float]] $e = $a
                    [int] $end = $starts[3 * $c + $share + 1]
                    for ([int] $j = $starts[3 * $c + $share]; $j -lt $end; $j++) {
                        [System.Numerics.Vector[float]] $g = [System.Numerics.Vector[float]]::new($values[$j])
                        [int] $at = $places[$j] * $block
                        $a = [System.Numerics.Vector[float]]::op_Addition($a, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at)))
                        $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at + $lane)))
                        $d = [System.Numerics.Vector[float]]::op_Addition($d, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at + 2 * $lane)))
                        $e = [System.Numerics.Vector[float]]::op_Addition($e, [System.Numerics.Vector[float]]::op_Multiply($g, [System.Numerics.Vector[float]]::new($turned, $at + 3 * $lane)))
                    }
                    [int] $to = $share * $block
                    $a.CopyTo($three, $to)
                    $b.CopyTo($three, $to + $lane)
                    $d.CopyTo($three, $to + 2 * $lane)
                    $e.CopyTo($three, $to + 3 * $lane)
                }
                for ([int] $q = 0; $q -lt $have; $q++) {
                    [int] $o = 1536 * ($first + $q) + $c
                    $sums[$o] = $three[$q] - $three[$block + $q] - $three[2 * $block + $q]
                    $sums[$o + 512] = $three[$block + $q]
                    $sums[$o + 1024] = $three[2 * $block + $q]
                }
            }
        }
        return $sums
    }

    # The same sums from kept rows. Row zero is the context's constant; -1 marks a missing row.
    static [float[]] Add([int[]] $rows, [float[]] $factors, [float[]] $table) {
        [int] $count = [int]($rows.Length / 23)
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [float[]] $sums = [float[]]::new(1536 * $count)
        for ([int] $i = 0; $i -lt $count; $i++) {
            [int] $to = 1536 * $i
            [Array]::Copy($table, 0, $sums, $to, 1536)
            for ([int] $j = 23 * $i; $j -lt 23 * ($i + 1); $j++) {
                if ($rows[$j] -lt 0) { continue }
                [int] $from = 1536 * $rows[$j]
                [System.Numerics.Vector[float]] $f = [System.Numerics.Vector[float]]::new($factors[$j])
                for ([int] $c = 0; $c -lt 1536; $c += $lane) {
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($sums, $to + $c), [System.Numerics.Vector[float]]::op_Multiply($f, [System.Numerics.Vector[float]]::new($table, $from + $c)))
                    $v.CopyTo($sums, $to + $c)
                }
            }
        }
        return $sums
    }

    # 512 channels by ticks, as the shipping step returns it.
    static [float[]] Play([int[]] $tokens, [int[]] $durations, [float[]] $sums, [float[]] $pitch, [float[]] $noise, [float[]] $steady, [float[]] $columns) {
        [int] $count = $tokens.Length
        [int] $ticks = $pitch.Length
        [int] $extent = 0
        for ([int] $q = 0; $q -lt $count; $q++) {
            if ($tokens[$q] -lt 0 -or $tokens[$q] -ge 256 -or $durations[$q] -lt 1 -or $durations[$q] -gt 50) { throw [ArgumentException]::new('Invalid token or duration.') }
            $extent += 2 * $durations[$q]
        }
        if ($extent -ne $ticks -or $noise.Length -ne $ticks -or $sums.Length -ne 1536 * $count) { throw [ArgumentException]::new('Heart field clock mismatch.') }
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int[]] $owner = [int[]]::new($ticks)
        [int] $t = 0
        for ([int] $i = 0; $i -lt $count; $i++) { for ([int] $k = 0; $k -lt 2 * $durations[$i]; $k++) { $owner[$t] = $i; $t++ } }
        [float[]] $base = [float[]]::new(512)
        [float[]] $g = [float[]]::new(17)
        [float[]] $wide = [float[]]::new(512 * $ticks)
        [int] $last = $ticks - 1
        [int] $first = 0
        [int] $was = -1
        for ($t = 0; $t -lt $ticks; $t++) {
            [int] $p = $owner[$t]
            [int] $left = [Math]::Max(0, $t - 4)
            [int] $right = [Math]::Min($last, $t + 4)
            if ($p -ne $was) {
                $first = $t
                $was = $p
                [int] $name = 512 * $tokens[$p]
                [int] $own = 1536 * $p
                $g[4] = [float][Math]::Log(1.0 + $durations[$p])
                [System.Numerics.Vector[float]] $long = [System.Numerics.Vector[float]]::new($g[4])
                for ([int] $c = 0; $c -lt 512; $c += $lane) {
                    [System.Numerics.Vector[float]] $b = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($steady, $c), [System.Numerics.Vector[float]]::new($columns, $name + $c))
                    $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::new($sums, $own + $c))
                    $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::op_Multiply($long, [System.Numerics.Vector[float]]::new($columns, 264192 - 512 + $c)))
                    $b.CopyTo($base, $c)
                }
            }
            [double] $phase = ($t - $first + 0.5) / (2 * $durations[$p])
            [int] $before = [Math]::Max(0, $t - 1)
            [int] $after = [Math]::Min($last, $t + 1)
            [int] $turn = 512 * (256 + $tokens[$p])
            [int] $l = 1536 * $owner[$left] + 512
            [int] $r = 1536 * $owner[$right] + 1024
            [int] $to = 512 * $t
            [System.Numerics.Vector[float]] $g0 = [System.Numerics.Vector[float]]::new([float]($phase - 0.5))
            [System.Numerics.Vector[float]] $g1 = [System.Numerics.Vector[float]]::new([float]$phase)
            [System.Numerics.Vector[float]] $g2 = [System.Numerics.Vector[float]]::new([float]($phase * $phase))
            [System.Numerics.Vector[float]] $g3 = [System.Numerics.Vector[float]]::new([float]($phase * $phase * $phase))
            [System.Numerics.Vector[float]] $g5 = [System.Numerics.Vector[float]]::new($pitch[$t])
            [System.Numerics.Vector[float]] $g6 = [System.Numerics.Vector[float]]::new($noise[$t])
            for ([int] $d = 0; $d -lt 512; $d += $lane) {
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($base, $d), [System.Numerics.Vector[float]]::new($sums, $l + $d))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::new($sums, $r + $d))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g0, [System.Numerics.Vector[float]]::new($columns, $turn + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g1, [System.Numerics.Vector[float]]::new($columns, 262144 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g2, [System.Numerics.Vector[float]]::new($columns, 262656 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g3, [System.Numerics.Vector[float]]::new($columns, 263168 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g5, [System.Numerics.Vector[float]]::new($columns, 264192 + $d)))
                $v = [System.Numerics.Vector[float]]::op_Addition($v, [System.Numerics.Vector[float]]::op_Multiply($g6, [System.Numerics.Vector[float]]::new($columns, 264704 + $d)))
                $v.CopyTo($wide, $to + $d)
            }
            $g0 = [System.Numerics.Vector[float]]::new([float]($pitch[$before] - $pitch[$t]))
            $g1 = [System.Numerics.Vector[float]]::new([float]($noise[$before] - $noise[$t]))
            $g2 = [System.Numerics.Vector[float]]::new([float]($pitch[$after] - $pitch[$t]))
            $g3 = [System.Numerics.Vector[float]]::new([float]($noise[$after] - $noise[$t]))
            $g5 = [System.Numerics.Vector[float]]::new([float]($pitch[$left] - $pitch[$t]))
            $g6 = [System.Numerics.Vector[float]]::new([float]($noise[$left] - $noise[$t]))
            [System.Numerics.Vector[float]] $g7 = [System.Numerics.Vector[float]]::new([float]($pitch[$right] - $pitch[$t]))
            [System.Numerics.Vector[float]] $g8 = [System.Numerics.Vector[float]]::new([float]($noise[$right] - $noise[$t]))
            [System.Numerics.Vector[float]] $g9 = [System.Numerics.Vector[float]]::new([float]([double]$t / $last))
            [System.Numerics.Vector[float]] $g10 = [System.Numerics.Vector[float]]::new([float]($t % 2))
            for ([int] $e = 0; $e -lt 512; $e += $lane) {
                [System.Numerics.Vector[float]] $z = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($wide, $to + $e), [System.Numerics.Vector[float]]::op_Multiply($g0, [System.Numerics.Vector[float]]::new($columns, 265216 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g1, [System.Numerics.Vector[float]]::new($columns, 265728 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g2, [System.Numerics.Vector[float]]::new($columns, 266240 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g3, [System.Numerics.Vector[float]]::new($columns, 266752 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g5, [System.Numerics.Vector[float]]::new($columns, 267264 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g6, [System.Numerics.Vector[float]]::new($columns, 267776 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g7, [System.Numerics.Vector[float]]::new($columns, 268288 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g8, [System.Numerics.Vector[float]]::new($columns, 268800 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g9, [System.Numerics.Vector[float]]::new($columns, 269312 + $e)))
                $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::op_Multiply($g10, [System.Numerics.Vector[float]]::new($columns, 269824 + $e)))
                $z.CopyTo($wide, $to + $e)
            }
        }
        # Turned in strips of 16 channels, so that each line of the source is read whole.
        [float[]] $field = [float[]]::new(512 * $ticks)
        for ([int] $strip = 0; $strip -lt 512; $strip += 16) {
            for ($t = 0; $t -lt $ticks; $t++) {
                [int] $at = 512 * $t + $strip
                for ([int] $s = 0; $s -lt 16; $s++) { $field[($strip + $s) * $ticks + $t] = $wide[$at + $s] }
            }
        }
        return $field
    }
}
