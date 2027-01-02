#requires -Version 7.4
<#
.SYNOPSIS
Loads what makes the files of Bonsai's one-call programs and what runs them in QEMU: PSC compiles it once for each state of the sources and of PSC.ps1 (PSC's transfer/hexagon-kernels/bonsai/New-FixtureAssembly.ps1). Gives the assembly's path.
.DESCRIPTION
About 2.5 minutes the first time on a 4-core Linux machine, with PSC's kernels and its reader of Safetensors, and then a second. The Hexagon faculties come from ../ring-stream/Use-BuiltFaculties.ps1, once for a PSC.ps1.
#>
param([Parameter(Mandatory)][string]$Psc)
$ErrorActionPreference = 'Stop'; $experiments = Split-Path $PSScriptRoot; $plain = "$experiments/bonsai-layer-reference/Layer.Arithmetic.ps1", "$PSScriptRoot/Attention.Arithmetic.ps1", "$PSScriptRoot/AttentionCall.Arithmetic.ps1"
& "$(Split-Path (Resolve-Path -LiteralPath $Psc).Path)/transfer/hexagon-kernels/bonsai/New-FixtureAssembly.ps1" -Psc $Psc -Plain $plain -OutputDirectory "$experiments/../build/bonsai-programs"
