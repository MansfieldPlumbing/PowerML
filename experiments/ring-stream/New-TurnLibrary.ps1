#requires -Version 7.4
# RingStream.Check.Host.ps1's name for New-RowLibrary.ps1 -Turn (check-run.txt names "turn"). NOT RUN on a phone.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/New-RowLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -Turn