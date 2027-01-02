#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of a full attention layer of Bonsai 2.5 27B in one call, the same library for all 16 of them, 64 rows: x in, x2 out, or x1 with -Half. -Line -Deep is the line with 64 outputs a pass, whose digests are the line's own. -Line -Whole is the whole layer for 128 rows, both halves as lines in one call. -Pairs 4 has four pairs of scores and reads on their way in the line instead of two; not run on a phone yet. Exact on the OnePlus 11 for layer 3.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything, and everything that says what to emit is compiled by PSC first. The steps are AttentionCall.Program.ps1's, as the typed classes in PSC's transfer/hexagon-kernels/bonsai; Test-AttentionCall.ps1 runs the same steps in QEMU with stand-ins for the matrix
unit, the DMA and QuRT, so those three, the locks and the library's wrapper are what a phone run tests first. The matrix pass is ../ring-stream/New-DownloopLibrary.ps1's, tile by tile from a
table. ../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-AttentionCallFixture.ps1's folder by way of New-AttncallLibrary.ps1 and New-AttnhalfLibrary.ps1.

Buffers: 1: x in 2^-20 (64 rows of 5,120 int32), how many positions the cache holds, 1 for digests, the layer's number, the cache's page, the chunks a kept head has room for, and from 1,310,848 the 64 positions'
angles. 2, from 4,096: an arena as ../bonsai-weight-pack makes them (a head that says where each
layer is; small tables, the tiles' table, weights with their fold tables in the order of use), and caches of keys and values, which the call also writes. 4: record (0 and 8 ticks, 44 done: 1, or 2 when a thread gave up waiting; or 3 when the arena has no such full attention layer; 176 which wait gave up, 180 the layer's number),
from 4,096 the digests (128 bytes a step and hand, 512 a step), from 45,056 x2, then stacks.

The first thread's ticks, record words from 1,024: until everything that is needed first is in fast memory, waiting for weights, for a free place for planes, for codes, multiplying, and after
the last tile.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [switch]$Half, [switch]$Feed, [switch]$Line, [switch]$Whole, [switch]$Deep, [switch]$Turn, [ValidateSet(2, 4)][int]$Pairs = 2, [ValidateRange(1, 255)][int]$Pause = 255, [switch]$Highest, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $null = & "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai/New-ProgramAssembly.ps1" -Psc $PscPath -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs"; $clock = [Diagnostics.Stopwatch]::StartNew()
if ($Pairs -ne 2) { [AttentionLine]::PairPlaces = $Pairs }
if ($Line -and $Whole) {
    if ($Turn) { $Deep = $true }; $called = $Turn ? 'turnattnlayer' : $Deep ? 'deepattnlayer' : 'attnlayer'; $layer = [AttentionLayer]; $program = [AttentionLayerProgram]::new($VtcmBytes, $false, [bool]$Deep, $Pause, [bool]$Turn); $program.Highest = [bool]$Highest; $program.Build(); $given = 4096 + $layer::Kept() + 4 * [AttentionLine]::ChunkBytes; $used = $program.Used
    $library = [ProgramLibrary]::Make($program, $called, 2 * [AttentionLine]::XBytes + 128 + 32768, $given, $layer::Output($false), $VtcmBytes, 0xF1)
} elseif ($Line) {
    $called = $Deep ? 'deepattnline' : 'attnline'; $lines = [AttentionLine]; $program = [AttentionLineProgram]::new($VtcmBytes, $false, $false, $false, $false, [bool]$Deep); $program.Pause = $Pause; $program.Highest = [bool]$Highest; $program.Build(); $given = 8192 + $lines::RecordBytes() + 4 * $lines::ChunkBytes; $used = $program.Fast.End
    $library = [ProgramLibrary]::Make($program, $called, 2 * $lines::XBytes + 128 + 32768, $given, $lines::Output(), $VtcmBytes, 0xF1)
} else {
    $part = $Feed ? 'feed' : $Half ? 'half' : 'whole'; $called = @{ whole = 'attncall'; half = 'attnhalf'; feed = 'attnfeed' }[$part]; $calls = [AttentionCall]; $used = $calls::Fast().End; if ([int]$used -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
    $program = [AttentionCallProgram]::new($part, $false, $false, $false); $program.Highest = [bool]$Highest; $program.Build(); $given = 8192 + $calls::Record($part) + 4 * $calls::ChunkBytes
    $library = [ProgramLibrary]::Make($program, $called, $calls::XBytes + 128 + 16384, $given, $calls::Output(), $VtcmBytes, 0xE2)
}
[IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $library.Bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($library.Bytes.Length) GivenBytes=$given and more VtcmUsed=$used ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($clock.Elapsed.TotalSeconds.ToString('0.00'))"
