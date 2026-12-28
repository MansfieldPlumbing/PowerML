#requires -Version 7.4
# Streamed HMX with an optional independent scalar DDR copy peer.
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,
      [ValidateSet(1,5)][int]$Rounds=5,[switch]$BuildOnly,[string]$Adb,
      [string]$TwoBitFolder,[string]$SignedBitFolder)
$ErrorActionPreference='Stop'
if(!$BuildOnly){
    if(!$TwoBitFolder -or !$SignedBitFolder){throw 'A live run requires both five-round baselines.'}
    & "$PSScriptRoot/Test-FeedBaseline.ps1" -TwoBitFolder $TwoBitFolder -SignedBitFolder $SignedBitFolder | Out-Null
    if($Rounds -eq 5){
        $smoke=$false
        foreach($candidate in @(Get-ChildItem -LiteralPath $Out -Directory -Filter 'feed-busy-*' -ErrorAction SilentlyContinue)){
            try {
                $r=Import-Clixml (Join-Path $candidate.FullName 'build-receipt.clixml')
                $runner=Get-Content (Join-Path $candidate.FullName 'runner.txt') -Raw
                if($r.Rounds -ne 1 -or $runner -notmatch '(?m)^StartupRestored=True$' -or $runner -notmatch '(?m)^BackupRemoved=True$'){continue}
                & "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $candidate.FullName -ResultPath (Join-Path $candidate.FullName 'capture.bin') -Rounds 1 | Out-Null
                $smoke=$true; break
            } catch { }
        }
        if(!$smoke){throw 'Run and validate one round in this output directory before five rounds.'}
    }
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
$at=@{Requests=512;Status=65536;Control=98304;Thread=131072;Stack=196608;Progress=262144;Region=8388608}
$fast=@{Act=4194304;Tables=4456448;Planes=4521984;Ring=5242880}
$far=[Collections.Generic.List[hashtable]]::new()
$address={param([int]$r,[string]$to)
    $lo=@{Op='lo';x=$r;i=0}; $hi=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}
    $name="feed_address_$($far.Count)"; $j.Add(@{Op='label';Name=$name})
    $j.Add($pc); $j.Add($lo); $j.Add($hi); $j.Add(@{Op='add';d=$r;s=$r;t=15})
    $far.Add(@{From=$name;Low=$lo;High=$hi;To=$to})
}
$call={param([string]$to) & $address 14 $to; & $op @{Op='callr';s=14}}
$masked={param([int]$d,[int]$s,[int]$mask,[int]$shift)
    & $op @{Op='imm';d=$d;i=$mask}; & $op @{Op='and';d=$d;s=$s;t=$d}; & $op @{Op='asl-i';d=$d;s=$d;i=$shift}
}
$count=@{Sent=0}
$send={
    $count.Sent++; $n=$count.Sent
    & $masked 4 1 3 6; & $op @{Op='add';d=4;s=4;t=23}; & $op @{Op='addi';d=4;s=4;i=$at.Requests}
    & $op @{Op='imm';d=5;i=0}; & $write 4 0 5; & $imm 5 (0x30000000L+1048576); & $write 4 4 5
    & $write 4 8 2; & $write 4 12 3; & $op @{Op='dccleana';s=4}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=4}
    & $read 5 29 64; & $when 5 1 "feed_link_$n"; & $op @{Op='dmstart';s=4}
    & $op @{Op='imm';d=5;i=1}; & $write 29 64 5; & $jump "feed_sent_$n"; & $label "feed_link_$n"
    & $read 5 29 60; & $op @{Op='dmlink';s=5;t=4}; & $op @{Op='dmpoll';d=0}
    & $label "feed_sent_$n"; & $write 29 60 4
}
$ask={
    & $masked 2 1 63 0; & $op @{Op='asl-i';d=2;s=2;i=20}; & $op @{Op='add';d=2;s=2;t=23}
    & $place 2 2 $at.Region; & $masked 3 1 1 20; & $op @{Op='add';d=3;s=3;t=18}; & $place 3 3 $fast.Ring
    & $send
}
$lands=@{Count=0}
$land={
    $lands.Count++; $n=$lands.Count
    & $masked 4 1 3 6; & $op @{Op='add';d=4;s=4;t=23}; & $op @{Op='addi';d=4;s=4;i=$at.Requests}
    & $imm 7 4194304; & $label "land_poll_$n"; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=4}
    & $op @{Op='syncht'}; & $read 2 4 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $when 2 1 "land_done_$n"
    & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 "land_failed_$n"; & $op @{Op='pause';i=8}; & $jump "land_poll_$n"
    & $label "land_failed_$n"; & $place 4 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 4 12 1
    & $label "land_done_$n"
}
$progress={param([int]$phase)
    & $place 6 23 $at.Progress; & $op @{Op='asl-i';d=1;s=25;i=3}
    & $op @{Op='addi';d=1;s=1;i=$phase}; & $op @{Op='syncht'}; & $write 6 0 1
}
& $label 'connected_job'; & $enter 128
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
& $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=0}
foreach($off in 0,4,8,12,16,20,24,28){ & $write 6 $off 1 }
& $place 0 18 $fast.Tables; & $op @{Op='addi';d=1;s=22;i=0}; & $imm 2 4096; & $copy
& $place 0 18 $fast.Act; & $op @{Op='addi';d=1;s=20;i=0}; & $imm 2 4096; & $copy
# One scalar copy peer. It never acquires HVX or HMX.
& $place 16 23 $at.Thread; & $op @{Op='imm';d=1;i=0}
foreach($off in 24,28,32,36,44,96,100,104,108){ & $write 16 $off 1 }
& $write 16 20 23
& $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $write 1 16 0
& $imm 0 0xFFFEFF00L; & $write 1 20 0; & $imm 0 16384; & $write 1 24 0
& $place 0 23 $at.Stack; & $write 1 28 0; & $op @{Op='syncht'}
& $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 'feed_copy_worker'
& $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $write 16 32 0
& $op @{Op='addi';d=2;s=0;i=0}; & $when 2 0 'feed_created'
& $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 12 1; & $jump 'feed_stop'
& $label 'feed_created'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 28 1
& $op @{Op='addi';d=16;s=21;i=0}; & $place 17 23 $at.Status
& $op @{Op='imm';d=22;i=-1}; & $op @{Op='imm';d=25;i=0}
& $label 'feed_task'; & $read 1 16 0; & $when 1 0 'feed_stop'
& $read 1 16 36; & $write 17 4 1
& $progress 1
& $read 1 16 4; & $op @{Op='eq';d=0;s=1;t=22}; & $op @{Op='jump-p';u=0;Label='feed_filled'}
& $op @{Op='addi';d=22;s=1;i=0}; & $call 'feed_fill'
& $label 'feed_filled'; & $progress 2
& $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=0}; & $write 6 20 1
& $read 0 16 36; & $call 'feed_epoch'
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $op @{Op='imm';d=1;i=0}; & $ask; & $op @{Op='imm';d=1;i=1}; & $ask
& $op @{Op='imm';d=19;i=0}; & $label 'feed_verify'
& $op @{Op='addi';d=1;s=19;i=0}; & $land
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $op @{Op='imm';d=0;i=0}; & $when 19 0 'feed_verify_raw'; & $jump 'feed_verify_call'
& $label 'feed_verify_raw'; & $place 0 23 1048576; & $imm 2 40960
& $op @{Op='mpyi';d=2;s=25;t=2}; & $op @{Op='add';d=0;s=0;t=2}
& $label 'feed_verify_call'; & $op @{Op='addi';d=1;s=22;i=0}
& $op @{Op='addi';d=2;s=19;i=0}; & $op @{Op='imm';d=3;i=1}; & $call 'feed_block'
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $op @{Op='addi';d=19;s=19;i=1}; & $when 19 64 'feed_verify_done'
& $op @{Op='addi';d=1;s=19;i=1}; & $op @{Op='imm';d=2;i=64}; & $op @{Op='gtu';d=0;s=2;t=1}
& $op @{Op='jump-p';u=0;Label='feed_verify_ask'}; & $jump 'feed_verify'
& $label 'feed_verify_ask'; & $ask; & $jump 'feed_verify'
& $label 'feed_verify_done'; & $op @{Op='dmwait';d=0}; & $op @{Op='imm';d=1;i=0}; & $write 29 64 1
& $op @{Op='imm';d=0;i=0}; & $call 'feed_epoch'
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $place 7 23 $at.Thread; & $op @{Op='imm';d=1;i=0}; & $write 7 96 1; & $write 7 104 1
& $progress 3
& $read 0 16 36; & $call 'feed_epoch'
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}
& $op @{Op='store-d';s=29;t=4;Offset=48}; & $write 29 56 4; & $op @{Op='imm';d=19;i=0}
& $write 29 120 25; & $write 29 124 22
& $op @{Op='hwticks';d=24}; & $op @{Op='upcycle';d=26}
& $op @{Op='store-d';s=29;t=24;Offset=128}; & $op @{Op='store-d';s=29;t=26;Offset=136}
& $read 25 29 120; & $read 22 29 124
& $op @{Op='imm';d=1;i=0}; & $ask; & $op @{Op='imm';d=1;i=1}; & $ask
& $label 'feed_timed'
& $op @{Op='upcycle';d=8}; & $op @{Op='addi';d=1;s=19;i=0}; & $land
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $op @{Op='upcycle';d=2}; & $op @{Op='sub-d';d=8;s=8;t=2}
& $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='sub-d';d=2;s=2;t=8}; & $op @{Op='store-d';s=29;t=2;Offset=48}
& $op @{Op='imm';d=0;i=0}; & $op @{Op='addi';d=1;s=22;i=0}; & $op @{Op='addi';d=2;s=19;i=0}
& $op @{Op='imm';d=3;i=0}; & $call 'feed_block'
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $read 1 29 56; & $op @{Op='asl-i';d=2;s=1;i=1}; & $op @{Op='add';d=1;s=1;t=2}
& $op @{Op='add';d=1;s=1;t=5}; & $write 29 56 1
& $op @{Op='addi';d=19;s=19;i=1}; & $read 20 16 24
& $op @{Op='gtu';d=0;s=20;t=19}; & $op @{Op='jump-p';u=0;Label='feed_more'}; & $jump 'feed_timed_done'
& $label 'feed_more'; & $op @{Op='addi';d=1;s=19;i=1}; & $op @{Op='gtu';d=0;s=20;t=1}
& $op @{Op='jump-p';u=0;Label='feed_ask_more'}; & $jump 'feed_timed'
& $label 'feed_ask_more'; & $ask; & $jump 'feed_timed'
& $label 'feed_timed_done'; & $op @{Op='upcycle';d=2}; & $op @{Op='hwticks';d=0}
& $op @{Op='load-d';d=24;s=29;Offset=128}; & $op @{Op='load-d';d=26;s=29;Offset=136}
& $op @{Op='sub-d';d=2;s=2;t=26}; & $op @{Op='sub-d';d=0;s=0;t=24}
& $op @{Op='store-d';s=17;t=0;Offset=32}; & $op @{Op='store-d';s=17;t=2;Offset=40}
& $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='store-d';s=17;t=2;Offset=48}
& $read 1 29 56; & $write 17 56 1; & $write 17 60 19
& $read 1 16 12; & $read 2 16 24; & $op @{Op='mpyi';d=1;s=1;t=2}; & $write 17 64 1
& $op @{Op='dmwait';d=0}; & $op @{Op='imm';d=1;i=0}; & $write 29 64 1
& $op @{Op='imm';d=0;i=0}; & $call 'feed_epoch'
& $place 6 23 $at.Control; & $read 1 6 12; & $when 1 1 'feed_stop'
& $place 7 23 $at.Thread; & $read 1 7 96
& $write 17 8 1; & $write 17 16 1
# Each copy is 4096 bytes read and 4096 bytes written.
& $op @{Op='imm';d=2;i=0}; & $write 17 12 2; & $write 17 20 2
& $read 1 7 104; & $write 17 24 1; & $write 17 28 2
& $read 1 6 20; & $write 17 80 1; & $op @{Op='imm';d=1;i=0}; & $write 17 84 1
& $op @{Op='imm';d=1;i=1}; & $write 17 0 1; & $progress 4
& $op @{Op='addi';d=16;s=16;i=64}; & $op @{Op='addi';d=17;s=17;i=128}
& $op @{Op='addi';d=25;s=25;i=1}; & $jump 'feed_task'

