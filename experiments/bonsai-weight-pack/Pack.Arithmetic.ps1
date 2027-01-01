# Reads a packed tile back, for the PC to hold it against the checkpoint; compiled by PSC. AttentionCallPlain.Tile (../bonsai-attention) writes it.
class PackPlain {
    # How much of a tile is wrong: weights, steps and seeds that are not the checkpoint's. Each weight is looked for where the matrix unit reads it, each step where FoldPlanes does.
    static [int[]] Wrong([sbyte[]]$t, [double[]]$s, [int[]]$least, [int]$across, [int]$first, [int]$from, [int]$groups, [byte[]]$made, [int]$at) {
        [int]$weights = 0; [int]$steps = 0; [int]$seeds = 0; [int]$table = $at + 1024 * $groups
        for ([int]$o = 0; $o -lt 32; $o++) {
            [int]$n = $first + $o; [double]$sum = 0.0
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [int]$all = 0
                # block of 32 inputs, group of four of them, one byte for weights 0, 4, 8, 12 behind each
                for ([int]$i = 0; $i -lt 128; $i++) {
                    [int]$byte = $at + 1024 * $g + 256 * ($i -shr 5) + 128 * (($i -shr 4) -band 1) + 4 * $o + ($i -band 3); [int]$code = ([int]$made[$byte] -shr (2 * (($i -band 15) -shr 2))) -band 3
                    [int]$value = ($code -band 1) - ($code -band 2); [int]$is = [int]$t[128 * ($n * $across + $from + $g) + $i]; $all += $is; if ($value -ne $is) { $weights++ }
                }
                [int]$where = $table + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); [int]$step = [int]$made[$where] -bor ([int]$made[$where + 1] -shl 8); if ([double]$step * [Math]::Pow(2.0, [double]($least[$n] - 25)) -ne $s[$n * $across + $from + $g]) { $steps++ }
                $sum -= 128.0 * $all * $step
            }
            [double]$seed = [double][BitConverter]::ToInt32($made, $table + 64 * $groups + 4 * $o); if ([Math]::Floor(($sum - $seed) / 4294967296.0) * 4294967296.0 -ne $sum - $seed) { $seeds++ }
        }
        return [int[]]@($weights, $steps, $seeds)
    }
    # Marks the sets of 128 inputs that a tile holds, and returns how many were marked before: each has to come exactly once
    static [int] Mark([bool[]]$seen, [int]$across, [int]$first, [int]$from, [int]$groups) {
        [int]$twice = 0; for ([int]$o = $first; $o -lt $first + 32; $o++) { for ([int]$g = $from; $g -lt $from + $groups; $g++) { if ($seen[$o * $across + $g]) { $twice++ }; $seen[$o * $across + $g] = $true } }; return $twice
    }
}
