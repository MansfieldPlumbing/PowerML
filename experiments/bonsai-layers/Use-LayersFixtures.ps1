#requires -Version 7.4
<#
.SYNOPSIS
Loads what makes the files of a call over several layers and what runs it in QEMU. PSC compiles it once for each state of the sources and of PSC.ps1 (PSC's transfer/hexagon-kernels/bonsai/New-FixtureAssembly.ps1). Gives the assembly's path.
.DESCRIPTION
About a minute the first time on a 4-core Linux machine, and then a second. The Hexagon faculties come from ../ring-stream/Use-BuiltFaculties.ps1, once for a PSC.ps1.
#>
param([Parameter(Mandatory)][string]$Psc)
$ErrorActionPreference = 'Stop'; $experiments = Split-Path $PSScriptRoot; $programs = "$(Split-Path (Resolve-Path -LiteralPath $Psc).Path)/transfer/hexagon-kernels/bonsai"
$plain = "$experiments/bonsai-layer-reference/Layer.Arithmetic.ps1", "$experiments/bonsai-attention/Attention.Arithmetic.ps1", "$experiments/bonsai-attention/AttentionCall.Arithmetic.ps1"
$more = @("$(Split-Path $programs)/RowTiles.Trial.ps1") + ('RecurLine.Program', 'OutLine.Program', 'RecurrentLayer.Program', 'Layers.Program', 'RecurrentRecords', 'RecurrentFixtures', 'Layers.Record', 'Layers.Fixtures' | ForEach-Object { "$programs/$_.ps1" })
& "$programs/New-FixtureAssembly.ps1" -Psc $Psc -Plain $plain -Name LayersFixtures -Source $more -OutputDirectory "$experiments/../build/bonsai-programs"
