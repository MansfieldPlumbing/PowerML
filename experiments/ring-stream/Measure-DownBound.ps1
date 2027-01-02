#requires -Version 7.7
<#
.SYNOPSIS
The worst-case bound of down_proj's fold in every layer, whole and per 1,024-input slice, and after the per-slice shift. No phone.
.EXAMPLE
./experiments/ring-stream/Measure-DownBound.ps1 -Weights <weights .safetensors> -PscPath <PSC.ps1> -Out build/ring-stream/bound
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties, [int[]]$Layers = (0..63), [ValidateRange(0, 8)][int]$Shift = 1)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
function Get-Type([string]$source, [string]$name) {
    $dll = "$Out/$name-$((Get-FileHash $source).Hash.Substring(0, 12)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $said = & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $name 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC did not compile $source`: $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType($name, $true)
}
$P = Get-Type "$PSScriptRoot/../bonsai-layer-reference/Layer.Arithmetic.ps1" BonsaiPlain; $B = Get-Type "$PSScriptRoot/Bound.Arithmetic.ps1" DownBound
$file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
foreach ($layer in $Layers) {
    $t = $file.Find("model.language_model.layers.$layer.mlp.down_proj.weight"); if (!$t) { "layer $layer`: no down_proj"; continue }
    $outputs = [int]$t.Dimensions[0]; $groups = [int]$t.Dimensions[1]; $raw = $t.Bytes(0, $t.Length); $trits = [sbyte[]]::new([long]$outputs * 128 * $groups); $P::Codes($raw, $groups, $trits, 0, $outputs)
    $r = $B::Worst($trits, $raw, $outputs, $groups, $Shift)
    [string]::Format($culture, 'layer {0}: column {1:0.000}, one slice {2:0.000}, after shifting each slice by {3} {4:0.000} of int32; {5} columns over without', $layer, $r[0], $r[1], $Shift, $r[2], $r[3])
}
$file.Close()
