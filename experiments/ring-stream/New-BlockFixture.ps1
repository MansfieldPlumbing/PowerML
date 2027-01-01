#requires -Version 7.7
<#
.SYNOPSIS
The joined MLP block's files for all three forms of New-JoinedBlockLibrary.ps1, from the released weights and the layer reference alone.
.DESCRIPTION
Experiment only. Writes three folders into -Out, each a -Joined folder for Invoke-RingStream.ps1, with the same file names and sizes as New-JoinedSlice.ps1's, so that the
phone's side does not change:
  first   tables of 256 bytes a group, as New-JoinedSlice.ps1 makes them
  tight   the same numbers, 64 bytes a group, as PSC's FoldPlanes takes them; the results have to be first's to the bit
  close   gate and up with one power of two each, up's outputs with down's signs in them, and the table of PSC's SiluTimes
It is layer 0 on 64 rows of real activations, gate and up for 1,024 of the 17,408 inner channels. Weights: PowerML's SafeTensors file made from Prism's PTQ1_0 GGUF
(qwen/Convert-BonsaiGguf.ps1). -Values: what experiments/bonsai-layer-reference/New-LayerReference.ps1 wrote. No replay archive and no affine2 file.
.EXAMPLE
./experiments/ring-stream/New-BlockFixture.ps1 -Weights ../bonsai-gguf/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors -Values ../values -PscPath ../PSC/PSC.ps1 -Out build/ring-stream/fixture
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture; [int]$Inner = 1024
$null = New-Item -ItemType Directory -Force -Path "$Out/faculty"; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution') {
    if (!(Test-Path -LiteralPath "$Out/faculty/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory "$Out/faculty" }
    $null = [Reflection.Assembly]::LoadFrom("$Out/faculty/$name.dll")
}
$types = foreach ($class in @(@('MlpSlicePlain', 'MlpSlice.Arithmetic.ps1'), @('JoinedPlain,JoinedBlockPlain', 'Joined.Arithmetic.ps1'))) {
    $names = $class[0].Split(','); $dll = "$Out/$($names[0])-$((Get-FileHash "$PSScriptRoot/$($class[1])").Hash.Substring(0, 8)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/$($class[1])" -OutputPath $dll -Deterministic -ClassName $names[0] -ClassNames $names }
    $made = [Reflection.Assembly]::LoadFrom($dll); foreach ($one in $names) { $made.GetType($one, $true) }
}
$repack, $plain, $whole = $types; . (Join-Path (Split-Path $psc) 'transfer/hexagon-kernels/Folds.ps1')
$file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
function Get-Tensor([string]$name) { $file.Find($name) ?? $(throw "The weights have no $name.") }
function Get-FileNumbers([string]$path) { $b = [IO.File]::ReadAllBytes($path); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
# $take PTQ1_0 blocks of each of the first $rows outputs, and the same weights as 2-bit codes (0, 1, 2 for -1, 0, 1; input k in bits 2 (k mod 4) of byte k / 4) and scales
function Get-Part([string]$name, [int]$rows, [int]$take) {
    $t = Get-Tensor "model.language_model.layers.0.mlp.$name.weight"; [int]$wide = 28 * $t.Dimensions[1]; $raw = [byte[]]::new(28 * $rows * $take)
    for ($n = 0; $n -lt $rows; $n++) { [Array]::Copy($t.Bytes([long]$n * $wide, 28 * $take), 0, $raw, 28 * $n * $take, 28 * $take) }
    @{ Raw = $raw; Codes = $plain::Two($raw); Scales = $plain::Steps($raw) }
}
$x = Get-FileNumbers "$Values/layer0/block0/exact/n2-turned.f32"; $acts = [byte[]]::new(327680); $steps = [double[]]::new(64); $plain::Quantize($x, 64, 5120, $acts, $steps)
$signs = (Get-Tensor 'signs.17408').Bytes(0, $Inner).ForEach({ $_ -gt 127 ? -1 : 1 }); $sign = [float[]]$signs
$files = @{ first = @{}; tight = @{}; close = @{} }; $power = @{}; $left = @{}; $floats = @(); $expected = @{ first = [IO.MemoryStream]::new(); close = [IO.MemoryStream]::new() }
$weightsOut = @{ first = [IO.MemoryStream]::new(); close = [IO.MemoryStream]::new() }; $tables = @{ first = [IO.MemoryStream]::new(); tight = [IO.MemoryStream]::new(); close = [IO.MemoryStream]::new() }
$error2 = [double[]]::new(3); $largest = [long[]]::new(1)
foreach ($name in 'gate_proj', 'up_proj') {
    $part = Get-Part $name $Inner 40; $least = [int[]]::new($Inner); $wide = $plain::Tables($part.Codes, 1280, $part.Scales, $Inner, 40, $least, 1, $largest)
    $sums = [int[]]::new(64 * $Inner); $float = [double[]]::new(64 * $Inner); $plain::Expected($part.Raw, $part.Scales, $Inner, 40, $acts, $x, $steps, $least, $sums, $error2, $float); $floats += , $float
    $w = $repack::Repack($part.Codes, 1280, $Inner, 160); $weightsOut.first.Write($w, 0, $w.Length); $b = [byte[]]::new(4 * $sums.Length); [Buffer]::BlockCopy($sums, 0, $b, 0, $b.Length); $expected.first.Write($b, 0, $b.Length)
    $tables.first.Write($wide, 0, $wide.Length)
    # one power of two for all outputs: each output's numbers move left by what it had more; up's outputs take down's signs
    $low = ($least | Measure-Object -Minimum).Minimum; $power[$name] = $low; $left[$name] = $least; $turn = $name -eq 'up_proj' ? [int[]]$signs : [int[]]::new($Inner).ForEach({ 1 })
    $move = [int[]]::new($Inner); for ($n = 0; $n -lt $Inner; $n++) { $move[$n] = $least[$n] - $low }
    $t = $plain::Tight($wide, 10496, 40, $Inner, [int[]]::new($Inner), [int[]]::new($Inner).ForEach({ 1 })); $tables.tight.Write($t, 0, $t.Length); $t = $plain::Tight($wide, 10496, 40, $Inner, $move, $turn); $tables.close.Write($t, 0, $t.Length)
    $w = $repack::Repack($plain::Turned($part.Codes, 1280, $turn), 1280, $Inner, 160); $weightsOut.close.Write($w, 0, $w.Length); $b = $plain::Rows($sums, $Inner, $move, $turn); $expected.close.Write($b, 0, $b.Length)
}
$down = Get-Part 'down_proj' 5120 8; $least = [int[]]::new(5120); $wide = $plain::Tables($down.Codes, 256, $down.Scales, 5120, 8, $least, 1, $largest); $narrow = [byte[]]::new(2304 * 160)
for ($n = 0; $n -lt 160; $n++) { [Array]::Copy($wide, 10496 * $n, $narrow, 2304 * $n, 2048); [Array]::Copy($wide, 10496 * $n + 10240, $narrow, 2304 * $n + 2048, 128) }
$tightDown = $plain::Tight($wide, 10496, 8, 5120, [int[]]::new(5120), [int[]]::new(5120).ForEach({ 1 })); $downWeights = $repack::Repack($down.Codes, 256, 5120, 32)
# What the row stage reads; New-JoinedSlice.ps1 says what stands where. For close: 256 what the exponent of h's unit is, 260 the value of 1 in gate's N over the row's step, 512 SiluTable.
$record = [byte[]]::new(13312); $close = [byte[]]::new(13312); $emax = [Linq.Enumerable]::Max([int[]]$left.up_proj)
for ($r = 0; $r -lt 64; $r++) { [BitConverter]::GetBytes([float]$steps[$r]).CopyTo($record, 4 * $r) }; [Array]::Copy($record, $close, 256); [BitConverter]::GetBytes([int]$emax).CopyTo($record, 256)
$hump = { param([double]$t) $t / (1 + [Math]::Exp($t)) }
for ($n = 0; $n -lt 64; $n++) {
    [double]$y0 = & $hump ($n / 8.0); [double]$y1 = & $hump (($n + 1) / 8.0); [double]$mid = (& $hump (($n + 0.5) / 8.0)) - ($y0 + $y1) / 2; [int]$in = $n -lt 32 ? 4 * $n : 4 * ($n - 32) + 2
    [BitConverter]::GetBytes([int16][Math]::Round(32768 * ($y0 + $mid / 2) + 32)).CopyTo($record, 512 + $in); [BitConverter]::GetBytes([int16][Math]::Round(32768 * ($y1 - $y0))).CopyTo($record, 640 + $in)
}
for ($i = 0; $i -lt 1024; $i++) {
    [BitConverter]::GetBytes([int](16 - $left.gate_proj[$i])).CopyTo($record, 1024 + 4 * $i); [BitConverter]::GetBytes([int]($emax - $left.up_proj[$i])).CopyTo($record, 5120 + 4 * $i); [BitConverter]::GetBytes([int]($sign[$i] -lt 0 ? -1 : 0)).CopyTo($record, 9216 + 4 * $i)
}
[BitConverter]::GetBytes([int]($power.gate_proj + $power.up_proj - 1)).CopyTo($close, 256); [BitConverter]::GetBytes([float][Math]::Pow(2, $power.gate_proj - 25)).CopyTo($close, 260); ([type]'GateKernels')::SiluTable().CopyTo($close, 512)
# the block's answer in double precision, exact SiLU, nothing quantized
$want = [double[]]::new(64 * 5120); $whole::Down($down.Raw, 5120, $whole::Turned($floats[0], $floats[1], $sign), $want); $reference = [byte[]]::new(8 * $want.Length); [Buffer]::BlockCopy($want, 0, $reference, 0, $reference.Length)
$leastBytes = [byte[]]::new(20480); [Buffer]::BlockCopy($least, 0, $leastBytes, 0, 20480); $file.Close()
function Get-Padded([byte[]]$b, [int]$size) { if ($b.Length -gt $size) { throw 'A table does not fit.' }; $made = [byte[]]::new($size); $b.CopyTo($made, 0); , $made }
foreach ($which in 'first', 'tight', 'close') {
    $to = "$Out/$which"; $null = New-Item -ItemType Directory -Force -Path $to; $base = $which -eq 'close' ? 'close' : 'first'
    $all = [ordered]@{
        'jn-weights.bin' = $weightsOut[$base].ToArray(); 'jn-tables.bin' = Get-Padded $tables[$which].ToArray() 671744; 'jn-acts.bin' = $acts; 'jn-expected.bin' = $expected[$base].ToArray()
        'jb-weights.bin' = $downWeights; 'jb-tables.bin' = $which -eq 'first' ? $narrow : (Get-Padded $tightDown $narrow.Length); 'jb-rows.bin' = $which -eq 'close' ? $close : $record; 'jb-reference.bin' = $reference; 'jb-least.bin' = $leastBytes
    }
    foreach ($name in $all.Keys) { [IO.File]::WriteAllBytes("$to/$name", $all[$name]); [pscustomobject]@{ Folder = $which; File = $name; Bytes = $all[$name].Length; SHA256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($all[$name])) } }
    [IO.File]::WriteAllText("$to/jn-run.txt", '64 1'); [IO.File]::WriteAllText("$to/jb-run.txt", '1 1'); Copy-Item -LiteralPath "$Out/JoinedPlain-$((Get-FileHash "$PSScriptRoot/Joined.Arithmetic.ps1").Hash.Substring(0, 8)).dll" -Destination $to
}
[string]::Format($culture, 'gate and up from 8-bit inputs against double precision: relative RMS {0:0.00} %; powers {1} and {2}', (100 * [Math]::Sqrt($error2[0] / $error2[1])), $power.gate_proj, $power.up_proj)
