#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that asks how the vector unit's IEEE float steps round, and how fast they come one behind the other. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything; steps that its catalog doesn't have are written as another step whose word is then replaced (words from LLVM 18). One thread.
First eleven steps, each on 64 vectors of numbers of its own. Then four loops of 100,000 packets and 25,000 ends of a loop, for their time: record words from 1,024, ticks before and after each, 8 bytes a number.
  0 two sums of products of halves (vdmpy, added to a float) and a load in each packet, eight sums by turns, as a recurrence's solve has it   1 the same work with whole numbers (vmpy of int16 by a register, one in a packet)
  2 a float sum that needs the one before it   3 a float product and a float sum that needs it, by turns
The buffers: 1: 11 x 4 x 8,192 bytes. 4: record, from 4,096 the answers, 11 x 2 x 8,192.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; . "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
# the step's word with d = 3 or 5:4, s = 1, t = 2, and whether it makes two vectors
$asked = @(@(0x1F82E1C3L, $false), @(0x1F82E123L, $false), @(0x1C42E163L, $false), @(0x1F82E144L, $true), @(0x1C42E124L, $true), @(0x1F62E123L, $false), @(0x1E04E184L, $true), @(0x1E05E163L, $false), @(0x1E05E123L, $false), @(0x1E05E183L, $false), @(0x1E05E143L, $false))
[long]$InBytes = 11 * 32768; [long]$AnswerBytes = 11 * 16384; [long]$InAt = 0; [long]$AnswersAt = 524288; [long]$OutputBytes = 4096 + $AnswerBytes; [int]$Turns = 25000
$layout = [ordered]@{ Tiles = 1; InputBytes = $InBytes; WeightBytes = 4096 + 128; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$clock = { param([int]$n) & $op @{Op = 'syncht' }; & $op @{Op = 'hwticks'; d = 0 }; & $place 2 23 1024; & $op @{Op = 'store-d'; s = 2; t = 0; Offset = (8 * $n) } }
$times = { param([string]$name) & $imm 2 $Turns; & $op @{Op = 'loop0-r'; s = 2; Label = $name }; & $label $name }

# r18 fast memory, r20 buffer 1, r23 the record
& $label 'connected_job'; & $enter 0
& $place 0 18 $InAt; & $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $imm 2 $InBytes; & $copy; & $op @{Op = 'syncht' }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }; & $place 4 18 $InAt; & $place 5 18 $AnswersAt
foreach ($n in 0..10) {
    foreach ($q in 1..3) { & $place (5 + $q) 4 (8192 * $q) }; & $place 9 5 8192; & $imm 2 64; & $op @{Op = 'loop0-r'; s = 2; Label = "step$n" }; & $label "step$n"
    & $op @{Op = 'vload'; d = 1; s = 4; Offset = 0 }; & $op @{Op = 'vload'; d = 2; s = 6; Offset = 0 }; & $op @{Op = 'vload'; d = 3; s = 7; Offset = 0 }; & $op @{Op = 'vload'; d = 4; s = 7; Offset = 0 }; & $op @{Op = 'vload'; d = 5; s = 8; Offset = 0 }
    & $op @{Op = 'vadd-sf'; d = 3; s = 1; t = 2 }
    & $op @{Op = 'vstore'; s = 5; t = ($asked[$n][1] ? 4 : 3); Offset = 0 }; if ($asked[$n][1]) { & $op @{Op = 'vstore'; s = 9; t = 5; Offset = 0 } }; foreach ($r in 4, 5, 6, 7, 8, 9) { & $op @{Op = 'addi'; d = $r; s = $r; i = 128 } }; & $op @{Op = 'endloop0' }
    & $op @{Op = 'addi'; d = 4; s = 8; i = 0 }; & $op @{Op = 'addi'; d = 5; s = 9; i = 0 }
}
& $place 4 18 $InAt; foreach ($v in 0..15) { & $op @{Op = 'vxor'; d = $v; s = $v; t = $v } }; & $imm 6 0x00010001; & $op @{Op = 'vsplat'; d = 20; s = 6 }; & $op @{Op = 'vsplat'; d = 21; s = 6 }
& $clock 0; & $times 'halves'; foreach ($q in 0..3) { & $op @{Op = 'vsub-sf'; d = $q; s = (8 + ($q + 3) % 4); t = 20; Pack = 1 }; & $op @{Op = 'vsub-sf'; d = (4 + $q); s = (8 + ($q + 3) % 4); t = 21; Pack = 1 }; & $op @{Op = 'vload'; d = (8 + $q); s = 4; Offset = (128 * $q) } }; & $op @{Op = 'endloop0' }; & $clock 1
& $clock 2; & $times 'whole'; foreach ($q in 0..3) { & $op @{Op = 'vmpy-acc-ww-h-r'; d = (2 * $q); s = (8 + ($q + 3) % 4); t = 6; Pack = 1 }; & $op @{Op = 'vload'; d = (8 + $q); s = 4; Offset = (128 * $q) } }; & $op @{Op = 'endloop0' }; & $clock 3
foreach ($v in 0..2) { & $op @{Op = 'vxor'; d = $v; s = $v; t = $v } }
& $clock 4; & $times 'chain'; foreach ($q in 0..3) { & $op @{Op = 'vadd-sf'; d = 0; s = 0; t = 1 } }; & $op @{Op = 'endloop0' }; & $clock 5
& $clock 6; & $times 'both'; foreach ($q in 0..1) { & $op @{Op = 'vmpy-sf'; d = 2; s = 0; t = 1 }; & $op @{Op = 'vadd-sf'; d = 0; s = 2; t = 1 } }; & $op @{Op = 'endloop0' }; & $clock 7
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }
& $place 0 23 4096; & $place 1 18 $AnswersAt; & $imm 2 $AnswerBytes; & $copy; & $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_vectorfloat_skel.so', 'bg_vectorfloat_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)); [byte[]]$library = $made.Bytes
# the eleven steps stand in order; in the first loop a difference of floats becomes vdmpy(s.hf, t.hf) added to d.sf: the same registers and packet bits, another code
[int]$n = 0; [int]$many = 0
for ([int]$i = 0; $i -lt $library.Length; $i += 4) {
    [long]$word = [BitConverter]::ToUInt32($library, $i)
    if ($word -eq 0x1F82E1C3L) { [BitConverter]::GetBytes([uint32]$asked[$n][0]).CopyTo($library, $i); $n++ } elseif (($word -band 0xFFE020E0L) -eq 0x1F8020E0L) { [BitConverter]::GetBytes([uint32](($word -band 0x001FDF1FL) -bor 0x1C402060L)).CopyTo($library, $i); $many++ }
}
if ($n -ne 11 -or $many -ne 8) { throw "$n and $many words changed, not 11 and 8." }
[IO.File]::WriteAllBytes("$Out/libbg_vectorfloat_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_vectorfloat_skel.so").Hash) Bytes=$($library.Length) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
