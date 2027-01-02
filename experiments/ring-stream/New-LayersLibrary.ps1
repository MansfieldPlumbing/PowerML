# Lets Invoke-RingStream.ps1 -Check build several layers in one call, ../bonsai-layers/New-LayersLibrary.ps1, for a fixture of four. Not run on a phone yet.
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-layers/New-LayersLibrary.ps1" -Out $Out -PscPath $PscPath
