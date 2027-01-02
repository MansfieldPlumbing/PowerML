#requires -Version 7.4
<#
.SYNOPSIS
Runs the feed-forward half's line in QEMU for any of Bonsai 2.5 27B's layers and 64, 128 or 192 rows, and holds x2 against exact arithmetic and against the committed digests. No phone.
.DESCRIPTION
The program, the runner and the arithmetic are compiled by PSC (../bonsai-attention/Use-BonsaiFixtures.ps1). The matrix unit, the copies and the threads are stand-ins (../bonsai-attention/README.md, "What stands in"). Limits as for the whole layer, set
before its first run: 3 % relative RMS, no number off by more than 10 % of its row's largest. -Write puts the digests into Line.Expected.csv; without it they are held against it where there are any for the call. -Late and -Stall: copies that come late,
or stop after 100. -Touch: the steps that the phone's library has around the matrix unit, with loads and stores in place of its words. -Deep: 64 outputs a pass; the same digests. A case takes 20 to 60 s.
.EXAMPLE
./experiments/bonsai-feed/Test-Feed.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 1, 2
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(0, 63)][int[]]$Layer = 3, [ValidateRange(1, 3)][int[]]$RowGroups = 1, [switch]$Write, [switch]$Late, [switch]$Stall, [switch]$Touch, [switch]$Deep, [switch]$Turn, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc; $model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path; $from = (Resolve-Path -LiteralPath $Values).Path; $csv = "$PSScriptRoot/$($Turn ? 'Turn' : 'Line').Expected.csv"
foreach ($now in $Layer) { foreach ($count in $RowGroups) {
        $out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-feed/test-$now-$count-$PID").FullName; try {
            $null = [BonsaiFixture]::Feed($model, $from, $out, '', $now, $count, ($Turn ? 'turn' : ''), 0, $false, $Threads); $check = [BonsaiCheck]::new($Threads); $check.Qemu = $Qemu; $check.Deep = $Deep; $check.Late = $Late; $check.Stall = $Stall; $check.Touch = $Touch; $check.Call($out, [byte[]]@())
            if (!$Stall -and !$Touch) { $file = [Safetensors]::Open($model); $check.Near($check.Exact($file), 0); $file.Close(); if ($Write -or (Select-String -LiteralPath $csv -Pattern "^$now,$count," -Quiet)) { $check.Hold($csv, "$now,$count,", [bool]$Write) } }; $check.Said
        } finally { Remove-Item -LiteralPath $out -Recurse }
    } }
'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
