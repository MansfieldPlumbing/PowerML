#requires -Version 7.7
# Chatterbox Turbo's two stages before the vocoder, in 32-bit floating point on a PC's processor: text to speech tokens
# (ChatterboxTokens) and speech tokens to the mel (ChatterboxMel). Compiled by PSC. Written from the shapes and the order of
# steps of Chatterbox's own code (MIT); none of its text is here.
#
# Every tensor is rows (positions or frames) by channels. A convolution over time is then one more matrix: the frames that it
# reaches lie side by side, so they are one long row. Threads run the same steps side by side, each on its own share, and wait
# for each other between steps.

# A matrix with its offsets, in panels of 32 outputs: for each panel, each input's 32 weights together.
class ChatterboxMatrix {
    [int] $Inputs
    [int] $Outputs
    [int] $Wide          # Outputs up to the next 32: the room that a row of results takes
    [float[]] $Panels
    [float[]] $Bias

    # From outputs by inputs by taps, or, Turned, from inputs by outputs. The taps' inputs follow each other, first tap first.
    static [ChatterboxMatrix] Create([float[]] $weight, [float[]] $offsets, [int] $made, [int] $taps, [bool] $turned) {
        [ChatterboxMatrix] $m = [ChatterboxMatrix]::new()
        $m.Outputs = $made
        $m.Inputs = [int]($weight.Length / $made)
        [int] $count = ($made + 31) -shr 5
        $m.Wide = 32 * $count
        $m.Panels = [float[]]::new($m.Wide * $m.Inputs)
        $m.Bias = [float[]]::new($m.Wide)
        if ($offsets.Length -gt 0) { [Array]::Copy($offsets, 0, $m.Bias, 0, $made) }
        [int] $channels = [int]($m.Inputs / $taps)
        for ([int] $o = 0; $o -lt $made; $o++) {
            [int] $to = ($o -shr 5) * 32 * $m.Inputs + ($o -band 31)
            for ([int] $k = 0; $k -lt $taps; $k++) {
                for ([int] $c = 0; $c -lt $channels; $c++) {
                    [int] $i = $k * $channels + $c
                    if ($turned) { $m.Panels[$to + 32 * $i] = $weight[$i * $made + $o] } else { $m.Panels[$to + 32 * $i] = $weight[($o * $channels + $c) * $taps + $k] }
                }
            }
        }
        return $m
    }
}

