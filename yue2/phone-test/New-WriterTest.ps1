#requires -Version 7.4
# YuE2's token writer as one job for the phone runner in PowerML: the lists of steps that New-WriterProgram.ps1 worked out, with PSC's row kernels.
#   -Data holds program.clixml and weights.bin. One thread copies weights into fast memory; four vector threads each go through a list of their own and wait where a step needs another thread's result.
#   -Queue keeps two copies on their way at once; without it each copy is waited for before the next.
#   -Emulate writes the same job for QEMU: Linux threads in place of QuRT's, and plain copies in place of the phone's DMA.
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$Data,[Parameter(Mandatory)][string]$PowerML,[Parameter(Mandatory)][string]$PscKernels,[switch]$Queue,[int]$Kept,[int]$Stop,[switch]$Emulate,[switch]$KeepWeights)
$ErrorActionPreference='Stop'
. "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"; . "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"
foreach($part in 'Kernels','Rows'){ . "$PscKernels/$part.ps1" }
$program=Import-Clixml -LiteralPath "$Data/program.clixml"; [int]$threads=$program.Lists.Count; [int]$turns=$Kept ? $Kept : ($Stop ? $Stop : $program.Turns); if($Kept){ $program.Once.Steps=$program.KeptSteps }
function Get-Kernel([string]$Name){
    [hashtable[]]$steps=switch($Name){
        'rowbytes'{ [RowKernels]::RowBytes($Name,$false) } 'rownorm'{ [RowKernels]::RowBytes($Name,$true) } 'query'{ [RowKernels]::HeadBytes($Name,$true,$false) } 'key'{ [RowKernels]::HeadBytes($Name,$true,$true) } 'value'{ [RowKernels]::HeadBytes($Name,$false,$true) }
        'gate'{ [RowKernels]::GateBytes($Name) } 'add'{ [RowKernels]::AddScaled($Name) } 'scores'{ [RowKernels]::HeadScores($Name) } 'sum'{ [RowKernels]::HeadSum($Name) } 'next'{ [RowKernels]::NextPosition($Name) }
        'copyvectors'{ $c=[StepList]::new($Name); $c.Loop(0,2,'v'); $c.Load('vload',0,1,0); $c.Store('vstore',0,0,0); $c.I('addi',1,1,128); $c.I('addi',0,0,128); $c.Op('endloop0'); $c.Op('return'); $c.Steps.ToArray() }
        default{ [RowKernels]::$Name($Name) } }
    ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$steps),[HexagonPacketOptions]::Create(4,31,$true))
}
# ---- Where things stand. The job's own page comes first, then the tokens written, so that both come back together.
# The page: 0 and 8 start and end, 44 set to 1 at the end, 48 when the weights were ready; 128 times thread + 1: how far that thread is; 1024 and on: 128 bytes about each thread (0 its list, 4 steps, 8 its times, 12 done, 16 turns, 20 the page,
# 24 for join, 64 what QuRT is asked for); 2048 the six places, then 1 once the copying engine runs; Desc: its requests; Ticks: each turn's times, 256 bytes a thread; then the threads' stacks
[int]$row=256; [int]$ticks=$program.Ticks; if(8*$program.Marks+8 -gt $row){ throw 'A row of times is too short.' }; [int]$stacks=($ticks+$row*($threads*$turns+1)+4095) -band -4096; [int]$stack=16384; [long]$head=$stacks+$stack*($threads-1); [long]$small=$head+$program.Tensors
[long]$outBytes=($small+$program.Records+4095) -band -4096L; [int]$answers=8*$program.Room
$layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=[long]$program.Weights;ParameterBytes=4096;OutputBytes=$outBytes;VtcmBytes=[long]$program.Fast;PcmOffset=0;Samples=($head+$answers)/2;ResidentPayloads=$true}
# ---- The job. The runner gives r18 fast memory, r21 what is given, r23 what comes back.
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$place={ param([int]$r,[int]$base,[long]$offset) & $imm $r $offset; & $op @{Op='add';d=$r;s=$base;t=$r} }
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$unless0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='gtu';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # clobbers r0
$far=[Collections.Generic.List[hashtable]]::new(); $address={ param([int]$r,[string]$to) $l=@{Op='lo';x=$r;i=0}; $h=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
$load={ param([int]$d,[int]$s,[int]$at) & $op @{Op='load';d=$d;s=$s;Offset=$at} }; $store={ param([int]$s,[int]$at,[int]$t) & $op @{Op='store';s=$s;t=$t;Offset=$at} }; $lock={ param([int]$how) if(!$Emulate){ & $op @{Op='imm';d=0;i=$how}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} } }
$saved=16,18,20,22,24,26; $body={ & $address 14 'whole_body'; & $op @{Op='callr';s=14} }
& $label 'connected_job'; & $op @{Op='allocframe';Bytes=64}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }
if($Emulate){ & $op @{Op='addi';d=18;s=0;i=0}; & $op @{Op='addi';d=21;s=1;i=0}; & $op @{Op='addi';d=23;s=5;i=0} }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}                                                                      # the runner wants the job's start and end in its first 16 bytes, and keeps things of its own in the 112 after
& $op @{Op='addi';d=1;s=23;i=128}; & $imm 2 ($stacks/8-16); & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='loop0-r';s=2;Label='whole_clear'}; & $label 'whole_clear'; & $op @{Op='store-d';s=1;t=4;Offset=0}; & $op @{Op='addi';d=1;s=1;i=8}; & $op @{Op='endloop0'}
& $place 16 23 2048; & $op @{Op='imm';d=0;i=0}; & $store 16 0 0; & $store 16 4 21; & $place 1 23 $head; & $store 16 8 1; & $store 16 12 18; & $place 1 23 $small; & $store 16 16 1; & $store 16 20 23; if($Emulate){ & $imm 1 100000; & $store 16 36 1 }
foreach($t in 0..$threads){ [int]$slot=$t -eq $threads ? 6 : $t; $list=$t -eq $threads ? $program.Once : $program.Lists[$t]                    # slot 6: what is done once, first
    & $place 16 23 (1024+128*$slot); & $place 1 21 $list.At; & $store 16 0 1; & $imm 1 $list.Steps; & $store 16 4 1; & $place 1 23 ($t -eq $threads ? $ticks+$row*$threads*$turns : $ticks+$row*$t); & $store 16 8 1; & $imm 1 ($t -eq $threads ? 1 : $turns); & $store 16 16 1; & $store 16 20 23 }
