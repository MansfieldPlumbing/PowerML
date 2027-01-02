#requires -Version 7.4
<#
.SYNOPSIS
Runs the feed-forward half with x in slices in QEMU for any of Bonsai 2.5 27B's layers and 256 rows, and holds x2 against exact arithmetic and against the committed digests. No phone.
.DESCRIPTION
As ../bonsai-feed/Test-Feed.ps1, with its limits: 3 % relative RMS, no number off by more than 10 % of its row's largest. -Write puts the digests into Slices.Expected.csv. -Late and -Stall: copies that come late, or stop after 100. -Touch: the steps
that the phone's library has around the matrix unit, with loads and stores in place of its words. A case takes 1 to 2 minutes.
.EXAMPLE
./experiments/bonsai-slices/Test-Slices.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(0, 63)][int[]]$Layer = 3, [ValidateRange(1, 4)][int[]]$RowGroups = 4, [switch]$Write, [switch]$Late, [switch]$Stall, [switch]$Touch, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc; $model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path; $from = (Resolve-Path -LiteralPath $Values).Path; $csv = "$PSScriptRoot/Slices.Expected.csv"
foreach ($now in $Layer) { foreach ($count in $RowGroups) {
        $out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-slices/test-$now-$count-$PID").FullName; try {
            $null = [BonsaiFixture]::Slices($model, $from, $out, '', $now, $count, 0, $false, $Threads); $check = [BonsaiCheck]::new($Threads); $check.Qemu = $Qemu; $check.Late = $Late; $check.Stall = $Stall; $check.Touch = $Touch; $check.Call($out, [byte[]]@())
            if (!$Stall -and !$Touch) { $file = [Safetensors]::Open($model); $check.Near($check.Exact($file), 0); $file.Close(); if ($Write -or (Select-String -LiteralPath $csv -Pattern "^$now,$count," -Quiet)) { $check.Hold($csv, "$now,$count,", [bool]$Write) } }; $check.Said
        } finally { Remove-Item -LiteralPath $out -Recurse }
    } }
'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
