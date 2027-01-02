#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build a recurrent layer's ternary matrices and its recurrence for 128 rows, ../bonsai-recur-tables/New-TablesLibrary.ps1 -Recurrence. Ran on the OnePlus 11 on 2027-01-02 (docs/results/bonsai-phone-runs-20270102).
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-recur-tables/New-TablesLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 2 -Recurrence
