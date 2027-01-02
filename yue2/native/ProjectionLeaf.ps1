# Q4_0 arithmetic for validated buffers. The caller checks shape and finite scales.
function Get-Yue2NativeBlockScale {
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
    if (($bits -band 32768) -ne 0) { $scale = [float]($scale * [float](-1)) }
    return $scale
}

function Set-Yue2Q4ProjectionLeaf {
    [OutputType([int])]
    param([byte[]]$weights, [float[]]$inputVector, [float[]]$output, [int]$rows, [int]$width)
    [int]$at = 0
    for ([int]$row = 0; $row -lt $rows; $row++) {
        [double]$sum = 0
        for ([int]$col = 0; $col -lt $width; $col += 32) {
            [int]$bits = [int]$weights[$at] -bor ([int]$weights[$at + 1] -shl 8)
            [float]$scale = Get-Yue2NativeBlockScale $bits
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
    return 0
}
