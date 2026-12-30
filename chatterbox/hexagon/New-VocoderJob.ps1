#requires -Version 7.7

<#
.SYNOPSIS
Builds Chatterbox's vocoder for the phone's Hexagon chip, for any mel of up to so many frames.

.DESCRIPTION
Writes the vocoder down as calls (Chatterbox.Program.ps1 with PSC's ProgramBuilder), shares them between threads (PSC's ProgramPlan) and packs all of it as one job for this
repository's phone runner, tools/Invoke-GeneratorTailProbe.ps1. The mel and the source's spectra have places of their own in weights.bin: [ChatterboxProgram]::Fill puts a passage
there, and nothing else changes from one passage to the next.

What it makes in -Out:
  weights.bin                  weights, their tables, blank places for the mel and the spectra, the kernels' records, and the lists of steps for one thread and for six
  slots.clixml                 where those places are, and the answer's rows and steps
  one, six                     the Hexagon library that goes through the lists, on one thread and on six; layout.txt and runner-layout.clixml say where things stand
  activations.bin, tables.bin  4 KB of zeros each: the runner wants them, the job doesn't read them

Fast memory: the job asks the phone for 8 MB in pages of 4 MB. The matrix unit reads two tiles at a time, both must lie in one page, and a phone gives pages of 1 MB when none are
asked for. The builder keeps each tensor inside one page and refuses a program that would read across.

-Largest has the largest value of each channel of each tensor, as Get-ChatterboxTops gives them. -Emulate also writes emulate/, the same job for QEMU, with Linux threads in place of
QuRT's and plain copies in place of the phone's DMA. The runner for that is in pull request 19: it is C, and stays out of this repository.
#>
param([Parameter(Mandatory)][string] $Weights, [Parameter(Mandatory)][Collections.IDictionary] $Largest, [int] $Frames = 256, [Parameter(Mandatory)][string] $Out, [switch] $Emulate)
$ErrorActionPreference='Stop'; $root=(Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $Out=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out); $library=$Out; $null=[IO.Directory]::CreateDirectory($library)
. "$root/Invoke-HexagonDevelopment.ps1"; . "$root/src/jobs/PowerML.ResBlockRun.ps1"; . "$root/src/jobs/PowerML.ResidentPayload.ps1"; . "$root/src/hexagon/PowerML.DmaCopy.ps1"; . "$root/chatterbox/Chatterbox.Generator.ps1"; . "$PSScriptRoot/Chatterbox.Program.ps1"
$kernelFolder=Join-Path (Split-Path (Get-PowerMLPsc $root).Path) 'transfer/hexagon-kernels'; if(!(Test-Path -LiteralPath "$kernelFolder/Builder.ps1")){ throw 'This needs a whole PSC checkout beside this one, with transfer/hexagon-kernels/Builder.ps1 in it.' }
foreach($part in 'Kernels','Layouts','Norms','Matrix','Programs','Builder'){ . "$kernelFolder/$part.ps1" }

# ---- The vocoder as calls, and who does which when. 2.6 MB of fast memory hold weights; results of 64 tile blocks wait in one of two places to be joined
$net=[ProgramBuilder]::new([HexagonStep].Assembly,8MB,2726912,64,2); $voice=[ChatterboxProgram]::new($net,(Read-ChatterboxWeights $Weights),$Largest,$Frames)
$plan=[ProgramPlan]::Create($net.Calls.ToArray(),4,400); [long]$answerAt=$voice.Answer-2*[ProgramBuilder]::Memory; [long]$answerBytes=2048L*$voice.AnswerTiles
'{0} calls, {1:0.00} million matrix products, {2:0.0} million packets expected, {3:0.00} MB of tensors in fast memory' -f $net.Calls.Count,($net.Products/1e6),($net.Packets/1e6),($net.FastUsed/1MB)
[pscustomobject]@{Frames=$Frames;Slots=$voice.Slots.ToArray();Rows=$voice.AnswerRows;Step=[double[]]$voice.AnswerStep[0..17]}|Export-Clixml -LiteralPath "$library/slots.clixml" -Depth 4

