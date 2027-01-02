#requires -Version 7.4
<#
.SYNOPSIS
What the feed-forward half's line is given for one of Bonsai 2.5 27B's 64 layers and 64, 128 or 192 rows: x1, and the small tables and weights, which stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (Line.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1 reads them. Everything that makes them is compiled by PSC
(../bonsai-attention/Use-BonsaiFixtures.ps1); a fixture takes 2 to 3 s. The rows are the reference's two blocks by turns (../bonsai-layer-reference). -Deep only chooses the library whose name goes into check-run.txt. -Turn too, and its digests come from Turn.Expected.csv. -Ahead: tiles to keep ready.
-Timed asks for no digests, so that the call's ticks are the half's own: it is then held against zeros, which says nothing about the answer. -Clock is for New-FeedLibrary.ps1 -Clock. -Line stands for what is now the only form.
.EXAMPLE
./experiments/bonsai-feed/New-FeedFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 2 -Deep
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 63)][int]$Layer = 3, [ValidateRange(1, 3)][int]$RowGroups = 1, [switch]$Line, [switch]$Deep, [switch]$Turn, [switch]$Clock, [ValidateRange(0, 8)][int]$Ahead = 0, [switch]$Timed, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; if ($Clock) { $RowGroups = 2; $Deep = $true; $Timed = $true }; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc
if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-feed/layer$Layer-$RowGroups$($Clock ? '-clock' : $Turn ? '-turn' : $Deep ? '-deep' : '-line')$($Ahead ? "-ahead$Ahead" : '')$($Timed ? '-timed' : '')" }; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
"${Out}: " + [BonsaiFixture]::Feed((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, (Resolve-Path -LiteralPath $Values).Path, $Out, "$PSScriptRoot/$($Turn ? 'Turn' : 'Line').Expected.csv", $Layer, $RowGroups, ($Turn ? 'turn' : $Deep ? 'deep' : ''), $Ahead, [bool]$Timed, $Threads)
if ($Clock) { [IO.File]::WriteAllText("$Out/check-run.txt", [IO.File]::ReadAllText("$Out/check-run.txt").Replace('deeplinetwo', 'feedclock')) }
