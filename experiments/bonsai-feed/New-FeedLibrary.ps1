#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the feed-forward half of a layer of Bonsai 2.5 27B in one call, the same library for all 64 layers, for 64, 128 or 192 rows: x1 in, x2 out. Exact on the OnePlus 11 for layer 3.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything, and everything that says what to emit is compiled by PSC first. The steps are FeedLine.Program.ps1's in PSC's transfer/hexagon-kernels/bonsai; Test-Feed.ps1 runs the same steps in QEMU with stand-ins for the matrix unit, the DMA and QuRT.
../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-FeedFixture.ps1's folder by way of New-LineoneLibrary.ps1, New-LinetwoLibrary.ps1 and the Deep ones.

Buffers: 1: x1 in 2^-20 (5,120 int32 a row), then 1 for digests and the layer's number in the second and third word. 2, from 4,096: an arena as ../bonsai-weight-pack makes them, each layer's part with this program's order.
4: record (0 and 8 ticks, 44 done: 1, 2 when a thread gave up waiting, 3 when the arena has no such layer; 176 which wait gave up, 180 the layer's number), from 4,096 the digests (128 bytes a step and hand, 512 a step: 0
the norm's codes, 1 to 17 the pieces' codes, 18 to 34 x after each piece), from 22,528 x2, then stacks.

-Clock: libbg_feedclock_skel.so, which times the hands' kernels one by one in place of the line, with one, two and four hands at once (PSC's FeedClock.Program.ps1). Its ticks are 144 int32 from byte 4,096 of the output: for each of twelve cases
4 for one hand, 4 for two and 4 for four. Its fixture is New-FeedFixture.ps1 -Clock -Ahead 1 (the matrix unit multiplies beside the hands) or 2 (it stands still). Not run on a phone.
-Turn: libbg_turnline..._skel.so, 64 outputs a pass as -Deep, and the matrix unit also does the transform of gate times up, 1,024 numbers a row, between two tiles (PSC's Turns.ps1). Not run on a phone.
-Highest: the highest core clock, as Kokoro's live generator asks for it, in place of TURBO. Not timed on a phone.
-Pause: cycles that a waiting thread stands still between two looks. 255 was exact on the phone and 2.7 % faster than 8 (3.504 and 3.604 ms).

The first thread's ticks, record words from 1,024: until x1 and the small tables are in fast memory, waiting for weights, for a free place for planes, for codes, multiplying, and after the last tile.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(1, 4)][int]$RowGroups = 1, [ValidateSet(0, 2, 4, 8)][int]$Places = 0, [ValidateSet(2, 4)][int]$Ring = 4, [switch]$Line, [switch]$Deep, [switch]$Turn, [switch]$Clock, [ValidateRange(1, 255)][int]$Pause = 255, [switch]$Highest, [ValidateSet(4, 8)][int]$Tiles = 8, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'; if ($Turn) { $Deep = $true }; if (!$Line -and !$Deep -and !$Clock) { throw 'The form before the line is not compiled, and nothing is built from scripts. Ask for -Line.' }
$more = @{}; if ($Clock) { $more = @{ Name = 'FeedClock'; Source = @("$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai/FeedClock.Program.ps1") }; $RowGroups = 2 }
$null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $null = & "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai/New-ProgramAssembly.ps1" -Psc $PscPath -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs" @more; $watch = [Diagnostics.Stopwatch]::StartNew()
$called = "$($Turn ? 'turnline' : $Deep ? 'deepline' : 'line')$(@('one', 'two', 'three', 'four')[$RowGroups - 1])"; $calls = [LineCall]; $program = [FeedLineProgram]::new($RowGroups, ($Places ? $Places : 4), $Tiles, $Ring, $VtcmBytes, $false, $false, $false, $false, [bool]$Deep); if ($Clock) { $called = 'feedclock'; $program = [FeedClockProgram]::new($false) }; if ($Turn) { $program.Transform($VtcmBytes) }; $program.Pause = $Pause; $program.Highest = [bool]$Highest; $program.Build()
$given = 8192 + $calls::Record(); $library = [ProgramLibrary]::Make($program, $called, $RowGroups * $calls::XBytes + 128, $given, $calls::Output($RowGroups), $VtcmBytes, 0xF1); [IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $library.Bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($library.Bytes.Length) GivenBytes=$given and more VtcmUsed=$($program.Fast.End) ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($watch.Elapsed.TotalSeconds.ToString('0.00'))"
