#requires -Version 7.7
# How the published 16-bit weights of one Mage-Flow layer become the bytes that the phone reads. Compiled by PSC (New-MageLayer.ps1), and exact: the same input gives the same bytes on every PC.
class MageWeights {
    # The published numbers are bfloat16, the upper half of a 32-bit float, so there are only 65,536 of them.
    static [double[]] Numbers() {
        $all = [double[]]::new(65536)
        for ($n = 0; $n -lt 65536; $n++) { $all[$n] = [double][BitConverter]::Int32BitsToSingle($n -shl 16) }
        return $all
    }
    static [int] Bits([byte[]] $source, [int] $at) { return [int]$source[$at] -bor ([int]$source[$at + 1] -shl 8) }
    static [void] Put([byte[]] $to, [int] $at, [int] $value) {
        $to[$at] = [byte]($value -band 255); $to[$at + 1] = [byte](($value -shr 8) -band 255); $to[$at + 2] = [byte](($value -shr 16) -band 255); $to[$at + 3] = [byte](($value -shr 24) -band 255)
    }

    # One matrix, outputs by inputs, as groups of 64 outputs. A group is a panel of signed bytes, then a table of 3,072 bytes for the matrix unit; groups start at multiples of 2,048.
    # For each output: m = w (sx / sy), big = the largest |m|, byte = m / big * 127 rounded half to even. What a byte stands for goes into the table (a power of two) and into the ratio (Q15).
    # sx and sy are what one step of the inputs and of the outputs is worth. pairs: a head's 128 outputs come as the first halves of its 64 pairs, then the second halves.
    # Returns where the next matrix may start.
    static [int] Matrix([double[]] $numbers, [byte[]] $source, [int] $weights, [int] $biases, [int] $inputs, [int] $outputs, [bool] $pairs, [double] $sx, [double] $sy, [byte[]] $to, [int] $at, [int[]] $ratios, [int] $ratioAt) {
        $scale = $sx / $sy; $groups = $outputs -shr 6; $size = $inputs * 64; $m = [double[]]::new($inputs)
        for ($g = 0; $g -lt $groups; $g++) {
            for ($j = 0; $j -lt 64; $j++) {
                $o = 64 * $g + $j
                if ($pairs) { $o = 128 * ($g -shr 1) + 2 * $j + ($g -band 1) }
                $row = $weights + 2 * $inputs * $o; $big = [double]1e-12
                for ($i = 0; $i -lt $inputs; $i++) {
                    $v = $numbers[[int]$source[$row + 2 * $i] -bor ([int]$source[$row + 2 * $i + 1] -shl 8)] * $scale; $m[$i] = $v
                    if ($v -lt 0) { $v = -$v }
                    if ($v -gt $big) { $big = $v }
                }
                $sum = 0; $place = $at + 1024 * ($j -shr 5) + 4 * ($j -band 31)
                for ($i = 0; $i -lt $inputs; $i++) {
                    $q = [int][Math]::Round($m[$i] / $big * 127.0); $sum += $q
                    $to[$place + 2048 * ($i -shr 5) + 128 * (($i -shr 2) -band 7) + ($i -band 3)] = [byte]($q -band 255)
                }
                $unit = $big / 127.0 * 256.0; $shift = [int][Math]::Floor(-[Math]::Log2($unit))
                if ($shift -lt -6) { $shift = -6 }
                if ($shift -gt 7) { $shift = 7 }
                $ratio = $unit * [Math]::Pow(2.0, [double]$shift); $part = [int][Math]::Round($ratio * 32768.0)
                if ($part -gt 32767) { $part = 32767 }
                $ratios[$ratioAt + 64 * $g + $j] = $part
                $power = [Math]::Pow(2.0, [double]$shift); $bias = $numbers[[MageWeights]::Bits($source, $biases + 2 * $o)] / $sy / $ratio; $s = [double]$sum
                $first = [int][Math]::Round(-128.0 * $s + $s / 2.0 + $power * 32768.0 + $power / 2.0 - 0.25 + $bias * $power)
                $second = [int][Math]::Round(-128.0 * $s + $power * 128.0); $third = [int][Math]::Round($power * 128.0)
                $table = $at + $size + 1536 * ($j -shr 5) + 4 * ($j -band 31)
                for ($n = 0; $n -lt 6; $n++) {
                    $e = 16; $value = $first
                    if (($n -band 1) -eq 1) { $e = 24 }
                    if ($n -ge 2) { $e = $e - 8; $value = $second }
                    if ($n -ge 4) { $value = $third }
                    [MageWeights]::Put($to, $table + 256 * $n, ($e - $shift) * 1024); [MageWeights]::Put($to, $table + 256 * $n + 128, $value)
                }
            }
            $at = ($at + $size + 3072 + 2047) -band -2048
        }
        return $at
    }

