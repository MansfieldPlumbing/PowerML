# Which directions a set of observations takes, and how strongly a recurrent cell's sums move what it gives.
# Acquisition only: nothing here runs when speech is made.
# Realized through PSC and admitted to Providence by identity and revision.
# A change here needs a new revision that names this one as its predecessor.

[PscDefinitionRevision('2b7d90e4-5a3c-4c1f-8e62-91f0b6ad7702', '6f1c3a58-0d9e-4b27-a7f4-3ce85d1b0101')]
class StudentDirectionOperation {
    static [float[]] Turn([float[]] $matrix, [int] $rows, [int] $columns) {
        [float[]] $turned = [float[]]::new($matrix.Length)
        for ([int] $i = 0; $i -lt $rows; $i++) { for ([int] $j = 0; $j -lt $columns; $j++) { $turned[$j * $rows + $i] = $matrix[$i * $columns + $j] } }
        return $turned
    }

    # How many of the bent values stay above zero, for each channel.
    static [void] Above([float[]] $values, [int] $first, [int] $count, [int] $width, [double[]] $sums) {
        for ([int] $t = 0; $t -lt $count; $t++) { for ([int] $c = 0; $c -lt $width; $c++) { if ($values[$first + $t * $width + $c] -ge 0) { $sums[$c] = $sums[$c] + 1 } } }
    }

    # Squared first derivative of every later output of a cell by its input, forget, proposal and output sums, carried through the
    # forget gates alone. Gates are 1,024 sums for each token in text order.
    static [void] Move([float[]] $gates, [int] $count, [int] $direction, [double[]] $sums) {
        [double[]] $open = [double[]]::new($count)
        [double[]] $hold = [double[]]::new($count)
        [double[]] $part = [double[]]::new(3 * $count)
        for ([int] $c = 0; $c -lt 256; $c++) {
            [double] $cell = 0
            for ([int] $s = 0; $s -lt $count; $s++) {
                [int] $t = $s
                if ($direction -eq 1) { $t = $count - 1 - $s }
                [int] $at = 1024 * $t + $c
                [double] $in = 1.0 / (1.0 + [Math]::Exp(-$gates[$at]))
                [double] $keep = 1.0 / (1.0 + [Math]::Exp(-$gates[$at + 256]))
                [double] $new = [Math]::Tanh($gates[$at + 512])
                [double] $out = 1.0 / (1.0 + [Math]::Exp(-$gates[$at + 768]))
                $part[3 * $s] = $in * (1.0 - $in) * $new
                $part[3 * $s + 1] = $keep * (1.0 - $keep) * $cell
                $part[3 * $s + 2] = $in * (1.0 - $new * $new)
                $cell = $keep * $cell + $in * $new
                [double] $h = [Math]::Tanh($cell)
                $hold[$s] = $keep
                $open[$s] = $out * (1.0 - $h * $h)
                [double] $own = $out * (1.0 - $out) * $h
                $sums[768 + $c] = $sums[768 + $c] + $own * $own
            }
            [double] $carry = 0
            for ([int] $b = $count - 1; $b -ge 0; $b--) {
                if ($b -lt $count - 1) { $carry = $open[$b] * $open[$b] + $hold[$b + 1] * $hold[$b + 1] * $carry } else { $carry = $open[$b] * $open[$b] }
                for ([int] $q = 0; $q -lt 3; $q++) { $sums[256 * $q + $c] = $sums[256 * $q + $c] + $part[3 * $b + $q] * $part[3 * $b + $q] * $carry }
            }
        }
    }

    # products += rows' * rows over count rows of width numbers, less the centre. Upper part only, then mirrored by Close.
    static [void] Gather([float[]] $rows, [int] $first, [int] $count, [int] $width, [double[]] $sums, [double[]] $products) {
        [int] $lanes = [System.Numerics.Vector[double]]::Count
        [double[]] $row = [double[]]::new($width + $lanes)
        for ([int] $t = 0; $t -lt $count; $t++) {
            for ([int] $c = 0; $c -lt $width; $c++) { $row[$c] = $rows[$first + $t * $width + $c]; $sums[$c] = $sums[$c] + $row[$c] }
            for ([int] $a = 0; $a -lt $width; $a++) {
                [double] $x = $row[$a]
                if ($x -eq 0) { continue }
                [System.Numerics.Vector[double]] $v = [System.Numerics.Vector[double]]::new($x)
                [int] $b = $a - $a % $lanes
                for (; $b -le $width - $lanes; $b += $lanes) {
                    [System.Numerics.Vector[double]] $z = [System.Numerics.Vector[double]]::op_Addition([System.Numerics.Vector[double]]::new($products, $a * $width + $b), [System.Numerics.Vector[double]]::op_Multiply($v, [System.Numerics.Vector[double]]::new($row, $b)))
                    $z.CopyTo($products, $a * $width + $b)
                }
                for (; $b -lt $width; $b++) { $products[$a * $width + $b] = $products[$a * $width + $b] + $x * $row[$b] }
            }
        }
    }

