#requires -Version 7.7
# The six-stem splitter, Demucs v4 (htdemucs_6s) by Alexandre Défossez at Meta, for an ordinary processor. Typed PowerShell classes that PSC compiles;
# Demucs.ps1 beside this loads them. Nothing here is trained or changed: the weights are read from the author's own file.
#
# Every layer that mixes channels becomes one table: a row for each number that goes in, a column for each that comes out. That holds for the
# convolutions along frequency, time and both, the transposed ones, linear layers and attention, so one loop, MixTile, does nearly all the work.
# Written for 16 numbers at a time. The builder also compiles it for 8 and for 4, by putting Vector256 or Vector128 in place of Vector512.

# A table of weights, laid out in the order MixTile reads it, and what is added at the end.
class DemucsMixer {
    [float[]] $Weight
    [float[]] $Bias
    [int] $Ins
    [int] $Step
    [int] $Pair
}
# One number a channel to multiply by and one to add.
class DemucsNorm {
    [float[]] $W
    [float[]] $B
}

# A grid of rows (frequencies; the waveform side has one) by columns (time), each place holding its channels side by side.
# There are zeros around it, so that a layer may look past the edge. Nothing ever writes on the edge, so a used grid can serve again.
class DemucsGrid {
    [float[]] $V
    [int] $Rows
    [int] $Cols
    [int] $Step
    [int] $At
    [int] $Row
    [int] $Tiles
    [string] $Kind
}

class DemucsLoops {
    # The one that does nearly all the work. For each of $count places it adds up inputs times weights:
    #     y[place, out] = bias[out] + the sum, over taps and inputs, of x[place + tap, in] * w[tap, in, out]
    # It takes six places and two groups of outputs at a time, because that keeps the processor's arithmetic units full.
    static [void] MixTile([float[]] $x, [int] $xAt, [int] $xStep, [int[]] $taps, [int] $ins, [float[]] $w, [float[]] $bias, [float[]] $y, [int] $yAt, [int] $yStep, [int] $count, [int] $groups) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count; [int] $many = $taps.Length
        [int] $tapsNow = [Math]::Max(1, [int][Math]::Floor(384 / $ins)); [int] $insNow = 384
        [int] $s1 = $xStep; [int] $s2 = 2 * $xStep; [int] $s3 = 3 * $xStep; [int] $s4 = 4 * $xStep; [int] $s5 = 5 * $xStep
        [int] $z1 = $yStep; [int] $z2 = 2 * $yStep; [int] $z3 = 3 * $yStep; [int] $z4 = 4 * $yStep; [int] $z5 = 5 * $yStep
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512]::Create([float]0); [System.Runtime.Intrinsics.Vector512[float]] $a1 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $b0 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $b1 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $c0 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $c1 = $a0
        [System.Runtime.Intrinsics.Vector512[float]] $d0 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $d1 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $e0 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $e1 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $f0 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $f1 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $w0 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $w1 = $a0; [System.Runtime.Intrinsics.Vector512[float]] $v = $a0
        # a slice of the inputs at a time, so that the weights in use stay in the nearest cache
        for ([int] $t0 = 0; $t0 -lt $many; $t0 += $tapsNow) {
            [int] $t1 = [Math]::Min($many, $t0 + $tapsNow)
            for ([int] $n0 = 0; $n0 -lt $ins; $n0 += $insNow) {
                [int] $n1 = [Math]::Min($ins, $n0 + $insNow)
                [int] $g = 0
                while ($g + 2 -le $groups) {
                    [int] $k0 = [int] $g * $lot * $many * $ins + ([int] $t0 * $ins + $n0) * 2 * $lot
                    [int] $out = $yAt + $g * $lot; [int] $in = $xAt + $n0; [int] $i = 0; [int] $t = 0; [int] $k = 0; [int] $at = 0; [int] $end = 0
                    while ($i + 6 -le $count) {
                        if ($t0 + $n0 -gt 0) {
                            $a0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out); $a1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $lot); $b0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z1); $b1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z1 + $lot)
                            $c0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z2); $c1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z2 + $lot); $d0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z3); $d1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z3 + $lot)
                            $e0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z4); $e1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z4 + $lot); $f0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z5); $f1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z5 + $lot)
                        } else {
                            if ($bias.Length -gt 0) { $a0 = [System.Runtime.Intrinsics.Vector512]::Create($bias, $g * $lot); $a1 = [System.Runtime.Intrinsics.Vector512]::Create($bias, $g * $lot + $lot) } else { $a0 = [System.Runtime.Intrinsics.Vector512]::Create([float]0); $a1 = $a0 }
                            $b0 = $a0; $b1 = $a1; $c0 = $a0; $c1 = $a1; $d0 = $a0; $d1 = $a1; $e0 = $a0; $e1 = $a1; $f0 = $a0; $f1 = $a1
                        }
                        $k = $k0
                        for ($t = $t0; $t -lt $t1; $t++) {
                            $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                            while ($at -lt $end) {
                                $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w, $k); $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w, $k + $lot)
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at]); $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w0, $a0); $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w1, $a1)
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s1]); $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w0, $b0); $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w1, $b1)
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s2]); $c0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w0, $c0); $c1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w1, $c1)
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s3]); $d0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w0, $d0); $d1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w1, $d1)
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s4]); $e0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w0, $e0); $e1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w1, $e1)
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s5]); $f0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w0, $f0); $f1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $w1, $f1)
                                $k += 2 * $lot; $at++
                            }
                        }
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $out); [System.Runtime.Intrinsics.Vector512]::CopyTo($a1, $y, $out + $lot); [System.Runtime.Intrinsics.Vector512]::CopyTo($b0, $y, $out + $z1); [System.Runtime.Intrinsics.Vector512]::CopyTo($b1, $y, $out + $z1 + $lot)
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($c0, $y, $out + $z2); [System.Runtime.Intrinsics.Vector512]::CopyTo($c1, $y, $out + $z2 + $lot); [System.Runtime.Intrinsics.Vector512]::CopyTo($d0, $y, $out + $z3); [System.Runtime.Intrinsics.Vector512]::CopyTo($d1, $y, $out + $z3 + $lot)
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($e0, $y, $out + $z4); [System.Runtime.Intrinsics.Vector512]::CopyTo($e1, $y, $out + $z4 + $lot); [System.Runtime.Intrinsics.Vector512]::CopyTo($f0, $y, $out + $z5); [System.Runtime.Intrinsics.Vector512]::CopyTo($f1, $y, $out + $z5 + $lot)
                        $i += 6; $in += 6 * $xStep; $out += 6 * $yStep
                    }
                    while ($i -lt $count) {      # the places left over, one at a time
                        if ($t0 + $n0 -gt 0) { $a0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out); $a1 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $lot) }
                        elseif ($bias.Length -gt 0) { $a0 = [System.Runtime.Intrinsics.Vector512]::Create($bias, $g * $lot); $a1 = [System.Runtime.Intrinsics.Vector512]::Create($bias, $g * $lot + $lot) } else { $a0 = [System.Runtime.Intrinsics.Vector512]::Create([float]0); $a1 = $a0 }
                        $k = $k0
                        for ($t = $t0; $t -lt $t1; $t++) {
                            $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                            while ($at -lt $end) {
                                $v = [System.Runtime.Intrinsics.Vector512]::Create($x[$at]); $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($w, $k), $a0); $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create($w, $k + $lot), $a1)
                                $k += 2 * $lot; $at++
                            }
                        }
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $out); [System.Runtime.Intrinsics.Vector512]::CopyTo($a1, $y, $out + $lot)
                        $i++; $in += $xStep; $out += $yStep
                    }
                    $g += 2
                }
                if ($g -lt $groups) {      # an odd group of outputs at the end
                    [int] $k0 = [int] $g * $lot * $many * $ins + ([int] $t0 * $ins + $n0) * $lot
                    [int] $out = $yAt + $g * $lot; [int] $in = $xAt + $n0; [int] $i = 0; [int] $t = 0; [int] $k = 0; [int] $at = 0; [int] $end = 0
                    while ($i + 6 -le $count) {
                        if ($t0 + $n0 -gt 0) {
                            $a0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out); $b0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z1); $c0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z2)
                            $d0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z3); $e0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z4); $f0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out + $z5)
                        } else {
                            if ($bias.Length -gt 0) { $a0 = [System.Runtime.Intrinsics.Vector512]::Create($bias, $g * $lot) } else { $a0 = [System.Runtime.Intrinsics.Vector512]::Create([float]0) }
                            $b0 = $a0; $c0 = $a0; $d0 = $a0; $e0 = $a0; $f0 = $a0
                        }
                        $k = $k0
                        for ($t = $t0; $t -lt $t1; $t++) {
                            $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                            while ($at -lt $end) {
                                $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w, $k)
                                $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at]), $w0, $a0); $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s1]), $w0, $b0)
                                $c0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s2]), $w0, $c0); $d0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s3]), $w0, $d0)
                                $e0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s4]), $w0, $e0); $f0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at + $s5]), $w0, $f0)
                                $k += $lot; $at++
                            }
                        }
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $out); [System.Runtime.Intrinsics.Vector512]::CopyTo($b0, $y, $out + $z1); [System.Runtime.Intrinsics.Vector512]::CopyTo($c0, $y, $out + $z2)
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($d0, $y, $out + $z3); [System.Runtime.Intrinsics.Vector512]::CopyTo($e0, $y, $out + $z4); [System.Runtime.Intrinsics.Vector512]::CopyTo($f0, $y, $out + $z5)
                        $i += 6; $in += 6 * $xStep; $out += 6 * $yStep
                    }
                    while ($i -lt $count) {
                        if ($t0 + $n0 -gt 0) { $a0 = [System.Runtime.Intrinsics.Vector512]::Create($y, $out) } elseif ($bias.Length -gt 0) { $a0 = [System.Runtime.Intrinsics.Vector512]::Create($bias, $g * $lot) } else { $a0 = [System.Runtime.Intrinsics.Vector512]::Create([float]0) }
                        $k = $k0
                        for ($t = $t0; $t -lt $t1; $t++) {
                            $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                            while ($at -lt $end) { $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$at]), [System.Runtime.Intrinsics.Vector512]::Create($w, $k), $a0); $k += $lot; $at++ }
                        }
                        [System.Runtime.Intrinsics.Vector512]::CopyTo($a0, $y, $out)
                        $i++; $in += $xStep; $out += $yStep
                    }
                }
            }
        }
    }

    # ---- exp, sigmoid and GELU ----
    # x becomes exp((x - less) * scale), and the sum of it goes to total[slot].
    # exp(v) = 2^n * exp(rest): the whole power of two goes straight into the exponent bits, the rest is a short series.
    static [void] SetShares([float[]] $x, [int] $at, [int] $count, [float] $less, [float] $scale, [float[]] $total, [int] $slot) {
        [System.Runtime.Intrinsics.Vector512[float]] $lo = [System.Runtime.Intrinsics.Vector512]::Create([float]-87); [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1); [System.Runtime.Intrinsics.Vector512[float]] $cut = [System.Runtime.Intrinsics.Vector512]::Create($less); [System.Runtime.Intrinsics.Vector512[float]] $by = [System.Runtime.Intrinsics.Vector512]::Create($scale); [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512]::Create([float]0)
        for ([int] $i = $at; $i -lt $at + $count; $i += [System.Runtime.Intrinsics.Vector512[float]]::Count) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Max(([System.Runtime.Intrinsics.Vector512]::Create($x, $i) - $cut) * $by, $lo)
            [System.Runtime.Intrinsics.Vector512[float]] $n = [System.Runtime.Intrinsics.Vector512]::Floor([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create([float]1.4426950408889634), [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)))
            [System.Runtime.Intrinsics.Vector512[float]] $r = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.693145751953125), $v)
            $r = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-1.428606820309417e-6), $r)
            [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0013888889), [System.Runtime.Intrinsics.Vector512]::Create([float]0.008333334))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.041666668)); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.16666667))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, $one); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, $one)
            [System.Runtime.Intrinsics.Vector512[float]] $two = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::ConvertToInt32($n + [System.Runtime.Intrinsics.Vector512]::Create([float]127)), 23))
            $p = $p * $two; $sum += $p; [System.Runtime.Intrinsics.Vector512]::CopyTo($p, $x, $i)
        }
        $total[$slot] = [System.Runtime.Intrinsics.Vector512]::Sum($sum)
    }

    # x becomes gelu(x). DemucsModel.Smooth says where the polynomial comes from.
    static [void] SetGelu([float[]] $x, [int] $at, [int] $count, [float[]] $poly) {
        [System.Runtime.Intrinsics.Vector512[float]] $lo = [System.Runtime.Intrinsics.Vector512]::Create([float]-87); [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1); [System.Runtime.Intrinsics.Vector512[float]] $zero = [System.Runtime.Intrinsics.Vector512]::Create([float]0)
        for ([int] $i = $at; $i -lt $at + $count; $i += [System.Runtime.Intrinsics.Vector512[float]]::Count) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i); [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512]::Abs($v)
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create([float]2) / [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($a, [System.Runtime.Intrinsics.Vector512]::Create([float]0.33333334), $one) - $one
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create($poly[$poly.Length - 1])
            for ([int] $k = $poly.Length - 2; $k -ge 0; $k--) { $s = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, $u, [System.Runtime.Intrinsics.Vector512]::Create($poly[$k])) }
            [System.Runtime.Intrinsics.Vector512[float]] $e = [System.Runtime.Intrinsics.Vector512]::Max($a * $a * [System.Runtime.Intrinsics.Vector512]::Create([float]-0.5), $lo)
            [System.Runtime.Intrinsics.Vector512[float]] $n = [System.Runtime.Intrinsics.Vector512]::Floor([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($e, [System.Runtime.Intrinsics.Vector512]::Create([float]1.4426950408889634), [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)))
            [System.Runtime.Intrinsics.Vector512[float]] $r = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.693145751953125), $e)
            $r = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-1.428606820309417e-6), $r)
            [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0013888889), [System.Runtime.Intrinsics.Vector512]::Create([float]0.008333334))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.041666668)); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.16666667))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, $one); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, $one)
            [System.Runtime.Intrinsics.Vector512[float]] $two = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::ConvertToInt32($n + [System.Runtime.Intrinsics.Vector512]::Create([float]127)), 23))
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Max($v, $zero) - $a * $s * $p * $two, $x, $i)
        }
    }

    # r = r * keep + scale * a * sigmoid(b), where a and b are the two halves of each place in x. x is used up. Keep is 0 or 1.
    static [void] AddGated([float[]] $x, [int] $at, [int] $half, [int] $count, [float[]] $scale, [float] $keep, [float[]] $r, [int] $rAt) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count; [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1); [System.Runtime.Intrinsics.Vector512[float]] $lo = [System.Runtime.Intrinsics.Vector512]::Create([float]-87); [System.Runtime.Intrinsics.Vector512[float]] $hi = [System.Runtime.Intrinsics.Vector512]::Create([float]87); [System.Runtime.Intrinsics.Vector512[float]] $k = [System.Runtime.Intrinsics.Vector512]::Create($keep)
        for ([int] $c = 0; $c -lt $count; $c++) {
            for ([int] $j = 0; $j -lt $half; $j += $lot) {
                [System.Runtime.Intrinsics.Vector512[float]] $e = [System.Runtime.Intrinsics.Vector512]::Min([System.Runtime.Intrinsics.Vector512]::Max([System.Runtime.Intrinsics.Vector512]::Create([float]0) - [System.Runtime.Intrinsics.Vector512]::Create($x, $at + $half + $j), $lo), $hi)
                [System.Runtime.Intrinsics.Vector512[float]] $n = [System.Runtime.Intrinsics.Vector512]::Floor([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($e, [System.Runtime.Intrinsics.Vector512]::Create([float]1.4426950408889634), [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)))
                [System.Runtime.Intrinsics.Vector512[float]] $q = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.693145751953125), $e)
                $q = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-1.428606820309417e-6), $q)
                [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($q, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0013888889), [System.Runtime.Intrinsics.Vector512]::Create([float]0.008333334))
                $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, [System.Runtime.Intrinsics.Vector512]::Create([float]0.041666668)); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, [System.Runtime.Intrinsics.Vector512]::Create([float]0.16666667))
                $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, $one); $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, $one)
                [System.Runtime.Intrinsics.Vector512[float]] $two = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::ConvertToInt32($n + [System.Runtime.Intrinsics.Vector512]::Create([float]127)), 23))
                [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512]::Create($x, $at + $j) / [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $two, $one)
                if ($keep -eq 0) { [System.Runtime.Intrinsics.Vector512]::CopyTo($a, $r, $rAt + $j) } else { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($a, [System.Runtime.Intrinsics.Vector512]::Create($scale, $j), [System.Runtime.Intrinsics.Vector512]::Create($r, $rAt + $j)), $r, $rAt + $j) }
            }
            $at += 2 * $half; $rAt += $half
        }
    }

    # ---- normalising ----
    # Adds up a tile, and its squares. Sums stay short in 32 bits and are joined in 64.
    static [void] MeasureTile([float[]] $x, [int] $p, [int] $count, [double[]] $sums, [int] $i) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count; [int] $end = $p + $count; [double] $sum = 0; [double] $square = 0
        while ($p + $lot -le $end) {
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create([float]0); [System.Runtime.Intrinsics.Vector512[float]] $q = $s; [int] $stop = [Math]::Min($end, $p + 32 * $lot)
            while ($p + $lot -le $stop) { [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $p); $s += $v; $q = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $v, $q); $p += $lot }
            $sum += [System.Runtime.Intrinsics.Vector512]::Sum($s); $square += [System.Runtime.Intrinsics.Vector512]::Sum($q)
        }
        while ($p -lt $end) { [double] $one = $x[$p]; $sum += $one; $square += $one * $one; $p++ }
        $sums[2 * $i] = $sum; $sums[2 * $i + 1] = $square
    }

    # Each place on its own: y = (x - its mean) / its deviation * weight + bias
    static [void] NormalizeTile([float[]] $x, [int] $p, [int] $step, [int] $n, [float[]] $w, [float[]] $b, [float[]] $y, [int] $q) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        for ([int] $k = 0; $k -lt $n; $k++) {
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create([float]0); [int] $j = 0
            for ($j = 0; $j -lt $step; $j += $lot) { $s += [System.Runtime.Intrinsics.Vector512]::Create($x, $p + $j) }
            [System.Runtime.Intrinsics.Vector512[float]] $m = [System.Runtime.Intrinsics.Vector512]::Create([float]([System.Runtime.Intrinsics.Vector512]::Sum($s) / $step)); $s = [System.Runtime.Intrinsics.Vector512]::Create([float]0)
            for ($j = 0; $j -lt $step; $j += $lot) { [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $p + $j) - $m; $s = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, $v, $s) }
            [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create([float](1.0 / [Math]::Sqrt([System.Runtime.Intrinsics.Vector512]::Sum($s) / $step + 0.00001)))
            for ($j = 0; $j -lt $step; $j += $lot) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd(([System.Runtime.Intrinsics.Vector512]::Create($x, $p + $j) - $m) * $d, [System.Runtime.Intrinsics.Vector512]::Create($w, $j), [System.Runtime.Intrinsics.Vector512]::Create($b, $j)), $y, $q + $j) }
            $p += $step; $q += $step
        }
    }

    # x = x + y * scale, place by place
    static [void] AddTile([float[]] $x, [int] $p, [float[]] $y, [int] $q, [int] $step, [int] $n, [float[]] $scale) {
        for ([int] $k = 0; $k -lt $n; $k++) {
            for ([int] $j = 0; $j -lt $step; $j += [System.Runtime.Intrinsics.Vector512[float]]::Count) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($y, $q + $j), [System.Runtime.Intrinsics.Vector512]::Create($scale, $j), [System.Runtime.Intrinsics.Vector512]::Create($x, $p + $j)), $x, $p + $j) }
            $p += $step; $q += $step
        }
    }

    # x = (x - mean) / deviation * weight + bias
    static [void] ScaleTile([float[]] $x, [int] $p, [int] $step, [int] $n, [double] $mean, [double] $variance, [DemucsNorm] $by) {
        [float[]] $w = $by.W
        [float[]] $b = $by.B
        [System.Runtime.Intrinsics.Vector512[float]] $m = [System.Runtime.Intrinsics.Vector512]::Create([float]$mean)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create([float](1.0 / [Math]::Sqrt($variance + 0.00001)))
        for ([int] $k = 0; $k -lt $n; $k++) {
            for ([int] $j = 0; $j -lt $step; $j += [System.Runtime.Intrinsics.Vector512[float]]::Count) {
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd(([System.Runtime.Intrinsics.Vector512]::Create($x, $p + $j) - $m) * $d, [System.Runtime.Intrinsics.Vector512]::Create($w, $j), [System.Runtime.Intrinsics.Vector512]::Create($b, $j)), $x, $p + $j)
            }
            $p += $step
        }
    }

    # ---- Fourier ----
    # A 4096 point transform of as many signals side by side as a vector holds, six rounds of four-way butterflies. Swap re and im to go backwards.
    static [void] Transform([float[]] $re, [float[]] $im, [float[]] $re2, [float[]] $im2, [float[]] $cos, [float[]] $sin) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count; [int] $n = 4096; [int] $s = 1; [float[]] $a = $re; [float[]] $b = $im; [float[]] $c = $re2; [float[]] $d = $im2
        while ($n -gt 1) {
            [int] $m = $n -shr 2
            for ([int] $p = 0; $p -lt $m; $p++) {
                [System.Runtime.Intrinsics.Vector512[float]] $c1 = [System.Runtime.Intrinsics.Vector512]::Create($cos[$p * $s]); [System.Runtime.Intrinsics.Vector512[float]] $s1 = [System.Runtime.Intrinsics.Vector512]::Create($sin[$p * $s])
                [System.Runtime.Intrinsics.Vector512[float]] $c2 = [System.Runtime.Intrinsics.Vector512]::Create($cos[2 * $p * $s]); [System.Runtime.Intrinsics.Vector512[float]] $s2 = [System.Runtime.Intrinsics.Vector512]::Create($sin[2 * $p * $s])
                [System.Runtime.Intrinsics.Vector512[float]] $c3 = [System.Runtime.Intrinsics.Vector512]::Create($cos[3 * $p * $s]); [System.Runtime.Intrinsics.Vector512[float]] $s3 = [System.Runtime.Intrinsics.Vector512]::Create($sin[3 * $p * $s])
                for ([int] $q = 0; $q -lt $s; $q++) {
                    [int] $i = ($q + $s * $p) * $lot; [int] $j = $s * $m * $lot; [int] $o = ($q + 4 * $s * $p) * $lot; [int] $t = $s * $lot
                    [System.Runtime.Intrinsics.Vector512[float]] $ar = [System.Runtime.Intrinsics.Vector512]::Create($a, $i); [System.Runtime.Intrinsics.Vector512[float]] $ai = [System.Runtime.Intrinsics.Vector512]::Create($b, $i); [System.Runtime.Intrinsics.Vector512[float]] $br = [System.Runtime.Intrinsics.Vector512]::Create($a, $i + $j); [System.Runtime.Intrinsics.Vector512[float]] $bi = [System.Runtime.Intrinsics.Vector512]::Create($b, $i + $j)
                    [System.Runtime.Intrinsics.Vector512[float]] $cr = [System.Runtime.Intrinsics.Vector512]::Create($a, $i + 2 * $j); [System.Runtime.Intrinsics.Vector512[float]] $ci = [System.Runtime.Intrinsics.Vector512]::Create($b, $i + 2 * $j); [System.Runtime.Intrinsics.Vector512[float]] $dr = [System.Runtime.Intrinsics.Vector512]::Create($a, $i + 3 * $j); [System.Runtime.Intrinsics.Vector512[float]] $di = [System.Runtime.Intrinsics.Vector512]::Create($b, $i + 3 * $j)
                    [System.Runtime.Intrinsics.Vector512[float]] $pr = $ar + $cr; [System.Runtime.Intrinsics.Vector512[float]] $pi = $ai + $ci; [System.Runtime.Intrinsics.Vector512[float]] $mr = $ar - $cr; [System.Runtime.Intrinsics.Vector512[float]] $mi = $ai - $ci
                    [System.Runtime.Intrinsics.Vector512[float]] $qr = $br + $dr; [System.Runtime.Intrinsics.Vector512[float]] $qi = $bi + $di; [System.Runtime.Intrinsics.Vector512[float]] $jr = $di - $bi; [System.Runtime.Intrinsics.Vector512[float]] $ji = $br - $dr      # j is i times (b - d)
                    [System.Runtime.Intrinsics.Vector512]::CopyTo($pr + $qr, $c, $o); [System.Runtime.Intrinsics.Vector512]::CopyTo($pi + $qi, $d, $o)
                    [System.Runtime.Intrinsics.Vector512[float]] $ur = $mr - $jr; [System.Runtime.Intrinsics.Vector512[float]] $ui = $mi - $ji; [System.Runtime.Intrinsics.Vector512]::CopyTo($ur * $c1 + $ui * $s1, $c, $o + $t); [System.Runtime.Intrinsics.Vector512]::CopyTo($ui * $c1 - $ur * $s1, $d, $o + $t)
                    $ur = $pr - $qr; $ui = $pi - $qi; [System.Runtime.Intrinsics.Vector512]::CopyTo($ur * $c2 + $ui * $s2, $c, $o + 2 * $t); [System.Runtime.Intrinsics.Vector512]::CopyTo($ui * $c2 - $ur * $s2, $d, $o + 2 * $t)
                    $ur = $mr + $jr; $ui = $mi + $ji; [System.Runtime.Intrinsics.Vector512]::CopyTo($ur * $c3 + $ui * $s3, $c, $o + 3 * $t); [System.Runtime.Intrinsics.Vector512]::CopyTo($ui * $c3 - $ur * $s3, $d, $o + 3 * $t)
                }
            }
            [float[]] $swap = $a; $a = $c; $c = $swap; $swap = $b; $b = $d; $d = $swap
            $n = $m; $s = 4 * $s
        }
    }
}

