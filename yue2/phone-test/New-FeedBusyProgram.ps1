#requires -Version 7.4
# The concurrent V73 feed experiment. The ordinary feed test remains unchanged.
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,
      [ValidateRange(1,5)][int]$Rounds=5,[switch]$BuildOnly,[string]$Adb,
      [string]$TwoBitFolder,[string]$SignedBitFolder)
$ErrorActionPreference='Stop'
if(!$BuildOnly){
    if(!$TwoBitFolder -or !$SignedBitFolder -or $Rounds -ne 5){throw 'A live busy run requires five rounds and both fresh baseline folders.'}
    & "$PSScriptRoot/Test-FeedBaseline.ps1" -TwoBitFolder $TwoBitFolder -SignedBitFolder $SignedBitFolder | Out-Null
}
$PowerML=(Resolve-Path -LiteralPath $PowerML).Path
$null=New-Item -ItemType Directory -Force -Path $Out
$Out=(Resolve-Path -LiteralPath $Out).Path
. "$PSScriptRoot/LowBit.Common.ps1"
. "$PowerML/Invoke-HexagonDevelopment.ps1"
. "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"
. "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"
Import-Module "$PSScriptRoot/Feed.BusyFixture.psm1" -Force
$fixture=New-FeedBusyFixture -Rounds $Rounds
$layout=$fixture.Layout
[int]$block=1048576; [int]$blocks=64; [int]$page=4194304
$at=@{Requests=512;Records=1024;Status=65536;Control=98304;Threads=131072;Stacks=196608;Region=8388608;Result=1048576}
$fast=@{Act=$page;Tables=$page+262144;Planes=$page+327680;Ring=$page+$block;Slots=$page+524288}
$far=[Collections.Generic.List[hashtable]]::new()
$address={ param([int]$r,[string]$to)
    $lo=@{Op='lo';x=$r;i=0}; $hi=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}
    $name="busy_address_$($far.Count)"; $j.Add(@{Op='label';Name=$name})
    $j.Add($pc); $j.Add($lo); $j.Add($hi); $j.Add(@{Op='add';d=$r;s=$r;t=15})
    $far.Add(@{From=$name;Low=$lo;High=$hi;To=$to})
}
$call={ param([string]$to) & $address 14 $to; & $op @{Op='callr';s=14} }
    $masked={ param([int]$d,[int]$s,[int]$mask,[int]$shift) & $op @{Op='imm';d=$d;i=$mask}; & $op @{Op='and';d=$d;s=$s;t=$d}; & $op @{Op='asl-i';d=$d;s=$d;i=$shift} }
    # The stack: 48 cycles waited, 56 tally, 60 the last request, 64 the engine runs, 72 to 104 the task's words 0 to 8
    $word={ param([int]$n) 72+4*$n }
    # Sends one request of 1 MB: r1 its number, r2 from, r3 to. r4 and r5 are lost
    $count=@{Sent=0}
    $send={ $count.Sent++; [int]$n=$count.Sent; & $masked 4 1 3 6; & $op @{Op='add';d=4;s=4;t=23}; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $op @{Op='imm';d=5;i=0}; & $write 4 0 5; & $imm 5 (0x30000000L+$block); & $write 4 4 5; & $write 4 8 2; & $write 4 12 3; & $op @{Op='dccleana';s=4}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=4}
        & $read 5 29 64; & $when 5 1 "feed_link_$n"; & $op @{Op='dmstart';s=4}; & $op @{Op='imm';d=5;i=1}; & $write 29 64 5; & $jump "feed_sent_$n"; & $label "feed_link_$n"; & $read 5 29 60; & $op @{Op='dmlink';s=5;t=4}; & $op @{Op='dmpoll';d=0}; & $label "feed_sent_$n"; & $write 29 60 4 }
    $idle={ & $op @{Op='dmwait';d=0}; & $op @{Op='imm';d=5;i=0}; & $write 29 64 5 }
    # Asks for block r1 of the task, into its half of the ring
    $ask={ & $masked 2 1 ($blocks-1) 0; & $op @{Op='asl-i';d=2;s=2;i=20}; & $op @{Op='add';d=2;s=2;t=23}; & $place 2 2 $at.Region; & $masked 3 1 1 20; & $op @{Op='add';d=3;s=3;t=18}; & $place 3 3 $fast.Ring; & $send }
    $clock={ & $op @{Op='hwticks';d=24}; & $op @{Op='upcycle';d=26} }

# A bounded DMA completion check. The descriptor is not reused until it lands.
$lands=@{Count=0}
$land={ $lands.Count++; $n=$lands.Count; & $masked 4 1 3 6; & $op @{Op='add';d=4;s=4;t=23}; & $op @{Op='addi';d=4;s=4;i=$at.Requests}
    & $imm 7 4194304; & $label "busy_land_poll_$n"; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=4}
    & $op @{Op='syncht'}; & $read 2 4 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $when 2 1 "busy_land_done_$n"
    & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 "busy_land_failed_$n"; & $op @{Op='pause';i=8}; & $jump "busy_land_poll_$n"
    & $label "busy_land_failed_$n"; & $place 4 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 4 16 1
    & $label "busy_land_done_$n" }

