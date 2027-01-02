#requires -Version 7.7
<#
.SYNOPSIS
../bonsai-attention/New-AttentionCallFixture.ps1's folder, named for the library with the edge timers (attnedge). Same input, weights and expected digests.
.EXAMPLE
./experiments/bonsai-column-first/New-EdgeFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Timed
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [ValidateRange(0, 1)][int]$Block = 0, [switch]$Timed)
$ErrorActionPreference = 'Stop'
$said = & "$PSScriptRoot/../bonsai-attention/New-AttentionCallFixture.ps1" -Weights $Weights -Values $Values -Psc $Psc -Block $Block -Timed:$Timed
$folder = ($said -split ': attncall;')[0]; $run = "$folder/check-run.txt"; [IO.File]::WriteAllText($run, ([IO.File]::ReadAllText($run) -replace '^attncall ', 'attnedge ')); $said
