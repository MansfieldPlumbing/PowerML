#requires -Version 7.4
<#
.SYNOPSIS
Layer 0's recurrence over blocks 0 and 1 in the three forms of RecurBlock.Arithmetic.ps1, each held against the reference. PC only, no phone.
.DESCRIPTION
Experiment only. Each form starts block 0 from an empty table and block 1 from its own table after block 0. The limits are the ones New-RecallFixture.ps1 uses, set
before: relative RMS at most 3 %, and no row further off than a tenth of that row's largest.
.EXAMPLE
./experiments/ring-stream/Test-RecurBlock.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1>
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [string]$Out = "$PSScriptRoot/../../build/ring-stream/recur-block",
    # with -Blocks, also: that many blocks in a row, the two blocks' inputs by turns, each form on its own table, the 16-bit one held against double precision
    [int]$Blocks = 0)
$ErrorActionPreference = 'Stop'; $psc = (Resolve-Path -LiteralPath $PscPath).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$dll = "$Out/RecurBlockPlain-$((Get-FileHash "$PSScriptRoot/RecurBlock.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/RecurBlock.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName RecurBlockPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('RecurBlockPlain', $true)
$weightsFile = (Resolve-Path -LiteralPath $Weights).Path   # Qwen.ps1, dot-sourced, has names of its own
. "$PSScriptRoot/../../qwen/Qwen.ps1"; Import-Qwen
$file = ([type]'Safetensors')::Open($weightsFile)
function Get-Weight([string]$name) { $t = $file.Find("model.language_model.layers.0.linear_attn.$name"); if (!$t) { throw "The weights have no $name." }; , [double[]]$t.Floats(0, $(if ($name -eq 'norm.weight') { 128 } else { 48 })) }
$speed = [double[]](Get-Weight 'A').ForEach({ -$_ }); $shift = Get-Weight 'dt_bias'; $gains = Get-Weight 'norm.weight'; $file.Close()
$from = (Resolve-Path -LiteralPath "$Values/layer0").Path
function Get-Doubles([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path); $floats = [float[]]::new($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $floats, 0, $bytes.Length); , [double[]]$floats
}
function Show-Off([string]$name, [double[]]$made, [double[]]$value, [int]$width) {
    $squares = 0.0; $offs = 0.0; $worst = 0.0; $over = 0
    for ($row = 0; $row -lt $made.Length; $row += $width) {
        $largest = 0.0; $far = 0.0
        for ($i = $row; $i -lt $row + $width; $i++) { $v = $value[$i]; $d = $made[$i] - $v; $squares += $v * $v; $offs += $d * $d; $v = [Math]::Abs($v); if ($v -gt $largest) { $largest = $v }; $d = [Math]::Abs($d); if ($d -gt $far) { $far = $d } }
        if ($far -gt 0.1 * $largest) { $over++ }
        if ($largest -gt 0 -and $far / $largest -gt $worst) { $worst = $far / $largest }
    }
    $relative = [Math]::Sqrt($offs / $squares)
    [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}: relative RMS {1:0.000000}, worst {2:0.000000} of a row''s largest, {3} rows over 0.1{4}', $name, $relative, $worst, $over, $(if ($relative -gt 0.03 -or $over) { '  OUTSIDE' } else { '' }))
}
$ways = @(@(0, @(16,16,16,16), 'row by row'), @(1, @(16,16,16,16), 'block form'))
foreach ($b in @(@(16,16,16,16), @(24,16,16,24), @(16,16,16,24), @(24,16,16,16))) { $ways += , @(2, $b, "block form, keys $($b[0]) in products and $($b[3]) in the update, table $($b[1]), deltas $($b[2]) bits") }
foreach ($way in $ways) {
    $recurMode, $recurBits, $recurName = $way
    $state = [double[]]::new(786432)
    foreach ($block in 0, 1) {
        $at = "$from/block$block/coded"; $e = [double[]]::new(393216)
        $plain::Run($recurMode, [int[]]$recurBits, (Get-Doubles "$at/bent.f32"), (Get-Doubles "$at/side.f32"), (Get-Doubles "$at/fade.f32"), (Get-Doubles "$at/rate.f32"), $speed, $shift, $gains, $state, $e)
        Show-Off "$recurName, block $block, e" $e (Get-Doubles "$at/e.f32") 6144
        Show-Off "$recurName, block $block, tables" $state (Get-Doubles "$at/state.f32") 128
    }
}
if ($Blocks) {
    $exact = [double[]]::new(786432); $whole = [double[]]::new(786432); $e = [double[]]::new(393216); $f = [double[]]::new(393216)
    $inputs = foreach ($block in 0, 1) { $at = "$from/block$block/coded"; , @((Get-Doubles "$at/bent.f32"), (Get-Doubles "$at/side.f32"), (Get-Doubles "$at/fade.f32"), (Get-Doubles "$at/rate.f32")) }
    for ($n = 0; $n -lt $Blocks; $n++) {
        $in = $inputs[$n % 2]
        $plain::Run(1, [int[]]@(16, 16, 16, 16), $in[0], $in[1], $in[2], $in[3], $speed, $shift, $gains, $exact, $e)
        $plain::Run(2, [int[]]@(24, 16, 16, 24), $in[0], $in[1], $in[2], $in[3], $speed, $shift, $gains, $whole, $f)
        if ($n -lt 4 -or ($n + 1) % 8 -eq 0) {
            $most = 0.0; foreach ($v in $exact) { if ([Math]::Abs($v) -gt $most) { $most = [Math]::Abs($v) } }
            Show-Off "after $($n + 1) blocks, e" $f $e 6144
            Show-Off "after $($n + 1) blocks, tables (largest value $($most.ToString('0.00')) of the 128 that 2^-24 holds)" $whole $exact 128
        }
    }
}