& $label 'connected_job'; & $enter 128
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
& $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=0}
foreach($off in 0,4,8,12,16,20,44){ & $write 6 $off 1 }
& $place 0 18 $fast.Tables; & $op @{Op='addi';d=1;s=22;i=0}; & $imm 2 4096; & $copy
& $place 0 18 $fast.Act; & $op @{Op='addi';d=1;s=20;i=0}; & $imm 2 4096; & $copy
# Each QuRT thread gets its own 16 KiB stack and a cache-line-separated descriptor.
& $op @{Op='imm';d=1;i=0}
foreach($t in 0..4){
    & $place 16 23 ($at.Threads+128*$t)
    & $op @{Op='imm';d=1;i=0}
    foreach($off in 24,32,36,40,44,96,100,104,108,112,116){ & $write 16 $off 1 }
    & $imm 1 $t; & $write 16 16 1; & $write 16 0 18; & $write 16 20 23
    & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $write 1 16 0
    & $imm 0 0xFFFEFF00L; & $write 1 20 0; & $imm 0 16384; & $write 1 24 0
    & $place 0 23 ($at.Stacks+16384*$t); & $write 1 28 0
}
& $op @{Op='syncht'}; & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55}
foreach($t in 0..4){
    & $place 16 23 ($at.Threads+128*$t)
    & $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 'busy_worker'
    & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}
    & $write 16 32 0; & $op @{Op='addi';d=2;s=0;i=0}; & $when 2 0 "busy_created_$t"
    & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 16 1; & $jump 'busy_stop'; & $label "busy_created_$t"
    & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=($t+1)}; & $write 6 20 1
}
& $op @{Op='addi';d=16;s=21;i=0}; & $place 17 23 $at.Records
& $op @{Op='imm';d=22;i=-1}; & $op @{Op='imm';d=25;i=0}
& $label 'busy_task'; & $read 1 16 0; & $when 1 0 'busy_stop'
& $read 1 16 4; & $op @{Op='eq';d=0;s=1;t=22}; & $op @{Op='jump-p';u=0;Label='busy_filled'}
& $op @{Op='addi';d=22;s=1;i=0}; & $op @{Op='addi';d=0;s=22;i=0}; & $call 'busy_fill'
& $label 'busy_filled'; & $read 1 16 36; & $op @{Op='addi';d=27;s=1;i=0}
# Separate exact pass over every block in the same mode. Keep the first raw result.
& $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 32 1
& $op @{Op='imm';d=1;i=0}; & $write 6 36 1
& $op @{Op='addi';d=0;s=27;i=0}; & $call 'busy_begin'
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $op @{Op='imm';d=1;i=0}; & $ask; & $op @{Op='imm';d=1;i=1}; & $ask
& $op @{Op='imm';d=19;i=0}; & $label 'busy_verify_block'
& $op @{Op='addi';d=1;s=19;i=0}; & $land
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $op @{Op='imm';d=0;i=0}; & $when 19 0 'busy_verify_first'; & $jump 'busy_verify_go'
& $label 'busy_verify_first'; & $place 0 23 $at.Result; & $imm 2 40960
& $op @{Op='mpyi';d=2;s=25;t=2}; & $op @{Op='add';d=0;s=0;t=2}
& $label 'busy_verify_go'; & $op @{Op='addi';d=1;s=22;i=0}
& $op @{Op='addi';d=2;s=27;i=0}; & $op @{Op='addi';d=3;s=19;i=0}; & $call 'busy_block'
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $op @{Op='addi';d=19;s=19;i=1}; & $read 20 16 24
& $op @{Op='gtu';d=0;s=20;t=19}; & $op @{Op='jump-p';u=0;Label='busy_verify_more'}; & $jump 'busy_verify_done'
& $label 'busy_verify_more'; & $op @{Op='addi';d=1;s=19;i=1}; & $op @{Op='gtu';d=0;s=20;t=1}
& $op @{Op='jump-p';u=0;Label='busy_verify_ask'}; & $jump 'busy_verify_block'
& $label 'busy_verify_ask'; & $ask; & $jump 'busy_verify_block'
& $label 'busy_verify_done'; & $op @{Op='dmwait';d=0}; & $op @{Op='imm';d=1;i=0}; & $write 29 64 1
& $call 'busy_freeze'; & $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $place 6 23 $at.Control; & $read 1 6 36; & $write 29 112 1
& $op @{Op='imm';d=1;i=0}; & $write 6 32 1; & $write 6 56 1
& $op @{Op='addi';d=0;s=27;i=0}; & $call 'busy_begin'
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='store-d';s=29;t=4;Offset=48}; & $write 29 56 4
& $op @{Op='imm';d=19;i=0}; & $write 29 120 25; & $write 29 124 27
& $clock
& $op @{Op='store-d';s=29;t=24;Offset=128}; & $op @{Op='store-d';s=29;t=26;Offset=136}
& $read 25 29 120; & $read 27 29 124
& $op @{Op='imm';d=1;i=0}; & $ask; & $op @{Op='imm';d=1;i=1}; & $ask
& $label 'busy_timed_block'
& $op @{Op='upcycle';d=8}; & $op @{Op='addi';d=1;s=19;i=0}; & $land
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $op @{Op='upcycle';d=2}; & $op @{Op='sub-d';d=8;s=8;t=2}
& $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='sub-d';d=2;s=2;t=8}; & $op @{Op='store-d';s=29;t=2;Offset=48}
& $op @{Op='imm';d=0;i=0}; & $op @{Op='addi';d=1;s=22;i=0}; & $op @{Op='addi';d=2;s=27;i=0}
& $op @{Op='addi';d=3;s=19;i=0}; & $call 'busy_block'
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_stop'
& $read 1 29 56; & $op @{Op='asl-i';d=2;s=1;i=1}; & $op @{Op='add';d=1;s=1;t=2}; & $op @{Op='add';d=1;s=1;t=5}; & $write 29 56 1
& $op @{Op='addi';d=19;s=19;i=1}; & $read 20 16 24
& $op @{Op='gtu';d=0;s=20;t=19}; & $op @{Op='jump-p';u=0;Label='busy_more'}
& $jump 'busy_timed_done'
& $label 'busy_more'; & $op @{Op='addi';d=1;s=19;i=1}; & $op @{Op='gtu';d=0;s=20;t=1}
& $op @{Op='jump-p';u=0;Label='busy_ask_more'}; & $jump 'busy_timed_block'
& $label 'busy_ask_more'; & $ask; & $jump 'busy_timed_block'
& $label 'busy_timed_done'
& $op @{Op='upcycle';d=2}; & $op @{Op='hwticks';d=0}
& $op @{Op='load-d';d=24;s=29;Offset=128}; & $op @{Op='load-d';d=26;s=29;Offset=136}
& $op @{Op='sub-d';d=2;s=2;t=26}; & $op @{Op='sub-d';d=0;s=0;t=24}
& $op @{Op='store-d';s=17;t=0;Offset=8}; & $op @{Op='store-d';s=17;t=2;Offset=16}
& $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='store-d';s=17;t=2;Offset=24}
& $read 1 29 56; & $write 17 32 1; & $write 17 36 19; & $op @{Op='imm';d=1;i=1}; & $write 17 0 1
& $op @{Op='dmwait';d=0}; & $op @{Op='imm';d=1;i=0}; & $write 29 64 1
& $call 'busy_freeze'; & $place 7 23 $at.Control; & $read 1 7 16; & $when 1 1 'busy_stop'
& $place 6 23 $at.Status
& $imm 7 128; & $op @{Op='mpyi';d=7;s=25;t=7}; & $op @{Op='add';d=6;s=6;t=7}
& $op @{Op='imm';d=0;i=0}; foreach($off in 12,20,28,36,44,52,60,68,76,84){ & $write 6 $off 0 }
& $op @{Op='imm';d=1;i=1}; & $write 6 0 1; & $write 6 4 27
foreach($part in 0..3){
    & $place 7 23 ($at.Threads+128*$part); & $read 1 7 96; & $write 6 (32+8*$part) 1
}
& $place 7 23 ($at.Threads+128*4); & $read 1 7 96; & $write 6 8 1; & $write 6 16 1
& $read 1 7 104; & $write 6 24 1
& $place 7 23 $at.Control; & $read 1 7 56; & $write 6 64 1
& $read 1 29 112; & $write 6 80 1
& $place 7 23 $at.Control; & $read 1 7 16; & $write 6 72 1
& $read 1 7 16; & $when 1 1 'busy_stop'
& $op @{Op='addi';d=16;s=16;i=64}; & $op @{Op='addi';d=17;s=17;i=64}; & $op @{Op='addi';d=25;s=25;i=1}; & $jump 'busy_task'

