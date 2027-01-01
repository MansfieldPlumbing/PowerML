#requires -Version 7.7
<#
.SYNOPSIS
Stage 4's input codes: the files for New-TurnLibrary.ps1's -Check run, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. Layer 0, one block: the input is the reference's gated heads coded/e.f32 as whole numbers 2^-18, the format stage 3 leaves them in; the signs are the
model's. The tolerance, set before the first run (the row step's): against coded/e-turned.i8 no code differs by more than 1 and at most 1 % differ, and each row's step
is within 0.1 % of coded/e-turned-steps.f64. The chip has to give the PC model's codes and two words a row to the bit.
.EXAMPLE
./experiments/ring-stream/New-TurnFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/turn
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out,
    [string]$Faculties, [ValidateRange(0, 1)][int]$Block = 0)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
$dll = "$Out/TurnPlain-$((Get-FileHash "$PSScriptRoot/Turn.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Turn.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName TurnPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('TurnPlain', $true)
$from = (Resolve-Path -LiteralPath "$Values/layer0/block$Block/coded").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
$sign = $file.Find('signs.6144'); if (!$sign) { throw 'The weights have no signs.6144.' }
[int[]]$signs = $sign.Bytes(0, 6144).ForEach({ $_ -gt 127 ? -1 : 0 }); $file.Close()
$bytes = [IO.File]::ReadAllBytes("$from/e.f32"); if ($bytes.Length -ne 1572864) { throw 'e.f32 is not 64 rows of 6,144.' }
$value = [float[]]::new(393216); [Buffer]::BlockCopy($bytes, 0, $value, 0, 1572864)
$x = [int[]]::new(393216); for ($i = 0; $i -lt 393216; $i++) { $x[$i] = [int][Math]::Round($value[$i] * 262144.0) }
$codes = [byte[]]::new(393216); $found = [int[]]::new(128); $plain::Codes($x, $signs, 64, 6144, $codes, $found)
$reference = [IO.File]::ReadAllBytes("$from/e-turned.i8"); $stepBytes = [IO.File]::ReadAllBytes("$from/e-turned-steps.f64"); $steps = [double[]]::new(64); [Buffer]::BlockCopy($stepBytes, 0, $steps, 0, 512)
$differ = 0; $most = 0; $far = 0.0; $expected = [byte[]]::new(393728)
for ($row = 0; $row -lt 64; $row++) {
    $step = $found[2 * $row + 1] * [Math]::Pow(2.0, -18 - $found[2 * $row]) / (127 * 32); $far = [Math]::Max($far, [Math]::Abs($step / $steps[$row] - 1))
    for ($k = 0; $k -lt 6144; $k += 32) {
        $at = 6144 * $row + $k; $to = 2048 * ($k -shr 5) + 32 * $row
        for ($i = 0; $i -lt 32; $i++) {
            $code = $codes[$at + $i]; $expected[$to + $i] = $code
            $by = [Math]::Abs(([int]$code - 128) - ((([int]$reference[$at + $i]) -bxor 128) - 128)); if ($by) { $differ++; if ($by -gt $most) { $most = $by } }
        }
    }
}
[string]::Format($culture, 'PC model against the reference: {0} of 393216 codes differ ({1:0.000} %), by at most {2}; steps off by at most {3:0.0000} %', $differ, (100.0 * $differ / 393216), $most, (100 * $far))
if ($most -gt 1 -or $differ -gt 3932 -or $far -gt 0.001) { throw 'The PC model is outside the tolerance.' }
[Buffer]::BlockCopy($found, 0, $expected, 393216, 512)
$in = [byte[]]::new(1572864); [Buffer]::BlockCopy($x, 0, $in, 0, 1572864); $tables = [byte[]]::new(24576); [Buffer]::BlockCopy($signs, 0, $tables, 0, 24576)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
[IO.File]::WriteAllText("$Out/check-run.txt", 'turn 1572864 24576 450688')
"expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"