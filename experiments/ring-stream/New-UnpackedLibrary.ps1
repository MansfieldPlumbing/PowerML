#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that times the unpacking of 2-bit weights with their scales into 8-bit ones: alone, and beside the matrix unit and the copies. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. The steps are ../bonsai-unpack/Unpacked.Program.ps1's, one library for all cases; ../bonsai-unpack/New-UnpackedFixture.ps1 writes the cases and, with
-Test, runs them in QEMU with stand-ins for the matrix unit, the DMA and QuRT. ../bonsai-unpack/README.md says what comes back.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; $called = 'unpacked'
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
$path = Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Unpack.ps1'; if (!(Test-Path -LiteralPath $path)) { throw 'This PSC has no Unpack.ps1.' }; . $path
. "$PSScriptRoot/../bonsai-unpack/Unpacked.Program.ps1"; if ([UnpackedCall]::Fast().End -gt $VtcmBytes) { throw 'The parts do not fit in fast memory.' }
$made = New-UnpackedSteps; $given = 4096 + [UnpackedCall]::Stream + 256 * [UnpackedCall]::BiteBytes
$layout = [ordered]@{ Tiles = 1; InputBytes = [UnpackedCall]::InBytes; WeightBytes = $given; ParameterBytes = 4096; OutputBytes = $made.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $made.OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $made.Job $layout); $first = $front.IndexOf($made.Job[0]); for ($i = 0; $i -lt $made.Job.Length; $i++) { if (![object]::ReferenceEquals($front[$first + $i], $made.Job[$i])) { throw 'The wrapper changed the job steps.' } }
# the routines' steps in packets, as PSC's own kernel test packs them
$tail = [Collections.Generic.List[object]]::new()
foreach ($part in $made.Parts) { $list = [HexagonStep]::FromTables($script:Hexagon, [object[]]$part.Steps); if ($part.Mode -eq 'Group') { $list = [HexagonPackets]::Group($script:Hexagon, $list, [HexagonPacketOptions]::Create(4, 31, $true)) }; $tail.AddRange($list) }
function Build { [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${called}_skel.so", "bg_${called}_skel_handle_invoke", [HexagonStep[]]([HexagonStep[]][HexagonStep]::FromTables($script:Hexagon, [object[]]$front) + [HexagonStep[]]$tail.ToArray())) }
# the hands' start, from where each add-pc stands: found in the built library, then built again with it
$library_ = Build; $deltas = foreach ($one in $made.Wired) { [long]$library_.Layout.Labels[$one.To] - [long]$library_.Layout.At[$first + $one.At] }
for ($n = 0; $n -lt $made.Wired.Length; $n++) { $at = $first + $made.Wired[$n].At; $front[$at + 1].i = $deltas[$n] -band 65535; $front[$at + 2].i = ($deltas[$n] -shr 16) -band 65535 }
$library_ = Build; for ($n = 0; $n -lt $made.Wired.Length; $n++) { if ([long]$library_.Layout.Labels[$made.Wired[$n].To] - [long]$library_.Layout.At[$first + $made.Wired[$n].At] -ne $deltas[$n]) { throw 'The layout moved.' } }
# the matrix unit's weight word becomes weight.sm
[byte[]]$bytes = $library_.Bytes; [uint32]$known = 0x920CEDE1L; [int[]]$where = for ([int]$i = 0; $i -lt $bytes.Length; $i += 4) { if ([BitConverter]::ToUInt32($bytes, $i) -eq $known) { $i } }
if ($where.Count -ne $made.Multiplies) { throw "The weight.n word stands $($where.Count) times, not $($made.Multiplies)." }; foreach ($spot in $where) { $bytes[$spot] = $loads['sm'] }
[IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($bytes.Length) Steps=$($front.Length + $tail.Count) GivenBytes=$given VtcmUsed=$([UnpackedCall]::Fast().End) ThreadDeltas=$($deltas -join ',') PscSHA256=$($script:Psc.SHA256)"
