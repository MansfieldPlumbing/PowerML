#requires -Version 7.7
<#
.SYNOPSIS
The files for New-SsmLibrary.ps1's run, from the released weights and the layer reference, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. Layer 0, one block of 64 rows: the input is coded/n1.f32 (the norm's scale is not made on the chip yet), the expected words are the PC model's
(Ssm.Arithmetic.ps1). The tolerance was set before the first run: against coded/fade.f32 and coded/rate.f32 no value is further off than 0.001 of the largest of its
row of 48; the chip has to give the PC model's words to the bit.
.EXAMPLE
./experiments/ring-stream/New-SsmFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/ssm
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out,
    [string]$Faculties, [ValidateRange(0, 1)][int]$Block = 0)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
$dll = "$Out/SsmPlain-$((Get-FileHash "$PSScriptRoot/Ssm.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Ssm.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName SsmPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('SsmPlain', $true)
$from = (Resolve-Path -LiteralPath "$Values/layer0/block$Block/coded").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
$w = [float[]]::new(491520)
foreach ($k in 0, 1) {
    $name = "model.language_model.layers.0.linear_attn.in_proj_$(('a', 'b')[$k]).weight"; $t = $file.Find($name); if (!$t) { throw "The weights have no $name." }
    [float[]]$part = $t.Floats(0, 245760); [Array]::Copy($part, 0, $w, 245760 * $k, 245760)
}
$file.Close()
$rows = [IO.File]::ReadAllBytes("$from/n1.f32"); if ($rows.Length -ne 1310720) { throw 'n1.f32 is not 64 rows of 5,120.' }
$x = [float[]]::new(327680); [Buffer]::BlockCopy($rows, 0, $x, 0, 1310720)
$g = [int[]]::new(96); $tables = $plain::Tables($w, $g); $found = [int[]]::new(6208); $plain::Sums($x, $tables, $found)
foreach ($k in 0, 1) {
    $bytes = [IO.File]::ReadAllBytes("$from/$(('fade', 'rate')[$k]).f32"); if ($bytes.Length -ne 12288) { throw 'The reference is not 64 rows of 48.' }
    $most = 0.0
    for ($row = 0; $row -lt 64; $row++) {
        $largest = 0.0; $far = 0.0
        for ($n = 0; $n -lt 48; $n++) {
            $value = [BitConverter]::ToSingle($bytes, 4 * (48 * $row + $n)); $made = $found[96 * $row + 48 * $k + $n] * [Math]::Pow(2.0, $found[6144 + $row] + $g[48 * $k + $n] - 144)
            $largest = [Math]::Max($largest, [Math]::Abs($value)); $far = [Math]::Max($far, [Math]::Abs($made - $value))
        }
        $most = [Math]::Max($most, $far / $largest)
    }
    [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'PC model against the reference, {0}: at most {1:0.000000} of the row''s largest', ('fade', 'rate')[$k], $most)
    if ($most -gt 0.001) { throw 'The PC model is outside the tolerance.' }
}
$words = [byte[]]::new(24832); [Buffer]::BlockCopy($found, 0, $words, 0, 24832)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $rows); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $words)
[IO.File]::WriteAllText("$Out/check-run.txt", 'ssm 1310720 1966080 49536')
"expected words SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($words)))"
