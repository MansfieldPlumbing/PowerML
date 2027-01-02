#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the feed-forward half column first for 128 rows, ../bonsai-column-first/New-ColumnLibrary.ps1. NOT run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-column-first/New-ColumnLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 2 -Strip 8
