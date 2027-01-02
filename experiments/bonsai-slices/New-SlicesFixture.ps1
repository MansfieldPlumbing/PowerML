#requires -Version 7.4
<#
.SYNOPSIS
What the feed-forward half with x in slices is given for one of Bonsai 2.5 27B's 64 layers and 256 rows: x1 in strips, and the small tables and weights in this program's order, which stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (Slices.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1 reads them. Compiled by PSC (../bonsai-attention/Use-BonsaiFixtures.ps1).
The rows are the reference's two blocks by turns (../bonsai-layer-reference). -Ahead: tiles to keep ready. -Timed asks for no digests, so that the call's ticks are the half's own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-slices/New-SlicesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 63)][int]$Layer = 3, [ValidateRange(1, 4)][int]$RowGroups = 4, [ValidateRange(0, 8)][int]$Ahead = 0, [switch]$Timed, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc
if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-slices/layer$Layer-$RowGroups$($Ahead ? "-ahead$Ahead" : '')$($Timed ? '-timed' : '')" }; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
"${Out}: " + [BonsaiFixture]::Slices((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, (Resolve-Path -LiteralPath $Values).Path, $Out, "$PSScriptRoot/Slices.Expected.csv", $Layer, $RowGroups, $Ahead, [bool]$Timed, $Threads)