& $label 'busy_stop'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 4 1; & $op @{Op='syncht'}
# Once a bounded DMA poll fails, wait for outstanding writes before freeing
# the shared mapping. A hardware stall can block here until the host watchdog.
& $op @{Op='dmwait';d=0}
foreach($t in 0..4){
    & $place 6 23 $at.Control; & $read 5 6 20
    & $imm 1 $t; & $op @{Op='gtu';d=0;s=5;t=1}; & $op @{Op='jump-p';u=0;Label="busy_join_$t"}; & $jump 'busy_join_done'
    & $label "busy_join_$t"; & $place 16 23 ($at.Threads+128*$t)
    & $imm 7 4194304; & $label "busy_done_poll_$t"; & $read 1 16 44; & $when 1 1 "busy_joined_$t"
    & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 "busy_join_timeout_$t"; & $op @{Op='pause';i=16}; & $jump "busy_done_poll_$t"
    # QuRT has no timed join here. On a failed bounded poll, mark failure and
    # join before releasing memory; the host's job timeout can stop a stuck app.
    & $label "busy_join_timeout_$t"; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 16 1
    & $label "busy_joined_$t"; & $read 0 16 28; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14}
    & $op @{Op='addi';d=2;s=0;i=0}; & $when 2 0 "busy_join_ok_$t"
    # A failed join does not establish that the worker has stopped. Never
    # return through the wrapper with its stack or mappings still in use.
    # Exit this DSP thread without releasing the shared mapping. The host
    # watchdog covers a pending FastRPC invocation on this untested path.
    & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 16 1
    & $write 6 4 1; & $op @{Op='syncht'}; & $op @{Op='addi';d=0;s=1;i=0}
    & $op @{Op='got-call';Import='qurt_thread_exit';d=14}
    & $label "busy_join_ok_$t"
}
& $jump 'busy_join_done'
& $label 'busy_join_done'; & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55}
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 0 'busy_success'
& $op @{Op='imm';d=0;i=2}; & $jump 'busy_finish'
& $label 'busy_success'; & $op @{Op='imm';d=0;i=1}
& $label 'busy_finish'; & $write 23 44 0; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $leave

