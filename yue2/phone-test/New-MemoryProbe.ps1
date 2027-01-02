#requires -Version 7.4
<#
.SYNOPSIS
Builds a Hexagon V73 program that measures how fast the DSP reads main memory for many seconds, alone and while it computes.

.DESCRIPTION
No model: the program fills a region of main memory with random bytes on the chip and reads it back through a 4 MB ring in fast memory by chained DMA, always one 2 MB batch ahead.
Six threads: this one drives the matrix unit, four drive the vector unit with PSC's 4-bit weight kernel, one copies and keeps time. Every batch written has a checksum that depends on the order of its bytes.
What to measure is a list in weights.bin (tasks), so that one library serves every size. -Emulate writes the same program for QEMU: Linux threads, plain copies, no matrix unit.
#>
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,[Parameter(Mandatory)][string]$PscKernels,[switch]$Emulate)
$ErrorActionPreference='Stop'
. "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"; . "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"
. "$PowerML/src/hexagon/PowerML.Execution.ps1"; Import-PowerMLExecution $PowerML
foreach($part in 'Kernels','Rows','Matrix'){ . "$PscKernels/$part.ps1" }
# ---- Where things stand in what comes back (r23)
#   0 to 127 the runner's; 1024 128 bytes about each thread (12 done, 16 number, 20 the page, 24 join, 28 handle, 64 what QuRT is asked for); 2048 flags, each in a line of its own: vectors on, matrix on, stop, command, its answer;
#   3072 128 bytes a thread: how many rounds it did; 4096 the requests to the copying engine, 4 batches of 512; 36864 a checksum for each 2 MB; 40960 records of 64 bytes; then stacks; then the region
$at=@{Threads=1024;Vector=2048;Matrix=2176;Stop=2304;Command=2432;Answer=2560;Rounds=3072;Requests=4096;Sums=36864;Records=40960;Stacks=106496;Region=196608}
[int]$threads=6; [int]$stack=16384; [long]$fastBytes=8388608; [int]$batch=2097152; [int]$pageTwo=4194304
$layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=65536;ParameterBytes=4096;OutputBytes=[long]($at.Region+2*$batch);VtcmBytes=$fastBytes;PcmOffset=0;Samples=$at.Stacks/2;ResidentPayloads=$true}
# Fast memory, second page: the matrix unit's operands from its start, then each vector thread's own 256 KB. Nothing the unit reads crosses the page.
$fast=@{Act=$pageTwo;Weights=$pageTwo+131072;Tables=$pageTwo+262144;Planes=$pageTwo+327680;Own=$pageTwo+1048576}; [int]$blocks=16; [int]$sets=8; [int]$pairs=2
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$place={ param([int]$r,[int]$base,[long]$offset) [int]$with=$r -eq $base ? 15 : $r; & $imm $with $offset; & $op @{Op='add';d=$r;s=$base;t=$with} }   # r15 is lost where both are the same
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$unless0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='gtu';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # goes on at the label unless r is 0; clobbers r0
$if0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='eq';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$far=[Collections.Generic.List[hashtable]]::new(); $address={ param([int]$r,[string]$to) $l=@{Op='lo';x=$r;i=0}; $h=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
$call={ param([string]$to) & $address 14 $to; & $op @{Op='callr';s=14} }
$load={ param([int]$d,[int]$s,[int]$o) & $op @{Op='load';d=$d;s=$s;Offset=$o} }; $store={ param([int]$s,[int]$o,[int]$t) & $op @{Op='store';s=$s;t=$t;Offset=$o} }
$lock={ param([int]$how) if(!$Emulate){ & $op @{Op='imm';d=0;i=$how}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} } }
$rest={ if($Emulate){ & $imm 6 124; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=64} } }
$enter={ param([int]$room) & $op @{Op='allocframe';Bytes=(48+$room)}; foreach($k in 0..5){ & $op @{Op='store-d';s=29;t=(16+2*$k);Offset=(8*$k)} } }; $leave={ foreach($k in 0..5){ & $op @{Op='load-d';d=(16+2*$k);s=29;Offset=(8*$k)} }; & $op @{Op='dealloc-return'} }
# ---- The job. The runner gives r18 fast memory, r21 the tasks, r23 what comes back.
& $label 'connected_job'; & $enter 0
if($Emulate){ & $op @{Op='addi';d=18;s=0;i=0}; & $op @{Op='addi';d=21;s=1;i=0}; & $op @{Op='addi';d=23;s=5;i=0} }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
& $op @{Op='addi';d=1;s=23;i=128}; & $imm 2 ($at.Region/8-16); & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='loop0-r';s=2;Label='probe_clear'}; & $label 'probe_clear'; & $op @{Op='store-d';s=1;t=4;Offset=0}; & $op @{Op='addi';d=1;s=1;i=8}; & $op @{Op='endloop0'}
foreach($t in 0..($threads-1)){ & $place 16 23 ($at.Threads+128*$t); & $imm 1 $t; & $store 16 16 1; & $store 16 20 23; & $store 16 0 18; & $store 16 4 21 }
# the vector threads' records: pairs of groups, sets of blocks, the inputs' sums
foreach($t in 1..4){ & $place 16 23 (1024+128*$t); & $imm 1 $pairs; & $store 16 96 1; & $imm 1 $sets; & $store 16 100 1; & $place 1 18 ($fast.Own+262144*($t-1)+196608); & $store 16 104 1 }
& $op @{Op='syncht'}; & $lock 3                                                                                                          # this thread keeps the matrix unit and leaves the vectors to the others
foreach($t in 1..($threads-1)){ & $place 16 23 ($at.Threads+128*$t); [string]$entry=$t -eq 5 ? 'probe_director' : 'probe_vector'
    if($Emulate){ & $imm 0 0x50F00; & $place 1 23 ($at.Stacks+$stack*$t-256); & $op @{Op='imm';d=2;i=0}; & $op @{Op='imm';d=3;i=0}; & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $imm 6 220; & $op @{Op='trap0';i=1}; & $op @{Op='addi';d=1;s=0;i=0}; & $unless0 1 "probe_made_$t"; & $op @{Op='addi';d=0;s=16;i=0}; & $call $entry; & $label "probe_made_$t" }
    else{ & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $store 1 16 0; & $imm 0 0xFFFEFF00L; & $store 1 20 0; & $imm 0 $stack; & $store 1 24 0; & $place 0 23 ($at.Stacks+$stack*($t-1)); & $store 1 28 0; & $op @{Op='syncht'}
        & $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 $entry; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $store 16 32 0 } }
