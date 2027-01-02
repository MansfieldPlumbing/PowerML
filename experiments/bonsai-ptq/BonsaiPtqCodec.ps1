#requires -Version 7.7
# Offline PTQ1_0 to affine 2-bit conversion. The source block represents
# 128 values using 26 base-three bytes and a little-endian FP16 scale.
class BonsaiPtqCodec {
    static [void] Decode([byte[]]$Raw, [byte[]]$Weights, [byte[]]$Scales, [byte[]]$Biases) {
        if ($Raw.Length % 28 -ne 0) { throw 'The source ends inside a PTQ1_0 block.' }
        [int]$blocks = $Raw.Length / 28
        if ($Weights.Length -ne 32 * $blocks -or $Scales.Length -ne 2 * $blocks -or $Biases.Length -ne 2 * $blocks) {
            throw 'The destination arrays do not match the source blocks.'
        }
        for ([int]$b = 0; $b -lt $blocks; $b++) {
            [int]$r = 28 * $b
            [int]$w = 32 * $b
            [int]$s = 2 * $b
            if (($Raw[$r + 27] -band 124) -eq 124) { throw 'A PTQ1_0 scale is not finite.' }
            $Scales[$s] = $Raw[$r + 26]
            $Scales[$s + 1] = $Raw[$r + 27]
            $Biases[$s] = $Raw[$r + 26]
            $Biases[$s + 1] = [byte]($Raw[$r + 27] -bxor 128)
            [int]$index = 0
            for ([int]$stage = 0; $stage -lt 3; $stage++) {
                [int]$first = 0
                [int]$width = 16
                [int]$digits = 5
                if ($stage -eq 1) { $first = 16; $width = 8 }
                if ($stage -eq 2) { $first = 24; $width = 2; $digits = 4 }
                [int]$power = 1
                for ([int]$digit = 0; $digit -lt $digits; $digit++) {
                    for ([int]$k = 0; $k -lt $width; $k++) {
                        [int]$code = ((([int]$Raw[$r + $first + $k] * $power) -band 255) * 3) -shr 8
                        [int]$at = $w + ($index -shr 2)
                        [int]$shift = 2 * ($index -band 3)
                        if ($shift -eq 0) { $Weights[$at] = 0 }
                        $Weights[$at] = [byte]([int]$Weights[$at] -bor ($code -shl $shift))
                        $index++
                    }
                    $power *= 3
                }
            }
        }
    }

    # Check every packed coefficient using its logical index, independently
    # locating the source stage, lane and digit for that index.
    static [long] Verify([byte[]]$Raw, [byte[]]$Weights, [byte[]]$Scales, [byte[]]$Biases) {
        if ($Raw.Length % 28 -ne 0) { throw 'The source ends inside a PTQ1_0 block.' }
        [int]$blocks = $Raw.Length / 28
        if ($Weights.Length -ne 32 * $blocks -or $Scales.Length -ne 2 * $blocks -or $Biases.Length -ne 2 * $blocks) {
            throw 'The destination arrays do not match the source blocks.'
        }
        [long]$checked = 0
        for ([int]$b = 0; $b -lt $blocks; $b++) {
            [int]$r = 28 * $b
            [int]$s = 2 * $b
            if ($Scales[$s] -ne $Raw[$r + 26] -or $Scales[$s + 1] -ne $Raw[$r + 27] -or
                $Biases[$s] -ne $Raw[$r + 26] -or $Biases[$s + 1] -ne ($Raw[$r + 27] -bxor 128)) {
                throw 'A scale or bias differs from the source.'
            }
            for ([int]$i = 0; $i -lt 128; $i++) {
                [int]$lane = 0
                [int]$digit = 0
                if ($i -lt 80) { $lane = $i % 16; $digit = $i -shr 4 }
                elseif ($i -lt 120) { $lane = 16 + (($i - 80) % 8); $digit = ($i - 80) -shr 3 }
                else { $lane = 24 + (($i - 120) % 2); $digit = ($i - 120) -shr 1 }
                [int]$power = 1
                for ([int]$j = 0; $j -lt $digit; $j++) { $power *= 3 }
                [int]$expected = ((([int]$Raw[$r + $lane] * $power) -band 255) * 3) -shr 8
                [int]$actual = ([int]$Weights[32 * $b + ($i -shr 2)] -shr (2 * ($i -band 3))) -band 3
                if ($actual -ne $expected) { throw 'A packed coefficient differs from the source.' }
                $checked++
            }
        }
        return $checked
    }
}