# Fill the 64 MiB uncached ring outside the measured interval. Every group
# repeats the four 256-byte runs in the host fixture, in the same order.
& $label 'busy_fill'; & $enter 0; & $op @{Op='addi';d=20;s=0;i=0}; & $op @{Op='imm';d=19;i=0}
& $label 'busy_fill_block'; & $place 6 23 $at.Region
& $op @{Op='asl-i';d=5;s=19;i=20}; & $op @{Op='add';d=6;s=6;t=5}
foreach($size in 0..3){ & $when 20 $size "busy_fill_size_$size" }
& $jump 'busy_fill_size_4'
foreach($size in 0..4){
    & $label "busy_fill_size_$size"
    $kinds=if($size -eq 4){@(0,1,2,3,3)}else{@($size)}
    $lengths=if($size -eq 4){@(524288,262144,131072,65536,65536)}else{@(1048576)}
    for($g=0;$g -lt $kinds.Count;$g++){
        & $place 7 21 (32768+1024*$kinds[$g]); & $op @{Op='asl-i';d=5;s=19;i=4}
        & $op @{Op='add';d=7;s=7;t=5}; & $imm 12 ([int]($lengths[$g]/1024)); & $call 'busy_fill_pattern'
    }
    & $jump 'busy_fill_next'
}
& $label 'busy_fill_next'; & $op @{Op='addi';d=19;s=19;i=1}; & $when 19 64 'busy_fill_done'; & $jump 'busy_fill_block'
& $label 'busy_fill_done'; & $op @{Op='syncht'}; & $leave
& $label 'busy_fill_pattern'
foreach($q in 0..3){ & $read (8+$q) 7 (4*$q) }
& $label 'busy_fill_k'; foreach($q in 0..3){
    & $op @{Op='imm';d=13;i=64}; & $op @{Op='loop0-r';s=13;Label="busy_fill_word_$q"}
    & $label "busy_fill_word_$q"; & $write 6 0 (8+$q); & $op @{Op='addi';d=6;s=6;i=4}; & $op @{Op='endloop0'}
}
& $op @{Op='addi';d=12;s=12;i=-1}; & $when 12 0 'busy_fill_return'; & $jump 'busy_fill_k'
& $label 'busy_fill_return'; & $op @{Op='return'}

# Publish a new epoch, then wait for all five workers to acknowledge it.
& $label 'busy_begin'; & $place 6 23 $at.Control; & $write 6 0 0
& $op @{Op='imm';d=2;i=1}; & $write 6 40 2
& $read 1 6 8; & $op @{Op='addi';d=1;s=1;i=1}; & $op @{Op='syncht'}; & $write 6 8 1
& $jump 'busy_epoch_wait'
& $label 'busy_freeze'; & $place 6 23 $at.Control; & $op @{Op='imm';d=0;i=0}; & $write 6 0 0; & $write 6 40 0
& $read 1 6 8; & $op @{Op='addi';d=1;s=1;i=1}; & $op @{Op='syncht'}; & $write 6 8 1
& $label 'busy_epoch_wait'; & $imm 7 4194304
& $label 'busy_epoch_poll'; & $op @{Op='syncht'}
foreach($t in 0..4){ & $place 4 23 ($at.Threads+128*$t); & $read 2 4 36
    & $op @{Op='eq';d=0;s=2;t=1}; & $op @{Op='jump-p';u=0;Label="busy_epoch_ok_$t"}
    & $jump 'busy_epoch_again'; & $label "busy_epoch_ok_$t" }
& $op @{Op='return'}
& $label 'busy_epoch_again'; & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'busy_epoch_failed'
& $op @{Op='pause';i=16}; & $jump 'busy_epoch_poll'
& $label 'busy_epoch_failed'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 16 1; & $op @{Op='return'}

# One group uses one weight width and one independent HMX accumulator.
# r0 = first-block raw output destination or zero, r1 = size, r2 = mode,
# r3 = streamed block number. Verification compares every byte of every plane.
& $label 'busy_block'; & $enter 64
& $op @{Op='addi';d=16;s=1;i=0}; & $op @{Op='addi';d=17;s=0;i=0}
& $op @{Op='addi';d=20;s=2;i=0}; & $op @{Op='addi';d=19;s=3;i=0}
foreach($size in 0..3){ & $when 16 $size "busy_block_size_$size" }
& $jump 'busy_block_size_4'
foreach($size in 0..4){
    & $label "busy_block_size_$size"
    $kinds=if($size -eq 4){@(0,1,2,3,3)}else{@($size)}
    $offsets=if($size -eq 4){@(0,524288,786432,917504,983040)}else{@(0)}
    for($g=0;$g -lt $kinds.Count;$g++){
        $kind=$kinds[$g]; $bits=@(8,4,2,1)[$kind]; $bytes=128*$bits
        $depth=if($size -eq 4){512}else{[int](1048576/$bytes)}
        & $imm 4 $depth; & $imm 8 $kind; & $imm 13 ($bytes-128)
        & $place 12 18 ($fast.Ring+$offsets[$g]); & $masked 5 19 1 20; & $op @{Op='add';d=12;s=12;t=5}
        & $op @{Op='addi';d=0;s=17;i=0}
        if($g){ & $place 0 0 (8192*$g) }
        # A zero destination must stay zero for timed blocks.
        if($g){ & $when 17 0 "busy_no_raw_${size}_${g}"; & $jump "busy_raw_ready_${size}_${g}"
            & $label "busy_no_raw_${size}_${g}"; & $op @{Op='imm';d=0;i=0}; & $label "busy_raw_ready_${size}_${g}" }
        & $op @{Op='addi';d=1;s=16;i=0}; & $op @{Op='addi';d=2;s=19;i=0}; & $imm 3 $g; & $call 'busy_group'
        & $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_block_return'
    }
    & $jump 'busy_block_return'
}
& $label 'busy_block_return'; & $place 6 23 $at.Control; & $read 1 6 44
& $op @{Op='addi';d=1;s=1;i=1}; & $write 6 44 1; & $leave

