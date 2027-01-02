#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the ternary matrices before a recurrence for 128 rows, ../bonsai-recur-tables/New-TablesLibrary.ps1. Not run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-recur-tables/New-TablesLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 2