# The matrix unit's thread, until all is over
& $place 17 23 $at.Matrix; & $place 19 23 $at.Rounds; & $label 'probe_unit'; & $load 1 17 128; & $unless0 1 'probe_unit_end'; & $load 1 17 0; & $unless0 1 'probe_unit_go'; & $rest; & $jump 'probe_unit'
& $label 'probe_unit_go'; if($Emulate){ & $rest }else{ & $place 0 18 $fast.Act; & $place 1 18 $fast.Act; & $place 2 18 $fast.Weights; & $place 3 18 $fast.Tables; & $op @{Op='imm';d=4;i=1}; & $place 5 18 $fast.Planes; & $call 'body_matrix' }
& $load 1 19 0; & $op @{Op='addi';d=1;s=1;i=1}; & $store 19 0 1; & $jump 'probe_unit'; & $label 'probe_unit_end'
foreach($t in 1..($threads-1)){ & $place 16 23 ($at.Threads+128*$t); & $label "probe_join_$t"; & $load 1 16 12; & $unless0 1 "probe_joined_$t"; & $rest; & $jump "probe_join_$t"; & $label "probe_joined_$t"
    if(!$Emulate){ & $load 0 16 28; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14} } }
& $lock 1; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $store 23 44 0; & $leave
$end={ & $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $store 16 12 1; & $op @{Op='imm';d=0;i=0}; if($Emulate){ & $imm 6 93; & $op @{Op='trap0';i=1} }else{ & $op @{Op='got-call';Import='qurt_thread_exit';d=14} } }

