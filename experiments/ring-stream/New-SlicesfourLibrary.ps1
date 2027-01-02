#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the feed-forward half for 256 rows, x in slices, ../bonsai-slices/New-SlicesLibrary.ps1. Exact on the OnePlus 11 for layer 3.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-slices/New-SlicesLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 4
