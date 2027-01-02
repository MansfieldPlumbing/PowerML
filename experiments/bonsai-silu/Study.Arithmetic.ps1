# The feed forward's SiLU as the phone's row stage works it out, and a closer one, both in the phone's whole numbers, so that the
# whole model can run with them on a PC. Compiled by PSC together with qwen/Layers.ps1. Only for measuring.
class SiluStudy {
    # kind 1: the joined block's row stage and PSC's GateBytes. g is cut down to int16 in steps of 1/512; silu = max(g, 0) - hump(|g|),
    # the hump t / (1 + e^t) in 64 straight pieces over 0 to 8, and its value cut down to steps of 1/512.
    # kind 3: the same without int16's end, so that nothing is cut off at 64: to tell that end from the steps and the pieces.
    # kind 2: silu = g / 2 + |g| T / 2 with T = tanh(|g| / 2) in Q15, from 64 parabolas of width 1/4 over 0 to 16. g itself is never cut down.
    static [int[]] Table([int] $kind) {
        [int[]] $t = [int[]]::new(192)
        for ([int] $n = 0; $n -lt 64; $n++) {
            if ($kind -ne 2) {
                [double] $y0 = [SiluStudy]::Hump($n / 8.0); [double] $y1 = [SiluStudy]::Hump(($n + 1) / 8.0)
                [double] $mid = [SiluStudy]::Hump(($n + 0.5) / 8.0) - ($y0 + $y1) / 2.0
                $t[$n] = [int][Math]::Round(32768.0 * ($y0 + $mid / 2.0) + 32.0)
                $t[64 + $n] = [int][Math]::Round(32768.0 * ($y1 - $y0))
            } else {
                # Through the values at both ends and in the middle, then lifted by half of what is still missing at the worst place.
                [double] $a = [Math]::Tanh($n / 8.0); [double] $m = [Math]::Tanh(($n + 0.5) / 8.0); [double] $b = [Math]::Tanh(($n + 1.0) / 8.0)
                [double] $c2 = 2.0 * ($a + $b - 2.0 * $m); [double] $c1 = $b - $a - $c2
                $t[$n] = [Math]::Min(32767, [int][Math]::Round(32768.0 * $a))
                $t[64 + $n] = [int][Math]::Round(32768.0 * $c1)
                $t[128 + $n] = [int][Math]::Round(32768.0 * $c2)
            }
        }
        return $t
    }
    static [double] Hump([double] $t) { return $t / (1.0 + [Math]::Exp($t)) }
    # The vector unit's vmpyh with rounding and saturation: two Q15 numbers.
    static [int] Times([int] $a, [int] $b) { return [Math]::Min(32767, (2 * $a * $b + 32768) -shr 16) }

    static [double] One([int] $kind, [int[]] $t, [double] $g) {
        if ($kind -ne 2) {
            [double] $end = if ($kind -eq 1) { 32767.0 } else { 1000000000.0 }
            [int] $q = [int][Math]::Clamp([Math]::Floor($g * 512.0), -1.0 - $end, $end)
            [int] $size = [Math]::Min(4095, [Math]::Abs($q))
            [int] $n = $size -shr 6
            [int] $hump = [Math]::Min(32767, $t[$n] + [SiluStudy]::Times(($size -band 63) -shl 9, $t[64 + $n])) -shr 6
            return ([Math]::Max($q, 0) - $hump) / 512.0
        }
        [long] $size27 = [long][Math]::Min([Math]::Floor([Math]::Abs($g) * 134217728.0), 2147483647.0)
        [int] $piece = [int]($size27 -shr 25)
        [int] $f = [int](($size27 -shr 10) -band 32767)
        [int] $slope = $t[64 + $piece] + [SiluStudy]::Times($f, $t[128 + $piece])
        [int] $reach = [Math]::Min(32767, $t[$piece] + [SiluStudy]::Times($f, $slope))
        return 0.5 * ($g + [Math]::Abs($g) * $reach / 32768.0)
    }
    static [void] Bend([int] $kind, [int[]] $t, [float[]] $x, [int] $at, [int] $count) {
        if ($kind -eq 0) { [QwenMath]::Silu($x, $at, $count); return }
        for ([int] $i = $at; $i -lt $at + $count; $i++) { $x[$i] = [float][SiluStudy]::One($kind, $t, [double]$x[$i]) }
    }
    # A turned row as the matrix unit takes it: whole numbers from -127 to 127 times the row's largest over 127.
    static [void] Codes([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $top = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) { $top = [System.Runtime.Intrinsics.Vector512]::Max($top, [System.Runtime.Intrinsics.Vector512]::Abs([System.Runtime.Intrinsics.Vector512]::Create($x, $i))) }
        [float] $peak = 0
        for ([int] $n = 0; $n -lt 16; $n++) { $peak = [MathF]::Max($peak, [System.Runtime.Intrinsics.Vector512]::GetElement($top, $n)) }
        if ($peak -eq [float]0) { return }
        [System.Runtime.Intrinsics.Vector512[float]] $up = [System.Runtime.Intrinsics.Vector512]::Create([float]([float]127 / $peak))
        [System.Runtime.Intrinsics.Vector512[float]] $down = [System.Runtime.Intrinsics.Vector512]::Create([float]($peak / [float]127))
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Round([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($x, $i), $up)), $down), $x, $i)
        }
    }
    # Minus the log of the chance that a row of scores gives to one token.
    static [double] Surprise([float[]] $scores, [int] $at, [int] $count, [int] $token) {
        [double] $top = [double]$scores[$at]
        for ([int] $i = 1; $i -lt $count; $i++) { if ([double]$scores[$at + $i] -gt $top) { $top = [double]$scores[$at + $i] } }
        [double] $sum = 0.0
        for ([int] $i = 0; $i -lt $count; $i++) { $sum += [Math]::Exp([double]$scores[$at + $i] - $top) }
        return [Math]::Log($sum) + $top - [double]$scores[$at + $token]
    }
}
