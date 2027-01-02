#requires -Version 7.4
[CmdletBinding()]
param([string]$OutputPath)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DemucsNativeFront.psm1') -Force
$source = Get-DemucsNativeFrontSource
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$model = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.TypeDefinitionAst] -and $n.Name -eq 'DemucsModel' }, $true))
if ($model.Count -ne 1) { throw 'Expected one DemucsModel.' }
$sizeMethod = @($model[0].Members | Where-Object Name -eq 'SizeOf')
$residual = @($model[0].Members | Where-Object Name -eq 'Residual')
$build = @($model[0].Members | Where-Object Name -eq 'Build')
if ($sizeMethod.Count -ne 1 -or $residual.Count -ne 1 -or $build.Count -ne 1) { throw 'Missing model methods.' }
$body = $sizeMethod[0].Body.Extent.Text
$size = [scriptblock]::Create('param([string]$name) ' + $body.Substring(1, $body.Length - 2))
$match = [regex]::Match($residual[0].Body.Extent.Text, '\[uint\]\$h = \$c / 8')
if (-not $match.Success) { throw 'Residual channel calculation changed.' }
$hidden = [scriptblock]::Create('param([uint]$c) ' + $match.Value + '; $h')
foreach ($name in 'pre_f0', 'pre_t0') {
    if (-not $build[0].Body.Extent.Text.Contains("`$reads[0] -eq '$name'")) { throw "Missing $name dispatch guard." }
}
foreach ($freq in '$true', '$false') {
    if (-not $build[0].Body.Extent.Text.Contains('else { $y = [DemucsModel]::Encoder($g, $x, $name, $chan[$i], ' + $freq + ') }')) {
        throw "Missing original Encoder fallback for frequency=$freq."
    }
}
$rows = foreach ($case in @(
    @{ Name = 'f0'; Shape = '1,4,2048,336'; Hidden = 0; Path = 'Encoder' }
    @{ Name = 't0'; Shape = '1,2,1,343980'; Hidden = 0; Path = 'Encoder' }
    @{ Name = 'pre_f0'; Shape = '1,48,512,336'; Hidden = 6; Path = 'Residual' }
    @{ Name = 'pre_t0'; Shape = '1,48,1,85995'; Hidden = 6; Path = 'Residual' }
)) {
    $shape = [uint[]](& $size $case.Name)
    $width = [uint](& $hidden $shape[1])
    if (($shape -join ',') -ne $case.Shape -or $width -ne $case.Hidden) { throw "Unexpected shape for $($case.Name)." }
    if ($case.Name -like 'pre_*' -and $width -eq 0) { throw 'Residual requires nonzero hidden channels.' }
    [pscustomobject]@{ Scope = 'Source shape and dispatch guard'; Input = $case.Name; Shape = $shape -join ','; ResidualHiddenIfUsed = $width; ExpectedPath = $case.Path }
}
$receipt = $rows | ConvertTo-Csv
if ($OutputPath) { [IO.File]::WriteAllLines($OutputPath, [string[]]$receipt) }
else { $receipt }