# ---- weights.bin: what is given, the records, and the lists of steps. A step is eight words: which memory each argument is in (three bits each), the routine, six arguments.
#   Memories: 0 none, a plain number; 1 given; 2 room outside fast memory; 3 fast memory; 4 records; 5 how far each thread is
[string[]]$routines=@('copy','wait','tell','mark')+@($net.Names|Where-Object{ $_ -cne 'copy' })+@('copyvectors'); $number=[Collections.Generic.Dictionary[string,int]]::new(); foreach($name in $routines){ $number.Add($name,$number.Count) }
$file=[IO.MemoryStream]::new(); $pad={ while($file.Length%4096){ $file.WriteByte(0) } }; $net.Given.WriteTo($file); & $pad; [long]$given=$file.Length; $net.Records.WriteTo($file); & $pad; [long]$recordBytes=$file.Length-$given; [int]$stages=$voice.Stages.Count
$entry={ param([string]$name,[int[]]$memory,[long[]]$value) $q=[uint32[]]::new(8); $q[1]=$number[$name]; for([int]$k=0;$k -lt $value.Length;$k++){ $q[0]=$q[0] -bor ([uint32]$memory[$k] -shl (3*$k)); $q[2+$k]=[uint32]($value[$k] -band 0xFFFFFFFFL) }; $b=[byte[]]::new(32); [Buffer]::BlockCopy($q,0,$b,0,32); $file.Write($b,0,32) }
$mark={ param([int]$n) & $entry mark 0 (8*$n) }; $told={ param([string]$what,[int]$thread,[long]$count) & $entry $what 5,0 (128*($thread+1)),$count }; $records={ & $entry copyvectors 4,1,0 0,$given,($recordBytes/128) }   # kernels read records through the cache, so a thread copies them
$begins=[Collections.Generic.Dictionary[int,int]]::new(); for([int]$n=0;$n -lt $stages;$n++){ $begins[[int]$voice.Stages[$n][1]]=$n+1 }
$lists=[Collections.Generic.List[object]]::new(); $list={ param([scriptblock]$write) [long]$from=$file.Length; . $write; $lists.Add([pscustomobject]@{At=$from;Steps=($file.Length-$from)/32}) }
& $list { & $mark 0; & $records; for([int]$n=0;$n -lt $net.Calls.Count;$n++){ $c=$net.Calls[$n]; if($begins.ContainsKey($n)){ & $mark $begins[$n] }; & $entry $net.Names[$c.Routine] $c.Memories $c.Values }; & $mark ($stages+1) }
foreach($thread in 0..5){ & $list { & $mark 0; if($thread -eq 1){ & $records; & $told tell 1 1 }else{ & $told wait 1 1 }                    # what comes before the plan's first call counts as one step
        foreach($e in $plan.Lists[$thread]){ if($e.Kind -eq 'Call'){ $c=$plan.Calls[$e.Of]; & $entry $net.Names[$c.Routine] $c.Memories $c.Values }else{ & $told ($e.Kind -eq 'Wait' ? 'wait' : 'tell') $e.Of ($e.Count+1) } }
        foreach($n in 1..($stages+1)){ & $mark $n } } }
& $pad; [byte[]]$bytes=$file.ToArray(); [int]$count=$net.Calls.Count+3; [string[]]$layerNames=@('records')+@($voice.Stages|ForEach-Object{ $_[0] })

# One vector or matrix kernel as steps, packed
$emit={ param([string]$name)
    if($name -ceq 'copyvectors'){ $c=[StepList]::new($name); $c.Loop(0,2,'v'); $c.Load('vload',0,1,0); $c.Store('vstore',0,0,0); $c.I('addi',1,1,128); $c.I('addi',0,0,128); $c.Op('endloop0'); $c.Op('return'); $made=$c.Steps.ToArray() }else{ $made=$net.Routines[$net.Names.IndexOf($name)] }
    if($made.GetType().Name -ceq 'HexagonMatrixKernel'){ return ,[HexagonMatrixBuilder]::Build($script:Hexagon,$name.Replace(' ','_').Replace('-','m'),$made) }
    ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$made),[HexagonPacketOptions]::Create(4,15,$true)) }

