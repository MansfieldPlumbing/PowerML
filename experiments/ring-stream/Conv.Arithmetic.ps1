# The PC model of New-ConvLibrary.ps1's kernel, the same whole-number steps on one value at a time: the chip has to give these words to the bit.
# The recurrence's four taps down the rows (conv1d, each channel by its own four weights, oldest first) and their SiLU. All 67 rows (three before the block) are
# whole numbers under the largest exponent E, the weights int16 under one G, so a tap sum is a whole number of 2^(G + E - 154). The SiLU is PSC's
# [GateKernels]::SiluTimes with its second factor at 2^30: SiLU(g) = (g + |g| T) / 2, T = tanh(|g| / 2) in Q15 from three tables.
class ConvPlain {
    # w: 10,240 channels of 4. made: 4 x 10,240 words h 2^16, tap after tap; then SiLU's tables (384 bytes), and at 448 bytes past them the word G.
    static [byte[]] Tables([float[]]$w, [byte[]]$silu) {
        [double]$most = 0.0; for ([int]$i = 0; $i -lt 40960; $i++) { $most = [Math]::Max($most, [Math]::Abs([double]$w[$i])) }
        [int]$g = [Math]::ILogB($most) + 1; [double]$to = [Math]::Pow(2.0, 15 - $g); [int[]]$words = [int[]]::new(40960)
        for ([int]$c = 0; $c -lt 10240; $c++) { for ([int]$k = 0; $k -lt 4; $k++) { $words[10240 * $k + $c] = [Math]::Clamp([int][Math]::Round($w[4 * $c + $k] * $to), -32767, 32767) -shl 16 } }
        [byte[]]$made = [byte[]]::new(164352); [Buffer]::BlockCopy($words, 0, $made, 0, 163840); [Array]::Copy($silu, 0, $made, 163840, 384)
        [int[]]$one = [int[]]::new(1); $one[0] = $g; [Buffer]::BlockCopy($one, 0, $made, 164288, 4)
        return $made
    }
    static [int] Half([int]$a, [int]$b) { return [Math]::Clamp(($a * $b + 16384) -shr 15, -32768, 32767) }
    # x: 67 rows of 10,240. taps, bent: 64 rows. Returns E.
    static [int] Run([float[]]$x, [byte[]]$tables, [int[]]$taps, [int[]]$bent) {
        [int[]]$w = [int[]]::new(40960); [Buffer]::BlockCopy($tables, 0, $w, 0, 163840); [int]$g = [BitConverter]::ToInt32($tables, 164288)
        [int]$top = 0; for ([int]$i = 0; $i -lt 686080; $i++) { [int]$e = ([BitConverter]::SingleToInt32Bits($x[$i]) -shr 23) -band 255; if ($e -gt $top) { $top = $e } }
        [int[]]$v = [int[]]::new(686080)
        for ([int]$i = 0; $i -lt 686080; $i++) {
            [int]$b = [BitConverter]::SingleToInt32Bits($x[$i]); [int]$s = $b -shr 31; [int]$m = (($b -band 8388607) -bor 8388608) -shl 7
            [int]$shift = $top + 3 - (($b -shr 23) -band 255); if ($shift -gt 31) { $shift = 31 }
            $v[$i] = (($m -shr $shift) -bxor $s) - $s
        }
        # the SiLU's numbers, from the value of 1
        [int]$unit = ($g + $top - 27) -shl 23; [int]$p = (($unit -shr 23) -band 511) - 100
        [int]$mantissa = [Math]::Min(32767, (($unit -band 8388607) + 8388864) -shr 9); [int]$drop = [Math]::Max(0 - $p, 0); $p = [Math]::Max($p, 0)
        [int]$factor = $mantissa -shr $drop; [long]$limit = 1073741823 -shr $p
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$c = 0; $c -lt 10240; $c++) {
                [int]$sum = 0
                for ([int]$k = 0; $k -lt 4; $k++) { $sum += [int](((([long]$v[10240 * ($r + $k) + $c] * ($w[10240 * $k + $c] -shr 16)) -shr 14) + 1) -shr 1) }
                $taps[10240 * $r + $c] = $sum
                [long]$size = [Math]::Abs([long]$sum)
                [int]$t = [int][Math]::Min(((($size * $factor) -shr 14) + 1) -shr 1, $limit)
                [int]$piece = ($t -shl $p) -shr 24; [int]$f = (($t -shl ($p + 7)) -shr 16) -band 32767
                [int]$at = $piece -lt 32 ? 4 * $piece : 4 * ($piece - 32) + 2
                [int]$a = [BitConverter]::ToInt16($tables, 163840 + $at); [int]$b = [BitConverter]::ToInt16($tables, 163968 + $at); [int]$d = [BitConverter]::ToInt16($tables, 164096 + $at)
                [int]$rise = $b + [ConvPlain]::Half($f, $d); $rise = (($rise + 32768) -band 65535) - 32768
                [int]$reach = [Math]::Clamp($a + [ConvPlain]::Half($f, $rise), -32768, 32767)
                [int]$part = 0
                if ((($c -shr 5) -band 1) -eq 1) { $part = [int](((($size * $reach) -shr 14) + 1) -shr 1) }
                else { $part = 2 * [int](($size * ($reach -band 65535)) -shr 16) }
                $bent[10240 * $r + $c] = [int](([long]($sum + $part) + 1) -shr 1)
            }
        }
        return $top
    }
}
