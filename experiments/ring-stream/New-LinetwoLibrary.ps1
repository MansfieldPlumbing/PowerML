#requires -Version 7.4
# Lets Invoke-RingStream.ps1 -Check build the feed-forward half for 128 rows as one line of work, ../bonsai-feed/New-FeedLibrary.ps1. Exact on the OnePlus 11 for layer 3 (c6f0f833). Here with the clock votes of Kokoro's live generator, CoreMax in place of CoreTurbo.
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath)
& "$PSScriptRoot/../bonsai-feed/New-FeedLibrary.ps1" -Out $Out -Base $Base -PscPath $PscPath -RowGroups 2 -Line -Votes HvxPower, CoreMax, HmxPower
