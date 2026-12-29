#requires -Version 7.4
# The PC's side of the Bonsai phone test, compiled by PSC: it makes the made-up matrices and numbers, and works out by plain arithmetic what the phone must answer.
# Wanted knows only what the bytes mean: it adds up weight x number for each group of 128 inputs, takes the group's scale, and adds those. It has none of the matrix unit's rows, bytes or tiles.
# Walked does the same for matrices of random bytes, where a group's sum may pass 16 bits; there it has to cut the sums where the chip does.
class BonsaiPlain {
    # Where the 2-bit code of input i (0 to 31) for output o lies in a block of 256 bytes, counted in codes
    static [int] Place([int]$o, [int]$i) { return 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2) }

    # A matrix of weights -1, 0 and 1, a third each, and scales from 1,024 to 16,383, in panels of 32 outputs, from a seed. Tiles is inputs / 32.
    static [byte[]] Matrix([int]$seed, [int]$tiles, [int]$panels, [int]$panelBytes) {
        [byte[]] $m = [byte[]]::new($panels * $panelBytes)
        [Random] $random = [Random]::new($seed)
        $random.NextBytes($m)
        [byte[]] $four = [byte[]]::new(256)
        for ([int] $n = 0; $n -lt 256; $n++) {
            [int] $left = $n % 81
            [int] $made = 0
            for ([int] $k = 0; $k -lt 4; $k++) { [int] $trit = $left % 3; if ($trit -eq 2) { $trit = 3 }; $made = $made -bor ($trit -shl (2 * $k)); $left = [int](($left - $left % 3) / 3) }
            $four[$n] = [byte]$made
        }
        [int] $weights = 256 * $tiles
        [int] $groups = $tiles -shr 2
        [long[]] $off = [long[]]::new(32)
        for ([int] $p = 0; $p -lt $panels; $p++) {
            [int] $at = $p * $panelBytes
            for ([int] $n = 0; $n -lt $weights; $n++) { $m[$at + $n] = $four[$m[$at + $n]] }
            for ([int] $n = 0; $n -lt 32 * $groups; $n++) {
                [int] $s = 1024 + (([int]$m[$at + $weights + 2 * $n] + 256 * [int]$m[$at + $weights + 2 * $n + 1]) % 15360)
                $m[$at + $weights + 2 * $n] = [byte]($s -band 255)
                $m[$at + $weights + 2 * $n + 1] = [byte]($s -shr 8)
            }
            [sbyte[]] $w = [BonsaiPlain]::Codes($m, $at, $tiles)
            for ([int] $o = 0; $o -lt 32; $o++) {
                [long] $sum = 0
                for ([int] $g = 0; $g -lt $groups; $g++) {
                    [int] $all = 0
                    for ([int] $i = 0; $i -lt 128; $i++) { $all += [int]$w[$o * 32 * $tiles + 128 * $g + $i] }
                    $sum += [long]$all * [long][BonsaiPlain]::Scale($m, $at + $weights, $g, $o)
                }
                [int] $to = $at + $weights + 64 * $groups + 4 * $o
                [long] $value = (128 * $sum) -band 4294967295L
                for ([int] $b = 0; $b -lt 4; $b++) { $m[$to + $b] = [byte](($value -shr (8 * $b)) -band 255) }
            }
            for ([int] $n = $weights + 64 * $groups + 128; $n -lt $panelBytes; $n++) { $m[$at + $n] = [byte]0 }
        }
        return $m
    }
    static [int] Scale([byte[]]$m, [int]$from, [int]$g, [int]$o) { [int] $at = $from + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); return [int][BitConverter]::ToInt16($m, $at) }
    # A panel's weights as numbers, output after output
    static [sbyte[]] Codes([byte[]]$m, [int]$at, [int]$tiles) {
        [int] $inputs = 32 * $tiles
        [sbyte[]] $w = [sbyte[]]::new(32 * $inputs)
        for ([int] $i = 0; $i -lt 32; $i++) {
            for ([int] $o = 0; $o -lt 32; $o++) {
                [int] $place = [BonsaiPlain]::Place($o, $i)
                [int] $byte = $place -shr 2
                [int] $down = 2 * ($place -band 3)
                for ([int] $t = 0; $t -lt $tiles; $t++) {
                    [int] $code = ([int]$m[$at + 256 * $t + $byte] -shr $down) -band 3
                    if ($code -gt 1) { $code = $code - 4 }
                    $w[$o * $inputs + 32 * $t + $i] = [sbyte]$code
                }
            }
        }
        return $w
    }
    # Numbers of 16 bits from a seed, all values as likely, with the largest and the smallest among them
    static [short[]] Numbers([int]$seed, [int]$count) {
        [byte[]] $b = [byte[]]::new(2 * $count)
        [Random] $random = [Random]::new($seed)
        $random.NextBytes($b)
        [short[]] $x = [short[]]::new($count)
        for ([int] $n = 0; $n -lt $count; $n++) { $x[$n] = [BitConverter]::ToInt16($b, 2 * $n) }
        for ([int] $n = 0; $n -lt $count; $n += 1000) { if ((($n / 1000) % 2) -eq 0) { $x[$n] = [short]32767 } else { $x[$n] = [short]-32768 } }
        return $x
    }
    # What the phone must answer: for each word, all outputs. (sum over groups of scale x sum of weight x number) / 256, rounded down
    static [int[]] Wanted([byte[]]$m, [int]$tiles, [int]$panels, [int]$panelBytes, [short[]]$x, [int]$step, [int]$words) {
        [int] $inputs = 32 * $tiles
        [int] $groups = $tiles -shr 2
        [int[]] $y = [int[]]::new($words * 32 * $panels)
        for ([int] $p = 0; $p -lt $panels; $p++) {
            [sbyte[]] $w = [BonsaiPlain]::Codes($m, $p * $panelBytes, $tiles)
            for ([int] $n = 0; $n -lt $words; $n++) {
                for ([int] $o = 0; $o -lt 32; $o++) {
                    [long] $sum = 0
                    for ([int] $g = 0; $g -lt $groups; $g++) {
                        [int] $part = 0
                        [int] $a = $o * $inputs + 128 * $g
                        [int] $b = $n * $step + 128 * $g
                        for ([int] $i = 0; $i -lt 128; $i++) { $part += [int]$w[$a + $i] * [int]$x[$b + $i] }
                        $sum += [long]$part * [long][BonsaiPlain]::Scale($m, $p * $panelBytes + 256 * $tiles, $g, $o)
                    }
                    $y[$n * 32 * $panels + 32 * $p + $o] = [int]($sum -shr 8)
                }
            }
        }
        return $y
    }
    static [int] Cut([long]$v) { $v = $v -band 4294967295L; if ($v -ge 2147483648L) { $v = $v - 4294967296L }; return [int]$v }
    # One word through a matrix of random bytes, nothing taken off, then down by $down places and cut to 16 bits: the next matrix's numbers
    static [short[]] Walked([byte[]]$m, [int]$from, [int]$tiles, [int]$panels, [int]$panelBytes, [short[]]$x, [int]$down) {
        [int] $inputs = 32 * $tiles
        [int] $groups = $tiles -shr 2
        [short[]] $y = [short[]]::new(32 * $panels)
        for ([int] $p = 0; $p -lt $panels; $p++) {
            [int] $at = $from + $p * $panelBytes
            [sbyte[]] $w = [BonsaiPlain]::Codes($m, $at, $tiles)
            for ([int] $o = 0; $o -lt 32; $o++) {
                [long] $lows = 0
                [long] $highs = 0
                for ([int] $g = 0; $g -lt $groups; $g++) {
                    [int] $low = 0
                    [int] $high = 0
                    [int] $a = $o * $inputs + 128 * $g
                    [int] $b = 128 * $g
                    for ([int] $i = 0; $i -lt 128; $i++) { [int] $v = [int]$x[$b + $i] + 32768; [int] $k = [int]$w[$a + $i]; $low += $k * ($v -band 255); $high += $k * ($v -shr 8) }
                    [long] $s = [long][BonsaiPlain]::Scale($m, $at + 256 * $tiles, $g, $o)
                    $low = $low -band 65535; if ($low -gt 32767) { $low = $low - 65536 }
                    $high = $high -band 65535; if ($high -gt 32767) { $high = $high - 65536 }
                    $lows += $s * [long]$low
                    $highs += $s * [long]$high
                }
                [long] $t = [long][BonsaiPlain]::Cut([long]([BonsaiPlain]::Cut($lows) -shr 8) + $highs)
                $t = $t -shr $down
                if ($t -gt 32767) { $t = 32767 }
                if ($t -lt -32768) { $t = -32768 }
                $y[32 * $p + $o] = [short]$t
            }
        }
        return $y
    }
    # The chip's made-up numbers for main memory: blocks of 1 MB, each from its own number
    static [byte[]] Blocks([long]$first, [int]$count) {
        [uint32[]] $all = [uint32[]]::new(262144 * $count)
        [long] $mask = 4294967295L
        for ([int] $b = 0; $b -lt $count; $b++) {
            [long] $start = ((($first + $b) -band $mask) * 1664525L + 12345L) -band $mask
            for ([int] $lane = 0; $lane -lt 32; $lane++) {
                [long] $s = $start -bor 1L
                for ([int] $n = 0; $n -lt 8192; $n++) {
                    $s = $s -bxor (($s -shl 13) -band $mask)
                    $s = $s -bxor ($s -shr 17)
                    $s = $s -bxor (($s -shl 5) -band $mask)
                    $all[262144 * $b + 32 * $n + $lane] = [uint32]$s
                }
                $start = ($start + 2654435761L) -band $mask
            }
        }
        [byte[]] $bytes = [byte[]]::new(4 * $all.Length)
        [Buffer]::BlockCopy($all, 0, $bytes, 0, $bytes.Length)
        return $bytes
    }
}
