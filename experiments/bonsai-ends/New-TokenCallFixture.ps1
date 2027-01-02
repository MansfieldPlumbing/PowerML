#requires -Version 7.4
<#
.SYNOPSIS
What the phone is given to take tokens' rows out of Bonsai 2.5 27B's embedding in one call (New-TokenCallLibrary.ps1), and what it has to give back.
.DESCRIPTION
Writes check-in.bin, check-tables.bin (286 MB: all 248,320 rows in the chip's packing), check-run.txt and check-expected.bin, as ../ring-stream/RingStream.Check.Host.ps1 reads them, in about 3 s, with what PSC compiled of it
(../bonsai-attention/Use-BonsaiFixtures.ps1). The tokens come from all over the table, its first and its last among them. The expected bytes are the exact x, each number rounded once to parts of 2^-20; they never come from the program.
.EXAMPLE
./experiments/bonsai-ends/New-TokenCallFixture.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(1, 128)][int]$Rows = 128, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc; if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-ends/tokens-$Rows" }; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
"${Out}: " + [TokenFixture]::Write((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, $Out, $Rows, $Threads)
