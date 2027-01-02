#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the feed-forward half of a layer of Bonsai 2.5 27B in one call, the same library for all 64 layers, for 64, 128 or 192 rows: x1 in, x2 out. Exact on the OnePlus 11 for layer 3.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. The steps are Feed.Program.ps1's; Test-Feed.ps1 runs the same steps in QEMU with stand-ins for the matrix unit, the DMA and QuRT.
../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-FeedFixture.ps1's folder by way of New-FeedoneLibrary.ps1, New-FeedtwoLibrary.ps1 and New-FeedthreeLibrary.ps1.

Buffers: 1: x1 in 2^-20 (5,120 int32 a row), then 1 for digests and the layer's number in the second and third word. 2, from 4,096: an arena as ../bonsai-weight-pack makes them, each layer's part with this program's order.
4: record (0 and 8 ticks, 44 done: 1, 2 when a thread gave up waiting, 3 when the arena has no such layer; 176 which wait gave up, 180 the layer's number), from 4,096 the digests (128 bytes a step and hand, 512 a step: 0
the norm's codes, 1 to 17 the pieces' codes, 18 to 34 x after each piece), from 22,528 x2, then stacks.

The first thread's ticks, record words from 1,024: until x1 and the small tables are in fast memory, waiting for weights, for a free place for planes, for codes, multiplying, and after the last tile.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(1, 4)][int]$RowGroups = 1, [ValidateSet(0, 1, 2, 4, 8)][int]$Places = 0, [ValidateSet(2, 4, 8)][int]$Ring = 8, [switch]$Line, [switch]$Deep, [ValidateSet(4, 8)][int]$Tiles = 8, [string[]]$Votes, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$asked_ = $Votes; $PowerML = $Base; $count = $RowGroups; $places_ = $Places ? $Places : $count -gt 2 ? 2 : 4; $ring_ = $Ring; $line_ = [bool]$Line; $deep_ = [bool]$Deep; $tiles_ = $Tiles; $called = "$($deep_ ? 'deepline' : $line_ ? 'line' : 'feed')$(@('one', 'two', 'three', 'four')[$count - 1])"
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/../ring-stream/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
foreach ($part in 'Kernels', 'Rows', 'Folds', 'Heads', 'Pairs', 'Sums', 'Unpack', 'Short', 'Halves', 'Loops', 'Tight') { $path = Join-Path (Split-Path $env:POWERML_PSC) "transfer/hexagon-kernels/$part.ps1"; if (!(Test-Path -LiteralPath $path)) { throw "This PSC has no $part.ps1." }; . $path }
. "$PSScriptRoot/Feed.Program.ps1"; . "$PSScriptRoot/Line.Program.ps1"
$made = $line_ ? (New-LineSteps -Deep:$deep_ -Groups $count -Places ($Places ? $Places : 4) -Bytes $tiles_ -Ring ([Math]::Min(4, $ring_)) -VtcmBytes $VtcmBytes) : (New-FeedSteps -Groups $count -Places $places_ -Ring $ring_ -VtcmBytes $VtcmBytes); $given = 4096 + 4096 + ($line_ ? (Get-LineStream) : (Get-FeedStream))
$layout = [ordered]@{ Tiles = 1; InputBytes = $count * [FeedCall]::XBytes + 128; WeightBytes = $given; ParameterBytes = 4096; OutputBytes = $made.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $made.OutputBytes / 2; ResidentPayloads = $true }
# -Votes: what the library asks the chip's clocks for, such as Kokoro's live generator's HvxPower, CoreMax, HmxPower; otherwise the wrapper's own, with CoreTurbo
if ($asked_) { $wrapper_ = ${function:New-PowerMLResBlockRunSteps}; function New-PowerMLResBlockRunSteps { & $wrapper_ @args -PowerVotes $asked_ } }; $front = @(Get-LowBitFront $made.Job $layout); $first = $front.IndexOf($made.Job[0]); for ($i = 0; $i -lt $made.Job.Length; $i++) { if (![object]::ReferenceEquals($front[$first + $i], $made.Job[$i])) { throw 'The wrapper changed the job steps.' } }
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
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($bytes.Length) Steps=$($front.Length + $tail.Count) GivenBytes=$given and more VtcmUsed=$($made.VtcmUsed) ThreadDeltas=$($deltas -join ',') PscSHA256=$($script:Psc.SHA256)"
