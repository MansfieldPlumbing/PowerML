#requires -Version 7.7
<#
.SYNOPSIS
What the phone is given to run the end of Bonsai 2.5 27B in one call (New-EndCallLibrary.ps1), and what it has to give back.
.DESCRIPTION
Writes check-in.bin, check-tables.bin (339 MB: the output table in the order of use), check-run.txt and check-expected.bin, as ../ring-stream/RingStream.Check.Host.ps1 reads them. The rows are the last ones
of what layer 3 gives in the layer reference, so that no whole model has to run on the PC first: the words that come out mean nothing, and every step is the same. The expected digests and lists are
EndCall.Expected.csv's, from QEMU; Test-Ends.ps1 -Case phone holds them against exact sums. -Made needs no model: weights and a row made up from fixed numbers in the real sizes, for phones far from the weights. -Timed asks for no digests, so that the ticks are the call's own; the lists are still compared.
.EXAMPLE
./experiments/bonsai-ends/New-EndCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Rows 4
.EXAMPLE
./experiments/bonsai-ends/New-EndCallFixture.ps1 -Made -Psc ../PSC/PSC.ps1
#>
param([string]$Weights, [string]$Values, [Parameter(Mandatory)][string]$Psc, [switch]$Made, [string]$Out, [ValidateSet(1, 4)][int]$Rows = 4, [switch]$Timed, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $threads_ = $Threads; $many = $Made ? 'made' : "$Rows"; if (!$Made) { $with = (Resolve-Path -LiteralPath $Weights).Path; $from = (Resolve-Path -LiteralPath $Values).Path }
$to = $Out ? $Out : "$root/build/bonsai-ends/end-$many$($Timed ? '-timed' : '')"; $null = New-Item -ItemType Directory -Force $to; $env:POWERML_PSC = $psc_; . "$root/qwen/Qwen.ps1"; Import-Qwen; . "$PSScriptRoot/Ends.Common.ps1"; . "$PSScriptRoot/EndCall.Program.ps1"
$P, $A, $C, $E = Import-EndsArithmetic $psc_ "$root/build/bonsai-ends"
if ($Made) { $made_ = New-EndsMade $A $E $threads_; $given = $made_.Given; $in = $made_.In } else {
$file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])")
try { $head = Get-EndsTable $file 'lm_head' $P $threads_; $small = New-EndsSmall $head $P::Wide($file.Find('model.language_model.norm.weight').Floats(0, 5120)) ([double[]]($file.Find('signs.5120').Bytes(0, 5120).ForEach({ $_ -gt 127 ? -1 : 1 }))) $A } finally { $file.Close() }
$given = New-EndsGiven $head $small $C $threads_; $in = Get-EndsPhoneInput $from $Rows $A $P $E -Timed:$Timed }
$expected = [byte[]]::new([EndCall]::Lists - 4096 + 1152); foreach ($line in Import-Csv "$PSScriptRoot/EndCall.Expected.csv" | Where-Object { $_.Rows -eq $many -and !($Timed -and $_.What -eq 'digest') }) { [Convert]::FromHexString($line.Bytes).CopyTo($expected, [int]$line.At) }
[IO.File]::WriteAllBytes("$to/check-in.bin", $in); [IO.File]::WriteAllBytes("$to/check-tables.bin", $given); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected); [IO.File]::WriteAllText("$to/check-run.txt", "endcall $($in.Length) $($given.Length) $([EndCall]::OutBytes)")
$sha = { param($b) [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$b)) }; "${to}: $($given.Length) bytes that stay mapped, each read once; SHA-256 of the input $(& $sha $in), of the table $(& $sha $given), of what has to come back $(& $sha $expected)"
