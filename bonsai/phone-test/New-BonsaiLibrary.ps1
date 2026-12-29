#requires -Version 7.4
<#
.SYNOPSIS
Builds the Hexagon V73 library of the Bonsai phone test: one program that fills and checks main memory, reads it at full speed, and multiplies rows by matrices of 2-bit weights with a scale for every 128 inputs.

.DESCRIPTION
What to do is a list of tasks in the input buffer, 128 bytes a task, so one library serves every question. PSC emits all of it; the phone wrapper (power, fast memory, the locks) is PowerML's own.
Two threads: this one drives the copying engine and the matrix unit, the other can take over the scales on a vector unit of its own.
Nothing here has a model in it.

A task, in words of 4 bytes: 0 kind (0 the end, 1 fill, 2 check, 3 read, 4 multiply), 1 address, 2 flags (1 the address counts from the weights buffer, 2 the numbers are the last task's outputs, 4 weights stream from main memory,
8 the other thread does the scales, 16 nothing to take off, 32 make the outputs into the next task's numbers), 3 blocks of 1 MB, or batches to multiply, 4 which made-up numbers.
For a multiply: 5 inputs / 32, 6 bytes a panel, 7 panels a batch, 8 bytes a batch, 9 passes, 10 multiplies a pass, 11 of the last pass, 12 which kernels (0, 1, 2 for 1, 2, 4 words), 13 groups of 128, 14 groups a pass, 15 bytes from one word's numbers to the next's,
for the scales: 16 passes, 17 turns a pass, 18 of the last pass, 19 bytes between groups, 20 where the numbers are in the input buffer, 21 their bytes, 22 where they go in the output buffer, 23 where the outputs go there,
24 bytes from one word's outputs to the next's, 25 batches until the outputs start again, 26 batches until the weights start again, 27 sets of 64 outputs to make into numbers, 28 places to shift them down, 29 zeros' vectors.
A record, 64 bytes: 0 state (1 done, 2 a copy never came, 3 the other thread never came), 4 blocks or batches done, 8 ticks of 19.2 MHz, 16 cycles, 24 cycles waited for copies, 32 ticks for the tiles of numbers, 40 cycles waited for the other thread, 48 wrong blocks, 52 the first of them.
#>
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,[string]$PscKernels)
$ErrorActionPreference='Stop'; $PowerML=(Resolve-Path -LiteralPath $PowerML).Path; $null=New-Item -ItemType Directory -Force -Path $Out; $Out=(Resolve-Path -LiteralPath $Out).Path
. "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"; . "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"
if(!$PscKernels){ $PscKernels=Join-Path (Split-Path $script:Psc.Path) 'transfer/hexagon-kernels' }
if(!(Test-Path -LiteralPath "$PscKernels/Kernels.ps1")){ $PscKernels="$PowerML/build/psc/kernels/$($script:Psc.Commit)"; if(!(Test-Path -LiteralPath "$PscKernels/Kernels.ps1")){ $null=New-Item -ItemType Directory -Force -Path $PscKernels; Invoke-WebRequest -Uri "https://raw.githubusercontent.com/MansfieldPlumbing/PSC/$($script:Psc.Commit)/transfer/hexagon-kernels/Kernels.ps1" -OutFile "$PscKernels/Kernels.ps1" } }
. "$PowerML/yue2/phone-test/LowBit.Common.ps1"; . "$PscKernels/Kernels.ps1"; . "$PSScriptRoot/BonsaiKernels.ps1"
# ---- Where things stand in what comes back (r23): 0 to 127 the runner's, 256 what goes on now, 1024 about the other thread, 1280 rows ready, 1408 rows scaled, 1536 stop, 1664 four rows to scale, 2048 four requests to the copying engine,
#   4096 records of 64 bytes, 12288 the other thread's stack; from 32768 on what the tasks say
$at=@{Now=256;Thread=1024;Ready=1280;Scaled=1408;Stop=1536;Rows=1664;Requests=2048;Records=4096;Stack=12288;Free=32768}; [int]$stack=16384
# $now: 0 the engine runs, 4 the last request, 8 cycles waited for copies, 16 cycles waited for the other thread, 24 ticks at the start, 32 cycles at the start, 40 the next batch of weights, 44 rows made ready, 48 ticks for the tiles, 56 what went wrong
[int]$page=4194304; [int]$slot=163840; [int]$block=1048576
# Fast memory, second page of 4 MB: tiles of numbers for up to 17,408 inputs, four rows' sums, the two column tables and 128 bytes of zeros, then two batches of weights. First page: scratch.
$fast=@{Tiles=$page;Sums=$page+1114112;Tables=$page+1114112+4*$slot;Ring=$page+2*$block}; if($fast.Tables+4096 -gt $fast.Ring){ throw 'Fast memory overlaps.' }
$layout=[ordered]@{Tiles=1;InputBytes=26624;WeightBytes=4096;ParameterBytes=4096;OutputBytes=65536L;VtcmBytes=8388608L;PcmOffset=0;Samples=32768;ResidentPayloads=$true}

