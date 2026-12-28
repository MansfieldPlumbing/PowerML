#requires -Version 7.4
# The fill of Kokoro.AdaInSnakeTurns.ps1 (same arithmetic, layout and arguments) as one continuous pipeline over 64 row
# pairs: a whole 128-channel tile, or half a 256-channel one. PSC's PacketIssue schedules it. K, M and S come from
# memory, so the pipeline does not restart when the channel block changes: M and S load once a row pair and are reused,
# K for both of its uses. Loading all three for every use (8 loads) stalled on VTCM and was no faster than the plain fill. r2 is not used: one output window only.
#   r0 input, r1 output window, r3 K[C] M[C] S[C], r4 tiles. -OnePass writes out ^ 0x8000; otherwise the rounded high byte.
# A pipelined program from PSC's PacketIssue. -Kernel: one line per operation, operation|form|results|inputs|option (an
# option is a stream number, pair, acc or same); -Constants take the first registers and are never written.
function Get-KokoroIssueProgram {
    param([Parameter(Mandatory)][string[]]$Kernel,[Parameter(Mandatory)][string[]]$Constants,[int]$Iterations=64,[int]$Registers=32,[string]$Name='fill')
    [type]$F=[IssueForm];[type]$O=[IssueOperation];[type]$I=[PacketIssue];[type]$R=[IssueReplay]   # PSC's scheduler (src/hexagon/PowerML.Psc.ps1)
    # V73 HVX PRM tables 5-1 and 5-2; vmpy(h,h):<<1:rnd:sat takes one multiply unit (its own page, 178, and the phone). Units: 1 and 2 multiply, 4 shift, 8 permute, 16 load, 32 store.
    $forms=@{ load=$F::Create('load',3,[int[]]@(17,18,20,24)); loadJoined=$F::Create('load.tmp',3,[int[]]@(16)); store=$F::Create('store',1,[int[]]@(33,34,36,40))
        multiply=$F::Create('multiply',12,[int[]]@(3)); multiplyOne=$F::Create('multiply.one',12,[int[]]@(1,2)); shift=$F::Create('shift',15,[int[]]@(4)); alu=$F::Create('alu',15,[int[]]@(1,2,4,8)) }
    foreach($n in 'load','loadJoined','store'){ $forms[$n].Memory=$true } # a packet's only memory operation takes slot 0
    $ids=[Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal); foreach($n in $Constants){ $ids.Add($n,$ids.Count) }
    $ops=[Array]::CreateInstance($O,$Kernel.Count); $info=@()
    for($n=0;$n -lt $Kernel.Count;$n++){
        $part=$Kernel[$n].Split('|'); $op=$O::new(); $op.Name="$($part[0])"; $op.Form=$forms[$part[1]]
        $writes=@($part[2].Split(' ',[StringSplitOptions]::RemoveEmptyEntries)); foreach($w in $writes){ $ids.Add($w,$ids.Count) }
        $op.Writes=[int[]]@($writes | ForEach-Object { $ids[$_] }); $op.Reads=[int[]]@($part[3].Split(' ',[StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object { $ids[$_] })
        $op.Gaps=[int[]]::new($op.Reads.Length); if($part[1] -in 'multiply','multiplyOne','shift'){ [Array]::Fill($op.Gaps,1) }
        if($part[4] -eq 'pair'){ $op.Pair=$true } elseif($part[4] -eq 'acc'){ $op.Accumulate=0; $op.Gaps[0]=0 }
        elseif($part[1] -in 'load','store'){ $op.Stream=[int]$part[4]; $op.Store=$part[1] -eq 'store'; if(-not $op.Store){ $op.Joined=$forms.loadJoined } }
        $ops.SetValue($op,$n); $info+=,@($part[0],$part[1],$part[4])
    }
    $fixed=[int[]]::new($ids.Count); [Array]::Fill($fixed,-1); for($n=0;$n -lt $Constants.Count;$n++){ $fixed[$n]=$n }
    $schedule=$I::Pipeline($ops,$ids.Count,4,$Registers,$fixed,1500,20); if($null -eq $schedule){ throw "The continuous $Name has no schedule." }
    $program=$I::Expand($ops,$schedule,$Iterations,4); $check=$R::Check($ops,$ids.Count,$fixed,$program,$Iterations,4,$Registers)
    if($check.ShortGaps){ throw "The continuous $Name reads a result early." }
    # Body packets repeat; their iterations advance by the unroll factor each time round.
    $packets=[Collections.Generic.List[object]]::new()
    foreach($p in $program.Lead){ $packets.Add(@{Members=$p;Shift=0}) }
    for($n=0;$n -lt $program.Repeat;$n++){ foreach($p in $program.Body){ $packets.Add(@{Members=$p;Shift=($n*$schedule.Unroll)}) } }
    foreach($p in $program.Tail){ $packets.Add(@{Members=$p;Shift=0}) }
    @{Info=$info;Constants=$Constants;Packets=$packets;Interval=$schedule.Interval;Count=$check.Packets}
}
$script:ContinuousFillPrograms=@{}
function Get-KokoroContinuousFillProgram {
    param([switch]$OnePass,[switch]$Mirror)
    $key="$OnePass $Mirror"; if($script:ContinuousFillPrograms.ContainsKey($key)){ return $script:ContinuousFillPrograms[$key] }
    # operation | form | results | inputs | option
    $kernel=@(
        'x|load|x||0','S0|load|S||5','M0|load|M||3','K0|load|K0||1','K1|load|K1||2',
        'vxor|alu|a|x bias|','vshuffe-h|alu|b|a|same','vmpyo-w-h-rnd|multiply|p0|K0 b|','vmpyo-w-h-rnd|multiply|p1|K1 a|','vadd-w|alu|q0|p0 M|','vadd-w|alu|q1|p1 M|',
        'phase-pack|shift|f|q1 q0|','vabs-h-sat|alu|g|f|','vsub-h|alu|g3|g one|','vadd-h|alu|u|g3|same','vmpy-h-rnd-sat|multiplyOne|z|u|same',
        'vmpy-h-rnd-sat|multiplyOne|s4|h4 z|','vadd-h|alu|t4|s4 h3|','vmpy-h-rnd-sat|multiplyOne|s3|t4 z|','vadd-h|alu|t3|s3 h2|','vmpy-h-rnd-sat|multiplyOne|s2|t3 z|','vadd-h|alu|t2|s2 h1|',
        'vmpy-h-rnd-sat|multiplyOne|s1|t2 z|','vadd-h|alu|t1|s1 h0|','vmpy-h-rnd-sat|multiplyOne|s0|t1 u|','vadd-h-sat|alu|c0|s0 one|','vmpy-ww-h-h|multiply|w0 w1|c0 turn|pair',
        'vasr-w-acc|shift|o0|q0 w0|acc','vasr-w-acc|shift|o1|q1 w1|acc','vmpye-w-uh|multiply|m0|o0 S|','vmpyo-acc-w-h-rnd-sat-shift|multiply|n0|m0 o0 S|acc',
        'vmpye-w-uh|multiply|m1|o1 S|','vmpyo-acc-w-h-rnd-sat-shift|multiply|n1|m1 o1 S|acc','vsat-h-w|alu|r|n1 n0|')
    if($OnePass){ $kernel+='vxor|alu|y|r bias|' } else { $kernel+='vadd-h-sat|alu|r1|r round|','vand|alu|y1|r1 mask|','vxor|alu|y|y1 bias|' }
    $kernel+='out|store||y|9'; if($Mirror){ $kernel+='guard|store||y|10' }
    $constants=@('bias','one','h0','h1','h2','h3','h4','turn'); if(-not $OnePass){ $constants+='mask','round' }
    $result=Get-KokoroIssueProgram -Kernel $kernel -Constants $constants
    $script:ContinuousFillPrograms[$key]=$result; $result
}
function New-KokoroAdaInSnakeContinuousSteps {
    param([ValidateSet(128,256)][int]$Channels=128,[string]$LabelPrefix='adainsnakecontinuous',[long]$MirrorDelta=0,[switch]$OnePass,
        # Pack the constants' setup, and put this label behind it: a call there finds them as the call before left them
        # (v0 up to the last constant, r7 and r9), so only the first branch of a job sets them.
        [string]$NextLabel='')
    $program=Get-KokoroContinuousFillProgram -OnePass:$OnePass -Mirror:($MirrorDelta -ne 0)
    $s=[Collections.Generic.List[hashtable]]::new()
    $imm={ param([int]$r,[long]$v) $u=[long]([uint32]($v -band 0xffffffffL)); $s.Add(@{Op='lo';x=$r;i=($u -band 65535)}); $s.Add(@{Op='hi';x=$r;i=($u -shr 16)}) }
    $half={ param([int]$h) [long](($h -band 0xffff) -bor (($h -band 0xffff) -shl 16)) }
    $q14=foreach($k in 1..5){ $f=1.0; for($i=1;$i -le 2*$k-1;$i++){ $f*=$i }; [int][math]::Round([math]::Pow(-1,$k-1)*[math]::Pow([math]::PI/2,2*$k-1)/$f*16384) }
    $value=@{bias=0x80008000L;mask=0xFF00FF00L;one=(& $half 16384);turn=(& $half 10430);round=(& $half 128)}; for($k=0;$k -lt 5;$k++){ $value["h$k"]=& $half $q14[$k] }
    for($n=0;$n -lt $program.Constants.Count;$n++){ $r=if($NextLabel){@(13,6,14,15)[$n%4]}else{13}; & $imm $r $value[$program.Constants[$n]]; $s.Add(@{Op='vsplat';d=$n;s=$r}) }
    # 22-bit turns: r7 the phase shift, r9 the cosine shift. r8, r10, r11 the block's K, M, S; r12 blocks of 64 left.
    $s.Add(@{Op='imm';d=7;i=6}); $s.Add(@{Op='imm';d=9;i=8})
    if($NextLabel){ $setup=Group-HexagonPackets $s.ToArray(); $s=[Collections.Generic.List[hashtable]]::new(); foreach($step in $setup){ $s.Add($step) }; $s.Add(@{Op='label';Name=$NextLabel}) }
    if($MirrorDelta){ & $imm 2 $MirrorDelta; $s.Add(@{Op='add';d=2;s=2;t=1}) }
    $s.Add(@{Op='label';Name="${LabelPrefix}_tile"})
    $s.Add(@{Op='addi';d=8;s=3;i=0}); $s.Add(@{Op='addi';d=10;s=3;i=(4*$Channels)}); $s.Add(@{Op='addi';d=11;s=3;i=(8*$Channels)})
    if($Channels -eq 256){ $s.Add(@{Op='imm';d=12;i=2}); $s.Add(@{Op='label';Name="${LabelPrefix}_half"}) }
    foreach($packet in $program.Packets){
        $members=@($packet.Members); if(-not $members.Count){ $s.Add(@{Op='addi';d=13;s=13;i=0}); continue }
        for($m=0;$m -lt $members.Count;$m++){
            $x=$members[$m]; $op,$form,$option=$program.Info[$x.Operation]; $at=128*[int][math]::Floor(($x.Iteration+$packet.Shift)/16)
            $step=switch -CaseSensitive -Regex ($op){
                '^x$' { @{Op=$(if($x.Joined){'vload-tmp-post'}else{'vload-post'});d=$x.Writes[0];s=0;i=1}; break }
                '^[KMS]\d$' { @{Op=$(if($x.Joined){'vload-tmp'}else{'vload'});d=$x.Writes[0];s=@{K=8;M=10;S=11}[$op.Substring(0,1)];Offset=$at}; break }
                '^out$' { @{Op='vstore-post';s=1;t=$x.Reads[0];i=1}; break }
                '^guard$' { @{Op='vstore-post';s=2;t=$x.Reads[0];i=1}; break }
                '^vabs-h-sat$' { @{Op=$op;d=$x.Writes[0];s=$x.Reads[0]}; break }
                '^phase-pack$' { @{Op=$op;d=$x.Writes[0];s=$x.Reads[0];t=$x.Reads[1];r=7}; break }
                '^vasr-w-acc$' { @{Op=$op;d=$x.Writes[0];s=$x.Reads[1];t=9}; break }
                'acc-w-h' { @{Op=$op;d=$x.Writes[0];s=$x.Reads[1];t=$x.Reads[2]}; break }
                default { @{Op=$op;d=$x.Writes[0];s=$x.Reads[0];t=$(if($option -eq 'same'){$x.Reads[0]}else{$x.Reads[1]})} }
            }
            if($m -lt $members.Count-1){ $step.Pack=1 } else { $step.Pack=0 }
            $s.Add($step)
        }
    }
    if($Channels -eq 256){
        foreach($r in 8,10,11){ $s.Add(@{Op='addi';d=$r;s=$r;i=512}) }
        $s.Add(@{Op='addi';d=12;s=12;i=-1}); $s.Add(@{Op='imm';d=14;i=0}); $s.Add(@{Op='gtu';d=0;s=12;t=14}); $s.Add(@{Op='jump-p';u=0;Label="${LabelPrefix}_half"})
    }
    $s.Add(@{Op='addi';d=4;s=4;i=-1}); $s.Add(@{Op='imm';d=14;i=0}); $s.Add(@{Op='gtu';d=0;s=4;t=14}); $s.Add(@{Op='jump-p';u=0;Label="${LabelPrefix}_tile"})
    $s.Add(@{Op='return'})
    $s.ToArray()
}