& $label 'feed_stop'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 4 1
& $op @{Op='syncht'}; & $op @{Op='dmwait';d=0}; & $read 1 6 28; & $when 1 0 'feed_join_done'
& $place 16 23 $at.Thread; & $imm 7 4194304
& $label 'feed_done_poll'; & $read 1 16 44; & $when 1 1 'feed_join'
& $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'feed_join_timeout'; & $op @{Op='pause';i=16}; & $jump 'feed_done_poll'
& $label 'feed_join_timeout'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 12 1
& $label 'feed_join'; & $read 0 16 28; & $op @{Op='addi';d=1;s=16;i=24}
& $op @{Op='got-call';Import='qurt_thread_join';d=14}; & $op @{Op='addi';d=2;s=0;i=0}; & $when 2 0 'feed_join_done'
& $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 12 1; & $write 6 4 1; & $op @{Op='syncht'}
& $op @{Op='addi';d=0;s=1;i=0}; & $op @{Op='got-call';Import='qurt_thread_exit';d=14}
& $label 'feed_join_done'; & $place 6 23 $at.Control; & $read 1 6 12; & $when 1 0 'feed_success'
& $op @{Op='imm';d=0;i=2}; & $jump 'feed_finish'
& $label 'feed_success'; & $op @{Op='imm';d=0;i=1}
& $label 'feed_finish'; & $write 23 44 0; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $leave

