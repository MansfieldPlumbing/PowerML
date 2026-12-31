#requires -Version 7.4
<#
.SYNOPSIS
Takes one slice of layer 0's MLP from the published weights, puts it in the matrix unit's order and works out from the GGUF file what its sums have to be.

.DESCRIPTION
Experiment only. Writes into -Out, which must be outside what git tracks: the weights and activations for the two chip runs (gate and up: 2 x Inner outputs by Width inputs;
down: Width outputs by Inner inputs) and the expected sums. The model files are read in place. Nothing of the model goes into the repository.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Gguf, [Parameter(Mandatory)][string]$Safetensors, [Parameter(Mandatory)][string]$PscPath,
    [int]$Inner = 1024, [int]$Width = 5120,
    # down over all of its inputs instead of the two slice runs (tag downfull); -InnerAll is its input width
    [switch]$Full, [int]$InnerAll = 17408)
$ErrorActionPreference = 'Stop'
$null = New-Item -ItemType Directory -Force -Path "$Out/faculty"; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'Gguf') {
    if (!(Test-Path -LiteralPath "$Out/faculty/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory "$Out/faculty" }
    $null = [Reflection.Assembly]::LoadFrom("$Out/faculty/$name.dll")
}
$dll = "$Out/MlpSlicePlain-$((Get-FileHash "$PSScriptRoot/MlpSlice.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/MlpSlice.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName MlpSlicePlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('MlpSlicePlain', $true)
$packed = [Safetensors]::Open((Resolve-Path -LiteralPath $Safetensors).Path); $source = [Gguf]::Open((Resolve-Path -LiteralPath $Gguf).Path)
# the first Perinput-packed Inputs of the first Rows rows of a tensor
function Get-Rows($model, [string]$name, [int]$rows, [int]$take) {
    $tensor = $model.Find($name); if ($null -eq $tensor) { throw "No tensor $name." }
    # PSC's reader gives no length for the PTQ1_0 type: its rows are 28 bytes for every 128 inputs
    [long]$rowBytes = if ($tensor.Length -ge 0) { $tensor.Length / $tensor.Dimensions[0] } else { 28 * ($tensor.Dimensions[1] / 128) }
    [byte[]]$made = [byte[]]::new([long]$rows * $take)
    for ([int]$n = 0; $n -lt $rows; $n++) { [byte[]]$row = [ByteSource]::Read($model.Source, ([long]$tensor.Start + $n * $rowBytes), $take); [Array]::Copy($row, 0, $made, [long]$n * $take, $take) }
    , $made
}
$random = [Random]::new(1)
$parts = @{ Tag = 'gateup'; Names = 'blk.0.ffn_gate.weight', 'blk.0.ffn_up.weight'; Rows = $Inner; Inputs = $Width }, @{ Tag = 'down'; Names = , 'blk.0.ffn_down.weight'; Rows = $Width; Inputs = $Inner }
if ($Full) { $parts = , @{ Tag = 'downfull'; Names = , 'blk.0.ffn_down.weight'; Rows = $Width; Inputs = $InnerAll } }
foreach ($part in $parts) {
    [int]$depth = $part.Inputs / 32; [byte[]]$acts = [byte[]]::new(2048 * $depth); $random.NextBytes($acts)
    $weights = [IO.MemoryStream]::new(); $sums = [Collections.Generic.List[int]]::new()
    foreach ($name in $part.Names) {
        # a byte of the repacked file holds four inputs; a 28-byte source block 128
        [byte[]]$rows = Get-Rows $packed $name $part.Rows ($part.Inputs / 4)
        [byte[]]$made = $plain::Repack($rows, ($part.Inputs / 4), $part.Rows, $depth); $weights.Write($made, 0, $made.Length)
        [byte[]]$raw = Get-Rows $source $name $part.Rows (28 * ($part.Inputs / 128))
        $sums.AddRange([int[]]$plain::Sums($raw, $acts, $part.Rows, $depth))
    }
    [IO.File]::WriteAllBytes("$Out/mlp-$($part.Tag)-weights.bin", $weights.ToArray()); [IO.File]::WriteAllBytes("$Out/mlp-$($part.Tag)-acts.bin", $acts)
    [byte[]]$bytes = [byte[]]::new(4 * $sums.Count); [Buffer]::BlockCopy($sums.ToArray(), 0, $bytes, 0, $bytes.Length); [IO.File]::WriteAllBytes("$Out/mlp-$($part.Tag)-sums.bin", $bytes)
    "$($part.Tag): $($weights.Length) weight bytes repacked, $($sums.Count) expected sums from the GGUF blocks"
}
