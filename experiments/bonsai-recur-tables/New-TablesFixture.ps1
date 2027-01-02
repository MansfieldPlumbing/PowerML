#requires -Version 7.4
<#
.SYNOPSIS
What a call for one of Bonsai 2.5 27B's recurrent layers is given, for 64 or 128 rows: x, the filter's three rows from before, the 48 tables, and the small tables and weights, which stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin, check-run.txt and check-expected.bin, as ../ring-stream/RingStream.Check.Host.ps1 reads them. Everything that makes them is compiled by PSC (Use-RecurrentFixtures.ps1); a fixture takes 1 to 4 s.
The rows are the reference's two blocks by turns (../bonsai-layer-reference), from the text's beginning. The switches choose the call as New-TablesLibrary.ps1's do. Without one and with -OutProj the answer is the committed digests; with the others it is
exact arithmetic's, and the host says how far off the phone's is. -Ahead: tiles to keep ready, 4 if not given.
-Timed asks for no digests, so that the call's ticks are the work's own. The digests' calls are then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 2 -Layer
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 62)][int]$Number = 0, [ValidateRange(1, 2)][int]$RowGroups = 1, [ValidateRange(0, 8)][int]$Ahead = 0, [switch]$Timed, [switch]$Recurrence, [switch]$OutProj, [switch]$Half, [switch]$Layer, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/Use-RecurrentFixtures.ps1" -Psc $Psc; $part = $Layer ? 'layer' : $Half ? 'half' : $OutProj ? 'out' : $Recurrence ? 'recur' : 'tables'
if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-recur-tables/$part-layer$Number-$RowGroups$($Ahead ? "-ahead$Ahead" : '')$($Timed ? '-timed' : '')" }; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
"${Out}: " + [RecurrentFixture]::Make((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, (Resolve-Path -LiteralPath $Values).Path, $Out, $PSScriptRoot, $Number, $RowGroups, $part, $Ahead, [bool]$Timed, $false, $Threads)