$far=[Collections.Generic.List[hashtable]]::new(); $address={ param([int]$r,[string]$to) $l=@{Op='lo';x=$r;i=0}; $h=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
$call={ param([string]$to) & $address 14 $to; & $op @{Op='callr';s=14} }
$move={ param([int]$d,[int]$s) & $op @{Op='addi';d=$d;s=$s;i=0} }; $plus={ param([int]$d,[int]$s,[int]$t) & $op @{Op='add';d=$d;s=$s;t=$t} }
$over={ param([int]$s,[int]$t,[string]$to) & $op @{Op='gtu';d=0;s=$s;t=$t}; & $op @{Op='jump-p';u=0;Label=$to} }                          # goes on at the label if r{s} is above r{t}
$same={ param([int]$s,[int]$t,[string]$to) & $op @{Op='eq';d=0;s=$s;t=$t}; & $op @{Op='jump-p';u=0;Label=$to} }
$task={ param([int]$d,[int]$n) & $read $d 16 (4*$n) }                                                                                   # word n of the task
$flag={ param([int]$bit,[string]$to) & $task 1 2; & $op @{Op='imm';d=0;i=$bit}; & $op @{Op='and';d=1;s=1;t=0}; & $when 1 0 $to }         # goes on at the label if the flag is not set; r0, r1 are lost
$nowRead={ param([int]$d,[int]$o) & $read $d 23 ($at.Now+$o) }; $nowWrite={ param([int]$o,[int]$t) & $write 23 ($at.Now+$o) $t }
$waited={ param([int]$from,[int]$o) & $op @{Op='upcycle';d=2}; & $op @{Op='sub-d';d=$from;s=2;t=$from}; & $op @{Op='load-d';d=2;s=23;Offset=($at.Now+$o)}; & $op @{Op='add-d';d=2;s=2;t=$from}; & $op @{Op='store-d';s=23;t=2;Offset=($at.Now+$o)} }

# ---- The job. r16 the task, r17 its record, r18 fast memory, r19 the batch, r20 the input buffer, r21 the weights buffer, r22 the tables, r23 what comes back
& $label 'connected_job'; & $enter 0; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
& $op @{Op='addi';d=0;s=23;i=128}; & $imm 1 (($at.Stack-128)/128); & $call 'body_zeros'; & $op @{Op='syncht'}
& $place 0 18 $fast.Tables; & $move 1 22; & $imm 2 4096; & $copy
# the other thread
& $place 16 23 $at.Thread; & $write 16 20 23; & $write 16 0 18; & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $write 1 16 0; & $imm 0 0xFFFEFF00L; & $write 1 20 0; & $imm 0 $stack; & $write 1 24 0; & $place 0 23 $at.Stack; & $write 1 28 0; & $op @{Op='syncht'}
& $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 'job_other'; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $write 16 32 0
& $move 16 20; & $place 17 23 $at.Records
& $label 'job_next'; & $task 1 0; & $when 1 0 'job_end'; & $op @{Op='imm';d=0;i=0}; & $op @{Op='imm';d=1;i=0}; foreach($o in 8,16,48,56){ & $op @{Op='store-d';s=23;t=0;Offset=($at.Now+$o)} }; & $nowWrite 40 0
& $task 24 1; & $flag 1 'job_absolute'; & $plus 24 24 21; & $label 'job_absolute'
& $task 1 0; & $when 1 4 'job_multiply'; & $when 1 1 'job_fill'

# ---- Read, or check. r24 the first address, r25 blocks, r26 wrong ones
& $task 25 3; & $op @{Op='imm';d=26;i=0}; & $op @{Op='imm';d=19;i=0}; & $call 'job_clock'; foreach($n in 0,1){ & $op @{Op='imm';d=1;i=$n}; & $call 'job_block_in' }
& $label 'read_block'; & $move 1 19; & $call 'job_landed'; & $nowRead 1 56; & $when 1 0 'read_here'; & $jump 'job_record'; & $label 'read_here'
& $task 1 0; & $when 1 3 'read_unchecked'; & $op @{Op='imm';d=0;i=1}; & $op @{Op='and';d=0;s=19;t=0}; & $op @{Op='asl-i';d=0;s=0;i=20}; & $plus 0 0 18; & $place 0 0 $fast.Ring; & $imm 1 ($block/128); & $task 2 4; & $plus 2 2 19; & $move 3 18; & $call 'body_check'
& $move 1 0; & $when 1 0 'read_unchecked'; & $op @{Op='addi';d=26;s=26;i=1}; & $write 17 48 26; & $when 26 1 'read_first'; & $jump 'read_unchecked'; & $label 'read_first'; & $write 17 52 19
& $label 'read_unchecked'; & $op @{Op='addi';d=1;s=19;i=2}; & $call 'job_block_in'; & $op @{Op='addi';d=19;s=19;i=1}; & $over 25 19 'read_block'; & $jump 'job_record'
# asks for block r1 of a read, if there is one
& $label 'job_block_in'; & $over 25 1 'block_in'; & $op @{Op='return'}; & $label 'block_in'; & $op @{Op='asl-i';d=2;s=1;i=20}; & $plus 2 2 24; & $op @{Op='imm';d=3;i=1}; & $op @{Op='and';d=3;s=1;t=3}; & $op @{Op='asl-i';d=3;s=3;i=20}; & $plus 3 3 18; & $place 3 3 $fast.Ring; & $imm 6 $block; & $jump 'job_send'

# ---- Fill: made in one half of the ring while the other goes out
& $label 'job_fill'; & $task 25 3; & $op @{Op='imm';d=19;i=0}; & $call 'job_clock'
& $label 'fill_block'; & $op @{Op='addi';d=1;s=19;i=-2}; & $op @{Op='imm';d=2;i=1}; & $over 19 2 'fill_wait'; & $jump 'fill_free'; & $label 'fill_wait'; & $call 'job_landed'; & $nowRead 1 56; & $when 1 0 'fill_free'; & $jump 'job_record'; & $label 'fill_free'
& $op @{Op='imm';d=26;i=1}; & $op @{Op='and';d=26;s=19;t=26}; & $op @{Op='asl-i';d=26;s=26;i=20}; & $plus 26 26 18; & $place 26 26 $fast.Ring; & $move 0 26; & $imm 1 ($block/128); & $task 2 4; & $plus 2 2 19; & $move 3 18; & $call 'body_make'
& $move 1 19; & $move 2 26; & $op @{Op='asl-i';d=3;s=19;i=20}; & $plus 3 3 24; & $imm 6 $block; & $call 'job_send'; & $op @{Op='addi';d=19;s=19;i=1}; & $over 25 19 'fill_block'; & $jump 'job_record'

# ---- Multiply. r24 the weights, later the panel's place in the ring; r25 panels left in the batch; r26 where the panel's outputs go; r27 batches until the outputs start again
& $label 'job_multiply'; & $write 23 ($at.Now+52) 24                                                                                    # Now + 52: where the weights begin
& $task 0 22; & $plus 0 0 23; & $flag 2 'multiply_given'; & $jump 'multiply_numbers'; & $label 'multiply_given'; & $task 0 22; & $plus 0 0 23; & $task 1 20; & $plus 1 1 20; & $task 2 21; & $copy; & $label 'multiply_numbers'
& $place 0 18 $fast.Tiles; & $task 1 29; & $call 'body_zeros'
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=17;t=0;Offset=32}; & $task 0 22; & $plus 0 0 23; & $place 1 18 $fast.Tiles; & $task 2 13; & $task 3 14; & $task 4 15; & $task 5 12; & $when 5 1 'tiles_2'; & $when 5 2 'tiles_4'
& $task 0 22; & $plus 0 0 23; & $call 'body_tiles_1'; & $jump 'tiles_done'; & $label 'tiles_2'; & $task 0 22; & $plus 0 0 23; & $call 'body_tiles_2'; & $jump 'tiles_done'; & $label 'tiles_4'; & $task 0 22; & $plus 0 0 23; & $call 'body_tiles_4'; & $label 'tiles_done'; & $op @{Op='syncht'}
& $op @{Op='hwticks';d=0}; & $op @{Op='load-d';d=2;s=17;Offset=32}; & $op @{Op='sub-d';d=0;s=0;t=2}; & $op @{Op='store-d';s=17;t=0;Offset=32}
& $op @{Op='imm';d=19;i=0}; & $flag 4 'multiply_stay'; & $call 'job_clock'; foreach($n in 0,1){ & $op @{Op='imm';d=1;i=$n}; & $call 'job_batch_in' }; & $jump 'multiply_start'
& $label 'multiply_stay'; foreach($n in 0,1){ & $op @{Op='imm';d=1;i=$n}; & $call 'job_batch_in' }; & $op @{Op='imm';d=1;i=1}; & $call 'job_landed'; & $nowRead 1 56; & $when 1 0 'multiply_there'; & $jump 'job_record'; & $label 'multiply_there'; & $call 'job_clock'
& $label 'multiply_start'; & $task 26 23; & $plus 26 26 23; & $task 27 25
& $label 'multiply_batch'; & $flag 4 'multiply_here'; & $move 1 19; & $call 'job_landed'; & $nowRead 1 56; & $when 1 0 'multiply_here'; & $jump 'job_record'; & $label 'multiply_here'
& $op @{Op='imm';d=24;i=1}; & $op @{Op='and';d=24;s=19;t=24}; & $op @{Op='asl-i';d=24;s=24;i=20}; & $plus 24 24 18; & $place 24 24 $fast.Ring; & $task 25 7
& $label 'multiply_panel'; & $flag 8 'multiply_slot'; & $op @{Op='imm';d=1;i=3}; & $call 'job_others'; & $nowRead 1 56; & $when 1 0 'multiply_slot'; & $jump 'job_record'; & $label 'multiply_slot'
& $nowRead 1 44; & $op @{Op='imm';d=0;i=3}; & $op @{Op='and';d=1;s=1;t=0}; & $imm 2 $slot; & $op @{Op='mpyi';d=9;s=1;t=2}; & $plus 9 9 18; & $place 9 9 $fast.Sums; & $move 8 9                          # r8, r9 where the sums go
& $place 10 18 $fast.Tiles; & $move 12 24; & $op @{Op='imm';d=13;i=128}; & $task 7 9; & $op @{Op='imm';d=2;i=2048}; & $op @{Op='imm';d=3;i=256}; & $place 6 18 $fast.Tables; & $op @{Op='addi';d=5;s=6;i=256}
& $label 'multiply_pass'; & $task 4 11; & $when 7 1 'multiply_last'; & $task 4 10; & $label 'multiply_last'; & $op @{Op='imm';d=11;i=31}; & $op @{Op='mxclracc'}
& $op @{Op='loop0-r';s=4;Label='multiply_one'}; & $label 'multiply_one'; & $op @{Op='mxmpy-w4a8-cm';s=10;t=11;u=12;v=13}; & $op @{Op='add';d=10;s=10;t=2}; & $op @{Op='add';d=12;s=12;t=3}; & $op @{Op='endloop0'}
& $op @{Op='imm';d=11;i=0}; foreach($p in 6,5){ & $op @{Op='bias-mxmem2';s=$p}; & $op @{Op='mxmem-after-retain-ub';s=9;t=11}; & $plus 9 9 2 }
& $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'multiply_passed'; & $jump 'multiply_pass'; & $label 'multiply_passed'; & $read 5 9 -4; & $op @{Op='syncht'}
# the scales: r0 to r5 as BonsaiKernels.Scale has them, r7 which kernel
& $move 0 8; & $task 6 5; & $op @{Op='asl-i';d=6;s=6;i=8}; & $plus 1 24 6; & $task 6 13; & $op @{Op='asl-i';d=6;s=6;i=6}; & $plus 2 1 6; & $task 6 2; & $op @{Op='imm';d=7;i=16}; & $op @{Op='and';d=6;s=6;t=7}; & $move 7 0; & $when 6 0 'multiply_take'; & $place 2 18 ($fast.Tables+512); & $label 'multiply_take'; & $move 0 7
& $move 3 26; & $task 4 24; & $op @{Op='addi';d=5;s=16;i=64}; & $task 7 12; & $move 8 0; & $flag 8 'multiply_self'
& $nowRead 9 44; & $op @{Op='imm';d=1;i=3}; & $op @{Op='and';d=1;s=9;t=1}; & $op @{Op='asl-i';d=1;s=1;i=5}; & $plus 1 1 23; & $op @{Op='addi';d=1;s=1;i=$at.Rows}; & $write 1 0 8; & $task 6 5; & $op @{Op='asl-i';d=6;s=6;i=8}; & $plus 6 24 6; & $write 1 4 6; foreach($n in 2,3,4,5,7){ & $write 1 (4*$n) $n }; & $op @{Op='syncht'}
& $op @{Op='addi';d=9;s=9;i=1}; & $nowWrite 44 9; & $write 23 $at.Ready 9; & $jump 'multiply_scaled'
& $label 'multiply_self'; & $task 1 5; & $op @{Op='asl-i';d=1;s=1;i=8}; & $plus 1 1 24; & $call 'job_scale'
& $label 'multiply_scaled'; & $op @{Op='addi';d=26;s=26;i=128}; & $task 1 6; & $plus 24 24 1; & $op @{Op='addi';d=25;s=25;i=-1}; & $when 25 0 'multiply_batched'; & $jump 'multiply_panel'
& $label 'multiply_batched'; & $op @{Op='addi';d=27;s=27;i=-1}; & $when 27 0 'multiply_again'; & $jump 'multiply_ask'; & $label 'multiply_again'; & $task 26 23; & $plus 26 26 23; & $task 27 25
& $label 'multiply_ask'; & $flag 4 'multiply_asked'; & $task 2 3; & $op @{Op='addi';d=1;s=19;i=2}; & $over 2 1 'multiply_more'; & $jump 'multiply_asked'
& $label 'multiply_more'; & $flag 8 'multiply_free'; & $op @{Op='imm';d=1;i=0}; & $call 'job_others'; & $nowRead 1 56; & $when 1 0 'multiply_free'; & $jump 'job_record'; & $label 'multiply_free'; & $op @{Op='addi';d=1;s=19;i=2}; & $call 'job_batch_in'
& $label 'multiply_asked'; & $op @{Op='addi';d=19;s=19;i=1}; & $task 1 3; & $over 1 19 'multiply_batch'
& $flag 8 'multiply_done'; & $op @{Op='imm';d=1;i=0}; & $call 'job_others'; & $label 'multiply_done'; & $op @{Op='syncht'}
& $label 'job_record'; & $op @{Op='upcycle';d=2}; & $op @{Op='hwticks';d=0}; & $op @{Op='load-d';d=4;s=23;Offset=($at.Now+24)}; & $op @{Op='sub-d';d=0;s=0;t=4}; & $op @{Op='store-d';s=17;t=0;Offset=8}; & $op @{Op='load-d';d=4;s=23;Offset=($at.Now+32)}; & $op @{Op='sub-d';d=2;s=2;t=4}; & $op @{Op='store-d';s=17;t=2;Offset=16}
foreach($pair in @(8,24),@(16,40)){ & $op @{Op='load-d';d=0;s=23;Offset=($at.Now+$pair[0])}; & $op @{Op='store-d';s=17;t=0;Offset=$pair[1]} }; & $write 17 4 19; & $call 'job_idle'
& $nowRead 1 56; & $when 1 0 'job_fine'; & $write 17 0 1; & $jump 'job_end'; & $label 'job_fine'; & $op @{Op='imm';d=1;i=1}; & $write 17 0 1
& $task 1 0; & $when 1 4 'job_narrow'; & $jump 'job_over'; & $label 'job_narrow'; & $flag 32 'job_over'; & $task 0 23; & $plus 0 0 23; & $task 1 22; & $plus 1 1 23; & $task 2 27; & $task 3 28; & $call 'body_narrow'
& $label 'job_over'; & $op @{Op='addi';d=16;s=16;i=128}; & $op @{Op='addi';d=17;s=17;i=64}; & $jump 'job_next'
& $label 'job_end'; & $place 1 23 $at.Stop; & $op @{Op='imm';d=2;i=1}; & $write 1 0 2; & $op @{Op='syncht'}; & $place 16 23 $at.Thread; & $read 1 16 32; & $when 1 0 'job_join'; & $jump 'job_joined'; & $label 'job_join'; & $read 0 16 28; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14}; & $label 'job_joined'
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $write 23 44 0; & $leave

