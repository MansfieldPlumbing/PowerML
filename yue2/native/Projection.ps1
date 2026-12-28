#requires -Version 7.4
# Q4_0 is 32 values per block: one little-endian binary16 scale and 16 packed bytes.
# The low and high nibbles represent the first and second halves of the block.
function Get-Yue2BlockScale {
    [OutputType([float])]
    param([int]$bits)
    [int]$exponent = ($bits -shr 10) -band 31
    [int]$mantissa = $bits -band 1023
    [float]$scale = 0
    if ($exponent -eq 0) {
        $scale = [float]($mantissa * 0.000000059604644775390625)
    } else {
        $scale = [float](1.0 + $mantissa / 1024.0)
        while ($exponent -gt 15) { $scale = [float]($scale * 2); $exponent-- }
        while ($exponent -lt 15) { $scale = [float]($scale * 0.5); $exponent++ }
    }
    if (($bits -band 32768) -ne 0) { $scale = [float](-$scale) }
    return $scale
}

function Invoke-Yue2Q4Projection {
    [OutputType([float[]])]
    param([byte[]]$weights, [float[]]$inputVector, [int]$rows)
    [int]$width = $inputVector.Length
    if ($width -le 0 -or ($width % 32) -ne 0 -or $rows -le 0) { throw 'Invalid Q4_0 projection shape' }
    [long]$expected = [long]$rows * ($width / 32) * 18
    if ($weights.Length -ne $expected) { throw 'Q4_0 projection byte count does not match shape' }
    $output = [float[]]::new($rows)
    [int]$at = 0
    for ([int]$row = 0; $row -lt $rows; $row++) {
        [double]$sum = 0
        for ([int]$col = 0; $col -lt $width; $col += 32) {
            [int]$bits = [int]$weights[$at] -bor ([int]$weights[$at + 1] -shl 8)
            if (($bits -band 31744) -eq 31744) { throw 'Nonfinite Q4_0 scale' }
            [float]$scale = Get-Yue2BlockScale $bits
            $at += 2
            [double]$block = 0
            for ([int]$j = 0; $j -lt 16; $j++) {
                [int]$packed = $weights[$at + $j]
                $block += (($packed -band 15) - 8) * [double]$inputVector[$col + $j]
                $block += (($packed -shr 4) - 8) * [double]$inputVector[$col + $j + 16]
            }
            $sum += $block * $scale
            $at += 16
        }
        $output[$row] = [float]$sum
    }
    return ,$output
}
