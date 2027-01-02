#requires -Version 7.4
<#
.SYNOPSIS
../bonsai-attention/New-AttentionCallLibrary.ps1 for Edge.Program.ps1: the whole attention layer's call with two more timer words, library attnedge.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [switch]$Half, [switch]$Feed, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; $part_ = $Feed ? 'feed' : $Half ? 'half' : 'whole'; $called = @{ whole = 'attnedge'; half = 'attnedgehalf'; feed = 'attnedgefeed' }[$part_]
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/../ring-stream/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
foreach ($part in 'Kernels', 'Rows', 'Folds', 'Heads', 'Pairs') { $path = Join-Path (Split-Path $env:POWERML_PSC) "transfer/hexagon-kernels/$part.ps1"; if (!(Test-Path -LiteralPath $path)) { throw "This PSC has no $part.ps1." }; . $path }
. "$PSScriptRoot/Edge.Program.ps1"
if ([AttentionCall]::Fast().End -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
$made = New-AttentionCallSteps -Which $part_; $given = 4096 + 4096 + (Get-AttentionCallStream $part_) + 4 * [AttentionCall]::ChunkBytes
$layout = [ordered]@{ Tiles = 1; InputBytes = [AttentionCall]::XBytes + 128 + 16384; WeightBytes = $given; ParameterBytes = 4096; OutputBytes = $made.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $made.OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $made.Job $layout); $first = $front.IndexOf($made.Job[0]); for ($i = 0; $i -lt $made.Job.Length; $i++) { if (![object]::ReferenceEquals($front[$first + $i], $made.Job[$i])) { throw 'The wrapper changed the job steps.' } }
# the routines' steps in packets, as PSC's own kernel test packs them
$tail = [Collections.Generic.List[object]]::new()
foreach ($part in $made.Parts) { $list = [HexagonStep]::FromTables($script:Hexagon, [object[]]$part.Steps); if ($part.Mode -eq 'Group') { $list = [HexagonPackets]::Group($script:Hexagon, $list, [HexagonPacketOptions]::Create(4, 31, $true)) }; $tail.AddRange($list) }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${called}_skel.so", "bg_${called}_skel_handle_invoke", [HexagonStep[]]([HexagonStep[]][HexagonStep]::FromTables($script:Hexagon, [object[]]$front) + [HexagonStep[]]$tail.ToArray())) }
# the hands' start, from where each add-pc stands: found in the built library, then built again with it
$library_ = Build; $deltas = foreach ($one in $made.Wired) { [long]$library_.Layout.Labels[$one.To] - [long]$library_.Layout.At[$first + $one.At] }
for ($n = 0; $n -lt $made.Wired.Length; $n++) { $at = $first + $made.Wired[$n].At; $front[$at + 1].i = $deltas[$n] -band 65535; $front[$at + 2].i = ($deltas[$n] -shr 16) -band 65535 }
$library_ = Build; for ($n = 0; $n -lt $made.Wired.Length; $n++) { if ([long]$library_.Layout.Labels[$made.Wired[$n].To] - [long]$library_.Layout.At[$first + $made.Wired[$n].At] -ne $deltas[$n]) { throw 'The layout moved.' } }
# the matrix unit's weight word, as 2-bit weights
[byte[]]$bytes = $library_.Bytes; [uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $bytes.Length; $i += 4) { if ([BitConverter]::ToUInt32($bytes, $i) -eq $known) { $i } }
if ($where.Count -ne $made.Multiplies) { throw "The weight.n word stands $($where.Count) times, not $($made.Multiplies)." }; foreach ($spot in $where) { $bytes[$spot] = $loads['c'] }
[IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($bytes.Length) Steps=$($front.Length + $tail.Count) GivenBytes=$given and more VtcmUsed=$([AttentionCall]::Fast().End) ThreadDeltas=$($deltas -join ',') PscSHA256=$($script:Psc.SHA256)"
