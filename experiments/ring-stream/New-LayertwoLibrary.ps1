#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build a whole recurrent layer for 128 rows in one call, ../bonsai-recur-tables/New-TablesLibrary.ps1 -Layer. Not run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-recur-tables/New-TablesLibrary.ps1" -Out $Out -PscPath $PscPath -RowGroups 2 -Layer