# ---- A vector thread. r16 about it, r17 flags, r18 fast memory of its own, r19 rounds, r20 last command, r23 the page
& $label 'probe_vector'; & $op @{Op='allocframe';Bytes=16}; & $op @{Op='addi';d=16;s=0;i=0}; & $lock 1; & $load 23 16 20; & $load 1 16 16; & $op @{Op='addi';d=2;s=1;i=-1}; & $imm 3 262144; & $op @{Op='mpyi';d=2;s=2;t=3}; & $load 18 16 0; & $op @{Op='add';d=18;s=18;t=2}; & $place 18 18 $fast.Own
& $op @{Op='asl-i';d=19;s=1;i=7}; & $place 0 23 $at.Rounds; & $op @{Op='add';d=19;s=19;t=0}; & $place 17 23 $at.Vector; & $op @{Op='imm';d=20;i=0}; & $op @{Op='addi';d=22;s=1;i=-1}
& $label 'vector_look'; & $load 1 17 256; & $unless0 1 'vector_end'; & $unless0 22 'vector_plain'; & $load 1 17 384; & $op @{Op='eq';d=0;s=1;t=20}; & $op @{Op='jump-p';u=0;Label='vector_plain'}
& $op @{Op='addi';d=20;s=1;i=0}; & $op @{Op='syncht'}; & $load 0 17 (384+4); & $load 2 17 (384+8); & $load 1 17 (384+12); & $load 4 17 (384+16); & $op @{Op='addi';d=3;s=17;i=640}; & $unless0 4 'vector_fill'; & $load 0 17 (384+4); & $call 'body_sum'; & $jump 'vector_told'
& $label 'vector_fill'; & $load 0 17 (384+4); & $call 'body_fill'; & $label 'vector_told'; & $store 17 (512+4) 0; & $op @{Op='syncht'}; & $store 17 512 20; & $jump 'vector_look'
& $label 'vector_plain'; & $load 1 17 0; & $unless0 1 'vector_go'; & $rest; & $jump 'vector_look'
& $label 'vector_go'; & $op @{Op='addi';d=0;s=18;i=0}; & $place 1 18 131072; & $op @{Op='addi';d=2;s=16;i=96}; & $place 3 18 163840; & $call 'body_nibble'; & $load 1 19 0; & $op @{Op='addi';d=1;s=1;i=1}; & $store 19 0 1; & $jump 'vector_look'
& $label 'vector_end'; & $lock 3; & $end