class ChatterboxMath {
    # Six rows, or one, by a panel of 32 outputs.
    static [void] Six([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $columns, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a4 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b4 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a5 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b5 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i)
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i + 16)
            [System.Runtime.Intrinsics.Vector512[float]] $x0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 0 * $step + $i])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $v, $b0)
            [System.Runtime.Intrinsics.Vector512[float]] $x1 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 1 * $step + $i])
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x1, $u, $a1)
            $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x1, $v, $b1)
            [System.Runtime.Intrinsics.Vector512[float]] $x2 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 2 * $step + $i])
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x2, $u, $a2)
            $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x2, $v, $b2)
            [System.Runtime.Intrinsics.Vector512[float]] $x3 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 3 * $step + $i])
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x3, $u, $a3)
            $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x3, $v, $b3)
            [System.Runtime.Intrinsics.Vector512[float]] $x4 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 4 * $step + $i])
            $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x4, $u, $a4)
            $b4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x4, $v, $b4)
            [System.Runtime.Intrinsics.Vector512[float]] $x5 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 5 * $step + $i])
            $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x5, $u, $a5)
            $b5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x5, $v, $b5)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a0, $c), $y, $to + 0 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b0, $d), $y, $to + 0 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a1, $c), $y, $to + 1 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b1, $d), $y, $to + 1 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a2, $c), $y, $to + 2 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b2, $d), $y, $to + 2 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a3, $c), $y, $to + 3 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b3, $d), $y, $to + 3 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a4, $c), $y, $to + 4 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b4, $d), $y, $to + 4 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a5, $c), $y, $to + 5 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b5, $d), $y, $to + 5 * $wide + 16)
    }
    static [void] Single([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $columns, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i)
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i + 16)
            [System.Runtime.Intrinsics.Vector512[float]] $x0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 0 * $step + $i])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $v, $b0)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a0, $c), $y, $to + 0 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b0, $d), $y, $to + 0 * $wide + 16)
    }
    # One row by four panels: what each new token costs.
    static [void] Four([float[]] $x, [int] $at, [float[]] $w, [int] $from, [int] $size, [int] $columns, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $i])
            [int] $j = $from + 32 * $i
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 0 * $size + 0), $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 0 * $size + 16), $b0)
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 1 * $size + 0), $a1)
            $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 1 * $size + 16), $b1)
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 2 * $size + 0), $a2)
            $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 2 * $size + 16), $b2)
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 3 * $size + 0), $a3)
            $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u, [System.Runtime.Intrinsics.Vector512]::Create($w, $j + 3 * $size + 16), $b3)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a0, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 0)), $y, $to + 0)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b0, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a1, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b1, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a2, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 64)), $y, $to + 64)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b2, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 80)), $y, $to + 80)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a3, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 96)), $y, $to + 96)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($b3, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 112)), $y, $to + 112)
    }

    # Rows from $x, $step apart, by a matrix, to rows of $y that are $m.Wide apart. Panels $first up to $last only.
    static [void] Times([float[]] $x, [int] $at, [int] $step, [int] $rows, [ChatterboxMatrix] $m, [float[]] $y, [int] $to, [int] $first, [int] $last) {
        [int] $size = 32 * $m.Inputs
        [int] $r = 0
        for (; $r + 6 -le $rows; $r += 6) {
            for ([int] $p = $first; $p -lt $last; $p++) { [ChatterboxMath]::Six($x, $at + $r * $step, $step, $m.Panels, $p * $size, $m.Inputs, $m.Bias, 32 * $p, $y, $to + $r * $m.Wide + 32 * $p, $m.Wide) }
        }
        for (; $r -lt $rows; $r++) {
            [int] $q = $first
            for (; $q + 4 -le $last; $q += 4) { [ChatterboxMath]::Four($x, $at + $r * $step, $m.Panels, $q * $size, $size, $m.Inputs, $m.Bias, 32 * $q, $y, $to + $r * $m.Wide + 32 * $q) }
            for (; $q -lt $last; $q++) { [ChatterboxMath]::Single($x, $at + $r * $step, $step, $m.Panels, $q * $size, $m.Inputs, $m.Bias, 32 * $q, $y, $to + $r * $m.Wide + 32 * $q, $m.Wide) }
        }
    }

    # s[j] += q . k[j], for $count keys of 64 numbers.
    static [void] Dots([float[]] $q, [int] $at, [float[]] $keys, [int] $from, [int] $count, [float[]] $s) {
        [System.Runtime.Intrinsics.Vector512[float]] $q0 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at)
        [System.Runtime.Intrinsics.Vector512[float]] $q1 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at + 16)
        [System.Runtime.Intrinsics.Vector512[float]] $q2 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at + 32)
        [System.Runtime.Intrinsics.Vector512[float]] $q3 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at + 48)
        for ([int] $j = 0; $j -lt $count; $j++) {
            [int] $k = $from + 64 * $j
            [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512]::Multiply($q0, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k))
            [System.Runtime.Intrinsics.Vector512[float]] $b = [System.Runtime.Intrinsics.Vector512]::Multiply($q1, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k + 16))
            $a = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($q2, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k + 32), $a)
            $b = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($q3, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k + 48), $b)
            $s[$j] = [float]($s[$j] + [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Add($a, $b)))
        }
    }

    # y = the values, 64 numbers each, by their shares.
    static [void] Gather([float[]] $shares, [float[]] $values, [int] $from, [int] $count, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $j = 0; $j -lt $count; $j++) {
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create($shares[$j])
            [int] $k = $from + 64 * $j
            $a = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k), $a)
            $b = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k + 16), $b)
            $c = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k + 32), $c)
            $d = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k + 48), $d)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a, $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b, $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c, $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($d, $y, $to + 48)
    }

    # Scores, an eighth of them, to shares that add up to one. $s has room up to the next 16.
    static [void] Softmax([float[]] $s, [int] $count, [float] $scale) {
        [float] $top = [float]::NegativeInfinity
        for ([int] $j = 0; $j -lt $count; $j++) { $top = [MathF]::Max($top, $s[$j]) }
        for ([int] $j = $count; ($j -band 15) -ne 0; $j++) { $s[$j] = [float]::NegativeInfinity }
        [System.Runtime.Intrinsics.Vector512[float]] $t = [System.Runtime.Intrinsics.Vector512]::Create($top)
        [System.Runtime.Intrinsics.Vector512[float]] $f = [System.Runtime.Intrinsics.Vector512]::Create($scale)
        [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $j = 0; $j -lt $count; $j += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $e = [System.Runtime.Intrinsics.Vector512]::Exp([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($s, $j), $t), $f))
            $sum = [System.Runtime.Intrinsics.Vector512]::Add($sum, $e)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($e, $s, $j)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create([float]([float]1 / [System.Runtime.Intrinsics.Vector512]::Sum($sum)))
        for ([int] $j = 0; $j -lt $count; $j += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($s, $j), $g), $s, $j) }
    }

    # Rows with mean 0 and variance 1, times a gain and plus an offset for each channel. $numbers is the gains, then the offsets.
    static [void] Norm([float[]] $x, [int] $at, [int] $rows, [int] $channels, [float[]] $numbers, [double] $least, [float[]] $y, [int] $to) {
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [int] $i = $at + $r * $channels
            [int] $o = $to + $r * $channels
            [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $c = 0; $c -lt $channels; $c += 16) { $sum = [System.Runtime.Intrinsics.Vector512]::Add($sum, [System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c)) }
            [float] $mean = [float]([System.Runtime.Intrinsics.Vector512]::Sum($sum) / [float]$channels)
            [System.Runtime.Intrinsics.Vector512[float]] $m = [System.Runtime.Intrinsics.Vector512]::Create($mean)
            $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $c = 0; $c -lt $channels; $c += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c), $m)
                $sum = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($d, $d, $sum)
            }
            [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create([float]([double]1 / [Math]::Sqrt([double][System.Runtime.Intrinsics.Vector512]::Sum($sum) / [double]$channels + $least)))
            for ([int] $c = 0; $c -lt $channels; $c += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $z = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c), $m), $g)
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($z, [System.Runtime.Intrinsics.Vector512]::Create($numbers, $c), [System.Runtime.Intrinsics.Vector512]::Create($numbers, $channels + $c)), $y, $o + $c)
            }
        }
    }

    static [void] Add([float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $count) {
        for ([int] $c = 0; $c -lt $count; $c += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $c), [System.Runtime.Intrinsics.Vector512]::Create($y, $to + $c)), $y, $to + $c) }
    }

    # GELU by its tanh form, as GPT-2 has it.
    static [void] GeluTanh([float[]] $x, [int] $at, [int] $count) {
        for ([int] $i = $at; $i -lt $at + $count; $i++) {
            [float] $v = $x[$i]
            $x[$i] = [float]([float]0.5 * $v * ([float]1 + [MathF]::Tanh([float]([float]0.7978845608028654 * ($v + [float]0.044715 * $v * $v * $v)))))
        }
    }
    # The error function, by its series near zero and by a continued fraction beyond.
    static [double] Erf([double] $x) {
        [double] $a = [Math]::Abs($x)
        if ($a -ge [double]6) { return [double][Math]::Sign($x) }
        [double] $q = $a * $a
        if ($a -lt [double]2.5) {
            [double] $term = $a
            [double] $sum = $a
            for ([int] $n = 1; $n -lt 60; $n++) {
                $term = -$term * $q / [double]$n
                [double] $more = $term / [double](2 * $n + 1)
                $sum += $more
                if ([Math]::Abs($more) -lt [double]1e-17) { break }
            }
            return [double][Math]::Sign($x) * $sum * [double]1.1283791670955126
        }
        [double] $f = $a
        for ([int] $n = 40; $n -gt 0; $n--) { $f = $a + [double]$n / [double]2 / $f }
        return [double][Math]::Sign($x) * ([double]1 - [Math]::Exp(-$q) * [double]0.5641895835477563 / $f)
    }
    # The normal distribution's part below x, at every 1/512 from -8 to 8: value and rise. A curve through both is within 1e-12 of it.
    static [double[]] BellTable() {
        [double[]] $t = [double[]]::new(2 * 8194)
        for ([int] $n = 0; $n -lt 8194; $n++) {
            [double] $v = [double]($n - 4096) / [double]512
            $t[2 * $n] = [double]0.5 * ([double]1 + [ChatterboxMath]::Erf($v * [double]0.7071067811865476))
            $t[2 * $n + 1] = [double]0.3989422804014327 * [Math]::Exp([double]-0.5 * $v * $v) / [double]512
        }
        return $t
    }
    # GELU itself: x times the part of the normal distribution below x.
    static [void] Gelu([float[]] $x, [int] $at, [int] $count, [double[]] $bell) {
        for ([int] $i = $at; $i -lt $at + $count; $i++) {
            [double] $v = [double]$x[$i]
            if ($v -ge [double]8) { continue }
            if ($v -le [double]-8) { $x[$i] = [float]0; continue }
            [double] $place = ($v + [double]8) * [double]512
            [int] $n = [int][Math]::Floor($place)
            [double] $f = $place - [double]$n
            [double] $a = $bell[2 * $n]
            [double] $b = $bell[2 * $n + 2]
            [double] $ra = $bell[2 * $n + 1]
            [double] $rb = $bell[2 * $n + 3]
            [double] $s = [double]3 * ($b - $a) - [double]2 * $ra - $rb
            [double] $c = [double]2 * ($a - $b) + $ra + $rb
            $x[$i] = [float]($v * ($a + $f * ($ra + $f * ($s + $f * $c))))
        }
    }
    static [void] Mish([float[]] $x, [int] $at, [int] $count) {
        for ([int] $i = $at; $i -lt $at + $count; $i++) {
            [double] $v = [double]$x[$i]
            [double] $soft = $v
            if ($v -lt [double]40) { $soft = [Math]::Log([double]1 + [Math]::Exp($v)) }
            $x[$i] = [float]($v * [Math]::Tanh($soft))
        }
    }
    # How far a's difference from b is below b, in decibels: for checks.
    static [double] Match([float[]] $a, [float[]] $b) {
        if ($a.Length -ne $b.Length) { throw [ArgumentException]::new('Not as many numbers.') }
        [double] $signal = 0
        [double] $off = [double]1e-300
        for ([int] $i = 0; $i -lt $a.Length; $i++) {
            [double] $d = [double]$a[$i] - [double]$b[$i]
            $off += $d * $d
            $signal += [double]$b[$i] * [double]$b[$i]
        }
        return [double]10 * [Math]::Log10($signal / $off)
    }
    static [void] Silu([float[]] $x, [int] $at, [int] $count) {
        for ([int] $i = $at; $i -lt $at + $count; $i++) { [float] $v = $x[$i]; $x[$i] = [float]($v / ([float]1 + [MathF]::Exp(-$v))) }
    }
}

# Text to speech tokens: a GPT-2 of 24 layers, 1,024 channels and 16 heads. It reads the voice, the voice's own tokens, the
# text and a start, and then says one token of speech after another, 25 a second.
class ChatterboxTokens {
    [int] $Threads
    [System.Threading.Barrier] $Gate
    [ChatterboxMatrix[]] $Query      # queries, keys and values in one
    [ChatterboxMatrix[]] $Join
    [ChatterboxMatrix[]] $Widen
    [ChatterboxMatrix[]] $Narrow
    [float[][]] $NormOne
    [float[][]] $NormTwo
    [float[]] $NormEnd
    [ChatterboxMatrix] $Voice
    [ChatterboxMatrix] $Head
    [float[]] $SpeechTable
    [float[]] $TextTable
    [float[]] $Places

    # What to say, and how to choose.
    [float[]] $Speaker
    [int[]] $Prompt
    [int[]] $Text
    [float[]] $Draws         # one number from 0 up to 1 for each token that may be said
    [int[]] $Forced          # say these instead of choosing: for checks
    [float] $Temperature
    [int] $Top
    [double] $Mass
    [float] $Penalty

    # What came of it.
    [int[]] $Said
    [int] $Count             # tokens said, without the stop
    [bool] $Stopped          # it came to the stop itself
    [float[]] $AllLogits     # with Forced: every step's
    [float[]] $AllChances
    [float[]] $Hidden        # with Forced: the last layer's rows of what was read first

    [int] $Room
    [int] $Past
    [int] $Rows
    [bool] $Done
    [float[]] $X
    [float[]] $Normed
    [float[]] $Wide3
    [float[]] $Mixed
    [float[]] $Wide4
    [float[]] $Added
    [float[]] $Logits
    [float[]] $Chances
    [float[][]] $Keys
    [float[][]] $Values

    [void] Ready() {
        [int] $first = $this.Prompt.Length + $this.Text.Length + 2
        [int] $more = $this.Draws.Length
        if ($null -ne $this.Forced) { $more = $this.Forced.Length + 1 }
        $this.Room = $first + $more
        if (1024 * $this.Room -gt $this.Places.Length) { throw [ArgumentException]::new('More positions than the model has.') }
        $this.Said = [int[]]::new($more); $this.Count = 0; $this.Stopped = $false; $this.Done = $false; $this.Past = 0; $this.Rows = $first
        $this.X = [float[]]::new(1024 * $first); $this.Normed = [float[]]::new(1024 * $first); $this.Wide3 = [float[]]::new(3072 * $first)
        $this.Mixed = [float[]]::new(1024 * $first); $this.Wide4 = [float[]]::new(4096 * $first); $this.Added = [float[]]::new(1024 * $first)
        $this.Logits = [float[]]::new($this.Head.Wide); $this.Chances = [float[]]::new($this.Head.Outputs)
        $this.Keys = [float[][]]::new($this.Query.Length); $this.Values = [float[][]]::new($this.Query.Length)
        for ([int] $l = 0; $l -lt $this.Query.Length; $l++) { $this.Keys[$l] = [float[]]::new(1024 * $this.Room); $this.Values[$l] = [float[]]::new(1024 * $this.Room) }
        if ($null -ne $this.Forced) { $this.AllLogits = [float[]]::new($more * $this.Head.Outputs); $this.AllChances = [float[]]::new($more * $this.Head.Outputs) }
        # The voice, its tokens, the text, the start.
        [ChatterboxMath]::Times($this.Speaker, 0, 256, 1, $this.Voice, $this.X, 0, 0, 32)
        [int] $at = 1
        foreach ($t in $this.Prompt) { [Array]::Copy($this.SpeechTable, 1024 * $t, $this.X, 1024 * $at, 1024); $at++ }
        foreach ($t in $this.Text) { [Array]::Copy($this.TextTable, 1024 * $t, $this.X, 1024 * $at, 1024); $at++ }
        [Array]::Copy($this.SpeechTable, 1024 * 6561, $this.X, 1024 * $at, 1024)
        [ChatterboxMath]::Add($this.Places, 0, $this.X, 0, 1024 * $first)
        $this.Gate = [System.Threading.Barrier]::new($this.Threads)
    }

    # A matrix over the rows: rows are shared among the threads, or, when there are few, the matrix's panels are.
    [void] Apply([int] $me, [ChatterboxMatrix] $m, [float[]] $from, [int] $step, [float[]] $to, [int] $then) {
        [int] $all = $this.Rows
        [int] $low = 0
        [int] $high = $all
        [int] $first = 0
        [int] $last = $m.Wide -shr 5
        if ($all -ge 2 * $this.Threads) { $low = [int][Math]::Floor([double]$all * $me / $this.Threads); $high = [int][Math]::Floor([double]$all * ($me + 1) / $this.Threads) }
        else { [int] $wide = $last; $first = 4 * [int][Math]::Floor([double]$wide / 4 * $me / $this.Threads); if ($me + 1 -lt $this.Threads) { $last = 4 * [int][Math]::Floor([double]$wide / 4 * ($me + 1) / $this.Threads) } }
        [ChatterboxMath]::Times($from, $low * $step, $step, $high - $low, $m, $to, $low * $m.Wide, $first, $last)
        for ([int] $r = $low; $r -lt $high; $r++) {
            [int] $place = $r * $m.Wide + 32 * $first
            if ($then -eq 1) { [ChatterboxMath]::GeluTanh($to, $place, 32 * ($last - $first)) }
            if ($then -eq 2) { [ChatterboxMath]::Add($to, $place, $this.X, $place, 32 * ($last - $first)) }
        }
        $this.Gate.SignalAndWait()
    }

    [void] Level([int] $me, [float[]] $numbers) {
        [int] $low = [int][Math]::Floor([double]$this.Rows * $me / $this.Threads)
        [int] $high = [int][Math]::Floor([double]$this.Rows * ($me + 1) / $this.Threads)
        [ChatterboxMath]::Norm($this.X, 1024 * $low, $high - $low, 1024, $numbers, [double]0.00001, $this.Normed, 1024 * $low)
        $this.Gate.SignalAndWait()
    }

