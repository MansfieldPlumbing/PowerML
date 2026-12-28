#requires -Version 7.4
<#
.SYNOPSIS
Finds out what the matrix unit's small-weight loads do on a Hexagon V73, and how fast they are: builds a silent phone program, runs it and prints what came back.

.DESCRIPTION
No model: constant bytes only. One program holds three loops of one matrix multiply: weight.b, weight.n and a third one. The third is built as weight.n; for
-Load c, sc, sm, ubit or sbit the last eight bits of that one instruction word are replaced in the finished library, and the script checks that nothing else changed.
Each multiply takes 64 rows of 32 unsigned bytes. Its 32 sums a row come back whole, as three byte planes (24 bits, signed).
What to do is a list in weights.bin (tasks), so one library serves every question. The two known loads run first in every list, as controls.
The matrix unit reads only the second 4 MB page of fast memory, and all it can reach there around the weights is filled.
The instruction words are LLVM's public ones (HexagonDepInstrInfo.td); what c, sc, sm, ubit and sbit do is not documented.

.EXAMPLE
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load n -Test Values
.EXAMPLE
./New-LowBitProbe.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Test Order -Base 0 -Other 1 -End 128
#>
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,[ValidateSet('n','c','sc','sm','ubit','sbit')][string]$Load='n',
    # Values: every code alike, five lengths. First: the same with one length, if Values stopped the process. Bytes: weights of 8 bits, twelve values. Order: one code (Other) among equal ones (Base). Time: 1,000 multiplies a call.
    [ValidateSet('Values','First','Bytes','Order','Time')][string]$Test='Values',
    # The second operand of the weight load: the place of the last 128 bytes it may read.
    [int]$End=128,[ValidateRange(0,255)][int]$Base=0,[ValidateRange(0,255)][int]$Other=1,[switch]$BuildOnly,[string]$Adb)
$ErrorActionPreference='Stop'; $PowerML=(Resolve-Path -LiteralPath $PowerML).Path; $null=New-Item -ItemType Directory -Force -Path $Out; $Out=(Resolve-Path -LiteralPath $Out).Path
. "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"; . "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"
[int]$most=96; [int]$planes=3; $at=@{Records=1024;Sums=8192}; [int]$each=2048*$planes; [int]$page=4194304
$fast=@{Act=$page;Weights=$page+131072;Tables=$page+262144;Planes=$page+327680}; [int]$filled=16384
$layout=[ordered]@{Tiles=1;InputBytes=8192;WeightBytes=65536;ParameterBytes=4096;OutputBytes=[long]($at.Sums+$most*$each);VtcmBytes=8388608L;PcmOffset=0;Samples=($at.Sums+$most*$each)/2;ResidentPayloads=$true}

