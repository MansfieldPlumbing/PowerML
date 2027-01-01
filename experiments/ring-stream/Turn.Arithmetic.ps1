# The PC model of New-RowLibrary.ps1 -Turn, the same whole-number steps on one value at a time: the chip has to give these codes and words to the bit.
# A row of 6,144 whole numbers (the recurrence's gated heads, 2^-18): moved so that the largest is under 2^20, times the channel's sign, a Walsh-Hadamard transform of
# each 1,024, and codes -127 to 127 times the row's largest over 127. A row's step is P 2^(-18 - a) / (127 x 32). The code steps are Row.Arithmetic.ps1's.
class TurnPlain {
    # codes: rows x width, each byte the code plus 128. found: two words a row, the places a (left, negative right) and the largest |sum| P.
    static [void] Codes([int[]]$x, [int[]]$signs, [int]$rows, [int]$width, [byte[]]$codes, [int[]]$found) {
        [int[]]$v = [int[]]::new($width)
        for ([int]$row = 0; $row -lt $rows; $row++) {
            [int]$most = 1; for ([int]$i = 0; $i -lt $width; $i++) { $most = [Math]::Max($most, [Math]::Abs($x[$width * $row + $i])) }
            [int]$a = 146 - (([BitConverter]::SingleToInt32Bits([float]$most) -shr 23) -band 255)
            for ([int]$i = 0; $i -lt $width; $i++) { [int]$m = ($x[$width * $row + $i] -shl [Math]::Max($a, 0)) -shr [Math]::Max(-$a, 0); $v[$i] = ($m -bxor $signs[$i]) - $signs[$i] }
            for ([int]$block = 0; $block -lt $width; $block += 1024) {
                for ([int]$half = 1; $half -lt 1024; $half *= 2) {
                    for ([int]$i = $block; $i -lt $block + 1024; $i += 2 * $half) { for ([int]$k = $i; $k -lt $i + $half; $k++) { [int]$p = $v[$k]; [int]$c = $v[$k + $half]; $v[$k] = $p + $c; $v[$k + $half] = $p - $c } }
                }
            }
            [int]$peak = 1; for ([int]$i = 0; $i -lt $width; $i++) { $peak = [Math]::Max($peak, [Math]::Abs($v[$i])) }
            $found[2 * $row] = $a; $found[2 * $row + 1] = $peak
            [int]$places = [Math]::Max(0, 157 - (([BitConverter]::SingleToInt32Bits([float]$peak) -shr 23) -band 255))
            [float]$d = [float](($peak -shl $places) -shr 16); [float]$y = [BitConverter]::Int32BitsToSingle(0x7EF311C3 - [BitConverter]::SingleToInt32Bits($d))
            for ([int]$n = 0; $n -lt 4; $n++) { [float]$t = [float]($d * $y); $t = [float]([float]2.0 - $t); $y = [float]($y * $t) }
            [int]$gain = [Math]::Min(32767, [int][Math]::Truncate([double][float]($y * [float]532676608.0)))
            for ([int]$i = 0; $i -lt $width; $i++) {
                [int]$h = ($v[$i] -shl $places) -shr 16; [int]$q = ([Math]::Clamp(($h * $gain + 16384) -shr 15, -32768, 32767) + 64) -shr 7
                $codes[$width * $row + $i] = [byte](($q + 128) -band 255)
            }
        }
    }
}