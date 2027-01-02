#requires -Version 7.7
<#
.SYNOPSIS
The -Check folder of a joined call of New-ChainLibrary.ps1, from the two parts' fixtures and their PC models. No phone.
.DESCRIPTION
Experiment only. -First is the first part's -Check folder (New-RecallFixture.ps1 or New-JoinFixture.ps1); its expected words are the second part's input. -Second gives
the second part's tables (New-TurnFixture.ps1's check-tables.bin, or New-RowFixture.ps1 -Norm 2's row-tables.bin). The chip has to give the PC models' words to the bit.
.EXAMPLE
./experiments/ring-stream/New-ChainFixture.ps1 -Which joinrow -First build/ring-stream/join -Second build/ring-stream/row-norm2 -PscPath <PSC.ps1> -Out build/ring-stream/joinrow
#>
param([Parameter(Mandatory)][ValidateSet('recallturn', 'joinrow')][string]$Which, [Parameter(Mandatory)][string]$First, [Parameter(Mandatory)][string]$Second,
    [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$First = (Resolve-Path -LiteralPath $First).Path; $Second = (Resolve-Path -LiteralPath $Second).Path
$kind, $source = $Which -eq 'recallturn' ? ('TurnPlain', 'Turn.Arithmetic.ps1') : ('RowPlain', 'Row.Arithmetic.ps1')
$dll = "$Out/$kind-$((Get-FileHash "$PSScriptRoot/$source").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/$source" -OutputPath $dll -Deterministic -ClassName $kind }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType($kind, $true)
$given = [IO.File]::ReadAllBytes("$First/check-expected.bin")
if ($Which -eq 'recallturn') {
    [int]$width = 6144; $x = [int[]]::new(393216); [Buffer]::BlockCopy($given, 0, $x, 0, 1572864)
    $extra = [IO.File]::ReadAllBytes("$Second/check-tables.bin"); $signs = [int[]]::new(6144); [Buffer]::BlockCopy($extra, 0, $signs, 0, 24576)
    $codes = [byte[]]::new(393216); $found = [int[]]::new(128); $plain::Codes($x, $signs, 64, 6144, $codes, $found)
    $tables = [byte[]]::new(26624); $firstTables = [IO.File]::ReadAllBytes("$First/check-tables.bin"); $firstTables.CopyTo($tables, 0); $extra.CopyTo($tables, 2048); $firstOutput = 4718592
} else {
    [int]$width = 5120; $x = [float[]]::new(327680); [Buffer]::BlockCopy($given, 1310720, $x, 0, 1310720)
    $tables = [IO.File]::ReadAllBytes("$Second/row-tables.bin"); $codes = [byte[]]::new(327680); $found = [int[]]::new(128); $plain::Codes($x, $tables, 64, $codes, $found); $firstOutput = 2621696
}
if ($given.Length -ne $firstOutput) { throw "$First is not the first part's fixture." }
$order = [byte[]]::new($codes.Length)
for ($row = 0; $row -lt 64; $row++) { for ($k = 0; $k -lt $width; $k += 32) { [Array]::Copy($codes, $width * $row + $k, $order, 2048 * ($k -shr 5) + 32 * $row, 32) } }
$expected = [byte[]]::new($firstOutput + 4096 + $order.Length + 512); $given.CopyTo($expected, 0); $order.CopyTo($expected, $firstOutput + 4096); [Buffer]::BlockCopy($found, 0, $expected, $firstOutput + 4096 + $order.Length, 512)
$in = [IO.File]::ReadAllBytes("$First/check-in.bin")
$outBytes = $Which -eq 'recallturn' ? 5251072 : 3002752
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
[IO.File]::WriteAllText("$Out/check-run.txt", "$Which $($in.Length) $($tables.Length) $outBytes")
"$Which`: input $($in.Length), tables $($tables.Length), expected $($expected.Length) bytes, SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"