#requires -Version 7.7
<#
.SYNOPSIS
How many bits the fold behind the matrix unit needs, for every ternary matrix of the model: from the step sizes alone.
.DESCRIPTION
A step is s = M 2^(E - 25). The fold multiplies each sum of 128 products by a whole number, the step over a power of two. "Each" takes the largest
power for every output by itself, "One" a single one for the whole matrix, so that no output needs a shift of its own afterwards. A number has to
fit 16 bits with a sign for one multiply a sum.
.EXAMPLE
./experiments/bonsai-layer-reference/Measure-Coefficients.ps1 -Weights ../bonsai-gguf | Export-Csv coefficients.csv
#>
param([Parameter(Mandatory)][string]$Weights)
$ErrorActionPreference = 'Stop'; $given = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Root = Split-Path (Split-Path $PSScriptRoot) }
. "$($given.Root)/qwen/Qwen.ps1"; Import-Qwen
$plain = Get-ChildItem "$($given.Root)/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime | Select-Object -Last 1; if (!$plain) { throw 'Run New-LayerReference.ps1 first: it compiles the arithmetic.' }
$arithmetic = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true); $file = ([type]'Safetensors')::Open("$($given.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])")
$each = foreach ($t in $file.Tensors.Where({ $_.Dimensions.Length -eq 3 -and $_.Dimensions[2] -eq 28 })) {
    $outputs = [int]$t.Dimensions[0]; $groups = [int]$t.Dimensions[1]; $least = [int[]]::new($outputs); $most = 0L; $top = 0.0; $low = 99; $at = 0L
    while ($at -lt $outputs) {
        # 4,096 outputs at a time
        $n = [int][Math]::Min(4096, $outputs - $at); $s = $arithmetic::Scales($t.Bytes(28L * $groups * $at, 28 * $groups * $n), $groups * $n); $least = [int[]]::new($n)
        $most = [Math]::Max($most, $arithmetic::Least($s, $groups, $least)); $low = [Math]::Min($low, ($least | Measure-Object -Minimum).Minimum); $top = [Math]::Max($top, [Linq.Enumerable]::Max($s)); $at += $n
    }
    $kind = $t.Name -replace '.*layers\.\d+\.', '' -replace 'model\.language_model\.', '' -replace '\.weight$', ''
    [pscustomobject]@{ Kind = $kind; Tensor = $t.Name; Each = $most; One = [long]($top * [Math]::Pow(2, 25 - $low)) }
}
$file.Close()
$each | Group-Object Kind | ForEach-Object { [pscustomobject][ordered]@{ Matrix = $_.Name; Count = $_.Count; LargestEach = ($_.Group.Each | Measure-Object -Maximum).Maximum; TooLargeEach = @($_.Group.Where({ $_.Each -gt 32767 })).Count; LargestOne = ($_.Group.One | Measure-Object -Maximum).Maximum; TooLargeOne = @($_.Group.Where({ $_.One -gt 32767 })).Count } }