# ---- Small parts. All lose r0 to r15.
& $label 'job_clock'; & $op @{Op='hwticks';d=0}; & $op @{Op='upcycle';d=2}; & $op @{Op='store-d';s=23;t=0;Offset=($at.Now+24)}; & $op @{Op='store-d';s=23;t=2;Offset=($at.Now+32)}; & $op @{Op='imm';d=0;i=0}; & $op @{Op='imm';d=1;i=0}; & $op @{Op='store-d';s=23;t=0;Offset=($at.Now+8)}; & $op @{Op='return'}
# asks for batch r1 of a multiply: the next of its weights
& $label 'job_batch_in'; & $task 2 3; & $over 2 1 'batch_in'; & $op @{Op='return'}; & $label 'batch_in'; & $nowRead 4 40; & $task 6 8; & $op @{Op='mpyi';d=2;s=4;t=6}; & $nowRead 3 52; & $plus 2 2 3; & $op @{Op='addi';d=4;s=4;i=1}; & $task 5 26; & $over 5 4 'batch_on'; & $op @{Op='imm';d=4;i=0}; & $label 'batch_on'; & $nowWrite 40 4
& $op @{Op='imm';d=3;i=1}; & $op @{Op='and';d=3;s=1;t=3}; & $op @{Op='asl-i';d=3;s=3;i=20}; & $plus 3 3 18; & $place 3 3 $fast.Ring; & $jump 'job_send'
# sends request r1: r6 bytes from r2 to r3
& $label 'job_send'; & $op @{Op='imm';d=4;i=3}; & $op @{Op='and';d=4;s=1;t=4}; & $op @{Op='asl-i';d=4;s=4;i=6}; & $plus 4 4 23; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $op @{Op='imm';d=5;i=0}; & $write 4 0 5; & $imm 5 0x30000000L; & $op @{Op='or';d=5;s=5;t=6}; & $write 4 4 5; & $write 4 8 2; & $write 4 12 3; & $op @{Op='dccleana';s=4}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=4}
& $nowRead 5 0; & $when 5 1 'send_link'; & $op @{Op='dmstart';s=4}; & $op @{Op='imm';d=5;i=1}; & $nowWrite 0 5; & $jump 'send_sent'; & $label 'send_link'; & $nowRead 5 4; & $op @{Op='dmlink';s=5;t=4}; & $op @{Op='dmpoll';d=0}; & $label 'send_sent'; & $nowWrite 4 4; & $op @{Op='return'}
& $label 'job_idle'; & $nowRead 5 0; & $when 5 0 'idle_now'; & $nowRead 5 56; & $when 5 2 'idle_now'; & $op @{Op='dmwait';d=0}; & $label 'idle_now'; & $op @{Op='imm';d=5;i=0}; & $nowWrite 0 5; & $op @{Op='return'}
# waits until request r1 is done, at most about a second
& $label 'job_landed'; & $op @{Op='upcycle';d=8}; & $op @{Op='imm';d=4;i=3}; & $op @{Op='and';d=4;s=1;t=4}; & $op @{Op='asl-i';d=4;s=4;i=6}; & $plus 4 4 23; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $imm 7 16777216
& $label 'landed_look'; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=4}; & $op @{Op='syncht'}; & $read 2 4 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $when 2 1 'landed_here'; & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'landed_lost'; & $op @{Op='pause';i=8}; & $jump 'landed_look'
& $label 'landed_lost'; & $op @{Op='imm';d=1;i=2}; & $nowWrite 56 1; & $label 'landed_here'; & $waited 8 8; & $op @{Op='return'}
# waits until the other thread is at most r1 rows behind
& $label 'job_others'; & $op @{Op='upcycle';d=8}; & $imm 7 16777216; & $label 'others_look'; & $nowRead 3 44; & $read 4 23 $at.Scaled; & $op @{Op='sub';d=3;s=3;t=4}; & $over 3 1 'others_wait'; & $waited 8 16; & $op @{Op='return'}
& $label 'others_wait'; & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'others_lost'; & $op @{Op='pause';i=8}; & $jump 'others_look'; & $label 'others_lost'; & $op @{Op='imm';d=1;i=3}; & $nowWrite 56 1; & $op @{Op='return'}
# the scales kernel for r7: 0, 1, 2
& $label 'job_scale'; & $op @{Op='allocframe';Bytes=8}; & $move 0 8; & $op @{Op='imm';d=6;i=1}; & $op @{Op='eq';d=0;s=7;t=6}; & $op @{Op='jump-p';u=0;Label='scale_2'}; & $op @{Op='imm';d=6;i=2}; & $op @{Op='eq';d=0;s=7;t=6}; & $op @{Op='jump-p';u=0;Label='scale_4'}
& $call 'body_scale_1'; & $op @{Op='dealloc-return'}; & $label 'scale_2'; & $call 'body_scale_2'; & $op @{Op='dealloc-return'}; & $label 'scale_4'; & $call 'body_scale_4'; & $op @{Op='dealloc-return'}

# ---- The other thread: r16 about it, r19 rows scaled, r23 what comes back
& $label 'job_other'; & $op @{Op='allocframe';Bytes=16}; & $move 16 0; & $read 23 16 20; & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55}; & $op @{Op='imm';d=19;i=0}
& $label 'other_look'; & $read 1 23 $at.Ready; & $over 1 19 'other_row'; & $read 1 23 $at.Stop; & $when 1 1 'other_end'; & $op @{Op='pause';i=8}; & $jump 'other_look'
& $label 'other_row'; & $op @{Op='syncht'}; & $op @{Op='imm';d=9;i=3}; & $op @{Op='and';d=9;s=19;t=9}; & $op @{Op='asl-i';d=9;s=9;i=5}; & $plus 9 9 23; & $op @{Op='addi';d=9;s=9;i=$at.Rows}; & $read 8 9 0; foreach($n in 1,2,3,4,5,7){ & $read $n 9 (4*$n) }; & $call 'job_scale'
& $op @{Op='addi';d=19;s=19;i=1}; & $op @{Op='syncht'}; & $write 23 $at.Scaled 19; & $jump 'other_look'
& $label 'other_end'; & $op @{Op='syncht'}; & $op @{Op='imm';d=0;i=0}; & $op @{Op='got-call';Import='qurt_thread_exit';d=14}

# ---- The kernels, in packets
$pack={ param([hashtable[]]$steps) ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$steps),[HexagonPacketOptions]::Create(4,15,$true)) }
$kernels=[Collections.Generic.List[object]]::new(); $add={ param([string]$name,[hashtable[]]$steps) $kernels.Add([HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op='label';Name="body_$name"}))); $kernels.Add([HexagonStep[]](& $pack $steps)) }
foreach($w in 1,2,4){ & $add "tiles_$w" ([BonsaiKernels]::Tiles("tiles$w",$w)); & $add "scale_$w" ([BonsaiKernels]::Scale("scale$w",$w)) }; & $add 'narrow' ([BonsaiKernels]::Narrow('narrow')); & $add 'zeros' ([BonsaiKernels]::Zeros('zeros')); & $add 'make' ([BonsaiKernels]::Numbers('make',$false)); & $add 'check' ([BonsaiKernels]::Numbers('check',$true))
# ---- Put together: the phone wrapper with this job's sizes, the job, the kernels; then the calls' distances, which need the places
[hashtable[]]$front=Get-LowBitFront $j.ToArray() $layout; [Collections.Generic.List[hashtable]]$list=$front; $all=[Collections.Generic.List[HexagonStep]]::new()
$put={ $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon,[object[]]$list.ToArray())); foreach($k in $kernels){ $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon,$all.ToArray()) }
[int]$n=0; foreach($f in $far){ $list.Insert($list.IndexOf($f.Pc),@{Op='label';Name="asks_$n"}); $n++ }; $code=& $put
[int]$n=0; foreach($f in $far){ [long]$d=($code.Labels[$f.To]-$code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i=$d -band 65535; $f.High.i=$d -shr 16; $n++ }; $null=& $put
$made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all.ToArray()); [byte[]]$library=$made.Bytes
# The one multiply: weight.n = mxmem(r12,r13) becomes weight.c, the 2-bit load that New-LowBitCheck.ps1 found exact on the phone
[uint32]$known=0x920CEDE1L; [int[]]$where=for([int]$i=0;$i -lt $library.Length;$i+=4){ if([BitConverter]::ToUInt32($library,$i) -eq $known){ $i } }; if($where.Count -ne 1){ throw "The weight.n word stands $($where.Count) times, not once." }; $library[$where[0]]=$loads['c']
[IO.File]::WriteAllBytes("$Out/libkokoro_generator_tail_skel.so",$library); [pscustomobject]$layout|Export-Clixml -LiteralPath "$Out/library-layout.clixml"
# The two column tables, 32 half-precision scales and 32 offsets of 0 each: they keep bits 0 to 7 and bits 8 to 15 of a sum. Then zeros.
[byte[]]$tables=[byte[]]::new(4096); foreach($p in 0,1){ for([int]$c=0;$c -lt 32;$c++){ [BitConverter]::GetBytes([uint32]((24-8*$p) -shl 10)).CopyTo($tables,256*$p+4*$c) } }; [IO.File]::WriteAllBytes("$Out/tables.bin",$tables)
"Library $((Get-FileHash "$Out/libkokoro_generator_tail_skel.so").Hash), $($library.Length) bytes, $($all.Count) steps. PSC $($script:Psc.Commit). Imports: $($made.Layout.Imports -join ', ')"
