#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the whole attention layer with the edge timers, ../bonsai-column-first/New-EdgeLibrary.ps1. NOT run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-column-first/New-EdgeLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath
