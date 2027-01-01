# The PC's side of the long matrix run, compiled by PSC: one output tile's sums by plain arithmetic, from what the bytes mean.
# A tile is 32 outputs by 160 blocks of 32 inputs. A block of weights is 256 bytes of 2-bit codes (00 is 0, 01 is 1, 10 is -2, 11 is -1); the code of input i
# of output o is number 512 (i / 16) + 16 o + 4 (i % 4) + (i % 16) / 4 in it, lowest bits first (yue2/phone-test/low-bit/README.md). Input i of row r of a block
# of activations is byte 32 r + i. What came back: four planes of 2,048 bytes; output o of row r is at 128 (r / 4) + 4 o + r % 4 of each, bits 0 to 30 with a sign.
class HmxRunPlain {
    static [int] Wrong([byte[]]$acts, [int]$actAt, [byte[]]$weights, [int]$weightAt, [byte[]]$got, [int]$gotAt) {
        [long[]] $sums = [long[]]::new(2048)
        [int[]] $w = [int[]]::new(1024)
        for ([int] $d = 0; $d -lt 160; $d++) {
            [int] $from = $weightAt + 256 * $d
            [int] $a = $actAt + 2048 * $d
            for ([int] $o = 0; $o -lt 32; $o++) {
                for ([int] $i = 0; $i -lt 32; $i++) {
                    [int] $place = 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2)
                    [int] $code = ([int]$weights[$from + ($place -shr 2)] -shr (2 * ($place -band 3))) -band 3
                    if ($code -gt 1) { $code = $code - 4 }
                    $w[32 * $o + $i] = $code
                }
            }
            for ([int] $r = 0; $r -lt 64; $r++) {
                for ([int] $o = 0; $o -lt 32; $o++) {
                    [int] $s = 0
                    for ([int] $i = 0; $i -lt 32; $i++) { $s += [int]$acts[$a + 32 * $r + $i] * $w[32 * $o + $i] }
                    $sums[32 * $r + $o] += $s
                }
            }
        }
        [int] $wrong = 0
        for ([int] $r = 0; $r -lt 64; $r++) {
            for ([int] $o = 0; $o -lt 32; $o++) {
                [int] $k = $gotAt + 128 * ($r -shr 2) + 4 * $o + ($r -band 3)
                [long] $v = [long]$got[$k] -bor ([long]$got[$k + 2048] -shl 8) -bor ([long]$got[$k + 4096] -shl 16) -bor ([long]($got[$k + 6144] -shr 1) -shl 24)
                if (($v -band 1073741824L) -ne 0) { $v -= 2147483648L }
                if ($v -ne $sums[32 * $r + $o]) { $wrong++ }
            }
        }
        return $wrong
    }
}