& $place 0 23 (1024+128*6); & $body; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=48}; & $op @{Op='upcycle';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=96}; & $op @{Op='syncht'}
& $lock 3                                                                                                                                # this thread copies and leaves the vectors to the others
foreach($t in 1..($threads-1)){ & $place 16 23 (1024+128*$t)
    if($Emulate){ & $imm 0 0x50F00; & $place 1 23 ($stacks+$stack*$t-256); & $op @{Op='imm';d=2;i=0}; & $op @{Op='imm';d=3;i=0}; & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $imm 6 220; & $op @{Op='trap0';i=1}; & $op @{Op='addi';d=1;s=0;i=0}; & $unless0 1 "whole_made_$t"; & $op @{Op='addi';d=0;s=16;i=0}; & $address 14 'whole_vector'; & $op @{Op='callr';s=14}; & $label "whole_made_$t" }
    else{ & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $store 1 16 0; & $imm 0 0xFFFEFF00L; & $store 1 20 0; & $imm 0 $stack; & $store 1 24 0; & $place 0 23 ($stacks+$stack*($t-1)); & $store 1 28 0; & $op @{Op='syncht'}
        & $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 'whole_vector'; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $store 16 32 0 } }
& $place 0 23 1024; & $body
foreach($t in 1..($threads-1)){ & $place 16 23 (1024+128*$t); & $label "whole_join_$t"; & $load 1 16 12; & $unless0 1 "whole_joined_$t"
    if($Emulate){ & $place 0 23 2080; & $op @{Op='imm';d=1;i=0}; & $imm 6 101; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=128} }; & $jump "whole_join_$t"; & $label "whole_joined_$t"
    if(!$Emulate){ & $load 0 16 28; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14} } }