# ---- The tasks: 16 words each. 0 one more, 1 loop (0 weight.b, 1 weight.n, 2 the third), 2 and 3 the lengths, 4 multiplies, 5 weights, 6 and 7 one other word and its place, 8 which activations (0 all 1, 4096 input i is i+1)
$tasks=[Collections.Generic.List[object]]::new()
$task={ param([string]$What,[int]$Loop,[int]$Length,[long]$Word,[int]$Times=1,[int]$Place=-1,[long]$Odd=0,[int]$Act=0) if($Place -lt 0){ $Place=$filled-4; $Odd=$Word }; $tasks.Add([pscustomobject]@{What=$What;Words=[uint32[]]@(1,$Loop,31,$Length,$Times,$Word,$Odd,$Place,$Act,0,0,0,0,0,0,0)}) }
$codes=0L,0x55555555L,0xAAAAAAAAL,0xFFFFFFFFL
& $task 'control weight.b, bytes 01' 0 896 0x01010101L; & $task 'control weight.n, bytes 11' 1 384 0x11111111L
& $task 'control weight.b, bytes 01, inputs 1..32' 0 896 0x01010101L -Act 4096; & $task 'control weight.n, bytes 11, inputs 1..32' 1 384 0x11111111L -Act 4096
if($Load -eq 'n' -and $Test -eq 'Values'){ foreach($v in 0..15){ & $task "weight.n, nibbles $($v.ToString('X'))" 2 384 ([long]$v*0x11111111L) } }
elseif($Test -eq 'Bytes'){ foreach($v in 0,1,2,3,0x40,0x7F,0x80,0x81,0x82,0xC0,0xFE,0xFF){ & $task ("weight.$Load, end $End, bytes {0:X2}" -f $v) 2 $End ([long]$v*0x01010101L) } }
elseif($Test -eq 'First'){ foreach($w in $codes){ & $task ("weight.$Load, end $End, bytes {0:X2}" -f ($w -band 255)) 2 $End $w } }
elseif($Test -eq 'Values'){ foreach($e in 128,0,256,384,896){ foreach($w in $codes){ & $task ("weight.$Load, end $e, bytes {0:X2}" -f ($w -band 255)) 2 $e $w } } }
if($Test -eq 'Order'){ [int]$bits=@{n=4;c=2;sc=2;sm=8;ubit=1;sbit=1}[$Load]; if([Math]::Max($Base,$Other) -ge (1 -shl $bits)){ throw "A code of weight.$Load has $bits bits." }; [long]$all=0; for([int]$b=0;$b -lt 32;$b+=$bits){ $all=$all -bor ([long]$Base -shl $b) }
    & $task "weight.$Load, all code $Base, inputs 1..32" 2 $End $all -Act 4096
    foreach($p in @(0..15)+@(16,31,32,33,64,128,256,480,512,768,992,1023)){ [int]$bit=$p*$bits; [int]$shift=$bit%32; [long]$one=($all -band (0xFFFFFFFFL -bxor (([long](1 -shl $bits)-1) -shl $shift))) -bor ([long]$Other -shl $shift); & $task "weight.$Load, code $Other at $p" 2 $End $all -Place (4*[int][Math]::Floor($bit/32)) -Odd $one -Act 4096 } }
if($Test -eq 'Time'){ foreach($round in 1..15){ & $task 'time weight.b' 0 896 0x01010101L 1000; & $task 'time weight.n' 1 384 0x11111111L 1000; & $task "time weight.$Load" 2 ($Load -eq 'n' ? 384 : $End) ($Load -eq 'n' ? 0x11111111L : 0x55555555L) 1000 } }
if($tasks.Count -ge $most){ throw "Too many tasks: $($tasks.Count)." }

