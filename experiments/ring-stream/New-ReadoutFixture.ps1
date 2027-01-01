#requires -Version 7.4
<#
.SYNOPSIS
Writes the six folders of the readout probe, one a form of New-ReadoutLibrary.ps1, for Invoke-RingStream.ps1 -Check. No phone.
.DESCRIPTION
Experiment only. Made-up activations (bytes) and 2-bit weights (only 0, 1 and -1, as Bonsai's), from a fixed seed. The expected bytes are
Readout.Arithmetic.ps1's, compiled by PSC.
.EXAMPLE
./experiments/ring-stream/New-ReadoutFixture.ps1 -PscPath <PSC.ps1> -Out build/ring-stream/readout
#>
param([Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$Out/ReadoutPlain-$((Get-FileHash "$PSScriptRoot/Readout.Arithmetic.ps1").Hash.Substring(0, 12)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Readout.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName ReadoutPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('ReadoutPlain', $true)
[int]$tiles = 8; [int]$tileWeights = 40960; [int]$planeBytes = 163840 * $tiles
$random = [Random]::new(20270101); $acts = [byte[]]::new(327680); $random.NextBytes($acts)
$weights = [byte[]]::new($tiles * $tileWeights); $random.NextBytes($weights)
# a code of 10 (-2) becomes 00
for ($i = 0; $i -lt $weights.Length; $i++) { $b = [int]$weights[$i]; foreach ($s in 0, 2, 4, 6) { if ((($b -shr $s) -band 3) -eq 2) { $b = $b -band (-bnot (3 -shl $s)) } }; $weights[$i] = [byte]($b -band 255) }
[long]$tablesBytes = 8192 + $weights.Length + $planeBytes
foreach ($form in 0..5) {
    $name = ('today', 'noclear', 'onetable', 'oneplane', 'noreadout', 'turns')[$form]
    $tables = [byte[]]::new($tablesBytes)
    [BitConverter]::GetBytes($form).CopyTo($tables, 0)
    # column tables: table p is 32 scales of 2^(e - 24) as half precision words, then 32 offsets of 0. Table 0 gives the low byte, table 1 the next.
    $p = 0; foreach ($e in 24, 16) { for ($c = 0; $c -lt 32; $c++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($tables, 4096 + 256 * $p + 4 * $c) }; $p++ }
    [Array]::Copy($weights, 0, $tables, 8192, $weights.Length)
    $expected = $plain::Expected($acts, $weights, $tiles, $form)
    $to = "$Out/$name"; $null = New-Item -ItemType Directory -Force -Path $to
    [IO.File]::WriteAllBytes("$to/check-in.bin", $acts); [IO.File]::WriteAllBytes("$to/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected)
    [IO.File]::WriteAllText("$to/check-run.txt", "readout $($acts.Length) $($tables.Length) $(4096 + $planeBytes)")
    "$name`: form $form, expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
}
