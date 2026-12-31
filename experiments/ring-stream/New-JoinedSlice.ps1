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
$types = foreach ($class in @(@('MlpSlicePlain', 'MlpSlice.Arithmetic.ps1'), @('JoinedPlain,JoinedBlockPlain', 'Joined.Arithmetic.ps1'))) {
    $names = $class[0].Split(','); $dll = "$Out/$($names[0])-$((Get-FileHash "$PSScriptRoot/$($class[1])").Hash.Substring(0, 8)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/$($class[1])" -OutputPath $dll -Deterministic -ClassName $names[0] -ClassNames $names }
    $made = [Reflection.Assembly]::LoadFrom($dll); foreach ($one in $names) { $made.GetType($one, $true) }
}
$repack, $plain, $whole = $types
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
$floats = [Collections.Generic.List[double[]]]::new(); $leasts = [Collections.Generic.List[int[]]]::new(); $weights = [IO.MemoryStream]::new(); $tables = [IO.MemoryStream]::new(); $expected = [Collections.Generic.List[int]]::new(); [double[]]$error2 = [double[]]::new(3); [long[]]$largest = [long[]]::new(1)
foreach ($name in 'blk.0.ffn_gate', 'blk.0.ffn_up') {
    [byte[]]$rows = Get-Rows $packed "$name.weight" $Inner 1280 1280
    [byte[]]$scales = Get-Rows $packed "$name.scales" $Inner 80 80
    [byte[]]$made = $repack::Repack($rows, 1280, $Inner, 160); $weights.Write($made, 0, $made.Length)
    [int[]]$least = [int[]]::new($Inner)
    [byte[]]$table = $plain::Tables($rows, 1280, $scales, $Inner, 40, $least, $Pairs, $largest); $tables.Write($table, 0, $table.Length)
    [byte[]]$raw = Get-Rows $source "$name.weight" $Inner 1120 1120
    [int[]]$sums = [int[]]::new(64 * $Inner); [double[]]$float = [double[]]::new(64 * $Inner); $plain::Expected($raw, $scales, $Inner, 40, $acts, $x, $steps, $least, $sums, $error2, $float); $expected.AddRange($sums); $floats.Add($float); $leasts.Add($least)
}
[byte[]]$bytes = [byte[]]::new(4 * $expected.Count); [Buffer]::BlockCopy($expected.ToArray(), 0, $bytes, 0, $bytes.Length)
[IO.File]::WriteAllBytes("$Out/jn-weights.bin", $weights.ToArray()); [IO.File]::WriteAllBytes("$Out/jn-tables.bin", $tables.ToArray()); [IO.File]::WriteAllBytes("$Out/jn-acts.bin", $acts); [IO.File]::WriteAllBytes("$Out/jn-expected.bin", $bytes)
[IO.File]::WriteAllText("$Out/jn-run.txt", "$($Inner / 16) $Pairs")
"largest coefficient $($largest[0]), $Pairs multiply pair(s)"
[string]::Format([Globalization.CultureInfo]::InvariantCulture, 'gate and up, {0} outputs: {1} expected words. Against double precision on the unquantized activations: relative RMS {2:E3}, largest difference {3:E3}',
    (2 * $Inner), $expected.Count, [Math]::Sqrt($error2[0] / $error2[1]), $error2[2])

