#requires -Version 7.4
<#
.SYNOPSIS
Writes the folder that asks whether the matrix unit's output table can hold an output's real scale (New-TablescaleLibrary.ps1), for Invoke-RingStream.ps1 -Check. No phone.
.DESCRIPTION
Experiment only. Bonsai has a scale for each output and 128 inputs, which the vector threads multiply by today. If the unit's own table can do it, and the bytes it writes still join up, the threads only add.
40 sets of made-up rows and 2-bit weights from a fixed seed, with sums from -32,640 to 32,640 among them, and for each set and output a scale 1 + m / 1,024 with its own m. What is expected, the rule to be tested: with the
half precision word (e, m) and the bias b, the byte is bits 0 to 7 of (sum + b) x (1,024 + m) shifted right by 34 - e, rounded down. For m = 0 that is what every program here relies on.
Eight tables a set: e = 24, 16 and 8 (the product's 16 bits and its sign); 25 and 17; 30 (six bits lower); 24 and 16 again with a bias. Where it is wrong, the host script says for each table how often and shows some.
.EXAMPLE
./experiments/ring-stream/New-TablescaleFixture.ps1 -PscPath <PSC.ps1> -Out build/ring-stream/tablescale
#>
param([Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$Out/ReadoutPlain-$((Get-FileHash "$PSScriptRoot/Readout.Arithmetic.ps1").Hash.Substring(0, 12)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Readout.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName ReadoutPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('ReadoutPlain', $true)
$random = [Random]::new(20270102); $acts = [byte[]]::new(327680); $random.NextBytes($acts)
# rows with small numbers and with the largest: row r goes up to 4 r + 3, and the last four are 255 throughout
for ($i = 0; $i -lt $acts.Length; $i++) { $r = ($i % 2048) -shr 5; $acts[$i] = $r -ge 60 ? 255 : ($acts[$i] * (4 * $r + 4)) -shr 8 }
$weights = [byte[]]::new(40960); $random.NextBytes($weights)
for ($i = 0; $i -lt $weights.Length; $i++) { $b = [int]$weights[$i]; $low = $b -band 85; $high = ($b -shr 1) -band $low; $weights[$i] = [byte]((2 * $high) -bor $low) }
# sets 0 to 3: outputs 0 to 7 are all 1, outputs 8 to 15 all -1
for ($i = 0; $i -lt 4096; $i++) { $o = ($i % 128) -shr 2; if ($o -lt 8) { $weights[$i] = 85 } elseif ($o -lt 16) { $weights[$i] = 255 } }
# today's two bytes of every sum are the sum
$sums = $plain::Expected($acts, $weights, 1, 0); $tops = 24, 16, 8, 25, 17, 30, 24, 16
$tables = [byte[]]::new(4096 * 20 + 40960); $expected = [byte[]]::new(655360); [Array]::Copy($weights, 0, $tables, 81920, 40960)
for ($g = 0; $g -lt 40; $g++) {
    for ($o = 0; $o -lt 32; $o++) {
        [long]$m = $o -eq 0 ? 0 : $o -eq 1 ? 1023 : $random.Next(1024); [long]$b = $random.Next(-100000, 100000)
        for ($p = 0; $p -lt 8; $p++) {
            [long]$e = $tops[$p]; [long]$bias = $p -gt 5 ? $b : 0; $at = 2048 * $g + 256 * $p + 4 * $o
            [BitConverter]::GetBytes([uint32](($e -shl 10) -bor $m)).CopyTo($tables, $at); [BitConverter]::GetBytes([int]$bias).CopyTo($tables, $at + 128)
            for ($r = 0; $r -lt 64; $r++) { $k = 128 * ($r -shr 2) + 4 * $o + ($r -band 3); [long]$sum = [BitConverter]::ToInt16([byte[]]@($sums[4096 * $g + $k], $sums[4096 * $g + 2048 + $k]), 0); $expected[16384 * $g + 2048 * $p + $k] = [byte](((($sum + $bias) * (1024 + $m)) -shr (34 - $e)) -band 255) }
        }
    }
}
[IO.File]::WriteAllBytes("$Out/check-in.bin", $acts); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
[IO.File]::WriteAllText("$Out/check-run.txt", "tablescale $($acts.Length) $($tables.Length) $(4096 + $expected.Length)")
"expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