# ---- The thread that copies and keeps time. r16 the task, r17 the next record, r18 fast memory, r19 batch number, r20 bytes a piece, r21 batches, r22 place in the region, r23 the page, r24 region bytes, r26 flags, r27 the queue is running
#   stack from 48 on: 48 start ticks, 56 start cycles, 64 rounds at the start (vectors, matrix), 72 wrong batches, 76 first batch of this task, 80 best piece, 84 its ticks, 88 command number, 92 about the thread
& $label 'probe_director'; & $enter 64; & $store 29 92 0; & $load 23 0 20; & $load 18 0 0; & $load 16 0 4; & $place 17 23 $at.Records; & $op @{Op='imm';d=1;i=0}; & $store 29 88 1; & $imm 1 65536; & $store 29 80 1; & $imm 1 -1; & $store 29 84 1; & $op @{Op='imm';d=27;i=0}
# Fill: 0 of the tasks holds how many batches the region has
& $load 21 16 0; & $op @{Op='imm';d=19;i=0}; & $label 'fill_one'
& $op @{Op='addi';d=0;s=18;i=0}; & $op @{Op='addi';d=2;s=19;i=1}; & $op @{Op='imm';d=3;i=1}; & $call 'director_command'                             # a batch of random bytes in fast memory, and its checksum
& $place 1 23 $at.Sums; & $op @{Op='asl-i';d=2;s=19;i=2}; & $op @{Op='add';d=1;s=1;t=2}; & $store 1 0 0
& $imm 20 $batch; & $op @{Op='imm';d=0;i=0}; & $op @{Op='addi';d=1;s=18;i=0}; & $op @{Op='asl-i';d=2;s=19;i=21}; & $op @{Op='add';d=2;s=2;t=23}; & $place 2 2 $at.Region; & $call 'director_send'; if(!$Emulate){ & $op @{Op='dmwait';d=0} }; & $op @{Op='imm';d=27;i=0}
& $op @{Op='addi';d=19;s=19;i=1}; & $op @{Op='gtu';d=0;s=21;t=19}; & $op @{Op='jump-p';u=0;Label='fill_one'}
# the second page of fast memory: random bytes for operands, zeros for the unit's tables
& $place 0 18 $pageTwo; & $imm 2 9001; & $op @{Op='imm';d=3;i=1}; & $call 'director_command'
& $place 1 18 $fast.Tables; & $imm 2 8192; & $op @{Op='imm';d=0;i=0}; & $op @{Op='loop0-r';s=2;Label='fill_tables'}; & $label 'fill_tables'; & $store 1 0 0; & $op @{Op='addi';d=1;s=1;i=4}; & $op @{Op='endloop0'}
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=48}; & $op @{Op='addi';d=16;s=16;i=256}
# A task is 32 bytes: 0 kind (0 is the end), 4 batches in the region, 8 bytes a piece (0: the best so far), 12 loads (1 vectors, 2 matrix unit), 16 batches to read, 20 or ticks to read for, 24 bit 0: check every batch, bit 1: a candidate for the best piece, bit 2: forget the best
& $label 'task_next'; & $load 1 16 0; & $if0 1 'task_end'
& $load 26 16 24; & $op @{Op='lsr-i';d=1;s=26;i=2}; & $if0 1 'task_keep'; & $imm 1 -1; & $store 29 84 1; & $label 'task_keep'
& $load 20 16 8; & $unless0 20 'task_piece'; & $load 20 29 80; & $label 'task_piece'; & $load 21 16 16; & $load 24 16 4; & $op @{Op='imm';d=1;i=0}; & $store 29 72 1
& $load 1 16 12; & $op @{Op='imm';d=2;i=1}; & $op @{Op='and';d=3;s=1;t=2}; & $op @{Op='lsr-i';d=1;s=1;i=1}; & $place 4 23 $at.Vector; & $store 4 0 3; & $store 4 128 1; & $op @{Op='syncht'}
& $op @{Op='hwticks';d=10}; & $imm 3 ($Emulate ? 200000 : 9600); & $label 'task_settle'; & $rest; & $op @{Op='hwticks';d=4}; & $op @{Op='sub';d=4;s=4;t=10}; & $op @{Op='gtu';d=0;s=3;t=4}; & $op @{Op='jump-p';u=0;Label='task_settle'}      # half a millisecond for the others to be at work
& $call 'director_rounds'; & $store 29 64 0; & $store 29 68 1; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=29;t=0;Offset=48}; & $op @{Op='upcycle';d=0}; & $op @{Op='store-d';s=29;t=0;Offset=56}
& $op @{Op='imm';d=19;i=0}; & $call 'director_batch'; & $op @{Op='imm';d=19;i=1}; & $call 'director_batch'; & $op @{Op='imm';d=19;i=2}
& $label 'task_batch'; & $op @{Op='addi';d=0;s=19;i=-2}; & $call 'director_landed'
& $op @{Op='imm';d=1;i=1}; & $op @{Op='and';d=1;s=26;t=1}; & $if0 1 'task_unchecked'; & $op @{Op='addi';d=0;s=19;i=-2}; & $call 'director_check'; & $label 'task_unchecked'
& $load 1 16 20; & $if0 1 'task_count'; & $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='hwticks';d=4}; & $op @{Op='sub';d=4;s=4;t=2}; & $op @{Op='gtu';d=0;s=4;t=1}; & $op @{Op='jump-p';u=0;Label='task_last'}; & $jump 'task_more'
& $label 'task_count'; & $op @{Op='gtu';d=0;s=21;t=19}; & $op @{Op='jump-p';u=0;Label='task_more'}; & $jump 'task_last'
& $label 'task_more'; & $call 'director_batch'; & $op @{Op='addi';d=19;s=19;i=1}; & $jump 'task_batch'
& $label 'task_last'; & $op @{Op='addi';d=0;s=19;i=-1}; & $call 'director_landed'; if(!$Emulate){ & $op @{Op='dmwait';d=0} }; & $op @{Op='imm';d=27;i=0}
& $op @{Op='hwticks';d=4}; & $op @{Op='upcycle';d=6}; & $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='sub-d';d=4;s=4;t=2}; & $op @{Op='load-d';d=2;s=29;Offset=56}; & $op @{Op='sub-d';d=6;s=6;t=2}; & $op @{Op='store-d';s=17;t=4;Offset=16}; & $op @{Op='store-d';s=17;t=6;Offset=24}
& $call 'director_rounds'; & $load 2 29 64; & $load 3 29 68; & $op @{Op='sub';d=0;s=0;t=2}; & $op @{Op='sub';d=1;s=1;t=3}; & $store 17 32 0; & $store 17 36 1
& $place 4 23 $at.Vector; & $op @{Op='imm';d=0;i=0}; & $store 4 0 0; & $store 4 128 0; & $op @{Op='syncht'}
& $op @{Op='addi';d=0;s=19;i=-1}; & $call 'director_check'                                                      # what lies in the ring at the end is checked in every task
& $op @{Op='addi';d=0;s=19;i=-2}; & $call 'director_check'
& $load 1 16 0; & $store 17 0 1; & $store 17 4 24; & $store 17 8 20; & $load 1 16 12; & $store 17 12 1; & $store 17 40 19; & $load 1 29 72; & $store 17 44 1; & $load 1 16 28; & $store 17 48 1
# the best piece: fewest ticks among candidates, which all read the same number of batches
& $op @{Op='lsr-i';d=1;s=26;i=1}; & $op @{Op='imm';d=2;i=1}; & $op @{Op='and';d=1;s=1;t=2}; & $if0 1 'task_over'; & $load 1 17 16; & $load 2 29 84; & $op @{Op='gtu';d=0;s=2;t=1}; & $op @{Op='jump-p';u=0;Label='task_best'}; & $jump 'task_over'; & $label 'task_best'; & $store 29 84 1; & $store 29 80 20
& $label 'task_over'; & $op @{Op='addi';d=17;s=17;i=64}; & $op @{Op='addi';d=16;s=16;i=32}; & $jump 'task_next'
& $label 'task_end'; & $place 1 23 $at.Stop; & $op @{Op='imm';d=2;i=1}; & $store 1 0 2; & $op @{Op='syncht'}; & $load 16 29 92; & $end
# rounds so far: r0 of the vector threads, r1 of the matrix unit
& $label 'director_rounds'; & $place 2 23 $at.Rounds; & $load 1 2 0; & $op @{Op='imm';d=0;i=0}; foreach($t in 1..4){ & $load 3 2 (128*$t); & $op @{Op='add';d=0;s=0;t=3} }; & $op @{Op='return'}
# tell vector thread 1 what to do and wait: r0 where, r2 which random numbers, r3 1 to write them, 0 to add up what is there. Gives the checksum in r0
& $label 'director_command'; & $place 4 23 $at.Command; & $store 4 4 0; & $store 4 8 2; & $imm 1 ($batch/128); & $store 4 12 1; & $store 4 16 3; & $load 5 29 88; & $op @{Op='addi';d=5;s=5;i=1}; & $store 29 88 5; & $op @{Op='syncht'}; & $store 4 0 5
& $label 'command_wait'; if($Emulate){ & $op @{Op='addi';d=8;s=5;i=0}; & $imm 6 124; & $op @{Op='trap0';i=1}; & $op @{Op='addi';d=5;s=8;i=0} }else{ & $op @{Op='pause';i=16} }; & $load 1 4 128; & $op @{Op='eq';d=0;s=1;t=5}; & $op @{Op='jump-p';u=0;Label='command_done'}; & $jump 'command_wait'
& $label 'command_done'; & $op @{Op='syncht'}; & $load 0 4 132; & $op @{Op='return'}
# compare batch r0, which stands in the ring, with what was written
& $label 'director_check'; & $enter 0; & $op @{Op='addi';d=16;s=0;i=0}; & $op @{Op='imm';d=1;i=1}; & $op @{Op='and';d=0;s=16;t=1}; & $op @{Op='asl-i';d=0;s=0;i=21}; & $op @{Op='add';d=0;s=0;t=18}; & $op @{Op='imm';d=2;i=0}; & $op @{Op='imm';d=3;i=0}
# the command number lies in the caller's frame: this one is 56 bytes further down
& $place 4 23 $at.Command; & $store 4 4 0; & $store 4 8 2; & $imm 1 ($batch/128); & $store 4 12 1; & $store 4 16 3; & $load 5 29 (56+88); & $op @{Op='addi';d=5;s=5;i=1}; & $store 29 (56+88) 5; & $op @{Op='syncht'}; & $store 4 0 5
& $label 'check_wait'; if($Emulate){ & $op @{Op='addi';d=8;s=5;i=0}; & $imm 6 124; & $op @{Op='trap0';i=1}; & $op @{Op='addi';d=5;s=8;i=0} }else{ & $op @{Op='pause';i=16} }; & $load 1 4 128; & $op @{Op='eq';d=0;s=1;t=5}; & $op @{Op='jump-p';u=0;Label='check_done'}; & $jump 'check_wait'; & $label 'check_done'; & $op @{Op='syncht'}; & $load 20 4 132
& $op @{Op='addi';d=0;s=16;i=0}; & $call 'director_which'; & $op @{Op='asl-i';d=0;s=0;i=2}; & $place 1 23 $at.Sums; & $op @{Op='add';d=1;s=1;t=0}; & $load 1 1 0; & $op @{Op='eq';d=0;s=1;t=20}; & $op @{Op='jump-p';u=0;Label='check_right'}
& $load 1 29 (56+72); & $op @{Op='addi';d=1;s=1;i=1}; & $store 29 (56+72) 1; & $label 'check_right'; & $leave
# which batch of the region is read as batch r0 of a task: r0 modulo r24. r1 and r2 are lost
& $label 'director_which'; & $op @{Op='gtu';d=0;s=24;t=0}; & $op @{Op='jump-p';u=0;Label='which_done'}; & $op @{Op='sub';d=0;s=0;t=24}; & $jump 'director_which'; & $label 'which_done'; & $op @{Op='return'}
# asks for batch r19 of the task, into its half of the ring
& $label 'director_batch'; & $op @{Op='allocframe';Bytes=8}; & $op @{Op='addi';d=0;s=19;i=0}; & $call 'director_which'; & $op @{Op='asl-i';d=1;s=0;i=21}; & $op @{Op='add';d=1;s=1;t=23}; & $place 1 1 $at.Region
& $op @{Op='imm';d=2;i=1}; & $op @{Op='and';d=2;s=19;t=2}; & $op @{Op='asl-i';d=2;s=2;i=21}; & $op @{Op='add';d=2;s=2;t=18}; & $op @{Op='addi';d=0;s=19;i=0}; & $call 'director_send'; & $op @{Op='dealloc-return'}
# a chain of requests, r20 bytes each, 2 MB in all: r0 number of the batch, r1 from, r2 to. r25 is the last request sent, r27 whether there was one
& $label 'director_send'; & $op @{Op='imm';d=3;i=3}; & $op @{Op='and';d=9;s=0;t=3}; & $op @{Op='asl-i';d=3;s=9;i=13}; & $op @{Op='add';d=3;s=3;t=23}; & $op @{Op='addi';d=3;s=3;i=$at.Requests}; & $op @{Op='addi';d=6;s=3;i=0}; & $imm 7 $batch; & $imm 8 0x30000000L; & $op @{Op='or';d=8;s=8;t=20}
& $label 'send_one'; & $op @{Op='addi';d=4;s=6;i=0}; & $op @{Op='addi';d=6;s=6;i=16}; & $op @{Op='sub';d=7;s=7;t=20}; & $store 4 0 6; & $store 4 4 8; & $store 4 8 1; & $store 4 12 2; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='add';d=2;s=2;t=20}
& $if0 7 'send_chained'; & $op @{Op='dccleana';s=4}; & $jump 'send_one'
& $label 'send_chained'; & $op @{Op='imm';d=5;i=0}; & $store 4 0 5; & $op @{Op='dccleana';s=4}; & $op @{Op='syncht'}; & $op @{Op='asl-i';d=1;s=9;i=2}; & $op @{Op='add';d=1;s=1;t=23}; & $store 1 3840 4; & $op @{Op='addi';d=6;s=4;i=0}
if($Emulate){ # what the engine does: from request to request
    & $label 'engine_one'; & $load 1 3 8; & $load 2 3 12; & $load 4 3 4; & $imm 5 0xFFFFFFL; & $op @{Op='and';d=4;s=4;t=5}; & $op @{Op='lsr-i';d=4;s=4;i=7}; & $op @{Op='loop0-r';s=4;Label='engine_line'}; & $label 'engine_line'; & $op @{Op='vload';d=0;s=1;Offset=0}; & $op @{Op='vstore';s=2;t=0;Offset=0}; & $op @{Op='addi';d=1;s=1;i=128}; & $op @{Op='addi';d=2;s=2;i=128}; & $op @{Op='endloop0'}
    & $load 3 3 0; & $unless0 3 'engine_one'; & $op @{Op='return'} }
