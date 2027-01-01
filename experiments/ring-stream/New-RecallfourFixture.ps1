#requires -Version 7.7
<#
.SYNOPSIS
The files for New-RecallfourLibrary.ps1's run: New-RecallFixture.ps1's, with this library named in check-run.txt. No phone.
.DESCRIPTION
Experiment only. The input, the tables and the expected words (the PC model's) are the ones the single-thread kernel is held against, byte for byte; only the library's
name and the bytes of its output (the threads' stacks stand behind the tables) differ.
.EXAMPLE
./experiments/ring-stream/New-RecallfourFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/recallfour
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot/New-RecallFixture.ps1" @PSBoundParameters
$Out = (Resolve-Path -LiteralPath $Out).Path
[IO.File]::WriteAllText("$Out/check-run.txt", 'recallfour 7364608 1536 4755456')
