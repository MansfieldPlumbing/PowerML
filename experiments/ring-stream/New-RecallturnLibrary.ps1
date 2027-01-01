#requires -Version 7.4
# RingStream.Check.Host.ps1's name for New-ChainLibrary.ps1 -Which recallturn. NOT RUN on a phone.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/New-ChainLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -Which recallturn