    [void] Attend([int] $me, [int] $layer, [float[]] $scores) {
        [float[]] $k = $this.Keys[$layer]
        [float[]] $v = $this.Values[$layer]
        [int] $low = [int][Math]::Floor([double]16 * $me / $this.Threads)
        [int] $high = [int][Math]::Floor([double]16 * ($me + 1) / $this.Threads)
        for ([int] $h = $low; $h -lt $high; $h++) {
            [int] $base = 64 * $this.Room * $h
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [Array]::Copy($this.Wide3, 3072 * $r + 1024 + 64 * $h, $k, $base + 64 * ($this.Past + $r), 64)
                [Array]::Copy($this.Wide3, 3072 * $r + 2048 + 64 * $h, $v, $base + 64 * ($this.Past + $r), 64)
            }
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [int] $seen = $this.Past + $r + 1
                [Array]::Clear($scores, 0, $seen)
                [ChatterboxMath]::Dots($this.Wide3, 3072 * $r + 64 * $h, $k, $base, $seen, $scores)
                [ChatterboxMath]::Softmax($scores, $seen, [float]0.125)
                [ChatterboxMath]::Gather($scores, $v, $base, $seen, $this.Mixed, 1024 * $r + 64 * $h)
            }
        }
        $this.Gate.SignalAndWait()
    }

    # One thread's way through: everything there is to read at first, then a row for each token.
    [void] Run([int] $me) {
        [float[]] $scores = [float[]]::new($this.Room + 16)
        while (!$this.Done) {
            for ([int] $l = 0; $l -lt $this.Query.Length; $l++) {
                $this.Level($me, $this.NormOne[$l])
                $this.Apply($me, $this.Query[$l], $this.Normed, 1024, $this.Wide3, 0)
                $this.Attend($me, $l, $scores)
                $this.Apply($me, $this.Join[$l], $this.Mixed, 1024, $this.Added, 2)
                $this.Level($me, $this.NormTwo[$l])
                $this.Apply($me, $this.Widen[$l], $this.Normed, 1024, $this.Wide4, 1)
                $this.Apply($me, $this.Narrow[$l], $this.Wide4, 4096, $this.Added, 2)
            }
            $this.Level($me, $this.NormEnd)
            if ($me -eq 0) {
                if ($null -ne $this.Forced -and $this.Past -eq 0) { $this.Hidden = [float[]]$this.Normed.Clone() }
                if ($this.Rows -gt 1) { [Array]::Copy($this.Normed, 1024 * ($this.Rows - 1), $this.Normed, 0, 1024) }
                $this.Past += $this.Rows
                $this.Rows = 1
            }
            $this.Gate.SignalAndWait()
            $this.Apply($me, $this.Head, $this.Normed, 1024, $this.Logits, 0)
            if ($me -eq 0) { $this.Next() }
            $this.Gate.SignalAndWait()
        }
    }

    # Chances from the logits: over the temperature, the likeliest Top, of those the likeliest that make up Mass, and what was
    # said before made less likely.
    [void] Weigh() {
        [int] $n = $this.Head.Outputs
        [float[]] $sorted = [float[]]::new($n)
        [int[]] $order = [int[]]::new($n)
        for ([int] $i = 0; $i -lt $n; $i++) { $sorted[$i] = [float](-($this.Logits[$i] / $this.Temperature)); $order[$i] = $i; $this.Chances[$i] = [float]0 }
        [Array]::Sort($sorted, $order)
        [int] $kept = [Math]::Min($this.Top, $n)
        while ($kept -lt $n -and $sorted[$kept] -eq $sorted[$kept - 1]) { $kept++ }
        [double] $sum = 0
        for ([int] $i = 0; $i -lt $kept; $i++) { $sum += [Math]::Exp([double]$sorted[0] - [double]$sorted[$i]) }
        [double] $below = 0
        [int] $last = $kept
        while ($last -gt 1) {
            $below += [Math]::Exp([double]$sorted[0] - [double]$sorted[$last - 1]) / $sum
            if ($below -gt [double]1 - $this.Mass) { break }
            $last--
        }
        [bool[]] $before = [bool[]]::new($n)
        if ($this.Count -eq 0) { $before[6561] = $true }
        for ([int] $i = 0; $i -lt $this.Count; $i++) { $before[$this.Said[$i]] = $true }
        [double] $most = [double]::NegativeInfinity
        for ([int] $i = 0; $i -lt $last; $i++) {
            [float] $v = [float](-$sorted[$i])
            if ($before[$order[$i]]) { if ($v -lt [float]0) { $v = [float]($v * $this.Penalty) } else { $v = [float]($v / $this.Penalty) } }
            $sorted[$i] = $v
            $most = [Math]::Max($most, [double]$v)
        }
        $sum = 0
        for ([int] $i = 0; $i -lt $last; $i++) { $sum += [Math]::Exp([double]$sorted[$i] - $most) }
        for ([int] $i = 0; $i -lt $last; $i++) { $this.Chances[$order[$i]] = [float]([Math]::Exp([double]$sorted[$i] - $most) / $sum) }
    }

    # Choose the token, and make it the next row.
    [void] Next() {
        [int] $n = $this.Head.Outputs
        $this.Weigh()
        [int] $token = 6562
        if ($null -ne $this.Forced) {
            [Array]::Copy($this.Logits, 0, $this.AllLogits, $n * $this.Count, $n)
            [Array]::Copy($this.Chances, 0, $this.AllChances, $n * $this.Count, $n)
            if ($this.Count -lt $this.Forced.Length) { $token = $this.Forced[$this.Count] }
        } else {
            [double] $left = [double]$this.Draws[$this.Count]
            for ([int] $i = 0; $i -lt $n; $i++) {
                if ($this.Chances[$i] -eq [float]0) { continue }
                $token = $i
                $left -= [double]$this.Chances[$i]
                if ($left -lt [double]0) { break }
            }
        }
        if ($token -eq 6562) { $this.Stopped = $true; $this.Done = $true; return }
        $this.Said[$this.Count] = $token
        $this.Count++
        if ($this.Count -eq $this.Said.Length) { $this.Done = $true; return }
        [Array]::Copy($this.SpeechTable, 1024 * $token, $this.X, 0, 1024)
        [ChatterboxMath]::Add($this.Places, 1024 * $this.Past, $this.X, 0, 1024)
    }
}

# One layer of attention and a feed forward, for either half of the mel stage.
class ChatterboxLayer {
    [ChatterboxMatrix] $Q
    [ChatterboxMatrix] $K
    [ChatterboxMatrix] $V
    [ChatterboxMatrix] $Place        # the first half's relative positions; $null in the second
    [ChatterboxMatrix] $Join
    [ChatterboxMatrix] $Widen
    [ChatterboxMatrix] $Narrow
    [float[]] $BiasU
    [float[]] $BiasV
    [float[]] $NormOne
    [float[]] $NormTwo
}

# Two causal convolutions of three frames with the time between them, and a straight way past.
class ChatterboxBlock {
    [ChatterboxMatrix] $One
    [ChatterboxMatrix] $Two
    [ChatterboxMatrix] $Past
    [ChatterboxMatrix] $Time
    [float[]] $NormOne
    [float[]] $NormTwo
    [ChatterboxLayer[]] $Layers
}

# Speech tokens to the mel: an encoder of 6 layers at 25 rows a second and 4 at 50, then a decoder of 14 blocks with 4 layers
# each, which goes from noise to the mel in two steps. The voice's own tokens and mel stand in front and are cut off at the end.
class ChatterboxMel {
    [int] $Threads
    [System.Threading.Barrier] $Gate
    [float[]] $TokenTable
    [ChatterboxMatrix] $Speaker
    [ChatterboxMatrix] $EnterOne
    [float[]] $EnterOneNorm
    [ChatterboxMatrix] $AheadOne
    [ChatterboxMatrix] $AheadTwo
    [ChatterboxLayer[]] $Slow
    [ChatterboxMatrix] $Double
    [ChatterboxMatrix] $EnterTwo
    [float[]] $EnterTwoNorm
    [ChatterboxLayer[]] $Fast
    [float[]] $EncoderNorm
    [ChatterboxMatrix] $ToMel
    [ChatterboxMatrix] $TimeOne
    [ChatterboxMatrix] $TimeTwo
    [ChatterboxMatrix] $TimeMix
    [ChatterboxBlock[]] $Blocks       # down, 12 in the middle, up
    [ChatterboxMatrix] $DownEnd
    [ChatterboxMatrix] $UpEnd
    [ChatterboxMatrix] $Final
    [float[]] $FinalNorm
    [ChatterboxMatrix] $Out

    [int[]] $PromptTokens
    [float[]] $PromptMel              # frames by 80
    [float[]] $Voice                  # 192 numbers
    [int[]] $Tokens
    [float[]] $Noise                  # frames by 80, the prompt's too

    [float[]] $Mel                    # frames by 80, the prompt's cut off
    [float[]] $Encoded                # for checks
    [float[]] $FirstBlock
    [float[]] $FirstStep
    [bool] $Keep

    [int] $T
    [float[]] $WorkA
    [float[]] $WorkB
    [float[]] $WorkC
    [float[]] $WorkD
    [float[]] $WorkE
    [float[]] $WorkF
    [float[]] $WorkG
    [float[]] $Skip
    [float[]] $Mu
    [float[]] $State
    [float[]] $VoiceRow
    [float[]] $Wave
    [float[]] $Shift
    [float[]] $Moment
    [double[]] $Bell

    # Every buffer has four blank rows in front: what a convolution finds before the first frame.
    [void] Ready() {
        [int] $both = $this.PromptTokens.Length + $this.Tokens.Length
        $this.T = 2 * $both
        if ($this.Noise.Length -ne 80 * $this.T -or $this.PromptMel.Length -ne 160 * $this.PromptTokens.Length) { throw [ArgumentException]::new('Noise and mel must be 80 numbers for each frame, two frames a token.') }
        [int] $room = ($this.T + 8)
        $this.WorkA = [float[]]::new(512 * $room); $this.WorkB = [float[]]::new(512 * $room); $this.WorkC = [float[]]::new(512 * $room); $this.WorkD = [float[]]::new(512 * $room)
        $this.WorkE = [float[]]::new(512 * $room); $this.WorkF = [float[]]::new(2048 * $room); $this.WorkG = [float[]]::new(1024 * $room); $this.Skip = [float[]]::new(256 * $room)
        $this.Mu = [float[]]::new(96 * $room); $this.State = [float[]]$this.Noise.Clone(); $this.VoiceRow = [float[]]::new(96); $this.Shift = [float[]]::new(256 * $this.Blocks.Length); $this.Moment = [float[]]::new(1024)
        $this.Bell = [ChatterboxMath]::BellTable()
        [double] $size = 0
        for ([int] $i = 0; $i -lt 192; $i++) { $size += [double]$this.Voice[$i] * [double]$this.Voice[$i] }
        [float[]] $unit = [float[]]::new(192)
        for ([int] $i = 0; $i -lt 192; $i++) { $unit[$i] = [float]([double]$this.Voice[$i] / [Math]::Max([Math]::Sqrt($size), [double]1e-12)) }
        [ChatterboxMath]::Times($unit, 0, 192, 1, $this.Speaker, $this.VoiceRow, 0, 0, 3)
        for ([int] $i = 0; $i -lt $both; $i++) {
            [int] $one = 0
            if ($i -lt $this.PromptTokens.Length) { $one = $this.PromptTokens[$i] } else { $one = $this.Tokens[$i - $this.PromptTokens.Length] }
            [Array]::Copy($this.TokenTable, 512 * $one, $this.WorkA, 512 * (4 + $i), 512)
        }
        $this.Gate = [System.Threading.Barrier]::new($this.Threads)
    }

    [int] Low([int] $me, [int] $count) { return [int][Math]::Floor([double]$count * $me / $this.Threads) }

    # $x and $y are buffers with four rows in front. $reach is how many frames the matrix sees, $ahead how many of those come after.
    [void] Apply([int] $me, [ChatterboxMatrix] $m, [float[]] $x, [int] $channels, [int] $reach, [int] $ahead, [float[]] $y, [int] $rows) {
        [int] $low = $this.Low($me, $rows)
        [int] $high = $this.Low($me + 1, $rows)
        [ChatterboxMath]::Times($x, $channels * (4 + $low - $reach + 1 + $ahead), $channels, $high - $low, $m, $y, $m.Wide * (4 + $low), 0, $m.Wide -shr 5)
    }

    # Linear, norm, and 22.6 times that: the way into either part of the encoder.
    [void] Enter([int] $me, [ChatterboxMatrix] $m, [float[]] $norm, [float[]] $x, [float[]] $y, [int] $rows) {
        [int] $low = $this.Low($me, $rows)
        [int] $count = $this.Low($me + 1, $rows) - $low
        $this.Apply($me, $m, $x, 512, 1, 0, $y, $rows)
        [ChatterboxMath]::Norm($y, 512 * (4 + $low), $count, 512, $norm, [double]0.00001, $y, 512 * (4 + $low))
        [float] $scale = [float][Math]::Sqrt([double]512)
        for ([int] $i = 512 * (4 + $low); $i -lt 512 * (4 + $low + $count); $i++) { $y[$i] = [float]($y[$i] * $scale) }
        $this.Gate.SignalAndWait()
    }

    # Sines and cosines of the distance from one row to another, from rows - 1 down to 1 - rows.
    [void] Distances([int] $rows) {
        $this.Wave = [float[]]::new(512 * (2 * $rows - 1))
        for ([int] $n = 0; $n -lt 2 * $rows - 1; $n++) {
            [float] $far = [float]($rows - 1 - $n)
            for ([int] $i = 0; $i -lt 256; $i++) {
                [float] $turn = [float]($far * [MathF]::Exp([float]([float](2 * $i) * [float](-[Math]::Log([double]10000) / [double]512))))
                $this.Wave[512 * $n + 2 * $i] = [MathF]::Sin($turn)
                $this.Wave[512 * $n + 2 * $i + 1] = [MathF]::Cos($turn)
            }
        }
    }

    # Attention of all rows to all rows and a feed forward, both added to $x. $size is 512 in the encoder and 256 in the decoder.
    [void] Layer([int] $me, [ChatterboxLayer] $l, [float[]] $x, [int] $size, [int] $rows, [float[]] $scores, [float[]] $turned) {
        [bool] $first = $null -ne $l.Place
        [double] $least = [double]0.00001
        if ($first) { $least = [double]1e-12 }
        [int] $low = $this.Low($me, $rows)
        [int] $count = $this.Low($me + 1, $rows) - $low
        [ChatterboxMath]::Norm($x, $size * (4 + $low), $count, $size, $l.NormOne, $least, $this.WorkB, $size * (4 + $low))
        $this.Apply($me, $l.Q, $this.WorkB, $size, 1, 0, $this.WorkC, $rows)
        # Keys and values head by head.
        $this.Apply($me, $l.K, $this.WorkB, $size, 1, 0, $this.WorkD, $rows)
        $this.Apply($me, $l.V, $this.WorkB, $size, 1, 0, $this.WorkE, $rows)
        if ($first) {
            [int] $a = $this.Low($me, 2 * $rows - 1)
            [ChatterboxMath]::Times($this.Wave, 512 * $a, 512, $this.Low($me + 1, 2 * $rows - 1) - $a, $l.Place, $this.WorkG, 512 * $a, 0, 16)
        }
        $this.Gate.SignalAndWait()
        [int] $from = $this.Low($me, 8)
        [int] $until = $this.Low($me + 1, 8)
        [float[]] $k = $turned
        [int] $v = 64 * $rows
        [int] $p = 128 * $rows
        [float[]] $query = [float[]]::new(64)
        for ([int] $h = $from; $h -lt $until; $h++) {
            for ([int] $r = 0; $r -lt $rows; $r++) {
                [Array]::Copy($this.WorkD, 512 * (4 + $r) + 64 * $h, $k, 64 * $r, 64)
                [Array]::Copy($this.WorkE, 512 * (4 + $r) + 64 * $h, $k, $v + 64 * $r, 64)
            }
            if ($first) { for ([int] $r = 0; $r -lt 2 * $rows - 1; $r++) { [Array]::Copy($this.WorkG, 512 * $r + 64 * $h, $k, $p + 64 * $r, 64) } }
            for ([int] $r = 0; $r -lt $rows; $r++) {
                [int] $q = 512 * (4 + $r) + 64 * $h
                [Array]::Clear($scores, 0, $rows)
                if ($first) {
                    for ([int] $i = 0; $i -lt 64; $i++) { $query[$i] = [float]($this.WorkC[$q + $i] + $l.BiasU[64 * $h + $i]) }
                    [ChatterboxMath]::Dots($query, 0, $k, 0, $rows, $scores)
                    for ([int] $i = 0; $i -lt 64; $i++) { $query[$i] = [float]($this.WorkC[$q + $i] + $l.BiasV[64 * $h + $i]) }
                    [ChatterboxMath]::Dots($query, 0, $k, $p + 64 * ($rows - 1 - $r), $rows, $scores)
                } else { [ChatterboxMath]::Dots($this.WorkC, $q, $k, 0, $rows, $scores) }
                [ChatterboxMath]::Softmax($scores, $rows, [float]0.125)
                [ChatterboxMath]::Gather($scores, $k, $v, $rows, $this.WorkF, $q)
            }
        }
        $this.Gate.SignalAndWait()
        $this.Apply($me, $l.Join, $this.WorkF, 512, 1, 0, $this.WorkB, $rows)
        [ChatterboxMath]::Add($this.WorkB, $size * (4 + $low), $x, $size * (4 + $low), $size * $count)
        [ChatterboxMath]::Norm($x, $size * (4 + $low), $count, $size, $l.NormTwo, $least, $this.WorkB, $size * (4 + $low))
        # $this.WorkF changes from 512 numbers a row to more, so all must be done reading it. After that a frame needs only itself.
        $this.Gate.SignalAndWait()
        $this.Apply($me, $l.Widen, $this.WorkB, $size, 1, 0, $this.WorkF, $rows)
        [int] $wide = 4 * $size
        if ($first) { [ChatterboxMath]::Silu($this.WorkF, $wide * (4 + $low), $wide * $count) } else { [ChatterboxMath]::Gelu($this.WorkF, $wide * (4 + $low), $wide * $count, $this.Bell) }
        $this.Apply($me, $l.Narrow, $this.WorkF, $wide, 1, 0, $this.WorkC, $rows)
        [ChatterboxMath]::Add($this.WorkC, $size * (4 + $low), $x, $size * (4 + $low), $size * $count)
        $this.Gate.SignalAndWait()
    }