else{ & $op @{Op='release-at';s=3}; & $unless0 27 'send_link'; & $op @{Op='dmstart';s=3}; & $op @{Op='imm';d=27;i=1}; & $op @{Op='addi';d=25;s=6;i=0}; & $op @{Op='return'}; & $label 'send_link'; & $op @{Op='dmlink';s=25;t=3}; & $op @{Op='dmpoll';d=0}; & $op @{Op='addi';d=25;s=6;i=0}; & $op @{Op='return'} }
# waits until the last request of batch r0 is done
& $label 'director_landed'; if(!$Emulate){ & $op @{Op='imm';d=1;i=3}; & $op @{Op='and';d=0;s=0;t=1}; & $op @{Op='asl-i';d=0;s=0;i=2}; & $op @{Op='add';d=0;s=0;t=23}; & $load 8 0 3840; & $label 'landed_more'; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=8}; & $op @{Op='syncht'}; & $load 2 8 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $unless0 2 'landed_done'; & $op @{Op='pause';i=8}; & $jump 'landed_more'; & $label 'landed_done' }; & $op @{Op='return'}

# ---- Kernels
$pack={ param([hashtable[]]$steps) ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$steps),[HexagonPacketOptions]::Create(4,31,$true)) }
# body_fill: r0 where, r1 vectors, r2 a number, r3 scratch: xorshift in 32 lanes. body_sum: r0 where, r1 vectors, r3 scratch. Both give a checksum in r0: a += x, b += a for each vector in turn, then all lanes of b + 2 a
$checked={ param([string]$name,[bool]$write) $k=[StepList]::new($name); foreach($v in 1,2){ $k.R3('vxor',$v,$v,$v) }
    if($write){ $k.Imm(4,-1640531535); $k.R3('mpyi',2,2,4); $k.Imm(5,32); $k.Imm(6,1664525); $k.Imm(7,1); $k.I('addi',8,0,0); $k.Loop(0,5,'seed'); $k.R3('mpyi',2,2,6); $k.I('addi',2,2,12345); $k.R3('or',9,2,7); $k.Store('store',9,8,0); $k.I('addi',8,8,4); $k.Op('endloop0'); $k.Op('syncht'); $k.Load('vload',0,0,0); $k.Imm(4,13); $k.Imm(5,17); $k.Imm(6,5) }
    $k.Loop(0,1,'line')
    if($write){ $k.R3('vasl-w',3,0,4); $k.R3('vxor',0,0,3); $k.R3('vlsr-uw',3,0,5); $k.R3('vxor',0,0,3); $k.R3('vasl-w',3,0,6); $k.R3('vxor',0,0,3); $k.Store('vstore',0,0,0) }else{ $k.Load('vload',0,0,0) }
    $k.R3('vadd-w',1,1,0); $k.R3('vadd-w',2,2,1); $k.I('addi',0,0,128); $k.Op('endloop0')
    $k.R3('vadd-w',2,2,1); $k.R3('vadd-w',2,2,1); foreach($n in 64,32,16,8){ $k.Imm(7,$n); $k.Align(3,2,2,7); $k.R3('vadd-w',2,2,3) }; $k.Steps.Add(@{Op='valign-imm';d=3;s=2;t=2;i=4}); $k.R3('vadd-w',2,2,3); $k.Store('vstore',2,3,0); $k.Op('syncht'); $k.Load('load',0,3,0); $k.Op('return'); ,$k.Steps.ToArray() }