& $label 'busy_group'; & $enter 64
& $write 29 48 0; & $write 29 52 1; & $write 29 56 2; & $write 29 60 3; & $write 29 64 4
& $call 'busy_multiply'
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_group_failed'
& $place 6 23 $at.Control; & $read 1 6 32; & $when 1 0 'busy_group_sample'
& $place 6 18 $fast.Tables; & $place 9 18 $fast.Planes; & $op @{Op='imm';d=11;i=0}
foreach($p in 0..3){
    & $op @{Op='addi';d=6;s=18;i=0}; & $place 6 6 ($fast.Tables+256*$p)
    & $op @{Op='addi';d=7;s=18;i=0}; & $place 7 7 ($fast.Planes+2048*$p)
    & $op @{Op='bias-mxmem2';s=6}; & $op @{Op='mxmem-after-retain-ub';s=7;t=11}
}
& $op @{Op='syncht'}
# Expected sum is uniform across the 64 by 32 result in this fixture.
& $read 1 29 52; & $imm 2 (5*64*4); & $op @{Op='mpyi';d=1;s=1;t=2}
& $read 2 29 60; & $op @{Op='asl-i';d=2;s=2;i=8}; & $op @{Op='add';d=1;s=1;t=2}
& $read 2 29 56; & $op @{Op='imm';d=3;i=63}; & $op @{Op='and';d=2;s=2;t=3}
& $op @{Op='asl-i';d=2;s=2;i=2}; & $op @{Op='add';d=1;s=1;t=2}
& $op @{Op='add';d=1;s=1;t=21}; & $place 1 1 49152; & $read 8 1 0
foreach($p in 0..3){
    $shift=@(0,8,16,24)[$p]
    & $op @{Op='addi';d=2;s=8;i=0}
    if($shift){ & $op @{Op='lsr-i';d=2;s=2;i=$shift} }
    & $op @{Op='imm';d=3;i=255}; & $op @{Op='and';d=2;s=2;t=3}
    if($p -eq 3){ & $op @{Op='asl-i';d=2;s=2;i=1}; & $op @{Op='imm';d=3;i=255}; & $op @{Op='and';d=2;s=2;t=3} }
    & $imm 3 0x01010101; & $op @{Op='mpyi';d=2;s=2;t=3}
    if($p -eq 3){ & $imm 3 0xFEFEFEFEL }
    & $place 4 18 ($fast.Planes+2048*$p); & $imm 5 512
    & $op @{Op='loop0-r';s=5;Label="busy_compare_$p"}; & $label "busy_compare_$p"
    & $read 1 4 0; if($p -eq 3){ & $op @{Op='and';d=1;s=1;t=3} }
    & $op @{Op='eq';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label="busy_equal_$p"}
    & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 16 1
    & $label "busy_equal_$p"; & $op @{Op='addi';d=4;s=4;i=4}; & $op @{Op='endloop0'}
}
& $place 6 23 $at.Control; & $read 1 6 36; & $op @{Op='addi';d=1;s=1;i=2048}; & $write 6 36 1
& $read 1 29 48; & $when 1 0 'busy_group_verified'; & $op @{Op='addi';d=0;s=1;i=0}
& $op @{Op='addi';d=1;s=0;i=0}; & $place 1 18 $fast.Planes; & $imm 2 8192; & $call 'busy_copy'
& $label 'busy_group_verified'; & $op @{Op='imm';d=5;i=0}; & $leave
& $label 'busy_group_failed'; & $op @{Op='imm';d=5;i=0}; & $leave
& $label 'busy_group_sample'
& $read 1 29 64; & $place 6 23 $at.Control; & $read 2 6 56; & $op @{Op='add';d=2;s=2;t=1}; & $write 6 56 2
& $place 6 18 ($fast.Tables+1024); & $place 9 18 $fast.Planes; & $op @{Op='imm';d=11;i=0}
& $op @{Op='bias-mxmem2';s=6}; & $op @{Op='mxmem-after-retain-ub';s=9;t=11}
& $op @{Op='syncht'}; & $read 5 9 0; & $leave

# Copy without a libc routine that could acquire HVX while producers own it.
& $label 'busy_copy'
& $op @{Op='lsr-i';d=2;s=2;i=5}; & $op @{Op='loop0-r';s=2;Label='busy_copy_chunk'}
& $label 'busy_copy_chunk'
foreach($pair in 0..3){ & $op @{Op='load-d';d=(2*$pair+4);s=1;Offset=(8*$pair)} }
foreach($pair in 0..3){ & $op @{Op='store-d';s=0;t=(2*$pair+4);Offset=(8*$pair)} }
& $op @{Op='addi';d=0;s=0;i=32}; & $op @{Op='addi';d=1;s=1;i=32}; & $op @{Op='endloop0'}; & $op @{Op='return'}