if(!$Emulate){ & $op @{Op='dmwait';d=0} }
& $lock 1; & $op @{Op='upcycle';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=104}; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $store 23 44 0
foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
& $label 'whole_vector'; & $op @{Op='allocframe';Bytes=16}; & $op @{Op='addi';d=16;s=0;i=0}; & $lock 1; & $op @{Op='addi';d=0;s=16;i=0}; & $body; & $lock 3
& $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $store 16 12 1; & $op @{Op='imm';d=0;i=0}; if($Emulate){ & $imm 6 93; & $op @{Op='trap0';i=1} }else{ & $op @{Op='got-call';Import='qurt_thread_exit';d=14} }
# A thread's work. r16 next step, r17 clocks spent waiting, r18 about this thread, r19 the code, r20 what earlier turns add to how far a thread is, r21 its list, r22 where this turn's times go, r23 how many steps, r25 turns left, r26 steps left, r27 the six places
& $label 'whole_body'; & $op @{Op='allocframe';Bytes=64}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }; & $op @{Op='addi';d=18;s=0;i=0}
& $label 'whole_here'; & $op @{Op='add-pc';d=19;i=0}; & $load 27 18 20; & $op @{Op='addi';d=27;s=27;i=2048}; & $load 21 18 0; & $load 23 18 4; & $load 22 18 8; & $op @{Op='imm';d=20;i=0}; & $load 25 18 16
& $label 'whole_turn'; & $op @{Op='imm';d=17;i=0}; & $op @{Op='addi';d=16;s=21;i=0}; & $op @{Op='addi';d=26;s=23;i=0}
& $label 'whole_step'; & $load 12 16 0; & $load 14 16 4; & $op @{Op='imm';d=13;i=7}
foreach($a in 0..5){ & $load $a 16 (8+4*$a); if($a){ & $op @{Op='lsr-i';d=8;s=12;i=(3*$a)} }else{ & $op @{Op='addi';d=8;s=12;i=0} }; & $op @{Op='and';d=8;s=8;t=13}; & $op @{Op='asl-i';d=8;s=8;i=2}; & $op @{Op='add';d=8;s=8;t=27}; & $load 9 8 0; & $op @{Op='add';d=$a;s=$a;t=9} }
& $op @{Op='addi';d=16;s=16;i=32}; & $op @{Op='add';d=14;s=14;t=19}; & $op @{Op='callr';s=14}; & $op @{Op='addi';d=26;s=26;i=-1}; & $unless0 26 'whole_step'
& $store 22 ($row-4) 17; & $imm 0 $program.Count; & $op @{Op='add';d=20;s=20;t=0}; & $imm 0 ($row*$threads); & $op @{Op='add';d=22;s=22;t=0}; & $op @{Op='addi';d=25;s=25;i=-1}; & $unless0 25 'whole_turn'
foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
# mark: r0 bytes into this turn's times.  tell: r0 where, r1 how far.  wait: until the thread that tells at r0 is as far as r1; below 0 is an earlier turn's
& $label 'routine_mark'; & $op @{Op='add';d=2;s=22;t=0}; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=2;t=0;Offset=0}; & $op @{Op='return'}
& $label 'routine_tell'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='syncht'}; & $store 0 0 1; & $op @{Op='return'}
& $label 'routine_wait'; & $op @{Op='add';d=1;s=1;t=20}; & $load 2 0 0; & $op @{Op='gt';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label='wait_long'}; & $op @{Op='return'}
$rest={ if($Emulate){ & $op @{Op='addi';d=0;s=27;i=32}; & $op @{Op='imm';d=1;i=0}; & $imm 6 101; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=16} } }
& $label 'wait_long'; & $op @{Op='addi';d=8;s=0;i=0}; & $op @{Op='addi';d=9;s=1;i=0}; & $op @{Op='hwticks';d=10}; & $label 'wait_more'; & $rest
& $load 2 8 0; & $op @{Op='gt';d=0;s=9;t=2}; & $op @{Op='jump-p';u=0;Label='wait_more'}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='syncht'}; & $op @{Op='return'}
# send: request r0, to r1 from r2, r3 bytes, after request r4.  landed: until request r0 is done
& $label 'routine_send'
if($Emulate){ & $op @{Op='lsr-i';d=3;s=3;i=6}; & $op @{Op='loop0-r';s=3;Label='send_one'}; & $label 'send_one'; foreach($e in 0..7){ & $op @{Op='load-d';d=4;s=2;Offset=(8*$e)}; & $op @{Op='store-d';s=1;t=4;Offset=(8*$e)} }; & $op @{Op='addi';d=1;s=1;i=64}; & $op @{Op='addi';d=2;s=2;i=64}; & $op @{Op='endloop0'}; & $op @{Op='return'}; & $label 'routine_landed'; & $op @{Op='return'} }
else{ & $op @{Op='imm';d=5;i=0}; & $store 0 0 5; & $imm 5 0x30000000L; & $op @{Op='or';d=5;s=5;t=3}; & $store 0 4 5; & $store 0 8 2; & $store 0 12 1; & $op @{Op='dccleana';s=0}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=0}
    # Both ways are in every job, so that the weights' file, which holds the routines' addresses, serves both.
    & $op @{Op='addi';d=6;s=0;i=0}; & $op @{Op='imm';d=7;i=[int][bool]$Queue}; & $unless0 7 'send_queue'
    & $op @{Op='hwticks';d=10}; & $op @{Op='dmstart';s=6}; & $op @{Op='dmwait';d=0}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='return'}
    & $label 'send_queue'; & $load 5 27 24; & $unless0 5 'send_after'; & $op @{Op='dmstart';s=6}; & $op @{Op='imm';d=5;i=1}; & $store 27 24 5; & $op @{Op='return'}; & $label 'send_after'; & $op @{Op='dmlink';s=4;t=6}; & $op @{Op='dmpoll';d=0}; & $op @{Op='return'}
    & $label 'routine_landed'; & $op @{Op='imm';d=7;i=[int][bool]$Queue}; & $op @{Op='addi';d=8;s=0;i=0}; & $unless0 7 'landed_look'; & $op @{Op='return'}
    & $label 'landed_look'; & $op @{Op='hwticks';d=10}; & $label 'landed_more'; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=8}; & $op @{Op='syncht'}; & $load 2 8 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $unless0 2 'landed_done'; & $op @{Op='pause';i=16}; & $jump 'landed_more'
    & $label 'landed_done'; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='return'} }
