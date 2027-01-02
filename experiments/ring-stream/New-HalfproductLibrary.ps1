#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library that asks what the matrix unit does with half precision numbers, and how long it takes. NOT RUN on a phone.
.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. One thread, no copies while the clock runs. 16 sets of 32 rows by 32 outputs; each adds up 4 or 64 tiles of 32 inputs (the fixture says which), then one store in half
precision. In fast memory all the time; all sets again and again. Ticks of 19.2 MHz around all: record words 0 and 8.
The buffers: 1: rows, 2,048 bytes a tile, set after set; then tiles a set and how often all sets are done. 2, from 4,096: the output table, from 2,048 the weights. 4: record, from 4,096 the answers, 2,048 a set.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [long]$VtcmBytes = 8388608)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base; . "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"; . "$Base/yue2/phone-test/LowBit.Common.ps1"
[long]$Bytes = 2097152; [long]$AnswerBytes = 32768; [long]$AnswersAt = 2048; [long]$RowsAt = 131072; [long]$WeightsAt = 4194304; [long]$OutputBytes = 4096 + $AnswerBytes
$layout = [ordered]@{ Tiles = 1; InputBytes = $Bytes + 128; WeightBytes = 4096 + 2048 + $Bytes; ParameterBytes = 4096; OutputBytes = $OutputBytes; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = $OutputBytes / 2; ResidentPayloads = $true }
$with = { param([int]$r, [int]$by) & $op @{Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 } }

# r18 fast memory, r20 buffer 1, r21 buffer 2, r23 the record
& $label 'connected_job'; & $enter 0
& $place 0 18 0; & $place 1 21 4096; & $imm 2 2048; & $copy
& $place 0 18 $WeightsAt; & $place 1 21 (4096 + 2048); & $imm 2 $Bytes; & $copy
& $place 0 18 $RowsAt; & $op @{Op = 'addi'; d = 1; s = 20; i = 0 }; & $imm 2 $Bytes; & $copy
& $op @{Op = 'syncht' }
& $place 1 20 $Bytes; & $read 22 1 0; & $read 16 1 4; & $op @{Op = 'lsr-i'; d = 22; s = 22; i = 2 }; & $op @{Op = 'imm'; d = 28; i = 0 }; & $op @{Op = 'imm'; d = 11; i = 4094 }; & $op @{Op = 'imm'; d = 13; i = 2047 }
& $op @{Op = 'addi'; d = 7; s = 18; i = 0 }; & $op @{Op = 'mxclracc.hf' }; & $op @{Op = 'bias-mxmem2'; s = 7 }
& $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 0 }
& $label 'again'; & $place 10 18 $RowsAt; & $place 12 18 $WeightsAt; & $place 9 18 $AnswersAt; & $op @{Op = 'imm'; d = 2; i = 16 }; & $op @{Op = 'loop1-r'; s = 2; Label = 'set' }
& $label 'set'; & $op @{Op = 'loop0-r'; s = 22; Label = 'four' }
& $label 'four'; foreach ($n in 0..3) { & $with 10 2048; & $with 12 2048; & $op @{Op = 'hmx-pair'; Act = 'act-hf-single'; s = 10; t = 11; Wt = 'wt-hf'; u = 12; v = 13 } }; & $op @{Op = 'endloop0' }
& $with 9 2048; & $op @{Op = 'mxmem-after-hf'; s = 9; t = 28 }; & $op @{Op = 'endloop1' }
& $op @{Op = 'addi'; d = 16; s = 16; i = -1 }; & $op @{Op = 'imm'; d = 0; i = 0 }; & $op @{Op = 'gtu'; d = 0; s = 16; t = 0 }; & $op @{Op = 'jump-p'; u = 0; Label = 'again' }
# the last store has to have landed before the clock is read
& $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $op @{Op = 'hwticks'; d = 0 }; & $op @{Op = 'store-d'; s = 23; t = 0; Offset = 8 }
& $place 0 23 4096; & $place 1 18 $AnswersAt; & $imm 2 $AnswerBytes; & $copy
& $op @{Op = 'imm'; d = 0; i = 1 }; & $write 23 44 0; & $leave

$front = @(Get-LowBitFront $j.ToArray() $layout)
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), 'libbg_halfproduct_skel.so', 'bg_halfproduct_skel_handle_invoke', [HexagonStep]::FromTables($script:Hexagon, [object[]]$front))
[IO.File]::WriteAllBytes("$Out/libbg_halfproduct_skel.so", $made.Bytes)
"Library SHA256=$((Get-FileHash "$Out/libbg_halfproduct_skel.so").Hash) Bytes=$($made.Bytes.Length) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256)"
