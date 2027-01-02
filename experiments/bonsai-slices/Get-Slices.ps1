#requires -Version 7.4
<#
.SYNOPSIS
Prints the fast memory map, and the times by count, for 64 to 512 rows a pass with x in slices. No phone, no kernel.
.DESCRIPTION
Slices.Map.ps1 and Slices.Count.ps1 are typed classes. PSC compiles them first, once for their text and PSC.ps1's (PSC's transfer/hexagon-kernels/New-TypedAssembly.ps1); this only loads the result and prints what it says.
.EXAMPLE
./experiments/bonsai-slices/Get-Slices.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory <PSC's compiled faculties>
#>
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$FacultyDirectory, [ValidateSet('Both', 'Maps', 'Times')][string]$What = 'Both', [string]$OutputDirectory = "$PSScriptRoot/../../build/bonsai-slices")
$ErrorActionPreference = 'Stop'; $Psc = (Resolve-Path -LiteralPath $Psc).Path
$made = & (Join-Path (Split-Path $Psc) 'transfer/hexagon-kernels/New-TypedAssembly.ps1') -Psc $Psc -Name Slices -Source "$PSScriptRoot/Slices.Map.ps1", "$PSScriptRoot/Slices.Count.ps1" -Reference (Join-Path $FacultyDirectory 'NativeEncoding.dll') -OutputDirectory $OutputDirectory
$report = [Reflection.Assembly]::LoadFrom($made).GetType('SliceReport', $true); if ($What -ne 'Maps') { $report::Times() }; if ($What -ne 'Times') { $report::Maps() }
