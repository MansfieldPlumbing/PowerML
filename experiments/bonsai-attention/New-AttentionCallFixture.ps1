#requires -Version 7.4
<#
.SYNOPSIS
What the one-call attention layer is given for one of Bonsai 2.5 27B's 16 full attention layers and one block of 64 rows: x and the positions' angles, and the small tables, weights and cache that stay mapped. With -Line for the attention half
as a line, 128 rows, both of the reference's blocks one behind the other.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (AttentionCall.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1 reads them. Everything that makes them is compiled by PSC
(Use-BonsaiFixtures.ps1); a fixture takes 1 to 3 s. The weights are the ones of the checkpoint, in the order in which the program uses them, each once; the cache behind them has room for -Positions positions.
-Past: how many positions came before, kept here from the reference's numbers and not by the chip's kernels, its two blocks by turns. So a phone run needs nothing else.
-ValueBits keeps this layer's values with another number of bits behind the point than it has of its own. -Beside lays other attention layers in front, each with its own weights and room for its own cache. -Ahead, for the line: tiles to keep ready; -Deep: its form with 64 outputs a pass; -Whole: the whole layer behind it in the same call; -Turn: that with the transform on the matrix unit.
-Timed asks for no digests, so that the call's ticks are the layer's own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Block 0
.EXAMPLE
./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Line -Past 1920 -Positions 2048
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int]$Layer = 3, [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int[]]$Beside = @(), [ValidateRange(0, 1)][int]$Block = 0, [ValidateRange(0, 32704)][int]$Past = 64 * $Block, [switch]$Half, [switch]$Feed, [switch]$Line, [switch]$Whole, [switch]$Deep, [switch]$Turn, [ValidateRange(0, 8)][int]$Ahead, [switch]$Timed, [ValidateRange(0, 12)][int]$ValueBits, [ValidateRange(128, 32768)][int]$Positions = 512, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/Use-BonsaiFixtures.ps1" -Psc $Psc; $part = $Line ? ($Whole ? 'layer' : 'line') : $Feed ? 'feed' : $Half ? 'half' : 'whole'
if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-attention/call-$($Layer -eq 3 ? '' : "layer$Layer-")$($Beside ? "beside$($Beside -join '-')-" : '')$part-$Block$($Past -eq 64 * $Block ? '' : "-$Past")$($ValueBits ? "-bits$ValueBits" : '')$($Ahead ? "-ahead$Ahead" : '')$($Turn ? '-turn' : $Deep ? '-deep' : '')$($Timed ? '-timed' : '')" }
$Out = (New-Item -ItemType Directory -Force -Path $Out).FullName; $file = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path
"${Out}: " + [BonsaiFixture]::Attention($file, (Resolve-Path -LiteralPath $Values).Path, $Out, "$PSScriptRoot/$($Turn ? 'AttentionTurn' : 'AttentionCall').Expected.csv", $Layer, $Beside, $Block, $Past, $part, $Ahead, [bool]$Timed, $ValueBits, $Positions, $Threads)
if ($Turn) { [IO.File]::WriteAllText("$Out/check-run.txt", [IO.File]::ReadAllText("$Out/check-run.txt").Replace('attnlayer', 'turnattnlayer')) } elseif ($Deep) { [IO.File]::WriteAllText("$Out/check-run.txt", [IO.File]::ReadAllText("$Out/check-run.txt").Replace('attnl', 'deepattnl')) }