# One loop to run over many pieces, and all it needs. Which fields count depends on the kind; a new kind of work is a method and a line in Go.
class DemucsJob {
    [string] $Kind
    [DemucsModel] $Model
    [DemucsSong] $Song
    [DemucsGrid] $GridIn
    [DemucsGrid] $GridOut
    [DemucsMixer] $One
    [DemucsMixer] $Two
    [DemucsMixer] $Three
    [DemucsNorm] $Norm1
    [DemucsNorm] $Norm2
    [float[]] $Scale1
    [float[]] $Scale2
    [int[]] $Taps
    [int] $Down
    [int] $Along
    [int] $Tile
    [int] $Then
    [int] $PerGroup
    [int] $Channels
    [int] $Places
    [int] $Filled
    [double[]] $Means
    [double[]] $Variances
    [double[]] $Totals
    [float[]] $ListA
    [float[]] $ListB
    [float] $Base
    [float] $Gain

    [void] Go([int] $from, [int] $to) {
        [string] $k = $this.Kind
        if ($k -eq 'Mix') { $this.Mix($from, $to); return }
        if ($k -eq 'Residual') { $this.Residual($from, $to); return }
        if ($k -eq 'Normalize') { $this.Normalize($from, $to); return }
        if ($k -eq 'Attend') { $this.Attend($from, $to); return }
        if ($k -eq 'LayOut') { $this.LayOut($from, $to); return }
        if ($k -eq 'FeedForward') { $this.FeedForward($from, $to); return }
        if ($k -eq 'ToSpectrum') { $this.ToSpectrum($from, $to); return }
        if ($k -eq 'FromSpectrum') { $this.FromSpectrum($from, $to); return }
        if ($k -eq 'JoinSides') { $this.JoinSides($from, $to); return }
        if ($k -eq 'Each') { $this.Each($from, $to); return }
        if ($k -eq 'Stem') { for ([int] $i = $from; $i -lt $to; $i++) { $this.Song.Finish($i) }; return }
        throw [ArgumentException]::new($k)
    }

    # Mix also does what comes right after, while the tile is still in the nearest cache: 1 is GELU, 2 is the gate, 3 adds the tile up, 0 is nothing.
    # Rows and columns of X advance by Down and Along for each one of Y.
    [void] Mix([int] $from, [int] $to) {
        [DemucsGrid] $in = $this.GridIn
        [DemucsGrid] $out = $this.GridOut
        [DemucsMixer] $by = $this.One
        [int] $wide = $this.Tile
        [int] $tiles = [Math]::Ceiling([double]$out.Cols / $wide)
        [int] $groups = $by.Step / [System.Runtime.Intrinsics.Vector512[float]]::Count
        [float[]] $spare = [float[]]::new(0)
        if ($this.Then -eq 2) { $spare = [float[]]::new($wide * $by.Step) }
        for ([int] $i = $from; $i -lt $to; $i++) {
            [int] $r = [Math]::Floor([double]$i / $tiles)
            [int] $c = ($i - $r * $tiles) * $wide
            [int] $n = [Math]::Min($wide, $out.Cols - $c)
            [int] $p = $in.At + $r * $this.Down * $in.Row + $c * $this.Along * $in.Step
            [int] $q = $out.At + $r * $out.Row + $c * $out.Step
            if ($this.Then -eq 2) {
                [DemucsLoops]::MixTile($in.V, $p, $this.Along * $in.Step, $this.Taps, $by.Ins, $by.Weight, $by.Bias, $spare, 0, $by.Step, $n, $groups)
                [DemucsLoops]::AddGated($spare, 0, $out.Step, $n, $spare, 0, $out.V, $q)
                continue
            }
            [DemucsLoops]::MixTile($in.V, $p, $this.Along * $in.Step, $this.Taps, $by.Ins, $by.Weight, $by.Bias, $out.V, $q, $out.Step, $n, $groups)
            if ($this.Then -eq 1) { [DemucsLoops]::SetGelu($out.V, $q, $out.Step * $n, $this.Model.Gelu) }
            if ($this.Then -eq 3) { [DemucsLoops]::MeasureTile($out.V, $q, $out.Step * $n, $this.Totals, $i) }
        }
    }

