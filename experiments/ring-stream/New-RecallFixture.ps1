#requires -Version 7.7
<#
.SYNOPSIS
The files for New-RecallLibrary.ps1's run, from the released weights and the layer reference, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. Layer 0, block 1, starting from the state the reference has after block 0. The reference's bent rows, side rows and state are made whole numbers here
(state and bent rows 2^-24, side rows 2^-23), and the fades and rates are its floats; the expected words are the PC model's (Recall.Arithmetic.ps1): the gated read of 64 rows and the 48 tables after.
The tolerance was set before the first run: against coded/e.f32 and coded/state.f32 of block 1 the RMS of the differences is at most 3 % of the reference's RMS, and
no number is further off than 10 % of the largest of its row (6,144 numbers of e, 128 of a table). The chip has to give the PC model's words to the bit.
.EXAMPLE
./experiments/ring-stream/New-RecallFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/recall
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
. (Join-Path (Split-Path $psc) 'transfer/hexagon-kernels/Folds.ps1')
$dll = "$Out/RecallPlain-$((Get-FileHash "$PSScriptRoot/Recall.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Recall.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName RecallPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('RecallPlain', $true)
$from = (Resolve-Path -LiteralPath "$Values/layer0").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
function Get-Weight([string]$name, [int]$count) { $t = $file.Find("model.language_model.layers.0.linear_attn.$name"); if (!$t) { throw "The weights have no $name." }; , [float[]]$t.Floats(0, $count) }
$speed = [float[]](Get-Weight 'A' 48).ForEach({ -$_ }); $shift = Get-Weight 'dt_bias' 48; $gains = [int[]](Get-Weight 'norm.weight' 128).ForEach({ [Math]::Min(32767, [Math]::Round([double]$_ * 32768)) }); $file.Close()
function Get-Floats([string]$path, [int]$count) {
    $bytes = [IO.File]::ReadAllBytes($path); if ($bytes.Length -ne 4 * $count) { throw "$(Split-Path -Leaf $path) is not $count numbers." }
    $made = [float[]]::new($count); [Buffer]::BlockCopy($bytes, 0, $made, 0, 4 * $count); , $made
}
function Get-Whole([float[]]$x, [double]$one) { $made = [int[]]::new($x.Length); for ($i = 0; $i -lt $x.Length; $i++) { $made[$i] = [int][Math]::Round([double]$x[$i] * $one) }; , $made }
$y = Get-Whole (Get-Floats "$from/block1/coded/bent.f32" 655360) 16777216.0; $side = Get-Whole (Get-Floats "$from/block1/coded/side.f32" 393216) 8388608.0; $state = Get-Whole (Get-Floats "$from/block0/coded/state.f32" 786432) 16777216.0
$fade = Get-Floats "$from/block1/coded/fade.f32" 3072; $rate = Get-Floats "$from/block1/coded/rate.f32" 3072
# 2^r for r from 0 to 1: the series of exp(r ln 2)
$c = [float[]]::new(8); $term = 1.0; for ($k = 0; $k -lt 8; $k++) { $c[$k] = $term; $term *= [Math]::Log(2.0) / ($k + 1) }
$silu = ([type]'GateKernels')::SiluTable()
$checkIn = [byte[]]::new(7364608); $at = 0
foreach ($part in @($y, $side, $fade, $rate, $state)) { [Buffer]::BlockCopy($part, 0, $checkIn, $at, 4 * $part.Length); $at += 4 * $part.Length }
$tables = [byte[]]::new(1536)
[Buffer]::BlockCopy($speed, 0, $tables, 0, 192); [Buffer]::BlockCopy($shift, 0, $tables, 256, 192); [Buffer]::BlockCopy($c, 0, $tables, 448, 32)
[Buffer]::BlockCopy($gains, 0, $tables, 512, 512); [Array]::Copy($silu, 0, $tables, 1024, 384)
$e = [int[]]::new(393216); $plain::Run($y, $fade, $rate, $speed, $shift, $gains, $c, $state, $side, $silu, $e)
$most = 0; foreach ($v in $state) { $a = [Math]::Abs($v); if ($a -gt $most) { $most = $a } }
"largest number in the tables after the block: $most of 2147483647"
$bad = $false
foreach ($one in @(@('e', $e, 6144, [Math]::Pow(2.0, -18)), @('state', $state, 128, [Math]::Pow(2.0, -24)))) {
    $name, $made, $width, $unit = $one; $value = Get-Floats "$from/block1/coded/$name.f32" $made.Length
    $squares = 0.0; $offs = 0.0; $worst = 0.0; $over = 0
    for ($row = 0; $row -lt $made.Length; $row += $width) {
        $largest = 0.0; $far = 0.0
        for ($i = $row; $i -lt $row + $width; $i++) { $v = [double]$value[$i]; $d = $made[$i] * $unit - $v; $squares += $v * $v; $offs += $d * $d; $v = [Math]::Abs($v); if ($v -gt $largest) { $largest = $v }; $d = [Math]::Abs($d); if ($d -gt $far) { $far = $d } }
        if ($far -gt 0.1 * $largest) { $over++ }
        if ($largest -gt 0 -and $far / $largest -gt $worst) { $worst = $far / $largest }
    }
    $relative = [Math]::Sqrt($offs / $squares)
    [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'PC model against the reference, {0}: relative RMS {1:0.000000}, worst {2:0.000000} of a row''s largest, {3} rows over 0.1', $name, $relative, $worst, $over)
    if ($relative -gt 0.03 -or $over) { $bad = $true }
}
$words = [byte[]]::new(4718592); [Buffer]::BlockCopy($e, 0, $words, 0, 1572864); [Buffer]::BlockCopy($state, 0, $words, 1572864, 3145728)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $checkIn); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $words)
[IO.File]::WriteAllText("$Out/check-run.txt", 'recall 7364608 1536 4800384')
"expected words SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($words)))"
if ($bad) { throw 'The PC model is outside the tolerance.' }
