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
    # A matrix that is not ternary, as main/code's kernels take it (Ssm::Tables and Conv::Tables in ../ring-stream): 16-bit numbers row after row, each worth 2^(G - 15), and G of each row as a word at $words.
    # Returns how many of them, read back, are further from the checkpoint's than half a step.
    static [int] Dense([float[]]$w, [int]$rows, [int]$across, [byte[]]$made, [int]$at, [int]$words) {
        [int]$far = 0
        for ([int]$n = 0; $n -lt $rows; $n++) {
            [double]$most = 0.0; for ([int]$i = 0; $i -lt $across; $i++) { $most = [Math]::Max($most, [Math]::Abs([double]$w[$across * $n + $i])) }
            [int]$g = 0; if ($most -ne 0.0) { $g = [Math]::ILogB($most) + 1 }; [double]$to = [Math]::Pow(2.0, [double](15 - $g)); for ([int]$q = 0; $q -lt 4; $q++) { $made[$words + 4 * $n + $q] = [byte](($g -shr (8 * $q)) -band 255) }
            for ([int]$i = 0; $i -lt $across; $i++) {
                [double]$exact = [double]$w[$across * $n + $i] * $to; [int]$is = [Math]::Clamp([int][Math]::Round($exact), -32767, 32767); [int]$where = $at + 2 * ($across * $n + $i); $made[$where] = [byte]($is -band 255); $made[$where + 1] = [byte](($is -shr 8) -band 255)
                [double]$off = [Math]::Abs([double][BitConverter]::ToInt16($made, $where) - $exact); if ($off -gt 0.5 -and [Math]::Abs($exact) -le 32767.0) { $far++ } elseif ($off -gt 1.0) { $far++ }
            }
        }
        return $far
    }
    # Channels by taps, turned about
    static [float[]] Turned([float[]]$w, [int]$channels, [int]$taps) { [float[]]$made = [float[]]::new($channels * $taps); for ([int]$c = 0; $c -lt $channels; $c++) { for ([int]$k = 0; $k -lt $taps; $k++) { $made[$channels * $k + $c] = $w[$taps * $c + $k] } }; return $made }
    # Marks the sets of 128 inputs that a tile holds, and returns how many were marked before: each has to come exactly once
    static [int] Mark([bool[]]$seen, [int]$across, [int]$first, [int]$from, [int]$groups) {
        [int]$twice = 0; for ([int]$o = $first; $o -lt $first + 32; $o++) { for ([int]$g = $from; $g -lt $from + $groups; $g++) { if ($seen[$o * $across + $g]) { $twice++ }; $seen[$o * $across + $g] = $true } }; return $twice
    }
}
