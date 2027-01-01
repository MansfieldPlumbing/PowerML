# Moves numbers in and out of a simulated program's memory; compiled by PSC. The reference's own arithmetic is BonsaiPlain in ../bonsai-layer-reference.
class AttentionPlain {
    static [int] Word([byte[]]$m, [int]$at) { return [int]$m[$at] -bor ([int]$m[$at + 1] -shl 8) -bor ([int]$m[$at + 2] -shl 16) -bor ([int]$m[$at + 3] -shl 24) }
    static [void] PutWord([byte[]]$m, [int]$at, [int]$w) { $m[$at] = [byte]($w -band 255); $m[$at + 1] = [byte](($w -shr 8) -band 255); $m[$at + 2] = [byte](($w -shr 16) -band 255); $m[$at + 3] = [byte](($w -shr 24) -band 255) }
    static [int] Half([byte[]]$m, [int]$at) { [int]$v = [int]$m[$at] -bor ([int]$m[$at + 1] -shl 8); if ($v -gt 32767) { $v -= 65536 }; return $v }
    # Returns the largest
    static [double] PutNumbers([double[]]$x, [double]$scale, [byte[]]$m, [int]$at) {
        [double]$most = 0.0
        for ([int]$i = 0; $i -lt $x.Length; $i++) { [double]$v = [Math]::Round($x[$i] * $scale); $most = [Math]::Max($most, [Math]::Abs($v)); [AttentionPlain]::PutWord($m, $at + 4 * $i, [int]$v) }
        return $most
    }
    # Rows of int32, $apart bytes from row to row, times each row's unit
    static [double[]] Numbers([byte[]]$m, [int]$at, [int]$rows, [int]$width, [int]$apart, [double[]]$units) {
        [double[]]$made = [double[]]::new($rows * $width)
        for ([int]$r = 0; $r -lt $rows; $r++) { for ([int]$i = 0; $i -lt $width; $i++) { $made[$r * $width + $i] = [AttentionPlain]::Word($m, $at + $apart * $r + 4 * $i) * $units[$r] } }
        return $made
    }
    static [int] Place([int]$i) { [int]$p = $i -band 63; return ($i -band -64) + 2 * ($p -band 31) + ($p -shr 5) }
    # int16, each 64 numbers in the order 0, 32, 1, 33, ...
    static [void] PutHalves([double[]]$x, [double]$scale, [byte[]]$m, [int]$at) {
        for ([int]$i = 0; $i -lt $x.Length; $i++) { [int]$v = [int][Math]::Round($x[$i] * $scale); [int]$to = $at + 2 * [AttentionPlain]::Place($i); $m[$to] = [byte]($v -band 255); $m[$to + 1] = [byte](($v -shr 8) -band 255) }
    }
    static [double[]] Halves([byte[]]$m, [int]$at, [int]$rows, [int]$width, [int]$apart, [double]$unit) {
        [double[]]$made = [double[]]::new($rows * $width)
        for ([int]$r = 0; $r -lt $rows; $r++) { for ([int]$i = 0; $i -lt $width; $i++) { $made[$r * $width + $i] = [AttentionPlain]::Half($m, $at + $apart * $r + 2 * [AttentionPlain]::Place($i)) * $unit } }
        return $made
    }
    # The cache of keys, 4 heads: 32 positions a panel of 16,384 bytes, word w of a position in lane position % 32 of vector w
    static [double[]] Keys([byte[]]$m, [int]$at, [int]$positions, [double]$unit) {
        [double[]]$made = [double[]]::new(4 * 128 * 256)
        for ([int]$h = 0; $h -lt 4; $h++) { for ([int]$p = 0; $p -lt $positions; $p++) { for ([int]$i = 0; $i -lt 256; $i++) {
                    [int]$half = [AttentionPlain]::Place($i); [int]$from = $at + 65536 * $h + 16384 * ($p -shr 5) + 128 * ($half -shr 1) + 4 * ($p -band 31) + 2 * ($half -band 1)
                    $made[256 * (128 * $h + $p) + $i] = [AttentionPlain]::Half($m, $from) * $unit
                } } }
        return $made
    }
    static [double[]] Signed([byte[]]$m, [int]$at, [int]$count) { [double[]]$made = [double[]]::new($count); for ([int]$i = 0; $i -lt $count; $i++) { [int]$v = [int]$m[$at + $i]; if ($v -gt 127) { $v -= 256 }; $made[$i] = $v }; return $made }
    # How many codes differ, and by how much at most
    static [int[]] Apart([double[]]$a, [double[]]$b) { [int]$count = 0; [int]$most = 0; for ([int]$i = 0; $i -lt $a.Length; $i++) { [int]$d = [int][Math]::Abs($a[$i] - $b[$i]); if ($d -ne 0) { $count++ }; $most = [Math]::Max($most, $d) }; return [int[]]@($count, $most) }
    # Codes in the matrix unit's tiles of 64 rows by 32 inputs, plus 128: how many are not where they should be
    static [int] TilesWrong([byte[]]$m, [int]$at, [double[]]$codes, [int]$inputs) {
        [int]$wrong = 0; for ([int]$r = 0; $r -lt 64; $r++) { for ([int]$i = 0; $i -lt $inputs; $i++) { if ([int]$m[$at + 2048 * ($i -shr 5) + 32 * $r + ($i -band 31)] -ne [int]$codes[$inputs * $r + $i] + 128) { $wrong++ } } }; return $wrong
    }
    static [double] Most([byte[]]$n) { [double]$most = 0.0; for ([int]$i = 0; $i -lt $n.Length; $i += 4) { $most = [Math]::Max($most, [Math]::Abs([double][AttentionPlain]::Word($n, $i))) }; return $most }
    # A tile of 32 outputs as PSC's FoldPlanes takes it. Steps: whole numbers over each output's power of two, two groups a vector, and one vector more that is read and not used
    static [void] PutSteps([double[]]$s, [int[]]$least, [int]$first, [int]$groups, [byte[]]$m, [int]$at) {
        for ([int]$o = 0; $o -lt 32; $o++) { for ([int]$g = 0; $g -lt $groups; $g++) { [int]$v = [int][Math]::ScaleB($s[($first + $o) * $groups + $g], 25 - $least[$first + $o]); [int]$to = $at + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $m[$to] = [byte]($v -band 255); $m[$to + 1] = [byte](($v -shr 8) -band 255) } }
    }
    # What the matrix unit leaves of 64 rows: the sum of t (q + 128) over each 128 inputs, low and high bytes in tiles of their own. seed: what the 128 adds, taken away.
    static [void] PutPlanes([sbyte[]]$t, [double[]]$codes, [int]$first, [int]$groups, [byte[]]$m, [int]$steps, [int]$planes, [int]$seed) {
        [int]$inputs = 128 * $groups; [int[]]$sums = [int[]]::new(64)
        for ([int]$o = 0; $o -lt 32; $o++) {
            [long]$less = 0
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [int]$all = 0; [int]$w = ($first + $o) * $inputs + 128 * $g; for ([int]$k = 0; $k -lt 128; $k++) { $all += [int]$t[$w + $k] }
                for ([int]$r = 0; $r -lt 64; $r++) {
                    [int]$sum = 128 * $all; [int]$q = $r * $inputs + 128 * $g; for ([int]$k = 0; $k -lt 128; $k++) { $sum += [int]$t[$w + $k] * [int]$codes[$q + $k] }
                    [int]$to = $planes + 4096 * $g + 128 * ($r -shr 2) + 4 * $o + ($r -band 3); $m[$to] = [byte]($sum -band 255); $m[$to + 2048] = [byte](($sum -shr 8) -band 255)
                }
                $less -= [long](128 * $all) * [long][AttentionPlain]::Half($m, $steps + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1))
            }
            [AttentionPlain]::PutWord($m, $seed + 4 * $o, [int]($less -band 0x7FFFFFFF) -bor ([int](($less -shr 31) -band 1) -shl 31))
        }
    }
    static [int] FoldsWrong([byte[]]$m, [int]$at, [byte[]]$n, [int]$first, [int]$outputs) {
        [int]$wrong = 0; for ([int]$r = 0; $r -lt 64; $r++) { for ([int]$o = 0; $o -lt 32; $o++) { if ([AttentionPlain]::Word($m, $at + 128 * $r + 4 * $o) -ne [AttentionPlain]::Word($n, 4 * ($r * $outputs + $first + $o))) { $wrong++ } } }; return $wrong
    }
}
