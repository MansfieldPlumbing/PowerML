#requires -Version 7.4
<#
.SYNOPSIS
Writes the folder that asks what the matrix unit does with half precision numbers (New-HalfproductLibrary.ps1), for Invoke-RingStream.ps1 -Check. No phone.
.DESCRIPTION
Experiment only. What is expected is a guess: the sum of all products without any rounding, then the nearest half precision number, ties to even. Wrong bytes are therefore an answer and not a failure: the host script says for each of
the 16 sets how many numbers are off by 1, by 2 and by more units in the last place, and shows some. The sets: 0 to 3 ordinary numbers; 4, 5 rows of length 1 by weights from 0.0001 to 30, like a recurrence's keys and table; 6, 7 halves
that nearly cancel; 8 tiny numbers; 9 sums that pass the largest number; 10, 11 sums that lie in the middle of two numbers; 12 to 15 numbers of every size from 2^-14 to 2^7.
-Tiles: how many tiles of 32 inputs a sum has, 4 or 64. Time is for -Times rounds of 16 sets.
.EXAMPLE
./experiments/ring-stream/New-HalfproductFixture.ps1 -PscPath <PSC.ps1> -Tiles 4
#>
param([Parameter(Mandatory)][string]$PscPath, [ValidateSet(4, 64)][int]$Tiles = 4, [string]$Out, [int]$Times = 4000)
$ErrorActionPreference = 'Stop'; if (!$Out) { $Out = "$PSScriptRoot/../../build/ring-stream/halfproduct-$Tiles" }; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$(Split-Path $Out)/HalfproductPlain-$((Get-FileHash "$PSScriptRoot/Halfproduct.Arithmetic.ps1").Hash.Substring(0, 12)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode Compile -SourcePath "$PSScriptRoot/Halfproduct.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName HalfproductPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('HalfproductPlain', $true); $random = [Random]::new(20270102); $count = 1024 * $Tiles; $inputs = 32 * $Tiles; if ($Tiles -eq 64) { $Times = [int]($Times / 16) }
$rows = [byte[]]::new(2097152 + 128); $tables = [byte[]]::new(2048 + 2097152); $expected = [byte[]]::new(32768); for ($o = 0; $o -lt 32; $o++) { [BitConverter]::GetBytes([int]0x3C00).CopyTo($tables, 4 * $o) }
for ($set = 0; $set -lt 16; $set++) {
    # number n: tile, row or input, column
    $a = [double[]]::new($count); $w = [double[]]::new($count)
    for ($n = 0; $n -lt $count; $n++) {
        $u = 2 * $random.NextDouble() - 1; $v = 2 * $random.NextDouble() - 1; $tile = $n -shr 10; $r = ($n -shr 5) -band 31; $c = $n -band 31
        $a[$n], $w[$n] = switch ($set) {
            { $_ -lt 4 } { $u; $v; break } { $_ -lt 6 } { $u * 1.73 / [Math]::Sqrt($inputs); [Math]::Sign($v) * [Math]::Pow(10, 5.5 * [Math]::Abs($v) - 4); break }
            { $_ -lt 8 } { if ($tile -ge $Tiles / 2) { $a[$n - $count / 2] * 1.0; -$w[$n - $count / 2] * (1 + 0.002 * $v) } else { $u; $v }; break } 8 { $u * 0.001; $v * 0.001; break } 9 { $u * 300 + 100; $v * 300 + 100; break }
            { $_ -lt 12 } { $tile ? 0.0 : $c -eq 0 ? 1.0 : $c -eq 1 ? 0.00048828125 * (1 + 2 * ($r -band 1)) * ($r -band 2 ? 1 : -1) * ($set -eq 11 ? 1 + $r / 1024 : 1) : 0.0; $tile ? 0.0 : $r -eq 0 ? 1 + $c / 1024 : $r -eq 1 ? 1.0 : 0.0; break }
            default { [Math]::Sign($u) * [Math]::Pow(2, 21 * [Math]::Abs($u) - 14); [Math]::Sign($v) * [Math]::Pow(2, 21 * [Math]::Abs($v) - 14) }
        }
    }
    $at = 2048 * $Tiles * $set; $plain::Put($a, $rows, $at); $plain::Put($w, $tables, 2048 + $at); $plain::Product($rows, $at, $tables, 2048 + $at, $Tiles, $expected, 2048 * $set)
}
[BitConverter]::GetBytes($Tiles).CopyTo($rows, 2097152); [BitConverter]::GetBytes($Times).CopyTo($rows, 2097156)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $rows); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected); [IO.File]::WriteAllText("$Out/check-run.txt", "halfproduct $($rows.Length) $($tables.Length) $(4096 + $expected.Length)")
"$Tiles tiles a sum, $Times rounds of 16 sums by 32 rows by 32 outputs: expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