# put: r1 at r0.  take: the token of place r2 in the list r1, to r0.  keep: the answer at r1 and its number in r3, to place r2 - 1 of r0.  clean: r1 lines from r0 out of the caches
& $label 'routine_put'; & $store 0 0 1; & $op @{Op='return'}
& $label 'routine_take'; & $load 3 2 0; & $op @{Op='asl-i';d=3;s=3;i=2}; & $op @{Op='add';d=3;s=3;t=1}; & $load 3 3 0; & $store 0 0 3; & $op @{Op='return'}
& $label 'routine_keep'; & $load 4 2 0; & $op @{Op='addi';d=4;s=4;i=-1}; & $op @{Op='asl-i';d=4;s=4;i=3}; & $op @{Op='add';d=0;s=0;t=4}; & $load 5 1 0; & $store 0 0 5; & $op @{Op='asl-i';d=5;s=5;i=2}; & $op @{Op='add';d=5;s=5;t=3}; & $load 5 5 0; & $store 0 4 5; & $op @{Op='return'}
& $label 'routine_clean'; if(!$Emulate){ & $op @{Op='loop0-r';s=1;Label='clean_one'}; & $label 'clean_one'; & $op @{Op='dccleana';s=0}; & $op @{Op='addi';d=0;s=0;i=32}; & $op @{Op='endloop0'}; & $op @{Op='syncht'} }; & $op @{Op='return'}

