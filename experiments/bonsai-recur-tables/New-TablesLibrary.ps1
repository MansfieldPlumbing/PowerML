#requires -Version 7.4
<#
.SYNOPSIS
Emits a Hexagon V73 library for the 48 recurrent layers of Bonsai 2.5 27B, one for all of them, for 64 or 128 rows: with -Layer a whole layer in one call, x in and x2 out.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything, and everything that says what to emit is compiled by PSC first: the typed classes in PSC's transfer/hexagon-kernels/bonsai (RecurLine.Program.ps1, OutLine.Program.ps1,
RecurrentLayer.Program.ps1), whose heads say what stands in the buffers and the record. About a minute the first time on a 4-core Linux machine, then 0.5 s a library. Test-Tables.ps1 runs the same steps in QEMU.
../ring-stream/Invoke-RingStream.ps1 -Check builds and runs it on New-TablesFixture.ps1's folder by way of New-TablesoneLibrary.ps1, New-LayertwoLibrary.ps1 and the others.

Without a switch: the matrices before the recurrence. -Recurrence goes on through the recurrence, -Half through out_proj, -Layer through the feed-forward half. -OutProj is out_proj alone.
-Laps, from -Recurrence on: also counts the ticks that each vector thread spends in each part of a head; the host prints them as laps=. -Pause: how many cycles a thread that waits stands still between two looks.
-Turn, with -Layer: the matrix unit also does the feed-forward half's transform of gate times up (PSC's Turns.ps1). Same fixtures, same library name. -Highest: the highest core clock in place of TURBO. Neither has run on a phone.
#>
param([Parameter(Mandatory)][string]$Out, [string]$Base, [Parameter(Mandatory)][string]$PscPath, [ValidateRange(1, 2)][int]$RowGroups = 1, [switch]$Recurrence, [switch]$OutProj, [switch]$Half, [switch]$Layer, [switch]$Turn, [switch]$Highest, [switch]$Early, [switch]$Crew, [switch]$Laps, [ValidateRange(1, 255)][int]$Pause = 255, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'; if ($Turn -and !$Layer) { throw 'Only a whole layer has a feed-forward half: -Turn goes with -Layer.' }; $part = $Layer ? 'layer' : $Half ? 'half' : $OutProj ? 'out' : $Recurrence ? 'recur' : 'tables'; $programs = "$(Split-Path (Resolve-Path -LiteralPath $PscPath).Path)/transfer/hexagon-kernels/bonsai"; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName
$null = & "$programs/New-ProgramAssembly.ps1" -Psc $PscPath -Name BonsaiRecurrent -Source ('RecurLine.Program', 'OutLine.Program', 'RecurrentLayer.Program' | ForEach-Object { "$programs/$_.ps1" }) -OutputDirectory "$PSScriptRoot/../../build/bonsai-programs"; $clock = [Diagnostics.Stopwatch]::StartNew()
$tables = [TablesCall]; $outs = [OutCall]; $all = [RecurrentLayer]; $given = $tables::Given(); $in = $RowGroups * $tables::XBytes + 128 + $tables::KeptBytes; $called = "$part$(@('one', 'two')[$RowGroups - 1])"
if ($part -eq 'out') { $program = [OutLineProgram]::new($RowGroups, 4, 8, 4, $VtcmBytes, 0, $false, $false, $false); $given = $outs::Given(); $in = $RowGroups * ($outs::XBytes + $outs::EBytes) + 128 }
elseif ($part -in 'half', 'layer') { $program = [RecurrentLayerProgram]::new($RowGroups, [bool]$Layer, $true, $VtcmBytes, $false, $false); $given = $Layer ? $all::GivenFeed() + 4096 + [LineCall]::Record() : $all::Given() + $outs::Given(); $in = $all::InputBytes($RowGroups) }
else { $program = [RecurLineProgram]::new($RowGroups, 32, 8, 4, 4, $VtcmBytes, [bool]$Recurrence, $false, $false, $false, $false); if ($Recurrence) { $in += [RecurCall]::TableBytes } }
# 31: the packer's rules of the libraries that ran on the phone
$program.Pause = $Pause; if ($part -notin 'tables', 'out') { $program.Laps = [bool]$Laps }; if ($part -eq 'layer') { $program.Turned = [bool]$Turn }; if ($part -in 'half', 'layer') { $program.Early = [bool]$Early; $program.Crew = [bool]$Crew }; $program.Highest = [bool]$Highest; $program.Build(); $library = [ProgramLibrary]::Make($program, $called, $in, 4096 + $given, $program.OutputBytes(), $VtcmBytes, 0xF1, 31); [IO.File]::WriteAllBytes("$Out/libbg_${called}_skel.so", $library.Bytes)
"$called Library SHA256=$((Get-FileHash "$Out/libbg_${called}_skel.so").Hash) Bytes=$($library.Bytes.Length) GivenBytes=$(4096 + $given) ThreadDeltas=$($library.Deltas -join ',') PscSHA256=$((Get-FileHash -LiteralPath $PscPath).Hash) Seconds=$($clock.Elapsed.TotalSeconds.ToString('0.00'))"