# ---- The program. The wrapper gives r18 fast memory, r20 the activations, r21 the tasks, r22 the tables, r23 what comes back.
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$place={ param([int]$r,[int]$from,[long]$offset) [int]$with=$r -eq $from ? 15 : $r; & $imm $with $offset; & $op @{Op='add';d=$r;s=$from;t=$with} }
$read={ param([int]$d,[int]$s,[int]$o) & $op @{Op='load';d=$d;s=$s;Offset=$o} }; $write={ param([int]$s,[int]$o,[int]$t) & $op @{Op='store';s=$s;t=$t;Offset=$o} }
$when={ param([int]$r,[int]$is,[string]$to) & $op @{Op='imm';d=0;i=$is}; & $op @{Op='eq';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # r0 is lost
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$copy={ & $op @{Op='got-call';Import='memcpy';d=14} }
& $label 'connected_job'; & $op @{Op='allocframe';Bytes=48}; foreach($k in 0..5){ & $op @{Op='store-d';s=29;t=(16+2*$k);Offset=(8*$k)} }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
& $place 0 18 $fast.Tables; & $op @{Op='addi';d=1;s=22;i=0}; & $imm 2 4096; & $copy
& $op @{Op='addi';d=16;s=21;i=0}; & $place 17 23 $at.Records; & $place 19 23 $at.Sums
& $label 'low_next'; & $read 1 16 0; & $when 1 0 'low_end'
& $place 0 18 $fast.Act; & $read 1 16 32; & $op @{Op='add';d=1;s=20;t=1}; & $imm 2 4096; & $copy
& $place 1 18 $fast.Weights; & $read 2 16 20; & $imm 3 ($filled/4); & $op @{Op='loop0-r';s=3;Label='low_fill'}; & $label 'low_fill'; & $write 1 0 2; & $op @{Op='addi';d=1;s=1;i=4}; & $op @{Op='endloop0'}
& $place 1 18 $fast.Weights; & $read 2 16 28; & $op @{Op='add';d=1;s=1;t=2}; & $read 2 16 24; & $write 1 0 2; & $read 2 1 0; & $op @{Op='syncht'}
& $place 10 18 $fast.Act; & $read 11 16 8; & $place 12 18 $fast.Weights; & $read 13 16 12; & $read 4 16 16; & $read 5 16 4
& $op @{Op='mxclracc'}; & $op @{Op='hwticks';d=24}; & $op @{Op='upcycle';d=26}
& $when 5 1 'low_n'; & $when 5 2 'low_third'
$multiply={ param([string]$name,[string]$with) & $op @{Op='loop0-r';s=4;Label=$name}; & $label $name; & $op @{Op=$with;s=10;t=11;u=12;v=13}; & $op @{Op='endloop0'} }
& $multiply 'low_b_one' 'mxmpy-w8a8-cm'; & $jump 'low_sums'
& $label 'low_n'; & $multiply 'low_n_one' 'mxmpy-w4a8-cm'; & $jump 'low_sums'
& $label 'low_third'; & $multiply 'low_third_one' 'mxmpy-w4a8-cm'
& $label 'low_sums'; & $op @{Op='imm';d=11;i=0}; & $place 8 18 $fast.Tables; & $place 9 18 $fast.Planes
foreach($p in 0..($planes-1)){ & $op @{Op='addi';d=6;s=8;i=(256*$p)}; & $op @{Op='bias-mxmem2';s=6}; & $op @{Op='addi';d=7;s=9;i=(2048*$p)}; & $op @{Op='mxmem-after-retain-ub';s=7;t=11} }
& $read 5 7 2044; & $op @{Op='syncht'}; & $op @{Op='upcycle';d=2}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub-d';d=2;s=2;t=26}; & $op @{Op='sub-d';d=0;s=0;t=24}
& $op @{Op='store-d';s=17;t=0;Offset=8}; & $op @{Op='store-d';s=17;t=2;Offset=16}; & $op @{Op='imm';d=1;i=1}; & $write 17 0 1
& $op @{Op='addi';d=0;s=19;i=0}; & $place 1 18 $fast.Planes; & $imm 2 $each; & $copy
& $op @{Op='addi';d=16;s=16;i=64}; & $op @{Op='addi';d=17;s=17;i=64}; & $place 19 19 $each; & $jump 'low_next'
& $label 'low_end'; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $write 23 44 0
foreach($k in 0..5){ & $op @{Op='load-d';d=(16+2*$k);s=29;Offset=(8*$k)} }; & $op @{Op='dealloc-return'}

# ---- The phone wrapper up to the job, as in New-MemoryProbe.ps1: this job's sizes, fast memory in pages of 4 MB, and the entry for data that stays on the phone
$w=[Collections.Generic.List[hashtable]]::new(); $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $steps=@($wrapper.Steps); [int]$start=-1
for([int]$i=0;$i -lt $steps.Count;$i++){ if($steps[$i].Op -eq 'label' -and $steps[$i].Name -eq 'connected_job'){ $start=$i; break } }; if($start -lt 0){ throw 'The wrapper has no connected_job.' }
$least=@(4,$layout.InputBytes,$layout.WeightBytes,$layout.ParameterBytes,$layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [int[]]$found=0,0,0,0
for([int]$i=0;$i -lt $start;$i++){ $step=$steps[$i].Clone()
    if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $steps[$i-1].Op -eq 'load' -and $steps[$i-1].s -eq 3){ [long]$v=$least[[int](($steps[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $steps[$i+1]=$steps[$i+1].Clone(); $steps[$i+1].i=$v -shr 16; $found[2]++ }
    elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $steps[$i+1].Op -eq 'hi' -and $steps[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$steps[$i+1].i -shl 16); [long]$new=-1
        if($step.x -eq 1 -and $v -eq $old){ $new=$layout.VtcmBytes; $found[0]++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$layout.VtcmBytes-1; $found[1]++ }
        if($new -ge 0){ $step.i=$new -band 65535; $steps[$i+1]=$steps[$i+1].Clone(); $steps[$i+1].i=$new -shr 16 } }
    if($step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $steps[$i+1].Op -eq 'imm' -and $steps[$i+1].d -eq 3 -and $i -ge 2 -and $steps[$i-1].Op -eq 'hi' -and $steps[$i-1].x -eq 1 -and $steps[$i-2].Op -eq 'lo'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $found[3]++; continue }
    $w.Add($step) }
if("$found" -ne '1 1 5 1'){ throw "The wrapper's sizes were not found ($found)." }
$front=@(Add-PowerMLResidentPayloadEntry -Steps ([hashtable[]]($w.ToArray()+$j.ToArray())) -Layout ([pscustomobject]$layout))
$made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',[HexagonStep]::FromTables($script:Hexagon,[object[]]$front)); [byte[]]$library=$made.Bytes; [byte[]]$before=$library.Clone()

# ---- The third loop's weight word: { activation; weight.n = mxmem(r12,r13) }. It stands twice in the program, first in the weight.n loop.
[uint32]$known=0x920CEDE1L; [int[]]$where=for([int]$i=0;$i -lt $library.Length;$i+=4){ if([BitConverter]::ToUInt32($library,$i) -eq $known){ $i } }; if($where.Count -ne 2){ throw "The weight.n word stands $($where.Count) times, not 2." }
$library[$where[1]]=@{n=0xE1;c=0xE2;sc=0xF0;sm=0xF1;ubit=0xE3;sbit=0xE4}[$Load]; [int]$changed=0; for([int]$i=0;$i -lt $library.Length;$i+=4){ if([BitConverter]::ToUInt32($library,$i) -ne [BitConverter]::ToUInt32($before,$i)){ $changed++ } }
if($changed -ne ($Load -eq 'n' ? 0 : 1)){ throw "$changed words changed." }

$folder="$Out/$Load-$Test-$(Get-Date -Format HHmmss)"; $null=New-Item -ItemType Directory -Force -Path $folder; [IO.File]::WriteAllBytes("$folder/libkokoro_generator_tail_skel.so",$library)
[byte[]]$list=[byte[]]::new($layout.WeightBytes); for([int]$n=0;$n -lt $tasks.Count;$n++){ [Buffer]::BlockCopy($tasks[$n].Words,0,$list,64*$n,64) }; [IO.File]::WriteAllBytes("$folder/weights.bin",$list)
[byte[]]$acts=[byte[]]::new($layout.InputBytes); for([int]$n=0;$n -lt 4096;$n++){ $acts[$n]=1; $acts[4096+$n]=($n -band 31)+1 }; [IO.File]::WriteAllBytes("$folder/activations.bin",$acts)
# A column table a plane: 32 scales, half precision, that keep bits 0, 8 or 16 and up, then 32 offsets of 0
[byte[]]$tables=[byte[]]::new($layout.ParameterBytes); foreach($p in 0..($planes-1)){ for([int]$c=0;$c -lt 32;$c++){ [BitConverter]::GetBytes([uint32]((24-8*$p) -shl 10)).CopyTo($tables,256*$p+4*$c) } }; [IO.File]::WriteAllBytes("$folder/tables.bin",$tables)
[pscustomobject]$layout|Export-Clixml -LiteralPath "$folder/runner-layout.clixml"
"Library $((Get-FileHash "$folder/libkokoro_generator_tail_skel.so").Hash), $($library.Length) bytes, words changed from the weight.n build: $changed, $($tasks.Count) tasks. PSC $((Get-FileHash $script:Psc.Path).Hash.Substring(0,16)) $($script:Psc.Commit)"; $folder
if($BuildOnly){ return }

if(!$Adb){ Import-Module "$PowerML/tools/PowerML.Evaluator.psm1" -Force; $Adb=Get-PowerMLAdbClient }
$said=[Collections.Generic.List[string]]::new()
try{ & "$PowerML/tools/Invoke-GeneratorTailProbe.ps1" -EmissionDirectory $folder -FixtureDirectory $folder -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds 60|ForEach-Object{ $said.Add([string]$_) } }catch{ $said.Add("The runner stopped: $($_.Exception.Message)") }
[string]$text=$said -join "`n"; [IO.File]::WriteAllText("$folder/runner.txt",$text); "StartupRestored: $($text -match '(?m)^StartupRestored=True')"
$path=[regex]::Match($text,'(?m)^PcmPath=(.+?)\s*$'); if(!$path.Success){ 'No answer from the program. What the runner said:'; $text; return }
[byte[]]$got=[IO.File]::ReadAllBytes($path.Groups[1].Value); if([BitConverter]::ToInt32($got,44) -ne 1){ "It did not run to its end, stage $([BitConverter]::ToInt32($got,36))."; $text; return }

# ---- What came back
$sums={ param([int]$n) [int[]]$s=[int[]]::new(2048); [int]$from=$at.Sums+$n*$each; for([int]$i=0;$i -lt 2048;$i++){ [int]$v=$got[$from+$i] -bor ([int]$got[$from+2048+$i] -shl 8) -bor ([int]$got[$from+4096+$i] -shl 16); if($v -ge 8388608){ $v-=16777216 }; $s[$i]=$v }; ,$s }
if($Test -eq 'Time'){ $rows=for([int]$n=4;$n -lt $tasks.Count;$n++){ [int]$r=$at.Records+64*$n; [int[]]$s=& $sums $n; [pscustomobject]@{What=$tasks[$n].What;Cycles=[BitConverter]::ToInt64($got,$r+16)/1000;Ns=[BitConverter]::ToInt64($got,$r+8)/19.2;Sums=(($s|Sort-Object -Unique|Select-Object -First 3) -join ' ')} }
    foreach($g in $rows|Group-Object What){ $cyc=[double[]]($g.Group.Cycles|Sort-Object); $nsec=[double[]]($g.Group.Ns|Sort-Object); "{0}: {1} rounds of 1,000. Cycles a multiply: median {2:0.00}, slowest {3:0.00}, first {4:0.00}. Nanoseconds: median {5:0.0}, slowest {6:0.0}. Sums {7}" -f $g.Name,$cyc.Length,$cyc[[int][Math]::Floor($cyc.Length/2)],$cyc[-1],$g.Group[0].Cycles,$nsec[[int][Math]::Floor($nsec.Length/2)],$nsec[-1],(($g.Group.Sums|Sort-Object -Unique) -join ' / ') } }
[int[]]$plain=$null; [int]$shown=$Test -eq 'Time' ? 4 : $tasks.Count
for([int]$n=0;$n -lt $shown;$n++){ [int[]]$s=& $sums $n; [int[]]$kinds=$s|Sort-Object -Unique
    if($Test -eq 'Order' -and $tasks[$n].What -like "*all code*"){ $plain=$s }
    if($plain -and $tasks[$n].What -like '*code * at *'){ # a tile of bytes: position p, output c at 128 (p/4) + 4 c + p%4
        $moved=[ordered]@{}; [int]$count=0; for([int]$i=0;$i -lt 2048;$i++){ if($s[$i] -ne $plain[$i]){ $count++; [string]$key="output $([int][Math]::Floor(($i%128)/4)) by $($s[$i]-$plain[$i])"; $moved[$key]=1+[int]$moved[$key] } }
        '{0,-40} {1}' -f $tasks[$n].What,($count ? (($moved.GetEnumerator()|Select-Object -First 6|ForEach-Object{ "$($_.Key) in $($_.Value) rows" }) -join ', ') : 'nothing moved') }
    else{ '{0,-46} {1}' -f $tasks[$n].What,($kinds.Count -le 6 ? "sums $($kinds -join ' ')$(if($kinds.Count -eq 1){ ', a weight '+($kinds[0]/($tasks[$n].Words[8] ? 528 : 32)) })" : "$($kinds.Count) different sums, $($kinds[0]) to $($kinds[-1])") } }