# The matrix worker holds HMX. In producer modes it consumes 32-tile
# alternating slots, requesting the next slot before computing the current one.
& $label 'busy_multiply'; & $enter 64
& $op @{Op='addi';d=16;s=12;i=0}; & $op @{Op='addi';d=17;s=13;i=128}
& $op @{Op='addi';d=19;s=8;i=0}; & $op @{Op='addi';d=21;s=4;i=0}
& $op @{Op='mxclracc'}; & $when 20 1 'busy_produce'; & $when 20 4 'busy_produce'; & $when 20 5 'busy_produce'
& $op @{Op='imm';d=22;i=0}; & $place 10 18 $fast.Act; & $op @{Op='addi';d=4;s=21;i=0}; & $jump 'busy_hmx_batch'
& $label 'busy_produce'; & $place 6 23 $at.Control; & $read 24 6 12
& $op @{Op='addi';d=24;s=24;i=1}; & $write 6 12 24
& $label 'busy_producer_wait'; & $call 'busy_wait_producers'
& $place 6 23 $at.Control; & $read 1 6 16; & $when 1 1 'busy_multiply_return'
& $imm 1 32; & $op @{Op='gtu';d=0;s=21;t=1}; & $op @{Op='jump-p';u=0;Label='busy_prefetch'}
& $jump 'busy_slot'
& $label 'busy_prefetch'; & $op @{Op='addi';d=1;s=24;i=1}; & $write 6 12 1
& $label 'busy_slot'; & $op @{Op='imm';d=1;i=1}; & $op @{Op='and';d=1;s=24;t=1}
& $op @{Op='asl-i';d=1;s=1;i=17}; & $place 10 18 $fast.Slots; & $op @{Op='add';d=10;s=10;t=1}
& $op @{Op='imm';d=22;i=4096}; & $op @{Op='imm';d=4;i=32}
& $label 'busy_hmx_batch'; & $op @{Op='imm';d=11;i=31}; & $op @{Op='addi';d=13;s=17;i=-128}
& $op @{Op='addi';d=12;s=16;i=0}
foreach($kind in 0..2){ & $when 19 $kind "busy_hmx_kind_$kind" }; & $jump 'busy_hmx_kind_3'
foreach($kind in 0..3){
    & $label "busy_hmx_kind_$kind"; & $op @{Op='loop0-r';s=4;Label="busy_hmx_op_$kind"}
    & $label "busy_hmx_op_$kind"
    # The two placeholders are patched after emission to native weight.c and weight.sbit.
    $instruction=@('mxmpy-w8a8-cm','mxmpy-w4a8-cm','mxmpy-w4a8-cm','mxmpy-w8a8-cm')[$kind]
    & $op @{Op=$instruction;s=10;t=11;u=12;v=13}
    & $op @{Op='add';d=12;s=12;t=17}; & $op @{Op='add';d=10;s=10;t=22}
    & $op @{Op='endloop0'}; & $jump 'busy_hmx_advance'
}
& $label 'busy_hmx_advance'; & $op @{Op='sub';d=21;s=21;t=4}
& $op @{Op='mpyi';d=1;s=4;t=17}; & $op @{Op='add';d=16;s=16;t=1}
& $when 21 0 'busy_multiply_return'
& $op @{Op='addi';d=24;s=24;i=1}; & $jump 'busy_producer_wait'
& $label 'busy_multiply_return'; & $leave

& $label 'busy_wait_producers'; & $imm 7 4194304
& $label 'busy_producer_poll'; & $op @{Op='syncht'}
foreach($t in 0..3){
    & $place 4 23 ($at.Threads+128*$t); & $read 2 4 40
    & $op @{Op='eq';d=0;s=2;t=24}; & $op @{Op='jump-p';u=0;Label="busy_producer_ready_$t"}
    & $jump 'busy_producer_retry'; & $label "busy_producer_ready_$t"
}
& $op @{Op='return'}
& $label 'busy_producer_retry'; & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'busy_producer_failed'
& $op @{Op='pause';i=8}; & $jump 'busy_producer_poll'
& $label 'busy_producer_failed'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 16 1; & $op @{Op='return'}

