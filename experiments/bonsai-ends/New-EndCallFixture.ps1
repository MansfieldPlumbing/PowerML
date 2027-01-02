#requires -Version 7.4
<#
.SYNOPSIS
What the phone is given to run the end of Bonsai 2.5 27B in one call (New-EndCallLibrary.ps1), and what it has to give back.
.DESCRIPTION
Writes check-in.bin, check-tables.bin (339 MB: the output table in the order of use), check-run.txt and check-expected.bin, as ../ring-stream/RingStream.Check.Host.ps1 reads them. Everything that makes them is compiled by PSC
(../bonsai-attention/Use-BonsaiFixtures.ps1); a fixture takes 4 to 6 s. The rows are the last ones of what layer 3 gives in the layer reference, so that no whole model has to run on the PC first: the words that come out mean nothing, and every
step is the same. The expected bytes are EndCall.Expected.csv's, from QEMU; Test-EndCall.ps1 holds them against exact arithmetic. -Made needs no model: weights and a row made up from fixed numbers in the real sizes, for phones far from the
weights. -Timed asks for no digests, so that the ticks are the call's own; the lists are still compared.
.EXAMPLE
./experiments/bonsai-ends/New-EndCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Rows 4
.EXAMPLE
./experiments/bonsai-ends/New-EndCallFixture.ps1 -Made -Psc ../PSC/PSC.ps1
#>
param([string]$Weights, [string]$Values, [Parameter(Mandatory)][string]$Psc, [switch]$Made, [string]$Out, [ValidateSet(1, 4)][int]$Rows = 4, [switch]$Timed, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc
$model = ''; $from = ''; $many = 0; if (!$Made) { $model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path; $from = (Resolve-Path -LiteralPath $Values).Path; $many = $Rows }
if (!$Out) { $Out = "$PSScriptRoot/../../build/bonsai-ends/end-$($Made ? 'made' : $Rows)$($Timed ? '-timed' : '')" }; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
"${Out}: " + [EndFixture]::Write($model, $from, $Out, "$PSScriptRoot/EndCall.Expected.csv", $many, [bool]$Timed, $Threads)