# ---- One job: the library, or with -Emulate the same code for QEMU, with Linux threads in place of QuRT's and plain copies in place of the phone's DMA
function New-VocoderJob([string]$Folder,[ValidateSet(1,6)][int]$Threads,[int]$Turns,[switch]$Emulate){
# ---- Where things stand. The job's own page comes first, then the answer, so that both come back together.
# The page: 0 and 8 start and end, 44 set to 1 at the end; 128 times thread + 1: how far that thread is; 1024 and on: 128 bytes about each thread (0 its list, 4 steps, 8 its times, 12 done,
# 16 its number, 20 the page, 24 for join, 64 what QuRT is asked for); 2048 the six places; 4096 and on: each turn's times, 320 bytes a thread; then the threads' stacks
[int]$layers=$layerNames.Count; [int]$row=320; [int]$ticks=4096; [int]$stacks=($ticks+$row*$Threads*$Turns+4095) -band -4096; [int]$stack=16384; [long]$head=$stacks+$stack*($Threads-1)
if(8*($layers+1)+8 -gt $row){ throw 'A row of times is too short.' }
[long]$small=$head+$net.Room; [object[]]$mine=if($Threads -eq 1){ ,$lists[0] }else{ $lists.GetRange(1,6) }
[long]$outBytes=($small+$recordBytes+4095) -band -4096L
$layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=$bytes.Length;ParameterBytes=4096;OutputBytes=$outBytes;VtcmBytes=[long]$net.Fast;PcmOffset=0;Samples=($head+$answerAt+$answerBytes)/2;ResidentPayloads=$true}

# ---- The job. The runner gives r18 fast memory, r21 what is given, r23 what comes back.
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$item) $j.Add($item) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$place={ param([int]$r,[int]$base,[long]$offset) & $imm $r $offset; & $op @{Op='add';d=$r;s=$base;t=$r} }
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$unless0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='gtu';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # clobbers r0
[int]$script:at=0; $address={ param([int]$r,[string]$to) $l=@{Op='lo';x=$r;i=0}; $h=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $script:far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
$script:far=[Collections.Generic.List[hashtable]]::new(); $saved=16,18,20,22,24,26
$callBody={ & $address 14 'whole_body'; & $op @{Op='callr';s=14} }
& $label 'connected_job'; & $op @{Op='allocframe';Bytes=64}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }
if($Emulate){ & $op @{Op='addi';d=18;s=0;i=0}; & $op @{Op='addi';d=21;s=1;i=0}; & $op @{Op='addi';d=23;s=5;i=0} }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}                                                                      # the runner wants the job's start and end in its first 16 bytes, and keeps things of its own in the 112 after
& $op @{Op='addi';d=1;s=23;i=128}; & $imm 2 ($stacks/8-16); & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='loop0-r';s=2;Label='whole_clear'}; & $label 'whole_clear'; & $op @{Op='store-d';s=1;t=4;Offset=0}; & $op @{Op='addi';d=1;s=1;i=8}; & $op @{Op='endloop0'}
& $place 16 23 2048; & $op @{Op='imm';d=0;i=0}; & $op @{Op='store';s=16;t=0;Offset=0}; & $op @{Op='store';s=16;t=21;Offset=4}; & $place 1 23 $head; & $op @{Op='store';s=16;t=1;Offset=8}; & $op @{Op='store';s=16;t=18;Offset=12}; & $place 1 23 $small; & $op @{Op='store';s=16;t=1;Offset=16}; & $op @{Op='store';s=16;t=23;Offset=20}
foreach($t in 0..($Threads-1)){ & $place 16 23 (1024+128*$t); & $place 1 21 $mine[$t].At; & $op @{Op='store';s=16;t=1;Offset=0}; & $imm 1 $mine[$t].Steps; & $op @{Op='store';s=16;t=1;Offset=4}; & $place 1 23 ($ticks+$row*$t); & $op @{Op='store';s=16;t=1;Offset=8}; & $imm 1 $t; & $op @{Op='store';s=16;t=1;Offset=16}; & $op @{Op='store';s=16;t=23;Offset=20} }
& $op @{Op='syncht'}
if($Threads -gt 1){
    if(!$Emulate){ & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }                                     # this thread drives the matrix unit and leaves the vectors to the others
    foreach($t in 1..($Threads-1)){ & $place 16 23 (1024+128*$t); [string]$entry=if($t -eq $Threads-1){ 'whole_plain' }else{ 'whole_vector' }
        if($Emulate){ & $imm 0 0x50F00; & $place 1 23 ($stacks+$stack*$t-256); & $op @{Op='imm';d=2;i=0}; & $op @{Op='imm';d=3;i=0}; & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $imm 6 220; & $op @{Op='trap0';i=1}; & $op @{Op='addi';d=1;s=0;i=0}; & $unless0 1 "whole_made_$t"; & $op @{Op='addi';d=0;s=16;i=0}; & $address 14 $entry; & $op @{Op='callr';s=14}; & $label "whole_made_$t" }
        else{ & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $op @{Op='store';s=1;t=0;Offset=16}; & $imm 0 0xFFFEFF00L; & $op @{Op='store';s=1;t=0;Offset=20}; & $imm 0 $stack; & $op @{Op='store';s=1;t=0;Offset=24}; & $place 0 23 ($stacks+$stack*($t-1)); & $op @{Op='store';s=1;t=0;Offset=28}; & $op @{Op='syncht'}
            & $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 $entry; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $op @{Op='store';s=16;t=0;Offset=32} } } }
