#requires -Version 7.4
<#
.SYNOPSIS
Runs the beginning of Bonsai 2.5 27B in one call in QEMU, on the phone's own fixture, and holds every byte of x against exact arithmetic. No phone.
.DESCRIPTION
Three calls, a few seconds in all: 128 tokens; 3 tokens, where the other rows have to stay untouched, with one of the four threads sleeping now and then; and a number that is no token, which the call has to refuse. The exact x is made two ways on the
PC, and they have to agree within the rounding.
.EXAMPLE
./experiments/bonsai-ends/Test-TokenCall.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $null = & "$PSScriptRoot/../bonsai-attention/Use-BonsaiFixtures.ps1" -Psc $Psc; $model = (Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path
foreach ($rows in 128, 3) {
    $out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-ends/test-tokens-$rows-$PID").FullName; try {
        $null = [TokenFixture]::Write($model, $out, $rows, $Threads); $check = [TokenCheck]::new(); $check.Qemu = $Qemu; foreach ($slow in $false, $true) { $check.Slow = $slow; $check.Call($out, 0) }; if ($rows -eq 128) { $check.Call($out, 248320); $check.Call($out, -1) }; $check.Said
    } finally { Remove-Item -LiteralPath $out -Recurse }
}
'All checks passed. The threads are stand-ins here; nothing ran on a phone.'
