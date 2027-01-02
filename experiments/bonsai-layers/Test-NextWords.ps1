#requires -Version 7.4
<#
.SYNOPSIS
Holds the next words that follow from x behind layer 63 (-X, 2,621,440 bytes, as Test-Layers.ps1 -Keep writes it or a phone's output has it from byte 16,384 on) against those of the double-precision reference, at each of 128 positions.
.DESCRIPTION
The end of the model is exact arithmetic for both, so what differs comes from the layers. The same word as the reference's is asked for behind the last row, where the reference's first is more than 0.25 ahead of its second; the rest is said.
Compiled by PSC (New-FixtureAssembly.ps1). It needs 4 GB of memory.
.EXAMPLE
./experiments/bonsai-layers/Test-NextWords.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -X build/bonsai-layers/x64.bin
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$X, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $experiments = Split-Path $PSScriptRoot; $programs = "$(Split-Path (Resolve-Path -LiteralPath $Psc).Path)/transfer/hexagon-kernels/bonsai"
$plain = "$experiments/bonsai-layer-reference/Layer.Arithmetic.ps1", "$experiments/bonsai-attention/Attention.Arithmetic.ps1", "$experiments/bonsai-attention/AttentionCall.Arithmetic.ps1"
$null = & "$programs/New-FixtureAssembly.ps1" -Psc $Psc -Plain $plain -Name NextWords -Source "$programs/Layers.Words.ps1" -OutputDirectory "$experiments/../build/bonsai-programs"
$bytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $X).Path); if ($bytes.Length -ne 2621440) { throw "$X isn't x for 128 rows." }
$words = [NextWords]::new((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, $Threads); try { $words.Hold($bytes, (Resolve-Path -LiteralPath $Values).Path); $words.Said } finally { $words.Close() }
