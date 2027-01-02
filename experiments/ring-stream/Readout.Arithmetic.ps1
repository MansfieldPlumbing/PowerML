# The PC side of the readout probe (New-ReadoutLibrary.ps1), compiled by PSC. A tile is 32 outputs by 40 groups of 128 inputs of 2-bit weights (00 is 0, 01 is 1,
# 11 is -1, 10 is -2), 256 bytes a block of 32 inputs: the code of input i of output o is number 512 (i / 16) + 16 o + 4 (i % 4) + (i % 16) / 4 in it, lowest bits
# first. Row r of a block of activations is byte 32 r + i. The chip gives the two low bytes of each sum: byte 128 (r / 4) + 4 o + r % 4 of a plane, the low plane
# and then the high one, 4,096 bytes a group, 163,840 bytes a tile. Forms: 0, 1 and 5 both planes of every group; 2 the low plane twice; 3 the low plane only;
# 4 one sum of all 40 groups for the whole tile, in the place of group 0.
class ReadoutPlain {
    static [byte[]] Expected([byte[]]$acts, [byte[]]$weights, [int]$tiles, [int]$form) {
        [byte[]]$made = [byte[]]::new(163840 * $tiles)
        [int[]]$w = [int[]]::new(1024); [int[]]$sum = [int[]]::new(2048)
        for ([int]$t = 0; $t -lt $tiles; $t++) {
            [Array]::Clear($sum, 0, 2048)
            for ([int]$d = 0; $d -lt 160; $d++) {
                [int]$from = 40960 * $t + 256 * $d
                for ([int]$o = 0; $o -lt 32; $o++) {
                    for ([int]$i = 0; $i -lt 32; $i++) {
                        [int]$place = 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2)
                        [int]$code = ([int]$weights[$from + ($place -shr 2)] -shr (2 * ($place -band 3))) -band 3
                        if ($code -gt 1) { $code = $code - 4 }
                        $w[32 * $o + $i] = $code
                    }
                }
                for ([int]$r = 0; $r -lt 64; $r++) {
                    [int]$a = 2048 * $d + 32 * $r
                    for ([int]$o = 0; $o -lt 32; $o++) {
                        [int]$s = 0
                        for ([int]$i = 0; $i -lt 32; $i++) { $s += [int]$acts[$a + $i] * $w[32 * $o + $i] }
                        $sum[32 * $r + $o] += $s
                    }
                }
                # the group's last block, or the tile's last for form 4: the planes, and the sums start again
                if (($form -ne 4 -and ($d -band 3) -eq 3) -or ($form -eq 4 -and $d -eq 159)) {
                    [int]$at = 163840 * $t
                    if ($form -ne 4) { $at += 4096 * ($d -shr 2) }
                    for ([int]$r = 0; $r -lt 64; $r++) {
                        for ([int]$o = 0; $o -lt 32; $o++) {
                            [int]$k = $at + 128 * ($r -shr 2) + 4 * $o + ($r -band 3); [int]$v = $sum[32 * $r + $o]
                            $made[$k] = [byte]($v -band 255)
                            if ($form -eq 2) { $made[$k + 2048] = [byte]($v -band 255) } elseif ($form -ne 3) { $made[$k + 2048] = [byte](($v -shr 8) -band 255) }
                        }
                    }
                    [Array]::Clear($sum, 0, 2048)
                }
            }
        }
        return $made
    }
}