    # The plain work on a grid, tile by tile. Then: 1 is GELU, 3 adds the tile up, 4 adds Y times Scale1, 5 is Y = X with each place normalised by Norm1,
    # 6 is x = (x - Level) * Factor.
    [void] Each([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [DemucsGrid] $o = $this.GridOut
        [float[]] $x = $g.V
        for ([int] $i = $from; $i -lt $to; $i++) {
            [int] $r = [Math]::Floor([double]$i / $g.Tiles)
            [int] $c = ($i - $r * $g.Tiles) * 48
            [int] $n = [Math]::Min(48, $g.Cols - $c)
            [int] $p = $g.At + $r * $g.Row + $c * $g.Step
            if ($this.Then -eq 1) { [DemucsLoops]::SetGelu($x, $p, $g.Step * $n, $this.Model.Gelu) }
            if ($this.Then -eq 3) { [DemucsLoops]::MeasureTile($x, $p, $g.Step * $n, $this.Totals, $i) }
            if ($this.Then -eq 4) { [DemucsLoops]::AddTile($x, $p, $o.V, $o.At + $r * $o.Row + $c * $o.Step, $g.Step, $n, $this.Scale1) }
            if ($this.Then -eq 5) { [DemucsLoops]::NormalizeTile($x, $p, $g.Step, $n, $this.Norm1.W, $this.Norm1.B, $o.V, $o.At + $r * $o.Row + $c * $o.Step) }
            if ($this.Then -eq 6) {
                [float] $mean = $this.Base
                [float] $factor = $this.Gain
                [int] $end = $p + $g.Step * $n
                while ($p -lt $end) { $x[$p] = ($x[$p] - $mean) * $factor; $p++ }
            }
        }
    }

    # Normalises with one mean and variance for every PerGroup rows, then what follows while the tile is still at hand: 1 is GELU, 2 is the gate that
    # adds to the residual Y, 0 is nothing.
    [void] Normalize([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [DemucsGrid] $o = $this.GridOut
        for ([int] $i = $from; $i -lt $to; $i++) {
            [int] $r = [Math]::Floor([double]$i / $g.Tiles)
            [int] $c = ($i - $r * $g.Tiles) * 48
            [int] $group = [Math]::Floor([double]$r / $this.PerGroup)
            [int] $n = [Math]::Min(48, $g.Cols - $c)
            [int] $p = $g.At + $r * $g.Row + $c * $g.Step
            [DemucsLoops]::ScaleTile($g.V, $p, $g.Step, $n, $this.Means[$group], $this.Variances[$group], $this.Norm1)
            if ($this.Then -eq 1) { [DemucsLoops]::SetGelu($g.V, $p, $g.Step * $n, $this.Model.Gelu) }
            if ($this.Then -eq 2) { [DemucsLoops]::AddGated($g.V, $p, $g.Step -shr 1, $n, $this.Scale1, 1, $o.V, $o.At + $r * $o.Row + $c * $o.Step) }
        }
    }

    # One round of the residual branch on the spectrogram side, a whole row at a time. Rows don't hear each other here, so a row can go through
    # all of it without leaving the nearest cache.
    [void] Residual([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [DemucsMixer] $first = $this.One
        [DemucsMixer] $second = $this.Two
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [int] $small = $first.Step
        [int] $broad = $second.Step
        [int] $cols = $g.Cols
        [int[]] $here = [int[]]::new(1)
        [double[]] $own = [double[]]::new(2 * $g.Tiles)
        [float[]] $h = [float[]]::new($cols * $small)
        [float[]] $y = [float[]]::new($cols * $broad)
        for ([int] $r = $from; $r -lt $to; $r++) {
            [int] $p = $g.At + $r * $g.Row
            for ([int] $t = 0; $t -lt $g.Tiles; $t++) {
                [int] $c = $t * 48
                [int] $n = [Math]::Min(48, $cols - $c)
                [DemucsLoops]::MixTile($g.V, $p + $c * $g.Step, $g.Step, $this.Taps, $first.Ins, $first.Weight, $first.Bias, $h, $c * $small, $small, $n, [int]($small / $lot))
                [DemucsLoops]::MeasureTile($h, $c * $small, $small * $n, $own, $t)
            }
            [double[]] $level = [DemucsJob]::Join($own, 0, $g.Tiles, [double]$cols * $this.Channels / 8)
            [DemucsLoops]::ScaleTile($h, 0, $small, $cols, $level[0], $level[1], $this.Norm1)
            [DemucsLoops]::SetGelu($h, 0, $cols * $small, $this.Model.Gelu)
            for ([int] $t = 0; $t -lt $g.Tiles; $t++) {
                [int] $c = $t * 48
                [int] $n = [Math]::Min(48, $cols - $c)
                [DemucsLoops]::MixTile($h, $c * $small, $small, $here, $second.Ins, $second.Weight, $second.Bias, $y, $c * $broad, $broad, $n, [int]($broad / $lot))
                [DemucsLoops]::MeasureTile($y, $c * $broad, $broad * $n, $own, $t)
            }
            $level = [DemucsJob]::Join($own, 0, $g.Tiles, [double]$cols * 2 * $this.Channels)
            [DemucsLoops]::ScaleTile($y, 0, $broad, $cols, $level[0], $level[1], $this.Norm2)
            [DemucsLoops]::AddGated($y, 0, $g.Step, $cols, $this.Scale1, 1, $g.V, $p)
        }
    }
    # Joins the sums of some tiles into a mean and a variance.
    static [double[]] Join([double[]] $sums, [int] $first, [int] $many, [double] $count) {
        [double] $sum = 0
        [double] $square = 0
        for ([int] $i = $first; $i -lt $first + $many; $i++) { $sum += $sums[2 * $i]; $square += $sums[2 * $i + 1] }
        [double[]] $level = [double[]]::new(2)
        $level[0] = $sum / $count
        $level[1] = $square / $count - $level[0] * $level[0]
        return $level
    }

    # The second half of a transformer layer. Every place is worked out alone, so all of it happens to one tile before the next: add what attention
    # brought (Y), normalise, widen to 1536, GELU, narrow to 384, add, and add the tile up for the last normalisation.
    [void] FeedForward([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [DemucsGrid] $heard = $this.GridOut
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [int] $tiles = [Math]::Ceiling([double]$g.Cols / 84)
        [int[]] $here = [int[]]::new(1)
        [float[]] $narrow = [float[]]::new(84 * 384)
        [float[]] $broad = [float[]]::new(84 * 1536)
        for ([int] $i = $from; $i -lt $to; $i++) {
            [int] $r = [Math]::Floor([double]$i / $tiles)
            [int] $c = ($i - $r * $tiles) * 84
            [int] $n = [Math]::Min(84, $g.Cols - $c)
            [int] $p = $g.At + $r * $g.Row + $c * 384
            [DemucsLoops]::MixTile($heard.V, $heard.At + $r * $heard.Row + $c * 384, 384, $here, 384, $this.Three.Weight, $this.Three.Bias, $narrow, 0, 384, $n, [int](384 / $lot))
            [DemucsLoops]::AddTile($g.V, $p, $narrow, 0, 384, $n, $this.Scale1)
            [DemucsLoops]::NormalizeTile($g.V, $p, 384, $n, $this.Norm1.W, $this.Norm1.B, $narrow, 0)
            [DemucsLoops]::MixTile($narrow, 0, 384, $here, 384, $this.One.Weight, $this.One.Bias, $broad, 0, 1536, $n, [int](1536 / $lot))
            [DemucsLoops]::SetGelu($broad, 0, 1536 * $n, $this.Model.Gelu)
            [DemucsLoops]::MixTile($broad, 0, 1536, $here, 1536, $this.Two.Weight, $this.Two.Bias, $narrow, 0, 384, $n, [int](384 / $lot))
            [DemucsLoops]::AddTile($g.V, $p, $narrow, 0, 384, $n, $this.Scale2)
            [DemucsLoops]::MeasureTile($g.V, $p, 384 * $n, $this.Totals, $i)
        }
    }

    # ---- attention ----
    # Lays keys (to A) and values (to B) out like weights, one head at a time, so that MixTile can use them: place becomes output for keys, input for values.
    [void] LayOut([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [float[]] $x = $g.V
        [float[]] $keys = $this.ListA
        [float[]] $values = $this.ListB
        [int] $count = $this.Places
        [int] $pair = 2 * [System.Runtime.Intrinsics.Vector512[float]]::Count
        for ([int] $h = $from; $h -lt $to; $h++) {
            [int] $k = $h * 48 * $this.Filled
            [int] $v = $h * 48 * $count
            [int] $s = 0
            for ([int] $r = 0; $r -lt $g.Rows; $r++) {
                for ([int] $c = 0; $c -lt $g.Cols; $c++) {
                    [int] $p = $g.At + $r * $g.Row + $c * 768 + $h * 48
                    [int] $lane = $s % $pair
                    [int] $q = $k + ($s - $lane) * 48 + $lane
                    for ([int] $i = 0; $i -lt 48; $i++) { $keys[$q] = $x[$p + $i]; $q += $pair }
                    for ([int] $first = 0; $first -lt 48; $first += $pair) {
                        [int] $span = [Math]::Min($pair, 48 - $first)
                        $q = $v + $first * $count + $s * $span
                        for ([int] $i = 0; $i -lt $span; $i++) { $values[$q + $i] = $x[$p + 384 + $first + $i] }
                    }
                    $s++
                }
            }
        }
    }
    # Eight heads. For a few places at a time: compare the query with every key, turn that into shares that add up to one, and mix the values.
    [void] Attend([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [DemucsGrid] $o = $this.GridOut
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [int] $count = $this.Places
        [int] $padded = $this.Filled
        [int] $perRow = [Math]::Ceiling([double]$g.Cols / 24)
        [int] $tiles = $g.Rows * $perRow
        [int[]] $here = [int[]]::new(1)
        [float[]] $none = [float[]]::new(0)
        [float[]] $share = [float[]]::new(24 * $padded)
        [float[]] $k = [float[]]::new(48 * $padded)
        [float[]] $u = [float[]]::new(48 * $count)
        [float[]] $total = [float[]]::new(24)
        [int] $had = -1
        for ([int] $i = $from; $i -lt $to; $i++) {
            [int] $h = [Math]::Floor([double]$i / $tiles)
            [int] $rest = $i - $h * $tiles
            [int] $r = [Math]::Floor([double]$rest / $perRow)
            [int] $c = ($rest - $r * $perRow) * 24
            [int] $n = [Math]::Min(24, $g.Cols - $c)
            if ($h -ne $had) {
                [Array]::Copy($this.ListA, $h * 48 * $padded, $k, 0, 48 * $padded)
                [Array]::Copy($this.ListB, $h * 48 * $count, $u, 0, 48 * $count)
                $had = $h
            }
            [DemucsLoops]::MixTile($g.V, $g.At + $r * $g.Row + $c * 384 + $h * 48, 384, $here, 48, $k, $none, $share, 0, $padded, $n, [int]($padded / $lot))
            for ([int] $q = 0; $q -lt $n; $q++) {
                [int] $at = $q * $padded
                [int] $end = $at + $padded
                for ([int] $j = $at + $count; $j -lt $end; $j++) { $share[$j] = -1e30 }
                [System.Runtime.Intrinsics.Vector512[float]] $top = [System.Runtime.Intrinsics.Vector512]::Create([float]-1e30)
                for ([int] $j = $at; $j -lt $end; $j += $lot) { $top = [System.Runtime.Intrinsics.Vector512]::Max($top, [System.Runtime.Intrinsics.Vector512]::Create($share, $j)) }
                [float] $most = -1e30
                for ([int] $l = 0; $l -lt $lot; $l++) { if ([System.Runtime.Intrinsics.Vector512]::GetElement($top, $l) -gt $most) { $most = [System.Runtime.Intrinsics.Vector512]::GetElement($top, $l) } }
                [DemucsLoops]::SetShares($share, $at, $padded, $most, [float]0.14433756729740643, $total, $q)
            }
            [int] $out = $o.At + $r * $o.Row + $c * 384 + $h * 48
            [DemucsLoops]::MixTile($share, 0, $padded, $here, $count, $u, $none, $o.V, $out, 384, $n, [int](48 / $lot))
            for ([int] $q = 0; $q -lt $n; $q++) {      # now make the shares add up to one
                [System.Runtime.Intrinsics.Vector512[float]] $over = [System.Runtime.Intrinsics.Vector512]::Create([float](1.0 / $total[$q]))
                for ([int] $j = $out; $j -lt $out + 48; $j += $lot) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Create($o.V, $j) * $over, $o.V, $j) }
                $out += 384
            }
        }
    }

    # ---- sound to spectrogram and back ----
    # Left and right (in A, one after the other a sample at a time) go through one transform as its real and imaginary parts and are told apart
    # afterwards. A frame starts every 1024 samples, the first one 1536 before the start; there, and past the end, the sound is mirrored.
    [void] ToSpectrum([int] $from, [int] $to) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [int] $size = $this.Places
        [float[]] $x = $this.ListA
        [float[]] $y = $this.GridOut.V
        [float[]] $window = $this.Model.Window
        [float[]] $re = [float[]]::new(4096 * $lot)
        [float[]] $im = [float[]]::new(4096 * $lot)
        [float[]] $re2 = [float[]]::new(4096 * $lot)
        [float[]] $im2 = [float[]]::new(4096 * $lot)
        for ([int] $b = $from; $b -lt $to; $b++) {
            for ([int] $l = 0; $l -lt $lot; $l++) {
                [int] $frame = $b * $lot + $l
                if ($frame -ge 336) { continue }
                for ([int] $j = 0; $j -lt 4096; $j++) {
                    [int] $p = $frame * 1024 - 1536 + $j
                    if ($p -lt 0) { $p = -$p }
                    if ($p -ge $size) { $p = 2 * $size - 2 - $p }
                    $re[$j * $lot + $l] = $x[2 * $p] * $window[$j]
                    $im[$j * $lot + $l] = $x[2 * $p + 1] * $window[$j]
                }
            }
            [DemucsLoops]::Transform($re, $im, $re2, $im2, $this.Model.Cos, $this.Model.Sin)
            [int] $many = [Math]::Min($lot, 336 - $b * $lot)
            for ([int] $k = 0; $k -lt 2048; $k++) {
                [int] $o = $k * $lot
                [int] $r = ((4096 - $k) -band 4095) * $lot
                for ([int] $l = 0; $l -lt $many; $l++) {
                    [float] $a = $re[$o + $l]
                    [float] $c = $im[$o + $l]
                    [float] $d = $re[$r + $l]
                    [float] $e = $im[$r + $l]
                    [int] $q = $this.GridOut.At + $k * $this.GridOut.Row + ($b * $lot + $l) * 4
                    $y[$q] = ($a + $d) * 0.5
                    $y[$q + 1] = ($c - $e) * 0.5
                    $y[$q + 2] = ($c + $e) * 0.5
                    $y[$q + 3] = ($d - $a) * 0.5
                }
            }
        }
    }
    # Spectrogram (X) to windowed frames (A), for every stem. Frames are numbered 336 to a stem.
    [void] FromSpectrum([int] $from, [int] $to) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [DemucsGrid] $g = $this.GridIn
        [float[]] $x = $g.V
        [float[]] $frames = $this.ListA
        [float[]] $window = $this.Model.WindowBack
        [float] $factor = $this.Gain
        [float] $mean = $this.Base
        [float[]] $re = [float[]]::new(4096 * $lot)
        [float[]] $im = [float[]]::new(4096 * $lot)
        [float[]] $re2 = [float[]]::new(4096 * $lot)
        [float[]] $im2 = [float[]]::new(4096 * $lot)
        for ([int] $b = $from; $b -lt $to; $b++) {
            for ([int] $k = 0; $k -lt 2048; $k++) {
                [int] $o = $k * $lot
                [int] $m = (4096 - $k) * $lot
                for ([int] $l = 0; $l -lt $lot; $l++) {
                    [int] $f = $b * $lot + $l
                    [int] $s = [Math]::Floor([double]$f / 336)
                    [int] $p = $g.At + $k * $g.Row + ($f - $s * 336) * $g.Step + 4 * $s
                    [float] $lr = $x[$p] * $factor + $mean
                    [float] $li = $x[$p + 1] * $factor + $mean
                    [float] $rr = $x[$p + 2] * $factor + $mean
                    [float] $ri = $x[$p + 3] * $factor + $mean
                    if ($k -eq 0) { $re[$l] = $lr; $im[$l] = $rr }
                    else { $re[$o + $l] = $lr - $ri; $im[$o + $l] = $li + $rr; $re[$m + $l] = $lr + $ri; $im[$m + $l] = $rr - $li }
                }
            }
            for ([int] $l = 0; $l -lt $lot; $l++) { $re[2048 * $lot + $l] = 0; $im[2048 * $lot + $l] = 0 }
            [DemucsLoops]::Transform($im, $re, $im2, $re2, $this.Model.Cos, $this.Model.Sin)
            for ([int] $l = 0; $l -lt $lot; $l++) {
                [int] $q = ($b * $lot + $l) * 8192
                for ([int] $j = 0; $j -lt 4096; $j++) {
                    $frames[$q + 2 * $j] = $re[$j * $lot + $l] * $window[$j]
                    $frames[$q + 2 * $j + 1] = $im[$j * $lot + $l] * $window[$j]
                }
            }
        }
    }
    # Overlaps the frames (A) and adds the waveform side (X), 1024 samples of one stem at a time, into B: a stem after a stem, left then right.
    [void] JoinSides([int] $from, [int] $to) {
        [DemucsGrid] $g = $this.GridIn
        [float[]] $x = $g.V
        [float[]] $frames = $this.ListA
        [float[]] $stems = $this.ListB
        [int] $size = $this.Places
        [float] $factor = $this.Gain
        [float] $mean = $this.Base
        for ([int] $i = $from; $i -lt $to; $i++) {
            [int] $s = [Math]::Floor([double]$i / 336)
            [int] $start = ($i - $s * 336) * 1024
            [int] $stop = [Math]::Min($size, $start + 1024)
            for ([int] $j = $start; $j -lt $stop; $j++) {
                [int] $last = ($j + 1536) -shr 10
                [float] $left = 0
                [float] $right = 0
                for ([int] $f = [Math]::Max(0, $last - 3); $f -le [Math]::Min(335, $last); $f++) {
                    [int] $p = ($s * 336 + $f) * 8192 + 2 * ($j + 1536 - $f * 1024)
                    $left += $frames[$p]
                    $right += $frames[$p + 1]
                }
                [int] $q = $g.At + $j * $g.Step + 2 * $s
                [int] $o = 2 * $s * $size + $j
                $stems[$o] = $left + $x[$q] * $factor + $mean
                $stems[$o + $size] = $right + $x[$q + 1] * $factor + $mean
            }
        }
    }
}

# Hands the pieces of a job to the threads.
class DemucsCrew {
    [DemucsJob] $Work
    [int] $Next
    [int] $Pieces
    [int] $Grain
    [int] $Threads
    [Action] $Start
    [System.Threading.Tasks.Task[]] $Others

    static [DemucsCrew] Create([int] $hands) {
        [DemucsCrew] $c = [DemucsCrew]::new()
        $c.Threads = $hands
        $c.Others = [System.Threading.Tasks.Task[]]::new($hands - 1)
        $c.Start = [Action][Delegate]::CreateDelegate([Action], $c, 'Take')
        return $c
    }
    [int] Pick() {
        [System.Threading.Monitor]::Enter($this)
        [int] $i = $this.Next
        $this.Next = $i + $this.Grain
        [System.Threading.Monitor]::Exit($this)
        return $i
    }
    [void] Take() {
        [int] $i = $this.Pick()
        while ($i -lt $this.Pieces) { $this.Work.Go($i, [Math]::Min($i + $this.Grain, $this.Pieces)); $i = $this.Pick() }
    }
    [void] Run([DemucsJob] $job, [int] $count) {
        $this.Work = $job
        $this.Next = 0
        $this.Pieces = $count
        $this.Grain = [Math]::Ceiling([double]$count / ($this.Threads * 6))
        for ([int] $i = 0; $i -lt $this.Threads - 1; $i++) { $this.Others[$i] = [System.Threading.Tasks.Task]::Run($this.Start) }
        $this.Take()
        [System.Threading.Tasks.Task]::WaitAll($this.Others)
    }
}

# The same 13-term GELU approximation and range reduction as DemucsLoops.SetGelu.
class DemucsGeluShader {
    static [byte[]] Build([int]$count,[float[]]$poly){
        if($count -le 0 -or $null -eq $poly -or $poly.Length -ne 13){throw [ArgumentException]::new('Invalid GELU dimensions')}
        [PscDxbcCompute]$p=[PscDxbcCompute]::Create(64,1,1,13,2,1)
        [PscDxbcOperand]$v=[PscDxbcOperand]::Reg(0)
        [PscDxbcOperand]$a=[PscDxbcOperand]::Reg(1)
        [PscDxbcOperand]$u=[PscDxbcOperand]::Reg(2)
        [PscDxbcOperand]$s=[PscDxbcOperand]::Reg(3)
        [PscDxbcOperand]$e=[PscDxbcOperand]::Reg(4)
        [PscDxbcOperand]$n=[PscDxbcOperand]::Reg(5)
        [PscDxbcOperand]$r=[PscDxbcOperand]::Reg(6)
        [PscDxbcOperand]$q=[PscDxbcOperand]::Reg(7)
        [PscDxbcOperand]$power=[PscDxbcOperand]::Reg(8)
        [PscDxbcOperand]$tmp=[PscDxbcOperand]::Reg(9)
        [PscDxbcOperand]$address=[PscDxbcOperand]::Reg(10)
        [PscDxbcOperand]$condition=[PscDxbcOperand]::Reg(11)
        [PscDxbcOperand]$index=[PscDxbcOperand]::Reg(12)
        [PscDxbcOperand]$zero=[PscDxbcOperand]::Bits(0)
        [PscDxbcOperand]$one=[PscDxbcOperand]::Float(1)
        [PscDxbcOperand]$minus=[PscDxbcOperand]::Float(-1)
        $p.Load($index,1,$zero)
        $p.Binary('iadd',$index,$index,[PscDxbcOperand]::Thread(0))
        $p.Binary('ult',$condition,$index,[PscDxbcOperand]::Bits($count))
        $p.IfNonzero($condition)
        $p.Ternary('umad',$address,$index,[PscDxbcOperand]::Bits(4),$zero)
        $p.Load($v,0,$address)
        $p.Binary('mul',$tmp,$v,$minus)
        $p.Binary('maximum',$a,$v,$tmp)
        $p.Ternary('mad',$u,$a,[PscDxbcOperand]::Float(0.33333334),$one)
        $p.Binary('div',$u,[PscDxbcOperand]::Float(2),$u)
        $p.Binary('add',$u,$u,$minus)
        $p.Unary('mov',$s,[PscDxbcOperand]::Float($poly[12]))
        for([int]$k=11;$k -ge 0;$k--){$p.Ternary('mad',$s,$s,$u,[PscDxbcOperand]::Float($poly[$k]))}
        $p.Binary('mul',$e,$a,$a)
        $p.Binary('mul',$e,$e,[PscDxbcOperand]::Float(-0.5))
        $p.Binary('maximum',$e,$e,[PscDxbcOperand]::Float(-87))
        $p.Ternary('mad',$n,$e,[PscDxbcOperand]::Float(1.4426950408889634),[PscDxbcOperand]::Float(0.5))
        $p.Unary('frac',$tmp,$n)
        $p.Ternary('mad',$n,$tmp,$minus,$n)
        $p.Ternary('mad',$r,$n,[PscDxbcOperand]::Float(-0.693145751953125),$e)
        $p.Ternary('mad',$r,$n,[PscDxbcOperand]::Float(-1.428606820309417e-6),$r)
        $p.Ternary('mad',$q,$r,[PscDxbcOperand]::Float(0.0013888889),[PscDxbcOperand]::Float(0.008333334))
        $p.Ternary('mad',$q,$q,$r,[PscDxbcOperand]::Float(0.041666668))
        $p.Ternary('mad',$q,$q,$r,[PscDxbcOperand]::Float(0.16666667))
        $p.Ternary('mad',$q,$q,$r,[PscDxbcOperand]::Float(0.5))
        $p.Ternary('mad',$q,$q,$r,$one)
        $p.Ternary('mad',$q,$q,$r,$one)
        $p.Binary('add',$tmp,$n,[PscDxbcOperand]::Float(127))
        $p.Unary('ftoi',$power,$tmp)
        $p.Binary('shl',$power,$power,[PscDxbcOperand]::Bits(23))
        $p.Binary('mul',$a,$a,$s)
        $p.Binary('mul',$a,$a,$q)
        $p.Binary('mul',$a,$a,$power)
        $p.Binary('maximum',$tmp,$v,[PscDxbcOperand]::Float(0))
        $p.Ternary('mad',$tmp,$a,$minus,$tmp)
        $p.Store(0,$address,$tmp)
        $p.EndIf()
        return $p.Build()
    }
}

# MixTile's packed weights are grouped by pairs of CPU vectors. This kernel reads
# that same lossless layout, including the padded channels of gated layers.
class DemucsPackedMixShader {
    static [byte[]] Build([int]$inAt,[int]$inRow,[int]$inStep,[int]$outAt,[int]$outRow,[int]$outStep,
                         [int]$rows,[int]$cols,[int]$channels,[int]$inputs,[int]$taps,
                         [int]$down,[int]$along,[int]$pair){
        if($inAt -lt 0 -or $outAt -lt 0 -or $inRow -le 0 -or $inStep -le 0 -or $outRow -le 0 -or
           $outStep -lt $channels -or $rows -le 0 -or $cols -le 0 -or $channels -le 0 -or $inputs -le 0 -or
           $taps -le 0 -or $down -le 0 -or $along -le 0 -or $pair -le 0 -or ($pair -band ($pair-1)) -ne 0){
            throw [ArgumentException]::new('Invalid packed mix dimensions')
        }
        if($rows -gt 65535 -or $channels -gt 65535 -or (([long]$cols+63) -shr 6) -gt 65535 -or
           ([long]$rows-1)*$down*$inRow+([long]$cols-1)*$along*$inStep+$inAt+$inputs -gt 536870911 -or
           ([long]$rows-1)*$outRow+([long]$cols-1)*$outStep+$outAt+$channels -gt 536870911 -or
           [long]$channels*$inputs*$taps -gt 536870911){throw [ArgumentOutOfRangeException]::new('packed mix dimensions')}
        [PscDxbcCompute]$p=[PscDxbcCompute]::Create(64,1,1,18,5,1)
        [PscDxbcOperand]$sum=[PscDxbcOperand]::Reg(0)
        [PscDxbcOperand]$row=[PscDxbcOperand]::Reg(1)
        [PscDxbcOperand]$col=[PscDxbcOperand]::Reg(2)
        [PscDxbcOperand]$tap=[PscDxbcOperand]::Reg(3)
        [PscDxbcOperand]$ch=[PscDxbcOperand]::Reg(4)
        [PscDxbcOperand]$cond=[PscDxbcOperand]::Reg(5)
        [PscDxbcOperand]$base=[PscDxbcOperand]::Reg(6)
        [PscDxbcOperand]$addr=[PscDxbcOperand]::Reg(7)
        [PscDxbcOperand]$weightAt=[PscDxbcOperand]::Reg(8)
        [PscDxbcOperand]$weight=[PscDxbcOperand]::Reg(9)
        [PscDxbcOperand]$value=[PscDxbcOperand]::Reg(10)
        [PscDxbcOperand]$lane=[PscDxbcOperand]::Reg(11)
        [PscDxbcOperand]$start=[PscDxbcOperand]::Reg(12)
        [PscDxbcOperand]$span=[PscDxbcOperand]::Reg(13)
        [PscDxbcOperand]$tmp=[PscDxbcOperand]::Reg(14)
        [PscDxbcOperand]$outAddress=[PscDxbcOperand]::Reg(15)
        [PscDxbcOperand]$offset=[PscDxbcOperand]::Reg(16)
        [PscDxbcOperand]$zero=[PscDxbcOperand]::Bits(0)
        [PscDxbcOperand]$one=[PscDxbcOperand]::Bits(1)
        [PscDxbcOperand]$outChannel=[PscDxbcOperand]::Reg(17)
        $p.Load($row,4,$zero)
        $p.Binary('iadd',$row,$row,[PscDxbcOperand]::Thread(1))
        $p.Load($col,4,[PscDxbcOperand]::Bits(4))
        $p.Binary('iadd',$col,$col,[PscDxbcOperand]::Thread(0))
        $p.Load($outChannel,4,[PscDxbcOperand]::Bits(8))
        $p.Binary('iadd',$outChannel,$outChannel,[PscDxbcOperand]::Thread(2))
        $p.Binary('ult',$cond,$row,[PscDxbcOperand]::Bits($rows))
        $p.IfNonzero($cond)
        $p.Binary('ult',$cond,$col,[PscDxbcOperand]::Bits($cols))
        $p.IfNonzero($cond)
        $p.Binary('ult',$cond,$outChannel,[PscDxbcOperand]::Bits($channels))
        $p.IfNonzero($cond)
        $p.Ternary('umad',$addr,$outChannel,[PscDxbcOperand]::Bits(4),$zero)
        $p.Load($sum,2,$addr)
        $p.Ternary('umad',$base,$row,[PscDxbcOperand]::Bits([long]$down*$inRow),[PscDxbcOperand]::Bits($inAt))
        $p.Ternary('umad',$base,$col,[PscDxbcOperand]::Bits([long]$along*$inStep),$base)
        $p.Binary('and',$lane,$outChannel,[PscDxbcOperand]::Bits($pair-1))
        $p.Binary('iadd',$start,$outChannel,$zero)
        $p.Unary('negint',$tmp,$lane)
        $p.Binary('iadd',$start,$start,$tmp)
        $p.Unary('negint',$tmp,$start)
        $p.Binary('iadd',$span,[PscDxbcOperand]::Bits($channels),$tmp)
        $p.Binary('umin',$span,$span,[PscDxbcOperand]::Bits($pair))
        $p.Ternary('umad',$weightAt,$start,[PscDxbcOperand]::Bits([long]$inputs*$taps),$lane)
        $p.Unary('mov',$tap,$zero)
        $p.Loop()
        $p.Binary('uge',$cond,$tap,[PscDxbcOperand]::Bits($taps)); $p.BreakIf($cond)
        $p.Ternary('umad',$tmp,$tap,[PscDxbcOperand]::Bits($inputs),$zero)
        $p.Ternary('umad',$addr,$tap,[PscDxbcOperand]::Bits(4),$zero)
        $p.Load($offset,3,$addr)
        $p.Unary('mov',$ch,$zero)
        $p.Loop()
        $p.Binary('uge',$cond,$ch,[PscDxbcOperand]::Bits($inputs)); $p.BreakIf($cond)
        $p.Binary('iadd',$addr,$base,$offset)
        $p.Binary('iadd',$addr,$addr,$ch)
        $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero)
        $p.Load($value,0,$addr)
        $p.Binary('iadd',$addr,$tmp,$ch)
        $p.Ternary('umad',$addr,$addr,$span,$weightAt)
        $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero)
        $p.Load($weight,1,$addr)
        $p.Ternary('mad',$sum,$value,$weight,$sum)
        $p.Binary('iadd',$ch,$ch,$one); $p.EndLoop()
        $p.Binary('iadd',$tap,$tap,$one); $p.EndLoop()
        $p.Ternary('umad',$outAddress,$row,[PscDxbcOperand]::Bits($outRow),[PscDxbcOperand]::Bits($outAt))
        $p.Ternary('umad',$outAddress,$col,[PscDxbcOperand]::Bits($outStep),$outAddress)
        $p.Binary('iadd',$outAddress,$outAddress,$outChannel)
        $p.Ternary('umad',$outAddress,$outAddress,[PscDxbcOperand]::Bits(4),$zero)
        $p.Store(0,$outAddress,$sum)
        $p.EndIf(); $p.EndIf(); $p.EndIf()
        return $p.Build()
    }
}

