#requires -Version 7.4
<#
.SYNOPSIS
Emits the Hexagon V73 library of the ring stream measurement: one long call that takes slots of a small ring one after another, moves each to fast memory by DMA and digests it.

.DESCRIPTION
Experiment only; not part of PowerML.ps1. PSC emits everything. Reused from branch bonsai-phone-test (the folder given as -Base):
the phone wrapper (Get-LowBitFront), the DMA send, wait and idle routines (New-BonsaiLibrary.ps1: job_send, job_landed, job_idle) and the zero kernel (BonsaiKernels.Zeros).
Reused from src/jobs/Kokoro.Generator60x16Run.ps1 (-InputRingMailbox): the wait for produced > k with dcinva and syncht, bounded by hwticks, and the consumed count written and cleaned on the DSP's own line.

The input buffer, in words of 4 bytes: 0 slots to stream, 1 the wait limit in ticks of 19.2 MHz, 2..5 the DSP addresses of the four ring slots, 6 of the mailbox, 7 chunks of 1 MB in a slot.
The mailbox, in bytes: 0 produced, 4 abort (the host's line); 128 consumed, 132 state (1 done, 2 no slot came, 3 a copy never came, 4 the host gave up), 136 ticks and 140 cycles of the whole call (the DSP's line);
4096 + 256 k the digest of slot k; 32768 + 64 k its record: ticks waited for the slot, ticks waited for DMA, ticks digesting, tick when it was ready, tick when it was done.
With -Probe the call streams nothing. The input buffer: 0 a count, 2 the size in bytes, 6 the mailbox, from 8 on that many file numbers. For each, HAP_mmap(0, size, read, 0, fd, 0); if that gives an
address, the first word of the buffer is read and HAP_munmap is called. The record of number k, at 32768 + 64 k: the address (all ones if refused), the word read, the ticks of HAP_mmap, what HAP_munmap answered.
With -Dma the call only reads: DMA from mapped buffers into fast memory, by 1 to 4 threads with a DMA queue each. The input buffer: word 0 the number of engines, 6 the
mailbox, from word 9 the DSP address of each buffer of 256 MiB, from word 40 the first and end chunk (2 MiB) of each engine. Each engine moves its chunks in order, one
2 MiB transfer (PowerML.DmaCopy.ps1, two chained descriptors) after another, into its own 2 MiB of fast memory, and adds up three words of each chunk as proof of what
arrived. The record of engine k, at 32768 + 64 k: its first tick, its last tick, the sum, what qurt_thread_create answered.
The digest of a slot: for each of 32 word lanes, over its vectors in order, a += word, b += a, both modulo 2^32; a then b, 256 bytes.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [switch]$Probe, [switch]$Dma,
    # A job for passing fast memory between processes (a host script since removed, see README.md): word 0 of the buffer a call is given says what it does: 1 DMA from the buffer
    # (byte 4,096) into fast memory, 2 DMA from fast memory to the buffer (byte 16 MiB), 4 both, one after the other in the same call, else nothing; -PassBytes of it. Written at byte 64 of the buffer: 64 where fast
    # memory stands, 72 the tick at the job's start, 80 the ticks of the DMA, 88 the tick at its end
    [switch]$VtcmPass, [long]$PassBytes = 8388608, [long]$VtcmBytes = 8388608,
    # -Dma only: a name of its own for the library; the top half of the descriptors' second word (0x3000 both L2 bypass bits, 0x1000 destination only, 0x2000 source only); the wrapper's power votes
    [string]$Tag, [int]$DmaHi = 0x3000, [string]$Votes)
$ErrorActionPreference = 'Stop'
$Base = (Resolve-Path -LiteralPath $Base).Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
$PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
. "$Base/yue2/phone-test/LowBit.Common.ps1"; . (Join-Path (Split-Path $env:POWERML_PSC) 'transfer/hexagon-kernels/Kernels.ps1'); . "$Base/bonsai/phone-test/BonsaiKernels.ps1"; . "$PSScriptRoot/RingStream.Kernels.ps1"; . "$PSScriptRoot/../../src/hexagon/PowerML.DmaCopy.ps1"


