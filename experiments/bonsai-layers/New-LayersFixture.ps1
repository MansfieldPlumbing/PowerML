#requires -Version 7.4
<#
.SYNOPSIS
The files of one call over several of Bonsai 2.5 27B's layers: 128 rows from the text's beginning through layers -First to -First + -Many - 1, recurrent and full-attention ones as the model has them.
.DESCRIPTION
Writes check-in.bin, check-tables.bin, check-expected.bin and check-run.txt, as ../ring-stream/RingStream.Check.Host.ps1 reads them. What is expected is the reference's x behind the last layer; the host says how far off the call's is. The reference
needs layer -First's x, and x2 of the last layer or x of the one behind it. Everything that makes them is compiled by PSC (Use-LayersFixtures.ps1).
.EXAMPLE
./experiments/bonsai-layers/New-LayersFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 63)][int]$First = 0, [ValidateRange(1, 8)][int]$Many = 4, [ValidateRange(0, 8)][int]$Ahead, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/Use-LayersFixtures.ps1" -Psc $Psc; if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-layers/$First-$Many" }; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
"${Out}: " + [LayersFixture]::Make((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, (Resolve-Path -LiteralPath $Values).Path, $Out, $First, $Many, $Ahead, $Threads)
