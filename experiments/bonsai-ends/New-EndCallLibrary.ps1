#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the end of Bonsai 2.5 27B in one call: what the last layer gives goes in, the 20 likeliest next tokens of up to four rows come out. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything, and everything that says what to emit is compiled by PSC first: EndCall.Program.ps1 in PSC's transfer/hexagon-kernels/bonsai. Test-EndCall.ps1 runs the same steps in QEMU with
stand-ins for the matrix unit, the DMA and QuRT, so those three, the locks and the library's wrapper are what a phone run tests first. ../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-EndCallFixture.ps1's folder by way
of New-EndcallLibrary.ps1. The record is the attention layer's (../bonsai-attention/New-AttentionCallLibrary.ps1); from byte 4,096 digests, from 45,056 the lists, then stacks.
The first thread's ticks, record words from 1,024: until the codes are there, waiting for weights, for a free place, nothing, multiplying, after the last tile, nothing, between two timed waits, before the first, and after the last.
-Pause: how many cycles a waiting thread stands still between two looks. 8 until the phone has run the program once; 255 made the other programs faster.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(0, 255)][int]$Pause = 8, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
$null = & "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai/New-ProgramAssembly.ps1" -Psc $PscPath -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs"; $clock = [Diagnostics.Stopwatch]::StartNew()
$program = [EndCallProgram]::new($false, $false, $false, $false, 20); if ($program.Fast.End -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }; $program.Pause = $Pause; $program.Build(); $given = 4096 + [EndCall]::GivenBytes()
$library = [ProgramLibrary]::Make($program, 'endcall', [EndCall]::InBytes, $given, [EndCall]::OutBytes(), $VtcmBytes, 0xE2); [IO.File]::WriteAllBytes("$Out/libbg_endcall_skel.so", $library.Bytes)
"endcall Library SHA256=$((Get-FileHash "$Out/libbg_endcall_skel.so").Hash) Bytes=$($library.Bytes.Length) GivenBytes=$given VtcmUsed=$($program.Fast.End) ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($clock.Elapsed.TotalSeconds.ToString('0.00'))"