# Coordinates are supplied through the final SRV so a dispatch can be divided
# into bounded pieces without changing the compiled kernel.
class DemucsOpsShader {
    static [void] Bounds([PscDxbcCompute]$p,[int]$slot,[int]$nx,[int]$ny,[int]$nz){
        [PscDxbcOperand]$addr=[PscDxbcOperand]::Reg(4)
        [PscDxbcOperand]$cond=[PscDxbcOperand]::Reg(3)
        for([int]$axis=0;$axis -lt 3;$axis++){
            [PscDxbcOperand]$coord=[PscDxbcOperand]::Reg($axis)
            $p.Load($coord,$slot,[PscDxbcOperand]::Bits(4*$axis))
            $p.Binary('iadd',$coord,$coord,[PscDxbcOperand]::Thread($axis))
            [int]$n=if($axis -eq 0){$nx}elseif($axis -eq 1){$ny}else{$nz}
            $p.Binary('ult',$cond,$coord,[PscDxbcOperand]::Bits($n));$p.IfNonzero($cond)
        }
    }
    static [void] EndBounds([PscDxbcCompute]$p){$p.EndIf();$p.EndIf();$p.EndIf()}

    # Each work item reduces at most 128 floats or 128 partial pairs.
    static [byte[]] Stats([int]$count,[int]$groups,[bool]$pairs){
        if($count -le 0 -or $groups -le 0 -or [long]$count*$groups -gt 268435455){throw [ArgumentOutOfRangeException]::new('stats')}
        [int]$blocks=[int][Math]::Ceiling($count/128.0)
        [PscDxbcCompute]$p=[PscDxbcCompute]::Create(64,1,1,16,2,1)
        [PscDxbcOperand]$block=[PscDxbcOperand]::Reg(0);[PscDxbcOperand]$group=[PscDxbcOperand]::Reg(1)
        [PscDxbcOperand]$cond=[PscDxbcOperand]::Reg(3);[PscDxbcOperand]$addr=[PscDxbcOperand]::Reg(4)
        [PscDxbcOperand]$i=[PscDxbcOperand]::Reg(5);[PscDxbcOperand]$j=[PscDxbcOperand]::Reg(6)
        [PscDxbcOperand]$v=[PscDxbcOperand]::Reg(7);[PscDxbcOperand]$sum=[PscDxbcOperand]::Reg(8)
        [PscDxbcOperand]$sq=[PscDxbcOperand]::Reg(9);[PscDxbcOperand]$v2=[PscDxbcOperand]::Reg(10)
        [PscDxbcOperand]$zero=[PscDxbcOperand]::Bits(0);[PscDxbcOperand]$one=[PscDxbcOperand]::Bits(1)
        [DemucsOpsShader]::Bounds($p,1,$blocks,$groups,1)
        $p.Ternary('umad',$i,$block,[PscDxbcOperand]::Bits(128),$zero)
        $p.Unary('mov',$j,$zero);$p.Unary('mov',$sum,$zero);$p.Unary('mov',$sq,$zero)
        $p.Loop();$p.Binary('uge',$cond,$j,[PscDxbcOperand]::Bits(128));$p.BreakIf($cond)
        $p.Binary('iadd',$cond,$i,$j);$p.Binary('uge',$cond,$cond,[PscDxbcOperand]::Bits($count));$p.BreakIf($cond)
        $p.Ternary('umad',$addr,$group,[PscDxbcOperand]::Bits($count),$i);$p.Binary('iadd',$addr,$addr,$j)
        if($pairs){
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(8),$zero);$p.Load($v,0,$addr)
            $p.Binary('iadd',$addr,$addr,[PscDxbcOperand]::Bits(4));$p.Load($v2,0,$addr)
            $p.Binary('add',$sum,$sum,$v);$p.Binary('add',$sq,$sq,$v2)
        }else{
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($v,0,$addr)
            $p.Binary('add',$sum,$sum,$v);$p.Ternary('mad',$sq,$v,$v,$sq)
        }
        $p.Binary('iadd',$j,$j,$one);$p.EndLoop()
        $p.Ternary('umad',$addr,$group,[PscDxbcOperand]::Bits($blocks),$block)
        $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(8),$zero);$p.Store(0,$addr,$sum)
        $p.Binary('iadd',$addr,$addr,[PscDxbcOperand]::Bits(4));$p.Store(0,$addr,$sq)
        [DemucsOpsShader]::EndBounds($p)
        return $p.Build()
    }

    # Values are packed by place and channel. Groups contain a fixed number
    # of places. Statistics are sum and sum of squares for each group.
    static [byte[]] Element([string]$kind,[int]$channels,[int]$places,[int]$groups,[int]$count,[bool]$keep){
        if($channels -le 0 -or $places -le 0 -or $groups -le 0 -or $count -le 0 -or
           [long]$channels*$places*$groups -gt 268435455){throw [ArgumentOutOfRangeException]::new('element')}
        [PscDxbcCompute]$p=[PscDxbcCompute]::Create(64,1,1,20,5,1)
        [PscDxbcOperand]$ch=[PscDxbcOperand]::Reg(0);[PscDxbcOperand]$place=[PscDxbcOperand]::Reg(1)
        [PscDxbcOperand]$group=[PscDxbcOperand]::Reg(2);[PscDxbcOperand]$addr=[PscDxbcOperand]::Reg(4)
        [PscDxbcOperand]$idx=[PscDxbcOperand]::Reg(5);[PscDxbcOperand]$a=[PscDxbcOperand]::Reg(6)
        [PscDxbcOperand]$b=[PscDxbcOperand]::Reg(7);[PscDxbcOperand]$c=[PscDxbcOperand]::Reg(8)
        [PscDxbcOperand]$mean=[PscDxbcOperand]::Reg(9);[PscDxbcOperand]$inv=[PscDxbcOperand]::Reg(10)
        [PscDxbcOperand]$tmp=[PscDxbcOperand]::Reg(11);[PscDxbcOperand]$zero=[PscDxbcOperand]::Bits(0)
        [DemucsOpsShader]::Bounds($p,4,$channels,$places,$groups)
        $p.Ternary('umad',$idx,$group,[PscDxbcOperand]::Bits($places),$place)
        $p.Ternary('umad',$idx,$idx,[PscDxbcOperand]::Bits($channels),$ch)
        if($kind -ceq 'Gate'){
            $p.Ternary('umad',$addr,$idx,[PscDxbcOperand]::Bits(2),$zero)
            $p.Unary('negint',$tmp,$ch);$p.Binary('iadd',$addr,$addr,$tmp)
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            $p.Binary('iadd',$addr,$addr,[PscDxbcOperand]::Bits([long]$channels*4));$p.Load($b,0,$addr)
            $p.Binary('maximum',$b,$b,[PscDxbcOperand]::Float(-87));$p.Binary('minimum',$b,$b,[PscDxbcOperand]::Float(87))
            $p.Binary('mul',$b,$b,[PscDxbcOperand]::Float(-1.4426950408889634));$p.Unary('exp2',$b,$b)
            $p.Binary('add',$b,$b,[PscDxbcOperand]::Float(1));$p.Binary('div',$a,$a,$b)
            if($keep){
                $p.Ternary('umad',$addr,$ch,[PscDxbcOperand]::Bits(4),$zero);$p.Load($c,2,$addr)
                $p.Ternary('umad',$addr,$idx,[PscDxbcOperand]::Bits(4),$zero);$p.Load($b,1,$addr)
                $p.Ternary('mad',$a,$a,$c,$b)
            }
        }else{
            $p.Ternary('umad',$addr,$idx,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            if($kind -ceq 'Add'){
                $p.Load($b,1,$addr)
                $p.Ternary('umad',$addr,$ch,[PscDxbcOperand]::Bits(4),$zero);$p.Load($c,2,$addr)
                $p.Ternary('mad',$a,$b,$c,$a)
            }elseif($kind -ceq 'Center'){
                $p.Load($mean,3,$zero);$p.Load($inv,3,[PscDxbcOperand]::Bits(4))
                $p.Binary('mul',$mean,$mean,[PscDxbcOperand]::Float(-1))
                $p.Binary('add',$a,$a,$mean);$p.Binary('mul',$a,$a,$inv)
            }elseif($kind -ceq 'Normalize'){
                $p.Ternary('umad',$addr,$group,[PscDxbcOperand]::Bits(8),$zero);$p.Load($mean,3,$addr)
                $p.Binary('iadd',$addr,$addr,[PscDxbcOperand]::Bits(4));$p.Load($inv,3,$addr)
                $p.Binary('div',$mean,$mean,[PscDxbcOperand]::Float($count))
                $p.Binary('div',$inv,$inv,[PscDxbcOperand]::Float($count))
                $p.Ternary('mad',$inv,$mean,[PscDxbcOperand]::Float(-1),$inv)
                $p.Binary('maximum',$inv,$inv,[PscDxbcOperand]::Float(0));$p.Binary('add',$inv,$inv,[PscDxbcOperand]::Float(0.00001))
                $p.Unary('rsqrt',$inv,$inv);$p.Binary('mul',$mean,$mean,[PscDxbcOperand]::Float(-1))
                $p.Binary('add',$a,$a,$mean);$p.Binary('mul',$a,$a,$inv)
                $p.Ternary('umad',$addr,$ch,[PscDxbcOperand]::Bits(4),$zero);$p.Load($b,1,$addr);$p.Load($c,2,$addr)
                $p.Ternary('mad',$a,$a,$b,$c)
            }else{throw [ArgumentException]::new('Unknown element operation')}
        }
        $p.Ternary('umad',$addr,$idx,[PscDxbcOperand]::Bits(4),$zero);$p.Store(0,$addr,$a)
        [DemucsOpsShader]::EndBounds($p)
        return $p.Build()
    }
    # Eight heads of 48 channels, with separate score, softmax and value passes.
    static [byte[]] Attention([string]$kind,[int]$queries,[int]$keys){
        if($queries -le 0 -or $keys -le 0 -or [long]$queries*$keys*8 -gt 268435455 -or
           [long]$keys*768 -gt 268435455 -or [long]$queries*384 -gt 268435455){throw [ArgumentOutOfRangeException]::new('attention')}
        [PscDxbcCompute]$p=[PscDxbcCompute]::Create(64,1,1,20,3,1)
        [PscDxbcOperand]$x=[PscDxbcOperand]::Reg(0);[PscDxbcOperand]$y=[PscDxbcOperand]::Reg(1)
        [PscDxbcOperand]$h=[PscDxbcOperand]::Reg(2);[PscDxbcOperand]$cond=[PscDxbcOperand]::Reg(3)
        [PscDxbcOperand]$addr=[PscDxbcOperand]::Reg(4);[PscDxbcOperand]$at=[PscDxbcOperand]::Reg(5)
        [PscDxbcOperand]$i=[PscDxbcOperand]::Reg(6);[PscDxbcOperand]$a=[PscDxbcOperand]::Reg(7)
        [PscDxbcOperand]$b=[PscDxbcOperand]::Reg(8);[PscDxbcOperand]$sum=[PscDxbcOperand]::Reg(9)
        [PscDxbcOperand]$max=[PscDxbcOperand]::Reg(10);[PscDxbcOperand]$base=[PscDxbcOperand]::Reg(11)
        [PscDxbcOperand]$tmp=[PscDxbcOperand]::Reg(12);[PscDxbcOperand]$zero=[PscDxbcOperand]::Bits(0)
        [PscDxbcOperand]$one=[PscDxbcOperand]::Bits(1)
        if($kind -ceq 'Scores'){
            [DemucsOpsShader]::Bounds($p,2,$keys,$queries,8)
            # x is key, y is query, h is head.
            $p.Ternary('umad',$base,$y,[PscDxbcOperand]::Bits(384),$zero)
            $p.Ternary('umad',$base,$h,[PscDxbcOperand]::Bits(48),$base)
            $p.Ternary('umad',$at,$x,[PscDxbcOperand]::Bits(768),[PscDxbcOperand]::Bits(0))
            $p.Ternary('umad',$at,$h,[PscDxbcOperand]::Bits(48),$at)
            $p.Unary('mov',$i,$zero);$p.Unary('mov',$sum,$zero)
            $p.Loop();$p.Binary('uge',$cond,$i,[PscDxbcOperand]::Bits(48));$p.BreakIf($cond)
            $p.Binary('iadd',$addr,$base,$i);$p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            $p.Binary('iadd',$addr,$at,$i);$p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($b,1,$addr)
            $p.Ternary('mad',$sum,$a,$b,$sum);$p.Binary('iadd',$i,$i,$one);$p.EndLoop()
            $p.Ternary('umad',$addr,$h,[PscDxbcOperand]::Bits($queries),$y)
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits($keys),$x)
        }elseif($kind -ceq 'Softmax'){
            # x is query, y is head.
            [DemucsOpsShader]::Bounds($p,2,$queries,8,1)
            $p.Ternary('umad',$base,$y,[PscDxbcOperand]::Bits($queries),$x)
            $p.Ternary('umad',$base,$base,[PscDxbcOperand]::Bits($keys),$zero)
            $p.Unary('mov',$i,$zero);$p.Unary('mov',$max,[PscDxbcOperand]::Float(-1e30))
            $p.Loop();$p.Binary('uge',$cond,$i,[PscDxbcOperand]::Bits($keys));$p.BreakIf($cond)
            $p.Binary('iadd',$addr,$base,$i);$p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            $p.Binary('maximum',$max,$max,$a);$p.Binary('iadd',$i,$i,$one);$p.EndLoop()
            $p.Binary('mul',$max,$max,[PscDxbcOperand]::Float(-1))
            $p.Unary('mov',$i,$zero);$p.Unary('mov',$sum,$zero)
            $p.Loop();$p.Binary('uge',$cond,$i,[PscDxbcOperand]::Bits($keys));$p.BreakIf($cond)
            $p.Binary('iadd',$addr,$base,$i);$p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            $p.Binary('add',$a,$a,$max);$p.Binary('mul',$a,$a,[PscDxbcOperand]::Float(0.20824360463036))
            $p.Unary('exp2',$a,$a);$p.Binary('add',$sum,$sum,$a)
            $p.Binary('iadd',$i,$i,$one);$p.EndLoop()
            $p.Unary('mov',$i,$zero)
            $p.Loop();$p.Binary('uge',$cond,$i,[PscDxbcOperand]::Bits($keys));$p.BreakIf($cond)
            $p.Binary('iadd',$addr,$base,$i);$p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            $p.Binary('add',$a,$a,$max);$p.Binary('mul',$a,$a,[PscDxbcOperand]::Float(0.20824360463036))
            $p.Unary('exp2',$a,$a);$p.Binary('div',$a,$a,$sum);$p.Store(0,$addr,$a)
            $p.Binary('iadd',$i,$i,$one);$p.EndLoop()
            [DemucsOpsShader]::EndBounds($p)
            return $p.Build()
        }elseif($kind -ceq 'Values'){
            # x is channel within a head, y is query, h is head.
            [DemucsOpsShader]::Bounds($p,2,48,$queries,8)
            $p.Unary('mov',$i,$zero);$p.Unary('mov',$sum,$zero)
            $p.Loop();$p.Binary('uge',$cond,$i,[PscDxbcOperand]::Bits($keys));$p.BreakIf($cond)
            $p.Ternary('umad',$addr,$h,[PscDxbcOperand]::Bits($queries),$y)
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits($keys),$i)
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($a,0,$addr)
            $p.Ternary('umad',$addr,$i,[PscDxbcOperand]::Bits(768),[PscDxbcOperand]::Bits(384))
            $p.Ternary('umad',$addr,$h,[PscDxbcOperand]::Bits(48),$addr);$p.Binary('iadd',$addr,$addr,$x)
            $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Load($b,1,$addr)
            $p.Ternary('mad',$sum,$a,$b,$sum);$p.Binary('iadd',$i,$i,$one);$p.EndLoop()
            $p.Ternary('umad',$addr,$y,[PscDxbcOperand]::Bits(384),$x)
            $p.Ternary('umad',$addr,$h,[PscDxbcOperand]::Bits(48),$addr)
        }else{throw [ArgumentException]::new('Unknown attention pass')}
        $p.Ternary('umad',$addr,$addr,[PscDxbcOperand]::Bits(4),$zero);$p.Store(0,$addr,$sum)
        [DemucsOpsShader]::EndBounds($p)
        return $p.Build()
    }
}

# Executes model kernels on an explicitly supplied D3D12 device. The PSC context
# retains the device and owns all native resources until disposal.
class DemucsNative {
    hidden [PscD3D12Compute] $Compute
    hidden [bool] $Faulted
    hidden [System.Threading.CancellationTokenSource] $Cancellation
    [long] $Dispatches

