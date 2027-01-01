# The glue of New-ChainModel.ps1: what stands between one stage's chip arithmetic and the next one's, so that each stage reads what the stage before it made.
# Compiled by PSC together with Recall.Arithmetic.ps1, whose SiLU it uses for the MLP.
# Fixed units, one for all rows and blocks: the residual stream 2^-20, up 2^-26, gate 2^-23, h = SiLU(gate) up 2^-18, and one code step for all rows and all
# 1,024-column pieces of the MLP's down inputs, chosen on block 0.
class ChainPlain {
    static [int[]] Whole([double[]]$x, [double]$one) {
        [int[]]$made = [int[]]::new($x.Length)
        for ([int]$i = 0; $i -lt $x.Length; $i++) { [double]$v = [Math]::Round($x[$i] * $one); if ([Math]::Abs($v) -gt 2147483647.0) { throw 'A number does not fit its fixed unit.' }; $made[$i] = [int]$v }
        return $made
    }
    static [float[]] Floats([int[]]$x, [double]$unit) { [float[]]$made = [float[]]::new($x.Length); for ([int]$i = 0; $i -lt $x.Length; $i++) { $made[$i] = [float]($x[$i] * $unit) }; return $made }
    static [double[]] Doubles([int[]]$x, [double]$unit) { [double[]]$made = [double[]]::new($x.Length); for ([int]$i = 0; $i -lt $x.Length; $i++) { $made[$i] = $x[$i] * $unit }; return $made }
    static [double[]] Codes([byte[]]$codes) { [double[]]$made = [double[]]::new($codes.Length); for ([int]$i = 0; $i -lt $codes.Length; $i++) { $made[$i] = [int]$codes[$i] - 128 }; return $made }
    # 1 / RMS of each row of 5,120, as New-JoinLibrary.ps1's kernel works it out, every float operation rounded on its own: the squares added in order, times
    # 1 / 5,120, 1e-6 added, and the recurrence's inverse root (three Newton steps)
    static [float[]] Scales([float[]]$x) {
        [float[]]$made = [float[]]::new(64); [float]$share = [float](1.0 / 5120.0)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [float]$sum = 0.0; for ([int]$i = 0; $i -lt 5120; $i++) { [float]$v = $x[5120 * $r + $i]; $sum = [RecallPlain]::Add($sum, [RecallPlain]::Mul($v, $v)) }
            $made[$r] = [RecallPlain]::InverseRoot([RecallPlain]::Sub([RecallPlain]::Mul($sum, $share), [float]-1e-6))
        }
        return $made
    }
    # what the codes do not need: the normed rows for the dense matrices, and what a code of 1 is worth from the row step's E and P
    static [void] Norm([float[]]$x, [float[]]$gains, [int[]]$found, [float[]]$normed, [double[]]$steps) {
        [float[]]$scale = [ChainPlain]::Scales($x)
        for ([int]$r = 0; $r -lt 64; $r++) {
            [float]$f = $scale[$r]
            for ([int]$i = 0; $i -lt 5120; $i++) { $normed[5120 * $r + $i] = [float]([float]($x[5120 * $r + $i] * $f) * $gains[$i]) }
            $steps[$r] = [double]$f * $found[2 * $r + 1] * [Math]::Pow(2.0, $found[2 * $r] - 152) / 127.0
        }
    }
    # New-JoinLibrary.ps1's kernel: the residual add in 2^-20 (32 bits, wrapping), the sum as floats, and each row's 1 / RMS. made: x1, then their floats, then 64 scales
    static [void] Join([int[]]$x, [int[]]$back, [int[]]$x1, [float[]]$floats, [float[]]$scale) {
        for ([int]$i = 0; $i -lt 327680; $i++) { $x1[$i] = [int](((([long]$x[$i] + $back[$i]) + 2147483648L) -band 4294967295L) - 2147483648L); $floats[$i] = [RecallPlain]::Mul([float]$x1[$i], [float](1.0 / 1048576.0)) }
        [float[]]$s = [ChainPlain]::Scales($floats); for ([int]$r = 0; $r -lt 64; $r++) { $scale[$r] = $s[$r] }
    }
    static [int[]] Inner([int[]]$gate, [int[]]$up, [int[]]$signs, [byte[]]$silu) {
        [int[]]$made = [int[]]::new($gate.Length)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$i = 0; $i -lt 17408; $i++) { [int]$at = 17408 * $r + $i; [int]$h = [RecallPlain]::Gated($up[$at], [RecallPlain]::Silu($gate[$at], $silu, $i % 1024)); $made[$at] = ($h -bxor $signs[$i]) - $signs[$i] }
            for ([int]$block = 17408 * $r; $block -lt 17408 * ($r + 1); $block += 1024) {
                for ([int]$half = 1; $half -lt 1024; $half *= 2) {
                    for ([int]$i = $block; $i -lt $block + 1024; $i += 2 * $half) { for ([int]$k = $i; $k -lt $i + $half; $k++) { [int]$a = $made[$k]; [int]$b = $made[$k + $half]; $made[$k] = $a + $b; $made[$k + $half] = $a - $b } }
                }
            }
        }
        return $made
    }
    # one slice of 1,024 inputs out of all: down_proj's weights and steps, and the codes of 64 rows
    static [void] Slice([sbyte[]]$t, [double[]]$s, [double[]]$codes, [int]$slice, [sbyte[]]$ts, [double[]]$ss, [double[]]$part) {
        for ([int]$n = 0; $n -lt 5120; $n++) { [Array]::Copy($t, 17408L * $n + 1024 * $slice, $ts, 1024L * $n, 1024); [Array]::Copy($s, 136 * $n + 8 * $slice, $ss, 8 * $n, 8) }
        for ([int]$r = 0; $r -lt 64; $r++) { [Array]::Copy($codes, 17408 * $r + 1024 * $slice, $part, 1024 * $r, 1024) }
    }
    # down's fold as the chip has to make it: a slice's N (exact, int32) shifted right by $shift with rounding, (N + 2^(shift - 1)) >> shift, then added into int32,
    # saturating. y: the slice's sums in real units per code step, 64 rows of 5,120 outputs; least: each output's E, the same for all slices.
    # counts: saturated additions, the largest |N| of a slice, the largest |sum|
    static [void] Accumulate([double[]]$y, [int[]]$least, [int]$shift, [int[]]$sum, [long[]]$counts) {
        for ([int]$i = 0; $i -lt $y.Length; $i++) {
            [double]$exact = $y[$i] * [Math]::Pow(2.0, 25 - $least[$i % 5120]); [long]$v = [long][Math]::Round($exact)
            if ($exact -ne $v) { throw 'A slice sum is not a whole number.' }
            if ([Math]::Abs($v) -gt $counts[1]) { $counts[1] = [Math]::Abs($v) }
            if ($v -gt 2147483647L -or $v -lt -2147483648L) { throw 'A slice sum leaves int32.' }
            if ($shift -gt 0) { $v = ($v + (1L -shl ($shift - 1))) -shr $shift }
            $v += $sum[$i]; if ($v -gt 2147483647L) { $v = 2147483647L; $counts[0]++ } elseif ($v -lt -2147483648L) { $v = -2147483648L; $counts[0]++ }
            $sum[$i] = [int]$v; if ([Math]::Abs($v) -gt $counts[2]) { $counts[2] = [Math]::Abs($v) }
        }
    }
    static [double[]] Unshifted([int[]]$sum, [int[]]$least, [int]$shift, [double]$step) {
        [double[]]$made = [double[]]::new($sum.Length)
        for ([int]$i = 0; $i -lt $sum.Length; $i++) { $made[$i] = $sum[$i] * [Math]::Pow(2.0, $least[$i % 5120] - 25 + $shift) * $step }
        return $made
    }
    static [int] Largest([int[]]$x) { [int]$most = 0; foreach ($v in $x) { $most = [Math]::Max($most, [Math]::Abs($v)) }; return $most }
    # codes of the transformed h with the fixed gain: (v gain + 2^31) >> 32, kept within -127 and 127. made[0]: how many were cut.
    static [double[]] Fixed([int[]]$v, [long]$gain, [long[]]$cut) {
        [double[]]$made = [double[]]::new($v.Length)
        for ([int]$i = 0; $i -lt $v.Length; $i++) { [long]$q = ([long]$v[$i] * $gain + 2147483648L) -shr 32; if ($q -gt 127) { $q = 127; $cut[0]++ } elseif ($q -lt -127) { $q = -127; $cut[0]++ }; $made[$i] = $q }
        return $made
    }
    # relative RMS error, the worst element over its row's largest, and the rows over a tenth
    static [double[]] Off([double[]]$got, [float[]]$want, [int]$width) {
        [double]$signal = 0.0; [double]$off = 0.0; [double]$worst = 0.0; [int]$over = 0
        for ([int]$from = 0; $from -lt $got.Length; $from += $width) {
            [double]$peak = 0.0; [double]$far = 0.0
            for ([int]$i = $from; $i -lt $from + $width; $i++) { [double]$w = $want[$i]; [double]$d = $got[$i] - $w; $signal += $w * $w; $off += $d * $d; $peak = [Math]::Max($peak, [Math]::Abs($w)); $far = [Math]::Max($far, [Math]::Abs($d)) }
            if ($peak -gt 0.0) { $worst = [Math]::Max($worst, $far / $peak); if ($far -gt 0.1 * $peak) { $over++ } }
        }
        [double[]]$made = [double[]]::new(3); $made[0] = [Math]::Sqrt($off / $signal); $made[1] = $worst; $made[2] = $over
        return $made
    }
}
