#requires -Version 7.4
<#
.SYNOPSIS
Runs 256 rows through layers -First to -First + -Many - 1 in one call in QEMU, and the same rows in two calls of 128, and holds x behind every layer against the other and, for the first 128 rows, against the reference.
.DESCRIPTION
The rows are the reference's 128 twice: at the text's beginning and behind themselves, so that the second half needs what the first one keeps. The limits are a layer's own. It says whether the numbers are right, and nothing about time.
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [ValidateRange(0, 63)][int]$First = 3, [ValidateRange(1, 4)][int]$Many = 1, [string]$Qemu = 'qemu-hexagon', [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $out = Join-Path ([IO.Path]::GetTempPath()) "bonsai-halves-$PID"
try { & "$PSScriptRoot/New-LayersFixture.ps1" -Weights $Weights -Values $Values -Psc $Psc -Out $out -First $First -Many $Many -Threads $Threads; $check = [LayersCheck]::new((Resolve-Path -LiteralPath "$Weights/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors").Path, (Resolve-Path -LiteralPath $Values).Path); $check.Qemu = $Qemu; $check.Halves($out); $check.Said } finally { Remove-Item -LiteralPath $out -Recurse }
