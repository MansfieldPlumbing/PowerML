# The 512 numbers per phone that Kokoro's text encoder makes, as a composition whose parts can be exchanged.
# Realized through PSC and admitted to Providence by identity and revision. It holds no coefficients.
# Everything is token major. Width 512 in and out: three five-token windows, each normalized over its
# channels and bent at zero, then one recurrence in each direction of 256 cells.
# A change here needs a new revision that names this one as its predecessor.

[PscDefinitionRevision('2b7d90e4-5a3c-4c1f-8e62-91f0b6ad7701', '6f1c3a58-0d9e-4b27-a7f4-3ce85d1b0001')]
class StudentTextOperation {
    # target[at + r] += weights[r, *] . source[from ..]
    static [void] Project([float[]] $weights, [int] $first, [int] $rows, [int] $columns, [float[]] $source, [int] $from, [float[]] $target, [int] $at) {
        [int] $width = [System.Numerics.Vector[float]]::Count
        [int] $end = $columns - $columns % (4 * $width)
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [int] $w = $first + $r * $columns
            [System.Numerics.Vector[float]] $a = [System.Numerics.Vector[float]]::Zero
            [System.Numerics.Vector[float]] $b = $a
            [System.Numerics.Vector[float]] $c = $a
            [System.Numerics.Vector[float]] $d = $a
            for ([int] $i = 0; $i -lt $end; $i += 4 * $width) {
                $a = [System.Numerics.Vector[float]]::op_Addition($a, [System.Numerics.Vector[float]]::op_Multiply([System.Numerics.Vector[float]]::new($weights, $w + $i), [System.Numerics.Vector[float]]::new($source, $from + $i)))
                $b = [System.Numerics.Vector[float]]::op_Addition($b, [System.Numerics.Vector[float]]::op_Multiply([System.Numerics.Vector[float]]::new($weights, $w + $i + $width), [System.Numerics.Vector[float]]::new($source, $from + $i + $width)))
                $c = [System.Numerics.Vector[float]]::op_Addition($c, [System.Numerics.Vector[float]]::op_Multiply([System.Numerics.Vector[float]]::new($weights, $w + $i + 2 * $width), [System.Numerics.Vector[float]]::new($source, $from + $i + 2 * $width)))
                $d = [System.Numerics.Vector[float]]::op_Addition($d, [System.Numerics.Vector[float]]::op_Multiply([System.Numerics.Vector[float]]::new($weights, $w + $i + 3 * $width), [System.Numerics.Vector[float]]::new($source, $from + $i + 3 * $width)))
            }
            $a = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::op_Addition($a, $b), [System.Numerics.Vector[float]]::op_Addition($c, $d))
            [float] $sum = [System.Numerics.Vector]::Dot($a, [System.Numerics.Vector[float]]::One)
            for ([int] $j = $end; $j -lt $columns; $j++) { $sum = $sum + $weights[$w + $j] * $source[$from + $j] }
            $target[$at + $r] = $target[$at + $r] + $sum
        }
    }

    # Direct when rank is 0. Otherwise the source is first reduced to rank numbers: weights holds the reducer, then the expander.
    static [void] Pass([float[]] $weights, [int] $rank, [int] $rows, [int] $columns, [float[]] $source, [int] $from, [float[]] $target, [int] $at, [float[]] $middle) {
        if ($rank -eq 0) { [StudentTextOperation]::Project($weights, 0, $rows, $columns, $source, $from, $target, $at); return }
        for ([int] $k = 0; $k -lt $rank; $k++) { $middle[$k] = 0 }
        [StudentTextOperation]::Project($weights, 0, $rank, $columns, $source, $from, $middle, 0)
        [StudentTextOperation]::Project($weights, $rank * $columns, $rows, $rank, $middle, 0, $target, $at)
    }

    static [void] Bend([float[]] $values, [int] $at, [int] $width, [float[]] $gain, [float[]] $shift, [int] $from) {
        [float] $mean = 0
        for ([int] $c = 0; $c -lt $width; $c++) { $mean = $mean + $values[$at + $c] }
        $mean = $mean / $width
        [float] $variance = 0
        for ([int] $d = 0; $d -lt $width; $d++) { [float] $e = $values[$at + $d] - $mean; $variance = $variance + $e * $e }
        [float] $scale = 1.0 / [MathF]::Sqrt($variance / $width + 0.00001)
        for ([int] $k = 0; $k -lt $width; $k++) {
            [float] $v = ($values[$at + $k] - $mean) * $scale * $gain[$from + $k] + $shift[$from + $k]
            if ($v -lt 0) { $v = $v * 0.2 }
            $values[$at + $k] = $v
        }
    }

    # One window layer over a padded source: two empty tokens on each side.
    static [float[]] Window([float[]] $source, [int] $count, [float[]] $weights, [int] $rank, [float[]] $bias, [int] $layer) {
        [float[]] $target = [float[]]::new(512 * ($count + 4))
        [float[]] $middle = [float[]]::new([Math]::Max(1, $rank))
        for ([int] $t = 0; $t -lt $count; $t++) {
            [Array]::Copy($bias, 512 * $layer, $target, 512 * ($t + 2), 512)
            [StudentTextOperation]::Pass($weights, $rank, 512, 2560, $source, 512 * $t, $target, 512 * ($t + 2), $middle)
        }
        return $target
    }

    static [void] Normalize([float[]] $values, [int] $count, [float[]] $gain, [float[]] $shift, [int] $layer) {
        for ([int] $t = 0; $t -lt $count; $t++) { [StudentTextOperation]::Bend($values, 512 * ($t + 2), 512, $gain, $shift, 512 * $layer) }
    }

    # The first window reads only which symbol stands where, so its products are five rows of a table, added.
    static [float[]] Look([int[]] $rows, [float[]] $table, [int] $symbols) {
        [int] $count = $rows.Length
        [int] $width = [System.Numerics.Vector[float]]::Count
        [float[]] $target = [float[]]::new(512 * ($count + 4))
        for ([int] $t = 0; $t -lt $count; $t++) {
            for ([int] $tap = 0; $tap -lt 5; $tap++) {
                [int] $at = $t + $tap - 2
                if ($at -lt 0 -or $at -ge $count) { continue }
                [int] $from = 512 * ($tap * $symbols + $rows[$at])
                [int] $to = 512 * ($t + 2)
                for ([int] $c = 0; $c -lt 512; $c += $width) {
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::op_Addition([System.Numerics.Vector[float]]::new($target, $to + $c), [System.Numerics.Vector[float]]::new($table, $from + $c))
                    $v.CopyTo($target, $to + $c)
                }
            }
        }
        return $target
    }

    # One direction. The gates read the token's 512 numbers and the 256 cells' last outputs side by side. trace, when it
    # has room, keeps the 1,024 gate sums of each token and the outputs each step began with.
    static [void] Recur([float[]] $source, [int] $count, [float[]] $weights, [int] $rank, [float[]] $bias, [int] $direction, [float[]] $output, [float[]] $trace, [float[]] $before) {
        [float[]] $gates = [float[]]::new(1024)
        [float[]] $inputs = [float[]]::new(768)
        [float[]] $cell = [float[]]::new(256)
        [float[]] $middle = [float[]]::new([Math]::Max(1, $rank))
        for ([int] $step = 0; $step -lt $count; $step++) {
            [int] $t = $step
            if ($direction -eq 1) { $t = $count - 1 - $step }
            [Array]::Copy($source, 512 * ($t + 2), $inputs, 0, 512)
            [Array]::Copy($bias, 1024 * $direction, $gates, 0, 1024)
            [StudentTextOperation]::Pass($weights, $rank, 1024, 768, $inputs, 0, $gates, 0, $middle)
            if ($trace.Length -gt 0) { [Array]::Copy($gates, 0, $trace, 1024 * $t, 1024); [Array]::Copy($inputs, 512, $before, 256 * $t, 256) }
            for ([int] $c = 0; $c -lt 256; $c++) {
                [float] $in = 1.0 / (1.0 + [MathF]::Exp(-$gates[$c]))
                [float] $keep = 1.0 / (1.0 + [MathF]::Exp(-$gates[256 + $c]))
                [float] $out = 1.0 / (1.0 + [MathF]::Exp(-$gates[768 + $c]))
                $cell[$c] = $keep * $cell[$c] + $in * [MathF]::Tanh($gates[512 + $c])
                [float] $h = $out * [MathF]::Tanh($cell[$c])
                $inputs[512 + $c] = $h
                $output[512 * $t + 256 * $direction + $c] = $h
            }
        }
    }

    # Half precision as stored, in little-endian pairs. Finite values only. PSC does not yet convert System.Half.
    static [float[]] Widen([byte[]] $bytes, [int] $first, [int] $count) {
        [float[]] $values = [float[]]::new($count)
        for ([int] $i = 0; $i -lt $count; $i++) {
            [int] $low = $bytes[$first + 2 * $i]
            [int] $high = $bytes[$first + 2 * $i + 1]
            [int] $rest = ($high -band 127) * 256 + $low
            [float] $v = 0
            if ($rest -ge 1024) { $v = [System.BitConverter]::Int32BitsToSingle(($rest + 114688) * 8192) } else { $v = $rest * 5.9604644775390625E-08 }
            if ($high -ge 128) { $v = -$v }
            $values[$i] = $v
        }
        return $values
    }
}