    # The 128 gains of a norm over a head's queries or keys, as whole numbers with one shift: the shift goes to 16 in the record, gains and half a unit to 256 and on.
    static [void] Norm([double[]] $numbers, [byte[]] $source, [int] $gains, [double] $sy, [byte[]] $to, [int] $at) {
        $g = [double[]]::new(128); $big = [double]0
        for ($n = 0; $n -lt 128; $n++) {
            $from = 2 * $n
            if ($n -ge 64) { $from = 2 * ($n - 64) + 1 }
            $g[$n] = $numbers[[MageWeights]::Bits($source, $gains + 2 * $from)] / 1024.0 / $sy
            if ([Math]::Abs($g[$n]) -gt $big) { $big = [Math]::Abs($g[$n]) }
        }
        $shift = 14 - [int][Math]::Floor([Math]::Log2($big * 1.0001))
        if ($shift -gt 30) { $shift = 30 }
        [MageWeights]::Put($to, $at + 16, $shift); $power = [Math]::Pow(2.0, [double]$shift)
        for ($n = 0; $n -lt 128; $n++) {
            $v = [int][Math]::Round($g[$n] * $power)
            if ($v -gt 32767) { $v = 32767 }
            if ($v -lt -32768) { $v = -32768 }
            $place = $at + 256 + 256 * ($n -shr 5) + 4 * ($n -band 31); $low = $v -band 65535
            [MageWeights]::Put($to, $place, $low -bor ($low -shl 16)); [MageWeights]::Put($to, $place + 128, 1 -shl ($shift - 1))
        }
    }

    # Where row r, channel c of a tensor of 16-bit numbers lies: tiles of 32 rows, blocks of 32 channels, the rows of a pair side by side.
    static [int] Place([int] $r, [int] $c, [int] $blocks) { return 2048 * (($r -shr 5) * $blocks + ($c -shr 5)) + 128 * (($r -band 31) -shr 1) + 4 * ($c -band 31) + 2 * ($r -band 1) }
    # The input rows: made-up numbers with the mean and the spread that each channel had when the real model painted. Four draws of a plain generator a number.
    static [void] Rows([int] $rows, [long] $seed, [byte[]] $about, [int] $means, [byte[]] $to, [int] $at) {
        $spreads = $means + 6144; $state = $seed
        for ($r = 0; $r -lt $rows; $r++) {
            for ($c = 0; $c -lt 3072; $c++) {
                $sum = [long]-65534
                for ($n = 0; $n -lt 4; $n++) { $state = ($state * [long]1103515245 + [long]12345) -band [long]2147483647; $sum += $state -shr 16 }
                $mean = [long][BitConverter]::ToInt16($about, $means + 2 * $c); $spread = [long][BitConverter]::ToInt16($about, $spreads + 2 * $c)
                $v = [int]($mean + (($sum * $spread * [long]887) -shr 24)) + 32768; $place = $at + [MageWeights]::Place($r, $c, 96)
                $to[$place] = [byte]($v -band 255); $to[$place + 1] = [byte](($v -shr 8) -band 255)
            }
        }
    }
    # Cosine and sine of each picture patch's position, Q15: 8 angles that are 0 for a lone picture, 28 by row, 28 by column.
    static [void] Positions([byte[]] $to, [int] $at) {
        for ($r = 0; $r -lt 1024; $r++) {
            for ($c = 0; $c -lt 64; $c++) {
                $angle = [double]0
                if ($c -ge 36) { $angle = [double](($r -band 31) - 16) / [Math]::Pow(10000.0, [double](2 * ($c - 36)) / 56.0) }
                elseif ($c -ge 8) { $angle = [double](($r -shr 5) - 16) / [Math]::Pow(10000.0, [double](2 * ($c - 8)) / 56.0) }
                $x = [int][Math]::Round([Math]::Cos($angle) * 32767.0); $y = [int][Math]::Round([Math]::Sin($angle) * 32767.0)
                $place = $at + [MageWeights]::Place($r, $c, 4); $to[$place] = [byte]($x -band 255); $to[$place + 1] = [byte](($x -shr 8) -band 255)
                $place = $at + [MageWeights]::Place($r, $c + 64, 4); $to[$place] = [byte]($y -band 255); $to[$place + 1] = [byte](($y -shr 8) -band 255)
            }
        }
    }
}