& $place 0 23 1024; & $callBody
if($Threads -gt 1){
    foreach($t in 1..($Threads-1)){ & $place 16 23 (1024+128*$t); & $label "whole_join_$t"; & $op @{Op='load';d=1;s=16;Offset=12}; & $unless0 1 "whole_joined_$t"
        if($Emulate){ & $imm 6 124; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=128} }; & $jump "whole_join_$t"; & $label "whole_joined_$t"
        if(!$Emulate){ & $op @{Op='load';d=0;s=16;Offset=28}; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14} } }
    if(!$Emulate){ & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} } }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $op @{Op='store';s=23;t=0;Offset=44}
foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
if($Threads -gt 1){ foreach($kind in 'vector','plain'){
    & $label "whole_$kind"; & $op @{Op='allocframe';Bytes=16}; & $op @{Op='addi';d=16;s=0;i=0}
    if(!$Emulate -and $kind -eq 'vector'){ & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
    & $op @{Op='addi';d=0;s=16;i=0}; & $callBody
    if(!$Emulate -and $kind -eq 'vector'){ & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
    & $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $op @{Op='store';s=16;t=1;Offset=12}; & $op @{Op='imm';d=0;i=0}
    if($Emulate){ & $imm 6 93; & $op @{Op='trap0';i=1} }else{ & $op @{Op='got-call';Import='qurt_thread_exit';d=14} } } }

# A thread's work. r16 next step, r17 clocks spent waiting, r18 about this thread, r19 the code, r20 what earlier turns add to how far a thread is, r21 its list, r22 where this turn's
# times go, r23 how many steps, r24 room for DMA, r25 turns left, r26 steps left, r27 the six places
& $label 'whole_body'; & $op @{Op='allocframe';Bytes=192}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }
& $op @{Op='addi';d=18;s=0;i=0}; & $op @{Op='addi';d=24;s=29;i=127}; & $imm 0 -64; & $op @{Op='and';d=24;s=24;t=0}
& $label 'whole_here'; & $op @{Op='add-pc';d=19;i=0}
& $op @{Op='load';d=27;s=18;Offset=20}; & $op @{Op='addi';d=27;s=27;i=2048}; & $op @{Op='load';d=21;s=18;Offset=0}; & $op @{Op='load';d=23;s=18;Offset=4}; & $op @{Op='load';d=22;s=18;Offset=8}; & $op @{Op='imm';d=20;i=0}; & $imm 25 $Turns
& $label 'whole_turn'; & $op @{Op='imm';d=17;i=0}; & $op @{Op='imm';d=16;i=0}; & $op @{Op='addi';d=16;s=21;i=0}; & $op @{Op='addi';d=26;s=23;i=0}
& $label 'whole_step'; & $op @{Op='load';d=12;s=16;Offset=0}; & $op @{Op='load';d=14;s=16;Offset=4}; & $op @{Op='imm';d=13;i=7}
foreach($a in 0..5){ & $op @{Op='load';d=$a;s=16;Offset=(8+4*$a)}; if($a){ & $op @{Op='lsr-i';d=8;s=12;i=(3*$a)} }else{ & $op @{Op='addi';d=8;s=12;i=0} }; & $op @{Op='and';d=8;s=8;t=13}; & $op @{Op='asl-i';d=8;s=8;i=2}; & $op @{Op='add';d=8;s=8;t=27}; & $op @{Op='load';d=9;s=8;Offset=0}; & $op @{Op='add';d=$a;s=$a;t=9} }
& $op @{Op='addi';d=16;s=16;i=32}; & $op @{Op='add';d=14;s=14;t=19}; & $op @{Op='callr';s=14}
& $op @{Op='addi';d=26;s=26;i=-1}; & $unless0 26 'whole_step'
& $op @{Op='store';s=22;t=17;Offset=($row-4)}; & $imm 0 $count; & $op @{Op='add';d=20;s=20;t=0}; & $imm 0 ($row*$Threads); & $op @{Op='add';d=22;s=22;t=0}; & $op @{Op='addi';d=25;s=25;i=-1}; & $unless0 25 'whole_turn'
foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
# mark: r0 bytes into this turn's times.  tell: r0 where, r1 how far.  wait: until the thread that tells at r0 is as far as r1.  copy: to r0 from r1, r2 bytes
& $label 'routine_mark'; & $op @{Op='add';d=2;s=22;t=0}; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=2;t=0;Offset=0}; & $op @{Op='return'}
& $label 'routine_tell'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='syncht'}; & $op @{Op='store';s=0;t=1;Offset=0}; & $op @{Op='return'}
& $label 'routine_wait'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='load';d=2;s=0;Offset=0}; & $op @{Op='gtu';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label='wait_long'}; & $op @{Op='return'}
& $label 'wait_long'; & $op @{Op='addi';d=8;s=0;i=0}; & $op @{Op='addi';d=9;s=1;i=0}; & $op @{Op='hwticks';d=10}
& $label 'wait_more'; if($Emulate){ & $imm 6 124; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=16} }
& $op @{Op='load';d=2;s=8;Offset=0}; & $op @{Op='gtu';d=0;s=9;t=2}; & $op @{Op='jump-p';u=0;Label='wait_more'}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='syncht'}; & $op @{Op='return'}
& $label 'routine_copy'
if($Emulate){ & $op @{Op='lsr-i';d=3;s=2;i=7}; & $op @{Op='loop0-r';s=3;Label='copy_one'}; & $label 'copy_one'; & $op @{Op='vload';d=0;s=1;Offset=0}; & $op @{Op='vstore';s=0;t=0;Offset=0}; & $op @{Op='addi';d=1;s=1;i=128}; & $op @{Op='addi';d=0;s=0;i=128}; & $op @{Op='endloop0'}; & $op @{Op='return'} }
else{ & $op @{Op='addi';d=3;s=2;i=0}; & $op @{Op='addi';d=2;s=0;i=0}; & $op @{Op='addi';d=0;s=24;i=0}; if($Threads -eq 1){ & $op @{Op='syncht'} }; foreach($step in (New-PowerMLDmaCopySteps -LabelPrefix 'whole_dma')){ $j.Add($step) } }

