#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the feed-forward half for 192 rows, ../bonsai-feed/New-FeedLibrary.ps1. NOT run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-feed/New-FeedLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 3
