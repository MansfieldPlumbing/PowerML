#requires -Version 7.7
[CmdletBinding()]
param([Parameter(Mandatory)][string]$CodecAssembly)
$ErrorActionPreference = 'Stop'
$null = [Reflection.Assembly]::LoadFrom([IO.Path]::GetFullPath($CodecAssembly))
$raw = [byte[]]::new(28)
for ($i = 0; $i -lt 26; $i++) { $raw[$i] = 85 }
$raw[26] = 0; $raw[27] = 60
$weights = [byte[]]::new(32); $scales = [byte[]]::new(2); $biases = [byte[]]::new(2)
[BonsaiPtqCodec]::Decode($raw, $weights, $scales, $biases)
$expected = [byte[]]::new(32)
for ($i = 4; $i -lt 20; $i++) { $expected[$i] = 170 }
for ($i = 22; $i -lt 30; $i++) { $expected[$i] = 170 }
$expected[30] = 160; $expected[31] = 170
for ($i = 0; $i -lt 32; $i++) { if ($weights[$i] -ne $expected[$i]) { throw 'Known packed codes differ.' } }
if ($scales[0] -ne 0 -or $scales[1] -ne 60 -or $biases[0] -ne 0 -or $biases[1] -ne 188) { throw 'Known scale or bias differs.' }
if ([BonsaiPtqCodec]::Verify($raw, $weights, $scales, $biases) -ne 128) { throw 'The verified coefficient count differs.' }
$weights[31] = 0
$rejected = $false
try { $null = [BonsaiPtqCodec]::Verify($raw, $weights, $scales, $biases) } catch { $rejected = $true }
if (!$rejected) { throw 'A corrupted coefficient was accepted.' }
$weights[31] = 170; $biases[0] = 1; $rejected = $false
try { $null = [BonsaiPtqCodec]::Verify($raw, $weights, $scales, $biases) } catch { $rejected = $true }
if (!$rejected) { throw 'A corrupted bias was accepted.' }
$raw[27] = 124; $rejected = $false
try { [BonsaiPtqCodec]::Decode($raw, $weights, $scales, $biases) } catch { $rejected = $true }
if (!$rejected) { throw 'A nonfinite scale was accepted.' }
[pscustomobject]@{ Passed = $true; KnownCoefficients = 128; CorruptionControls = 3 }
