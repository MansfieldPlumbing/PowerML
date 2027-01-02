#requires -Version 7.7
<#
.SYNOPSIS
How many of the 8-bit codes that down_proj takes change with the phone's SiLU, and with the closer one, on real layers.
.DESCRIPTION
Takes gate and up of layers 0 and 3 from the values that ../bonsai-layer-reference/New-LayerReference.ps1 made, and works out SiLU(gate) up, its
turn and its codes three times: with the exact SiLU and with SiluStudy's two. Nothing here runs on the phone.
.EXAMPLE
./experiments/bonsai-silu/Measure-Codes.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values)
$ErrorActionPreference = 'Stop'; $given = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Root = Split-Path (Split-Path $PSScriptRoot) }
. "$PSScriptRoot/Study.ps1" -Weights - -Text -
$plain = Get-ChildItem "$($given.Root)/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime | Select-Object -Last 1; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }
$P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true); $study = [type]'SiluStudy'
$file = ([type]'Safetensors')::Open("$($given.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $signs = [double[]]($file.Find('signs.17408').Bytes(0, 17408).ForEach({ $_ -gt 127 ? -1 : 1 })); $file.Close()
function Get-Values([string]$name) { $b = [IO.File]::ReadAllBytes("$($given.Values)/$name.f32"); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
foreach ($layer in 0, 3) {
    foreach ($block in 0, 1) {
        $gate = Get-Values "layer$layer/block$block/exact/gate"; $up = $P::Wide((Get-Values "layer$layer/block$block/exact/up")); $steps = [double[]]::new(64)
        $inner = $P::Gate($P::Wide($gate), $up); $right = $P::Coded($P::Spin($inner, $signs), $steps)
        foreach ($kind in 1, 2) {
            $table = $study::Table($kind); $made = [double[]]::new($gate.Length); for ($i = 0; $i -lt $made.Length; $i++) { $made[$i] = $study::One($kind, $table, $gate[$i]) * $up[$i] }
            $codes = $P::Coded($P::Spin($made, $signs), [double[]]::new(64)); $changed = 0; $most = 0; for ($i = 0; $i -lt $codes.Length; $i++) { $d = [Math]::Abs($codes[$i] - $right[$i]); if ($d) { $changed++; $most = [Math]::Max($most, $d) } }
            $off = $P::Off($inner, $made, 17408)
            [pscustomobject]@{ Layer = $layer; Block = $block; SiLU = @('', "the phone's", 'the closer one')[$kind]; RelativeRmsOfProduct = $off[0].ToString('0.0e+0'); Codes = $codes.Length; Changed = $changed; Percent = [Math]::Round(100 * $changed / $codes.Length, 3); ByAtMost = $most }
        }
    }
}