# Populate the 64 MiB ring outside the timed interval.
& $label 'feed_fill'; & $enter 0; & $op @{Op='imm';d=19;i=0}
& $label 'feed_fill_block'; & $place 6 23 $at.Region
& $op @{Op='asl-i';d=5;s=19;i=20}; & $op @{Op='add';d=6;s=6;t=5}
& $place 7 21 32768; & $op @{Op='asl-i';d=5;s=22;i=10}; & $op @{Op='add';d=7;s=7;t=5}
& $op @{Op='asl-i';d=5;s=19;i=4}; & $op @{Op='add';d=7;s=7;t=5}
foreach($q in 0..3){ & $read (8+$q) 7 (4*$q) }
& $imm 12 1024
& $label 'feed_fill_k'
foreach($q in 0..3){
    & $op @{Op='imm';d=13;i=64}; & $op @{Op='loop0-r';s=13;Label="feed_fill_word_$q"}
    & $label "feed_fill_word_$q"; & $write 6 0 (8+$q); & $op @{Op='addi';d=6;s=6;i=4}; & $op @{Op='endloop0'}
}
& $op @{Op='addi';d=12;s=12;i=-1}; & $when 12 0 'feed_fill_next'; & $jump 'feed_fill_k'
& $label 'feed_fill_next'; & $op @{Op='addi';d=19;s=19;i=1}; & $when 19 64 'feed_fill_done'; & $jump 'feed_fill_block'
& $label 'feed_fill_done'; & $op @{Op='syncht'}; & $leave