    static [DemucsNative] Open([IntPtr]$device){
        return [DemucsNative]::Open($device,$null)
    }
    static [DemucsNative] Open([IntPtr]$device,[System.Threading.CancellationTokenSource]$cancellation){
        if($device -eq [IntPtr]::Zero){throw [ArgumentException]::new('An explicitly selected D3D12 device is required')}
        if($null -ne $cancellation -and $cancellation.IsCancellationRequested){throw [OperationCanceledException]::new()}
        [DemucsNative]$native=[DemucsNative]::new()
        $native.Cancellation=$cancellation
        $native.Compute=[PscD3D12Compute]::Open($device)
        return $native
    }
    static hidden [byte[]] FloatBytes([float[]]$values){
        [byte[]]$bytes=[byte[]]::new($values.Length*4)
        [Buffer]::BlockCopy($values,0,$bytes,0,$bytes.Length)
        return $bytes
    }
    static hidden [byte[]] IntBytes([int[]]$values){
        [byte[]]$bytes=[byte[]]::new($values.Length*4)
        [Buffer]::BlockCopy($values,0,$bytes,0,$bytes.Length)
        return $bytes
    }
    hidden [void] Check(){
        if($null -eq $this.Compute -or $this.Faulted){throw 'The native Demucs context is closed or faulted'}
        if($null -ne $this.Cancellation -and $this.Cancellation.IsCancellationRequested){throw [OperationCanceledException]::new()}
    }
    hidden [void] WaitFence(){
        # A cancellation never releases resources still in use by the queue.
        for([int]$second=0;$second -lt 120;$second++){
            if($this.Compute.Wait(1000)){return}
        }
        throw 'Native Demucs fence did not complete within 120 seconds'
    }
    static hidden [float[]] Floats([byte[]]$bytes){
        if(($bytes.Length % 4) -ne 0){throw 'Invalid float buffer'}
        [float[]]$result=[float[]]::new($bytes.Length / 4)
        [Buffer]::BlockCopy($bytes,0,$result,0,$bytes.Length)
        return $result
    }
    # A bounded, fenced dispatch sequence. The last SRV contains the tile origin.
    hidden [byte[]] Run([byte[]]$shader,[byte[][]]$data,[int]$bytes,[int]$nx,[int]$ny,[int]$nz,
                        [int]$tileX,[int]$tileY,[int]$tileZ){
        $this.Check()
        if($bytes -le 0 -or $nx -le 0 -or $ny -le 0 -or $nz -le 0 -or $tileX -lt 64 -or
           ($tileX % 64) -ne 0 -or $tileY -le 0 -or $tileZ -le 0){throw 'Invalid native dispatch'}
        try{
            $pipeline=$this.Compute.CreatePipeline($shader,$data.Length+1,1)
            $this.Compute.Begin()
            [PscD3D12ComputeBuffer[]]$srvs=[PscD3D12ComputeBuffer[]]::new($data.Length+1)
            for([int]$i=0;$i -lt $data.Length;$i++){$srvs[$i]=$this.Compute.Upload($data[$i])}
            $output=$this.Compute.Allocate($bytes)
            [PscD3D12ComputeBuffer[]]$uavs=@($output)
            [PscD3D12Readback]$readback=$null
            [bool]$first=$true
            for([int]$z=0;$z -lt $nz;$z+=$tileZ){
                for([int]$y=0;$y -lt $ny;$y+=$tileY){
                    for([int]$x=0;$x -lt $nx;$x+=$tileX){
                        if($null -ne $this.Cancellation -and $this.Cancellation.IsCancellationRequested){throw [OperationCanceledException]::new()}
                        if(!$first){$this.Compute.Begin()};$first=$false
                        [int[]]$position=@($x,$y,$z)
                        [byte[]]$originBytes=[DemucsNative]::IntBytes($position)
                        $origin=$this.Compute.Upload($originBytes)
                        $srvs[$data.Length]=$origin
                        [int]$cx=[Math]::Min($tileX,$nx-$x);[int]$cy=[Math]::Min($tileY,$ny-$y);[int]$cz=[Math]::Min($tileZ,$nz-$z)
                        $this.Compute.Dispatch($pipeline,$srvs,$uavs,[int][Math]::Ceiling($cx/64.0),$cy,$cz)
                        if($x+$cx -eq $nx -and $y+$cy -eq $ny -and $z+$cz -eq $nz){$readback=$this.Compute.Readback($output)}
                        $this.Compute.Submit();$this.WaitFence();$this.Dispatches++
                        $this.Compute.ReleaseBuffer($origin)
                    }
                }
            }
            [byte[]]$result=$this.Compute.Read($readback)
            $this.Compute.ReleaseReadback($readback)
            foreach($buffer in $srvs){$this.Compute.ReleaseBuffer($buffer)}
            $this.Compute.ReleaseBuffer($output);$this.Compute.ReleasePipeline($pipeline)
            return $result
        }catch{$this.Faulted=$true;throw}
    }
    # Grid packing is a lossless copy. It excludes the guard regions used by CPU grids.
    static hidden [float[]] Pack([DemucsGrid]$grid){
        [int]$rowSize=$grid.Cols*$grid.Step
        [float[]]$packed=[float[]]::new($grid.Rows*$rowSize)
        for([int]$r=0;$r -lt $grid.Rows;$r++){
            [Array]::Copy($grid.V,$grid.At+$r*$grid.Row,$packed,$r*$rowSize,$rowSize)
        }
        return $packed
    }
    static hidden [void] Unpack([float[]]$packed,[DemucsGrid]$grid){
        [int]$rowSize=$grid.Cols*$grid.Step
        if($packed.Length -ne $grid.Rows*$rowSize){throw 'Invalid packed grid'}
        for([int]$r=0;$r -lt $grid.Rows;$r++){
            [Array]::Copy($packed,$r*$rowSize,$grid.V,$grid.At+$r*$grid.Row,$rowSize)
        }
    }
    hidden [float[]] Stats([float[]]$values,[int]$groups,[int]$count){
        if($groups -le 0 -or $count -le 0 -or [long]$groups*$count -ne $values.Length){throw 'Invalid statistics layout'}
        [byte[]]$dataBytes=[DemucsNative]::FloatBytes($values)
        [bool]$pairs=$false
        do{
            [int]$blocks=[int][Math]::Ceiling($count/128.0)
            [byte[]]$shader=[DemucsOpsShader]::Stats($count,$groups,$pairs)
            [byte[][]]$data=[byte[][]]::new(1);$data[0]=$dataBytes
            [int]$tileY=[Math]::Min(128,$groups)
            [int]$tileX=64*[int][Math]::Floor(8192.0/$tileY/64)
            $dataBytes=$this.Run($shader,$data,$groups*$blocks*8,$blocks,$groups,1,$tileX,$tileY,1)
            $count=$blocks;$pairs=$true
        }while($count -gt 1)
        return [DemucsNative]::Floats($dataBytes)
    }
    hidden [float[]] Element([string]$kind,[float[]]$x,[float[]]$other,[float[]]$scale,[float[]]$stats,
                            [int]$channels,[int]$places,[int]$groups,[int]$count,[bool]$keep){
        [byte[][]]$data=[byte[][]]::new(4)
        $data[0]=[DemucsNative]::FloatBytes($x);$data[1]=[DemucsNative]::FloatBytes($other)
        $data[2]=[DemucsNative]::FloatBytes($scale);$data[3]=[DemucsNative]::FloatBytes($stats)
        [byte[]]$shader=[DemucsOpsShader]::Element($kind,$channels,$places,$groups,$count,$keep)
        [int]$tileX=[Math]::Min(1024,64*[int][Math]::Ceiling($channels/64.0))
        [int]$tileY=[Math]::Min(512,[int][Math]::Floor(262144.0/$tileX))
        [int]$tileZ=[Math]::Min(8,[int][Math]::Floor(262144.0/($tileX*$tileY)))
        [byte[]]$result=$this.Run($shader,$data,$channels*$places*$groups*4,$channels,$places,$groups,$tileX,$tileY,$tileZ)
        return [DemucsNative]::Floats($result)
    }
    [double[]] Measure([DemucsGrid]$grid){
        [float[]]$v=[DemucsNative]::Pack($grid)
        [float[]]$s=$this.Stats($v,1,$v.Length)
        [double[]]$answer=[double[]]::new(2);$answer[0]=$s[0];$answer[1]=$s[1]
        return $answer
    }
    [void] NormalizeGrid([DemucsGrid]$x,[DemucsGrid]$y,[DemucsNorm]$norm,[int]$groups,[int]$places,[int]$count){
        if($x.Rows -ne $y.Rows -or $x.Cols -ne $y.Cols -or $x.Step -ne $y.Step -or
           [long]$groups*$places -ne [long]$x.Rows*$x.Cols -or $norm.W.Length -lt $x.Step -or $norm.B.Length -lt $x.Step){throw 'Invalid normalization grid'}
        [float[]]$values=[DemucsNative]::Pack($x)
        [float[]]$stats=$this.Stats($values,$groups,$places*$x.Step)
        [float[]]$result=$this.Element('Normalize',$values,$norm.W,$norm.B,$stats,$x.Step,$places,$groups,$count,$false)
        [DemucsNative]::Unpack($result,$y)
    }
    [void] CenterGrid([DemucsGrid]$grid,[float]$mean,[float]$gain){
        [float[]]$values=[DemucsNative]::Pack($grid)
        [float[]]$stats=[float[]]::new(2);$stats[0]=$mean;$stats[1]=$gain
        [float[]]$result=$this.Element('Center',$values,$values,$values,$stats,$grid.Step,$grid.Rows*$grid.Cols,1,1,$false)
        [DemucsNative]::Unpack($result,$grid)
    }
    [void] AddGrid([DemucsGrid]$x,[DemucsGrid]$y,[float[]]$scale){
        if($x.Rows -ne $y.Rows -or $x.Cols -ne $y.Cols -or $x.Step -ne $y.Step -or $scale.Length -lt $x.Step){throw 'Invalid addition grid'}
        [float[]]$a=[DemucsNative]::Pack($x);[float[]]$b=[DemucsNative]::Pack($y)
        [float[]]$result=$this.Element('Add',$a,$b,$scale,$scale,$x.Step,$x.Rows*$x.Cols,1,1,$false)
        [DemucsNative]::Unpack($result,$x)
    }
    [void] GateGrid([DemucsGrid]$x,[DemucsGrid]$y,[float[]]$scale,[bool]$keep){
        if($x.Rows -ne $y.Rows -or $x.Cols -ne $y.Cols -or $x.Step -ne 2*$y.Step -or
           ($keep -and $scale.Length -lt $y.Step)){throw 'Invalid gate grid'}
        [float[]]$a=[DemucsNative]::Pack($x);[float[]]$b=[DemucsNative]::Pack($y)
        [float[]]$result=$this.Element('Gate',$a,$b,$scale,$scale,$y.Step,$y.Rows*$y.Cols,1,1,$keep)
        [DemucsNative]::Unpack($result,$y)
    }
    [void] GeluGrid([DemucsGrid]$grid,[float[]]$poly){
        [float[]]$values=[DemucsNative]::Pack($grid)
        $this.Gelu($values,0,$values.Length,$poly)
        [DemucsNative]::Unpack($values,$grid)
    }
    [void] Attend([DemucsGrid]$query,[DemucsGrid]$kv,[DemucsGrid]$output){
        if($query.Step -ne 384 -or $kv.Step -ne 768 -or $output.Step -ne 384 -or
           $output.Rows -ne $query.Rows -or $output.Cols -ne $query.Cols){throw 'Invalid attention grids'}
        [int]$q=$query.Rows*$query.Cols;[int]$k=$kv.Rows*$kv.Cols
        [float[]]$queries=[DemucsNative]::Pack($query);[float[]]$keys=[DemucsNative]::Pack($kv)
        [byte[][]]$data=[byte[][]]::new(2)
        $data[0]=[DemucsNative]::FloatBytes($queries);$data[1]=[DemucsNative]::FloatBytes($keys)
        [byte[]]$shader=[DemucsOpsShader]::Attention('Scores',$q,$k)
        [byte[]]$scores=$this.Run($shader,$data,$q*$k*8*4,$k,$q,8,512,64,1)
        $data[0]=$scores;$data[1]=$scores
        $shader=[DemucsOpsShader]::Attention('Softmax',$q,$k)
        [byte[]]$probabilities=$this.Run($shader,$data,$q*$k*8*4,$q,8,1,512,1,1)
        $data[0]=$probabilities;$data[1]=[DemucsNative]::FloatBytes($keys)
        $shader=[DemucsOpsShader]::Attention('Values',$q,$k)
        [byte[]]$result=$this.Run($shader,$data,$q*384*4,48,$q,8,64,32,1)
        [DemucsNative]::Unpack([DemucsNative]::Floats($result),$output)
    }
    # Raw MixTile operation, using the same packed weights and signed tap offsets.
    [void] Mix([DemucsGrid]$x,[DemucsMixer]$mix,[int[]]$taps,[DemucsGrid]$y,[int]$down,[int]$along){
        $this.Check()
        if($null -eq $x -or $null -eq $mix -or $null -eq $taps -or $null -eq $y -or
           $taps.Length -eq 0 -or $down -le 0 -or $along -le 0 -or $mix.Ins -le 0 -or $mix.Step -le 0 -or
           $mix.Pair -le 0 -or $mix.Bias.Length -ne $mix.Step -or $y.Step -lt $mix.Step -or
           [long]$mix.Ins*$taps.Length*$mix.Step -ne $mix.Weight.Length){throw 'Invalid native mix layout'}
        [int]$least=$taps[0]; [int]$most=$taps[0]
        foreach($tap in $taps){$least=[Math]::Min($least,$tap);$most=[Math]::Max($most,$tap)}
        [long]$first=[long]$x.At+$least
        [long]$last=[long]$x.At+([long]$y.Rows-1)*$down*$x.Row+([long]$y.Cols-1)*$along*$x.Step+$most+$mix.Ins
        [long]$end=[long]$y.At+([long]$y.Rows-1)*$y.Row+([long]$y.Cols-1)*$y.Step+$mix.Step
        if($y.Rows -le 0 -or $y.Cols -le 0 -or $first -lt 0 -or $last -gt $x.V.Length -or $end -gt $y.V.Length){
            throw 'Native mix addresses exceed their grids'
        }
        [byte[]]$shader=[DemucsPackedMixShader]::Build($x.At,$x.Row,$x.Step,$y.At,$y.Row,$y.Step,
            $y.Rows,$y.Cols,$mix.Step,$mix.Ins,$taps.Length,$down,$along,$mix.Pair)
        try{
            $pipeline=$this.Compute.CreatePipeline($shader,5,1)
            $this.Compute.Begin()
            $inputBuffer=$this.Compute.Upload([DemucsNative]::FloatBytes($x.V))
            $weightBuffer=$this.Compute.Upload([DemucsNative]::FloatBytes($mix.Weight))
            $biasBuffer=$this.Compute.Upload([DemucsNative]::FloatBytes($mix.Bias))
            $tapBuffer=$this.Compute.Upload([DemucsNative]::IntBytes($taps))
            # Preserve other parts of a shared or transposed destination grid.
            $outputBuffer=$this.Compute.Upload([DemucsNative]::FloatBytes($y.V))
            [long]$workPerGroup=64L*$mix.Ins*$taps.Length
            [int]$channelTile=[int][Math]::Min([long]$mix.Step,[Math]::Max(1L,4000000L/$workPerGroup))
            [int]$columnTile=64*[int][Math]::Min(32L,[Math]::Max(1L,4000000L/($workPerGroup*$channelTile)))
            [int]$rowTile=[int][Math]::Min(16L,[Math]::Max(1L,4000000L/($workPerGroup*$channelTile*($columnTile/64))))
            [bool]$firstTile=$true
            [PscD3D12Readback]$readback=$null
            for([int]$r=0;$r -lt $y.Rows;$r+=$rowTile){
                for([int]$c=0;$c -lt $y.Cols;$c+=$columnTile){
                    for([int]$ch=0;$ch -lt $mix.Step;$ch+=$channelTile){
                        if($null -ne $this.Cancellation -and $this.Cancellation.IsCancellationRequested){throw [OperationCanceledException]::new()}
                        if(!$firstTile){$this.Compute.Begin()}
                        $firstTile=$false
                        [byte[]]$origin=[DemucsNative]::IntBytes([int[]]@($r,$c,$ch))
                        $tile=$this.Compute.Upload($origin)
                        [int]$nr=[Math]::Min($rowTile,$y.Rows-$r)
                        [int]$nc=[Math]::Min($columnTile,$y.Cols-$c)
                        [int]$nz=[Math]::Min($channelTile,$mix.Step-$ch)
                        [PscD3D12ComputeBuffer[]]$srvs=@($inputBuffer,$weightBuffer,$biasBuffer,$tapBuffer,$tile)
                        [PscD3D12ComputeBuffer[]]$uavs=@($outputBuffer)
                        $this.Compute.Dispatch($pipeline,$srvs,$uavs,[int][Math]::Ceiling($nc/64.0),$nr,$nz)
                        if($r+$nr -eq $y.Rows -and $c+$nc -eq $y.Cols -and $ch+$nz -eq $mix.Step){
                            $readback=$this.Compute.Readback($outputBuffer)
                        }
                        $this.Compute.Submit()
                        $this.WaitFence()
                        $this.Dispatches++
                        $this.Compute.ReleaseBuffer($tile)
                    }
                }
            }
            [byte[]]$result=$this.Compute.Read($readback)
            [Buffer]::BlockCopy($result,0,$y.V,0,$result.Length)
            $this.Compute.ReleaseReadback($readback)
            $this.Compute.ReleaseBuffer($inputBuffer);$this.Compute.ReleaseBuffer($weightBuffer)
            $this.Compute.ReleaseBuffer($biasBuffer);$this.Compute.ReleaseBuffer($tapBuffer);$this.Compute.ReleaseBuffer($outputBuffer)
            $this.Compute.ReleasePipeline($pipeline)
        }catch{$this.Faulted=$true;throw}
    }
    [void] Gelu([float[]]$values,[int]$start,[int]$count,[float[]]$poly){
        $this.Check()
        if($null -eq $values -or $start -lt 0 -or $count -le 0 -or [long]$start+$count -gt $values.Length){throw 'Invalid native GELU range'}
        [int]$end=$start+$count
        [byte[]]$shader=[DemucsGeluShader]::Build($end,$poly)
        try{
            $pipeline=$this.Compute.CreatePipeline($shader,2,1)
            $this.Compute.Begin()
            [byte[]]$data=[DemucsNative]::FloatBytes($values)
            $inputBuffer=$this.Compute.Upload($data);$outputBuffer=$this.Compute.Upload($data)
            [bool]$firstTile=$true
            [PscD3D12Readback]$readback=$null
            for([int]$at=$start;$at -lt $end;$at+=65536){
                if($null -ne $this.Cancellation -and $this.Cancellation.IsCancellationRequested){throw [OperationCanceledException]::new()}
                if(!$firstTile){$this.Compute.Begin()}
                $firstTile=$false
                $tile=$this.Compute.Upload([DemucsNative]::IntBytes([int[]]@($at)))
                [int]$n=[Math]::Min(65536,$end-$at)
                [PscD3D12ComputeBuffer[]]$srvs=@($inputBuffer,$tile)
                [PscD3D12ComputeBuffer[]]$uavs=@($outputBuffer)
                $this.Compute.Dispatch($pipeline,$srvs,$uavs,[int][Math]::Ceiling($n/64.0),1,1)
                if($at+$n -eq $end){$readback=$this.Compute.Readback($outputBuffer)}
                $this.Compute.Submit()
                $this.WaitFence()
                $this.Dispatches++;$this.Compute.ReleaseBuffer($tile)
            }
            [byte[]]$result=$this.Compute.Read($readback)
            [Buffer]::BlockCopy($result,0,$values,0,$result.Length)
            $this.Compute.ReleaseReadback($readback);$this.Compute.ReleaseBuffer($inputBuffer)
            $this.Compute.ReleaseBuffer($outputBuffer);$this.Compute.ReleasePipeline($pipeline)
        }catch{$this.Faulted=$true;throw}
    }
    [void] Dispose(){
        if($null -ne $this.Compute){$this.Compute.Dispose();$this.Compute=$null}
    }
}

class DemucsModel {
    [DemucsCrew] $Crew
    [DemucsNative] $Native
    hidden [bool] $NativeClosed
    [System.Collections.Generic.Dictionary[string,DemucsMixer]] $Mixers
    [System.Collections.Generic.Dictionary[string,DemucsNorm]] $Norms
    [System.Collections.Generic.Dictionary[string,float[]]] $Scales
    [System.Collections.Generic.List[DemucsGrid]] $Spare
    [float[]] $Ones
    [float[]] $Gelu
    [float[]] $Window
    [float[]] $WindowBack
    [float[]] $Cos
    [float[]] $Sin
    [DemucsGrid] $Frequencies
    [DemucsGrid] $Positions
    [DemucsGrid] $PositionsT
    [byte[]] $FileBytes
    [string] $Header
    [float[]] $ValueOf
    # For Test-SplitSong.ps1: a model without weights, whose stems are known shares of what it is given, and the loudest number it was given.
    [bool] $StandIn
    [double] $Loudest

    # ---- grids ----
    [DemucsGrid] Room([string] $kind, [int] $size) {
        for ([int] $i = $this.Spare.Count - 1; $i -ge 0; $i--) {
            if ([string]::Equals($this.Spare[$i].Kind, $kind)) { [DemucsGrid] $had = $this.Spare[$i]; $this.Spare.RemoveAt($i); return $had }
        }
        [DemucsGrid] $g = [DemucsGrid]::new()
        $g.Kind = $kind
        $g.V = [float[]]::new($size)
        return $g
    }
    [DemucsGrid] Grid([int] $rows, [int] $cols, [int] $step) {
        [int] $edge = 0
        if ($rows -gt 1) { $edge = 2 }
        [int] $row = ($cols + 16) * $step
        [DemucsGrid] $g = $this.Room($rows.ToString() + ' by ' + $cols.ToString() + ' by ' + $step.ToString(), ($rows + 2 * $edge) * $row)
        $g.Rows = $rows
        $g.Cols = $cols
        $g.Step = $step
        $g.Tiles = [Math]::Ceiling([double]$cols / 48)
        $g.Row = $row
        $g.At = $edge * $row + 8 * $step
        return $g
    }
    [void] Free([DemucsGrid] $g) { $this.Spare.Add($g) }

