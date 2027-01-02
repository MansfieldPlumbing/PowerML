#requires -Version 7.4
<#
.SYNOPSIS
Writes the folder that times the matrix unit with 32 and with 64 outputs a pass (New-DeepLibrary.ps1), for Invoke-RingStream.ps1 -Check. No phone.
.DESCRIPTION
Experiment only. 128 rows of made-up codes, 5,120 inputs each, and four pairs of tiles of 32 outputs, whose weights look like Bonsai's: -1, 0 and 1 times an odd number up to 127 for each output and 128 inputs. Every form does the
same products and has to give the same bytes; they differ in how the weights and codes stand. -Form
  today   32 outputs a pass, weight.sm, what the line does (../bonsai-feed)
  single  64 outputs a pass, activation.ub:single and weight.b:deep, what the Kokoro generator does
  cm      64 outputs a pass, activation.ub:cm and weight.b:deep: the codes as today, the weights in two's complement
  sm      64 outputs a pass, activation.ub:cm and weight.sm with the bit that makes weight.b :deep. That word is a guess from the pattern of the others; run it last
.EXAMPLE
./experiments/ring-stream/New-DeepFixture.ps1 -PscPath <PSC.ps1> -Form single
#>
param([Parameter(Mandatory)][string]$PscPath, [ValidateSet('today', 'single', 'cm', 'sm')][string]$Form = 'today', [string]$Out, [int]$Pairs = 800)
$ErrorActionPreference = 'Stop'; if (!$Out) { $Out = "$PSScriptRoot/../../build/ring-stream/deep-$Form" }; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$(Split-Path $Out)/DeepPlain-$((Get-FileHash "$PSScriptRoot/Deep.Arithmetic.ps1").Hash.Substring(0, 12)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode Compile -SourcePath "$PSScriptRoot/Deep.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName DeepPlain }
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('DeepPlain', $true); $random = [Random]::new(20270102); $acts = [byte[]]::new(655360); $random.NextBytes($acts); $w = [sbyte[]]::new(256 * 5120); $some = [byte[]]::new($w.Length); $random.NextBytes($some)
# rows 60 to 63 of each 64 are 255 throughout, and the first two outputs of each tile are all 127 and all -127
for ($t = 1920; $t -lt $acts.Length; $t += 2048) { [Array]::Fill($acts, [byte]255, $t, 128) }
for ($n = 0; $n -lt $w.Length; $n++) { if ($n % 128 -eq 0) { $part = 2 * $random.Next(64) + 1 }; $o = [Math]::Floor($n / 5120) % 32; $w[$n] = [sbyte]($o -eq 0 ? 127 : $o -eq 1 ? -127 : $part * ($some[$n] % 3 - 1)) }
$in = [byte[]]::new($acts.Length + 128); if ($Form -eq 'single') { $plain::Turn($acts, $in) } else { $acts.CopyTo($in, 0) }; $number = [array]::IndexOf(@('today', 'single', 'cm', 'sm'), $Form); [BitConverter]::GetBytes([int]$number).CopyTo($in, 655360); [BitConverter]::GetBytes($Pairs).CopyTo($in, 655364)
$tables = [byte[]]::new(2048 + 1310720); foreach ($p in 0..2) { for ($o = 0; $o -lt 32; $o++) { [BitConverter]::GetBytes([uint32]((20 - 8 * $p) -shl 10)).CopyTo($tables, 256 * $p + 4 * $o) } }; $plain::Weights($w, ($number -gt 0), ($number -in 1, 2), $tables, 2048)
$expected = [byte[]]::new(98304); $plain::Planes($w, $acts, 2, $expected)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected); [IO.File]::WriteAllText("$Out/check-run.txt", "deep $($in.Length) $($tables.Length) $(4096 + $expected.Length)")
"$Form, $Pairs pairs of tiles by 128 rows: expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
