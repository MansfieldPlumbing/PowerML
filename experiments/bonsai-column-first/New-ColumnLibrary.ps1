#requires -Version 7.4
<#
.SYNOPSIS
Emits ../bonsai-feed/New-FeedLibrary.ps1's library with gate and up in the order of Column.Program.ps1: -Strip 8 is column first in strips of 1,024 columns of the weight tables, 0 the original's tiles of all 5,120.
.DESCRIPTION
Experiment only, README.md. Everything else, the buffers, the record and the digests, is the original's.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(1, 4)][int]$RowGroups = 1, [ValidateSet(0, 1, 2, 4, 8)][int]$Places = 0, [ValidateSet(2, 4, 8)][int]$Ring = 8, [long]$VtcmBytes = 8388608, [ValidateSet(0, 8)][int]$Strip = 8)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; $count = $RowGroups; $places_ = $Places ? $Places : $count -gt 2 ? 2 : 4; $ring_ = $Ring; $called = "col$(@('one', 'two', 'three', 'four')[$count - 1])"
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/../ring-stream/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
foreach ($part in 'Kernels', 'Rows', 'Folds', 'Heads', 'Pairs') { $path = Join-Path (Split-Path $env:POWERML_PSC) "transfer/hexagon-kernels/$part.ps1"; if (!(Test-Path -LiteralPath $path)) { throw "This PSC has no $part.ps1." }; . $path }
. "$PSScriptRoot/Column.Program.ps1"; [FeedCall]::Use($Strip)
$made = New-FeedSteps -Groups $count -Places $places_ -Ring $ring_ -VtcmBytes $VtcmBytes; $given = 4096 + 4096 + (Get-FeedStream)
$layout = [ordered]@{ Tiles = 1; InputBytes = $count * [FeedCall]::XBytes + 128; WeightBytes = $given; ParameterBytes = 4096; OutputBytes = $made.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $made.OutputBytes / 2; ResidentPayloads = $true }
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
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($bytes.Length) Steps=$($front.Length + $tail.Count) GivenBytes=$given and more VtcmUsed=$($made.VtcmUsed) ThreadDeltas=$($deltas -join ',') PscSHA256=$($script:Psc.SHA256)"
