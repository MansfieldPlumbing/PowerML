#requires -Version 7.4
<#
.SYNOPSIS
Builds the phone library that runs several of Bonsai 2.5 27B's layers back to back in one call, 128 rows: layers, for any order of recurrent and full-attention ones (New-LayersFixture.ps1 says which).
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything, and the typed classes that say what to emit (PSC's transfer/hexagon-kernels/bonsai/Layers.Program.ps1 and what it stands on) are compiled by PSC first. ../ring-stream/Invoke-RingStream.ps1
-Check builds and runs it on New-LayersFixture.ps1's folder. One library runs any stretch, because the table says which layers. -Turn: the feed-forward halves have their transform on the matrix unit. -Turbo: the usual high clock; without it the highest one, which made the single lines 4 to 5 % faster on the phone. -Crew: one crew of five threads for the whole call, where otherwise each half of a layer makes its own.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [switch]$Turn, [switch]$Turbo, [switch]$Crew, [ValidateRange(1, 255)][int]$Pause = 255, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'; $programs = "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai"; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
$null = & "$programs/New-ProgramAssembly.ps1" -Psc $PscPath -Name BonsaiLayers -Source ('RecurLine.Program', 'OutLine.Program', 'RecurrentLayer.Program', 'Layers.Program' | ForEach-Object { "$programs/$_.ps1" }) -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs"; $clock = [Diagnostics.Stopwatch]::StartNew()
$calls = [LayersCall]; $program = [LayersProgram]::new($VtcmBytes, $false, $true, [bool]$Turn); $program.Pause = $Pause; $program.Highest = !$Turbo; $program.Crew = [bool]$Crew; $program.Build(); $output = $calls::OutputsAt + $calls::Room($false) + [JoinedProgram]::CrewRoom(5)
$library = [ProgramLibrary]::Make($program, 'layers', $calls::InputBytes, 4096 + $calls::HeadBytes, $output, $VtcmBytes, 0xF1); [IO.File]::WriteAllBytes("$Out/libbg_layers_skel.so", $library.Bytes)
"layers Library SHA256=$((Get-FileHash "$Out/libbg_layers_skel.so").Hash) Bytes=$($library.Bytes.Length) VtcmUsed=$($program.Used) ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($clock.Elapsed.TotalSeconds.ToString('0.00'))"
