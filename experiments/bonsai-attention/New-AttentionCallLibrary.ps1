#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of a full attention layer of Bonsai 2.5 27B in one call, the same library for all 16 of them, 64 rows: x in, x2 out, or x1 with -Half. Exact on the OnePlus 11 for layer 3.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. The steps are AttentionCall.Program.ps1's; Test-AttentionCall.ps1 runs the same steps in QEMU with stand-ins for the matrix
unit, the DMA and QuRT, so those three, the locks and the library's wrapper are what a phone run tests first. The matrix pass is ../ring-stream/New-DownloopLibrary.ps1's, tile by tile from a
table. ../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-AttentionCallFixture.ps1's folder by way of New-AttncallLibrary.ps1 and New-AttnhalfLibrary.ps1.

Buffers: 1: x in 2^-20 (64 rows of 5,120 int32), how many positions the cache holds, 1 for digests, the layer's number, the cache's page, the chunks a kept head has room for, and from 1,310,848 the 64 positions'
angles. 2, from 4,096: an arena as ../bonsai-weight-pack makes them (a head that says where each
layer is; small tables, the tiles' table, weights with their fold tables in the order of use), and caches of keys and values, which the call also writes. 4: record (0 and 8 ticks, 44 done: 1, or 2 when a thread gave up waiting; or 3 when the arena has no such full attention layer; 176 which wait gave up, 180 the layer's number),
from 4,096 the digests (128 bytes a step and hand, 512 a step), from 45,056 x2, then stacks.

The first thread's ticks, record words from 1,024: until everything that is needed first is in fast memory, waiting for weights, for a free place for planes, for codes, multiplying, and after
the last tile.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [switch]$Half, [switch]$Feed, [switch]$Line, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; $line_ = [bool]$Line; $part_ = $line_ ? 'line' : $Feed ? 'feed' : $Half ? 'half' : 'whole'; $called = @{ whole = 'attncall'; half = 'attnhalf'; feed = 'attnfeed'; line = 'attnline' }[$part_]
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/../ring-stream/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
foreach ($part in @('Kernels', 'Rows', 'Folds', 'Heads', 'Pairs') + ($line_ ? @('Sums', 'Unpack', 'Short', 'Halves', 'Attend') : @())) { $path = Join-Path (Split-Path $env:POWERML_PSC) "transfer/hexagon-kernels/$part.ps1"; if (!(Test-Path -LiteralPath $path)) { throw "This PSC has no $part.ps1." }; . $path }
. "$PSScriptRoot/AttentionCall.Program.ps1"; if ($line_) { . "$PSScriptRoot/AttentionLine.Program.ps1" }
if ([AttentionCall]::Fast().End -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
$made = $line_ ? (New-AttentionLineSteps -VtcmBytes $VtcmBytes) : (New-AttentionCallSteps -Which $part_); $given = 4096 + 4096 + ($line_ ? [AttentionLine]::RecordBytes() : (Get-AttentionCallStream $part_)) + 4 * [AttentionCall]::ChunkBytes; $rows_ = $line_ ? 128 : 64
$layout = [ordered]@{ Tiles = 1; InputBytes = [AttentionCall]::XBytes * $rows_ / 64 + 128 + 256 * $rows_; WeightBytes = $given; ParameterBytes = 4096; OutputBytes = $made.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $made.OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $made.Job $layout); $first = $front.IndexOf($made.Job[0]); for ($i = 0; $i -lt $made.Job.Length; $i++) { if (![object]::ReferenceEquals($front[$first + $i], $made.Job[$i])) { throw 'The wrapper changed the job steps.' } }
# the routines' steps in packets, as PSC's own kernel test packs them
$tail = [Collections.Generic.List[object]]::new()
foreach ($part in $made.Parts) { $list = [HexagonStep]::FromTables($script:Hexagon, [object[]]$part.Steps); if ($part.Mode -eq 'Group') { $list = [HexagonPackets]::Group($script:Hexagon, $list, [HexagonPacketOptions]::Create(4, 63, $true)) }; $tail.AddRange($list) }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${called}_skel.so", "bg_${called}_skel_handle_invoke", [HexagonStep[]]([HexagonStep[]][HexagonStep]::FromTables($script:Hexagon, [object[]]$front) + [HexagonStep[]]$tail.ToArray())) }
# the hands' start, from where each add-pc stands: found in the built library, then built again with it
$library_ = Build; $deltas = foreach ($one in $made.Wired) { [long]$library_.Layout.Labels[$one.To] - [long]$library_.Layout.At[$first + $one.At] }
for ($n = 0; $n -lt $made.Wired.Length; $n++) { $at = $first + $made.Wired[$n].At; $front[$at + 1].i = $deltas[$n] -band 65535; $front[$at + 2].i = ($deltas[$n] -shr 16) -band 65535 }
$library_ = Build; for ($n = 0; $n -lt $made.Wired.Length; $n++) { if ([long]$library_.Layout.Labels[$made.Wired[$n].To] - [long]$library_.Layout.At[$first + $made.Wired[$n].At] -ne $deltas[$n]) { throw 'The layout moved.' } }
# the matrix unit's weight word, as 2-bit weights, or for the line as bytes with a sign and a size
[byte[]]$bytes = $library_.Bytes; [uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $bytes.Length; $i += 4) { if ([BitConverter]::ToUInt32($bytes, $i) -eq $known) { $i } }
if ($where.Count -ne $made.Multiplies) { throw "The weight.n word stands $($where.Count) times, not $($made.Multiplies)." }; foreach ($spot in $where) { $bytes[$spot] = $loads[$line_ ? 'sm' : 'c'] }
[IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($bytes.Length) Steps=$($front.Length + $tail.Count) GivenBytes=$given and more VtcmUsed=$($line_ ? $made.VtcmUsed : [AttentionCall]::Fast().End) ThreadDeltas=$($deltas -join ',') PscSHA256=$($script:Psc.SHA256)"