# Four HVX workers fill disjoint quarters of each 16-bit planar tile. The
# fifth worker copies uncached DDR without acquiring HVX. Epoch changes
# publish counters only after each worker has stopped its previous work.
& $label 'busy_worker'; & $op @{Op='allocframe';Bytes=64}
& $op @{Op='addi';d=16;s=0;i=0}; & $read 18 16 0; & $read 23 16 20; & $read 26 16 16
& $place 17 23 $at.Control; & $op @{Op='imm';d=19;i=0}; & $op @{Op='imm';d=20;i=0}
& $op @{Op='imm';d=21;i=0}; & $op @{Op='imm';d=24;i=0}; & $op @{Op='imm';d=25;i=0}
& $op @{Op='hwticks';d=0}; & $write 16 116 0; & $op @{Op='imm';d=0;i=0}; & $write 16 112 0
& $when 26 4 'busy_worker_loop'
& $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55}
& $label 'busy_worker_loop'; & $op @{Op='syncht'}; & $read 1 17 4; & $when 1 1 'busy_worker_end'
& $read 1 17 8; & $op @{Op='eq';d=0;s=1;t=19}; & $op @{Op='jump-p';u=0;Label='busy_worker_work'}
# Capture the previous copy epoch before acknowledging a freeze.
& $when 26 4 'busy_worker_snapshot'; & $jump 'busy_worker_epoch'
& $label 'busy_worker_snapshot'; & $when 21 0 'busy_worker_epoch'; & $when 21 1 'busy_worker_epoch'
& $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=25}; & $write 16 104 0
& $label 'busy_worker_epoch'; & $read 19 17 8; & $read 2 17 40
& $when 2 0 'busy_worker_frozen'; & $read 21 17 0; & $op @{Op='imm';d=24;i=0}
& $op @{Op='imm';d=22;i=0}; & $read 20 17 12; & $op @{Op='hwticks';d=0}; & $op @{Op='addi';d=25;s=0;i=0}
& $op @{Op='imm';d=0;i=0}; & $write 16 96 0; & $write 16 104 0
& $jump 'busy_worker_ack'; & $label 'busy_worker_frozen'; & $op @{Op='imm';d=21;i=0}
& $label 'busy_worker_ack'; & $op @{Op='syncht'}; & $write 16 36 19; & $jump 'busy_worker_loop'
& $label 'busy_worker_work'; & $when 21 0 'busy_worker_idle'
& $when 26 4 'busy_worker_copy'
& $when 21 1 'busy_worker_producer'; & $when 21 4 'busy_worker_producer'; & $when 21 5 'busy_worker_producer'
& $jump 'busy_worker_idle'
& $label 'busy_worker_idle'
# A stalled publisher must not leave workers spinning indefinitely. Refresh
# the deadline only when a completed block publishes a new heartbeat.
& $place 17 23 $at.Control; & $read 1 17 44; & $read 2 16 112
& $op @{Op='eq';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label='busy_idle_check'}
& $write 16 112 1; & $op @{Op='hwticks';d=0}; & $write 16 116 0; & $jump 'busy_idle_pause'
& $label 'busy_idle_check'; & $op @{Op='hwticks';d=0}; & $read 1 16 116; & $op @{Op='sub';d=0;s=0;t=1}
& $imm 2 2304000000L; & $op @{Op='gtu';d=0;s=0;t=2}; & $op @{Op='jump-p';u=0;Label='busy_idle_failed'}
& $label 'busy_idle_pause'; & $op @{Op='pause';i=32}; & $jump 'busy_worker_loop'
& $label 'busy_idle_failed'; & $place 17 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 17 16 1; & $jump 'busy_worker_end'
& $label 'busy_worker_producer'; & $read 1 17 12
& $op @{Op='eq';d=0;s=1;t=20}; & $op @{Op='jump-p';u=0;Label='busy_worker_idle'}
& $op @{Op='addi';d=20;s=1;i=0}
& $op @{Op='imm';d=1;i=1}; & $op @{Op='and';d=1;s=20;t=1}; & $op @{Op='asl-i';d=1;s=1;i=17}
& $place 0 18 $fast.Slots; & $op @{Op='add';d=0;s=0;t=1}; & $op @{Op='asl-i';d=1;s=26;i=9}
& $op @{Op='add';d=0;s=0;t=1}; & $op @{Op='addi';d=1;s=0;i=2048}
& $place 2 18 $fast.Act; & $op @{Op='vload';d=0;s=2;Offset=0}
& $op @{Op='addi';d=2;s=2;i=2048}; & $op @{Op='vload';d=1;s=2;Offset=0}
& $op @{Op='imm';d=2;i=32}; & $op @{Op='loop0-r';s=2;Label='busy_worker_tile'}
& $label 'busy_worker_tile'
foreach($v in 0..3){ & $op @{Op='vstore';s=0;t=0;Offset=0}; & $op @{Op='vstore';s=1;t=1;Offset=0}
    & $op @{Op='addi';d=0;s=0;i=128}; & $op @{Op='addi';d=1;s=1;i=128} }
& $op @{Op='addi';d=0;s=0;i=3584}; & $op @{Op='addi';d=1;s=1;i=3584}; & $op @{Op='endloop0'}
& $op @{Op='addi';d=24;s=24;i=32}; & $write 16 96 24; & $op @{Op='syncht'}; & $write 16 40 20
& $jump 'busy_worker_loop'

