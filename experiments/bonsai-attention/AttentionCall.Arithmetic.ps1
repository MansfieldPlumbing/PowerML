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
    static [int] Set([sbyte[]]$t, [int]$w, [int]$o, [byte[]]$made, [int]$at) { return [AttentionCallPlain]::Set($t, $w, $o, $made, $at, $false, $false) }
    # $turned: the inputs stand in the order of PSC's ShortKernels::Column; $minus: with the other sign. The formula is the Column of PSC up to aafd0b56; whoever builds with another PSC sets Order to its 128 values
    static [int[]] $Order
    static [int] Set([sbyte[]]$t, [int]$w, [int]$o, [byte[]]$made, [int]$at, [bool]$turned, [bool]$minus) {
        [int]$all = 0
        for ([int]$i = 0; $i -lt 128; $i++) {
            [int]$from = $i; if ($turned) { $from = 32 * ($i -band 1) + 64 * ($i -shr 6) + (($i -shr 1) -band 31); if ($null -ne [AttentionCallPlain]::Order) { $from = [AttentionCallPlain]::Order[$i] } }; [int]$one = [int]$t[$w + $from]; if ($minus) { $one = -$one }; $all += $one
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
    # the nearest odd number from 1 to 127
    static [int] Part([double]$s, [double]$top) { [int]$half = [int][Math]::Floor(63.5 * $s / $top); return 2 * [Math]::Max(0, [Math]::Min(63, $half)) + 1 }
    # the larger of the sums of an output's weights above and below 0, as bytes: what codes from 0 to 255 can make of them at most is 255 times that
    static [long] Side([sbyte[]]$t, [double[]]$s, [double]$top, [int]$w, [int]$at, [int]$sets) { [long]$up = 0; [long]$down = 0; for ([int]$g = 0; $g -lt $sets; $g++) { [int]$part = [AttentionCallPlain]::Part($s[$at + $g], $top); for ([int]$i = 0; $i -lt 128; $i++) { [int]$one = [int]$t[$w + 128 * $g + $i]; if ($one -gt 0) { $up += $part } elseif ($one -lt 0) { $down += $part } } }; return [Math]::Max($up, $down) }
    static [double[]] Tops([double[]]$s, [int]$across, [double[]]$made) { for ([int]$n = 0; $n -lt $made.Length; $n++) { [double]$most = 0.0; for ([int]$g = 0; $g -lt $across; $g++) { $most = [Math]::Max($most, $s[$n * $across + $g]) }; $made[$n] = $most }; return $made }
    # the steps as they come out of whole parts of 127 of each output's largest
    static [double[]] Parts([double[]]$s, [int]$across, [int]$first, [int]$last, [double[]]$made) {
        for ([int]$n = $first; $n -lt $last; $n++) { [double]$most = 0.0; for ([int]$g = 0; $g -lt $across; $g++) { $most = [Math]::Max($most, $s[$n * $across + $g]) }; for ([int]$g = 0; $g -lt $across; $g++) { $made[$n * $across + $g] = [AttentionCallPlain]::Part($s[$n * $across + $g], $most) * $most / 127.0 } }
        return $made
    }
    # The length of each row of byte weights, times its output's largest step, the largest over pieces of $sets sets: by Cauchy and Schwarz no sum of its products is larger than that times the length of the codes
    static [void] Lengths([sbyte[]]$t, [double[]]$s, [double[]]$top, [int]$across, [int]$sets, [int]$first, [int]$last, [double[]]$made) {
        for ([int]$n = $first; $n -lt $last; $n++) {
            [double]$most = 0.0
            for ([int]$from = 0; $from -lt $across; $from += $sets) {
                [double]$all = 0.0; for ([int]$g = $from; $g -lt $from + $sets -and $g -lt $across; $g++) { [int]$some = 0; for ([int]$i = 128 * ($n * $across + $g); $i -lt 128 * ($n * $across + $g + 1); $i++) { if ($t[$i] -ne 0) { $some++ } }; [double]$part = [AttentionCallPlain]::Part($s[$n * $across + $g], $top[$n]); $all += $some * $part * $part }
                $most = [Math]::Max($most, [Math]::Sqrt($all) * $top[$n])
            }
            $made[$n] = $most
        }
    }
    # The same tile for weights that the chip turns into bytes: the 2 bits as they are, and a set's step as an odd number of parts of its output's largest, 127, $top, its top bit set (PSC's UnpackKernels); output o of set g at $parts + 128 (g / 4) + 4 o + g % 4. Then for each
    # $signs, if there are any, turns the outputs whose byte there is above 127, and $turned is Set's.
    # $sets sets 256 bytes at $coefs, the matrix unit's output table for the low one of two planes: words $words[output], whose table's scale is $scales[output], and offsets that take off what the codes' 128 added and put the sum in the middle
    # of 16 bits, with a half so that what is cut off is rounded
    static [void] ByteTile([sbyte[]]$t, [double[]]$s, [double[]]$top, [int[]]$words, [double[]]$scales, [int]$across, [int]$first, [int]$from, [int]$groups, [int]$sets, [byte[]]$made, [int]$at, [int]$parts, [int]$coefs, [bool]$turned, [byte[]]$signs) {
        for ([int]$o = 0; $o -lt 32; $o++) {
            [int]$n = $first + $o
            for ([int]$from_ = 0; $from_ -lt $groups; $from_ += $sets) {
                [long]$less = 0; [long]$size = 0
                for ([int]$g = $from_; $g -lt $from_ + $sets; $g++) {
                    [int]$part = [AttentionCallPlain]::Part($s[$n * $across + $from + $g], $top[$n]); $made[$parts + 128 * ($g -shr 2) + 4 * $o + ($g -band 3)] = [byte](128 -bor $part)
                    [int]$all = [AttentionCallPlain]::Set($t, 128 * ($n * $across + $from + $g), $o, $made, $at + 1024 * $g, $turned, ($signs.Length -gt 0 -and $signs[$n] -gt 127)); $less -= [long](128 * $all) * [long]$part; $size += [long](128 * $part)
                }
                if ($size * 255 -ge 268435456 -and [AttentionCallPlain]::Side($t, $s, $top[$n], 128 * ($n * $across + $from + $from_), $n * $across + $from + $from_, $sets) * 255 -ge 134217728) { throw 'A sum may leave its 28 bits.' }
                [int]$to = $coefs + 256 * [int]($from_ / $sets) + 4 * $o; [double]$offset = [Math]::Round(32768.5 / $scales[$n] + $less); if ([Math]::Abs($offset) -ge 268435456.0) { throw 'An offset does not fit.' }; [AttentionCallPlain]::PutWord($made, $to, $words[$n]); [AttentionCallPlain]::PutWord($made, $to + 128, [int]$offset)
            }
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
