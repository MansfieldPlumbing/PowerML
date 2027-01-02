#requires -Version 7.4
# The ring stream's library, the one that every phone run of this folder stages first, typed, for PSC to compile: nothing here runs as a script. New-RingStreamAssembly.ps1 makes RingStreamLibrary.dll of it.
# The same bytes as New-RingStreamLibrary.ps1 with no switch. What the job does stands there. Needs PSC's Hexagon and HexagonExecution faculties and its PhoneWrapper (transfer/hexagon-kernels/PhoneWrapper.ps1).
# The add-pc steps of all calls, and where each goes.
class RingStreamCalls {
    [Collections.Generic.List[int]]$Calling=[Collections.Generic.List[int]]::new()
    [Collections.Generic.List[string]]$Called=[Collections.Generic.List[string]]::new()
}
function Add-RingLabel {param([StepList, HexagonExecution]$k,[string]$name);$k.Steps.Add(@{Op='label';Name=$name})}
function Add-RingSet {param([StepList, HexagonExecution]$k,[int]$r,[long]$value);$k.Steps.Add(@{Op='imm';d=$r;i=$value})}
# r{r} = r{from} + offset; r15 is lost where both are the same.
function Add-RingPlace {param([StepList, HexagonExecution]$k,[int]$r,[int]$from,[long]$offset);[int]$with=$r;if($r -eq $from){$with=15};$k.Imm($with,$offset);$k.R3('add',$r,$from,$with)}
function Add-RingRead {param([StepList, HexagonExecution]$k,[int]$d,[int]$s,[int]$offset);$k.Load('load',$d,$s,$offset)}
function Add-RingWrite {param([StepList, HexagonExecution]$k,[int]$s,[int]$offset,[int]$t);$k.Store('store',$t,$s,$offset)}
function Add-RingNowRead {param([StepList, HexagonExecution]$k,[int]$d,[int]$offset);Add-RingRead $k $d 23 (256+$offset)}
function Add-RingNowWrite {param([StepList, HexagonExecution]$k,[int]$offset,[int]$t);Add-RingWrite $k 23 (256+$offset) $t}
function Add-RingGo {param([StepList, HexagonExecution]$k,[string]$to);$k.Steps.Add(@{Op='jump-p';u=0;Label=$to})}
# r0 is lost
function Add-RingWhen {param([StepList, HexagonExecution]$k,[int]$r,[int]$is,[string]$to);Add-RingSet $k 0 $is;$k.R3('eq',0,$r,0);Add-RingGo $k $to}
function Add-RingJump {param([StepList, HexagonExecution]$k,[string]$to);$k.R3('eq',0,0,0);Add-RingGo $k $to}
# goes on at the label if r{s} is above r{t}
function Add-RingOver {param([StepList, HexagonExecution]$k,[int]$s,[int]$t,[string]$to);$k.R3('gtu',0,$s,$t);Add-RingGo $k $to}
function Add-RingMove {param([StepList, HexagonExecution]$k,[int]$d,[int]$s);$k.I('addi',$d,$s,0)}
function Add-RingPlus {param([StepList, HexagonExecution]$k,[int]$d,[int]$s,[int]$t);$k.R3('add',$d,$s,$t)}
function Add-RingLess {param([StepList, HexagonExecution]$k,[int]$d,[int]$s,[int]$t);$k.R3('sub',$d,$s,$t)}
function Add-RingTicks {param([StepList, HexagonExecution]$k,[int]$d);$k.Steps.Add(@{Op='hwticks';d=$d})}
function Add-RingCycle {param([StepList, HexagonExecution]$k,[int]$d);$k.Steps.Add(@{Op='upcycle';d=$d})}
function Add-RingLine {param([StepList, HexagonExecution]$k,[string]$op,[int]$s);$k.Steps.Add(@{Op=$op;s=$s})}
function Add-RingFlush {param([StepList, HexagonExecution]$k,[int]$r);Add-RingLine $k 'dccleana' $r}
function Add-RingSync {param([StepList, HexagonExecution]$k);$k.Op('syncht')}
function Add-RingCall {param([StepList, HexagonExecution]$k,[RingStreamCalls]$calls,[string]$to)
    $calls.Calling.Add($k.Steps.Count);$calls.Called.Add($to)
    $k.Steps.Add(@{Op='add-pc';d=15;i=0});$k.Steps.Add(@{Op='lo';x=14;i=0});$k.Steps.Add(@{Op='hi';x=14;i=0});$k.R3('add',14,14,15);Add-RingLine $k 'callr' 14
}
# r16 slot k, r17 mailbox, r18 fast memory, r19 the first request of this slot, r20 input, r21 chunk of the slot, r22 the slot, r23 output, r24 slots to stream, r25 ticks waited for DMA,
# r26 the slot's record, r27 ticks digesting
function Add-RingJob {param([StepList, HexagonExecution]$k,[RingStreamCalls]$calls)
    [long]$chunk=1048576L;[long]$state=2097152L
    Add-RingLabel $k 'connected_job';$k.Enter();Add-RingTicks $k 0;$k.Store('store-d',0,23,0)
    Add-RingRead $k 17 20 24;Add-RingRead $k 24 20 0;Add-RingSet $k 16 0;Add-RingSet $k 19 0
    # the chip's own line of the mailbox: forget what the last call left in the cache, then start the count at 0
    Add-RingPlace $k 1 17 128;Add-RingLine $k 'dcinva' 1;Add-RingSync $k;Add-RingWrite $k 17 128 16;Add-RingWrite $k 17 132 16;Add-RingFlush $k 1;Add-RingSync $k
    Add-RingSet $k 0 0;foreach($o in [int[]]@(0,4,8,12,56)){Add-RingNowWrite $k $o 0}
    Add-RingTicks $k 0;Add-RingWrite $k 17 136 0;Add-RingCycle $k 0;Add-RingWrite $k 17 140 0
    Add-RingLabel $k 'slot';$k.R3('eq',0,16,24);Add-RingGo $k 'all_done';Add-RingTicks $k 10;Add-RingMove $k 25 10
    Add-RingLabel $k 'wait';Add-RingLine $k 'dcinva' 17;Add-RingSync $k;Add-RingRead $k 1 17 0;Add-RingOver $k 1 16 'ready'
    Add-RingRead $k 2 17 4;Add-RingWhen $k 2 0 'no_abort';Add-RingSet $k 1 4;Add-RingJump $k 'give_up'
    Add-RingLabel $k 'no_abort';Add-RingTicks $k 12;Add-RingLess $k 3 12 25;Add-RingRead $k 4 20 4;Add-RingOver $k 3 4 'no_slot';$k.Steps.Add(@{Op='pause';i=8});Add-RingJump $k 'wait'
    Add-RingLabel $k 'no_slot';Add-RingSet $k 1 2;Add-RingJump $k 'give_up'
    Add-RingLabel $k 'ready';Add-RingTicks $k 12;Add-RingLess $k 25 12 25
    $k.I('asl-i',26,16,6);Add-RingPlus $k 26 26 17;Add-RingPlace $k 26 26 32768;Add-RingWrite $k 26 0 25;Add-RingWrite $k 26 12 12
    Add-RingSet $k 25 0;Add-RingSet $k 27 0
    Add-RingSet $k 1 3;$k.R3('and',1,16,1);$k.I('asl-i',1,1,2);Add-RingPlus $k 1 1 20;Add-RingRead $k 22 1 8
    Add-RingPlace $k 0 18 $state;Add-RingSet $k 1 2;Add-RingCall $k $calls 'body_zeros'
    # two copies on the way from the start
    for([int]$n=0;$n -lt 2;$n++){$k.I('addi',1,19,$n);Add-RingPlace $k 2 22 ($chunk*$n);Add-RingPlace $k 3 18 ($chunk*$n);$k.Imm(6,$chunk);Add-RingCall $k $calls 'job_send'}
    Add-RingSet $k 21 0
    Add-RingLabel $k 'chunk';Add-RingTicks $k 10;Add-RingPlus $k 1 19 21;Add-RingCall $k $calls 'job_landed';Add-RingNowRead $k 1 56;Add-RingWhen $k 1 0 'here';Add-RingSet $k 1 3;Add-RingJump $k 'give_up'
    Add-RingLabel $k 'here';Add-RingTicks $k 12;Add-RingLess $k 12 12 10;Add-RingPlus $k 25 25 12;Add-RingTicks $k 10
    Add-RingSet $k 1 1;$k.R3('and',1,21,1);$k.I('asl-i',1,1,20);Add-RingPlus $k 0 1 18;$k.Imm(1,8192);Add-RingPlace $k 2 18 $state;Add-RingCall $k $calls 'body_digest'
    Add-RingSync $k;Add-RingTicks $k 12;Add-RingLess $k 12 12 10;Add-RingPlus $k 27 27 12
    # the chunk after the next one goes into the half just digested
    $k.I('addi',1,21,2);Add-RingRead $k 2 20 28;Add-RingOver $k 2 1 'ask';Add-RingJump $k 'asked'
    Add-RingLabel $k 'ask';Add-RingSet $k 3 1;$k.R3('and',3,21,3);$k.I('asl-i',3,3,20);Add-RingPlus $k 3 3 18;$k.I('asl-i',2,1,20);Add-RingPlus $k 2 2 22;Add-RingPlus $k 1 1 19;$k.Imm(6,$chunk);Add-RingCall $k $calls 'job_send'
    Add-RingLabel $k 'asked';$k.I('addi',21,21,1);Add-RingRead $k 2 20 28;Add-RingOver $k 2 21 'chunk'
    # the digest out, then the record, then the count
    Add-RingRead $k 2 20 28;Add-RingPlus $k 19 19 2
    $k.I('asl-i',5,16,8);Add-RingPlus $k 5 5 17;Add-RingPlace $k 5 5 4096;Add-RingMove $k 6 5;Add-RingPlace $k 7 18 $state;Add-RingSet $k 8 64
    Add-RingLabel $k 'out_word';Add-RingRead $k 0 7 0;Add-RingWrite $k 6 0 0;$k.I('addi',7,7,4);$k.I('addi',6,6,4);$k.I('addi',8,8,-1);Add-RingSet $k 0 0;Add-RingOver $k 8 0 'out_word'
    Add-RingFlush $k 5;for([int]$n=1;$n -le 3;$n++){$k.I('addi',5,5,64);Add-RingFlush $k 5}
    Add-RingWrite $k 26 4 25;Add-RingWrite $k 26 8 27;Add-RingTicks $k 0;Add-RingWrite $k 26 16 0;Add-RingFlush $k 26;Add-RingSync $k
    $k.I('addi',16,16,1);Add-RingWrite $k 17 128 16;Add-RingPlace $k 1 17 128;Add-RingFlush $k 1;Add-RingSync $k;Add-RingJump $k 'slot'
    # r1 = why it ends
    Add-RingLabel $k 'give_up';Add-RingWrite $k 17 132 1;Add-RingJump $k 'end';Add-RingLabel $k 'all_done';Add-RingSet $k 1 1;Add-RingWrite $k 17 132 1
    Add-RingLabel $k 'end';Add-RingCall $k $calls 'job_idle';Add-RingTicks $k 0;Add-RingRead $k 1 17 136;Add-RingLess $k 0 0 1;Add-RingWrite $k 17 136 0;Add-RingCycle $k 0;Add-RingRead $k 1 17 140;Add-RingLess $k 0 0 1;Add-RingWrite $k 17 140 0
    Add-RingPlace $k 1 17 128;Add-RingFlush $k 1;Add-RingSync $k;Add-RingTicks $k 0;$k.Store('store-d',0,23,8);Add-RingSet $k 0 1;Add-RingWrite $k 23 44 0;$k.Leave()
}
# r4 = the descriptor of request r1
function Add-RingRequest {param([StepList, HexagonExecution]$k);Add-RingSet $k 4 3;$k.R3('and',4,1,4);$k.I('asl-i',4,4,6);Add-RingPlus $k 4 4 23;$k.I('addi',4,4,2048)}
function Add-RingCopies {param([StepList, HexagonExecution]$k)
    # sends request r1: r6 bytes from r2 to r3
    Add-RingLabel $k 'job_send';Add-RingRequest $k;Add-RingSet $k 5 0;Add-RingWrite $k 4 0 5;$k.Imm(5,0x30000000L);$k.R3('or',5,5,6);Add-RingWrite $k 4 4 5;Add-RingWrite $k 4 8 2;Add-RingWrite $k 4 12 3
    Add-RingFlush $k 4;Add-RingSync $k;Add-RingLine $k 'release-at' 4
    Add-RingNowRead $k 5 0;Add-RingWhen $k 5 1 'send_link';Add-RingLine $k 'dmstart' 4;Add-RingSet $k 5 1;Add-RingNowWrite $k 0 5;Add-RingJump $k 'send_sent'
    Add-RingLabel $k 'send_link';Add-RingNowRead $k 5 4;$k.Steps.Add(@{Op='dmlink';s=5;t=4});$k.Steps.Add(@{Op='dmpoll';d=0});Add-RingLabel $k 'send_sent';Add-RingNowWrite $k 4 4;$k.Op('return')
    Add-RingLabel $k 'job_idle';Add-RingNowRead $k 5 0;Add-RingWhen $k 5 0 'idle_now';Add-RingNowRead $k 5 56;Add-RingWhen $k 5 2 'idle_now';$k.Steps.Add(@{Op='dmwait';d=0});Add-RingLabel $k 'idle_now';Add-RingSet $k 5 0;Add-RingNowWrite $k 0 5;$k.Op('return')
    # waits until request r1 is done, at most about a second
    Add-RingLabel $k 'job_landed';Add-RingCycle $k 8;Add-RingRequest $k;$k.Imm(7,16777216)
    Add-RingLabel $k 'landed_look';$k.Steps.Add(@{Op='dmpoll';d=0});Add-RingLine $k 'dcinva' 4;Add-RingSync $k;Add-RingRead $k 2 4 4;$k.I('lsr-i',2,2,31);Add-RingWhen $k 2 1 'landed_here'
    $k.I('addi',7,7,-1);Add-RingWhen $k 7 0 'landed_lost';$k.Steps.Add(@{Op='pause';i=8});Add-RingJump $k 'landed_look'
    Add-RingLabel $k 'landed_lost';Add-RingSet $k 1 2;Add-RingNowWrite $k 56 1;Add-RingLabel $k 'landed_here'
    Add-RingCycle $k 2;$k.R3('sub-d',8,2,8);$k.Load('load-d',2,23,264);$k.R3('add-d',2,2,8);$k.Store('store-d',2,23,264);$k.Op('return')
}
# r0 = where, r1 = lines
function Get-RingZeros {$w=[StepList, HexagonExecution]::new('zeros');$w.R3('vxor',0,0,0);$w.Loop(0,1,'line');$w.Store('vstore',0,0,0);$w.I('addi',0,0,128);$w.Op('endloop0');$w.Op('return');return $w.Steps.ToArray()}
# r0 = a chunk in fast memory, r1 = its vectors, r2 = the two state vectors a and b
function Get-RingDigest {
    $w=[StepList, HexagonExecution]::new('digest');$w.Load('vload',1,2,0);$w.Load('vload',2,2,128)
    $w.Loop(0,1,'vector');$w.Load('vload',0,0,0);$w.I('addi',0,0,128);$w.R3('vadd-w',1,1,0);$w.R3('vadd-w',2,2,1);$w.Op('endloop0')
    $w.Store('vstore',1,2,0);$w.Store('vstore',2,2,128);$w.Op('return');return $w.Steps.ToArray()
}
function Get-RingRoutine {
    param([HexagonCatalog, Hexagon]$catalog,[string]$name,[hashtable[]]$steps)
    $label=[hashtable[]]::new(1);$label[0]=@{Op='label';Name=$name}
    $first=[HexagonStep, Hexagon]::FromTables($catalog,$label);$rest=[HexagonPackets, Hexagon]::Group($catalog,[HexagonStep, Hexagon]::FromTables($catalog,$steps),[HexagonPacketOptions, Hexagon]::Create(4,15,$true))
    $all=[HexagonStep[], Hexagon]::new($rest.Length+1);$all[0]=$first[0];$rest.CopyTo($all,1);return $all
}
function New-RingStreamLibrary {
    param([HexagonCatalog, Hexagon]$catalog)
    $k=[StepList, HexagonExecution]::new('ring');$calls=[RingStreamCalls]::new();Add-RingJob $k $calls;Add-RingCopies $k;$job=[hashtable[]]$k.Steps.ToArray()
    $zeros=[HexagonStep[], Hexagon](Get-RingRoutine $catalog 'body_zeros' ([hashtable[]](Get-RingZeros)));$digest=[HexagonStep[], Hexagon](Get-RingRoutine $catalog 'body_digest' ([hashtable[]](Get-RingDigest)))
    $tail=[HexagonStep[], Hexagon]::new($zeros.Length+$digest.Length);$zeros.CopyTo($tail,0);$digest.CopyTo($tail,$zeros.Length)
    $front=[PhoneWrapper, PhoneWrapper]::Front($catalog,$job,26624L,4096L,4096L,65536L,8388608L)
    $made=[PhoneLibrary, PhoneWrapper]::Named($catalog,'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$front,$job,$tail,$calls.Calling.ToArray(),$calls.Called.ToArray(),0,0)
    return $made
}
