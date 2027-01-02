#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the beginning of the model in one call, ../bonsai-ends/New-TokenCallLibrary.ps1, for a folder of New-TokenCallFixture.ps1. NOT run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
& "$PSScriptRoot/../bonsai-ends/New-TokenCallLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -VtcmBytes $VtcmBytes
