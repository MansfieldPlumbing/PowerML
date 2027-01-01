# The PC model of New-SsmLibrary.ps1's kernel, the same whole-number steps on one value at a time: the chip has to give these words to the bit.
# The two dense matrices of the recurrence's fade and rate (in_proj_a, in_proj_b: 48 x 5,120 each) times the normed rows. A row is whole numbers under its largest
# exponent E, a weight row int16 under its own G, each product rounded to its upper bits, and the sum of 5,120 stays in 32 bits: value = sum x 2^(E + G - 144).
class SsmPlain {
    # w: 96 output rows of 5,120. made: 96 x 5,120 words h 2^16. g: each output row's G.
    static [byte[]] Tables([float[]]$w, [int[]]$g) {
        [int[]]$made = [int[]]::new(491520)
        for ([int]$n = 0; $n -lt 96; $n++) {
            [double]$most = 0.0; for ([int]$i = 0; $i -lt 5120; $i++) { $most = [Math]::Max($most, [Math]::Abs([double]$w[5120 * $n + $i])) }
            $g[$n] = $most -eq 0.0 ? 0 : [Math]::ILogB($most) + 1
            [double]$to = [Math]::Pow(2.0, 15 - $g[$n])
            for ([int]$i = 0; $i -lt 5120; $i++) { $made[5120 * $n + $i] = [Math]::Clamp([int][Math]::Round($w[5120 * $n + $i] * $to), -32767, 32767) -shl 16 }
        }
        [byte[]]$bytes = [byte[]]::new(1966080); [Buffer]::BlockCopy($made, 0, $bytes, 0, 1966080)
        return $bytes
    }
    # found: 64 x 96 sums, then 64 words E
    static [void] Sums([float[]]$x, [byte[]]$tables, [int[]]$found) {
        [int[]]$w = [int[]]::new(491520); [Buffer]::BlockCopy($tables, 0, $w, 0, 1966080); [int[]]$v = [int[]]::new(5120)
        for ([int]$row = 0; $row -lt 64; $row++) {
            [int]$top = 0
            for ([int]$i = 0; $i -lt 5120; $i++) { [int]$e = ([BitConverter]::SingleToInt32Bits($x[5120 * $row + $i]) -shr 23) -band 255; if ($e -gt $top) { $top = $e } }
            for ([int]$i = 0; $i -lt 5120; $i++) {
                [int]$b = [BitConverter]::SingleToInt32Bits($x[5120 * $row + $i]); [int]$s = $b -shr 31
                [int]$m = (($b -band 8388607) -bor 8388608) -shl 7
                [int]$shift = $top + 13 - (($b -shr 23) -band 255); if ($shift -gt 31) { $shift = 31 }
                $v[$i] = (($m -shr $shift) -bxor $s) - $s
            }
            for ([int]$n = 0; $n -lt 96; $n++) {
                [int]$sum = 0
                for ([int]$i = 0; $i -lt 5120; $i++) { $sum += [int](((([long]$v[$i] * ($w[5120 * $n + $i] -shr 16)) -shr 14) + 1) -shr 1) }
                $found[96 * $row + $n] = $sum
            }
            $found[6144 + $row] = $top
        }
    }
}
