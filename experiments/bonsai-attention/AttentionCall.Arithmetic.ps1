# The bytes that one attention layer's program is given, compiled by PSC. Codes (-1, 0, 1) and steps are BonsaiPlain's (../bonsai-layer-reference).
class AttentionCallPlain {
    static [void] PutWord([byte[]]$m, [int]$at, [int]$w) { $m[$at] = [byte]($w -band 255); $m[$at + 1] = [byte](($w -shr 8) -band 255); $m[$at + 2] = [byte](($w -shr 16) -band 255); $m[$at + 3] = [byte](($w -shr 24) -band 255) }
    # One tile of 32 outputs over $groups sets of 128 inputs from set $from on: at $at 1,024 bytes of 2-bit weights a set in the matrix unit's order, and at $steps what FoldTiles takes:
    # 64 bytes of steps a set, each a whole number over its output's power of two, and the seed, which takes away what the 128 added to each input gives.
    # Weight i of output o in a block of 32 inputs is number 512 (i / 16) + 16 o + 4 (i % 4) + (i % 16) / 4, lowest bits first.
    static [void] Tile([sbyte[]]$t, [double[]]$s, [int[]]$least, [int]$across, [int]$first, [int]$from, [int]$groups, [byte[]]$made, [int]$at, [int]$steps) {
        for ([int]$o = 0; $o -lt 32; $o++) {
            [int]$n = $first + $o; [long]$less = 0
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [double]$exact = [Math]::ScaleB($s[$n * $across + $from + $g], 25 - $least[$n]); [int]$v = [int]$exact
                if ([double]$v -ne $exact -or $v -lt 0 -or $v -gt 32767) { throw 'A step is not whole, or does not fit 16 bits.' }
                [int]$to = $steps + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$to] = [byte]($v -band 255); $made[$to + 1] = [byte](($v -shr 8) -band 255)
                [int]$all = [AttentionCallPlain]::Set($t, 128 * ($n * $across + $from + $g), $o, $made, $at + 1024 * $g)
                $less -= [long](128 * $all) * [long]$v
            }
            [AttentionCallPlain]::PutWord($made, $steps + 64 * $groups + 4 * $o, [int]($less -band 0x7FFFFFFF) -bor ([int](($less -shr 31) -band 1) -shl 31))
        }
    }
    # The 128 weights of output o in one set of inputs, 2 bits each; their sum
    static [int] Set([sbyte[]]$t, [int]$w, [int]$o, [byte[]]$made, [int]$at) {
        [int]$all = 0
        for ([int]$i = 0; $i -lt 128; $i++) {
            [int]$one = [int]$t[$w + $i]; $all += $one
            [int]$place = 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2); [int]$b = $at + ($place -shr 2)
            $made[$b] = [byte]([int]$made[$b] -bor (($one -band 3) -shl (2 * ($place -band 3))))
        }
        return $all
    }
    # One step an output for each $sets sets of 128 inputs: the mean of the steps, each counted as often as it has weights that are not 0. That is the one nearest to the weights.
    static [double[]] Shared([sbyte[]]$t, [double[]]$s, [int]$across, [int]$sets, [int]$first, [int]$last, [double[]]$made) {
        for ([int]$n = $first; $n -lt $last; $n++) {
            for ([int]$g = 0; $g -lt $across; $g += $sets) {
                [double]$sum = 0.0; [int]$count = 0; for ([int]$q = $g; $q -lt $g + $sets; $q++) { [int]$w = 128 * ($n * $across + $q); [int]$some = 0; for ([int]$i = 0; $i -lt 128; $i++) { if ([int]$t[$w + $i] -ne 0) { $some++ } }; $sum += $some * $s[$n * $across + $q]; $count += $some }
                if ($count -gt 0) { $sum /= $count }; for ([int]$q = $g; $q -lt $g + $sets; $q++) { $made[$n * $across + $q] = $sum }
            }
        }
        return $made
    }
    # The same tile for long sums (PSC's SumKernels): $s has one step for each $sets sets, times $worth it is a whole number below 65,536, 32 words a span. The seed, in sums times steps over 256, stands behind all spans.
    static [void] LongTile([sbyte[]]$t, [double[]]$s, [double]$worth, [int]$across, [int]$first, [int]$from, [int]$groups, [int]$sets, [byte[]]$made, [int]$at, [int]$steps) {
        for ([int]$o = 0; $o -lt 32; $o++) {
            [int]$n = $first + $o; [long]$less = 0; [int]$spans = [int]($groups / $sets)
            for ([int]$span = 0; $span -lt $spans; $span++) {
                [int]$c = [int][Math]::Round($s[$n * $across + $from + $span * $sets] * $worth); if ($c -lt 0 -or $c -gt 65535) { throw 'A step does not fit 16 bits.' }; [AttentionCallPlain]::PutWord($made, $steps + 128 * $span + 4 * $o, $c)
                [int]$all = 0; for ([int]$g = $span * $sets; $g -lt ($span + 1) * $sets; $g++) { $all += [AttentionCallPlain]::Set($t, 128 * ($n * $across + $from + $g), $o, $made, $at + 1024 * $g) }; $less -= [long](128 * $all) * [long]$c
            }
            [AttentionCallPlain]::PutWord($made, $steps + 128 * $spans + 4 * $o, [int]($less -shr 8))
        }
    }
    # Where the low byte of number i of position p of head h stands in the cache, $room positions a head: chunks of 128 positions, 65,536 bytes of keys, then as many of values, as the matrix unit takes them as weights (PSC's PairKernels). 64 positions are 16,384
    # low bytes and then as many high ones, so that a block's keys are one piece; both bytes have a sign. Keys are whole numbers of 2^-9, values of 1 over $scale
    static [int] Key([int]$h, [int]$p, [int]$i, [int]$room) { [int]$q = $p -band 127; return 1024 * $room * $h + 131072 * ($p -shr 7) + 32768 * ($q -shr 6) + 2048 * ($i -shr 5) + 1024 * (($q -shr 5) -band 1) + 128 * (($i -band 31) -shr 2) + 4 * ($q -band 31) + ($i -band 3) }
    static [int] Value([int]$h, [int]$p, [int]$i, [int]$room) { [int]$q = $p -band 127; return 1024 * $room * $h + 131072 * ($p -shr 7) + 65536 + 32768 * ($q -shr 6) + 4096 * ($i -shr 6) + 2048 * (($q -shr 5) -band 1) + 1024 * (($i -shr 5) -band 1) + 128 * (($q -band 31) -shr 2) + 4 * ($i -band 31) + ($q -band 3) }
    static [void] Put([byte[]]$m, [int]$at, [int]$v) { $m[$at] = [byte]($v -band 255); $m[$at + 16384] = [byte]((($v + 128) -shr 8) -band 255) }
    static [void] Cache([double[]]$keys, [double[]]$values, [int]$room, [int]$past, [double]$scale, [byte[]]$m, [int]$at) {
        for ([int]$h = 0; $h -lt 4; $h++) { for ([int]$p = 0; $p -lt $past; $p++) { for ([int]$i = 0; $i -lt 256; $i++) {
                    [int]$n = 256 * ($room * $h + $p) + $i; [int]$k = [int][Math]::Round($keys[$n] * 512.0); [int]$v = [int][Math]::Round($values[$n] * $scale)
                    if ([Math]::Max([Math]::Abs($k), [Math]::Abs($v)) -gt 32767) { throw 'A key or a value does not fit the cache.' }; $k = [Math]::Min($k, 32639); $v = [Math]::Min($v, 32639)
                    [int]$a = $at + [AttentionCallPlain]::Key($h, $p, $i, $room); [int]$b = $at + [AttentionCallPlain]::Value($h, $p, $i, $room)
                    [AttentionCallPlain]::Put($m, $a, $k); [AttentionCallPlain]::Put($m, $b, $v)
                } } }
    }
    # and back
    static [int] Half([byte[]]$m, [int]$at) { [int]$l = [int]$m[$at]; if ($l -gt 127) { $l -= 256 }; [int]$v = [int]$m[$at + 16384]; if ($v -gt 127) { $v -= 256 }; return 256 * $v + $l }
    static [void] Kept([byte[]]$m, [int]$at, [int]$room, [int]$past, [double]$scale, [double[]]$keys, [double[]]$values) {
        for ([int]$h = 0; $h -lt 4; $h++) { for ([int]$p = 0; $p -lt $past; $p++) { for ([int]$i = 0; $i -lt 256; $i++) {
                    [int]$n = 256 * ($room * $h + $p) + $i; $keys[$n] = [AttentionCallPlain]::Half($m, $at + [AttentionCallPlain]::Key($h, $p, $i, $room)) / 512.0; $values[$n] = [AttentionCallPlain]::Half($m, $at + [AttentionCallPlain]::Value($h, $p, $i, $room)) / $scale
                } } }
    }
    # Numbers that say nothing, to fill fast memory with before a run
    static [void] Noise([byte[]]$m, [int]$at, [int]$count, [uint32]$seed) { [uint32]$h = $seed; for ([int]$i = 0; $i -lt $count; $i++) { $h = $h -bxor ($h -shl 13); $h = $h -bxor ($h -shr 17); $h = $h -bxor ($h -shl 5); $m[$at + $i] = [byte]($h -band 255) } }
}
