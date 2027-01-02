#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the one call that runs several full attention layers one behind the other (../bonsai-attention/New-AttentionCallLibrary.ps1 -Runner), for a folder of New-AttentionRunFixture.ps1.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-attention/New-AttentionCallLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -Runner