$at = @{ Now = 256; Requests = 2048 }
$chunk = 1048576; $state = 2 * $chunk
$layout = [ordered]@{ Tiles = 1; InputBytes = 26624; WeightBytes = 4096; ParameterBytes = 4096; OutputBytes = 65536L; VtcmBytes = $VtcmBytes; PcmOffset = 0; Samples = 32768; ResidentPayloads = $true }

$far = [Collections.Generic.List[hashtable]]::new(); $address = { param([int]$r, [string]$to) $l = @{Op='lo';x=$r;i=0}; $h = @{Op='hi';x=$r;i=0}; $pc = @{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
$call = { param([string]$to) & $address 14 $to; & $op @{Op='callr';s=14} }
$move = { param([int]$d, [int]$s) & $op @{Op='addi';d=$d;s=$s;i=0} }; $plus = { param([int]$d, [int]$s, [int]$t) & $op @{Op='add';d=$d;s=$s;t=$t} }
$over = { param([int]$s, [int]$t, [string]$to) & $op @{Op='gtu';d=0;s=$s;t=$t}; & $op @{Op='jump-p';u=0;Label=$to} }   # goes on at the label if r{s} is above r{t}
$same = { param([int]$s, [int]$t, [string]$to) & $op @{Op='eq';d=0;s=$s;t=$t}; & $op @{Op='jump-p';u=0;Label=$to} }
$ticks = { param([int]$d) & $op @{Op='hwticks';d=$d} }
$less = { param([int]$d, [int]$s, [int]$t) & $op @{Op='sub';d=$d;s=$s;t=$t} }
$flush = { param([int]$r) & $op @{Op='dccleana';s=$r} }
$nowRead = { param([int]$d, [int]$o) & $read $d 23 ($at.Now + $o) }; $nowWrite = { param([int]$o, [int]$t) & $write 23 ($at.Now + $o) $t }
$waited = { param([int]$from, [int]$o) & $op @{Op='upcycle';d=2}; & $op @{Op='sub-d';d=$from;s=2;t=$from}; & $op @{Op='load-d';d=2;s=23;Offset=($at.Now+$o)}; & $op @{Op='add-d';d=2;s=2;t=$from}; & $op @{Op='store-d';s=23;t=2;Offset=($at.Now+$o)} }

# ---- The call. r16 slot k, r17 mailbox, r18 fast memory, r19 the first request of this slot, r20 input, r21 chunk of the slot, r22 the slot, r23 output, r24 slots to stream,
#      r25 ticks waited for DMA, r26 the slot's record, r27 ticks digesting
& $label 'connected_job'; & $enter 0; & $ticks 0; & $op @{Op='store-d';s=23;t=0;Offset=0}
& $read 17 20 24; & $read 24 20 0; & $op @{Op='imm';d=16;i=0}; & $op @{Op='imm';d=19;i=0}
# the chip's own line of the mailbox: forget what the last call left in the cache, then start the count at 0
& $place 1 17 128; & $op @{Op='dcinva';s=1}; & $op @{Op='syncht'}; & $write 17 128 16; & $write 17 132 16; & $flush 1; & $op @{Op='syncht'}
& $op @{Op='imm';d=0;i=0}; foreach ($o in 0, 4, 8, 12, 56) { & $nowWrite $o 0 }
& $ticks 0; & $write 17 136 0; & $op @{Op='upcycle';d=0}; & $write 17 140 0
if ($Dma) {
# r16 an engine's block in the output buffer: 0 first chunk, 4 end chunk, 8 fast memory, 12 the input buffer, 16 its record, 20 its thread, 24 what join gave, 28 its descriptors
foreach ($k in 0..3) {
    & $read 2 20 0; & $op @{Op='imm';d=3;i=$k}; & $over 2 3 "spawn_$k"; & $jump "spawned_$k"; & $label "spawn_$k"
    & $place 16 23 (1024 + 128 * $k)
    & $read 1 20 (160 + 8 * $k); & $write 16 0 1; & $read 1 20 (164 + 8 * $k); & $write 16 4 1
    & $place 1 18 ([long]$k * 2097152); & $write 16 8 1; & $write 16 12 20; & $place 1 17 (32768 + 64 * $k); & $write 16 16 1; & $place 1 23 (2048 + 64 * $k); & $write 16 28 1
    & $place 1 23 (3072 + 64 * $k); & $op @{Op='imm';d=0;i=0}; foreach ($w in 0..15) { & $write 1 (4 * $w) 0 }
    & $imm 0 0x007F0000L; & $write 1 16 0; & $imm 0 0xFFFEFF00L; & $write 1 20 0; & $imm 0 8192; & $write 1 24 0; & $place 0 23 (8192 + 8192 * $k); & $write 1 28 0; & $op @{Op='syncht'}
    & $op @{Op='addi';d=0;s=16;i=20}; & $address 2 'reader'; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}
    & $read 1 16 16; & $write 1 12 0
    & $label "spawned_$k"
}
foreach ($k in 0..3) {
    & $read 2 20 0; & $op @{Op='imm';d=3;i=$k}; & $over 2 3 "join_$k"; & $jump "joined_$k"; & $label "join_$k"
    & $place 16 23 (1024 + 128 * $k); & $read 0 16 20; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14}
    & $label "joined_$k"
}
& $jump 'all_done'
} elseif ($VtcmPass) {
& $read 16 20 8; & $op @{Op='dcinva';s=16}; & $op @{Op='syncht'}; & $read 19 16 0; & $write 16 64 18; & $op @{Op='hwticks';d=24}; & $op @{Op='store-d';s=16;t=24;Offset=72}
& $op @{Op='imm';d=0;i=0}; & $write 16 80 0; & $write 16 84 0
& $when 19 1 'pass_in'; & $when 19 4 'pass_in'; & $when 19 2 'pass_out'; & $jump 'pass_done'
& $label 'pass_in'; & $place 1 16 4096; & $move 2 18; & $jump 'pass_move'
& $label 'pass_out'; & $move 1 18; & $place 2 16 16777216
& $label 'pass_move'; & $imm 3 $PassBytes; & $place 0 23 2048; & $ticks 10; & $call 'dma_copy'; & $ticks 12; & $less 12 12 10; & $write 16 80 12
& $when 19 4 'pass_both'; & $jump 'pass_done'; & $label 'pass_both'; & $op @{Op='imm';d=19;i=2}; & $jump 'pass_out'
& $label 'pass_done'; & $ticks 24; & $op @{Op='store-d';s=16;t=24;Offset=88}; & $place 1 16 64; & $flush 1; & $op @{Op='syncht'}
& $jump 'all_done'
} elseif ($Probe) {
& $label 'slot'; & $same 16 24 'all_done'
& $op @{Op='asl-i';d=26;s=16;i=6}; & $plus 26 26 17; & $place 26 26 32768
& $op @{Op='asl-i';d=1;s=16;i=2}; & $plus 1 1 20; & $read 4 1 32; & $nowWrite 20 4; & $ticks 10; & $nowWrite 16 10; & $nowRead 4 20
& $op @{Op='imm';d=0;i=0}; & $read 1 20 8; & $op @{Op='imm';d=2;i=1}; & $op @{Op='imm';d=3;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='got-call';Import='HAP_mmap';d=14}
& $move 22 0; & $ticks 10; & $nowRead 1 16; & $less 1 10 1; & $write 26 8 1; & $write 26 0 22
& $op @{Op='imm';d=1;i=-1}; & $same 22 1 'next'
& $op @{Op='dcinva';s=22}; & $op @{Op='syncht'}; & $read 1 22 0; & $write 26 4 1
& $move 0 22; & $read 1 20 8; & $op @{Op='got-call';Import='HAP_munmap';d=14}; & $write 26 12 0
& $label 'next'; & $flush 26; & $op @{Op='syncht'}; & $op @{Op='addi';d=16;s=16;i=1}; & $write 17 128 16; & $place 1 17 128; & $flush 1; & $op @{Op='syncht'}
& $jump 'slot'
} else {
& $label 'slot'; & $same 16 24 'all_done'
& $ticks 10; & $move 25 10
& $label 'wait'; & $op @{Op='dcinva';s=17}; & $op @{Op='syncht'}; & $read 1 17 0; & $over 1 16 'ready'
& $read 2 17 4; & $when 2 0 'no_abort'; & $op @{Op='imm';d=1;i=4}; & $jump 'give_up'
& $label 'no_abort'; & $ticks 12; & $less 3 12 25; & $read 4 20 4; & $over 3 4 'no_slot'; & $op @{Op='pause';i=8}; & $jump 'wait'
& $label 'no_slot'; & $op @{Op='imm';d=1;i=2}; & $jump 'give_up'
& $label 'ready'; & $ticks 12; & $less 25 12 25
& $op @{Op='asl-i';d=26;s=16;i=6}; & $plus 26 26 17; & $place 26 26 32768; & $write 26 0 25; & $write 26 12 12
& $op @{Op='imm';d=25;i=0}; & $op @{Op='imm';d=27;i=0}
& $op @{Op='imm';d=1;i=3}; & $op @{Op='and';d=1;s=16;t=1}; & $op @{Op='asl-i';d=1;s=1;i=2}; & $plus 1 1 20; & $read 22 1 8
& $place 0 18 $state; & $op @{Op='imm';d=1;i=2}; & $call 'body_zeros'
# two copies on the way from the start
foreach ($n in 0, 1) { & $op @{Op='addi';d=1;s=19;i=$n}; & $place 2 22 ([long]$n * $chunk); & $place 3 18 ([long]$n * $chunk); & $imm 6 $chunk; & $call 'job_send' }
& $op @{Op='imm';d=21;i=0}
& $label 'chunk'; & $ticks 10; & $plus 1 19 21; & $call 'job_landed'; & $nowRead 1 56; & $when 1 0 'here'; & $op @{Op='imm';d=1;i=3}; & $jump 'give_up'
& $label 'here'; & $ticks 12; & $less 12 12 10; & $plus 25 25 12
& $ticks 10
& $op @{Op='imm';d=1;i=1}; & $op @{Op='and';d=1;s=21;t=1}; & $op @{Op='asl-i';d=1;s=1;i=20}; & $plus 0 1 18; & $imm 1 ($chunk / 128); & $place 2 18 $state; & $call 'body_digest'
& $op @{Op='syncht'}; & $ticks 12; & $less 12 12 10; & $plus 27 27 12
# the chunk after the next one goes into the half just digested
& $op @{Op='addi';d=1;s=21;i=2}; & $read 2 20 28; & $over 2 1 'ask'; & $jump 'asked'
& $label 'ask'; & $op @{Op='imm';d=3;i=1}; & $op @{Op='and';d=3;s=21;t=3}; & $op @{Op='asl-i';d=3;s=3;i=20}; & $plus 3 3 18; & $op @{Op='asl-i';d=2;s=1;i=20}; & $plus 2 2 22; & $plus 1 1 19; & $imm 6 $chunk; & $call 'job_send'
& $label 'asked'; & $op @{Op='addi';d=21;s=21;i=1}; & $read 2 20 28; & $over 2 21 'chunk'
# the digest out, then the record, then the count
& $read 2 20 28; & $plus 19 19 2
& $op @{Op='asl-i';d=5;s=16;i=8}; & $plus 5 5 17; & $place 5 5 4096; & $move 6 5; & $place 7 18 $state; & $op @{Op='imm';d=8;i=64}
& $label 'out_word'; & $read 0 7 0; & $write 6 0 0; & $op @{Op='addi';d=7;s=7;i=4}; & $op @{Op='addi';d=6;s=6;i=4}; & $op @{Op='addi';d=8;s=8;i=-1}; & $op @{Op='imm';d=0;i=0}; & $over 8 0 'out_word'
& $flush 5; foreach ($n in 1, 2, 3) { & $op @{Op='addi';d=5;s=5;i=64}; & $flush 5 }
& $write 26 4 25; & $write 26 8 27; & $ticks 0; & $write 26 16 0; & $flush 26; & $op @{Op='syncht'}
& $op @{Op='addi';d=16;s=16;i=1}; & $write 17 128 16; & $place 1 17 128; & $flush 1; & $op @{Op='syncht'}
& $jump 'slot'
}
# r1 = why it ends
& $label 'give_up'; & $write 17 132 1; & $jump 'end'
& $label 'all_done'; & $op @{Op='imm';d=1;i=1}; & $write 17 132 1
& $label 'end'; & $call 'job_idle'; & $ticks 0; & $read 1 17 136; & $less 0 0 1; & $write 17 136 0; & $op @{Op='upcycle';d=0}; & $read 1 17 140; & $less 0 0 1; & $write 17 140 0
& $place 1 17 128; & $flush 1; & $op @{Op='syncht'}
& $ticks 0; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $write 23 44 0; & $leave

