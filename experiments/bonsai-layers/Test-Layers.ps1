#requires -Version 7.4
<#
.SYNOPSIS
Runs several of Bonsai 2.5 27B's layers back to back in one call in QEMU, and holds x behind each layer that the reference has against exact arithmetic.
.DESCRIPTION
What PSC's transfer/hexagon-kernels/bonsai/Layers.Program.ps1 makes, with stand-ins for the matrix unit, the copies and QuRT. Limits: 3 % relative RMS, no number off by more than 10 % of its row's largest. A layer takes one to two minutes.
-Keep: a file for x behind the last layer, and -From: such a file in place of the reference's x, so that the layers behind go on from what the ones before made. Then the error of all of them adds up in what is held against the reference.
-Turn: the feed-forward halves have their transform on the matrix unit.
.EXAMPLE
./experiments/bonsai-layers/Test-Layers.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Many 4
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(0, 63)][int]$First = 0, [ValidateRange(1, 8)][int]$Many = 4, [switch]$Turn, [string]$From, [string]$Keep, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-layers/test-$PID").FullName
try { & "$PSScriptRoot/New-LayersFixture.ps1" -Weights $Weights -Values $Values -Psc $Psc -Out $out -First $First -Many $Many -Threads $Threads; if ($From) { $x = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $From).Path); $in = [IO.File]::ReadAllBytes("$out/check-in.bin"); if ($x.Length -ne [LayersCall]::XBytes) { throw "$From isn't x for 128 rows." }; $x.CopyTo($in, 0); [IO.File]::WriteAllBytes("$out/check-in.bin", $in); "x from $From" }; $check = [LayersCheck]::new((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, (Resolve-Path -LiteralPath $Values).Path); $check.Qemu = $Qemu; $check.Turned = $Turn; $check.Call($out); if ($Keep) { $x = [byte[]]::new([LayersCall]::XBytes); [Array]::Copy($check.All, [LayersCall]::XAt, $x, 0, $x.Length); [IO.File]::WriteAllBytes($Keep, $x) }; $check.Said } finally { Remove-Item -LiteralPath $out -Recurse }
'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