    # ---- the author's file ----
    # A .safetensors file: eight bytes that say how long its header is, the header, and the numbers, which are 16-bit here.
    [float[]] Read([string] $name) {
        [int] $at = $this.Header.IndexOf('"' + $name + '"', [StringComparison]::Ordinal)
        if ($at -lt 0) { throw [ArgumentException]::new('The weights have no ' + $name) }
        [int] $stop = $this.Header.IndexOf('}', $at)
        [string] $entry = $this.Header.Substring($at, $stop - $at)
        if ($entry.IndexOf('"F16"', [StringComparison]::Ordinal) -lt 0) { throw [ArgumentException]::new($name + ' is not 16-bit') }
        [int] $open = $entry.IndexOf('[', $entry.IndexOf('data_offsets', [StringComparison]::Ordinal))
        [int] $comma = $entry.IndexOf(',', $open)
        [int] $from = [int]::Parse($entry.Substring($open + 1, $comma - $open - 1).Trim())
        [int] $to = [int]::Parse($entry.Substring($comma + 1, $entry.IndexOf(']', $comma) - $comma - 1).Trim())
        [int] $p = 8 + $this.Header.Length + $from
        [float[]] $x = [float[]]::new([int](($to - $from) / 2))
        for ([int] $i = 0; $i -lt $x.Length; $i++) { $x[$i] = $this.ValueOf[[int]$this.FileBytes[$p] + 256 * [int]$this.FileBytes[$p + 1]]; $p += 2 }
        return $x
    }
    # There are only 65,536 different 16-bit numbers, so their values are looked up.
    static [float[]] Halves() {
        [float[]] $v = [float[]]::new(65536)
        for ([int] $i = 0; $i -lt 65536; $i++) {
            [int] $power = ($i -shr 10) -band 31
            [double] $x = $i -band 1023
            if ($power -eq 0) { $x = $x / 16777216 }
            else { $x = ($x + 1024) * [Math]::Pow(2, $power - 25) }
            if ($i -ge 32768) { $x = -$x }
            $v[$i] = [float]$x
        }
        return $v
    }
    static [int] Pad([int] $n) { return [int][Math]::Ceiling([double]$n / [System.Runtime.Intrinsics.Vector512[float]]::Count) * [System.Runtime.Intrinsics.Vector512[float]]::Count }
    # One number a channel, with each half padded to a whole number of vectors.
    [float[]] Channels([float[]] $x, [int] $first, [int] $many, [int] $halves) {
        [int] $n = $many / $halves
        [int] $padded = [DemucsModel]::Pad($n)
        [float[]] $y = [float[]]::new($halves * $padded)
        for ([int] $h = 0; $h -lt $halves; $h++) { [Array]::Copy($x, $first + $h * $n, $y, $h * $padded, $n) }
        return $y
    }
    # Lays weights out for MixTile: groups of two vectors of outputs, and in each group a row for every input of every place. Where a weight lies in the
    # author's table is first + out * outStep + in * inStep + what $offsets says for the place.
    [DemucsMixer] Table([float[]] $w, [int] $first, [int] $outs, [int] $outStep, [int] $ins, [int] $inStep, [int[]] $offsets, [int] $halves, [float[]] $bias) {
        [int] $pair = 2 * [System.Runtime.Intrinsics.Vector512[float]]::Count
        [int] $real = $outs / $halves
        [int] $half = [DemucsModel]::Pad($real)
        [int] $padded = $half * $halves
        [int] $rows = $ins * $offsets.Length
        [float[]] $to = [float[]]::new($rows * $padded)
        for ([int] $o = 0; $o -lt $outs; $o++) {
            [int] $h = [Math]::Floor([double]$o / $real)
            [int] $p = $h * $half + $o - $h * $real
            [int] $lane = $p % $pair
            [int] $start = $p - $lane
            [int] $span = [Math]::Min($pair, $padded - $start)
            [int] $q = $start * $rows + $lane
            for ([int] $k = 0; $k -lt $offsets.Length; $k++) {
                [int] $a = $first + $o * $outStep + $offsets[$k]
                for ([int] $n = 0; $n -lt $ins; $n++) { $to[$q] = $w[$a]; $a += $inStep; $q += $span }
            }
        }
        [DemucsMixer] $m = [DemucsMixer]::new()
        $m.Weight = $to
        $m.Bias = $bias
        $m.Ins = $ins
        $m.Step = $padded
        $m.Pair = $pair
        return $m
    }
    # A convolution or linear layer: [out, in, places].
    [void] AddMixer([string] $name, [int] $places, [int] $halves) {
        [float[]] $w = $this.Read($name + '.weight')
        [float[]] $b = $this.Read($name + '.bias')
        [int] $ins = $w.Length / $b.Length / $places
        [int[]] $offsets = [int[]]::new($places)
        for ([int] $p = 0; $p -lt $places; $p++) { $offsets[$p] = $p }
        $this.Mixers.Add($name, $this.Table($w, 0, $b.Length, $ins * $places, $ins, $places, $offsets, $halves, $this.Channels($b, 0, $b.Length, $halves)))
    }
    # Transposed convolution of length 8 and step 4, [in, out, 8], with 2 cut off each end. Each place in the result hears two places of the input,
    # and which eighths of the kernel it uses repeats every 4 places. So it is four ordinary tables with two input places each:
    #   phase 0: this 2, previous 6    phase 1: this 3, previous 7    phase 2: next 0, this 4    phase 3: next 1, this 5
    [void] AddSpread([string] $name) {
        [float[]] $w = $this.Read($name + '.weight')
        [float[]] $b = $this.Read($name + '.bias')
        [int] $outs = $b.Length
        [int] $ins = $w.Length / $outs / 8
        [float[]] $bias = $this.Channels($b, 0, $outs, 1)
        for ([int] $p = 0; $p -lt 4; $p++) {
            [int[]] $offsets = [int[]]::new(2)
            $offsets[0] = ($p + 2) % 4
            $offsets[1] = $offsets[0] + 4
            $this.Mixers.Add($name + '.' + $p.ToString(), $this.Table($w, 0, $outs, 8, $ins, $outs * 8, $offsets, 1, $bias))
        }
    }
    # The author keeps query, key and value under each other. Key and value are always read from the same place, so they stay together.
    [void] AddAttention([string] $name) {
        [float[]] $w = $this.Read($name + '.in_proj_weight')
        [float[]] $b = $this.Read($name + '.in_proj_bias')
        [int[]] $here = [int[]]::new(1)
        $this.Mixers.Add($name + '.query', $this.Table($w, 0, 384, 384, 384, 1, $here, 1, $this.Channels($b, 0, 384, 1)))
        $this.Mixers.Add($name + '.key_value', $this.Table($w, 384 * 384, 768, 384, 384, 1, $here, 1, $this.Channels($b, 384, 768, 1)))
        $this.AddMixer($name + '.out_proj', 1, 1)
    }
    [void] AddNorm([string] $name, [int] $halves) {
        [float[]] $w = $this.Read($name + '.weight')
        [DemucsNorm] $n = [DemucsNorm]::new()
        $n.W = $this.Channels($w, 0, $w.Length, $halves)
        $n.B = $this.Channels($this.Read($name + '.bias'), 0, $w.Length, $halves)
        $this.Norms.Add($name, $n)
    }
    [void] AddScale([string] $name) {
        [float[]] $x = $this.Read($name)
        $this.Scales.Add($name, $this.Channels($x, 0, $x.Length, 1))
    }
    [void] AddResidual([string] $name) {
        for ([int] $i = 0; $i -lt 2; $i++) {
            [string] $q = $name + '.dconv.layers.' + $i.ToString()
            $this.AddMixer($q + '.0', 3, 1)
            $this.AddNorm($q + '.1', 1)
            $this.AddMixer($q + '.3', 1, 2)
            $this.AddNorm($q + '.4', 2)
            $this.AddScale($q + '.6.scale')
        }
    }
    [void] AddSide([string] $letter, [int] $listens) {
        for ([int] $i = 0; $i -lt 4; $i++) {
            [string] $n = $letter + 'encoder.' + $i.ToString()
            $this.AddMixer($n + '.conv', 8, 1)
            $this.AddResidual($n)
            $this.AddMixer($n + '.rewrite', 1, 2)
            $n = $letter + 'decoder.' + $i.ToString()
            $this.AddMixer($n + '.rewrite', $listens, 2)
            $this.AddResidual($n)
            $this.AddSpread($n + '.conv_tr')
        }
    }
    [void] AddListener([string] $side) {
        for ([int] $i = 0; $i -lt 5; $i++) {
            [string] $n = 'crosstransformer.' + $side + '.' + $i.ToString()
            [string] $attention = '.self_attn'
            if ($i % 2 -eq 1) { $attention = '.cross_attn'; $this.AddNorm($n + '.norm3', 1) }
            $this.AddAttention($n + $attention)
            $this.AddNorm($n + '.norm1', 1)
            $this.AddNorm($n + '.norm2', 1)
            $this.AddNorm($n + '.norm_out', 1)
            $this.AddMixer($n + '.linear1', 1, 1)
            $this.AddMixer($n + '.linear2', 1, 1)
            $this.AddScale($n + '.gamma_1.scale')
            $this.AddScale($n + '.gamma_2.scale')
        }
    }

    # ---- what can be worked out ahead ----
    # GELU is x times the share of a bell curve that lies below x. With a = |x|, that is
    #   gelu(x) = max(x, 0) - a * tail(a),   tail(a) = exp(-a*a/2) * smooth(a)
    # and smooth is a gentle curve. Curve fits it in u = 1/(1 + a/3), which runs from 1 down to 0, with Chebyshev points, so that no table of
    # someone else's constants is needed.
    static [double] Smooth([double] $a) {
        [double] $root = [Math]::Sqrt(2 * [Math]::PI)
        if ($a -gt 3) {      # continued fraction for the far tail
            [double] $c = $a
            for ([int] $k = 200; $k -ge 1; $k--) { $c = $a + $k / $c }
            return 1 / $c / $root
        }
        [double] $sum = $a      # below 3, one half minus the area from 0 to a, as a series
        [double] $term = $a
        for ([int] $k = 1; $k -lt 80; $k++) { $term = $term * $a * $a / (2 * $k + 1); $sum += $term }
        return 0.5 * [Math]::Exp($a * $a / 2) - $sum / $root
    }
    static [float[]] Curve() {
        [int] $order = 13
        [double[]] $c = [double[]]::new($order)
        for ([int] $j = 0; $j -lt 64; $j++) {
            [double] $angle = 2 * [Math]::PI * ($j + 0.5) / 128
            [double] $s = [DemucsModel]::Smooth(3 / (0.5 + 0.5 * [Math]::Cos($angle)) - 3)
            for ([int] $k = 0; $k -lt $order; $k++) { $c[$k] += $s * [Math]::Cos($k * $angle) / 32 }
        }
        $c[0] = $c[0] / 2
        # from Chebyshev polynomials in v = 2u - 1 to plain powers of v
        [double[]] $power = [double[]]::new($order)
        [double[]] $older = [double[]]::new($order)
        [double[]] $old = [double[]]::new($order)
        $older[0] = 1
        $old[1] = 1
        $power[0] = $c[0]
        $power[1] = $c[1]
        for ([int] $k = 2; $k -lt $order; $k++) {
            [double[]] $now = [double[]]::new($order)
            for ([int] $i = 0; $i -lt $order; $i++) {
                $now[$i] = -$older[$i]
                if ($i -gt 0) { $now[$i] += 2 * $old[$i - 1] }
                $power[$i] += $c[$k] * $now[$i]
            }
            $older = $old
            $old = $now
        }
        [float[]] $p = [float[]]::new($order)
        for ([int] $i = 0; $i -lt $order; $i++) { $p[$i] = [float]$power[$i] }
        return $p
    }
    [void] Prepare() {
        # Hann window. Going in, it carries the 1/64 that keeps energy the same (64 is the root of 4096). Coming back, it carries 64/4096 and
        # a division by 1.5, because four overlapping squared windows add up to 1.5 everywhere.
        $this.Window = [float[]]::new(4096)
        $this.WindowBack = [float[]]::new(4096)
        $this.Cos = [float[]]::new(4096)
        $this.Sin = [float[]]::new(4096)
        for ([int] $i = 0; $i -lt 4096; $i++) {
            [double] $angle = 2 * [Math]::PI * $i / 4096
            [double] $hann = 0.5 - 0.5 * [Math]::Cos($angle)
            $this.Window[$i] = [float]($hann / 64)
            $this.WindowBack[$i] = [float]($hann / 96)
            $this.Cos[$i] = [float][Math]::Cos($angle)
            $this.Sin[$i] = [float][Math]::Sin($angle)
        }
        $this.Gelu = [DemucsModel]::Curve()
        $this.Ones = [float[]]::new(768)
        [Array]::Fill($this.Ones, [float]1)
        # Positions for the spectrogram: the first half tells the frame, the second half the band.
        [double] $slow = [Math]::Log(10000)
        [DemucsGrid] $g = $this.Grid(8, 336, 384)
        for ([int] $k = 0; $k -lt 96; $k++) {
            [double] $rate = [Math]::Exp(-$slow * $k / 96)
            for ([int] $f = 0; $f -lt 8; $f++) {
                for ([int] $t = 0; $t -lt 336; $t++) {
                    [int] $at = $g.At + $f * $g.Row + $t * 384 + 2 * $k
                    $g.V[$at] = [float][Math]::Sin($t * $rate)
                    $g.V[$at + 1] = [float][Math]::Cos($t * $rate)
                    $g.V[$at + 192] = [float][Math]::Sin($f * $rate)
                    $g.V[$at + 193] = [float][Math]::Cos($f * $rate)
                }
            }
        }
        $this.Positions = $g
        # Positions for the waveform: cosines, then sines.
        $g = $this.Grid(1, 1344, 384)
        for ([int] $k = 0; $k -lt 192; $k++) {
            [double] $rate = [Math]::Exp(-$slow * $k / 191)
            for ([int] $t = 0; $t -lt 1344; $t++) {
                $g.V[$g.At + $t * 384 + $k] = [float][Math]::Cos($t * $rate)
                $g.V[$g.At + $t * 384 + 192 + $k] = [float][Math]::Sin($t * $rate)
            }
        }
        $this.PositionsT = $g
        $this.Spare = [System.Collections.Generic.List[DemucsGrid]]::new()
    }

    static [DemucsModel] Open([byte[]] $raw, [int] $threads) {
        [DemucsModel] $m = [DemucsModel]::new()
        $m.Crew = [DemucsCrew]::Create($threads)
        $m.Mixers = [System.Collections.Generic.Dictionary[string,DemucsMixer]]::new()
        $m.Norms = [System.Collections.Generic.Dictionary[string,DemucsNorm]]::new()
        $m.Scales = [System.Collections.Generic.Dictionary[string,float[]]]::new()
        $m.Spare = [System.Collections.Generic.List[DemucsGrid]]::new()
        $m.Prepare()
        $m.FileBytes = $raw
        $m.Header = [System.Text.Encoding]::Latin1.GetString($raw, 8, [BitConverter]::ToInt32($raw, 0))
        $m.ValueOf = [DemucsModel]::Halves()
        $m.AddSide('', 9)
        $m.AddSide('t', 3)
        $m.AddNorm('crosstransformer.norm_in', 1)
        $m.AddNorm('crosstransformer.norm_in_t', 1)
        $m.AddListener('layers')
        $m.AddListener('layers_t')
        # The frequency table is stored at a tenth of its size and added at a fifth of its strength.
        [float[]] $e = $m.Read('freq_emb.embedding.weight')
        for ([int] $i = 0; $i -lt $e.Length; $i++) { $e[$i] = [float]($e[$i] * 2.0) }
        [DemucsGrid] $g = $m.Grid(512, 336, 48)
        for ([int] $f = 0; $f -lt 512; $f++) { for ([int] $t = 0; $t -lt 336; $t++) { [Array]::Copy($e, $f * 48, $g.V, $g.At + $f * $g.Row + $t * 48, 48) } }
        $m.Frequencies = $g
        $m.FileBytes = $null
        $m.ValueOf = $null
        return $m
    }

    # The caller selects and owns the device. PSC retains it for this model's
    # lifetime. An explicit native model never falls back to the CPU layers.
    static [DemucsModel] OpenNative([byte[]]$raw,[int]$threads,[IntPtr]$device,[System.Threading.CancellationTokenSource]$cancellation){
        [DemucsNative]$context=[DemucsNative]::Open($device,$cancellation)
        try{
            [DemucsModel]$model=[DemucsModel]::Open($raw,$threads)
            $model.Native=$context
            return $model
        }catch{$context.Dispose();throw}
    }
    [void] CloseNative(){
        if($null -ne $this.Native){$this.NativeClosed=$true;$this.Native.Dispose();$this.Native=$null}
    }

    # ---- layers, on grids ----
    [DemucsJob] Job([string] $kind, [DemucsGrid] $x, [DemucsGrid] $y) {
        [DemucsJob] $j = [DemucsJob]::new()
        $j.Kind = $kind
        $j.Model = $this
        $j.GridIn = $x
        $j.GridOut = $y
        return $j
    }
    static [int[]] Reach([int] $first, [int] $many, [int] $jump) {
        [int[]] $taps = [int[]]::new($many)
        for ([int] $i = 0; $i -lt $many; $i++) { $taps[$i] = ($first + $i) * $jump }
        return $taps
    }
    # y = mix of the places of x that $taps names, and then what $then says (DemucsJob.Mix).
    [double[]] Mix([DemucsGrid] $x, [string] $by, [int[]] $taps, [DemucsGrid] $y, [int] $down, [int] $along, [int] $then) {
        if($null -ne $this.Native){
            [DemucsMixer]$mix=$this.Mixers[$by]
            if($then -eq 2){
                [DemucsGrid]$full=$this.Grid($y.Rows,$y.Cols,$mix.Step)
                $this.Native.Mix($x,$mix,$taps,$full,$down,$along)
                $this.Native.GateGrid($full,$y,$this.Ones,$false)
                $this.Free($full)
                return $null
            }
            if($then -lt 0 -or $then -gt 3){throw 'Unknown native mix operation'}
            $this.Native.Mix($x,$mix,$taps,$y,$down,$along)
            if($then -eq 1){$this.Native.GeluGrid($y,$this.Gelu)}
            if($then -eq 3){return $this.Native.Measure($y)}
            return $null
        }
        [DemucsJob] $j = $this.Job('Mix', $x, $y)
        $j.One = $this.Mixers[$by]
        $j.Taps = $taps
        $j.Down = $down
        $j.Along = $along
        $j.Then = $then
        $j.Tile = 48
        if ($j.One.Weight.Length -gt 100000 -and $taps.Length -eq 1 -and $then -ne 3) { $j.Tile = 168 }      # big tables are worth using longer once they are at hand
        [int] $count = $y.Rows * [int][Math]::Ceiling([double]$y.Cols / $j.Tile)
        if ($then -eq 3) { $j.Totals = [double[]]::new(2 * $count) }
        $this.Crew.Run($j, $count)
        return $j.Totals
    }
    [DemucsJob] Each([DemucsGrid] $x, [DemucsGrid] $y, [int] $then) {
        [DemucsJob] $j = $this.Job('Each', $x, $y)
        $j.Then = $then
        return $j
    }
    [void] Add([DemucsGrid] $x, [DemucsGrid] $y) {
        if($null -ne $this.Native){$this.Native.AddGrid($x,$y,$this.Ones);return}
        [DemucsJob] $j = $this.Each($x, $y, 4)
        $j.Scale1 = $this.Ones
        $this.Crew.Run($j, $x.Rows * $x.Tiles)
    }
    [DemucsGrid] Places([DemucsGrid] $x, [string] $norm) {
        [DemucsGrid] $y = $this.Grid($x.Rows, $x.Cols, $x.Step)
        if($null -ne $this.Native){$this.Native.NormalizeGrid($x,$y,$this.Norms[$norm],$x.Rows*$x.Cols,1,$x.Step);return $y}
        [DemucsJob] $j = $this.Each($x, $y, 5)
        $j.Norm1 = $this.Norms[$norm]
        $this.Crew.Run($j, $x.Rows * $x.Tiles)
        return $y
    }
    # Normalises a whole grid as one, from the sums of its tiles.
    [void] Normalize([DemucsGrid] $x, [double[]] $sums, [int] $channels, [string] $norm, [int] $then, [float[]] $scale, [DemucsGrid] $to) {
        if($null -ne $this.Native){
            $this.Native.NormalizeGrid($x,$x,$this.Norms[$norm],1,$x.Rows*$x.Cols,$x.Rows*$x.Cols*$channels)
            if($then -eq 1){$this.Native.GeluGrid($x,$this.Gelu)}
            elseif($then -eq 2){$this.Native.GateGrid($x,$to,$scale,$true)}
            elseif($then -ne 0){throw 'Unknown native normalization operation'}
            return
        }
        [double[]] $level = [DemucsJob]::Join($sums, 0, [int]($sums.Length / 2), [double]$x.Rows * $x.Cols * $channels)
        [DemucsJob] $j = $this.Job('Normalize', $x, $to)
        $j.Means = [double[]]::new(1)
        $j.Variances = [double[]]::new(1)
        $j.Means[0] = $level[0]
        $j.Variances[0] = $level[1]
        $j.PerGroup = $x.Rows
        $j.Norm1 = $this.Norms[$norm]
        $j.Then = $then
        $j.Scale1 = $scale
        $this.Crew.Run($j, $x.Rows * $x.Tiles)
    }