& $label 'busy_worker_copy'; & $when 21 1 'busy_worker_idle'
# One chunk is 4096 bytes read and 4096 written. Pace aggregate DDR traffic.
& $op @{Op='hwticks';d=0}; & $write 29 48 0
& $place 17 23 ($at.Region+64*$block); & $place 18 23 ($at.Region+128*$block)
& $op @{Op='asl-i';d=1;s=22;i=12}; & $op @{Op='add';d=17;s=17;t=1}; & $op @{Op='add';d=18;s=18;t=1}
& $op @{Op='imm';d=27;i=32}; & $op @{Op='loop0-r';s=27;Label='busy_ddr_line'}
& $label 'busy_ddr_line'
foreach($pair in 0..7){ & $op @{Op='load-d';d=(2*$pair);s=17;Offset=(8*$pair)} }
foreach($pair in 0..7){ & $op @{Op='store-d';s=18;t=(2*$pair);Offset=(8*$pair)} }
& $op @{Op='addi';d=17;s=17;i=64}; & $op @{Op='addi';d=18;s=18;i=64}
foreach($pair in 0..7){ & $op @{Op='load-d';d=(2*$pair);s=17;Offset=(8*$pair)} }
foreach($pair in 0..7){ & $op @{Op='store-d';s=18;t=(2*$pair);Offset=(8*$pair)} }
& $op @{Op='addi';d=17;s=17;i=64}; & $op @{Op='addi';d=18;s=18;i=64}; & $op @{Op='endloop0'}
& $op @{Op='syncht'}; & $op @{Op='imm';d=3;i=27}
& $when 21 2 'busy_copy_slow'; & $when 21 4 'busy_copy_slow'; & $jump 'busy_copy_pace'
& $label 'busy_copy_slow'; & $op @{Op='imm';d=3;i=53}
& $label 'busy_copy_pace'; & $imm 4 1048576
& $label 'busy_copy_tick'; & $op @{Op='hwticks';d=0}; & $read 1 29 48; & $op @{Op='sub';d=0;s=0;t=1}
& $op @{Op='gtu';d=0;s=3;t=0}; & $op @{Op='jump-p';u=0;Label='busy_copy_tick_more'}
& $jump 'busy_copy_count'
& $label 'busy_copy_tick_more'; & $op @{Op='addi';d=4;s=4;i=-1}; & $when 4 0 'busy_copy_failed'
& $op @{Op='pause';i=1}; & $jump 'busy_copy_tick'
& $label 'busy_copy_failed'; & $place 17 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 17 16 1; & $jump 'busy_worker_end'
& $label 'busy_copy_count'; & $op @{Op='addi';d=24;s=24;i=4096}; & $write 16 96 24
& $op @{Op='addi';d=22;s=22;i=1}; & $imm 1 16383; & $op @{Op='and';d=22;s=22;t=1}
& $place 17 23 $at.Control; & $read 18 16 0; & $jump 'busy_worker_loop'
& $label 'busy_worker_end'; & $when 26 4 'busy_worker_no_unlock'
& $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55}
& $label 'busy_worker_no_unlock'; & $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $write 16 44 1
& $op @{Op='syncht'}; & $op @{Op='imm';d=0;i=0}; & $op @{Op='got-call';Import='qurt_thread_exit';d=14}

# Resolve calls relative to their own instruction, using the same layout
# engine that writes the library. The wrapper prepends code without changing
# the relative distances within this job.
$steps=[HexagonStep]::FromTables($script:Hexagon,[object[]]$j.ToArray())
$positions=[HexagonLayout]::Create($script:Hexagon,$steps)
foreach($f in $far){
    [long]$delta=($positions.Labels[$f.To]-$positions.Labels[$f.From]) -band 0xFFFFFFFFL
    $f.Low.i=$delta -band 65535; $f.High.i=$delta -shr 16
}

$folder=Join-Path $Out ("feed-busy-"+(Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
$null=New-Item -ItemType Directory -Path $folder
Save-LowBitLibrary $j.ToArray() $layout 'c' $folder | Out-Null
$libraryPath=Join-Path $folder 'libkokoro_generator_tail_skel.so'
[byte[]]$library=[IO.File]::ReadAllBytes($libraryPath)
[int[]]$where=for($i=0;$i -lt $library.Length;$i+=4){if([BitConverter]::ToUInt32($library,$i) -eq 0x920CEDE0L){$i}}
if($where.Count -ne 2){throw "Expected two weight.b instruction sites, found $($where.Count)."}
$library[$where[1]]=0xE4
[IO.File]::WriteAllBytes($libraryPath,$library)
"Final library SHA256 $((Get-FileHash -LiteralPath $libraryPath).Hash)"
[IO.File]::WriteAllBytes((Join-Path $folder 'weights.bin'),$fixture.Weights)
[IO.File]::WriteAllBytes((Join-Path $folder 'activations.bin'),$fixture.Activations)
[IO.File]::WriteAllBytes((Join-Path $folder 'tables.bin'),$fixture.Tables)
$hashes=@{}
foreach($name in 'libkokoro_generator_tail_skel.so','weights.bin','activations.bin','tables.bin'){
    $hashes[$name]=(Get-FileHash -LiteralPath (Join-Path $folder $name)).Hash
}
[pscustomobject]@{PowerML=(git -C $PowerML rev-parse HEAD);PSC=$script:Psc.Commit;PscSha256=$script:Psc.SHA256
    SourceSha256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;Files=$hashes;Rounds=$Rounds
    Timing='HMX interval, excluding the separate full verification pass and ring fill'} |
    Export-Clixml -LiteralPath (Join-Path $folder 'build-receipt.clixml')
"Built $folder"
if($BuildOnly){return}
[byte[]]$got=Invoke-LowBitRun $folder $PowerML $Adb 600
$capture=Join-Path $folder 'capture.bin'; [IO.File]::WriteAllBytes($capture,$got)
$summary=@(& "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $folder -ResultPath $capture -Rounds $Rounds)
$summary|Export-Csv -NoTypeInformation -LiteralPath (Join-Path $folder 'summary.csv')
$summary