# Publish an epoch and wait for the copy peer to acknowledge it.
& $label 'feed_epoch'; & $place 6 23 $at.Control; & $write 6 0 0
& $read 1 6 8; & $op @{Op='addi';d=1;s=1;i=1}; & $op @{Op='syncht'}; & $write 6 8 1
& $imm 7 4194304; & $place 4 23 $at.Thread
& $label 'feed_epoch_poll'; & $op @{Op='syncht'}; & $read 2 4 36
& $op @{Op='eq';d=0;s=2;t=1}; & $op @{Op='jump-p';u=0;Label='feed_epoch_done'}
& $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'feed_epoch_failed'; & $op @{Op='pause';i=16}; & $jump 'feed_epoch_poll'
& $label 'feed_epoch_failed'; & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 12 1
& $label 'feed_epoch_done'; & $op @{Op='return'}

# One HMX accumulator and one signed result for each streamed block.
& $label 'feed_block'; & $enter 64
& $write 29 48 0; & $write 29 52 1; & $write 29 56 2; & $write 29 60 3
& $op @{Op='addi';d=16;s=1;i=0}; & $op @{Op='addi';d=19;s=2;i=0}
& $op @{Op='addi';d=17;s=2;i=0}; & $op @{Op='mxclracc'}
& $place 12 18 $fast.Ring; & $masked 5 19 1 20; & $op @{Op='add';d=12;s=12;t=5}
& $place 10 18 $fast.Act; & $op @{Op='imm';d=11;i=31}
& $when 16 0 'feed_c'; & $jump 'feed_sbit'
& $label 'feed_c'; & $imm 4 4096; & $imm 13 128; & $imm 17 256; & $jump 'feed_hmx_c'
# First n instruction is an unreachable patch site for Save-LowBitLibrary.
& $label 'feed_unused_n'; & $op @{Op='mxmpy-w4a8-cm';s=10;t=11;u=12;v=13}
& $label 'feed_hmx_c'; & $op @{Op='loop0-r';s=4;Label='feed_c_op'}
& $label 'feed_c_op'; & $op @{Op='mxmpy-w4a8-cm';s=10;t=11;u=12;v=13}
& $op @{Op='add';d=12;s=12;t=17}; & $op @{Op='endloop0'}; & $jump 'feed_sum'
& $label 'feed_sbit'; & $imm 4 8192; & $imm 13 0; & $imm 17 128
& $op @{Op='loop0-r';s=4;Label='feed_sbit_op'}; & $label 'feed_sbit_op'
& $op @{Op='mxmpy-w8a8-cm';s=10;t=11;u=12;v=13}
& $op @{Op='add';d=12;s=12;t=17}; & $op @{Op='endloop0'}
& $label 'feed_sum'; & $read 1 29 60; & $when 1 0 'feed_sample'
& $place 9 18 $fast.Planes; & $op @{Op='imm';d=11;i=0}
foreach($p in 0..3){
    & $place 6 18 ($fast.Tables+256*$p); & $place 7 18 ($fast.Planes+2048*$p)
    & $op @{Op='bias-mxmem2';s=6}; & $op @{Op='mxmem-after-retain-ub';s=7;t=11}
}
& $op @{Op='syncht'}
& $op @{Op='asl-i';d=1;s=16;i=6}; & $op @{Op='imm';d=2;i=63}; & $op @{Op='and';d=2;s=19;t=2}
& $op @{Op='add';d=1;s=1;t=2}; & $op @{Op='asl-i';d=1;s=1;i=2}; & $op @{Op='add';d=1;s=1;t=21}
& $place 1 1 49152; & $read 8 1 0
foreach($p in 0..3){
    $shift=8*$p; & $op @{Op='addi';d=2;s=8;i=0}
    if($shift){ & $op @{Op='lsr-i';d=2;s=2;i=$shift} }
    & $op @{Op='imm';d=3;i=255}; & $op @{Op='and';d=2;s=2;t=3}
    if($p -eq 3){ & $op @{Op='asl-i';d=2;s=2;i=1}; & $op @{Op='and';d=2;s=2;t=3} }
    & $imm 3 0x01010101; & $op @{Op='mpyi';d=2;s=2;t=3}
    if($p -eq 3){ & $imm 3 0xFEFEFEFEL }
    & $place 4 18 ($fast.Planes+2048*$p); & $imm 5 512
    & $op @{Op='loop0-r';s=5;Label="feed_compare_$p"}; & $label "feed_compare_$p"
    & $read 1 4 0; if($p -eq 3){ & $op @{Op='and';d=1;s=1;t=3} }
    & $op @{Op='eq';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label="feed_equal_$p"}
    & $place 6 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 6 12 1
    & $label "feed_equal_$p"; & $op @{Op='addi';d=4;s=4;i=4}; & $op @{Op='endloop0'}
}
& $place 6 23 $at.Control; & $read 1 6 20; & $op @{Op='addi';d=1;s=1;i=2048}; & $write 6 20 1
& $read 1 29 48; & $when 1 0 'feed_block_return'
& $op @{Op='addi';d=0;s=1;i=0}; & $place 1 18 $fast.Planes; & $imm 2 8192; & $call 'feed_copy'
& $jump 'feed_block_return'
& $label 'feed_sample'; & $place 6 18 ($fast.Tables+1024); & $place 9 18 $fast.Planes; & $op @{Op='imm';d=11;i=0}
& $op @{Op='bias-mxmem2';s=6}; & $op @{Op='mxmem-after-retain-ub';s=9;t=11}
& $op @{Op='syncht'}; & $read 5 9 0
& $label 'feed_block_return'; & $leave

