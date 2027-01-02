#requires -Version 7.4
<#
.SYNOPSIS
Runs the end of Bonsai 2.5 27B in one call in QEMU, on the phone's own fixtures, and holds what it writes against the committed bytes and against exact arithmetic. No phone.
.DESCRIPTION
The program, the runner and the arithmetic are compiled by PSC (../bonsai-attention/Use-BonsaiFixtures.ps1). The matrix unit, the copies and the threads are stand-ins (../bonsai-attention/README.md, "What stands in"). Limits, set before the first
run: none of the 20 logits off by more than 10 % of its row's largest, and the likeliest word the same where the exact first is more than 0.25 ahead of its second. -Case: 1 or 4 rows, or made, which needs no weights. -Late and -Stall: copies that
come late, or stop after 100. -Slow: one of the four vector threads sleeps now and then. A case takes 15 to 30 s. Test-Ends.ps1 has the older cases, a token's row and the whole table for 64 rows.
.EXAMPLE
./experiments/bonsai-ends/Test-EndCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
#>
param([string]$Weights, [string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateSet('1', '4', 'made')][string[]]$Case = @('1', '4', 'made'), [switch]$Late, [switch]$Stall, [switch]$Slow, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc; $csv = "$PSScriptRoot/EndCall.Expected.csv"
foreach ($one in $Case) {
    $rows = $one -eq 'made' ? 0 : [int]$one; $model = ''; $from = ''; if ($rows) { $model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path; $from = (Resolve-Path -LiteralPath $Values).Path }
    $out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-ends/test-$one-$PID").FullName; try {
        $null = [EndFixture]::Write($model, $from, $out, '', $rows, $false, $Threads); $check = [EndCheck]::new($Threads); $check.Qemu = $Qemu; $check.Late = $Late; $check.Stall = $Stall; $check.Slow = $Slow; $check.Call($out)
        if (!$Stall) { $check.Hold($csv, $one); if ($rows) { $file = [Safetensors]::Open($model); $check.Near($file); $file.Close() } }; $check.Said
    } finally { Remove-Item -LiteralPath $out -Recurse }
}
'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