# ---- down, over the 1,024 inner channels, and the whole block's answer in double precision
if ($Inner -ne 1024) { return }
$signs = $packed.Find('prism.hadamard.signs.17408'); [float[]]$sign = $signs.Floats(0, 1024)
[byte[]]$rows = Get-Rows $packed 'blk.0.ffn_down.weight' 5120 256 4352
[byte[]]$scales = Get-Rows $packed 'blk.0.ffn_down.scales' 5120 16 272
[byte[]]$made = $repack::Repack($rows, 256, 5120, 32); [IO.File]::WriteAllBytes("$Out/jb-weights.bin", $made)
[int[]]$least = [int[]]::new(5120); [long[]]$downLargest = [long[]]::new(1)
[int]$downPairs = 1
try { [byte[]]$table = $plain::Tables($rows, 256, $scales, 5120, 8, $least, 1, $downLargest) } catch { $downPairs = 2; $downLargest[0] = 0; [byte[]]$table = $plain::Tables($rows, 256, $scales, 5120, 8, $least, 2, $downLargest) }
# the fold's table for a tile is 2,304 bytes here: 8 groups of 256, then the 32 seeds; Tables pads to 10,496
[byte[]]$narrow = [byte[]]::new(2304 * 160)
for ([int]$n = 0; $n -lt 160; $n++) { [Array]::Copy($table, 10496 * $n, $narrow, 2304 * $n, 2048); [Array]::Copy($table, 10496 * $n + 10240, $narrow, 2304 * $n + 2048, 128) }
[IO.File]::WriteAllBytes("$Out/jb-tables.bin", $narrow)
# What the row stage reads, all 32-bit: at 0 each row's input step (float); at 256 the largest of up's exponents Emax; at 512 the SiLU table; then 1,024 numbers each:
# at 1,024 16 - Eo of gate (the right shift of gate's N to steps of 1/512, before the step's exponent), at 5,120 Emax - Eo of up, at 9,216 down's signs as masks (0 or -1).
# The SiLU table is PSC's RowKernels::GateTable (transfer/hexagon-kernels/Rows.ps1), written out again here: SiLU(g) = max(g, 0) - |g| / (1 + e^|g|), the second part
# in 64 straight pieces over 0 to 8, value and rise in Q15.
[byte[]]$record = [byte[]]::new(13312); [int]$emax = [Linq.Enumerable]::Max([int[]]$leasts[1])
for ([int]$r = 0; $r -lt 64; $r++) { [BitConverter]::GetBytes([float]$steps[$r]).CopyTo($record, 4 * $r) }
[BitConverter]::GetBytes($emax).CopyTo($record, 256)
$hump = { param([double]$x) $x / (1 + [Math]::Exp($x)) }
for ([int]$n = 0; $n -lt 64; $n++) {
    [double]$y0 = & $hump ($n / 8.0); [double]$y1 = & $hump (($n + 1) / 8.0); [double]$mid = (& $hump (($n + 0.5) / 8.0)) - ($y0 + $y1) / 2; [int]$in = $n -lt 32 ? 4 * $n : 4 * ($n - 32) + 2
    [BitConverter]::GetBytes([int16][Math]::Round(32768 * ($y0 + $mid / 2) + 32)).CopyTo($record, 512 + $in); [BitConverter]::GetBytes([int16][Math]::Round(32768 * ($y1 - $y0))).CopyTo($record, 640 + $in)
}
for ([int]$i = 0; $i -lt 1024; $i++) {
    [BitConverter]::GetBytes([int](16 - $leasts[0][$i])).CopyTo($record, 1024 + 4 * $i); [BitConverter]::GetBytes([int]($emax - $leasts[1][$i])).CopyTo($record, 5120 + 4 * $i)
    [BitConverter]::GetBytes([int]($sign[$i] -lt 0 ? -1 : 0)).CopyTo($record, 9216 + 4 * $i)
}
[IO.File]::WriteAllBytes("$Out/jb-rows.bin", $record)
[double[]]$turned = $whole::Turned($floats[0], $floats[1], $sign)
[byte[]]$raw = Get-Rows $source 'blk.0.ffn_down.weight' 5120 224 3808
[double[]]$want = [double[]]::new(64 * 5120); $whole::Down($raw, 5120, $turned, $want)
[byte[]]$bytes = [byte[]]::new(8 * $want.Length); [Buffer]::BlockCopy($want, 0, $bytes, 0, $bytes.Length); [IO.File]::WriteAllBytes("$Out/jb-reference.bin", $bytes)
[byte[]]$bytes = [byte[]]::new(4 * $least.Length); [Buffer]::BlockCopy($least, 0, $bytes, 0, $bytes.Length); [IO.File]::WriteAllBytes("$Out/jb-least.bin", $bytes)
[IO.File]::WriteAllText("$Out/jb-run.txt", "$Pairs $downPairs")
"down: 5120 outputs over 1024 inputs, largest coefficient $($downLargest[0]), $downPairs multiply pair(s); the reference of the whole block is written"