& $label 'feed_copy'
& $op @{Op='lsr-i';d=2;s=2;i=5}; & $op @{Op='loop0-r';s=2;Label='feed_copy_chunk'}
& $label 'feed_copy_chunk'
foreach($pair in 0..3){ & $op @{Op='load-d';d=(2*$pair+4);s=1;Offset=(8*$pair)} }
foreach($pair in 0..3){ & $op @{Op='store-d';s=0;t=(2*$pair+4);Offset=(8*$pair)} }
& $op @{Op='addi';d=0;s=0;i=32}; & $op @{Op='addi';d=1;s=1;i=32}; & $op @{Op='endloop0'}; & $op @{Op='return'}

# The peer uses scalar loads/stores on two uncached DDR regions. One chunk
# transfers 4096 bytes in each direction, paced against the hardware clock.
& $label 'feed_copy_worker'; & $op @{Op='allocframe';Bytes=64}
& $op @{Op='addi';d=16;s=0;i=0}; & $read 23 16 20; & $place 17 23 $at.Control
& $op @{Op='imm';d=19;i=0}; & $op @{Op='imm';d=21;i=0}; & $op @{Op='imm';d=24;i=0}
& $op @{Op='hwticks';d=0}; & $op @{Op='addi';d=25;s=0;i=0}
& $label 'feed_worker_loop'; & $op @{Op='syncht'}; & $read 1 17 4; & $when 1 1 'feed_worker_end'
& $read 1 17 8; & $op @{Op='eq';d=0;s=1;t=19}; & $op @{Op='jump-p';u=0;Label='feed_worker_work'}
# Snapshot the previous epoch before acknowledging the next one.
& $when 21 0 'feed_worker_epoch'; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=25}
& $write 16 104 0
& $label 'feed_worker_epoch'; & $read 19 17 8; & $read 21 17 0
& $op @{Op='hwticks';d=0}; & $op @{Op='addi';d=25;s=0;i=0}
& $when 21 0 'feed_worker_ack'; & $op @{Op='imm';d=24;i=0}
& $op @{Op='imm';d=0;i=0}; & $write 16 96 0; & $write 16 104 0
& $label 'feed_worker_ack'
& $op @{Op='syncht'}; & $write 16 36 19; & $jump 'feed_worker_loop'
& $label 'feed_worker_work'; & $when 21 0 'feed_worker_idle'
& $op @{Op='hwticks';d=0}; & $write 29 48 0
& $place 17 23 ($at.Region+64*1048576); & $place 18 23 ($at.Region+128*1048576)
& $op @{Op='imm';d=27;i=32}; & $op @{Op='loop0-r';s=27;Label='feed_ddr_line'}
& $label 'feed_ddr_line'
foreach($pair in 0..7){ & $op @{Op='load-d';d=(2*$pair);s=17;Offset=(8*$pair)} }
foreach($pair in 0..7){ & $op @{Op='store-d';s=18;t=(2*$pair);Offset=(8*$pair)} }
& $op @{Op='addi';d=17;s=17;i=64}; & $op @{Op='addi';d=18;s=18;i=64}
foreach($pair in 0..7){ & $op @{Op='load-d';d=(2*$pair);s=17;Offset=(8*$pair)} }
foreach($pair in 0..7){ & $op @{Op='store-d';s=18;t=(2*$pair);Offset=(8*$pair)} }
& $op @{Op='addi';d=17;s=17;i=64}; & $op @{Op='addi';d=18;s=18;i=64}; & $op @{Op='endloop0'}
& $op @{Op='syncht'}; & $op @{Op='imm';d=3;i=27}; & $when 21 2 'feed_copy_pace'; & $op @{Op='imm';d=3;i=53}
& $label 'feed_copy_pace'; & $imm 4 1048576
& $label 'feed_copy_tick'; & $op @{Op='hwticks';d=0}; & $read 1 29 48; & $op @{Op='sub';d=0;s=0;t=1}
& $op @{Op='gtu';d=0;s=3;t=0}; & $op @{Op='jump-p';u=0;Label='feed_copy_wait'}
& $jump 'feed_copy_count'
& $label 'feed_copy_wait'; & $op @{Op='addi';d=4;s=4;i=-1}; & $when 4 0 'feed_copy_failed'
& $op @{Op='pause';i=1}; & $jump 'feed_copy_tick'
& $label 'feed_copy_failed'; & $place 17 23 $at.Control; & $op @{Op='imm';d=1;i=1}; & $write 17 12 1; & $jump 'feed_worker_end'
& $label 'feed_copy_count'; & $op @{Op='addi';d=24;s=24;i=4096}; & $write 16 96 24
& $place 17 23 $at.Control; & $jump 'feed_worker_loop'
& $label 'feed_worker_idle'; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=25}
& $imm 2 2304000000L; & $op @{Op='gtu';d=0;s=0;t=2}; & $op @{Op='jump-p';u=0;Label='feed_copy_failed'}
& $op @{Op='pause';i=32}; & $jump 'feed_worker_loop'
& $label 'feed_worker_end'; & $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $write 16 44 1
& $op @{Op='syncht'}; & $op @{Op='imm';d=0;i=0}; & $op @{Op='got-call';Import='qurt_thread_exit';d=14}

