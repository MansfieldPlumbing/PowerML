#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the ternary matrices before a recurrence of Bonsai 2.5 27B in one call, the same library for all 48 recurrent layers, for 64, 128 or 192 rows. Not run on a phone yet.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. The steps are Tables.Program.ps1's; Test-Tables.ps1 runs the same steps in QEMU with stand-ins for the matrix unit, the DMA and QuRT.
../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-TablesFixture.ps1's folder by way of New-TablesoneLibrary.ps1 and New-TablestwoLibrary.ps1.

Buffers: 1: x in 2^-20 (5,120 int32 a row), then words: 1 digests (1, or 2 with all rows written out), 2 the layer's number, 3 how many tiles to keep ahead of the matrix unit, 4 the kept rows' unit; 128 bytes behind them the filter's three rows,
384 bytes for each 32 of the 10,240 channels. 2, from 4,096: what New-TablesRecord makes. 4: record (0 and 8 ticks, 44 done: 1, 2 when a thread gave up waiting, 3 when what is given isn't this; 176 which wait gave up, 184 the unit of
the three rows that go out), from 4,096 the digests (128 bytes for each block of finished rows, the eighteenth the kept rows'), from 8,192 the kept rows, then stacks, counters, and the finished rows.

The first thread's ticks, record words from 1,024: until the hands may start, waiting for a tile as bytes, for a free place for sums, for codes, -, after the last tile, -, what isn't a wait, before and behind. Each hand's from 1,280, 128
bytes apart: making tiles at 16, finishing them at 20, using blocks at 24.

-Recurrence: the call goes on through the recurrence (Recurrence.Steps.ps1). Buffer 1 then ends with the 48 tables, 128 by 128 half floats each, 256 times their size, in tiles of 32 by 32; 4 has, in place of the finished rows, what goes
on to out_proj (1,024 columns of all rows after another, int32 in 2^-23, out_proj's signs in them), then the tables after these rows. Word 1,048 has the unit's ticks for the recurrence. By way of New-RecuroneLibrary.ps1 and New-RecurtwoLibrary.ps1.

-Half: the tables' matrices, the recurrence and out_proj in one call, x in and x1 out (Half.Program.ps1), by way of New-HalfoneLibrary.ps1 and New-HalftwoLibrary.ps1. Buffer 1 as with -Recurrence; 4 ends with out_proj's output.

-OutProj: the matrix behind the recurrence instead (Out.Program.ps1), by way of New-OutoneLibrary.ps1 and New-OuttwoLibrary.ps1. Buffer 1: x, then the heads' numbers, 1,024 columns of all rows after another, then the words, the fourth what
1 is worth in them, as a float. 2, from 4,096: what New-OutRecord makes. 4: the same record, digests of the codes and of x from 4,096, and x from 8,192. Each hand's ticks: making tiles, adding to x, and making codes.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(1, 3)][int]$RowGroups = 1, [ValidateSet(16, 32)][int]$Places = 32, [ValidateSet(2, 4)][int]$Ring = 4, [ValidateSet(4, 8)][int]$Tiles = 8, [ValidateSet(2, 4)][int]$Slots = 4, [long]$VtcmBytes = 8388608, [switch]$Recurrence, [switch]$OutProj, [switch]$Half)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; $count = $RowGroups; $form_ = @{ Places = $Places; Ring = $Ring; Bytes = $Tiles; Slots = $Slots }; $called = "$($Half ? 'half' : $OutProj ? 'out' : $Recurrence ? 'recur' : 'tables')$(@('one', 'two', 'three')[$count - 1])"
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/../ring-stream/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
foreach ($part in 'Kernels', 'Rows', 'Folds', 'Heads', 'Pairs', 'Sums', 'Unpack', 'Short', 'Halves', 'Loops', 'Taps', 'Recurrence') { $path = Join-Path (Split-Path $env:POWERML_PSC) "transfer/hexagon-kernels/$part.ps1"; if (!(Test-Path -LiteralPath $path)) { throw "This PSC has no $part.ps1." }; . $path }
. "$PSScriptRoot/Tables.Program.ps1"; . "$PSScriptRoot/Out.Program.ps1"; . "$PSScriptRoot/Half.Program.ps1"
$made = $Half ? (New-HalfSteps -Groups $count -VtcmBytes $VtcmBytes -Form $form_) : $OutProj ? (New-OutSteps -Groups $count -Places ([Math]::Min($Places, 4)) -Ring $Ring -Bytes $Tiles -VtcmBytes $VtcmBytes) : (New-TablesSteps -Groups $count @form_ -Recurrence:$Recurrence -VtcmBytes $VtcmBytes); $given = 4096 + ($Half ? (Get-HalfGiven) + [OutCall]::Given() : $OutProj ? [OutCall]::Given() : [TablesCall]::Given())
$layout = [ordered]@{ Tiles = 1; InputBytes = $OutProj ? $count * ([OutCall]::XBytes + [OutCall]::EBytes) + 128 : $count * [TablesCall]::XBytes + 128 + [TablesCall]::KeptBytes + ($Recurrence -or $Half ? 1572864 : 0); WeightBytes = $given; ParameterBytes = 4096; OutputBytes = $made.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $made.OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $made.Job $layout); $first = $front.IndexOf($made.Job[0]); for ($i = 0; $i -lt $made.Job.Length; $i++) { if (![object]::ReferenceEquals($front[$first + $i], $made.Job[$i])) { throw 'The wrapper changed the job steps.' } }
# the routines' steps in packets, as PSC's own kernel test packs them
$tail = [Collections.Generic.List[object]]::new()
foreach ($part in $made.Parts) { $list = [HexagonStep]::FromTables($script:Hexagon, [object[]]$part.Steps); if ($part.Mode -ne 'Plain') { $list = [HexagonPackets]::Group($script:Hexagon, $list, [HexagonPacketOptions]::Create(4, ($part.Mode -eq 'Lanes' ? 63 : 31), $true)) }; $tail.AddRange($list) }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${called}_skel.so", "bg_${called}_skel_handle_invoke", [HexagonStep[]]([HexagonStep[]][HexagonStep]::FromTables($script:Hexagon, [object[]]$front) + [HexagonStep[]]$tail.ToArray())) }
# the hands' start, from where each add-pc stands: found in the built library, then built again with it
$library_ = Build; $deltas = foreach ($one in $made.Wired) { [long]$library_.Layout.Labels[$one.To] - [long]$library_.Layout.At[$first + $one.At] }
for ($n = 0; $n -lt $made.Wired.Length; $n++) { $at = $first + $made.Wired[$n].At; $front[$at + 1].i = $deltas[$n] -band 65535; $front[$at + 2].i = ($deltas[$n] -shr 16) -band 65535 }
$library_ = Build; for ($n = 0; $n -lt $made.Wired.Length; $n++) { if ([long]$library_.Layout.Labels[$made.Wired[$n].To] - [long]$library_.Layout.At[$first + $made.Wired[$n].At] -ne $deltas[$n]) { throw 'The layout moved.' } }
# the matrix unit's weight word: bytes with a sign and a size
[byte[]]$bytes = $library_.Bytes; [uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $bytes.Length; $i += 4) { if ([BitConverter]::ToUInt32($bytes, $i) -eq $known) { $i } }
if ($where.Count -ne $made.Multiplies) { throw "The weight.n word stands $($where.Count) times, not $($made.Multiplies)." }; foreach ($spot in $where) { $bytes[$spot] = $loads['sm'] }
[IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($bytes.Length) Steps=$($front.Length + $tail.Count) GivenBytes=$given and more VtcmUsed=$($made.VtcmUsed) ThreadDeltas=$($deltas -join ',') PscSHA256=$($script:Psc.SHA256)"
