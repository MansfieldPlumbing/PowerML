#requires -Version 7.4
param([string]$Gguf, [int]$FirstRow = 0, [ValidateRange(1,2048)][int]$Rows = 4,
    [ValidateSet(32,128)][int]$Group = 32, [ValidateSet('FP16','FP32')][string]$ScaleType = 'FP16')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/WriterProjection.ps1"
. "$PSScriptRoot/LowBitProjection.ps1"

# Check thresholds, ties, signed codes and zero scales independently of a model.
$sample = [float[]]@(-3,-2,-1,0,1,2,3,0)
$ones = [float[]]::new(8)
[Array]::Fill($ones, [float]1)
foreach ($case in @(
    @{ Mode='Binary'; Expected=6; Codes=@(1,1,1,0,0,0,0,0) }
    @{ Mode='Ternary'; Expected=0; Codes=@(3,3,0,0,0,1,1,0) }
    @{ Mode='Uniform4'; Expected=2; Codes=@(2,3,3,0,0,0,1,0) }
)) {
    $packed = ConvertTo-Yue2LowBitRows $sample 8 8 $case.Mode
    $value = (Invoke-Yue2LowBitRows $packed $ones)[0]
    if ([Math]::Abs($value - $case.Expected) -gt 1e-6) { throw "$($case.Mode) sum $value differs" }
    $expanded = Expand-Yue2LowBitRows $packed
    [double]$expandedSum = 0
    foreach ($v in $expanded) { $expandedSum += [double]$v }
    if ([Math]::Abs($expandedSum - $value) -gt 1e-6) { throw 'Expanded weights differ from packed projection' }
    for ($i=0; $i -lt 8; $i++) {
        $perByte = 8 / $packed.Bits
        $actual = ($packed.Codes[[int][Math]::Floor($i / $perByte)] -shr (($i % $perByte) * $packed.Bits)) -band ((1 -shl $packed.Bits) - 1)
        if ($actual -ne $case.Codes[$i]) { throw "$($case.Mode) code $i differs: $actual" }
    }
    $zero = ConvertTo-Yue2LowBitRows ([float[]]::new(8)) 8 8 $case.Mode
    if ($zero.Scales[0] -ne 0 -or (Invoke-Yue2LowBitRows $zero $ones)[0] -ne 0) { throw 'Zero scale failed' }
}
try { $null = ConvertTo-Yue2LowBitRows ([float[]]@(0,[float]::NaN)) 2 2 Binary; throw 'Accepted NaN' }
catch { if ($_.Exception.Message -ne 'Nonfinite weight') { throw } }
'PASS deterministic low-bit codes, thresholds and zero scales'
if (!$Gguf) { return }

$model = [Yue2Gguf]::new($Gguf)
$name = 'model.layers.14.self_attn.o_proj.weight'
if (!$model.Tensors.ContainsKey($name)) { throw "Missing tensor $name" }
$tensor = $model.Tensors[$name]
if ($tensor.Type -ne 2 -or $tensor.Dims.Length -ne 2 -or $FirstRow -lt 0 -or ([long]$FirstRow + $Rows) -gt $tensor.Dims[1]) { throw 'Expected a valid Q4_0 matrix range' }
$width = [int]$tensor.Dims[0]
$raw = $model.Raw($name, $FirstRow, $Rows)[3]
$values = ConvertFrom-Yue2Q4Rows $raw $width $Rows
if (!($values | Where-Object { $_ -ne 0 } | Select-Object -First 1)) { throw 'Selected rows are all zero' }
$vectors = @{}
foreach ($kind in @('Pattern','Constant','Impulse')) {
    $v = [float[]]::new($width)
    for ($i=0; $i -lt $width; $i++) {
        $v[$i] = switch ($kind) {
            Pattern { [float](($i % 17 - 8) / 8.0) }
            Constant { [float]1 }
            Impulse { [float]($i -eq 17) }
        }
    }
    $vectors[$kind] = $v
}
$packedModes = @{}
foreach ($mode in @('Binary','Ternary','Uniform4')) { $packedModes[$mode] = ConvertTo-Yue2LowBitRows $values $width $Group $mode $ScaleType }
$results = foreach ($kind in @('Pattern','Constant','Impulse')) {
    $v = $vectors[$kind]
    $baseline = Invoke-Yue2Q4Projection $raw $v $Rows
    foreach ($mode in @('Binary','Ternary','Uniform4')) {
        $candidate = Invoke-Yue2LowBitRows $packedModes[$mode] $v
        [double]$energy=0; [double]$errorEnergy=0; [double]$maxError=0
        for ($r=0; $r -lt $Rows; $r++) {
            if (![float]::IsFinite($baseline[$r]) -or ![float]::IsFinite($candidate[$r])) { throw 'Nonfinite projection output' }
            $delta = [double]$candidate[$r] - $baseline[$r]
            $energy += [double]$baseline[$r] * $baseline[$r]
            $errorEnergy += $delta * $delta
            $maxError = [Math]::Max($maxError, [Math]::Abs($delta))
        }
        [pscustomobject]@{ Input=$kind; Mode=$mode; BaselineL2=[Math]::Sqrt($energy); RelativeL2=($energy -gt 0 ? [Math]::Sqrt($errorEnergy / $energy) : $null); MaxAbsError=$maxError }
    }
}
$sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw))
[pscustomobject]@{ Tensor=$name; Shape=$tensor.Dims; FirstRow=$FirstRow; Rows=$Rows; RowBytesSHA256=$sha; Group=$Group; Scale=$ScaleType; Input='Synthetic'; Results=@($results) } | ConvertTo-Json -Depth 5
