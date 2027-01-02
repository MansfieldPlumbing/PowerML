#requires -Version 7.4
# The ring stream's library, the one that every phone run of this folder stages first, typed, for PSC to compile: nothing here runs as a script. New-RingStreamAssembly.ps1 makes RingStreamLibrary.dll of it.
# The same bytes as New-RingStreamLibrary.ps1 with no switch. What the job does stands there. Needs PSC's Hexagon and HexagonExecution faculties and PhoneWrapper.dll (src/hexagon/PowerML.PhoneWrapper.ps1).
class RingStreamLibrary {
    hidden [StepList, HexagonExecution]$k=[StepList, HexagonExecution]::new('ring')
    # the add-pc steps of all calls, and where each goes
    hidden [Collections.Generic.List[int]]$At=[Collections.Generic.List[int]]::new()
    hidden [Collections.Generic.List[string]]$To=[Collections.Generic.List[string]]::new()
    hidden [void] Step([hashtable]$one){$this.k.Steps.Add($one)}
    hidden [void] Label([string]$name){$this.Step(@{Op='label';Name=$name})}
    hidden [void] Set([int]$r,[long]$value){$this.Step(@{Op='imm';d=$r;i=$value})}
    # r{r} = r{from} + offset; r15 is lost where both are the same.
    hidden [void] Place([int]$r,[int]$from,[long]$offset){[int]$with=$r;if($r -eq $from){$with=15};$this.k.Imm($with,$offset);$this.k.R3('add',$r,$from,$with)}
    hidden [void] Read([int]$d,[int]$s,[int]$offset){$this.k.Load('load',$d,$s,$offset)}
    hidden [void] Write([int]$s,[int]$offset,[int]$t){$this.k.Store('store',$t,$s,$offset)}
    hidden [void] NowRead([int]$d,[int]$offset){$this.Read($d,23,256+$offset)}
    hidden [void] NowWrite([int]$offset,[int]$t){$this.Write(23,256+$offset,$t)}
    hidden [void] Go([string]$to){$this.Step(@{Op='jump-p';u=0;Label=$to})}
    # r0 is lost
    hidden [void] When([int]$r,[int]$is,[string]$to){$this.Set(0,$is);$this.k.R3('eq',0,$r,0);$this.Go($to)}
    hidden [void] Jump([string]$to){$this.k.R3('eq',0,0,0);$this.Go($to)}
    # goes on at the label if r{s} is above r{t}
    hidden [void] Over([int]$s,[int]$t,[string]$to){$this.k.R3('gtu',0,$s,$t);$this.Go($to)}
    hidden [void] Move([int]$d,[int]$s){$this.k.I('addi',$d,$s,0)}
    hidden [void] Plus([int]$d,[int]$s,[int]$t){$this.k.R3('add',$d,$s,$t)}
    hidden [void] Less([int]$d,[int]$s,[int]$t){$this.k.R3('sub',$d,$s,$t)}
    hidden [void] Ticks([int]$d){$this.Step(@{Op='hwticks';d=$d})}
    hidden [void] Cycle([int]$d){$this.Step(@{Op='upcycle';d=$d})}
    hidden [void] Line([string]$op,[int]$s){$this.Step(@{Op=$op;s=$s})}
    hidden [void] Flush([int]$r){$this.Line('dccleana',$r)}
    hidden [void] Sync(){$this.k.Op('syncht')}
    hidden [void] Call([string]$to){
        $this.At.Add($this.k.Steps.Count);$this.To.Add($to)
        $this.Step(@{Op='add-pc';d=15;i=0});$this.Step(@{Op='lo';x=14;i=0});$this.Step(@{Op='hi';x=14;i=0});$this.k.R3('add',14,14,15);$this.Line('callr',14)
    }
    # r16 slot k, r17 mailbox, r18 fast memory, r19 the first request of this slot, r20 input, r21 chunk of the slot, r22 the slot, r23 output, r24 slots to stream, r25 ticks waited for DMA,
    # r26 the slot's record, r27 ticks digesting
    hidden [void] Job(){
        [long]$chunk=1048576L;[long]$state=2097152L
        $this.Label('connected_job');$this.k.Enter();$this.Ticks(0);$this.k.Store('store-d',0,23,0)
        $this.Read(17,20,24);$this.Read(24,20,0);$this.Set(16,0);$this.Set(19,0)
        # the chip's own line of the mailbox: forget what the last call left in the cache, then start the count at 0
        $this.Place(1,17,128);$this.Line('dcinva',1);$this.Sync();$this.Write(17,128,16);$this.Write(17,132,16);$this.Flush(1);$this.Sync()
        $this.Set(0,0);foreach($o in [int[]]@(0,4,8,12,56)){$this.NowWrite($o,0)}
        $this.Ticks(0);$this.Write(17,136,0);$this.Cycle(0);$this.Write(17,140,0)
        $this.Label('slot');$this.k.R3('eq',0,16,24);$this.Go('all_done');$this.Ticks(10);$this.Move(25,10)
        $this.Label('wait');$this.Line('dcinva',17);$this.Sync();$this.Read(1,17,0);$this.Over(1,16,'ready')
        $this.Read(2,17,4);$this.When(2,0,'no_abort');$this.Set(1,4);$this.Jump('give_up')
        $this.Label('no_abort');$this.Ticks(12);$this.Less(3,12,25);$this.Read(4,20,4);$this.Over(3,4,'no_slot');$this.Step(@{Op='pause';i=8});$this.Jump('wait')
        $this.Label('no_slot');$this.Set(1,2);$this.Jump('give_up')
        $this.Label('ready');$this.Ticks(12);$this.Less(25,12,25)
        $this.k.I('asl-i',26,16,6);$this.Plus(26,26,17);$this.Place(26,26,32768);$this.Write(26,0,25);$this.Write(26,12,12)
        $this.Set(25,0);$this.Set(27,0)
        $this.Set(1,3);$this.k.R3('and',1,16,1);$this.k.I('asl-i',1,1,2);$this.Plus(1,1,20);$this.Read(22,1,8)
        $this.Place(0,18,$state);$this.Set(1,2);$this.Call('body_zeros')
        # two copies on the way from the start
        for([int]$n=0;$n -lt 2;$n++){$this.k.I('addi',1,19,$n);$this.Place(2,22,$chunk*$n);$this.Place(3,18,$chunk*$n);$this.k.Imm(6,$chunk);$this.Call('job_send')}
        $this.Set(21,0)
        $this.Label('chunk');$this.Ticks(10);$this.Plus(1,19,21);$this.Call('job_landed');$this.NowRead(1,56);$this.When(1,0,'here');$this.Set(1,3);$this.Jump('give_up')
        $this.Label('here');$this.Ticks(12);$this.Less(12,12,10);$this.Plus(25,25,12);$this.Ticks(10)
        $this.Set(1,1);$this.k.R3('and',1,21,1);$this.k.I('asl-i',1,1,20);$this.Plus(0,1,18);$this.k.Imm(1,8192);$this.Place(2,18,$state);$this.Call('body_digest')
        $this.Sync();$this.Ticks(12);$this.Less(12,12,10);$this.Plus(27,27,12)
        # the chunk after the next one goes into the half just digested
        $this.k.I('addi',1,21,2);$this.Read(2,20,28);$this.Over(2,1,'ask');$this.Jump('asked')
        $this.Label('ask');$this.Set(3,1);$this.k.R3('and',3,21,3);$this.k.I('asl-i',3,3,20);$this.Plus(3,3,18);$this.k.I('asl-i',2,1,20);$this.Plus(2,2,22);$this.Plus(1,1,19);$this.k.Imm(6,$chunk);$this.Call('job_send')
        $this.Label('asked');$this.k.I('addi',21,21,1);$this.Read(2,20,28);$this.Over(2,21,'chunk')
        # the digest out, then the record, then the count
        $this.Read(2,20,28);$this.Plus(19,19,2)
        $this.k.I('asl-i',5,16,8);$this.Plus(5,5,17);$this.Place(5,5,4096);$this.Move(6,5);$this.Place(7,18,$state);$this.Set(8,64)
        $this.Label('out_word');$this.Read(0,7,0);$this.Write(6,0,0);$this.k.I('addi',7,7,4);$this.k.I('addi',6,6,4);$this.k.I('addi',8,8,-1);$this.Set(0,0);$this.Over(8,0,'out_word')
        $this.Flush(5);for([int]$n=1;$n -le 3;$n++){$this.k.I('addi',5,5,64);$this.Flush(5)}
        $this.Write(26,4,25);$this.Write(26,8,27);$this.Ticks(0);$this.Write(26,16,0);$this.Flush(26);$this.Sync()
        $this.k.I('addi',16,16,1);$this.Write(17,128,16);$this.Place(1,17,128);$this.Flush(1);$this.Sync();$this.Jump('slot')
        # r1 = why it ends
        $this.Label('give_up');$this.Write(17,132,1);$this.Jump('end');$this.Label('all_done');$this.Set(1,1);$this.Write(17,132,1)
        $this.Label('end');$this.Call('job_idle');$this.Ticks(0);$this.Read(1,17,136);$this.Less(0,0,1);$this.Write(17,136,0);$this.Cycle(0);$this.Read(1,17,140);$this.Less(0,0,1);$this.Write(17,140,0)
        $this.Place(1,17,128);$this.Flush(1);$this.Sync();$this.Ticks(0);$this.k.Store('store-d',0,23,8);$this.Set(0,1);$this.Write(23,44,0);$this.k.Leave()
    }
    # r4 = the descriptor of request r1
    hidden [void] Request(){$this.Set(4,3);$this.k.R3('and',4,1,4);$this.k.I('asl-i',4,4,6);$this.Plus(4,4,23);$this.k.I('addi',4,4,2048)}
    hidden [void] Copies(){
        # sends request r1: r6 bytes from r2 to r3
        $this.Label('job_send');$this.Request();$this.Set(5,0);$this.Write(4,0,5);$this.k.Imm(5,0x30000000L);$this.k.R3('or',5,5,6);$this.Write(4,4,5);$this.Write(4,8,2);$this.Write(4,12,3)
        $this.Flush(4);$this.Sync();$this.Line('release-at',4)
        $this.NowRead(5,0);$this.When(5,1,'send_link');$this.Line('dmstart',4);$this.Set(5,1);$this.NowWrite(0,5);$this.Jump('send_sent')
        $this.Label('send_link');$this.NowRead(5,4);$this.Step(@{Op='dmlink';s=5;t=4});$this.Step(@{Op='dmpoll';d=0});$this.Label('send_sent');$this.NowWrite(4,4);$this.k.Op('return')
        $this.Label('job_idle');$this.NowRead(5,0);$this.When(5,0,'idle_now');$this.NowRead(5,56);$this.When(5,2,'idle_now');$this.Step(@{Op='dmwait';d=0});$this.Label('idle_now');$this.Set(5,0);$this.NowWrite(0,5);$this.k.Op('return')
        # waits until request r1 is done, at most about a second
        $this.Label('job_landed');$this.Cycle(8);$this.Request();$this.k.Imm(7,16777216)
        $this.Label('landed_look');$this.Step(@{Op='dmpoll';d=0});$this.Line('dcinva',4);$this.Sync();$this.Read(2,4,4);$this.k.I('lsr-i',2,2,31);$this.When(2,1,'landed_here')
        $this.k.I('addi',7,7,-1);$this.When(7,0,'landed_lost');$this.Step(@{Op='pause';i=8});$this.Jump('landed_look')
        $this.Label('landed_lost');$this.Set(1,2);$this.NowWrite(56,1);$this.Label('landed_here')
        $this.Cycle(2);$this.k.R3('sub-d',8,2,8);$this.k.Load('load-d',2,23,264);$this.k.R3('add-d',2,2,8);$this.k.Store('store-d',2,23,264);$this.k.Op('return')
    }
    # r0 = where, r1 = lines
    hidden static [hashtable[]] Zeros(){$w=[StepList, HexagonExecution]::new('zeros');$w.R3('vxor',0,0,0);$w.Loop(0,1,'line');$w.Store('vstore',0,0,0);$w.I('addi',0,0,128);$w.Op('endloop0');$w.Op('return');return $w.Steps.ToArray()}
    # r0 = a chunk in fast memory, r1 = its vectors, r2 = the two state vectors a and b
    hidden static [hashtable[]] Digest(){
        $w=[StepList, HexagonExecution]::new('digest');$w.Load('vload',1,2,0);$w.Load('vload',2,2,128)
        $w.Loop(0,1,'vector');$w.Load('vload',0,0,0);$w.I('addi',0,0,128);$w.R3('vadd-w',1,1,0);$w.R3('vadd-w',2,2,1);$w.Op('endloop0')
        $w.Store('vstore',1,2,0);$w.Store('vstore',2,2,128);$w.Op('return');return $w.Steps.ToArray()
    }
    hidden static [HexagonStep[], Hexagon] Packed([HexagonCatalog, Hexagon]$catalog,[string]$name,[hashtable[]]$steps){
        [hashtable[]]$label=[hashtable[]]::new(1);$label[0]=@{Op='label';Name=$name}
        $first=[HexagonStep, Hexagon]::FromTables($catalog,$label);$rest=[HexagonPackets, Hexagon]::Group($catalog,[HexagonStep, Hexagon]::FromTables($catalog,$steps),[HexagonPacketOptions, Hexagon]::Create(4,15,$true))
        $all=[HexagonStep[], Hexagon]::new($rest.Length+1);$all[0]=$first[0];$rest.CopyTo($all,1);return $all
    }
    static [byte[]] Build([HexagonCatalog, Hexagon]$catalog){
        [RingStreamLibrary]$one=[RingStreamLibrary]::new();$one.Job();$one.Copies();[hashtable[]]$job=$one.k.Steps.ToArray()
        $zeros=[RingStreamLibrary]::Packed($catalog,'body_zeros',[RingStreamLibrary]::Zeros());$digest=[RingStreamLibrary]::Packed($catalog,'body_digest',[RingStreamLibrary]::Digest())
        $tail=[HexagonStep[], Hexagon]::new($zeros.Length+$digest.Length);$zeros.CopyTo($tail,0);$digest.CopyTo($tail,$zeros.Length)
        [hashtable[]]$front=[PhoneWrapper, PhoneWrapper]::Front($catalog,$job,26624L,4096L,4096L,65536L,8388608L)
        $made=[PhoneLibrary, PhoneWrapper]::Named($catalog,'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$front,$job,$tail,$one.At.ToArray(),$one.To.ToArray(),0,0)
        return $made.Bytes
    }
}