    # A block's convolutions: $x, $channels wide, to $this.WorkA, 256 wide. $x is not $this.WorkA.
    [void] Convolve([int] $me, [int] $block, [float[]] $x, [int] $channels) {
        [ChatterboxBlock] $b = $this.Blocks[$block]
        [int] $low = $this.Low($me, $this.T)
        [int] $count = $this.Low($me + 1, $this.T) - $low
        [int] $at = 256 * (4 + $low)
        if ($me -eq 0) { [Array]::Clear($this.WorkB, 0, 1024) }
        $this.Apply($me, $b.One, $x, $channels, 3, 0, $this.WorkC, $this.T)
        [ChatterboxMath]::Norm($this.WorkC, $at, $count, 256, $b.NormOne, [double]0.00001, $this.WorkB, $at)
        [ChatterboxMath]::Mish($this.WorkB, $at, 256 * $count)
        for ([int] $r = 0; $r -lt $count; $r++) { [ChatterboxMath]::Add($this.Shift, 256 * $block, $this.WorkB, $at + 256 * $r, 256) }
        $this.Gate.SignalAndWait()
        $this.Apply($me, $b.Two, $this.WorkB, 256, 3, 0, $this.WorkC, $this.T)
        [ChatterboxMath]::Norm($this.WorkC, $at, $count, 256, $b.NormTwo, [double]0.00001, $this.WorkC, $at)
        [ChatterboxMath]::Mish($this.WorkC, $at, 256 * $count)
        $this.Apply($me, $b.Past, $x, $channels, 1, 0, $this.WorkD, $this.T)
        $this.Gate.SignalAndWait()
        [ChatterboxMath]::Add($this.WorkD, $at, $this.WorkC, $at, 256 * $count)
        [Array]::Copy($this.WorkC, $at, $this.WorkA, $at, 256 * $count)
        if ($me -eq 0) { [Array]::Clear($this.WorkA, 0, 1024) }
        $this.Gate.SignalAndWait()
    }

    # Where the decoder is on its way, and where it is going, as numbers: 1,024 of them.
    [float[]] Clock([float] $time) {
        [float[]] $waves = [float[]]::new(320)
        [float] $rate = [float]([Math]::Log([double]10000) / [double]159)
        for ([int] $i = 0; $i -lt 160; $i++) {
            [float] $turn = [float]([float]([float]1000 * $time) * [MathF]::Exp([float](-[float]$i * $rate)))
            $waves[$i] = [MathF]::Sin($turn)
            $waves[160 + $i] = [MathF]::Cos($turn)
        }
        [float[]] $one = [float[]]::new(1024)
        [float[]] $two = [float[]]::new(1024)
        [ChatterboxMath]::Times($waves, 0, 320, 1, $this.TimeOne, $one, 0, 0, 32)
        [ChatterboxMath]::Silu($one, 0, 1024)
        [ChatterboxMath]::Times($one, 0, 1024, 1, $this.TimeTwo, $two, 0, 0, 32)
        return $two
    }
    [void] Times([float] $from, [float] $to) {
        [float[]] $both = [float[]]::new(2048)
        [Array]::Copy($this.Clock($from), 0, $both, 0, 1024)
        [Array]::Copy($this.Clock($to), 0, $both, 1024, 1024)
        [ChatterboxMath]::Times($both, 0, 2048, 1, $this.TimeMix, $this.Moment, 0, 0, 32)
        [ChatterboxMath]::Mish($this.Moment, 0, 1024)
        for ([int] $b = 0; $b -lt $this.Blocks.Length; $b++) { [ChatterboxMath]::Times($this.Moment, 0, 1024, 1, $this.Blocks[$b].Time, $this.Shift, 256 * $b, 0, 8) }
    }

    [void] Encode([int] $me, [float[]] $scores, [float[]] $turned) {
        [int] $rows = [int]($this.T / 2)
        [int] $low = $this.Low($me, $rows)
        [int] $count = $this.Low($me + 1, $rows) - $low
        if ($me -eq 0) { $this.Distances($rows) }
        $this.Enter($me, $this.EnterOne, $this.EnterOneNorm, $this.WorkA, $this.WorkB, $rows)
        # Three tokens ahead and two back.
        $this.Apply($me, $this.AheadOne, $this.WorkB, 512, 4, 3, $this.WorkC, $rows)
        for ([int] $i = 512 * (4 + $low); $i -lt 512 * (4 + $low + $count); $i++) { if ($this.WorkC[$i] -lt [float]0) { $this.WorkC[$i] = [float]($this.WorkC[$i] * [float]0.01) } }
        $this.Gate.SignalAndWait()
        $this.Apply($me, $this.AheadTwo, $this.WorkC, 512, 3, 0, $this.WorkA, $rows)
        [ChatterboxMath]::Add($this.WorkB, 512 * (4 + $low), $this.WorkA, 512 * (4 + $low), 512 * $count)
        $this.Gate.SignalAndWait()
        foreach ($l in $this.Slow) { $this.Layer($me, $l, $this.WorkA, 512, $rows, $scores, $turned) }
        # Every row twice, then a convolution over five.
        for ([int] $r = 2 * $low; $r -lt 2 * ($low + $count); $r++) { [Array]::Copy($this.WorkA, 512 * (4 + ($r -shr 1)), $this.WorkB, 512 * (4 + $r), 512) }
        if ($me -eq 0) { [Array]::Clear($this.WorkB, 0, 2048); $this.Distances($this.T) }
        $this.Gate.SignalAndWait()
        $this.Apply($me, $this.Double, $this.WorkB, 512, 5, 0, $this.WorkC, $this.T)
        $this.Gate.SignalAndWait()
        $this.Enter($me, $this.EnterTwo, $this.EnterTwoNorm, $this.WorkC, $this.WorkA, $this.T)
        foreach ($l in $this.Fast) { $this.Layer($me, $l, $this.WorkA, 512, $this.T, $scores, $turned) }
        $low = $this.Low($me, $this.T)
        $count = $this.Low($me + 1, $this.T) - $low
        [ChatterboxMath]::Norm($this.WorkA, 512 * (4 + $low), $count, 512, $this.EncoderNorm, [double]0.00001, $this.WorkB, 512 * (4 + $low))
        $this.Apply($me, $this.ToMel, $this.WorkB, 512, 1, 0, $this.Mu, $this.T)
        $this.Gate.SignalAndWait()
        if ($me -eq 0 -and $this.Keep) { $this.Encoded = [float[]]::new(512 * $this.T); [Array]::Copy($this.WorkB, 2048, $this.Encoded, 0, 512 * $this.T) }
        $this.Gate.SignalAndWait()
    }

