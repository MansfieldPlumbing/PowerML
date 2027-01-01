#requires -Version 7.7
<#
.SYNOPSIS
The files for New-ConvLibrary.ps1's run, from the released weights and the layer reference, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. Layer 0, block 1, so that the three rows before it are real: the input is block 0's last three rows of coded/mixed.f32 and block 1's 64, the expected
words are the PC model's (Conv.Arithmetic.ps1). The tolerance was set before the first run: against coded/taps.f32 and coded/bent.f32 no value is further off than
0.001 of the largest of its row; the chip has to give the PC model's words to the bit.
.EXAMPLE
./experiments/ring-stream/New-ConvFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/conv
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
. (Join-Path (Split-Path $psc) 'transfer/hexagon-kernels/Folds.ps1')
$dll = "$Out/ConvPlain-$((Get-FileHash "$PSScriptRoot/Conv.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Conv.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName ConvPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('ConvPlain', $true)
$from = (Resolve-Path -LiteralPath "$Values/layer0").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
$t = $file.Find('model.language_model.layers.0.linear_attn.conv1d.weight'); if (!$t) { throw 'The weights have no conv1d.' }
[float[]]$w = $t.Floats(0, 40960); $file.Close()
$first = [IO.File]::ReadAllBytes("$from/block0/coded/mixed.f32"); $second = [IO.File]::ReadAllBytes("$from/block1/coded/mixed.f32"); if ($first.Length -ne 2621440 -or $second.Length -ne 2621440) { throw 'mixed.f32 is not 64 rows of 10,240.' }
$rows = [byte[]]::new(2744320); [Array]::Copy($first, 61 * 40960, $rows, 0, 122880); [Array]::Copy($second, 0, $rows, 122880, 2621440)
$x = [float[]]::new(686080); [Buffer]::BlockCopy($rows, 0, $x, 0, 2744320)
$tables = $plain::Tables($w, ([type]'GateKernels')::SiluTable()); $taps = [int[]]::new(655360); $bent = [int[]]::new(655360); $E = $plain::Run($x, $tables, $taps, $bent)
$unit = [Math]::Pow(2.0, [BitConverter]::ToInt32($tables, 164288) + $E - 154)
foreach ($one in @(@('taps', $taps), @('bent', $bent))) {
    $name, $made = $one; $bytes = [IO.File]::ReadAllBytes("$from/block1/coded/$name.f32"); $value = [float[]]::new(655360); [Buffer]::BlockCopy($bytes, 0, $value, 0, 2621440); $most = 0.0
    for ($row = 0; $row -lt 64; $row++) {
        $largest = 0.0; $far = 0.0
        for ($i = 10240 * $row; $i -lt 10240 * ($row + 1); $i++) { $v = $value[$i]; if ([Math]::Abs($v) -gt $largest) { $largest = [Math]::Abs($v) }; $off = [Math]::Abs($made[$i] * $unit - $v); if ($off -gt $far) { $far = $off } }
        $most = [Math]::Max($most, $far / $largest)
    }
    [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'PC model against the reference, {0}: at most {1:0.000000} of the row''s largest', $name, $most)
    if ($most -gt 0.001) { throw 'The PC model is outside the tolerance.' }
}
$words = [byte[]]::new(5243008); [Buffer]::BlockCopy($taps, 0, $words, 0, 2621440); [Buffer]::BlockCopy($bent, 0, $words, 2621440, 2621440); [BitConverter]::GetBytes([int]$E).CopyTo($words, 5242880)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $rows); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $words)
[IO.File]::WriteAllText("$Out/check-run.txt", 'conv 2744320 164352 8033536')
"E=$E expected words SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($words)))"
