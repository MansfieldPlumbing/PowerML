#requires -Version 7.4
<#
.SYNOPSIS
Makes the files of the joined MLP block's first stage: gate and up of layer 0 for -Inner channels, on 64 rows of real activations.

.DESCRIPTION
Experiment only. The weights are read in place; the activations are the gate inputs of the pinned replay archive (already rotated). Writes into -Out, which must be outside
what git tracks: the weights in the matrix unit's order, the fold's tables, the activation codes and the expected int32 results (Joined.Arithmetic.ps1).
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Gguf, [Parameter(Mandatory)][string]$Safetensors, [Parameter(Mandatory)][string]$Replay,
    [Parameter(Mandatory)][string]$PscPath, [int]$Inner = 1024,
    # multiply pairs a fold takes: 1 where every coefficient fits int16 (the tables are refused otherwise), 2 for up to 22 bits
    [ValidateSet(1, 2)][int]$Pairs = 1)
$ErrorActionPreference = 'Stop'
$null = New-Item -ItemType Directory -Force -Path "$Out/faculty"; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'Gguf') {
    if (!(Test-Path -LiteralPath "$Out/faculty/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory "$Out/faculty" }
    $null = [Reflection.Assembly]::LoadFrom("$Out/faculty/$name.dll")
}
$types = foreach ($class in @(@('MlpSlicePlain', 'MlpSlice.Arithmetic.ps1'), @('JoinedPlain', 'Joined.Arithmetic.ps1'))) {
    $dll = "$Out/$($class[0])-$((Get-FileHash "$PSScriptRoot/$($class[1])").Hash.Substring(0, 8)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/$($class[1])" -OutputPath $dll -Deterministic -ClassName $class[0] }
    [Reflection.Assembly]::LoadFrom($dll).GetType($class[0], $true)
}
$repack, $plain = $types
$zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Replay).Path)
try { $stream = $zip.GetEntry('gate-input-64x5120.f32').Open(); $memory = [IO.MemoryStream]::new(); $stream.CopyTo($memory); $stream.Dispose(); [byte[]]$bytes = $memory.ToArray() } finally { $zip.Dispose() }
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne '287D9A8E8EC8769E2704AC2D849A0FC4AFCCEFBB0275AA63438C97F7CA055BAD') { throw 'The activations are not the pinned ones.' }
[float[]]$x = [float[]]::new(327680); [Buffer]::BlockCopy($bytes, 0, $x, 0, $bytes.Length)
[byte[]]$acts = [byte[]]::new(327680); [double[]]$steps = [double[]]::new(64); $plain::Quantize($x, 64, 5120, $acts, $steps)
$packed = [Safetensors]::Open((Resolve-Path -LiteralPath $Safetensors).Path); $source = [Gguf]::Open((Resolve-Path -LiteralPath $Gguf).Path)
function Get-Rows($model, [string]$name, [int]$rows, [int]$take, [long]$rowBytes) {
    $tensor = $model.Find($name); if ($null -eq $tensor) { throw "No tensor $name." }
    [byte[]]$made = [byte[]]::new([long]$rows * $take)
    for ([int]$n = 0; $n -lt $rows; $n++) { [byte[]]$row = [ByteSource]::Read($model.Source, ([long]$tensor.Start + $n * $rowBytes), $take); [Array]::Copy($row, 0, $made, [long]$n * $take, $take) }
    , $made
}
$weights = [IO.MemoryStream]::new(); $tables = [IO.MemoryStream]::new(); $expected = [Collections.Generic.List[int]]::new(); [double[]]$error2 = [double[]]::new(3); [long[]]$largest = [long[]]::new(1)
foreach ($name in 'blk.0.ffn_gate', 'blk.0.ffn_up') {
    [byte[]]$rows = Get-Rows $packed "$name.weight" $Inner 1280 1280
    [byte[]]$scales = Get-Rows $packed "$name.scales" $Inner 80 80
    [byte[]]$made = $repack::Repack($rows, 1280, $Inner, 160); $weights.Write($made, 0, $made.Length)
    [int[]]$least = [int[]]::new($Inner)
    [byte[]]$table = $plain::Tables($rows, 1280, $scales, $Inner, 40, $least, $Pairs, $largest); $tables.Write($table, 0, $table.Length)
    [byte[]]$raw = Get-Rows $source "$name.weight" $Inner 1120 1120
    [int[]]$sums = [int[]]::new(64 * $Inner); $plain::Expected($raw, $scales, $Inner, 40, $acts, $x, $steps, $least, $sums, $error2); $expected.AddRange($sums)
}
[byte[]]$bytes = [byte[]]::new(4 * $expected.Count); [Buffer]::BlockCopy($expected.ToArray(), 0, $bytes, 0, $bytes.Length)
[IO.File]::WriteAllBytes("$Out/jn-weights.bin", $weights.ToArray()); [IO.File]::WriteAllBytes("$Out/jn-tables.bin", $tables.ToArray()); [IO.File]::WriteAllBytes("$Out/jn-acts.bin", $acts); [IO.File]::WriteAllBytes("$Out/jn-expected.bin", $bytes)
[IO.File]::WriteAllText("$Out/jn-run.txt", "$($Inner / 16) $Pairs")
"largest coefficient $($largest[0]), $Pairs multiply pair(s)"
[string]::Format([Globalization.CultureInfo]::InvariantCulture, 'gate and up, {0} outputs: {1} expected words. Against double precision on the unquantized activations: relative RMS {2:E3}, largest difference {3:E3}',
    (2 * $Inner), $expected.Count, [Math]::Sqrt($error2[0] / $error2[1]), $error2[2])
