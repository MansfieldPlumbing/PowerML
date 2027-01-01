#requires -Version 7.4
<#
.SYNOPSIS
Emits one Hexagon V73 library that runs two stages of layer 0 in one call, the second reading what the first wrote. NOT RUN on a phone.
.DESCRIPTION
Experiment only. The parts are the other libraries' own steps (their -Part), one after the other on one thread, labels kept apart; between them only the three buffer
pointers move (r20 the input, r21 the tables, r23 the output). One thread, no packets: its time says nothing about speed.
  recallturn  the recurrence (New-RecallLibrary.ps1), then stage 4's input codes from its result (New-RowLibrary.ps1 -Turn). The result is int32 2^-18 in both.
  joinrow     the residual add and the floats (New-JoinLibrary.ps1), then the second norm's row step on those floats (New-RowLibrary.ps1).
The second part's output starts 4,096 bytes after the first's ends; those bytes stay zero.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][ValidateSet('recallturn', 'joinrow')][string]$Which, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"
$with = @{ Out = $Out; Base = $Base; PscPath = $PscPath; Part = $true }
# second: where the second part's record would stand in the output (its results start 4,096 further); input: where it reads, in the output; tables: how far its tables are
if ($Which -eq 'recallturn') {
    [long]$second = 4722688; [long]$input2 = 4096; [long]$tables2 = 2048; [long]$work = $second + 450688
    $one = & "$PSScriptRoot/New-RecallLibrary.ps1" @with -WorkAt $work; $two = & "$PSScriptRoot/New-RowLibrary.ps1" @with -Turn
    $sizes = @{ InputBytes = 7364608; WeightBytes = 32768; OutputBytes = $work + 77696 }
} else {
    [long]$second = 2625792; [long]$input2 = 1314816; [long]$tables2 = 0
    $one = & "$PSScriptRoot/New-JoinLibrary.ps1" @with; $two = & "$PSScriptRoot/New-RowLibrary.ps1" @with
    $sizes = @{ InputBytes = 2621440; WeightBytes = 65536; OutputBytes = $second + 376960 }
}
function Add-Part([string]$prefix, [hashtable[]]$steps) {
    foreach ($step_ in $steps) { $copy_ = $step_.Clone(); if ($copy_.Op -eq 'label') { $copy_.Name = "$prefix$($copy_.Name)" } elseif ($copy_.ContainsKey('Label')) { $copy_.Label = "$prefix$($copy_.Label)" }; $j.Add($copy_) }
}
& $label 'connected_job'; & $enter 0; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
Add-Part 'a_' $one
& $place 20 23 $input2; if ($tables2) { & $place 21 21 $tables2 }; & $place 23 23 $second
Add-Part 'b_' $two
& $place 23 23 (-$second)
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$layout = [ordered]@{ Tiles = 1; InputBytes = $sizes.InputBytes; WeightBytes = $sizes.WeightBytes; ParameterBytes = 4096; OutputBytes = $sizes.OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $sizes.OutputBytes / 2; ResidentPayloads = $true }
$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_${Which}_skel.so", "bg_${Which}_skel_handle_invoke", [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_${Which}_skel.so", [byte[]]$made.Bytes)
"$Which Library SHA256=$((Get-FileHash "$Out/libbg_${Which}_skel.so").Hash) Bytes=$($made.Bytes.Length) PscSHA256=$($script:Psc.SHA256)"