if ($Dma -or $VtcmPass) {
# ---- One engine's thread. r16 its block, r17 the chunk, r18 fast memory, r19 the end chunk, r20 the input buffer, r21 its record, r22 the sum, r24 the first tick
& $label 'reader'; & $op @{Op='allocframe';Bytes=16}; & $move 16 0; & $read 17 16 0; & $read 19 16 4; & $read 18 16 8; & $read 20 16 12; & $read 21 16 16; & $op @{Op='imm';d=22;i=0}; & $ticks 24
& $label 'read_next'; & $over 19 17 'read_one'; & $jump 'read_end'; & $label 'read_one'
# the chunk's address: its buffer is chunk / 128, its place in it the rest
& $op @{Op='lsr-i';d=2;s=17;i=7}; & $op @{Op='asl-i';d=2;s=2;i=2}; & $plus 2 2 20; & $read 1 2 36; & $op @{Op='imm';d=3;i=127}; & $op @{Op='and';d=3;s=17;t=3}; & $op @{Op='asl-i';d=3;s=3;i=21}; & $plus 1 1 3
& $move 2 18; & $imm 3 2097152; & $read 0 16 28; & $call 'dma_copy'
& $read 1 18 0; & $plus 22 22 1; & $place 2 18 1048576; & $read 1 2 0; & $plus 22 22 1; & $place 2 18 2097148; & $read 1 2 0; & $plus 22 22 1
& $op @{Op='addi';d=17;s=17;i=1}; & $jump 'read_next'
& $label 'read_end'; & $ticks 12; & $write 21 0 24; & $write 21 4 12; & $write 21 8 22; & $flush 21; & $op @{Op='syncht'}
& $op @{Op='imm';d=0;i=0}; & $op @{Op='got-call';Import='qurt_thread_exit';d=14}
& $label 'dma_copy'; foreach ($step in @(New-PowerMLDmaCopySteps)) { if ($step.Op -eq 'hi' -and $step.x -eq 7 -and $step.i -eq 0x3000) { $step.i = $DmaHi }; & $op $step }
}
# ---- DMA, as in bonsai/phone-test/New-BonsaiLibrary.ps1
# sends request r1: r6 bytes from r2 to r3
& $label 'job_send'; & $op @{Op='imm';d=4;i=3}; & $op @{Op='and';d=4;s=1;t=4}; & $op @{Op='asl-i';d=4;s=4;i=6}; & $plus 4 4 23; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $op @{Op='imm';d=5;i=0}; & $write 4 0 5; & $imm 5 0x30000000L; & $op @{Op='or';d=5;s=5;t=6}; & $write 4 4 5; & $write 4 8 2; & $write 4 12 3; & $op @{Op='dccleana';s=4}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=4}
& $nowRead 5 0; & $when 5 1 'send_link'; & $op @{Op='dmstart';s=4}; & $op @{Op='imm';d=5;i=1}; & $nowWrite 0 5; & $jump 'send_sent'; & $label 'send_link'; & $nowRead 5 4; & $op @{Op='dmlink';s=5;t=4}; & $op @{Op='dmpoll';d=0}; & $label 'send_sent'; & $nowWrite 4 4; & $op @{Op='return'}
& $label 'job_idle'; & $nowRead 5 0; & $when 5 0 'idle_now'; & $nowRead 5 56; & $when 5 2 'idle_now'; & $op @{Op='dmwait';d=0}; & $label 'idle_now'; & $op @{Op='imm';d=5;i=0}; & $nowWrite 0 5; & $op @{Op='return'}
# waits until request r1 is done, at most about a second
& $label 'job_landed'; & $op @{Op='upcycle';d=8}; & $op @{Op='imm';d=4;i=3}; & $op @{Op='and';d=4;s=1;t=4}; & $op @{Op='asl-i';d=4;s=4;i=6}; & $plus 4 4 23; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $imm 7 16777216
& $label 'landed_look'; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=4}; & $op @{Op='syncht'}; & $read 2 4 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $when 2 1 'landed_here'; & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'landed_lost'; & $op @{Op='pause';i=8}; & $jump 'landed_look'
& $label 'landed_lost'; & $op @{Op='imm';d=1;i=2}; & $nowWrite 56 1; & $label 'landed_here'; & $waited 8 8; & $op @{Op='return'}

