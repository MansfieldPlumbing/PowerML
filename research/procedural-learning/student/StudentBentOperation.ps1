# A window over inputs that are bent at zero, done in two shares. Below zero an input passes at one fifth, above zero whole.
# So every input is a fifth of its unbent value, plus four fifths of it where it is above zero. The unbent value is a sum of
# table rows times one number for its place, so the first share is table rows. The second reads only the columns above zero.
# Realized through PSC and admitted to Providence by identity and revision. It holds no coefficients.
# A change here needs a new revision that names this one as its predecessor.

[PscDefinitionRevision('c47e1d92-0b6f-4a35-8d1e-7a90f3b25501', 'e2a85f07-94d3-4c68-b1fa-60c9d7e45501')]
class StudentBentOperation {
    # Scales and shifts each place's 512 sums. Keeps its scale, and four fifths of every value above zero with its column.
    static [void] Bend([float[]] $values, [int] $count, [float[]] $gain, [float[]] $shift, [float[]] $scales, [int[]] $columns, [float[]] $above, [int[]] $held) {
        for ([int] $t = 0; $t -lt $count; $t++) {
            [int] $at = 512 * ($t + 2)
            [float] $mean = 0
            for ([int] $c = 0; $c -lt 512; $c++) { $mean = $mean + $values[$at + $c] }
            $mean = $mean / 512
            [float] $variance = 0
            for ([int] $d = 0; $d -lt 512; $d++) { [float] $e = $values[$at + $d] - $mean; $variance = $variance + $e * $e }
            [float] $scale = 1.0 / [MathF]::Sqrt($variance / 512 + 0.00001)
            $scales[$t] = $scale
            [int] $n = 512 * $t
            for ([int] $k = 0; $k -lt 512; $k++) {
                [float] $v = ($values[$at + $k] - $mean) * $scale * $gain[$k] + $shift[$k]
                if ($v -gt 0) { $columns[$n] = $k; $above[$n] = $v * 0.8; $n++ }
            }
            $held[$t] = $n - 512 * $t
        }
    }

