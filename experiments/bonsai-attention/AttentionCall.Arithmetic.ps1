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
    # Where number i of position p of head h stands in the cache, $room positions a head: chunks of 128 positions, 65,536 bytes of keys (KeepKey's order), then as many of values (KeepValue's). Keys are whole numbers of 2^-9, values of 1 over $scale
    static [int] Key([int]$h, [int]$p, [int]$i, [int]$room) { [int]$place = ($i -band -64) + 2 * ($i -band 31) + (($i -band 63) -shr 5); [int]$q = $p -band 127; return 1024 * $room * $h + 131072 * ($p -shr 7) + 16384 * ($q -shr 5) + 128 * ($place -shr 1) + 4 * ($q -band 31) + 2 * ($place -band 1) }
    static [int] Value([int]$h, [int]$p, [int]$i, [int]$room) { [int]$q = $p -band 127; return 1024 * $room * $h + 131072 * ($p -shr 7) + 65536 + 32768 * ($q -shr 6) + 1024 * ($q -band 31) + 128 * ($i -shr 5) + 4 * ($i -band 31) + 2 * (($q -shr 5) -band 1) }
    static [void] Cache([double[]]$keys, [double[]]$values, [int]$room, [int]$past, [double]$scale, [byte[]]$m, [int]$at) {
        for ([int]$h = 0; $h -lt 4; $h++) { for ([int]$p = 0; $p -lt $past; $p++) { for ([int]$i = 0; $i -lt 256; $i++) {
                    [int]$n = 256 * ($room * $h + $p) + $i; [int]$k = [int][Math]::Round($keys[$n] * 512.0); [int]$v = [int][Math]::Round($values[$n] * $scale)
                    if ([Math]::Max([Math]::Abs($k), [Math]::Abs($v)) -gt 32767) { throw 'A key or a value does not fit the cache.' }
                    [int]$a = $at + [AttentionCallPlain]::Key($h, $p, $i, $room); [int]$b = $at + [AttentionCallPlain]::Value($h, $p, $i, $room)
                    $m[$a] = [byte]($k -band 255); $m[$a + 1] = [byte](($k -shr 8) -band 255); $m[$b] = [byte]($v -band 255); $m[$b + 1] = [byte](($v -shr 8) -band 255)
                } } }
    }
    # and back
    static [int] Half([byte[]]$m, [int]$at) { [int]$v = [int]$m[$at] -bor ([int]$m[$at + 1] -shl 8); if ($v -gt 32767) { $v -= 65536 }; return $v }
    static [void] Kept([byte[]]$m, [int]$at, [int]$room, [int]$past, [double]$scale, [double[]]$keys, [double[]]$values) {
        for ([int]$h = 0; $h -lt 4; $h++) { for ([int]$p = 0; $p -lt $past; $p++) { for ([int]$i = 0; $i -lt 256; $i++) {
                    [int]$n = 256 * ($room * $h + $p) + $i; $keys[$n] = [AttentionCallPlain]::Half($m, $at + [AttentionCallPlain]::Key($h, $p, $i, $room)) / 512.0; $values[$n] = [AttentionCallPlain]::Half($m, $at + [AttentionCallPlain]::Value($h, $p, $i, $room)) / $scale
                } } }
    }
    # Numbers that say nothing, to fill fast memory with before a run
    static [void] Noise([byte[]]$m, [int]$at, [int]$count, [uint32]$seed) { [uint32]$h = $seed; for ([int]$i = 0; $i -lt $count; $i++) { $h = $h -bxor ($h -shl 13); $h = $h -bxor ($h -shr 17); $h = $h -bxor ($h -shl 5); $m[$at + $i] = [byte]($h -band 255) } }
}