$kernels=[Collections.Generic.List[object]]::new(); $add={ param([string]$name,[object]$steps) $kernels.Add([HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op='label';Name=$name}))); $kernels.Add([HexagonStep[]]$steps) }
& $add 'body_fill' (& $pack (& $checked 'fill' $true)); & $add 'body_sum' (& $pack (& $checked 'sum' $false)); & $add 'body_nibble' (& $pack ([RowKernels]::NibbleRow('nibble')))
if(!$Emulate){ $library=$script:Hexagon.GetType().Assembly; & $add 'body_matrix' ([HexagonMatrixBuilder]::Build($script:Hexagon,'matrix',[MatrixNumbers]::Kernel($library,$blocks,1,[HexagonTap]::Line(1,1,0),4096,2))) }
# ---- The phone wrapper up to the job: power, fast memory, the locks, with this job's sizes, and its entry for weights that stay on the phone
$w=[Collections.Generic.List[hashtable]]::new()
if(!$Emulate){ $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $base=@($wrapper.Steps); [int]$start=-1; for([int]$i=0;$i -lt $base.Count;$i++){ if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){ $start=$i; break } }
    if($start -lt 0){ throw 'The wrapper has no connected_job.' }; $least=@(4,$layout.InputBytes,$layout.WeightBytes,$layout.ParameterBytes,$layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [long]$vtcm=$layout.VtcmBytes; [int]$asked=0; [int]$checked=0; [int]$lengths=0; [int]$paged=0
    for([int]$i=0;$i -lt $start;$i++){ $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){ [long]$v=$least[[int](($base[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$v -shr 16; $lengths++ }
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); [long]$new=-1
            if($step.x -eq 1 -and $v -eq $old){ $new=$vtcm; $asked++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$vtcm-1; $checked++ }
            if($new -ge 0){ $step.i=$new -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$new -shr 16 } }
        # pages of 4 MB: the matrix unit reads two tiles at a time, which must lie in one page
        if($step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $base[$i+1].Op -eq 'imm' -and $base[$i+1].d -eq 3 -and $i -ge 2 -and $base[$i-1].Op -eq 'hi' -and $base[$i-1].x -eq 1 -and $base[$i-2].Op -eq 'lo'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $paged++; continue }
        $w.Add($step) }
    if($asked -ne 1 -or $checked -ne 1 -or $lengths -ne 5 -or $paged -ne 1){ throw "The wrapper's sizes were not found ($asked, $checked, $lengths, $paged)." } }
[hashtable[]]$front=$w.ToArray()+$j.ToArray(); if(!$Emulate){ $front=@(Add-PowerMLResidentPayloadEntry -Steps $front -Layout ([pscustomobject]$layout)) }
$all=[Collections.Generic.List[HexagonStep]]::new(); [Collections.Generic.List[hashtable]]$list=$front
$make={ $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon,[object[]]$list.ToArray())); foreach($k in $kernels){ $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon,$all.ToArray()) }
[int]$n=0; foreach($f in $far){ $list.Insert($list.IndexOf($f.Pc),@{Op='label';Name="asks_$n"}); $n++ }; $null=New-Item -ItemType Directory -Force -Path $Out; $code=& $make
[int]$n=0; foreach($f in $far){ [long]$d=($code.Labels[$f.To]-$code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i=$d -band 65535; $f.High.i=$d -shr 16; $n++ }; $code=& $make
if($Emulate){ $image=[byte[]]::new($code.Size); [HexagonEncoder]::Encode([HexagonEncoder]::Create($script:Hexagon),$all.ToArray(),$code,0L,[Collections.Generic.Dictionary[string,long]]::new(),$image,0); for([int]$i=0;$i -lt $image.Length;$i+=4){ [long]$u=[BitConverter]::ToUInt32($image,$i); if(($u -band 0xFFFFFFE0L) -eq 0x681EC000L){ [BitConverter]::GetBytes([uint32]($u-0xA0000L)).CopyTo($image,$i) } }; [IO.File]::WriteAllBytes("$Out/job.packed.bin",$image) }
else{ $made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all.ToArray()); [IO.File]::WriteAllBytes("$Out/libkokoro_generator_tail_skel.so",$made.Bytes); "imports: $($made.Layout.Imports -join ', ')" }
[pscustomobject]$layout|Export-Clixml -LiteralPath "$Out/runner-layout.clixml"; [pscustomobject]@{Sums=$at.Sums;Records=$at.Records;Region=$at.Region;Batch=$batch;Samples=$layout.Samples;PairsPerRound=2*$blocks;WeightsPerRound=$pairs*64*$sets*128}|Export-Clixml -LiteralPath "$Out/places.clixml"; "built: $($all.Count) steps, $($code.Size) bytes"
