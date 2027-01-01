# The PC's side of the joined MLP block, compiled by PSC. Gate and up of layer 0: 2 x Inner outputs by 5,120 inputs, weights s t with t in -1, 0, 1 and one FP16 scale s
# for every 128 inputs of an output (the bias is -s). Inputs are 8-bit codes q per row (step = peak / 127, ties to even); the matrix unit sees a = q + 128.
# s = M 2^(E - 25) with M odd or zero. With Eo the least E of an output, gate[r, o] = step_r 2^(Eo - 25) N[r, o], and
# N[r, o] = sum over g of (M_g << (E_g - Eo)) p[r, o, g] - C[o], p = sum over the group of t a, C[o] = 128 sum over g of (M_g << (E_g - Eo)) sum over the group of t.
# N is an int32 and exact. The expected N is worked out from the GGUF file's PTQ1_0 blocks; the tables the chip reads are made from the safetensors file.
class JoinedPlain {
    static [void] Quantize([float[]]$x, [int]$rows, [int]$width, [byte[]]$acts, [double[]]$steps) {
        [int]$depth = $width / 32
        for ([int]$r = 0; $r -lt $rows; $r++) {
            [double]$peak = 0.0
            for ([int]$i = 0; $i -lt $width; $i++) { [double]$v = [Math]::Abs([double]$x[$r * $width + $i]); if ($v -gt $peak) { $peak = $v } }
            [double]$step = $peak / 127.0; $steps[$r] = $step
            for ([int]$i = 0; $i -lt $width; $i++) {
                [int]$q = 0
                if ($step -ne 0.0) { $q = [int][Math]::Clamp([Math]::Round([double]$x[$r * $width + $i] / $step), -127.0, 127.0) }
                $acts[2048 * ($i -shr 5) + 32 * $r + ($i -band 31)] = [byte]($q + 128)
            }
        }
    }
    # M odd or zero, and E, of an FP16 number that is not negative
    static [void] Split([int]$half, [int[]]$made) {
        [int]$e = ($half -shr 10) -band 31; [int]$m = $half -band 1023
        if ($e -eq 31 -or ($half -band 0x8000) -ne 0) { throw 'A scale is negative or not a number.' }
        if ($e -ne 0) { $m += 1024 } else { $e = 1 }
        if ($m -ne 0) { while (($m -band 1) -eq 0) { $m = $m -shr 1; $e++ } }
        $made[0] = $m; $made[1] = $e
    }
    static [int] Code([byte[]]$rows, [int]$rowBytes, [int]$n, [int]$k) { return (([int]$rows[$n * $rowBytes + ($k -shr 2)] -shr (2 * ($k -band 3))) -band 3) - 1 }
    # rows: 2-bit codes, rowBytes a row; scales: FP16, 40 a row; record bytes for a tile: 40 groups of two vectors of 64 int16 (c and 2,047, then c >> 11, each output
    # twice), then C as 32 int32; padded to 10,496. least: Eo of each output. With pairs = 1 every coefficient has to fit int16 and the first vector holds it whole.
    # most[0] gets the largest coefficient.
    static [byte[]] Tables([byte[]]$rows, [int]$rowBytes, [byte[]]$scales, [int]$outputs, [int]$groups, [int[]]$least, [int]$pairs, [long[]]$most) {
        [byte[]]$made = [byte[]]::new(10496 * ($outputs / 32)); [int[]]$pair = [int[]]::new(2); [int[]]$m = [int[]]::new($groups); [int[]]$e = [int[]]::new($groups)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            [int]$eo = 99
            for ([int]$g = 0; $g -lt $groups; $g++) { [JoinedPlain]::Split([BitConverter]::ToUInt16($scales, 2 * ($groups * $n + $g)), $pair); $m[$g] = $pair[0]; $e[$g] = $pair[1]; if ($pair[0] -ne 0 -and $pair[1] -lt $eo) { $eo = $pair[1] } }
            if ($eo -eq 99) { $eo = 25 }
            $least[$n] = $eo
            [long]$seed = 0; [int]$tile = 10496 * ($n -shr 5); [int]$o = $n % 32
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [long]$c = 0; if ($m[$g] -ne 0) { $c = [long]$m[$g] -shl ($e[$g] - $eo) }
                if ($c -ge 4194304) { throw 'A coefficient needs more than 22 bits.' }
                if ($pairs -eq 1 -and $c -ge 32768) { throw 'A coefficient does not fit int16.' }
                if ($c -gt $most[0]) { $most[0] = $c }
                [long]$low = $c; [long]$high = 0
                if ($pairs -eq 2) { $low = $c -band 2047; $high = $c -shr 11 }
                [int]$z = 0; for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $z += [JoinedPlain]::Code($rows, $rowBytes, $n, $k) }
                $seed += 128 * $c * $z
                for ([int]$half = 0; $half -lt 2; $half++) {
                    [int]$at = $tile + 256 * $g + 4 * $o + 2 * $half
                    $made[$at] = [byte]($low -band 255); $made[$at + 1] = [byte](($low -shr 8) -band 255)
                    $made[$at + 128] = [byte]($high -band 255); $made[$at + 129] = [byte](($high -shr 8) -band 255)
                }
            }
            [byte[]]$word = [BitConverter]::GetBytes([int]((($seed + 2147483648L) -band 4294967295L) - 2147483648L))
            [Array]::Copy($word, 0, $made, $tile + 10240 + 4 * $o, 4)
        }
        return $made
    }
    # raw: PTQ1_0 rows (28 bytes a 128 inputs). Adds N for these outputs into made (64 rows of 32 int32 a tile), checks each block's scale against the safetensors one,
    # and gives the double-precision float answer beside it.
    static [void] Expected([byte[]]$raw, [byte[]]$scales, [int]$outputs, [int]$groups, [byte[]]$acts, [float[]]$x, [double[]]$steps, [int[]]$least, [int[]]$made, [double[]]$error, [double[]]$floats) {
        [int]$width = 128 * $groups; [int[]]$pair = [int[]]::new(2); [int[]]$t = [int[]]::new($width)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            for ([int]$k = 0; $k -lt $width; $k++) {
                [int]$r = 28 * ($groups * $n + ($k -shr 7)); [int]$i = $k -band 127; [int]$lane = 0; [int]$digit = 0
                if ($i -lt 80) { $lane = $i % 16; $digit = $i -shr 4 }
                elseif ($i -lt 120) { $lane = 16 + (($i - 80) % 8); $digit = ($i - 80) -shr 3 }
                else { $lane = 24 + (($i - 120) % 2); $digit = ($i - 120) -shr 1 }
                [int]$power = 1; for ([int]$j = 0; $j -lt $digit; $j++) { $power *= 3 }
                $t[$k] = ((((([int]$raw[$r + $lane]) * $power) -band 255) * 3) -shr 8) - 1
            }
            for ([int]$g = 0; $g -lt $groups; $g++) { if ([BitConverter]::ToUInt16($raw, 28 * ($groups * $n + $g) + 26) -ne [BitConverter]::ToUInt16($scales, 2 * ($groups * $n + $g))) { throw 'The two files have different scales.' } }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [long]$sum = 0; [double]$float = 0.0
                for ([int]$g = 0; $g -lt $groups; $g++) {
                    [JoinedPlain]::Split([BitConverter]::ToUInt16($scales, 2 * ($groups * $n + $g)), $pair)
                    [long]$p = 0; [double]$f = 0.0
                    for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $p += $t[$k] * ([int]$acts[2048 * ($k -shr 5) + 32 * $row + ($k -band 31)] - 128); $f += $t[$k] * [double]$x[$row * $width + $k] }
                    if ($pair[0] -ne 0) { $sum += ([long]$pair[0] -shl ($pair[1] - $least[$n])) * $p; $float += $f * $pair[0] * [Math]::Pow(2.0, $pair[1] - 25) }
                }
                if ($sum -gt 2147483647L -or $sum -lt -2147483648L) { throw 'A fold does not fit in 32 bits.' }
                $made[2048 * ($n -shr 5) + 32 * $row + ($n % 32)] = [int]$sum
                [double]$got = $steps[$row] * [Math]::Pow(2.0, $least[$n] - 25) * $sum
                $floats[64 * $n + $row] = $float
                $error[0] += ($got - $float) * ($got - $float); $error[1] += $float * $float
                if ([Math]::Abs($got - $float) -gt $error[2]) { $error[2] = [Math]::Abs($got - $float) }
            }
        }
    }
}
# The PC's answer for the whole block in double precision, with the exact SiLU and nothing quantized: gate and up as above (64 rows an output, one after the other),
# SiLU(gate) up, times the signs, each row's 1,024 through a Walsh-Hadamard transform over 32, and down (weights s t, from the PTQ1_0 rows of its first 1,024 inputs).
class JoinedBlockPlain {
    static [double[]] Turned([double[]]$gate, [double[]]$up, [float[]]$signs) {
        [double[]]$made = [double[]]::new(64 * 1024); [double[]]$one = [double[]]::new(1024)
        for ([int]$r = 0; $r -lt 64; $r++) {
            for ([int]$i = 0; $i -lt 1024; $i++) { [double]$g = $gate[64 * $i + $r]; $one[$i] = ($g / (1.0 + [Math]::Exp(-$g))) * $up[64 * $i + $r] * $signs[$i] }
            for ([int]$half = 1; $half -lt 1024; $half += $half) {
                for ([int]$from = 0; $from -lt 1024; $from += 2 * $half) {
                    for ([int]$i = $from; $i -lt $from + $half; $i++) { [double]$a = $one[$i]; [double]$b = $one[$i + $half]; $one[$i] = $a + $b; $one[$i + $half] = $a - $b }
                }
            }
            for ([int]$i = 0; $i -lt 1024; $i++) { $made[1024 * $r + $i] = $one[$i] / 32.0 }
        }
        return $made
    }
    static [void] Down([byte[]]$raw, [int]$outputs, [double[]]$x, [double[]]$made) {
        [int[]]$t = [int[]]::new(1024); [int[]]$pair = [int[]]::new(2); [double[]]$s = [double[]]::new(8)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            for ([int]$k = 0; $k -lt 1024; $k++) {
                [int]$r = 28 * (8 * $n + ($k -shr 7)); [int]$i = $k -band 127; [int]$lane = 0; [int]$digit = 0
                if ($i -lt 80) { $lane = $i % 16; $digit = $i -shr 4 }
                elseif ($i -lt 120) { $lane = 16 + (($i - 80) % 8); $digit = ($i - 80) -shr 3 }
                else { $lane = 24 + (($i - 120) % 2); $digit = ($i - 120) -shr 1 }
                [int]$power = 1; for ([int]$j = 0; $j -lt $digit; $j++) { $power *= 3 }
                $t[$k] = ((((([int]$raw[$r + $lane]) * $power) -band 255) * 3) -shr 8) - 1
            }
            for ([int]$g = 0; $g -lt 8; $g++) { [JoinedPlain]::Split([BitConverter]::ToUInt16($raw, 28 * (8 * $n + $g) + 26), $pair); $s[$g] = $pair[0] * [Math]::Pow(2.0, $pair[1] - 25) }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [double]$sum = 0.0
                for ([int]$g = 0; $g -lt 8; $g++) {
                    [double]$f = 0.0
                    for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { $f += $t[$k] * $x[1024 * $row + $k] }
                    $sum += $s[$g] * $f
                }
                $made[5120 * $row + $n] = $sum
            }
        }
    }
    # got: the chip's N, a tile of 32 outputs after the other, 64 rows of 32; steps: each row's; least: Eo of each output.
    # error: squares of the differences, squares of the reference, the largest difference over its row's largest reference value
    static [void] Compare([int[]]$got, [float[]]$steps, [int[]]$least, [double[]]$want, [double[]]$error) {
        for ([int]$row = 0; $row -lt 64; $row++) {
            [double]$peak = 0.0; for ([int]$n = 0; $n -lt 5120; $n++) { if ([Math]::Abs($want[5120 * $row + $n]) -gt $peak) { $peak = [Math]::Abs($want[5120 * $row + $n]) } }
            for ([int]$n = 0; $n -lt 5120; $n++) {
                [double]$v = [double]$steps[$row] * [Math]::Pow(2.0, $least[$n] - 25) * $got[2048 * ($n -shr 5) + 32 * $row + ($n % 32)]
                [double]$off = $v - $want[5120 * $row + $n]
                $error[0] += $off * $off; $error[1] += $want[5120 * $row + $n] * $want[5120 * $row + $n]
                if ($peak -gt 0.0 -and [Math]::Abs($off) / $peak -gt $error[2]) { $error[2] = [Math]::Abs($off) / $peak }
            }
        }
    }
}