# ---- The phone wrapper up to the job: power, fast memory, the locks, with this job's sizes, and its entry for weights that stay on the phone
$w=[Collections.Generic.List[hashtable]]::new()
if(!$Emulate){ $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $base=@($wrapper.Steps); [int]$start=-1; for([int]$i=0;$i -lt $base.Count;$i++){ if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){ $start=$i; break } }
    if($start -lt 0){ throw 'The wrapper has no connected_job.' }; $least=@(4,$layout.InputBytes,$layout.WeightBytes,$layout.ParameterBytes,$layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [long]$vtcm=$layout.VtcmBytes; [int]$asked=0; [int]$checked=0; [int]$lengths=0
    for([int]$i=0;$i -lt $start;$i++){ $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){ [long]$v=$least[[int](($base[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$v -shr 16; $lengths++ }
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); [long]$new=-1
            if($step.x -eq 1 -and $v -eq $old){ $new=$vtcm; $asked++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$vtcm-1; $checked++ }
            if($new -ge 0){ $step.i=$new -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$new -shr 16 } }
        $w.Add($step) }
    if($asked -ne 1 -or $checked -ne 1 -or $lengths -ne 5){ throw "The wrapper's sizes were not found ($asked, $checked, $lengths)." } }
[hashtable[]]$front=$w.ToArray()+$j.ToArray(); if(!$Emulate){ $front=@(Add-PowerMLResidentPayloadEntry -Steps $front -Layout ([pscustomobject]$layout)) }
$all=[Collections.Generic.List[HexagonStep]]::new(); [Collections.Generic.List[hashtable]]$list=$front; [string[]]$labels=@()
$make={ $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon,[object[]]$list.ToArray())); foreach($k in $kernels){ $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon,$all.ToArray()) }
$kernels=[Collections.Generic.List[object]]::new(); [int]$n=0
foreach($one in $program.Routines){ if($one -in 'send','landed','tell','wait','mark','put','take','keep','clean'){ $labels+="routine_$one" }else{ $labels+="body_$n"; $kernels.Add([HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op='label';Name="body_$n"}))); $kernels.Add([HexagonStep[]](Get-Kernel $one)) }; $n++ }
[int]$n=0; foreach($f in $far){ $list.Insert($list.IndexOf($f.Pc),@{Op='label';Name="asks_$n"}); $n++ }; $null=New-Item -ItemType Directory -Force -Path $Out; $code=& $make
[int]$n=0; foreach($f in $far){ [long]$d=($code.Labels[$f.To]-$code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i=$d -band 65535; $f.High.i=$d -shr 16; $n++ }; $code=& $make
# The steps name routines by number; here they get their distance from the place that r19 holds. Only the front of the weights changes.
[long]$here=$code.Labels.whole_here; $where=[uint32[]]@(foreach($l in $labels){ [uint32](($code.Labels[$l]-$here) -band 0xFFFFFFFFL) }); $bytes=[byte[]]::new($program.Front); $file=[IO.File]::OpenRead("$Data/weights.bin"); $file.ReadExactly($bytes,0,$bytes.Length); $file.Dispose()
$program.Once.Steps=$program.KeptSteps                                                                                                    # both starts, whichever this job uses, so that every job can share one file of weights
foreach($l in @($program.Once)+@($program.Lists)){ $steps=[uint32[]]::new(8*$l.Steps); [Buffer]::BlockCopy($bytes,$l.At,$steps,0,4*$steps.Length); for([int]$i=1;$i -lt $steps.Length;$i+=8){ $steps[$i]=$where[$steps[$i]] }; [Buffer]::BlockCopy($steps,0,$bytes,$l.At,4*$steps.Length) }
# Fast memory is asked for with no page size, and the phone may then give pages of 1 MB. Only the matrix unit, gathers and scatters need what they touch to lie in one page: this job has none of them, and must not get any without a page size.
[int[]]$codes=@(foreach($kind in $script:Hexagon.ByName.Keys){ if($kind -match 'mxmem|^hmx|gather|scatter'){ [HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op=$kind}))[0].Op } }); if($codes.Count -lt 4){ throw 'The matrix operations were not found in the catalog.' }
[object[]]$paged=@($all.Where({ $_.Op -in $codes })); if($paged.Count){ throw "$($paged.Count) operations need their fast memory in one page." }; "operations that need one page ($($codes.Count) kinds looked for): 0 of $($all.Count)"
[IO.File]::WriteAllBytes("$Out/front.bin",$bytes)
if($Emulate){ $image=[byte[]]::new($code.Size); [HexagonEncoder]::Encode([HexagonEncoder]::Create($script:Hexagon),$all.ToArray(),$code,0L,[Collections.Generic.Dictionary[string,long]]::new(),$image,0); for([int]$i=0;$i -lt $image.Length;$i+=4){ [long]$u=[BitConverter]::ToUInt32($image,$i); if(($u -band 0xFFFFFFE0L) -eq 0x681EC000L){ [BitConverter]::GetBytes([uint32]($u-0xA0000L)).CopyTo($image,$i) } }; [IO.File]::WriteAllBytes("$Out/job.packed.bin",$image) }
else{ $made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all.ToArray()); [IO.File]::WriteAllBytes("$Out/libkokoro_generator_tail_skel.so",$made.Bytes); "imports: $($made.Layout.Imports -join ', ')" }
[pscustomobject]$layout|Export-Clixml -LiteralPath "$Out/runner-layout.clixml"; [pscustomobject][ordered]@{Threads=$threads;Turns=$turns;Ticks=$ticks;Row=$row;Head=$head;Marks=$program.Marks;Prompt=$program.Prompt;From=$($Kept ? $program.KeptFrom : 0);Queue=[bool]$Queue}|Export-Clixml -LiteralPath "$Out/test.clixml"
($layout.GetEnumerator()|ForEach-Object{ "$($_.Key)=$($_.Value)" }) -join ' '
