# The bytes that one attention layer's program is given, compiled by PSC. Codes (-1, 0, 1) and steps are BonsaiPlain's (../bonsai-layer-reference).
class AttentionCallPlain {
    static [void] PutWord([byte[]]$m, [int]$at, [int]$w) { $m[$at] = [byte]($w -band 255); $m[$at + 1] = [byte](($w -shr 8) -band 255); $m[$at + 2] = [byte](($w -shr 16) -band 255); $m[$at + 3] = [byte](($w -shr 24) -band 255) }
    # One tile of 32 outputs over $groups sets of 128 inputs from set $from on: 1,024 bytes of 2-bit weights a set in the matrix unit's order, then what FoldPlanes takes:
    # 64 bytes of steps a set, each a whole number over its output's power of two, and the seed, which takes away what the 128 added to each input gives.
    # Weight i of output o in a block of 32 inputs is number 512 (i / 16) + 16 o + 4 (i % 4) + (i % 16) / 4, lowest bits first.
    static [void] Tile([sbyte[]]$t, [double[]]$s, [int[]]$least, [int]$across, [int]$first, [int]$from, [int]$groups, [byte[]]$made, [int]$at) {
        [int]$steps = $at + 1024 * $groups
        for ([int]$o = 0; $o -lt 32; $o++) {
            [int]$n = $first + $o; [long]$less = 0
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [double]$exact = [Math]::ScaleB($s[$n * $across + $from + $g], 25 - $least[$n]); [int]$v = [int]$exact
                if ([double]$v -ne $exact -or $v -lt 0 -or $v -gt 32767) { throw 'A step is not whole, or does not fit 16 bits.' }
                [int]$to = $steps + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$to] = [byte]($v -band 255); $made[$to + 1] = [byte](($v -shr 8) -band 255)
                [int]$w = 128 * ($n * $across + $from + $g); [int]$all = 0
                for ([int]$i = 0; $i -lt 128; $i++) {
                    [int]$one = [int]$t[$w + $i]; $all += $one
                    [int]$place = 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2); [int]$b = $at + 1024 * $g + ($place -shr 2)
                    $made[$b] = [byte]([int]$made[$b] -bor (($one -band 3) -shl (2 * ($place -band 3))))
                }
                $less -= [long](128 * $all) * [long]$v
            }
            [AttentionCallPlain]::PutWord($made, $steps + 64 * $groups + 4 * $o, [int]($less -band 0x7FFFFFFF) -bor ([int](($less -shr 31) -band 1) -shl 31))
        }
    }
    # Numbers that say nothing, to fill fast memory with before a run
    static [void] Noise([byte[]]$m, [int]$at, [int]$count, [uint32]$seed) { [uint32]$h = $seed; for ([int]$i = 0; $i -lt $count; $i++) { $h = $h -bxor ($h -shl 13); $h = $h -bxor ($h -shr 17); $h = $h -bxor ($h -shl 5); $m[$at + $i] = [byte]($h -band 255) } }
}
