#requires -Version 7.7
<#
.SYNOPSIS
The files for New-RowLibrary.ps1's run, from the released weights and the layer reference, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. Layer 0's first norm on the 64 rows of one block: the input is coded/x.f32, the gains and signs are the model's, the expected codes are the PC model's
(Row.Arithmetic.ps1) in the matrix unit's order. The tolerance was set before the first run: against the reference's codes (coded/n1-turned.i8, double precision) no code
differs by more than 1 and at most 1 % differ; the chip has to give the PC model's codes and two words a row to the bit.
.EXAMPLE
./experiments/ring-stream/New-RowFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/row
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out,
    [string]$Faculties, [ValidateRange(0, 1)][int]$Block = 0,
    # 2: the second norm, stage 5's input codes: coded/x1.f32, the post-attention gains, against coded/n2-turned.i8
    [ValidateSet(1, 2)][int]$Norm = 1)
$in, $weight, $turned = $Norm -eq 1 ? ('x', 'input_layernorm', 'n1-turned') : ('x1', 'post_attention_layernorm', 'n2-turned')
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
$dll = "$Out/RowPlain-$((Get-FileHash "$PSScriptRoot/Row.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Row.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName RowPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('RowPlain', $true)
$from = (Resolve-Path -LiteralPath "$Values/layer0/block$Block/coded").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
$gains = $file.Find("model.language_model.layers.0.$weight.weight"); $sign = $file.Find('signs.5120'); if (!$gains -or !$sign) { throw 'The weights have no norm or no signs.' }
[float[]]$g = $gains.Floats(0, 5120); [int[]]$s = $sign.Bytes(0, 5120).ForEach({ $_ -gt 127 ? -1 : 1 })
$rows = [IO.File]::ReadAllBytes("$from/$in.f32"); if ($rows.Length -ne 1310720) { throw "$in.f32 is not 64 rows of 5,120." }
$x = [float[]]::new(327680); [Buffer]::BlockCopy($rows, 0, $x, 0, 1310720); $file.Close()
$tables = $plain::Tables($g, $s); $codes = [byte[]]::new(327680); $found = [int[]]::new(128); $plain::Codes($x, $tables, 64, $codes, $found)
$reference = [IO.File]::ReadAllBytes("$from/$turned.i8"); $differ = 0; $most = 0; $expected = [byte[]]::new(327680)
for ($row = 0; $row -lt 64; $row++) {
    for ($k = 0; $k -lt 5120; $k += 32) {
        $at = 5120 * $row + $k; $to = 2048 * ($k -shr 5) + 32 * $row
        for ($i = 0; $i -lt 32; $i++) {
            $code = $codes[$at + $i]; $expected[$to + $i] = $code
            $by = [Math]::Abs(([int]$code - 128) - ((([int]$reference[$at + $i]) -bxor 128) - 128)); if ($by) { $differ++; if ($by -gt $most) { $most = $by } }
        }
    }
}
[string]::Format([Globalization.CultureInfo]::InvariantCulture, 'PC model against the reference: {0} of 327680 codes differ ({1:0.000} %), by at most {2}', $differ, (100.0 * $differ / 327680), $most)
if ($most -gt 1 -or $differ -gt 3276) { throw 'The PC model is outside the tolerance.' }
$words = [byte[]]::new(512); [Buffer]::BlockCopy($found, 0, $words, 0, 512)
[IO.File]::WriteAllBytes("$Out/row-in.bin", $rows); [IO.File]::WriteAllBytes("$Out/row-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/row-expected.bin", $expected); [IO.File]::WriteAllBytes("$Out/row-found.bin", $words)
"expected codes SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
