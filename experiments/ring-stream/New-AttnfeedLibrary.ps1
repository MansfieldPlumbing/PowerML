#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the feed forward half of the one-call layer, ../bonsai-attention/New-AttentionCallLibrary.ps1 -Feed. Exact on the OnePlus 11 for layer 3.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-attention/New-AttentionCallLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -Feed