    # The straight share. table: place read, place of the symbol, symbol, output. The target is width numbers for each token.
    static [void] Straight([float[]] $table, [float[]] $steady, [float[]] $bias, [int[]] $rows, [int] $symbols, [int] $width, [float[]] $scales, [float[]] $target) {
        [int] $count = $rows.Length
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [float[]] $sum = [float[]]::new($width)
        for ([int] $t = 0; $t -lt $count; $t++) {
            [int] $to = $width * $t
            [Array]::Copy($bias, 0, $target, $to, $width)
            for ([int] $k = 0; $k -lt 5; $k++) {
                [int] $p = $t + $k - 2
                if ($p -lt 0 -or $p -ge $count) { continue }
                [Array]::Clear($sum, 0, $width)
                for ([int] $j = 0; $j -lt 5; $j++) {
                    [int] $s = $p + $j - 2
                    if ($s -lt 0 -or $s -ge $count) { continue }
                    [int] $from = $width * ((5 * $k + $j) * $symbols + $rows[$s])
                    for ([int] $c = 0; $c -lt $width; $c += $lane) {
                        [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($sum, $c), [System.Numerics.Vector[float]]::new($table, $from + $c))
                        $v.CopyTo($sum, $c)
                    }
                }
                [System.Numerics.Vector[float]] $scale = [System.Numerics.Vector[float]]::new($scales[$p])
                for ([int] $d = 0; $d -lt $width; $d += $lane) {
                    [System.Numerics.Vector[float]] $z = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::op_Multiply([System.Numerics.Vector[float]]::new($sum, $d), $scale), [System.Numerics.Vector[float]]::new($steady, $width * $k + $d))
                    $z = [System.Numerics.Vector[float]]::op_Addition($z, [System.Numerics.Vector[float]]::new($target, $to + $d))
                    $z.CopyTo($target, $to + $d)
                }
            }
        }
    }

    # Every column of every token, for a product that skips none.
    static [int[]] Every([int] $inputs, [int] $count) {
        [int[]] $columns = [int[]]::new($inputs * $count)
        for ([int] $i = 0; $i -lt $columns.Length; $i++) { $columns[$i] = $i % $inputs }
        return $columns
    }

    # Adds the products of the columns held. A token reads places tokens around it, with inputs columns in each.
    # weights: blocks of eight lanes of outputs, then the columns of each place, then the outputs of the block.
    static [void] Press([float[]] $weights, [int] $width, [int] $places, [int] $inputs, [int] $count, [int[]] $columns, [float[]] $values, [int[]] $held, [float[]] $target, [int] $at) {
        [int] $lane = [System.Numerics.Vector[float]]::Count
        [int] $block = 8 * $lane
        for ([int] $first = 0; $first -lt $width; $first += $block) {
            for ([int] $t = 0; $t -lt $count; $t++) {
                [int] $to = $at + $width * $t + $first
                [System.Numerics.Vector[float]] $a = [System.Numerics.Vector[float]]::new($target, $to)
                [System.Numerics.Vector[float]] $b = [System.Numerics.Vector[float]]::new($target, $to + $lane)
                [System.Numerics.Vector[float]] $c = [System.Numerics.Vector[float]]::new($target, $to + 2 * $lane)
                [System.Numerics.Vector[float]] $d = [System.Numerics.Vector[float]]::new($target, $to + 3 * $lane)
                [System.Numerics.Vector[float]] $e = [System.Numerics.Vector[float]]::new($target, $to + 4 * $lane)
                [System.Numerics.Vector[float]] $f = [System.Numerics.Vector[float]]::new($target, $to + 5 * $lane)
                [System.Numerics.Vector[float]] $g = [System.Numerics.Vector[float]]::new($target, $to + 6 * $lane)
                [System.Numerics.Vector[float]] $h = [System.Numerics.Vector[float]]::new($target, $to + 7 * $lane)
                for ([int] $k = 0; $k -lt $places; $k++) {
                    [int] $p = $t + $k - [int](($places - 1) / 2)
                    if ($p -lt 0 -or $p -ge $count) { continue }
                    [int] $base = $places * $inputs * $first + $inputs * $block * $k
                    [int] $end = $inputs * $p + $held[$p]
                    for ([int] $i = $inputs * $p; $i -lt $end; $i++) {
                        [int] $w = $base + $block * $columns[$i]
                        [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($values[$i])
                        $a = [System.Numerics.Vector[float]]::op_Addition($a, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w)))
                        $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + $lane)))
                        $c = [System.Numerics.Vector[float]]::op_Addition($c, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + 2 * $lane)))
                        $d = [System.Numerics.Vector[float]]::op_Addition($d, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + 3 * $lane)))
                        $e = [System.Numerics.Vector[float]]::op_Addition($e, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + 4 * $lane)))
                        $f = [System.Numerics.Vector[float]]::op_Addition($f, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + 5 * $lane)))
                        $g = [System.Numerics.Vector[float]]::op_Addition($g, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + 6 * $lane)))
                        $h = [System.Numerics.Vector[float]]::op_Addition($h, [System.Numerics.Vector[float]]::op_Multiply($v, [System.Numerics.Vector[float]]::new($weights, $w + 7 * $lane)))
                    }
                }
                $a.CopyTo($target, $to)
                $b.CopyTo($target, $to + $lane)
                $c.CopyTo($target, $to + 2 * $lane)
                $d.CopyTo($target, $to + 3 * $lane)
                $e.CopyTo($target, $to + 4 * $lane)
                $f.CopyTo($target, $to + 5 * $lane)
                $g.CopyTo($target, $to + 6 * $lane)
                $h.CopyTo($target, $to + 7 * $lane)
            }
        }
    }
}