$steps=[HexagonStep]::FromTables($script:Hexagon,[object[]]$j.ToArray())
$positions=[HexagonLayout]::Create($script:Hexagon,$steps)
foreach($f in $far){[long]$delta=($positions.Labels[$f.To]-$positions.Labels[$f.From]) -band 0xFFFFFFFFL
    $f.Low.i=$delta -band 65535; $f.High.i=$delta -shr 16}
$folder=Join-Path $Out ("feed-busy-"+(Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
$null=New-Item -ItemType Directory -Path $folder
Save-LowBitLibrary $j.ToArray() $layout 'c' $folder | Out-Null
$libraryPath=Join-Path $folder 'libkokoro_generator_tail_skel.so'
[byte[]]$library=[IO.File]::ReadAllBytes($libraryPath)
[int[]]$where=for($i=0;$i -lt $library.Length;$i+=4){if([BitConverter]::ToUInt32($library,$i) -eq 0x920CEDE0L){$i}}
if($where.Count -ne 1){throw "Expected one signed-bit patch site, found $($where.Count)."}
$library[$where[0]]=0xE4; [IO.File]::WriteAllBytes($libraryPath,$library)
[IO.File]::WriteAllBytes((Join-Path $folder 'weights.bin'),$fixture.Weights)
[IO.File]::WriteAllBytes((Join-Path $folder 'activations.bin'),$fixture.Activations)
[IO.File]::WriteAllBytes((Join-Path $folder 'tables.bin'),$fixture.Tables)
$hashes=@{}
foreach($name in 'libkokoro_generator_tail_skel.so','weights.bin','activations.bin','tables.bin'){
    $hashes[$name]=(Get-FileHash -LiteralPath (Join-Path $folder $name)).Hash
}
"Final library SHA256 $($hashes['libkokoro_generator_tail_skel.so'])"
[pscustomobject]@{PowerML=(git -C $PowerML rev-parse HEAD);PSC=$script:Psc.Commit;PscSha256=$script:Psc.SHA256
    SourceSha256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;Files=$hashes;Rounds=$Rounds
    Timing='HMX interval, excluding 64-block exact verification and ring fill'} |
    Export-Clixml -LiteralPath (Join-Path $folder 'build-receipt.clixml')
"Built $folder"
if($BuildOnly){return}
$seconds=$Rounds -eq 1 ? 60 : 600
[byte[]]$got=Invoke-LowBitRun $folder $PowerML $Adb $seconds $true
$capture=Join-Path $folder 'capture.bin'; [IO.File]::WriteAllBytes($capture,$got)
$summary=@(& "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $folder -ResultPath $capture -Rounds $Rounds)
$summary|Export-Csv -NoTypeInformation -LiteralPath (Join-Path $folder 'summary.csv')
$summary
