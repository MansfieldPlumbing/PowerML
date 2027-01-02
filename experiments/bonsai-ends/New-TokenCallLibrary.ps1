#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the beginning of Bonsai 2.5 27B in one call: up to 128 tokens go in, and their rows out of the embedding come out as the first layer's x. Right on the phone, 0.24 ms.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything, and compiles everything that says what to emit: TokenCall.Program.ps1 in PSC's transfer/hexagon-kernels/bonsai. Four vector threads, no matrix unit and no DMA. Test-TokenCall.ps1
runs the same steps in QEMU, where only the threads are stand-ins. ../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-TokenCallFixture.ps1's folder by way of New-TokencallLibrary.ps1.
The ticks, record words from 1,024: until the threads are made, each thread's own four, and from there to their end. Word 176 is 0, or the row of a number that is no token, plus one; the call then ends with 2.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
$null = & "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai/New-ProgramAssembly.ps1" -Psc $PscPath -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs"; $clock = [Diagnostics.Stopwatch]::StartNew()
$program = [TokenCallProgram]::new($false, $false); if ($program.Fast.End -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }; $program.Build(); $given = 4096 + [TokenCall]::GivenBytes()
$library = [ProgramLibrary]::Make($program, 'tokencall', [TokenCall]::InBytes, $given, [TokenCall]::OutBytes(), $VtcmBytes, 0xE2); [IO.File]::WriteAllBytes("$Out/libbg_tokencall_skel.so", $library.Bytes)
"tokencall Library SHA256=$((Get-FileHash "$Out/libbg_tokencall_skel.so").Hash) Bytes=$($library.Bytes.Length) GivenBytes=$given VtcmUsed=$($program.Fast.End) ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($clock.Elapsed.TotalSeconds.ToString('0.00'))"
