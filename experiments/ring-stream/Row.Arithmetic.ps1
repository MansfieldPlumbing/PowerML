# The PC model of New-RowLibrary.ps1's row kernel, the same whole-number steps on one value at a time: the chip has to give these codes to the bit.
# A row of 5,120 floats: times a gain and a sign for each channel, a Walsh-Hadamard transform of each 1,024, and codes -127 to 127 times the row's largest over 127.
# The norm's 1 / RMS is one number a row, so it cancels in the codes; only a row's step needs it, and it is not made here.
class RowPlain {
    # For each channel |gain x sign| = h 2^(e - 15), h in 16,384 to 32,767. made: 5,120 words h 2^16, 5,120 words 0 or -1 for the sign, 5,120 words e.
    static [byte[]] Tables([float[]]$gains, [int[]]$signs) {
        [int[]]$w = [int[]]::new(15360)
        for ([int]$i = 0; $i -lt 5120; $i++) {
            [double]$g = [double]$gains[$i] * $signs[$i]; if ($g -eq 0.0) { continue }
            if ($g -lt 0.0) { $w[5120 + $i] = -1; $g = -$g }
            [int]$k = [Math]::ILogB($g); [int]$h = [int][Math]::Round($g * [Math]::Pow(2.0, 14 - $k)); if ($h -eq 32768) { $h = 16384; $k++ }
            $w[$i] = $h -shl 16; $w[10240 + $i] = $k + 1
        }
        [byte[]]$made = [byte[]]::new(61440); [Buffer]::BlockCopy($w, 0, $made, 0, 61440)
        return $made
    }
    static [int] Bits([float]$v) { return [BitConverter]::SingleToInt32Bits($v) }
    # codes: rows x 5,120, row after row, each byte the code plus 128. found: two words a row, the row's largest exponent E and largest |sum| P.
    static [void] Codes([float[]]$x, [byte[]]$tables, [int]$rows, [byte[]]$codes, [int[]]$found) {
        [int[]]$w = [int[]]::new(15360); [Buffer]::BlockCopy($tables, 0, $w, 0, 61440); [int[]]$v = [int[]]::new(5120)
        for ([int]$row = 0; $row -lt $rows; $row++) {
            [int]$top = 0
            for ([int]$i = 0; $i -lt 5120; $i++) { [int]$e = (([RowPlain]::Bits($x[5120 * $row + $i]) -shr 23) -band 255) + $w[10240 + $i]; if ($e -gt $top) { $top = $e } }
            for ([int]$i = 0; $i -lt 5120; $i++) {
                [int]$b = [RowPlain]::Bits($x[5120 * $row + $i]); [int]$s = ($b -shr 31) -bxor $w[5120 + $i]
                [long]$m = [long]((($b -band 8388607) -bor 8388608) -shl 7); [long]$p = ((($m * ($w[$i] -shr 16)) -shr 14) + 1) -shr 1
                [int]$shift = $top + 10 - ((($b -shr 23) -band 255) + $w[10240 + $i]); if ($shift -gt 31) { $shift = 31 }
                $v[$i] = ([int]($p -shr $shift) -bxor $s) - $s
            }
            for ([int]$block = 0; $block -lt 5120; $block += 1024) {
                for ([int]$half = 1; $half -lt 1024; $half *= 2) {
                    for ([int]$i = $block; $i -lt $block + 1024; $i += 2 * $half) { for ([int]$k = $i; $k -lt $i + $half; $k++) { [int]$a = $v[$k]; [int]$c = $v[$k + $half]; $v[$k] = $a + $c; $v[$k + $half] = $a - $c } }
                }
            }
            [int]$peak = 1; for ([int]$i = 0; $i -lt 5120; $i++) { $peak = [Math]::Max($peak, [Math]::Abs($v[$i])) }
            $found[2 * $row] = $top; $found[2 * $row + 1] = $peak
            # the chip's reciprocal: four Newton steps in single precision
            [int]$places = [Math]::Max(0, 157 - (([RowPlain]::Bits([float]$peak) -shr 23) -band 255))
            [float]$d = [float](($peak -shl $places) -shr 16); [float]$y = [BitConverter]::Int32BitsToSingle(0x7EF311C3 - [RowPlain]::Bits($d))
            for ([int]$n = 0; $n -lt 4; $n++) { [float]$t = [float]($d * $y); $t = [float]([float]2.0 - $t); $y = [float]($y * $t) }
            [int]$gain = [Math]::Min(32767, [int][Math]::Truncate([double][float]($y * [float]532676608.0)))
            for ([int]$i = 0; $i -lt 5120; $i++) {
                [int]$h = ($v[$i] -shl $places) -shr 16; [int]$q = ([Math]::Clamp(($h * $gain + 16384) -shr 15, -32768, 32767) + 64) -shr 7
                $codes[5120 * $row + $i] = [byte](($q + 128) -band 255)
            }
        }
    }
}