    # Two rounds of: look a little to each side in time through a narrow layer, and add what comes back.
    [void] Residual([DemucsGrid] $x, [string] $name, [int] $channels) {
        for ([int] $i = 0; $i -lt 2; $i++) {
            [string] $q = $name + '.dconv.layers.' + $i.ToString()
            [int[]] $taps = [DemucsModel]::Reach(-1, 3, ($i + 1) * $x.Step)
            [DemucsMixer] $first = $this.Mixers[$q + '.0']
            [DemucsMixer] $second = $this.Mixers[$q + '.3']
            if($null -ne $this.Native -and $x.Rows -gt 1){
                [DemucsGrid]$h=$this.Grid($x.Rows,$x.Cols,$first.Step)
                $null=$this.Mix($x,$q+'.0',$taps,$h,1,1,0)
                $this.Native.NormalizeGrid($h,$h,$this.Norms[$q+'.1'],$x.Rows,$x.Cols,$x.Cols*($channels -shr 3))
                $this.Native.GeluGrid($h,$this.Gelu)
                [DemucsGrid]$wide=$this.Grid($x.Rows,$x.Cols,$second.Step)
                [int[]]$one=[int[]]::new(1)
                $null=$this.Mix($h,$q+'.3',$one,$wide,1,1,0)
                $this.Native.NormalizeGrid($wide,$wide,$this.Norms[$q+'.4'],$x.Rows,$x.Cols,$x.Cols*2*$channels)
                $this.Native.GateGrid($wide,$x,$this.Scales[$q+'.6.scale'],$true)
                $this.Free($h);$this.Free($wide)
                continue
            }
            if ($x.Rows -gt 1) {
                [DemucsJob] $j = $this.Job('Residual', $x, $x)
                $j.Channels = $channels
                $j.Taps = $taps
                $j.One = $first
                $j.Two = $second
                $j.Norm1 = $this.Norms[$q + '.1']
                $j.Norm2 = $this.Norms[$q + '.4']
                $j.Scale1 = $this.Scales[$q + '.6.scale']
                $this.Crew.Run($j, $x.Rows)
                continue
            }
            [int[]] $here = [int[]]::new(1)
            [DemucsGrid] $h = $this.Grid(1, $x.Cols, $first.Step)
            $this.Normalize($h, $this.Mix($x, $q + '.0', $taps, $h, 1, 1, 3), $channels -shr 3, $q + '.1', 1, $this.Ones, $h)
            [DemucsGrid] $y = $this.Grid(1, $x.Cols, $second.Step)
            $this.Normalize($y, $this.Mix($h, $q + '.3', $here, $y, 1, 1, 3), 2 * $channels, $q + '.4', 2, $this.Scales[$q + '.6.scale'], $x)
            $this.Free($h)
            $this.Free($y)
        }
    }
    [DemucsGrid] Encoder([DemucsGrid] $x, [string] $name, [int] $channels) {
        [int] $step = $this.Mixers[$name + '.conv'].Step
        [DemucsGrid] $y = $null
        [double[]] $none = $null
        if ($x.Rows -eq 1) {
            $y = $this.Grid(1, [int][Math]::Ceiling([double]$x.Cols / 4), $step)
            $none = $this.Mix($x, $name + '.conv', [DemucsModel]::Reach(-2, 8, $x.Step), $y, 1, 4, 1)
        } else {
            $y = $this.Grid([int]($x.Rows / 4), $x.Cols, $step)
            $none = $this.Mix($x, $name + '.conv', [DemucsModel]::Reach(-2, 8, $x.Row), $y, 4, 1, 1)
        }
        $this.Residual($y, $name, $channels)
        [int[]] $here = [int[]]::new(1)
        [DemucsGrid] $z = $this.Grid($y.Rows, $y.Cols, [int]($this.Mixers[$name + '.rewrite'].Step / 2))
        $none = $this.Mix($y, $name + '.rewrite', $here, $z, 1, 1, 2)
        $this.Free($y)
        return $z
    }
    [DemucsGrid] Decoder([DemucsGrid] $x, [DemucsGrid] $skip, [string] $name, [int] $channels, [int] $cols, [bool] $last) {
        [bool] $waveform = $x.Rows -eq 1
        [int] $c = $x.Step
        $this.Add($x, $skip)
        [int[]] $taps = [DemucsModel]::Reach(-1, 3, $c)
        if (!$waveform) {
            $taps = [int[]]::new(9)
            for ([int] $i = 0; $i -lt 9; $i++) { $taps[$i] = ([int][Math]::Floor($i / 3.0) - 1) * $x.Row + ($i % 3 - 1) * $c }
        }
        [DemucsGrid] $y = $this.Grid($x.Rows, $x.Cols, [int]($this.Mixers[$name + '.rewrite'].Step / 2))
        [double[]] $none = $this.Mix($x, $name + '.rewrite', $taps, $y, 1, 1, 2)
        $this.Residual($y, $name, $channels)
        [int] $step = $this.Mixers[$name + '.conv_tr.0'].Step
        [int] $rows = 1
        [int] $jump = $y.Step
        if (!$waveform) { $rows = 4 * $y.Rows; $jump = $y.Row }
        [DemucsGrid] $z = $this.Grid($rows, $cols, $step)
        for ([int] $p = 0; $p -lt 4; $p++) {      # every fourth place of the result, four times over
            [DemucsGrid] $part = [DemucsGrid]::new()
            $part.V = $z.V
            $part.Rows = $y.Rows
            $part.Cols = $y.Cols
            $part.Step = $step
            $part.Row = 4 * $z.Row
            $part.At = $z.At + $p * $z.Row
            if ($waveform) { $part.Cols = [Math]::Ceiling(($cols - $p) / 4.0); $part.Step = 4 * $step; $part.Row = $z.Row; $part.At = $z.At + $p * $step }
            $part.Tiles = [Math]::Ceiling([double]$part.Cols / 48)
            [int[]] $two = [int[]]::new(2)
            if ($p -lt 2) { $two[1] = -$jump } else { $two[0] = $jump }
            [int] $then = 1
            if ($last -or $waveform) { $then = 0 }
            $none = $this.Mix($y, $name + '.conv_tr.' + $p.ToString(), $two, $part, 1, 1, $then)
        }
        $this.Free($y)
        if ($waveform -and !$last) {
            if($null -ne $this.Native){$this.Native.GeluGrid($z,$this.Gelu)}
            else{$this.Crew.Run($this.Each($z, $z, 1), $z.Tiles)}
        }
        return $z
    }
    # One transformer layer. With $other, it listens to the other side; without, to itself.
    [DemucsGrid] Listen([DemucsGrid] $x, [DemucsGrid] $other, [string] $name) {
        if($null -ne $this.Native){return $this.ListenNative($x,$other,$name)}
        [int[]] $here = [int[]]::new(1)
        [bool] $cross = $null -ne $other
        [string] $by = $name + '.self_attn'
        [string] $second = $name + '.norm2'
        if ($cross) { $by = $name + '.cross_attn' }
        [DemucsGrid] $n = $this.Places($x, $name + '.norm1')
        [DemucsGrid] $q = $this.Grid($x.Rows, $x.Cols, 384)
        [double[]] $none = $this.Mix($n, $by + '.query', $here, $q, 1, 1, 0)
        if ($cross) { $this.Free($n); $n = $this.Places($other, $second); $second = $name + '.norm3' }
        [DemucsGrid] $kv = $this.Grid($n.Rows, $n.Cols, 768)
        $none = $this.Mix($n, $by + '.key_value', $here, $kv, 1, 1, 0)
        $this.Free($n)
        [DemucsGrid] $y = $this.Grid($x.Rows, $x.Cols, 384)
        [DemucsJob] $j = $this.Job('LayOut', $kv, $y)
        [int] $pair = 2 * [System.Runtime.Intrinsics.Vector512[float]]::Count
        $j.Places = $kv.Rows * $kv.Cols
        $j.Filled = [int][Math]::Ceiling([double]$j.Places / $pair) * $pair
        [DemucsGrid] $keys = $this.Room('keys ' + $j.Filled.ToString(), $j.Filled * 384)
        [DemucsGrid] $values = $this.Room('values ' + $j.Places.ToString(), $j.Places * 384)
        $j.ListA = $keys.V
        $j.ListB = $values.V
        $this.Crew.Run($j, 8)
        $this.Free($kv)
        $j.Kind = 'Attend'
        $j.GridIn = $q
        $this.Crew.Run($j, 8 * $x.Rows * [int][Math]::Ceiling($x.Cols / 24.0))
        $this.Free($q)
        $this.Free($keys)
        $this.Free($values)
        [DemucsGrid] $z = $x
        if ($cross) { $z = $this.Grid($x.Rows, $x.Cols, 384); [Array]::Copy($x.V, $z.V, $x.V.Length) }      # the other side still needs x as it was
        $j = $this.Job('FeedForward', $z, $y)
        $j.Three = $this.Mixers[$by + '.out_proj']
        $j.One = $this.Mixers[$name + '.linear1']
        $j.Two = $this.Mixers[$name + '.linear2']
        $j.Norm1 = $this.Norms[$second]
        $j.Scale1 = $this.Scales[$name + '.gamma_1.scale']
        $j.Scale2 = $this.Scales[$name + '.gamma_2.scale']
        [int] $tiles = $x.Rows * [int][Math]::Ceiling($x.Cols / 84.0)
        $j.Totals = [double[]]::new(2 * $tiles)
        $this.Crew.Run($j, $tiles)
        $this.Free($y)
        $this.Normalize($z, $j.Totals, 384, $name + '.norm_out', 0, $this.Ones, $z)
        return $z
    }

    hidden [DemucsGrid] ListenNative([DemucsGrid]$x,[DemucsGrid]$other,[string]$name){
        [bool]$cross=$null -ne $other
        [string]$by=$name+'.self_attn';[string]$second=$name+'.norm2'
        if($cross){$by=$name+'.cross_attn'}
        [int[]]$here=[int[]]::new(1)
        [DemucsGrid]$n=$this.Places($x,$name+'.norm1')
        [DemucsGrid]$q=$this.Grid($x.Rows,$x.Cols,384)
        $null=$this.Mix($n,$by+'.query',$here,$q,1,1,0)
        if($cross){$this.Free($n);$n=$this.Places($other,$second);$second=$name+'.norm3'}
        [DemucsGrid]$kv=$this.Grid($n.Rows,$n.Cols,768)
        $null=$this.Mix($n,$by+'.key_value',$here,$kv,1,1,0)
        $this.Free($n)
        [DemucsGrid]$heard=$this.Grid($x.Rows,$x.Cols,384)
        $this.Native.Attend($q,$kv,$heard)
        $this.Free($q);$this.Free($kv)
        [DemucsGrid]$z=$x
        if($cross){$z=$this.Grid($x.Rows,$x.Cols,384);[Array]::Copy($x.V,$z.V,$x.V.Length)}
        [DemucsGrid]$projection=$this.Grid($x.Rows,$x.Cols,384)
        $null=$this.Mix($heard,$by+'.out_proj',$here,$projection,1,1,0)
        $this.Native.AddGrid($z,$projection,$this.Scales[$name+'.gamma_1.scale'])
        $this.Free($heard);$this.Free($projection)
        $n=$this.Places($z,$second)
        [DemucsGrid]$broad=$this.Grid($x.Rows,$x.Cols,$this.Mixers[$name+'.linear1'].Step)
        $null=$this.Mix($n,$name+'.linear1',$here,$broad,1,1,1)
        $this.Free($n)
        $projection=$this.Grid($x.Rows,$x.Cols,384)
        $null=$this.Mix($broad,$name+'.linear2',$here,$projection,1,1,0)
        $this.Native.AddGrid($z,$projection,$this.Scales[$name+'.gamma_2.scale'])
        $this.Free($broad);$this.Free($projection)
        $this.Native.NormalizeGrid($z,$z,$this.Norms[$name+'.norm_out'],1,$z.Rows*$z.Cols,$z.Rows*$z.Cols*384)
        return $z
    }

    # ---- the whole of it: 7.8 seconds of stereo in, six stereo stems out ----
    # Brings a side to the same loudness and says what it was: its mean and its deviation.
    [float[]] Settle([DemucsGrid] $g) {
        if($null -ne $this.Native){
            [double[]]$sums=$this.Native.Measure($g)
            [double]$n=[double]$g.Rows*$g.Cols*$g.Step
            [double[]]$level=[DemucsJob]::Join($sums,0,1,$n)
            [double]$deviation=[Math]::Sqrt([Math]::Max(0.0,$level[1])*$n/($n-1))
            [float[]]$was=@([float]$level[0],[float]$deviation)
            $this.Native.CenterGrid($g,$was[0],[float](1/(0.00001+$deviation)))
            return $was
        }
        [int] $tiles = $g.Rows * $g.Tiles
        [DemucsJob] $j = $this.Each($g, $g, 3)
        $j.Totals = [double[]]::new(2 * $tiles)
        $this.Crew.Run($j, $tiles)
        [double] $n = [double]$g.Rows * $g.Cols * $g.Step
        [double[]] $level = [DemucsJob]::Join($j.Totals, 0, $tiles, $n)
        [double] $deviation = [Math]::Sqrt([Math]::Max(0.0, $level[1]) * $n / ($n - 1))
        [float[]] $was = [float[]]::new(2)
        $was[0] = [float]$level[0]
        $was[1] = [float]$deviation
        $j.Then = 6
        $j.Base = $was[0]
        $j.Gain = [float](1 / (0.00001 + $deviation))
        $this.Crew.Run($j, $tiles)
        return $was
    }
    # $mix is all of left, then all of right; so are the stems, one after the other: drums, bass, other, vocals, guitar, piano.
    [float[]] Split([float[]] $mix) {
        [float[]] $stems = [float[]]::new(12 * 343980)
        $this.SplitTo($mix, $stems)
        return $stems
    }
    [void] SplitTo([float[]] $mix, [float[]] $stems) {
        if($this.NativeClosed){throw 'The native Demucs model is closed'}
        [int] $size = 343980
        if ($mix.Length -ne 2 * $size) { throw [ArgumentException]::new('Demucs takes 343980 samples of left, then of right') }
        if ($this.StandIn) {
            for ([int] $s = 0; $s -lt 6; $s++) { for ([int] $i = 0; $i -lt $mix.Length; $i++) { $stems[$s * $mix.Length + $i] = [float]($mix[$i] * ($s + 1) / 21.0) } }
            $this.Loudest = 0
            for ([int] $i = 0; $i -lt $mix.Length; $i++) { $this.Loudest = [Math]::Max($this.Loudest, [Math]::Abs($mix[$i])) }
            return
        }
        [DemucsGrid] $t = $this.Grid(1, $size, 2)
        for ([int] $i = 0; $i -lt $size; $i++) { $t.V[$t.At + 2 * $i] = $mix[$i]; $t.V[$t.At + 2 * $i + 1] = $mix[$size + $i] }
        [DemucsGrid] $woven = $this.Room('woven', 2 * $size)
        [Array]::Copy($t.V, $t.At, $woven.V, 0, 2 * $size)
        [DemucsGrid] $f = $this.Grid(2048, 336, 4)
        [DemucsJob] $j = $this.Job('ToSpectrum', $f, $f)
        $j.ListA = $woven.V
        $j.Places = $size
        $this.Crew.Run($j, [int][Math]::Ceiling(336.0 / [System.Runtime.Intrinsics.Vector512[float]]::Count))
        $this.Free($woven)
        [float[]] $wasF = $this.Settle($f)
        [float[]] $wasT = $this.Settle($t)
        # down
        [DemucsGrid[]] $skip = [DemucsGrid[]]::new(4)
        [DemucsGrid[]] $skipT = [DemucsGrid[]]::new(4)
        [int[]] $lengths = [int[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) {
            [string] $s = $i.ToString()
            $lengths[$i] = $t.Cols
            $skip[$i] = $this.Encoder($f, 'encoder.' + $s, 48 -shl $i)
            $skipT[$i] = $this.Encoder($t, 'tencoder.' + $s, 48 -shl $i)
            if ($i -eq 0) { $this.Free($f); $this.Free($t); $this.Add($skip[0], $this.Frequencies) }
            $f = $skip[$i]
            $t = $skipT[$i]
        }
        # across: both sides listen to themselves and to each other
        $f = $this.Places($f, 'crosstransformer.norm_in')
        $this.Add($f, $this.Positions)
        $t = $this.Places($t, 'crosstransformer.norm_in_t')
        $this.Add($t, $this.PositionsT)
        for ([int] $i = 0; $i -lt 5; $i++) {
            [string] $s = $i.ToString()
            if ($i % 2 -eq 1) {
                [DemucsGrid] $f2 = $this.Listen($f, $t, 'crosstransformer.layers.' + $s)
                [DemucsGrid] $t2 = $this.Listen($t, $f, 'crosstransformer.layers_t.' + $s)
                $this.Free($f)
                $this.Free($t)
                $f = $f2
                $t = $t2
            } else {
                $f = $this.Listen($f, $null, 'crosstransformer.layers.' + $s)
                $t = $this.Listen($t, $null, 'crosstransformer.layers_t.' + $s)
            }
        }
        # up
        for ([int] $i = 0; $i -lt 4; $i++) {
            [string] $s = $i.ToString()
            [DemucsGrid] $g = $this.Decoder($f, $skip[3 - $i], 'decoder.' + $s, 384 -shr $i, 336, $i -eq 3)
            $this.Free($f)
            $this.Free($skip[3 - $i])
            $f = $g
            $g = $this.Decoder($t, $skipT[3 - $i], 'tdecoder.' + $s, 384 -shr $i, $lengths[3 - $i], $i -eq 3)
            $this.Free($t)
            $this.Free($skipT[3 - $i])
            $t = $g
        }
        # both sides back to sound, and together
        [DemucsGrid] $frames = $this.Room('frames', 6 * 336 * 8192)
        $j = $this.Job('FromSpectrum', $f, $f)
        $j.ListA = $frames.V
        $j.Base = $wasF[0]
        $j.Gain = $wasF[1]
        $this.Crew.Run($j, [int](2016 / [System.Runtime.Intrinsics.Vector512[float]]::Count))
        $this.Free($f)
        $j = $this.Job('JoinSides', $t, $t)
        $j.ListA = $frames.V
        $j.ListB = $stems
        $j.Places = $size
        $j.Base = $wasT[0]
        $j.Gain = $wasT[1]
        $this.Crew.Run($j, 2016)
        $this.Free($t)
        $this.Free($frames)
    }
}

# Reads a song through Windows' own decoders (Media Foundation), which also bring it to 44.1 kHz stereo.
class DemucsWindows {
    [System.Runtime.InteropServices.LibraryImport('mfplat.dll')]
    static [int] MFStartup([uint] $version, [uint] $flags) { throw 'native' }
    [System.Runtime.InteropServices.LibraryImport('mfplat.dll')]
    static [int] MFCreateMediaType([IntPtr] $made) { throw 'native' }
    [System.Runtime.InteropServices.LibraryImport('mfreadwrite.dll')]
    static [int] MFCreateSourceReaderFromURL([IntPtr] $url, [IntPtr] $attributes, [IntPtr] $made) { throw 'native' }

    # Methods of COM objects: where the method is, the object, and what the method takes. P is an address, U a whole number.
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call([IntPtr] $method, [IntPtr] $me) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallP([IntPtr] $method, [IntPtr] $me, [IntPtr] $a) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallPP([IntPtr] $method, [IntPtr] $me, [IntPtr] $a, [IntPtr] $b) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallPU([IntPtr] $method, [IntPtr] $me, [IntPtr] $a, [uint] $b) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallPPP([IntPtr] $method, [IntPtr] $me, [IntPtr] $a, [IntPtr] $b, [IntPtr] $c) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallUP([IntPtr] $method, [IntPtr] $me, [uint] $a, [IntPtr] $b) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallUPP([IntPtr] $method, [IntPtr] $me, [uint] $a, [IntPtr] $b, [IntPtr] $c) { throw 'native' }
    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] CallUUPPPP([IntPtr] $method, [IntPtr] $me, [uint] $a, [uint] $b, [IntPtr] $c, [IntPtr] $d, [IntPtr] $e, [IntPtr] $f) { throw 'native' }

    static [IntPtr] At([IntPtr] $address) { return [System.Runtime.InteropServices.Marshal]::ReadIntPtr($address) }
    static [IntPtr] Slot([IntPtr] $me, [int] $n) { return [System.Runtime.InteropServices.Marshal]::ReadIntPtr([DemucsWindows]::At($me), $n * [IntPtr]::Size) }
    static [void] Check([int] $said, [string] $what) {
        if ($said -lt 0) { throw [InvalidOperationException]::new($what + ' failed with 0x' + $said.ToString('X8')) }
    }
    static [void] Release([IntPtr] $me) { if ($me -ne [IntPtr]::Zero) { [int] $left = [DemucsWindows]::Call([DemucsWindows]::Slot($me, 2), $me) } }
    static [IntPtr] Id([IntPtr] $room, [int] $n, [string] $guid) {
        [IntPtr] $at = [IntPtr]::Add($room, 64 + 16 * $n)
        [System.Runtime.InteropServices.Marshal]::Copy([Guid]::new($guid).ToByteArray(), 0, $at, 16)
        return $at
    }