# ---- The phone wrapper up to the job: power, fast memory, the locks, with this job's sizes, and its entry for weights that stay on the phone
$w=[Collections.Generic.List[hashtable]]::new()
if(!$Emulate){ $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $base=@($wrapper.Steps); [int]$start=-1; for([int]$i=0;$i -lt $base.Count;$i++){ if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){ $start=$i; break } }
    if($start -lt 0){ throw 'The wrapper has no connected_job.' }; $least=@(4,$layout.InputBytes,$layout.WeightBytes,$layout.ParameterBytes,$layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [long]$vtcm=$layout.VtcmBytes; [int]$asked=0; [int]$checked=0; [int]$lengths=0; [int]$paged=0
    for([int]$i=0;$i -lt $start;$i++){ $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){ [long]$v=$least[[int](($base[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$v -shr 16; $lengths++ }
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); [long]$new=-1
            if($step.x -eq 1 -and $v -eq $old){ $new=$vtcm; $asked++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$vtcm-1; $checked++ }
            if($new -ge 0){ $step.i=$new -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$new -shr 16 } }
        # 4 MB pages: the matrix unit reads two tiles at a time, which must lie in one page, and ProgramBuilder keeps them in one of 4 MB. The wrapper asks for none (0).
        if($step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $base[$i+1].Op -eq 'imm' -and $base[$i+1].d -eq 3 -and $i -ge 2 -and $base[$i-1].Op -eq 'hi' -and $base[$i-1].x -eq 1 -and $base[$i-2].Op -eq 'lo'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $paged++; continue }
        $w.Add($step) }
    if($asked -ne 1 -or $checked -ne 1 -or $lengths -ne 5 -or $paged -ne 1){ throw "The wrapper's sizes were not found ($asked, $checked, $lengths, $paged)." } }
[hashtable[]]$front=$w.ToArray()+$j.ToArray(); if(!$Emulate){ $front=@(Add-PowerMLResidentPayloadEntry -Steps $front -Layout ([pscustomobject]$layout)) }

$all=[Collections.Generic.List[HexagonStep]]::new(); [Collections.Generic.List[hashtable]]$list=$front; [string[]]$labels=@()
$make={ $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon,[object[]]$list.ToArray())); foreach($k in $kernels){ $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon,$all.ToArray()) }
$kernels=[Collections.Generic.List[object]]::new(); [int]$n=0
foreach($one in $routines){ if($one -cin 'copy','wait','tell','mark'){ $labels+="routine_$one" }else{ $labels+="body_$n"; $kernels.Add([HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op='label';Name="body_$n"}))); $kernels.Add([HexagonStep[]](& $emit $one)) }; $n++ }
# Addresses of labels: a name on each place that asks for one, then the distances
[int]$n=0; foreach($f in $far){ $list.Insert($list.IndexOf($f.Pc),@{Op='label';Name="asks_$n"}); $n++ }; $null=New-Item -ItemType Directory -Force -Path $Folder; $code=& $make
[int]$n=0; foreach($f in $far){ [long]$d=($code.Labels[$f.To]-$code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i=$d -band 65535; $f.High.i=$d -shr 16; $n++ }; $code=& $make
# The steps name routines by number; here they get their distance from the place that r19 holds.
[long]$here=$code.Labels.whole_here; $where=[uint32[]]@(foreach($l in $labels){ [uint32](($code.Labels[$l]-$here) -band 0xFFFFFFFFL) })
foreach($l in $mine){ $steps=[uint32[]]::new(8*$l.Steps); [Buffer]::BlockCopy($bytes,$l.At,$steps,0,4*$steps.Length); for([int]$i=1;$i -lt $steps.Length;$i+=8){ $steps[$i]=$where[$steps[$i]] }; [Buffer]::BlockCopy($steps,0,$bytes,$l.At,4*$steps.Length) }
if($Emulate){ $image=[byte[]]::new($code.Size); [HexagonEncoder]::Encode([HexagonEncoder]::Create($script:Hexagon),$all.ToArray(),$code,0L,[Collections.Generic.Dictionary[string,long]]::new(),$image,0); for([int]$i=0;$i -lt $image.Length;$i+=4){ [long]$u=[BitConverter]::ToUInt32($image,$i); if(($u -band 0xFFFFFFE0L) -eq 0x681EC000L){ [BitConverter]::GetBytes([uint32]($u-0xA0000L)).CopyTo($image,$i) } }; [IO.File]::WriteAllBytes("$Folder/job.bin",$image) }
else{ $made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all.ToArray()); [IO.File]::WriteAllBytes("$Folder/libkokoro_generator_tail_skel.so",$made.Bytes) }
if(!$Emulate){ [pscustomobject]$layout|Export-Clixml -LiteralPath "$Folder/runner-layout.clixml" }
# At and Bytes: the answer, from the head on. Row: bytes of a thread's times in a turn, from Ticks on
[IO.File]::WriteAllLines("$Folder/layout.txt",[string[]]@("Threads=$Threads","Turns=$Turns","Ticks=$ticks","Row=$row","Head=$head","At=$answerAt","Bytes=$answerBytes","Layers=$($layerNames -join ', ')","FastBytes=$($layout.VtcmBytes)","OutputBytes=$outBytes"))
}

# Both libraries hold their kernels in other places, so each job writes its own lists' distances into the one weights.bin.
if($Emulate){ $plain=[byte[]]$bytes.Clone() }; New-VocoderJob "$library/one" 1 3; New-VocoderJob "$library/six" 6 5; [IO.File]::WriteAllBytes("$library/weights.bin",$bytes); foreach($name in 'activations','tables'){ [IO.File]::WriteAllBytes("$library/$name.bin",[byte[]]::new(4096)) }
if($Emulate){ $bytes=$plain; New-VocoderJob "$library/emulate" 6 2 -Emulate; [IO.File]::WriteAllBytes("$library/emulate/weights.bin",$bytes) }
Get-ChildItem -LiteralPath $library -Recurse -File|ForEach-Object{ '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName).Hash.Substring(0,16),[IO.Path]::GetRelativePath($Out,$_.FullName).Replace('\','/') }
