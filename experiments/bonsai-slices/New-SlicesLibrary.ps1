#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the feed-forward half of a layer of Bonsai 2.5 27B for 256 rows in one call, with x in main memory and only slices of it in fast memory. The same library for all 64 layers.
.DESCRIPTION
PSC emits everything, and everything that says what to emit is compiled by PSC first: FeedSlices.Program.ps1 in PSC's transfer/hexagon-kernels/bonsai. Test-Slices.ps1 runs the same steps in QEMU.
../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-SlicesFixture.ps1's folder by way of ../ring-stream/New-SlicesfourLibrary.ps1.

Buffers as ../bonsai-feed/New-FeedLibrary.ps1 has them, but for two things. x1 and x2 are 80 strips of 64 columns, in a strip all rows one behind the other, 64 int32 each in 2^-20. And the arena has each layer's weights in this program's order
(PSC's FeedSlices::Record makes it out of the other line's): a record in the other order ends the call with 97 in word 176. Digests from 4,096: 0 the norm's codes, 1 the codes of down's last round, 2 x2, strip by strip, read out of main memory.
-Pause: how many cycles a waiting thread stands still between two looks. The phone ran it exactly with 8 (3186417F…); 255 leaves more places to the threads that work, and made the other lines 2.7 to 4.7 % faster there.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(1, 4)][int]$RowGroups = 4, [ValidateRange(0, 255)][int]$Pause = 255, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
$null = & "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai/New-ProgramAssembly.ps1" -Psc $PscPath -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs"; $clock = [Diagnostics.Stopwatch]::StartNew()
$called = "slices$(@('one', 'two', 'three', 'four')[$RowGroups - 1])"; $program = [FeedSlicesProgram]::new($RowGroups, $VtcmBytes, $false, $false, $false, $false); $program.Pause = $Pause; $program.Build(); $given = 8192 + [LineCall]::Record()
$library = [ProgramLibrary]::Make($program, $called, $RowGroups * [LineCall]::XBytes + 128, $given, [LineCall]::Output($RowGroups), $VtcmBytes, 0xF1); [IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $library.Bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($library.Bytes.Length) GivenBytes=$given and more VtcmUsed=$($program.Fast.End) ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($clock.Elapsed.TotalSeconds.ToString('0.00'))"
