#requires -Version 7.7
<#
.SYNOPSIS
The files for New-ConvfourLibrary.ps1's runs: New-ConvFixture.ps1's with this library named in check-run.txt, and a second folder that tries the threads' meeting. No phone.
.DESCRIPTION
Experiment only. In <Out> the input, the tables and the expected words (the PC model's) are the ones the single-thread kernel is held against, byte for byte; only the
library's name and the bytes of its output (the threads' stacks stand behind the words) differ.

On that input every thread's channels reach the same largest exponent, so a thread that did not wait for the others would still give the right words. <Out>-peak is the
same but for one number in the last thread's channels, eight times the input's largest power of two: E is then that thread's alone, and the expected words are the PC
model's on that input.
.EXAMPLE
./experiments/ring-stream/New-ConvfourFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/convfour
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot/New-ConvFixture.ps1" @PSBoundParameters
$Out = (Resolve-Path -LiteralPath $Out).Path
[IO.File]::WriteAllText("$Out/check-run.txt", 'convfour 2744320 164352 5279872')

# ---- <Out>-peak
$peak = "$Out-peak"; $null = New-Item -ItemType Directory -Force -Path $peak
$model = "ConvPlain-$((Get-FileHash "$PSScriptRoot/Conv.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
$plain = [Reflection.Assembly]::LoadFrom("$Out/$model").GetType('ConvPlain', $true)
$rows = [IO.File]::ReadAllBytes("$Out/check-in.bin"); $tables = [IO.File]::ReadAllBytes("$Out/check-tables.bin")
$top = 0; for ($i = 0; $i -lt 2744320; $i += 4) { $e = ([BitConverter]::ToUInt32($rows, $i) -shr 23) -band 255; if ($e -gt $top) { $top = $e } }
# row 40 of the 67, the sixth channel of the last 32
[Array]::Copy([BitConverter]::GetBytes([uint32](($top + 3) -shl 23)), 0, $rows, 40960 * 40 + 40960 - 108, 4)
$x = [float[]]::new(686080); [Buffer]::BlockCopy($rows, 0, $x, 0, 2744320)
$taps = [int[]]::new(655360); $bent = [int[]]::new(655360); $exponent = $plain::Run($x, $tables, $taps, $bent)
if ($exponent -ne $top + 3) { throw "The raised number did not become the model's E." }
$words = [byte[]]::new(5243008); [Buffer]::BlockCopy($taps, 0, $words, 0, 2621440); [Buffer]::BlockCopy($bent, 0, $words, 2621440, 2621440); [BitConverter]::GetBytes([int]$exponent).CopyTo($words, 5242880)
[IO.File]::WriteAllBytes("$peak/check-in.bin", $rows); [IO.File]::WriteAllBytes("$peak/check-expected.bin", $words)
foreach ($name in 'check-tables.bin', 'check-run.txt', $model) { Copy-Item -LiteralPath "$Out/$name" -Destination "$peak/$name" -Force }
"peak: E=$exponent expected words SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($words)))"
