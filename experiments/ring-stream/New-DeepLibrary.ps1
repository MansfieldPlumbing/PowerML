#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that times the matrix unit alone with 32 and with 64 outputs a pass. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. One thread, no copies while the clock runs. A pair is two tiles of 32 outputs by 5,120 inputs by 128 rows: 640 passes of 32 outputs or 320 of 64, and twelve stores of
2,048 bytes, three bytes of every sum. Four pairs go round, all in fast memory. New-DeepFixture.ps1 says what each form is and writes the numbers. Ticks of 19.2 MHz around all pairs: record words 0 and 8.
The buffers: 1: codes, 655,360 bytes, then the form and how many pairs. 2, from 4,096: the three output tables, from 2,048 the weights (1,310,720). 4: record, from 4,096 the bytes, 24,576 a pair.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; . "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
[long]$ActBytes = 655360; [long]$WeightBytes = 1310720; [long]$PlaneBytes = 98304; [long]$WeightsAt = 131072; [long]$ActsAt = $WeightsAt + $WeightBytes; [long]$PlanesAt = $ActsAt + $ActBytes; [long]$OutputBytes = 4096 + $PlaneBytes
$layout = [ordered]@{ Tiles = 1; InputBytes = $ActBytes + 128; WeightBytes = 4096 + 2048 + $WeightBytes; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$with = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 } }
# 5,120 inputs. r10 codes, r12 weights: each goes on in the packet that used it
$adds = { param([string]$name, [string]$act, [string]$wt, [int]$step, [int]$range)
    & $op @{Op = 'imm'; d = 2; i = 20 }; & $op @{Op = 'loop0-r'; s = 2; Label = $name }; & $label $name
    foreach ($n in 0..7) { & $with 10 2048; & $with 12 $step; & $op @{Op = 'hmx-pair'; Act = $act; s = 10; t = 11; Wt = $wt; u = 12; v = $range } }; & $op @{Op = 'endloop0' } }
# three bytes of 32 outputs' sums, and the table for the first of the next
$stores = { foreach ($one in @('mxmem-after-retain-ub', 8), @('mxmem-after-retain-ub', 6), @('mxmem-after-ub', 7)) { & $with 9 2048; & $op @{Op = $one[0]; s = 9; t = 28 }; & $op @{Op = 'bias-mxmem2'; s = $one[1] } } }

# r18 fast memory, r20 buffer 1, r21 buffer 2, r23 the record
& $label 'connected_job'; & $enter 0
& $place 0 18 0; & $place 1 21 4096; & $imm 2 (2048); & $copy
& $place 0 18 $WeightsAt; & $place 1 21 (4096 + 2048); & $imm 2 $WeightBytes; & $copy
& $place 0 18 $ActsAt; & $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $imm 2 $ActBytes; & $copy
& $op @{Op = 'syncht' }
& $place 1 20 $ActBytes; & $read 22 1 0; & $read 16 1 4; & $op @{Op = 'imm'; d = 17; i = 0 }; & $op @{Op = 'imm'; d = 28; i = 0 }
& $op @{Op = 'addi'; d = 7; s = 18; i = 0 }; & $op @{Op = 'addi'; d = 8; s = 18; i = 256 }; & $op @{Op = 'addi'; d = 6; s = 18; i = 512 }; & $op @{Op = 'mxclracc' }; & $op @{Op = 'bias-mxmem2'; s = 7 }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
$forms = @('today', 'act-ub-cm', 'wt-n', 31, 1024, 13, 896), @('single', 'act-ub-single', 'wt-b-deep', 4095, 2048, 13, 2047), @('cm', 'act-ub-cm', 'wt-b-deep', 31, 2048, 13, 2047), @('sm', 'act-ub-cm', 'wt-b-deep', 31, 2048, 14, 2047)
foreach ($n in 1..3) { & $when 22 $n "form_$($forms[$n][0])" }
foreach ($one in $forms) { $name, $act, $wt, $far, $step, $range, $reach = $one
    & $label "form_$name"; & $imm 11 $far; & $imm $range $reach; & $label "next_$name"
    # pair r17 of four
    & $imm 1 327680; & $op @{Op = 'mpyi'; d = 1; s = 17; t = 1 }; & $place 4 18 $WeightsAt; & $op @{Op = 'add'; d = 4; s = 4; t = 1 }; & $imm 1 24576; & $op @{Op = 'mpyi'; d = 1; s = 17; t = 1 }; & $place 9 18 $PlanesAt; & $op @{Op = 'add'; d = 9; s = 9; t = 1 }
    foreach ($g in 0, 1) {
        & $op @{Op = 'addi'; d = 12; s = 4; i = 0 }
        foreach ($tile in 0, 1) {
            if (!$tile -or $name -eq 'today') { & $place 10 18 ($ActsAt + 327680 * $g); & $adds "adds_${name}_$g$tile" $act $wt $step $range }
            & $stores
        }
    }
    & $op @{Op = 'addi'; d = 17; s = 17; i = 1 }; & $op @{Op = 'imm'; d = 1; i = 3 }; & $op @{Op = 'and'; d = 17; s = 17; t = 1 }; & $op @{Op = 'addi'; d = 16; s = 16; i = -1 }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'gtu'; d = 0; s = 16; t = 0 }; & $op @{Op = 'jump-p'; u = 0; Label = "next_$name" }; & $jump 'timed'
}
# the last store has to have landed before the clock is read
& $label 'timed'; & $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }
& $place 0 23 4096; & $place 1 18 $PlanesAt; & $imm 2 $PlaneBytes; & $copy
& $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_deep_skel.so', 'bg_deep_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front)); [byte[]]$library = $made.Bytes
# weight.n becomes weight.sm in the first form, and weight.b:deep becomes weight.sm with the same bit in the last, the only one with r14
$changed = @{}; for ([int]$i = 0; $i -lt $library.Length; $i += 4) { $word = [BitConverter]::ToUInt32($library, $i); if ($word -eq 0x920CEDE1L) { $library[$i] = $loads['sm']; $changed['today']++ } elseif ($word -eq 0x920CEEE8L) { $library[$i] = $loads['sm'] -bor 8; $changed['sm']++ } }
if ($changed['today'] -ne 32 -or $changed['sm'] -ne 16) { throw "$($changed['today']) and $($changed['sm']) words changed, not 32 and 16." }
[IO.File]::WriteAllBytes("$Out/libbg_deep_skel.so", $library)
"Library SHA256=$((Get-FileHash "$Out/libbg_deep_skel.so").Hash) Bytes=$($library.Length) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