    static [void] Close([double[]] $products, [int] $width, [double[]] $sums, [double] $count) {
        for ([int] $a = 0; $a -lt $width; $a++) {
            for ([int] $b = $a; $b -lt $width; $b++) {
                [double] $v = ($products[$a * $width + $b] - $sums[$a] * $sums[$b] / $count) / $count
                $products[$a * $width + $b] = $v
                $products[$b * $width + $a] = $v
            }
        }
    }

    # Eigenvectors of a symmetric matrix as rows, largest value first: Householder to three diagonals, then implicit QL.
    static [double[]] Directions([double[]] $matrix, [int] $n, [double[]] $values) {
        [double[]] $z = [double[]]$matrix.Clone()
        [double[]] $e = [double[]]::new($n)
        for ([int] $i = $n - 1; $i -gt 0; $i--) {
            [int] $l = $i - 1
            [double] $h = 0
            [double] $scale = 0
            if ($l -gt 0) {
                for ([int] $k = 0; $k -le $l; $k++) { $scale = $scale + [Math]::Abs($z[$i * $n + $k]) }
                if ($scale -eq 0) { $e[$i] = $z[$i * $n + $l] } else {
                    for ([int] $k1 = 0; $k1 -le $l; $k1++) { $z[$i * $n + $k1] = $z[$i * $n + $k1] / $scale; $h = $h + $z[$i * $n + $k1] * $z[$i * $n + $k1] }
                    [double] $f = $z[$i * $n + $l]
                    [double] $g = [Math]::Sqrt($h)
                    if ($f -gt 0) { $g = -$g }
                    $e[$i] = $scale * $g
                    $h = $h - $f * $g
                    $z[$i * $n + $l] = $f - $g
                    for ([int] $k2 = 0; $k2 -le $l; $k2++) { $e[$k2] = 0 }
                    for ([int] $j = 0; $j -le $l; $j++) {
                        [double] $u = $z[$i * $n + $j]
                        $z[$j * $n + $i] = $u / $h
                        [double] $s = $z[$j * $n + $j] * $u
                        for ([int] $k3 = 0; $k3 -lt $j; $k3++) { $s = $s + $z[$j * $n + $k3] * $z[$i * $n + $k3]; $e[$k3] = $e[$k3] + $z[$j * $n + $k3] * $u }
                        $e[$j] = $e[$j] + $s
                    }
                    $f = 0
                    for ([int] $j1 = 0; $j1 -le $l; $j1++) { $e[$j1] = $e[$j1] / $h; $f = $f + $e[$j1] * $z[$i * $n + $j1] }
                    [double] $hh = $f / ($h + $h)
                    for ([int] $j2 = 0; $j2 -le $l; $j2++) {
                        $f = $z[$i * $n + $j2]
                        $g = $e[$j2] - $hh * $f
                        $e[$j2] = $g
                        for ([int] $k4 = 0; $k4 -le $j2; $k4++) { $z[$j2 * $n + $k4] = $z[$j2 * $n + $k4] - ($f * $e[$k4] + $g * $z[$i * $n + $k4]) }
                    }
                }
            } else { $e[$i] = $z[$i * $n + $l] }
            $values[$i] = $h
        }
        $values[0] = 0
        $e[0] = 0
        # The transform, kept with eigenvectors as rows of r so that the rotations below run along memory.
        [double[]] $r = [double[]]::new($n * $n)
        for ([int] $i2 = 0; $i2 -lt $n; $i2++) {
            if ($values[$i2] -ne 0) {
                for ([int] $j3 = 0; $j3 -lt $i2; $j3++) {
                    [double] $q = 0
                    for ([int] $k5 = 0; $k5 -lt $i2; $k5++) { $q = $q + $z[$i2 * $n + $k5] * $r[$j3 * $n + $k5] }
                    for ([int] $k6 = 0; $k6 -lt $i2; $k6++) { $r[$j3 * $n + $k6] = $r[$j3 * $n + $k6] - $q * $z[$k6 * $n + $i2] }
                }
            }
            $values[$i2] = $z[$i2 * $n + $i2]
            $r[$i2 * $n + $i2] = 1
        }
        for ([int] $i3 = 1; $i3 -lt $n; $i3++) { $e[$i3 - 1] = $e[$i3] }
        $e[$n - 1] = 0
        for ([int] $l2 = 0; $l2 -lt $n; $l2++) {
            for ([int] $turn = 0; $turn -lt 60; $turn++) {
                [int] $m = $l2
                for (; $m -lt $n - 1; $m++) { [double] $dd = [Math]::Abs($values[$m]) + [Math]::Abs($values[$m + 1]); if ([Math]::Abs($e[$m]) -le 1e-15 * $dd) { break } }
                if ($m -eq $l2) { break }
                [double] $g2 = ($values[$l2 + 1] - $values[$l2]) / (2.0 * $e[$l2])
                [double] $r2 = [Math]::Sqrt($g2 * $g2 + 1.0)
                if ($g2 -lt 0) { $r2 = -$r2 }
                $g2 = $values[$m] - $values[$l2] + $e[$l2] / ($g2 + $r2)
                [double] $s2 = 1
                [double] $c2 = 1
                [double] $p = 0
                [bool] $early = $false
                for ([int] $i4 = $m - 1; $i4 -ge $l2; $i4--) {
                    [double] $f2 = $s2 * $e[$i4]
                    [double] $b2 = $c2 * $e[$i4]
                    $r2 = [Math]::Sqrt($f2 * $f2 + $g2 * $g2)
                    $e[$i4 + 1] = $r2
                    if ($r2 -eq 0) { $values[$i4 + 1] = $values[$i4 + 1] - $p; $e[$m] = 0; $early = $true; break }
                    $s2 = $f2 / $r2
                    $c2 = $g2 / $r2
                    $g2 = $values[$i4 + 1] - $p
                    $r2 = ($values[$i4] - $g2) * $s2 + 2.0 * $c2 * $b2
                    $p = $s2 * $r2
                    $values[$i4 + 1] = $g2 + $p
                    $g2 = $c2 * $r2 - $b2
                    [int] $ra = $i4 * $n
                    [int] $rb = $ra + $n
                    for ([int] $k7 = 0; $k7 -lt $n; $k7++) { [double] $x = $r[$rb + $k7]; [double] $y = $r[$ra + $k7]; $r[$rb + $k7] = $s2 * $y + $c2 * $x; $r[$ra + $k7] = $c2 * $y - $s2 * $x }
                }
                if ($early) { continue }
                $values[$l2] = $values[$l2] - $p
                $e[$l2] = $g2
                $e[$m] = 0
            }
        }
        [int[]] $order = [int[]]::new($n)
        [double[]] $key = [double[]]::new($n)
        for ([int] $i5 = 0; $i5 -lt $n; $i5++) { $order[$i5] = $i5; $key[$i5] = -$values[$i5] }
        [Array]::Sort[double, int]($key, $order)
        [double[]] $sorted = [double[]]::new($n * $n)
        for ([int] $i6 = 0; $i6 -lt $n; $i6++) { [Array]::Copy($r, $order[$i6] * $n, $sorted, $i6 * $n, $n); $values[$i6] = -$key[$i6] }
        return $sorted
    }