    static [void] Read([string] $path, [System.IO.Stream] $to) {
        [IntPtr] $zero = [IntPtr]::Zero
        [IntPtr] $room = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(256)      # eight answers of eight bytes, then ids of sixteen
        [IntPtr] $url = [System.Runtime.InteropServices.Marshal]::StringToHGlobalUni($path)
        [IntPtr] $reader = $zero
        [IntPtr] $want = $zero
        [IntPtr] $got = $zero
        [uint] $track = 4294967293      # the first sound track
        [IntPtr] $number = [IntPtr]::Add($room, 8)
        try {
            for ([int] $i = 0; $i -lt 8; $i++) { [System.Runtime.InteropServices.Marshal]::WriteInt64($room, 8 * $i, 0) }
            [IntPtr] $kind = [DemucsWindows]::Id($room, 0, '48eba18e-f8c9-4687-bf11-0a74c9f96a8f')
            [IntPtr] $sound = [DemucsWindows]::Id($room, 1, '73647561-0000-0010-8000-00aa00389b71')
            [IntPtr] $form = [DemucsWindows]::Id($room, 2, 'f7e34c9a-42e8-4714-b74b-cb29d72c35e5')
            [IntPtr] $floats = [DemucsWindows]::Id($room, 3, '00000003-0000-0010-8000-00aa00389b71')
            [IntPtr] $rate = [DemucsWindows]::Id($room, 4, '5faeeae7-0290-4c31-9e8a-c534f68d9dba')
            [IntPtr] $channels = [DemucsWindows]::Id($room, 5, '37e48bf5-645e-4c5b-89de-ada9e29b696a')
            [IntPtr] $bits = [DemucsWindows]::Id($room, 6, 'f2deb57f-40fa-4764-aa33-ed4f2d1ff669')
            [DemucsWindows]::Check([DemucsWindows]::MFStartup(0x00020070, 0), 'Starting Media Foundation')
            [DemucsWindows]::Check([DemucsWindows]::MFCreateSourceReaderFromURL($url, $zero, $room), 'Opening the file')
            $reader = [DemucsWindows]::At($room)
            [DemucsWindows]::Check([DemucsWindows]::MFCreateMediaType($room), 'MFCreateMediaType')
            $want = [DemucsWindows]::At($room)
            [IntPtr] $setId = [DemucsWindows]::Slot($want, 24)
            [IntPtr] $setNumber = [DemucsWindows]::Slot($want, 21)
            [DemucsWindows]::Check([DemucsWindows]::CallPP($setId, $want, $kind, $sound), 'IMFMediaType::SetGUID')
            [DemucsWindows]::Check([DemucsWindows]::CallPP($setId, $want, $form, $floats), 'IMFMediaType::SetGUID')
            [DemucsWindows]::Check([DemucsWindows]::CallPU($setNumber, $want, $rate, 44100), 'IMFMediaType::SetUINT32')
            [DemucsWindows]::Check([DemucsWindows]::CallPU($setNumber, $want, $channels, 2), 'IMFMediaType::SetUINT32')
            [DemucsWindows]::Check([DemucsWindows]::CallPU($setNumber, $want, $bits, 32), 'IMFMediaType::SetUINT32')
            [DemucsWindows]::Check([DemucsWindows]::CallUPP([DemucsWindows]::Slot($reader, 7), $reader, $track, $zero, $want), 'Asking for 44.1 kHz stereo')
            [DemucsWindows]::Check([DemucsWindows]::CallUP([DemucsWindows]::Slot($reader, 6), $reader, $track, $room), 'IMFSourceReader::GetCurrentMediaType')
            $got = [DemucsWindows]::At($room)
            [DemucsWindows]::Check([DemucsWindows]::CallPP([DemucsWindows]::Slot($got, 7), $got, $rate, $number), 'Reading the sample rate')
            [int] $hz = [System.Runtime.InteropServices.Marshal]::ReadInt32($number)
            [DemucsWindows]::Check([DemucsWindows]::CallPP([DemucsWindows]::Slot($got, 7), $got, $channels, $number), 'Reading the channel count')
            if ($hz -ne 44100 -or [System.Runtime.InteropServices.Marshal]::ReadInt32($number) -ne 2) { throw [InvalidOperationException]::new('Windows gave ' + $hz.ToString() + ' Hz') }
            [IntPtr] $next = [DemucsWindows]::Slot($reader, 9)
            [IntPtr] $flags = [IntPtr]::Add($room, 16)
            [IntPtr] $time = [IntPtr]::Add($room, 24)
            [IntPtr] $made = [IntPtr]::Add($room, 32)
            [IntPtr] $data = [IntPtr]::Add($room, 40)
            [bool] $more = $true
            while ($more) {
                [DemucsWindows]::Check([DemucsWindows]::CallUUPPPP($next, $reader, $track, 0, $number, $flags, $time, $made), 'Reading the song')
                [IntPtr] $sample = [DemucsWindows]::At($made)
                if ($sample -ne $zero) {
                    [DemucsWindows]::Check([DemucsWindows]::CallP([DemucsWindows]::Slot($sample, 41), $sample, $room), 'IMFSample::ConvertToContiguousBuffer')
                    [IntPtr] $buffer = [DemucsWindows]::At($room)
                    [DemucsWindows]::Check([DemucsWindows]::CallPPP([DemucsWindows]::Slot($buffer, 3), $buffer, $data, $zero, $number), 'IMFMediaBuffer::Lock')
                    [byte[]] $b = [byte[]]::new([System.Runtime.InteropServices.Marshal]::ReadInt32($number))
                    [System.Runtime.InteropServices.Marshal]::Copy([DemucsWindows]::At($data), $b, 0, $b.Length)
                    $to.Write($b, 0, $b.Length)
                    [int] $said = [DemucsWindows]::Call([DemucsWindows]::Slot($buffer, 4), $buffer)
                    [DemucsWindows]::Release($buffer)
                    [DemucsWindows]::Release($sample)
                }
                $more = ([System.Runtime.InteropServices.Marshal]::ReadInt32($flags) -band 2) -eq 0
            }
        } finally {
            [DemucsWindows]::Release($got)
            [DemucsWindows]::Release($want)
            [DemucsWindows]::Release($reader)
            [System.Runtime.InteropServices.Marshal]::FreeHGlobal($url)
            [System.Runtime.InteropServices.Marshal]::FreeHGlobal($room)
        }
    }
}

# A song on its way from one file of plain 32-bit floats, left and right by turns, to six WAV files and the parts the mixer page plays.
# It goes in chunks of 7.8 seconds, each reaching a quarter into the next, so a long song never has to fit in memory.
class DemucsSong {
    [DemucsModel] $Model
    [System.IO.FileStream] $Sound
    [long] $Length                # how many samples a side
    [double] $Middle             # the song's mean, and its loudness
    [double] $Spread
    [long[]] $Chunks             # where each chunk starts
    [long[]] $Starts             # where each part starts: at the last quarter of the chunk before, where the fade is
    [int] $Part                  # the next one to do
    [float[]] $Mix
    [float[]] $Now
    [float[]] $Before
    [System.IO.FileStream[]] $Files
    [string] $PageFolder
    [string[]] $Packed
    [double[]] $Scales
    static [int] $Size = 343980
    static [int] $Fade = 85995

    # whole numbers to floats: 8, 16, 24 or 32 bits a sample
    static [void] FromWhole([byte[]] $raw, [int] $bits, [float[]] $x) {
        [int] $p = 0
        for ([int] $i = 0; $i -lt $x.Length; $i++) {
            if ($bits -eq 16) { $x[$i] = [float]([BitConverter]::ToInt16($raw, $p) / 32768.0); $p += 2 }
            elseif ($bits -eq 24) { $x[$i] = [float]((([int]$raw[$p] -shl 8) -bor ([int]$raw[$p + 1] -shl 16) -bor ([int]$raw[$p + 2] -shl 24)) / 2147483648.0); $p += 3 }
            elseif ($bits -eq 32) { $x[$i] = [float]([BitConverter]::ToInt32($raw, $p) / 2147483648.0); $p += 4 }
            else { $x[$i] = [float](([int]$raw[$p] - 128) / 128.0); $p++ }
        }
    }
    # A WAV file at 44.1 kHz with one or two channels, straight from its bytes. Says no to anything else.
    static [bool] ReadWav([string] $path, [System.IO.Stream] $to) {
        [System.IO.FileStream] $f = [System.IO.File]::OpenRead($path)
        try {
            [System.IO.BinaryReader] $r = [System.IO.BinaryReader]::new($f)
            if ($f.Length -lt 44 -or $r.ReadUInt32() -ne 0x46464952) { return $false }      # RIFF
            [uint] $all = $r.ReadUInt32()
            if ($r.ReadUInt32() -ne 0x45564157) { return $false }      # WAVE
            [int] $kind = 0
            [int] $channels = 0
            [int] $hz = 0
            [int] $bits = 0
            while ($f.Position + 8 -le $f.Length) {
                [uint] $id = $r.ReadUInt32()
                [long] $bytes = $r.ReadUInt32()
                [long] $next = $f.Position + $bytes + $bytes % 2
                if ($id -eq 0x20746d66) {      # fmt
                    [byte[]] $b = $r.ReadBytes([int]$bytes)
                    $kind = [BitConverter]::ToUInt16($b, 0)
                    $channels = [BitConverter]::ToUInt16($b, 2)
                    $hz = [BitConverter]::ToInt32($b, 4)
                    $bits = [BitConverter]::ToUInt16($b, 14)
                    if ($kind -eq 0xFFFE -and $bytes -ge 26) { $kind = [BitConverter]::ToUInt16($b, 24) }
                }
                if ($id -eq 0x61746164) {      # data
                    [bool] $whole = $kind -eq 1 -and ($bits -eq 8 -or $bits -eq 16 -or $bits -eq 24 -or $bits -eq 32)
                    if ($hz -ne 44100 -or $channels -lt 1 -or $channels -gt 2 -or !($whole -or ($kind -eq 3 -and $bits -eq 32))) { return $false }
                    [long] $left = [Math]::Min($bytes, $f.Length - $f.Position)
                    if ($bytes -eq 0 -or $bytes -ge 4294967000) { $left = $f.Length - $f.Position }      # written by a program that couldn't go back to fill it in
                    [int] $frame = $channels * ($bits -shr 3)
                    while ($left -ge $frame) {
                        [byte[]] $raw = $r.ReadBytes([int][Math]::Min([long]262144 * $frame, $left - $left % $frame))
                        [int] $n = [int](($raw.Length - $raw.Length % $frame) / $frame) * $channels
                        if ($n -eq 0) { break }
                        $left -= $raw.Length
                        [float[]] $x = [float[]]::new($n)
                        if ($kind -eq 3) { [Buffer]::BlockCopy($raw, 0, $x, 0, 4 * $n) } else { [DemucsSong]::FromWhole($raw, $bits, $x) }
                        if ($channels -eq 1) {
                            [float[]] $two = [float[]]::new(2 * $n)
                            for ([int] $i = 0; $i -lt $n; $i++) { $two[2 * $i] = $x[$i]; $two[2 * $i + 1] = $x[$i] }
                            $x = $two
                        }
                        [DemucsSong]::Put($x, $x.Length, $to)
                    }
                    return $true
                }
                $f.Position = $next
            }
            return $false
        } finally { $f.Dispose() }
    }
    static [void] Put([float[]] $x, [int] $many, [System.IO.Stream] $to) {
        [byte[]] $raw = [byte[]]::new(4 * $many)
        [Buffer]::BlockCopy($x, 0, $raw, 0, $raw.Length)
        $to.Write($raw, 0, $raw.Length)
    }
    [float[]] Get([long] $from, [int] $frames) {
        [byte[]] $raw = [byte[]]::new(8 * $frames)
        $this.Sound.Position = 8 * $from
        $this.Sound.ReadExactly($raw, 0, $raw.Length)
        [float[]] $x = [float[]]::new(2 * $frames)
        [Buffer]::BlockCopy($raw, 0, $x, 0, $raw.Length)
        return $x
    }

    # Opens the song and the six files. $page is the folder for the mixer page's parts, or empty for none.
    static [DemucsSong] Open([DemucsModel] $by, [string] $from, [string] $folder, [string[]] $names, [string] $page) {
        [DemucsSong] $s = [DemucsSong]::new()
        $s.Model = $by
        $s.PageFolder = $page
        $s.Sound = [System.IO.File]::OpenRead($from)
        $s.Length = ($s.Sound.Length - $s.Sound.Length % 8) / 8
        # The model wants every song equally loud. That is measured on left and right added up; a song whose sides cancel out, on both sides instead.
        [double] $sum = 0
        [double] $square = 0
        [double] $joined = 0
        for ([long] $p = 0; $p -lt $s.Length; $p += 1048576) {
            [float[]] $x = $s.Get($p, [int][Math]::Min([long]1048576, $s.Length - $p))
            for ([int] $i = 0; $i -lt $x.Length; $i += 2) {
                [double] $l = $x[$i]
                [double] $r = $x[$i + 1]
                $sum += $l + $r
                $square += $l * $l + $r * $r
                $joined += ($l + $r) * ($l + $r)
            }
        }
        [double] $mean = $sum / (2 * $s.Length)
        [double] $both = [Math]::Sqrt([Math]::Max(0.0, $square / (2 * $s.Length) - $mean * $mean))
        [double] $centre = [Math]::Sqrt([Math]::Max(0.0, $joined / (4 * $s.Length) - $mean * $mean))
        $s.Middle = $mean
        $s.Spread = [Math]::Max($centre, 0.1 * $both) + 0.00000001
        # The last chunk ends where the song does, so that it hears as much of it as the others.
        [int] $hop = [DemucsSong]::Size - [DemucsSong]::Fade
        [int] $many = 1
        while ([long]($many - 1) * $hop + [DemucsSong]::Size -lt $s.Length) { $many++ }
        $s.Chunks = [long[]]::new($many)
        $s.Starts = [long[]]::new($many)
        for ([int] $i = 1; $i -lt $many; $i++) {
            $s.Chunks[$i] = [Math]::Min([long]$i * $hop, $s.Length - [DemucsSong]::Size)
            $s.Starts[$i] = $s.Chunks[$i - 1] + $hop
        }
        $s.Mix = [float[]]::new(2 * [DemucsSong]::Size)
        $s.Now = [float[]]::new(12 * [DemucsSong]::Size)
        $s.Before = [float[]]::new(12 * [DemucsSong]::Size)
        $s.Packed = [string[]]::new(6)
        $s.Scales = [double[]]::new(6)
        $s.Files = [System.IO.FileStream[]]::new(6)
        for ([int] $i = 0; $i -lt 6; $i++) {
            $s.Files[$i] = [System.IO.File]::Create([System.IO.Path]::Combine($folder, $names[$i] + '.wav'))
            [DemucsSong]::Head($s.Files[$i], $s.Length)
        }
        return $s
    }
    # The start of a WAV file of 32-bit floats, stereo.
    static [void] Head([System.IO.Stream] $f, [long] $frames) {
        [System.IO.BinaryWriter] $w = [System.IO.BinaryWriter]::new($f)
        $w.Write([uint]0x46464952)      # RIFF
        $w.Write([uint](8 * $frames + 50))
        $w.Write([uint]0x45564157)      # WAVE
        $w.Write([uint]0x20746d66)      # fmt
        $w.Write([uint]18)
        $w.Write([uint]0x00020003)      # floats, two channels
        $w.Write([uint]44100)
        $w.Write([uint]352800)
        $w.Write([uint]0x00200008)      # 8 bytes a frame, 32 bits a number
        $w.Write([ushort]0)
        $w.Write([uint]0x74636166)      # fact
        $w.Write([uint]4)
        $w.Write([uint]$frames)
        $w.Write([uint]0x61746164)      # data
        $w.Write([uint](8 * $frames))
        $w.Flush()
    }

    [long] PartEnd([int] $i) {
        if ($i + 1 -lt $this.Starts.Length) { return $this.Starts[$i + 1] }
        return $this.Length
    }
    # Splits the next chunk and finishes its part of every stem. Says whether there is more.
    [bool] Step() {
        [int] $side = [DemucsSong]::Size
        [int] $i = $this.Part
        [int] $n = [Math]::Min([long]$side, $this.Length - $this.Chunks[$i])
        [float[]] $x = $this.Get($this.Chunks[$i], $n)
        [Array]::Clear($this.Mix)      # what the song doesn't reach stays silent
        [double] $k = 1 / $this.Spread
        for ([int] $j = 0; $j -lt $n; $j++) {
            $this.Mix[$j] = [float](($x[2 * $j] - $this.Middle) * $k)
            $this.Mix[$side + $j] = [float](($x[2 * $j + 1] - $this.Middle) * $k)
        }
        [float[]] $swap = $this.Before
        $this.Before = $this.Now
        $this.Now = $swap
        $this.Model.SplitTo($this.Mix, $this.Now)
        [DemucsJob] $job = $this.Model.Job('Stem', $null, $null)
        $job.Song = $this
        $this.Model.Crew.Run($job, 6)
        if ($this.PageFolder.Length -gt 0) { $this.WritePart() }
        $this.Part = $i + 1
        return $this.Part -lt $this.Chunks.Length
    }
    # One stem of one part: joins it to the part before, adds it to the WAV file and packs it for the page.
    [void] Finish([int] $stem) {
        [int] $i = $this.Part
        [int] $side = [DemucsSong]::Size
        [int] $frames = $this.PartEnd($i) - $this.Starts[$i]
        [int] $l = 2 * $stem * $side + [int]($this.Starts[$i] - $this.Chunks[$i])
        [int] $a = 2 * $stem * $side + $side - [DemucsSong]::Fade
        [int] $fading = 0
        if ($i -gt 0) { $fading = [DemucsSong]::Fade }
        [float[]] $new = $this.Now
        [float[]] $old = $this.Before
        [float[]] $out = [float[]]::new(2 * $frames)
        [double] $offset = $this.Middle / 6      # the song's offset from zero is dealt out evenly
        [double] $top = 1
        for ([int] $j = 0; $j -lt $frames; $j++) {
            [double] $left = $new[$l + $j]
            [double] $right = $new[$l + $side + $j]
            if ($j -lt $fading) {
                [double] $k = [double]$j / $fading
                $left = $old[$a + $j] + ($left - $old[$a + $j]) * $k
                $right = $old[$a + $side + $j] + ($right - $old[$a + $side + $j]) * $k
            }
            $left = $left * $this.Spread + $offset
            $right = $right * $this.Spread + $offset
            $out[2 * $j] = [float]$left
            $out[2 * $j + 1] = [float]$right
            $top = [Math]::Max($top, [Math]::Max([Math]::Abs($left), [Math]::Abs($right)))
        }
        [DemucsSong]::Put($out, $out.Length, $this.Files[$stem])
        if ($this.PageFolder.Length -eq 0) { return }
        # For the page, 16 bits are enough. Louder than full scale is scaled, not clipped.
        [byte[]] $raw = [byte[]]::new(2 * $out.Length)
        [double] $scale = 32767 / $top
        [bool] $silent = $true
        for ([int] $j = 0; $j -lt $out.Length; $j++) {
            [int] $v = [Math]::Round($out[$j] * $scale)
            if ($v -ne 0) { $silent = $false }
            $raw[2 * $j] = [byte]($v -band 255)
            $raw[2 * $j + 1] = [byte](($v -shr 8) -band 255)
        }
        $this.Scales[$stem] = $top
        $this.Packed[$stem] = ''
        if (!$silent) { $this.Packed[$stem] = [Convert]::ToBase64String($raw) }
    }
    # part(number, [how much each stem was scaled], [each stem's samples]); under another name until it is whole.
    [void] WritePart() {
        [string] $name = [System.IO.Path]::Combine($this.PageFolder, $this.Part.ToString('d4') + '.js')
        [System.IO.StreamWriter] $w = [System.IO.StreamWriter]::new($name + '.part')
        try {
            $w.Write('part(' + $this.Part.ToString() + ', [')
            for ([int] $i = 0; $i -lt 6; $i++) {
                if ($i -gt 0) { $w.Write(',') }
                $w.Write($this.Scales[$i].ToString('R', [System.Globalization.CultureInfo]::InvariantCulture))
            }
            $w.Write('], [')
            for ([int] $i = 0; $i -lt 6; $i++) {
                if ($i -gt 0) { $w.Write(',') }
                $w.Write("'")
                $w.Write($this.Packed[$i])
                $w.Write("'")
            }
            $w.Write('])')
        } finally { $w.Dispose() }
        [System.IO.File]::Move($name + '.part', $name, $true)
    }
    [void] Close() {
        $this.Sound.Dispose()
        for ([int] $i = 0; $i -lt 6; $i++) { if ($null -ne $this.Files[$i]) { $this.Files[$i].Dispose() } }
    }
}
