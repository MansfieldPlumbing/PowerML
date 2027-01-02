#requires -Version 7.7

# The normalized Walsh-Hadamard transform is symmetric and self-inverse.
function Set-Yue2Hadamard128 {
    param([float[]]$Values)
    if ($Values.Length -eq 0 -or $Values.Length % 128 -ne 0) { throw 'Expected complete groups of 128' }
    [float]$normalization = [float](1 / [Math]::Sqrt(128))
    for ([int]$base=0; $base -lt $Values.Length; $base+=128) {
        for ([int]$span=2; $span -le 128; $span*=2) {
            [int]$half = $span / 2
            for ([int]$start=$base; $start -lt $base+128; $start+=$span) {
                for ([int]$j=0; $j -lt $half; $j++) {
                    [int]$left = $start+$j
                    [int]$right = $left+$half
                    [float]$a = $Values[$left]
                    [float]$b = $Values[$right]
                    $Values[$left] = [float]($a+$b)
                    $Values[$right] = [float]($a-$b)
                }
            }
        }
        for ([int]$j=0; $j -lt 128; $j++) { $Values[$base+$j] = [float]($Values[$base+$j]*$normalization) }
    }
}

function Test-Yue2HadamardProjection {
    param([float[]]$Weights, [float[]]$RotatedWeights)
    if ($Weights.Length -ne 2048*2048 -or $RotatedWeights.Length -ne $Weights.Length) { throw 'Expected full 2048 square projection' }
    # Fixed before running. These bounds cover F32 butterfly and normalization rounding.
    [double]$maxTolerance = 2e-5
    [double]$relativeTolerance = 2e-6
    $rows = @(0,1,2,3,1023,1024,2046,2047)
    $checks = foreach ($kind in @('Pattern','Constant','Impulse')) {
        $x = [float[]]::new(2048)
        for ($i=0; $i -lt $x.Length; $i++) {
            $x[$i] = switch ($kind) {
                Pattern { [float](($i % 17 - 8) / 8.0) }
                Constant { [float]1 }
                Impulse { [float]($i -eq 17) }
            }
        }
        $hx = [float[]]$x.Clone()
        Set-Yue2Hadamard128 $hx
        [double]$errorEnergy=0; [double]$energy=0; [double]$maxError=0
        foreach ($row in $rows) {
            [double]$original=0; [double]$rotated=0
            for ($i=0; $i -lt 2048; $i++) {
                $original += [double]$Weights[$row*2048+$i] * [double]$x[$i]
                $rotated += [double]$RotatedWeights[$row*2048+$i] * [double]$hx[$i]
            }
            $difference = $rotated-$original
            $maxError = [Math]::Max($maxError, [Math]::Abs($difference))
            $errorEnergy += $difference*$difference
            $energy += $original*$original
        }
        if ($energy -eq 0) { throw 'Zero algebra control' }
        $relative = [Math]::Sqrt($errorEnergy/$energy)
        if ($maxError -gt $maxTolerance -or $relative -gt $relativeTolerance) { throw "Hadamard algebra failed for $kind, max=$maxError relative=$relative" }
        [pscustomobject]@{ Input=$kind; Rows=$rows; MaxAbsError=$maxError; RelativeL2=$relative }
    }
    return ,$checks
}
