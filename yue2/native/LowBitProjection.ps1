#requires -Version 7.4

# Logical row-major packed codes. These are not HMX tile-interleaved buffers.
function ConvertFrom-Yue2Q4Rows {
    [OutputType([float[]])]
    param([byte[]]$Weights, [int]$Width, [int]$Rows)
    if ($Width -le 0 -or $Width % 32 -ne 0 -or $Rows -le 0 -or $Weights.Length -ne ($Width / 32 * 18 * $Rows)) { throw 'Invalid Q4_0 shape' }
    $values = [float[]]::new($Width * $Rows)
    for ($block = 0; $block -lt $Width * $Rows / 32; $block++) {
        $offset = 18 * $block
        $bits = [BitConverter]::ToInt16($Weights, $offset)
        $scale = [double][BitConverter]::Int16BitsToHalf($bits)
        if (![double]::IsFinite($scale)) { throw 'Nonfinite Q4_0 scale' }
        for ($j = 0; $j -lt 16; $j++) {
            $packed = [int]$Weights[$offset + 2 + $j]
            $values[32 * $block + $j] = [float](($packed -band 15) - 8) * $scale
            $values[32 * $block + $j + 16] = [float](($packed -shr 4) - 8) * $scale
        }
    }
    return ,$values
}

function ConvertTo-Yue2LowBitRows {
    param([float[]]$Values, [int]$Width, [int]$Group = 128,
        [ValidateSet('Binary','Ternary','Uniform4')][string]$Mode,
        [ValidateSet('FP16','FP32')][string]$ScaleType = 'FP16', [switch]$TernaryTiesToSign)
    if ($Width -le 0 -or $Group -le 0 -or $Width % $Group -ne 0 -or $Values.Length -eq 0 -or $Values.Length % $Width -ne 0) { throw 'Invalid quantization shape' }
    $bits = $Mode -eq 'Binary' ? 1 : 2
    $perByte = 8 / $bits
    $codes = [byte[]]::new([int][Math]::Ceiling($Values.Length / $perByte))
    $scales = $ScaleType -eq 'FP16' ? [Half[]]::new($Values.Length / $Group) : [float[]]::new($Values.Length / $Group)
    for ($g = 0; $g -lt $scales.Length; $g++) {
        [double]$maximum = 0
        for ($j = 0; $j -lt $Group; $j++) {
            $v = [double]$Values[$g * $Group + $j]
            if (![double]::IsFinite($v)) { throw 'Nonfinite weight' }
            $maximum = [Math]::Max($maximum, [Math]::Abs($v))
        }
        $ideal = [float]($Mode -eq 'Uniform4' ? ($maximum / 3) : $maximum)
        $scales[$g] = $ScaleType -eq 'FP16' ? [Half]$ideal : $ideal
        [double]$scale = [float]$scales[$g]
        if (![double]::IsFinite($scale) -or ($maximum -gt 0 -and $scale -eq 0)) { throw 'Scale outside representable range' }
        for ($j = 0; $j -lt $Group; $j++) {
            $index = $g * $Group + $j
            $v = [double]$Values[$index]
            # Binary ties at zero choose +1. Ternary ties choose zero.
            # Uniform4 ties choose the inner magnitude, and zero chooses +1.
            if ($Mode -eq 'Binary') { $code = $v -lt 0 ? 1 : 0 }
            elseif ($Mode -eq 'Ternary') {
                $magnitude = [Math]::Abs($v)
                $zero = $TernaryTiesToSign ? ($magnitude -lt ($scale / 2)) : ($magnitude -le ($scale / 2))
                $code = $zero ? 0 : ($v -lt 0 ? 3 : 1)
            } else {
                $outer = [Math]::Abs($v) -gt (2 * $scale)
                # HMX signed codes -2,-1,0,1 map to levels -3,-1,+1,+3.
                $code = $v -lt 0 ? ($outer ? 2 : 3) : ($outer ? 1 : 0)
            }
            $byteIndex = [int][Math]::Floor($index / $perByte)
            $shift = ($index % $perByte) * $bits
            $codes[$byteIndex] = $codes[$byteIndex] -bor ($code -shl $shift)
        }
    }
    return @{ Codes=$codes; Scales=$scales; Width=$Width; Group=$Group; Bits=$bits; Mode=$Mode; Count=$Values.Length; ScaleType=$ScaleType }
}

function Invoke-Yue2LowBitRows {
    [OutputType([float[]])]
    param([hashtable]$Packed, [float[]]$InputVector)
    if ($InputVector.Length -ne $Packed.Width) { throw 'Invalid activation width' }
    foreach ($v in $InputVector) { if (![float]::IsFinite($v)) { throw 'Nonfinite activation' } }
    $rows = [int]($Packed.Count / $Packed.Width)
    $out = [float[]]::new($rows)
    $perByte = 8 / $Packed.Bits
    $mask = (1 -shl $Packed.Bits) - 1
    for ($row = 0; $row -lt $rows; $row++) {
        [double]$sum = 0
        for ($col = 0; $col -lt $Packed.Width; $col++) {
            $index = $row * $Packed.Width + $col
            $byteIndex = [int][Math]::Floor($index / $perByte)
            $code = ([int]$Packed.Codes[$byteIndex] -shr (($index % $perByte) * $Packed.Bits)) -band $mask
            if ($Packed.Mode -eq 'Binary') { $level = $code -eq 0 ? 1 : -1 }
            elseif ($Packed.Mode -eq 'Ternary') {
                if ($code -eq 2) { throw 'Unused ternary code' }
                $level = $code -eq 3 ? -1 : $code
            } else { $level = @(1,3,-3,-1)[$code] }
            $groupIndex = [int][Math]::Floor($index / $Packed.Group)
            $sum += [double]$level * [double]([float]$Packed.Scales[$groupIndex]) * [double]$InputVector[$col]
        }
        $out[$row] = [float]$sum
    }
    return ,$out
}

# Expand logical codes for the CPU ggml differential test. This is not HMX packing.
function Expand-Yue2LowBitRows {
    [OutputType([float[]])]
    param([hashtable]$Packed)
    $values = [float[]]::new($Packed.Count)
    $perByte = 8 / $Packed.Bits
    $mask = (1 -shl $Packed.Bits) - 1
    for ($i = 0; $i -lt $values.Length; $i++) {
        $byteIndex = [int][Math]::Floor($i / $perByte)
        $code = ([int]$Packed.Codes[$byteIndex] -shr (($i % $perByte) * $Packed.Bits)) -band $mask
        if ($Packed.Mode -eq 'Binary') { $level = $code -eq 0 ? 1 : -1 }
        elseif ($Packed.Mode -eq 'Ternary') {
            if ($code -eq 2) { throw 'Unused ternary code' }
            $level = $code -eq 3 ? -1 : $code
        } else { $level = @(1,3,-3,-1)[$code] }
        $groupIndex = [int][Math]::Floor($i / $Packed.Group)
        $values[$i] = [float]($level * [float]$Packed.Scales[$groupIndex])
    }
    return ,$values
}
