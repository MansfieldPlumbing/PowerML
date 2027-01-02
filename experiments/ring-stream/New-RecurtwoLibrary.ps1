#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build a recurrent layer's ternary matrices and its recurrence for 128 rows, ../bonsai-recur-tables/New-TablesLibrary.ps1 -Recurrence. Not run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-recur-tables/New-TablesLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 2 -Recurrence