    # One step of the decoder: the state, the encoder's mel, the voice and the voice's own mel, side by side.
    [void] Step([int] $me, [float] $from, [float] $to, [float[]] $scores, [float[]] $turned) {
        [int] $low = $this.Low($me, $this.T)
        [int] $high = $this.Low($me + 1, $this.T)
        if ($me -eq 0) { $this.Times($from, $to); [Array]::Clear($this.WorkE, 0, 2048); [Array]::Clear($this.WorkB, 0, 2048) }
        for ([int] $r = $low; $r -lt $high; $r++) {
            [int] $at = 320 * (4 + $r)
            [Array]::Copy($this.State, 80 * $r, $this.WorkG, $at, 80)
            [Array]::Copy($this.Mu, 96 * (4 + $r), $this.WorkG, $at + 80, 80)
            [Array]::Copy($this.VoiceRow, 0, $this.WorkG, $at + 160, 80)
            if (80 * $r -lt $this.PromptMel.Length) { [Array]::Copy($this.PromptMel, 80 * $r, $this.WorkG, $at + 240, 80) } else { [Array]::Clear($this.WorkG, $at + 240, 80) }
        }
        if ($me -eq 0) { [Array]::Clear($this.WorkG, 0, 1280) }
        $this.Gate.SignalAndWait()
        [int] $last = $this.Blocks.Length - 1
        for ([int] $b = 0; $b -le $last; $b++) {
            if ($b -eq 0) { $this.Convolve($me, 0, $this.WorkG, 320) }
            else {
                # $this.WorkG holds what goes in: the last block's result, and for the way up the first block's too.
                if ($b -eq $last) { $this.Convolve($me, $b, $this.WorkG, 512) } else { $this.Convolve($me, $b, $this.WorkG, 256) }
            }
            foreach ($l in $this.Blocks[$b].Layers) {
                $this.Layer($me, $l, $this.WorkA, 256, $this.T, $scores, $turned)
                if ($b -eq 0 -and $me -eq 0 -and $this.Keep -and $null -eq $this.FirstBlock) { $this.FirstBlock = [float[]]::new(256 * $this.T); [Array]::Copy($this.WorkA, 1024, $this.FirstBlock, 0, 256 * $this.T) }
                $this.Gate.SignalAndWait()
            }
            if ($b -eq 0) {
                [Array]::Copy($this.WorkA, 256 * (4 + $low), $this.Skip, 256 * (4 + $low), 256 * ($high - $low))
                $this.Apply($me, $this.DownEnd, $this.WorkA, 256, 3, 0, $this.WorkG, $this.T)
                if ($me -eq 0) { [Array]::Clear($this.WorkG, 0, 1024) }
            } elseif ($b -lt $last - 1) { [Array]::Copy($this.WorkA, 256 * (4 + $low), $this.WorkG, 256 * (4 + $low), 256 * ($high - $low)) }
            elseif ($b -eq $last - 1) {
                for ([int] $r = $low; $r -lt $high; $r++) { [Array]::Copy($this.WorkA, 256 * (4 + $r), $this.WorkG, 512 * (4 + $r), 256); [Array]::Copy($this.Skip, 256 * (4 + $r), $this.WorkG, 512 * (4 + $r) + 256, 256) }
                if ($me -eq 0) { [Array]::Clear($this.WorkG, 0, 2048) }
            }
            $this.Gate.SignalAndWait()
        }
        if ($me -eq 0) { [Array]::Clear($this.WorkB, 0, 1024) }
        $this.Apply($me, $this.UpEnd, $this.WorkA, 256, 3, 0, $this.WorkB, $this.T)
        $this.Gate.SignalAndWait()
        $this.Apply($me, $this.Final, $this.WorkB, 256, 3, 0, $this.WorkC, $this.T)
        [int] $place = 256 * (4 + $low)
        [ChatterboxMath]::Norm($this.WorkC, $place, $high - $low, 256, $this.FinalNorm, [double]0.00001, $this.WorkC, $place)
        [ChatterboxMath]::Mish($this.WorkC, $place, 256 * ($high - $low))
        $this.Apply($me, $this.Out, $this.WorkC, 256, 1, 0, $this.WorkD, $this.T)
        [float] $far = [float]($to - $from)
        for ([int] $r = $low; $r -lt $high; $r++) { for ([int] $c = 0; $c -lt 80; $c++) { $this.State[80 * $r + $c] = [float]($this.State[80 * $r + $c] + [float]($far * $this.WorkD[96 * (4 + $r) + $c])) } }
        $this.Gate.SignalAndWait()
        if ($me -eq 0 -and $this.Keep -and $null -eq $this.FirstStep) {
            $this.FirstStep = [float[]]::new(80 * $this.T)
            for ([int] $r = 0; $r -lt $this.T; $r++) { [Array]::Copy($this.WorkD, 96 * (4 + $r), $this.FirstStep, 80 * $r, 80) }
        }
        $this.Gate.SignalAndWait()
    }

    [void] Run([int] $me) {
        [float[]] $scores = [float[]]::new($this.T + 16)
        [float[]] $turned = [float[]]::new(256 * $this.T)
        $this.Encode($me, $scores, $turned)
        $this.Step($me, [float]0, [float]0.5, $scores, $turned)
        $this.Step($me, [float]0.5, [float]1, $scores, $turned)
        if ($me -eq 0) { $this.Mel = [float[]]::new($this.State.Length - $this.PromptMel.Length); [Array]::Copy($this.State, $this.PromptMel.Length, $this.Mel, 0, $this.Mel.Length) }
    }
}

# One thread of either stage.
class ChatterboxThread {
    [int] $Me
    [ChatterboxTokens] $Tokens
    [ChatterboxMel] $Mel
    [void] Go() { if ($null -ne $this.Tokens) { $this.Tokens.Run($this.Me) } else { $this.Mel.Run($this.Me) } }
}

# Text to the text model's tokens: GPT-2's pairs of bytes, joined in the order of their list, and a few tags such as [laugh].
class ChatterboxWords {
    [System.Collections.Generic.Dictionary[string,int]] $Pieces
    [System.Collections.Generic.Dictionary[string,int]] $Joins
    [string[]] $Tags           # longest first
    [int[]] $TagTokens
    [string[]] $Letters        # the sign that stands for each byte