$pack = { param([hashtable[]]$steps) ,[HexagonPackets]::Group($script:Hexagon, [HexagonStep]::FromTables($script:Hexagon, [object[]]$steps), [HexagonPacketOptions]::Create(4, 15, $true)) }
$kernels = [Collections.Generic.List[object]]::new(); $add = { param([string]$name, [hashtable[]]$steps) $kernels.Add([HexagonStep]::FromTables($script:Hexagon, [object[]]@(,@{Op='label';Name="body_$name"}))); $kernels.Add([HexagonStep[]](& $pack $steps)) }
& $add 'zeros' ([BonsaiKernels]::Zeros('zeros')); & $add 'digest' ([RingStreamKernels]::Digest('digest'))
# ---- Put together, then the calls' distances, which need the places
if ($Votes) { $PSDefaultParameterValues['New-PowerMLResBlockRunSteps:PowerVotes'] = $Votes.Split(',') }
[hashtable[]]$front = Get-LowBitFront $j.ToArray() $layout; [Collections.Generic.List[hashtable]]$list = $front; $all = [Collections.Generic.List[HexagonStep]]::new()
$PSDefaultParameterValues.Remove('New-PowerMLResBlockRunSteps:PowerVotes')
$put = { $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon, [object[]]$list.ToArray())); foreach ($k in $kernels) { $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon, $all.ToArray()) }
[int]$n = 0; foreach ($f in $far) { $list.Insert($list.IndexOf($f.Pc), @{Op='label';Name="asks_$n"}); $n++ }; $code = & $put
[int]$n = 0; foreach ($f in $far) { [long]$d = ($code.Labels[$f.To] - $code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i = $d -band 65535; $f.High.i = $d -shr 16; $n++ }; $null = & $put
$name = 'libkokoro_generator_tail_skel.so'; $entry = 'kokoro_generator_tail_skel_handle_invoke'; if ($Tag) { $name = "libbg_rd_${Tag}_skel.so"; $entry = "bg_rd_${Tag}_skel_handle_invoke" }
$made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), $name, $entry, $all.ToArray()); [byte[]]$library = $made.Bytes
[IO.File]::WriteAllBytes("$Out/$name", $library); [pscustomobject]$layout | Export-Clixml -LiteralPath "$Out/runner-layout.clixml"
# What the runner stages beside a job; this job reads none of it
[IO.File]::WriteAllBytes("$Out/tables.bin", [byte[]]::new(4096)); [IO.File]::WriteAllBytes("$Out/weights.bin", [byte[]]::new(4096)); [IO.File]::WriteAllBytes("$Out/activations.bin", [byte[]]::new(26624))
"Library SHA256=$((Get-FileHash "$Out/$name").Hash) Bytes=$($library.Length) Steps=$($all.Count) PscCommit=$($script:Psc.Commit) PscSHA256=$($script:Psc.SHA256) Imports=$($made.Layout.Imports -join ',')"