    # x in A x = b for a symmetric positive matrix and many right sides, rows of b by columns sides. A and b are used up.
    static [void] Solve([double[]] $a, [int] $n, [double[]] $b, [int] $sides) {
        [int] $lanes = [System.Numerics.Vector[double]]::Count
        for ([int] $j = 0; $j -lt $n; $j++) {
            [double] $pivot = $a[$j * $n + $j]
            if ($pivot -le 0) { throw [ArgumentException]::new('The matrix is not positive.') }
            for ([int] $i = $j + 1; $i -lt $n; $i++) {
                [double] $f = $a[$j * $n + $i] / $pivot
                if ($f -eq 0) { continue }
                [System.Numerics.Vector[double]] $v = [System.Numerics.Vector[double]]::new($f)
                [int] $k = $i
                for (; $k -le $n - $lanes; $k += $lanes) { [System.Numerics.Vector[double]] $z = [System.Numerics.Vector[double]]::op_Subtraction([System.Numerics.Vector[double]]::new($a, $i * $n + $k), [System.Numerics.Vector[double]]::op_Multiply($v, [System.Numerics.Vector[double]]::new($a, $j * $n + $k))); $z.CopyTo($a, $i * $n + $k) }
                for (; $k -lt $n; $k++) { $a[$i * $n + $k] = $a[$i * $n + $k] - $f * $a[$j * $n + $k] }
                [int] $s = 0
                for (; $s -le $sides - $lanes; $s += $lanes) { [System.Numerics.Vector[double]] $q = [System.Numerics.Vector[double]]::op_Subtraction([System.Numerics.Vector[double]]::new($b, $i * $sides + $s), [System.Numerics.Vector[double]]::op_Multiply($v, [System.Numerics.Vector[double]]::new($b, $j * $sides + $s))); $q.CopyTo($b, $i * $sides + $s) }
                for (; $s -lt $sides; $s++) { $b[$i * $sides + $s] = $b[$i * $sides + $s] - $f * $b[$j * $sides + $s] }
            }
        }
        for ([int] $r = $n - 1; $r -ge 0; $r--) {
            for ([int] $c = $r + 1; $c -lt $n; $c++) {
                [double] $w = $a[$r * $n + $c]
                if ($w -eq 0) { continue }
                for ([int] $t = 0; $t -lt $sides; $t++) { $b[$r * $sides + $t] = $b[$r * $sides + $t] - $w * $b[$c * $sides + $t] }
            }
            [double] $over = 1.0 / $a[$r * $n + $r]
            for ([int] $u = 0; $u -lt $sides; $u++) { $b[$r * $sides + $u] = $b[$r * $sides + $u] * $over }
        }
    }
}
