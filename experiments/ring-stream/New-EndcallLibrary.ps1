#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the end of the model in one call, ../bonsai-ends/New-EndCallLibrary.ps1, for a folder of New-EndCallFixture.ps1. NOT run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-ends/New-EndCallLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath
