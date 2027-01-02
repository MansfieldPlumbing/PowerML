#requires -Version 7.4
<#
.SYNOPSIS
Writes the one file that a stretch of Bonsai 2.5 27B's layers is given on the phone: layers -First to -First + -Many - 1, from the checkpoint, with room for -Positions positions.
.DESCRIPTION
The table of PSC's transfer/hexagon-kernels/bonsai/Layers.Program.ps1, each layer's weights in its own program's order, and behind them room for its state, which a call at the beginning of a text fills itself. About 102 MB a layer. Three stretches hold
the whole model on the phone: 0 to 19, 20 to 43 and 44 to 63, because one process on its chip sees less than 4 GB. The file is mapped as it is, 4,096 bytes behind the mapping's beginning. Compiled by PSC (Use-LayersFixtures.ps1); about 3 s a layer.
-InputOut also writes the call's input without its x: 2,621,440 bytes of zeros, the words, and the angles of 128 positions from -Past on.
.EXAMPLE
./experiments/bonsai-layers/New-LayersFile.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1 -Out build/bonsai-layers/stretch-20-43.bin -First 20 -Many 24 -Positions 2048
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][ValidateRange(0, 63)][int]$First, [Parameter(Mandatory)][ValidateRange(1, 32)][int]$Many, [ValidateRange(128, 32768)][int]$Positions = 2048,
    [ValidateRange(0, 8)][int]$Ahead, [string]$InputOut, [ValidateRange(0, 32640)][int]$Past, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; if ($First + $Many -gt 64) { throw 'There are 64 layers.' }; $null = & "$PSScriptRoot/Use-LayersFixtures.ps1" -Psc $Psc; $null = New-Item -ItemType Directory -Force -Path (Split-Path ([IO.Path]::GetFullPath($Out, $PWD.ProviderPath))); $clock = [Diagnostics.Stopwatch]::StartNew()
$Out = [IO.Path]::GetFullPath($Out, $PWD.ProviderPath); [LayersFile]::Write((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, $Out, $First, $Many, $Positions, $Ahead, $Threads)
if ($InputOut) { [IO.File]::WriteAllBytes([IO.Path]::GetFullPath($InputOut, $PWD.ProviderPath), [LayersFile]::Input($Past, $false)) }
"layers $First to $($First + $Many - 1): $((Get-Item -LiteralPath $Out).Length) bytes, output $([LayersFile]::OutputBytes($First, $Many)), $([int]$clock.Elapsed.TotalSeconds) s, SHA-256 $((Get-FileHash -LiteralPath $Out).Hash)"
