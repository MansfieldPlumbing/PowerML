#requires -Version 7.4
<#
.SYNOPSIS
Tries the crew of threads that New-LayersLibrary.ps1 -Crew gives a call (PSC's transfer/hexagon-kernels/JoinedProgram.ps1) by itself in QEMU: -Rounds times two small parts, of five and of three threads, each thread's sum checked at the end.
.DESCRIPTION
The layers' own programs make Linux threads themselves in QEMU, so this trial is the only run of the crew's steps there; its parts ask for their threads as the line programs do on the phone. Compiled by PSC (New-FixtureAssembly.ps1).
.EXAMPLE
./experiments/bonsai-layers/Test-Crew.ps1 -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(1, 1000000)][int]$Rounds = 30000)
$ErrorActionPreference = 'Stop'; $experiments = Split-Path $PSScriptRoot; $kernels = "$(Split-Path (Resolve-Path -LiteralPath $Psc).Path)/transfer/hexagon-kernels"
$plain = "$experiments/bonsai-layer-reference/Layer.Arithmetic.ps1", "$experiments/bonsai-attention/Attention.Arithmetic.ps1", "$experiments/bonsai-attention/AttentionCall.Arithmetic.ps1"
$null = & "$kernels/bonsai/New-FixtureAssembly.ps1" -Psc $Psc -Plain $plain -Name CrewTrial -Source "$kernels/Crew.Trial.ps1" -OutputDirectory "$experiments/../build/bonsai-programs"
$out = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../../build/bonsai-layers/crew-$PID").FullName; try { [CrewTrial]::Run($out, $Qemu, $Rounds) } finally { Remove-Item -LiteralPath $out -Recurse }