    # From the list of joins, a pair with a space between on each line; lines that start with #version are skipped. Tokens follow from it as GPT-2 made
    # them: first the 256 bytes, those that print before the others, then each join that makes a new piece, then a sign for the end of a text, then the tags.
    static [ChatterboxWords] Create([string[]] $pairs, [string[]] $signs) {
        [ChatterboxWords] $w = [ChatterboxWords]::new()
        $w.Pieces = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $w.Joins = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $w.Letters = [string[]]::new(256)
        for ([int] $b = 0; $b -lt 256; $b++) {
            if (($b -ge 33 -and $b -le 126) -or ($b -ge 161 -and $b -le 172) -or $b -ge 174) { $w.Letters[$b] = [string][char]$b; $w.Pieces.Add($w.Letters[$b], $w.Pieces.Count) }
        }
        [int] $next = 256
        for ([int] $b = 0; $b -lt 256; $b++) {
            if ([object]::ReferenceEquals($w.Letters[$b], $null)) { $w.Letters[$b] = [string][char]$next; $next++; $w.Pieces.Add($w.Letters[$b], $w.Pieces.Count) }
        }
        for ([int] $i = 0; $i -lt $pairs.Length; $i++) {
            if ($pairs[$i].Length -lt 3 -or $pairs[$i].StartsWith('#version', [StringComparison]::Ordinal)) { continue }
            $w.Joins[$pairs[$i]] = $w.Joins.Count
            [string] $piece = $pairs[$i].Replace(' ', '')
            if (-not $w.Pieces.ContainsKey($piece)) { $w.Pieces.Add($piece, $w.Pieces.Count) }
        }
        $w.Tags = $signs
        $w.TagTokens = [int[]]::new($signs.Length)
        [int[]] $sizes = [int[]]::new($signs.Length)
        for ([int] $i = 0; $i -lt $signs.Length; $i++) { $w.TagTokens[$i] = $w.Pieces.Count + $i; $sizes[$i] = -$signs[$i].Length }
        [Array]::Sort($sizes.Clone(), $w.TagTokens)
        [Array]::Sort($sizes, $w.Tags)
        return $w
    }

    # As Chatterbox tidies a text: a capital first, single spaces, plain signs, and an end.
    static [string] Tidy([string] $text) {
        if ($text.Length -eq 0) { return 'You need to add some text for me to talk.' }
        [System.Text.StringBuilder] $b = [System.Text.StringBuilder]::new()
        [bool] $gap = $false
        for ([int] $i = 0; $i -lt $text.Length; $i++) {
            [char] $c = $text[$i]
            if ($i -eq 0 -and [char]::IsLower($c)) { $c = [char]::ToUpperInvariant($c) }
            if ([char]::IsWhiteSpace($c) -or ([int]$c -ge 28 -and [int]$c -le 31)) { $gap = $true; continue }
            if ($gap -and $b.Length -gt 0) { $null = $b.Append(' ') }
            $gap = $false
            $null = $b.Append($c)
        }
        [string] $t = $b.ToString()
        $t = $t.Replace([string][char]0x2026, ', ').Replace(':', ',').Replace([string][char]0x2014, '-').Replace([string][char]0x2013, '-').Replace(' ,', ',')
        $t = $t.Replace([string][char]0x201C, '"').Replace([string][char]0x201D, '"').Replace([string][char]0x2018, "'").Replace([string][char]0x2019, "'").TrimEnd(' ')
        if ($t.Length -eq 0 -or '.!?-,'.IndexOf($t[$t.Length - 1]) -lt 0) { $t = $t + '.' }
        return $t
    }

    # 1 a letter, 2 a digit, 3 a space, 0 anything else.
    static [int] Kind([string] $text, [int] $at) {
        [System.Globalization.UnicodeCategory] $c = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($text, $at)
        [int] $n = [int]$c
        if ($n -le 4) { return 1 }
        if ($n -ge 8 -and $n -le 10) { return 2 }
        if ([char]::IsWhiteSpace($text[$at])) { return 3 }
        return 0
    }
    static [int] Step([string] $text, [int] $at) {
        if ([char]::IsHighSurrogate($text[$at]) -and $at + 1 -lt $text.Length -and [char]::IsLowSurrogate($text[$at + 1])) { return 2 }
        return 1
    }

    # Where the word that starts at $at ends: a run of letters, of digits or of signs, each with a space before it, or an ending such as 's.
    static [int] End([string] $text, [int] $at, [int] $stop) {
        if ($text[$at] -eq [char]39 -and $at + 1 -lt $stop) {
            [char] $c = $text[$at + 1]
            if ($at + 2 -lt $stop) {
                [string] $two = $text.Substring($at + 1, 2)
                if ([string]::Equals($two, 're', [StringComparison]::Ordinal) -or [string]::Equals($two, 've', [StringComparison]::Ordinal) -or [string]::Equals($two, 'll', [StringComparison]::Ordinal)) { return $at + 3 }
            }
            [int] $letter = [int]$c
            if ($letter -eq 115 -or $letter -eq 116 -or $letter -eq 109 -or $letter -eq 100) { return $at + 2 }
        }
        [int] $i = $at
        if ([int]$text[$at] -eq 32 -and $at + 1 -lt $stop -and [ChatterboxWords]::Kind($text, $at + 1) -ne 3) { $i = $at + 1 }
        [int] $kind = [ChatterboxWords]::Kind($text, $i)
        while ($i -lt $stop -and [ChatterboxWords]::Kind($text, $i) -eq $kind) { $i += [ChatterboxWords]::Step($text, $i) }
        # Of several spaces the last goes with the word behind it.
        if ($kind -eq 3 -and $i -lt $stop -and $i - $at -gt 1) { $i-- }
        return $i
    }

    [void] Word([string] $word, [System.Collections.Generic.List[int]] $to) {
        [byte[]] $bytes = [System.Text.Encoding]::UTF8.GetBytes($word)
        [string[]] $parts = [string[]]::new($bytes.Length)
        for ([int] $i = 0; $i -lt $bytes.Length; $i++) { $parts[$i] = $this.Letters[[int]$bytes[$i]] }
        [int] $n = $parts.Length
        while ($n -gt 1) {
            [int] $best = [int]::MaxValue
            [int] $where = -1
            for ([int] $i = 0; $i + 1 -lt $n; $i++) {
                [string] $pair = $parts[$i] + ' ' + $parts[$i + 1]
                if ($this.Joins.ContainsKey($pair)) {
                    [int] $place = $this.Joins[$pair]
                    if ($place -lt $best) { $best = $place; $where = $i }
                }
            }
            if ($where -lt 0) { break }
            $parts[$where] = $parts[$where] + $parts[$where + 1]
            for ([int] $i = $where + 1; $i + 1 -lt $n; $i++) { $parts[$i] = $parts[$i + 1] }
            $n--
        }
        for ([int] $i = 0; $i -lt $n; $i++) { if ($this.Pieces.ContainsKey($parts[$i])) { $to.Add($this.Pieces[$parts[$i]]) } }
    }

    [int[]] Tokens([string] $text) {
        [System.Collections.Generic.List[int]] $said = [System.Collections.Generic.List[int]]::new()
        [int] $at = 0
        while ($at -lt $text.Length) {
            # The next tag, if there is one.
            [int] $stop = $text.Length
            [int] $tag = -1
            for ([int] $k = 0; $k -lt $this.Tags.Length; $k++) {
                [int] $found = $text.IndexOf($this.Tags[$k], $at, [StringComparison]::Ordinal)
                if ($found -ge 0 -and $found -lt $stop) { $stop = $found; $tag = $k }
            }
            while ($at -lt $stop) {
                [int] $end = [ChatterboxWords]::End($text, $at, $stop)
                $this.Word($text.Substring($at, $end - $at), $said)
                $at = $end
            }
            if ($tag -ge 0) { $said.Add($this.TagTokens[$tag]); $at = $stop + $this.Tags[$tag].Length }
        }
        return $said.ToArray()
    }
}
