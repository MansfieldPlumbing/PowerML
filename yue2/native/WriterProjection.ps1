#requires -Version 7.4
. "$PSScriptRoot/Yue2Gguf.ps1"
. "$PSScriptRoot/Projection.ps1"

# Evaluate a contiguous range of output rows from a real writer projection.
function Invoke-Yue2WriterProjection {
    [OutputType([float[]])]
    param(
        [Yue2Gguf]$model,
        [string]$name,
        [float[]]$inputVector,
        [int]$firstRow = 0,
        [int]$rows = 1
    )
    if (!$model.Tensors.ContainsKey($name)) { throw "Missing tensor $name" }
    $tensor = $model.Tensors[$name]
    if ($tensor.Dims.Length -ne 2 -or $tensor.Type -ne 2) { throw "$name is not a Q4_0 matrix" }
    if ($tensor.Dims[0] -ne $inputVector.Length -or $firstRow -lt 0 -or $rows -le 0 -or ([long]$firstRow + $rows) -gt $tensor.Dims[1]) { throw "Invalid projection range for $name" }
    $shape = $model.Raw($name, $firstRow, $rows)
    return ,(Invoke-Yue2Q4Projection $shape[3] $inputVector $rows)
}
