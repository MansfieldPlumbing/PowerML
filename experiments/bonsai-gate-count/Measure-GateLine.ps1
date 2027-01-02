#requires -Version 7.4
<#
.SYNOPSIS
Counts, by a simulation of events, what waits for what in a recurrent layer's line of work: whether the gate has to be stored, and what shorter queues cost. No phone. README.md.
.DESCRIPTION
GateLine.ps1 is compiled by PSC first and runs as an assembly. Needs PSC's transfer/hexagon-kernels/New-TypedAssembly.ps1 (PSC pull request 149). About a second once it is compiled.
-Gates: packets for the four gate tiles of a value head and 64 rows with the reads multiplied in. 1,900 is an estimate.
.EXAMPLE
./experiments/bonsai-gate-count/Measure-GateLine.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory ../faculties
#>
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$FacultyDirectory, [int]$Gates = 1900, [int]$Runs = 25, [string]$OutputDirectory = "$PSScriptRoot/../../build/bonsai-gate-count")
$ErrorActionPreference = 'Stop'; $tool = Join-Path (Split-Path (Resolve-Path -LiteralPath $Psc).Path) 'transfer/hexagon-kernels/New-TypedAssembly.ps1'
$made = & $tool -Psc $Psc -Name GateLine -Source "$PSScriptRoot/GateLine.ps1" -Reference (Join-Path $FacultyDirectory 'HexagonExecution.dll') -OutputDirectory $OutputDirectory
[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $made).Path).GetType('LineTable', $true)::All($Runs, $Gates)
