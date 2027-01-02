#requires -Version 7.4
<#
.SYNOPSIS
Loads what makes the files of the recurrent layers' calls and what runs them in QEMU. PSC compiles it once for each state of the sources and of PSC.ps1 (PSC's transfer/hexagon-kernels/bonsai/New-FixtureAssembly.ps1). Gives the assembly's path.
.DESCRIPTION
About a minute the first time on a 4-core Linux machine, and then a second. The Hexagon faculties come from ../ring-stream/Use-BuiltFaculties.ps1, once for a PSC.ps1.
#>
param([Parameter(Mandatory)][string]$Psc)
$ErrorActionPreference = 'Stop'; $experiments = Split-Path $PSScriptRoot; $programs = "$(Split-Path (Resolve-Path -LiteralPath $Psc).Path)/transfer/hexagon-kernels/bonsai"
$plain = "$experiments/bonsai-layer-reference/Layer.Arithmetic.ps1", "$experiments/bonsai-attention/Attention.Arithmetic.ps1", "$experiments/bonsai-attention/AttentionCall.Arithmetic.ps1"
& "$programs/New-FixtureAssembly.ps1" -Psc $Psc -Plain $plain -Name RecurrentFixtures -Source ('../RowTiles.Trial', 'RecurLine.Program', 'OutLine.Program', 'RecurrentLayer.Program', 'RecurrentRecords', 'RecurrentFixtures' | ForEach-Object { "$programs/$_.ps1" }) -OutputDirectory "$experiments/../build/bonsai-programs"
