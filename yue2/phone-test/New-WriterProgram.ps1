#requires -Version 7.4
# YuE2's token writer for the phone, worked out as lists of steps: one thread that copies weights (0) and four vector threads (1 to 4).
# Writes program.clixml and weights.bin for New-WriterTest.ps1, and pieces.clixml: which byte ranges of the published Q4_0 file make up the weights.
#   ./New-WriterProgram.ps1 -Out <folder> -Gguf yue2-3b-q4_0.gguf -Reference reference.psd1 -PscKernels <PSC>/transfer/hexagon-kernels [-Turns 836] [-Cached Row|RowAndBack]
# -Cached keeps numbers that scalar loads read a few bytes at a time in ordinary, cached memory in place of fast memory: Row the row that goes into the matrices, RowAndBack also what the steps over kept keys and values read that way.
# The steps, their order and the copies stay as they are; only the addresses of those numbers change.
# A step is 8 words: 0 holds 3 bits for each of six arguments (0 a number, 1 given, 2 tensors, 3 fast memory, 4 records, 5 the job's own page), 1 which routine, 2 to 7 the arguments.
# The weights come from audio-cpp/Yue2-3B-GGUF (YuE2-3B by m-a-p, CC BY-NC 4.0). Nothing of the weights is kept here; -Gguf is the published file.
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$Gguf,[Parameter(Mandatory)][string]$Reference,[Parameter(Mandatory)][string]$PscKernels,[int]$Turns=836,[ValidateSet('','Row','RowAndBack')][string]$Cached='')
$ErrorActionPreference='Stop'
. "$PscKernels/Kernels.ps1"; . "$PscKernels/Rows.ps1"

class Place { [int]$Region; [long]$Offset; [string]$Sym=''; [object]$Given
    Place([int]$b,[long]$o){ $this.Region=$b; $this.Offset=$o }
    static [Place] Raw([object]$v){ $p=[Place]::new(1,0); $p.Sym='raw'; $p.Given=$v; return $p }
    static [Place] Desc([int]$v){ $p=[Place]::new(5,0); $p.Sym='desc'; $p.Given=$v; return $p }
    [Place] At([long]$o){ return [Place]::new($this.Region,$this.Offset+$o) } }
class Space { [long]$Top=0; [Collections.Generic.List[object]]$Parts=[Collections.Generic.List[object]]::new()
    [long] Room([long]$n){ return $this.Room($n,128) }
    [long] Room([long]$n,[long]$al){ $a=[long]([Math]::Floor(($this.Top+$al-1)/$al))*$al; $this.Top=$a+$n; return $a }
    [long] Data([byte[]]$b){ $a=$this.Room($b.Length); $this.Parts.Add(@($a,$b)); return $a }
    [byte[]] Image(){ $z=[byte[]]::new([long]([Math]::Floor(($this.Top+4095)/4096))*4096); foreach($p in $this.Parts){ [Array]::Copy([byte[]]$p[1],0,$z,[long]$p[0],([byte[]]$p[1]).Length) }; return $z } }
class Gguf { [string]$File; [hashtable]$Tensors=@{}
    Gguf([string]$path){ $this.File=$path; $s=[IO.File]::OpenRead($path); $r=[IO.BinaryReader]::new($s)
        if($r.ReadUInt32() -ne 0x46554747){ throw "$path is not a GGUF file" }; $null=$r.ReadUInt32(); [long]$nt=$r.ReadUInt64(); [long]$nk=$r.ReadUInt64(); [long]$align=32
        for($i=0;$i -lt $nk;$i++){ $k=[Gguf]::Str($r); $v=[Gguf]::Value($r,$r.ReadUInt32()); if($k -eq 'general.alignment'){ $align=$v } }
        $infos=[Collections.Generic.List[object]]::new()
        for($i=0;$i -lt $nt;$i++){ $n=[Gguf]::Str($r); $d=$r.ReadUInt32(); $dims=[long[]]::new($d); for($j=0;$j -lt $d;$j++){ $dims[$j]=$r.ReadUInt64() }; $type=$r.ReadUInt32(); $off=$r.ReadUInt64(); $infos.Add(@($n,$dims,$type,$off)) }
        [long]$start=[long]([Math]::Ceiling($s.Position/$align))*$align; $s.Dispose()
        foreach($x in $infos){ $this.Tensors[([string]$x[0]).Replace('model_weights/','')]=@{ Dims=[long[]]$x[1]; Type=[int]$x[2]; At=$start+[long]$x[3] } } }
    static [string] Str([IO.BinaryReader]$r){ $n=[int]$r.ReadUInt64(); return [Text.Encoding]::UTF8.GetString($r.ReadBytes($n)) }
    static [object] Value([IO.BinaryReader]$r,[uint32]$t){
        switch($t){ 0{ return $r.ReadByte() } 1{ return $r.ReadSByte() } 2{ return $r.ReadUInt16() } 3{ return $r.ReadInt16() } 4{ return $r.ReadUInt32() } 5{ return $r.ReadInt32() } 6{ return $r.ReadSingle() } 7{ return $r.ReadByte() } 8{ return [Gguf]::Str($r) }
            9{ $it=$r.ReadUInt32(); [long]$n=$r.ReadUInt64(); for($i=0;$i -lt $n;$i++){ $null=[Gguf]::Value($r,$it) }; return $n } 10{ return $r.ReadUInt64() } 11{ return $r.ReadInt64() } 12{ return $r.ReadDouble() } }
        throw "GGUF value type $t" }
    [byte[]] Read([long]$at,[long]$n){ $s=[IO.File]::OpenRead($this.File); try{ $s.Position=$at; $b=[byte[]]::new($n); $k=0; while($k -lt $n){ $k+=$s.Read($b,$k,$n-$k) }; return $b } finally { $s.Dispose() } }
    # Q4_0 rows (18 bytes a block of 32 inputs): [inputs, outputs, file offset of the first row]
    [object[]] Raw([string]$name,[long]$first,[long]$rows){ $ti=$this.Tensors[$name]; if($ti.Type -ne 2){ throw "$name is not Q4_0" }; [long]$In=$ti.Dims[0]; if($rows -lt 0){ $rows=$ti.Dims[1] }; [long]$each=$In/32*18; $at=$ti.At+$first*$each; return @($In,$rows,$at,$this.Read($at,$rows*$each)) }
    [double[]] Numbers([string]$name){ $ti=$this.Tensors[$name]; if($ti.Type -ne 30){ throw "$name is not BF16" }; [long]$n=1; foreach($d in $ti.Dims){ $n*=$d }; $b=$this.Read($ti.At,2*$n); $o=[double[]]::new($n)
        for($i=0;$i -lt $n;$i++){ $o[$i]=[BitConverter]::Int32BitsToSingle(([int]$b[2*$i] -shl 16) -bor ([int]$b[2*$i+1] -shl 24)) }; return $o } }
class Numbers {
    static [int] Lane([int]$i){ return 64*($i -shr 6)+2*($i -band 31)+(($i -shr 5) -band 1) }
    static [byte[]] Lanes([long[]]$x){ $z=[int16[]]::new($x.Length); for($i=0;$i -lt $x.Length;$i++){ $z[[Numbers]::Lane($i)]=[int16]$x[$i] }; $b=[byte[]]::new(2*$z.Length); [Buffer]::BlockCopy($z,0,$b,0,$b.Length); return $b }
    static [double] LargestScale([byte[]]$d){ [int]$m=0; for([long]$i=0;$i -lt $d.Length;$i+=18){ $v=([int]$d[$i] -bor ([int]$d[$i+1] -shl 8)) -band 0x7FFF; if($v -gt $m){ $m=$v } }; return [double][BitConverter]::Int16BitsToHalf([int16]$m) }
    static [byte[]] Angles([int]$rowsN){ $b=[Collections.Generic.List[byte]]::new(); $row=[long[]]::new(64)
        $f=[double[]]::new(64); for($k=0;$k -lt 64;$k++){ $f[$k]=[Math]::Pow(1e6,-$k/64.0) }
        $all=[byte[]]::new($rowsN*256); for($r=0;$r -lt $rowsN;$r++){ foreach($s in 0,1){ for($k=0;$k -lt 64;$k++){ $a=$r*$f[$k]; $v=[Math]::Round(32768*($s ? [Math]::Sin($a) : [Math]::Cos($a))); $row[$k]=[long][Math]::Max(-32768,[Math]::Min(32767,$v)) }; [Array]::Copy([Numbers]::Lanes($row),0,$all,$r*256+128*$s,128) } }; return $all } }

$ref=Import-PowerShellDataFile -LiteralPath $Reference; $q4=[Gguf]::new($Gguf)
[int]$Dw=2048; [int]$Ln=28; [int]$KV=8; [int]$HD=128; [int]$FF=6144; [int]$EOS=151852; [int]$HeadRows=32769; [int]$Wt=4; [int]$ROOM=5888; [int]$KEPT=4992; [long]$FastBytes=7864320; $REV='d4cc8d8747278ddc5fc702d54ceb577c6a36e0cb'
[int]$Gk=1; [int]$TS=2; [int]$FastK=3; [int]$RC=4; [int]$PG=5; [int]$Rm=$ROOM
$given=[Space]::new(); $recs=[Space]::new(); $tens=[Space]::new(); $fast=[Space]::new(); $once=[Collections.Generic.List[object[]]]::new()
$lists=@(0..$Wt|ForEach-Object{ ,[Collections.Generic.List[object[]]]::new() }); $names=[Collections.Generic.List[string]]::new(); foreach($n in 'send','landed','tell','wait','mark','put','take','keep','clean','copyvectors'){ $names.Add($n) }
function Count-Routine([string]$n){ if(!$names.Contains($n)){ $names.Add($n) } }
function rec([int]$n){ $b=[byte[]]::new($n); $a=$recs.Room($n); for($i=0;$i -lt $args.Count;$i++){ $x=$args[$i]
        if($x -is [Place]){ $once.Add(@('put',[Place]::new($RC,$a+4*$i),$x)) } elseif($x -is [double] -or $x -is [single]){ [BitConverter]::GetBytes([single]$x).CopyTo($b,4*$i) } else { [BitConverter]::GetBytes([uint32]$x).CopyTo($b,4*$i) } }
    $recs.Parts.Add(@($a,$b)); [Place]::new($RC,$a) }
function call([int]$t,[string]$k){ Count-Routine $k; $lists[$t].Add([object[]](@($k)+$args)) }
$ev=[long[]]::new($Wt+1); $known=@{}
function tell([int]$t){ $ev[$t]++; $lists[$t].Add(@('tell',[Place]::new($PG,128*($t+1)),$ev[$t])); $ev[$t] }
function wait([int]$t,[int]$u,[long]$v){ $k="$t,$u"; if($t -ne $u -and (!$known.ContainsKey($k) -or $known[$k] -lt $v)){ $known[$k]=$v; $lists[$t].Add(@('wait',[Place]::new($PG,128*($u+1)),($v -band 0xffffffffL))) } }
function fr([long]$n){ [Place]::new($FastK,$fast.Room($n)) }
# As fr, and the room in fast memory stays taken, so that every copy of weights goes where it went without -Cached.
function near([long]$n,[bool]$move){ $p=fr $n; if($move){ [Place]::new($TS,$tens.Room($n)) }else{ $p } }
[bool]$nearRow=$Cached -ne ''; [bool]$nearBack=$Cached -eq 'RowAndBack'
function i16([int[]]$v){ $b=[byte[]]::new(2*$v.Length); for($i=0;$i -lt $v.Length;$i++){ [BitConverter]::GetBytes([int16]$v[$i]).CopyTo($b,2*$i) }; ,$b }

$prompt=[long[]]$ref.Prompt; [long]$top=($ref.Codes|Measure-Object -Maximum).Maximum; $codes=[long[]]($ref.Codes|ForEach-Object{ [long]$_+($top -lt 32768 ? $EOS+1 : 0) }); $vtop=[double[]]$ref.ValueTops
$song=[long[]]($prompt+$codes); $ids=$song[0..($Turns-1)]; $rows=[Collections.Generic.List[long]]::new(); foreach($p in ($prompt|Sort-Object -Unique)){ $rows.Add($p) }; for($i=0;$i -lt 32769;$i++){ $rows.Add($EOS+$i) }; $where=@{}; for($i=0;$i -lt $rows.Count;$i++){ $where[$rows[$i]]=$i }

# ---- fixed things
$angles=[Place]::new($Gk,$given.Data([Numbers]::Angles($Rm))); $ones=[Place]::new($Gk,$given.Data((i16 (@(32767)*$Dw))))
$one=rec 128 ([double]1.0); $count=rec 128 0; $add0=[Place]::new($Gk,$given.Data((i16 (@(-32768)*$Rm)))); $tk=[int[]]::new($Rm+8); for($i=0;$i -lt $Rm;$i++){ $tk[$i]=$where[$song[$i % $song.Length]] }; for($i=0;$i -lt 8;$i++){ $tk[$Rm+$i]=$where[[long]$EOS] }
$tb=[byte[]]::new(4*$tk.Length); [Buffer]::BlockCopy($tk,0,$tb,0,$tb.Length); $tokens=[Place]::new($Gk,$given.Data($tb))
$results=[Place]::new($TS,$tens.Room(8*$Rm)); $add=fr (2*$Rm); $once.Add(@('copyvectors',$add,$add0,(2*$Rm/128))); $token=fr 128; $now=fr 256; $best=fr 128
$x=fr (4*$Dw); $y=fr (4*($HeadRows+511)); $g=fr (4*$FF); $bb=near $FF $nearRow; $sums=near ($FF/16+256) $nearRow; $scr=fr (2*$FF); $f=@(0..4|ForEach-Object{ fr 128 }); $qb=near $Dw $nearBack; $kb=fr ($KV*$HD); $vb=fr ($KV*$HD)
$fq,$sq,$fk,$sk,$fv,$sv=0..5|ForEach-Object{ fr (128*$Wt) }
$sc=@(1..$Wt|ForEach-Object{ fr (8*$Rm) }); $sh=@(1..$Wt|ForEach-Object{ near (2*$Rm) $nearBack }); $fs=@(1..$Wt|ForEach-Object{ fr 128 }); $hs=@(1..$Wt|ForEach-Object{ fr (2*$Rm) })
$step=rec 128 2 ($Rm*128) $count; $steps=rec 128 2 ($Rm*2) $count; [long]$ring0=[long]([Math]::Floor(($fast.Top+127)/128))*128; [long]$RING=$FastBytes-$ring0
$scores=[Collections.Generic.List[object]]::new(); for($w=0;$w -lt $Wt;$w++){ foreach($h in 0,1){ $scores.Add((rec 128 $count $sq.At(128*$w+8*$h) (4*$Rm))) } }
$add2=@(0..($Wt-1)|ForEach-Object{ rec 128 $count $fs[$_].At(8) $Rm $fs[$_] ([double]256.0) })

# ---- weights: raw rows as the file has them; the phone makes panels of them in the same place
$raw=[Collections.Generic.List[object]]::new(); [long]$script:rawtop=0; $chunks=[Collections.Generic.List[hashtable]]::new(); [long]$script:ringat=0
$rawscratch=[Place]::new($TS,$tens.Room(32*192*18+256)); Count-Routine 'panelrows'
function matrix([string]$n,[long]$first=0,[long]$count_=-1){       # -> place of the first group in the weights, bytes a group, 2^e, sets
    $In,$Om,$at,$d=$q4.Raw($n,$first,$count_); [long]$B=$In/32; [long]$G_=[Math]::Ceiling($Om/64)*2; $s=[Numbers]::LargestScale($d); [int]$e=[Math]::Max([Math]::Ceiling([Math]::Log2($s))-14,-24)
    $a=$script:rawtop; [long]$padRows=$G_*32-$Om; $pad=[byte[]]::new($padRows*$B*18); for($i=0;$i -lt $pad.Length;$i+=18){ for($j=2;$j -lt 18;$j++){ $pad[$i+$j]=0x88 } }
    $raw.Add(@($n,$d,$pad,$at)); [long]$each=32*$B*18; $script:rawtop+=$G_*$each
    $r=rec 1792 ($B/2) (18*$B) (25+$e)
    for($i=0;$i -lt $G_;$i++){ $p=[Place]::Raw($a+$i*$each); $once.Add(@('copyvectors',$rawscratch,$p,($each/128))); $once.Add(@('panelrows',$rawscratch,$p,$r)); $once.Add(@('clean',$p,($each/32))) }
    ,@($a,$each,[Math]::Pow(2.0,$e),($B/4)) }
$nrec=@{}
function use([int]$w,$a,[long]$each,[long]$first,[long]$pairs,$frm,$to,[long]$sets,[long]$most){   # thread w (0..3): y = W b for pairs of groups, by chunks through fast memory
    for([long]$p=$first;$p -lt $first+$pairs;$p+=$most){ [long]$n=[Math]::Min($most,$first+$pairs-$p); [long]$size=$n*2*$each
        if($script:ringat+$size -gt $RING){ $script:ringat=0 }
        $c=$chunks.Count; $chunks.Add(@{ at=$script:ringat; size=$size; frm=$a+$p*2*$each; w=$w }); $slot=[Place]::new($FastK,$ring0+$script:ringat); $script:ringat+=[long]([Math]::Floor(($size+127)/128))*128
        wait ($w+1) 0 ($c+1); $k="$n,$sets"; if(!$nrec.ContainsKey($k)){ $nrec[$k]=rec 128 $n $sets $sums }; call ($w+1) 'nibblerow' $slot $frm $nrec[$k] $to.At($p*256); $chunks[$c].ev=tell ($w+1) } }
function everyone([int]$t){ for($u=1;$u -le $Wt;$u++){ if($u -ne $t){ wait $t $u $ev[$u] } } }
function norm([string]$n){ $w=$q4.Numbers($n); $m=0.0; foreach($v in $w){ $m=[Math]::Max($m,[Math]::Abs($v)) }; $u=$m/32767; $q=[long[]]::new($w.Length); for($i=0;$i -lt $w.Length;$i++){ $q[$i]=[long][Math]::Round($w[$i]/$u) }; [Place]::new($Gk,$given.Data([Numbers]::Lanes($q))); $u }
function mark([int]$k){ for($t=1;$t -le $Wt;$t++){ $lists[$t].Add(@('mark',(8*$k))) } }
function matmul($mats,$frm){                            # mats: (matrix, pairs, to, most pairs in a chunk); the threads take turns, so that chunks come in the order of their use
    $seq=@(0..($Wt-1)|ForEach-Object{ ,[Collections.Generic.List[object]]::new() })
    foreach($m in $mats){ $mx=$m[0]; [long]$n=$m[1]; $to=$m[2]; [long]$most=$m[3]
        for($w=0;$w -lt $Wt;$w++){ [long]$st=[Math]::Floor($w*$n/$Wt); [long]$en=[Math]::Floor(($w+1)*$n/$Wt); for([long]$s=$st;$s -lt $en;$s+=$most){ $seq[$w].Add(@($mx[0],$mx[1],$s,[Math]::Min($most,$en-$s),$frm,$to,$mx[3],$most)) } } }
    $longest=($seq|ForEach-Object{ $_.Count }|Measure-Object -Maximum).Maximum
    for($k=0;$k -lt $longest;$k++){ for($w=0;$w -lt $Wt;$w++){ if($k -lt $seq[$w].Count){ $q=$seq[$w][$k]; use $w $q[0] $q[1] $q[2] $q[3] $q[4] $q[5] $q[6] $q[7] } } } }
mark 0; call 1 'take' $token $tokens $count; call 1 'halfrow' $x ([Place]::Raw('table')) $token ($Dw/64); call 1 'next' $count $add $angles $now
$KVAT=[Collections.Generic.List[object]]::new(); $gateTable=[RowKernels]::GateTable()
for($l=0;$l -lt $Ln;$l++){ $Tn={ param($n) "model.layers.$l.$n.weight" }
    $keys,$vals,$mk,$mv=@(128,128,2,2)|ForEach-Object{ [Place]::new($TS,$tens.Room($KV*$Rm*$_)) }; $KVAT.Add(@($keys.Offset,$vals.Offset,$mk.Offset,$mv.Offset))
    $w0,$u=norm (& $Tn 'input_layernorm'); call 1 'rownorm' $x $bb (rec 384 ($Dw/64) $sums $scr $f[0] $u) $w0; $null=tell 1; $Qm=matrix (& $Tn 'self_attn.q_proj'); $Kw=matrix (& $Tn 'self_attn.k_proj'); $Vw=matrix (& $Tn 'self_attn.v_proj')
    for($t=2;$t -le $Wt;$t++){ wait $t 1 $ev[1] }
    matmul @(@($Qm,32,$y,8),@($Kw,16,$g,4),@($Vw,16,$g.At(4*$KV*$HD),4)) $bb
    $wq,$uq=norm (& $Tn 'self_attn.q_norm'); $wk,$Uk0=norm (& $Tn 'self_attn.k_norm'); $Uk=[Math]::Sqrt(128)*$Uk0/127; $Uv=$vtop[$l]/127/32767; $kk=rec 128 (1/$Uk); $vv=rec 128 (1/$Uv)
    for($w=0;$w -lt $Wt;$w++){ $t=$w+1; $o=128*$w
        call $t 'query' $y.At($w*4*$HD*4) $qb.At($w*4*$HD) (rec 384 4 $now $fq.At($o) $sq.At($o) ([double]($uq*65536/[Math]::Log(2)/[Math]::Sqrt(128)*$Uk))) $wq
        call $t 'key' $g.At($w*2*$HD*4) $kb.At($w*2*$HD) (rec 384 2 $now $fk.At($o) $sk.At($o) ([double]$Uk0)) $wk
        call $t 'value' $g.At(4*$KV*$HD+$w*2*$HD*4) $vb.At($w*2*$HD) (rec 384 2 $now $fv.At($o) $sv.At($o) ([double]$Vw[2])) 0
        call $t 'keepkeys' $kb.At($w*2*$HD) $keys.At(2*$w*$Rm*128) $step; call $t 'keepvalues' $vb.At($w*2*$HD) $vals.At(2*$w*$Rm*128) $step; call $t 'keepscales' $fk.At($o) $mk.At(4*$w*$Rm) $steps $kk $one; call $t 'keepscales' $fv.At($o) $mv.At(4*$w*$Rm) $steps $vv $f[0]
        call $t 'fetchkept' $keys.At(2*$w*$Rm*128) $count
        foreach($h in 0,1){ $H_=2*$w+$h; call $t 'scores' $keys.At($H_*$Rm*128) $qb.At(2*$H_*$HD) $scores[$H_] $sc[$w]; call $t 'fetchkept' $vals.At($H_*$Rm*128) $count
            foreach($z in 0,1){ call $t 'shares' $sc[$w].At(4*$Rm*$z) $sh[$w].At($Rm*$z) (rec 384 $count $mk.At($H_*$Rm*2) $mv.At($H_*$Rm*2) $add $hs[$w] $fq.At($o+4*(2*$h+$z)) ([double]1.0) $fs[$w].At(4*$z) ([double]1.0) $fs[$w].At(8+4*$z)) 0 }
            if($h -eq 0){ call $t 'fetchkept' $keys.At(($H_+1)*$Rm*128) $count }
            call $t 'sum' $vals.At($H_*$Rm*128) $sh[$w] $add2[$w] $y.At(8*$H_*$HD) }
        $null=tell $t }
    everyone 1; call 1 'rowbytes' $y $bb (rec 384 ($Dw/64) $sums $scr $f[1] ([double]($Uv/256/32767))) $ones; $null=tell 1; $Om=matrix (& $Tn 'self_attn.o_proj')
    for($t=2;$t -le $Wt;$t++){ wait $t 1 $ev[1] }
    matmul @(,@($Om,32,$y,8)) $bb; $ar=rec 128 ($Dw/64/$Wt) $f[1] $one ([double]($Om[2]*16384))
    for($w=0;$w -lt $Wt;$w++){ call ($w+1) 'add' $x.At($Dw*$w) $y.At($Dw*$w) $ar; $null=tell ($w+1) }
    everyone 1; $w2,$u=norm (& $Tn 'post_attention_layernorm'); call 1 'rownorm' $x $bb (rec 384 ($Dw/64) $sums $scr $f[2] $u) $w2; $null=tell 1; $Ga=matrix (& $Tn 'mlp.gate_proj'); $Up=matrix (& $Tn 'mlp.up_proj')
    for($t=2;$t -le $Wt;$t++){ wait $t 1 $ev[1] }
    matmul @(@($Ga,96,$g,8),@($Up,96,$y,8)) $bb; everyone 1; $gr=rec 640 ($FF/64) $sums $scr $f[3] ([double]$Up[2]) ([double]($Ga[2]*512)) $f[2]; $recs.Parts.Add(@(($gr.Offset+384),$gateTable)); call 1 'gate' $g $bb $gr $y; $null=tell 1; $Dn=matrix (& $Tn 'mlp.down_proj')
    for($t=2;$t -le $Wt;$t++){ wait $t 1 $ev[1] }
    matmul @(,@($Dn,32,$y,3)) $bb; $ar=rec 128 ($Dw/64/$Wt) $f[3] $f[2] ([double]($Dn[2]*16384))
    for($w=0;$w -lt $Wt;$w++){ call ($w+1) 'add' $x.At($Dw*$w) $y.At($Dw*$w) $ar; $null=tell ($w+1) }
    everyone 1; mark ($l+1); Write-Host "layer $l" }
$w0,$u=norm 'model.norm.weight'; call 1 'rownorm' $x $bb (rec 384 ($Dw/64) $sums $scr $f[4] $u) $w0; $null=tell 1; $Head=matrix 'lm_head.weight' $EOS $HeadRows
for($t=2;$t -le $Wt;$t++){ wait $t 1 $ev[1] }
matmul @(,@($Head,513,$y,8)) $bb
for($t=1;$t -le $Wt;$t++){ $null=tell $t }
everyone 1; call 1 'largest' $y 513 $best $scr; call 1 'keep' $results $best $count $y; $null=tell 1; mark ($Ln+1)
for($t=2;$t -le $Wt;$t++){ wait $t 1 $ev[1] }                   # nobody goes on to the next turn before this one is over

# ---- the copying thread: two copies on their way at once
[long]$CountAll=[Math]::Max(($ev|Measure-Object -Maximum).Maximum,$chunks.Count)+2; foreach($k in @($known.Keys)){ if($k.StartsWith('0,')){ $known.Remove($k) } }
for($c=0;$c -lt $chunks.Count;$c++){ $q=$chunks[$c]; $need=@{}
    for($d=0;$d -lt $chunks.Count;$d++){ $o=$chunks[$d]; if($d -ne $c -and $o.at -lt $q.at+$q.size -and $q.at -lt $o.at+$o.size){ $v=$d -lt $c ? $o.ev : $o.ev-$CountAll; $t=$o.w+1; if(!$need.ContainsKey($t) -or $need[$t] -lt $v){ $need[$t]=$v } } }
    foreach($t in ($need.Keys|Sort-Object)){ wait 0 $t $need[$t] }
    $lists[0].Add(@('send',[Place]::Desc($c),[Place]::new($FastK,$ring0+$q.at),[Place]::Raw($q.frm),$q.size,[Place]::Desc((($c-1)+$chunks.Count) % $chunks.Count)))
    if($c){ $lists[0].Add(@('landed',[Place]::Desc($c-1))); $ev[0]++; $lists[0].Add(@('tell',[Place]::new($PG,128),$ev[0])) } }
$lists[0].Add(@('landed',[Place]::Desc($chunks.Count-1))); $ev[0]++; $lists[0].Add(@('tell',[Place]::new($PG,128),$ev[0]))

# ---- the file: tables, records, lists, raw weights, table rows
$zeros=[Place]::new($Gk,$given.Data([byte[]]::new(2*$KEPT))); $some=[Place]::new($Gk,$given.Data((i16 (@(12000)*$KEPT)))); $more=[Collections.Generic.List[object[]]]::new(); $more.Add(@('put',$count,$KEPT)); $more.Add(@('copyvectors',$add,$zeros,(2*$KEPT/128)))
for($l=0;$l -lt $Ln;$l++){ $k_,$v_,$mk_,$mv_=$KVAT[$l]
    for($h=0;$h -lt $KV;$h++){ $j=0; foreach($base in $k_,$v_){ $more.Add(@('copyvectors',[Place]::new($TS,$base+$h*$Rm*128),[Place]::Raw([long][Math]::Floor(((($l*2+$j)*8+$h)*1500032)/128)*128),$KEPT)); $j++ }
        $more.Add(@('copyvectors',[Place]::new($TS,$mk_+$h*$Rm*2),$some,(2*$KEPT/128))); $more.Add(@('copyvectors',[Place]::new($TS,$mv_+$h*$Rm*2),$some,(2*$KEPT/128))) } }
$recimg=$recs.Image(); $ra=$given.Data($recimg); $pre=[Collections.Generic.List[object[]]]::new(); for([long]$a=0;$a -lt $recimg.Length;$a+=65536){ $pre.Add(@('copyvectors',[Place]::new($RC,$a),[Place]::new($Gk,$ra+$a),[long][Math]::Floor(([Math]::Min(65536,$recimg.Length-$a)+127)/128))) }
$pre.AddRange($once); $once=$pre; $plain=$once.Count; $once.AddRange($more); $all=@(,$once)+$lists; $index=@{}; for($i=0;$i -lt $names.Count;$i++){ $index[$names[$i]]=$i }
[long]$DESC=8192; [long]$TICKS=$DESC+128*$chunks.Count; $LAT=@($all|ForEach-Object{ $given.Room(32*$_.Count) }); [long]$FrontBytes=[long]([Math]::Floor(($given.Top+4095)/4096))*4096; [long]$TAB=$FrontBytes+$script:rawtop; [long]$WB=$TAB+4096*$rows.Count
function Resolve-Place([Place]$p){ switch($p.Sym){ 'raw'{ return ($p.Given -eq 'table') ? $TAB : $FrontBytes+[long]$p.Given } 'desc'{ return $DESC+128*[long]$p.Given } default{ return $p.Offset } } }
for($n=0;$n -lt $all.Count;$n++){ $q=$all[$n]; $b=[byte[]]::new(32*$q.Count)
    for($i=0;$i -lt $q.Count;$i++){ $s=$q[$i]; [uint32]$flags=0; [BitConverter]::GetBytes([uint32]$index[$s[0]]).CopyTo($b,32*$i+4)
        for($j=1;$j -lt $s.Count;$j++){ $v=$s[$j]; if($v -is [array]){ throw "step $($s[0]) arg $j is $($v.Count) things: $($v -join "|")" }; if($v -is [Place]){ $flags=$flags -bor ([uint32]$v.Region -shl (3*($j-1))); $v=Resolve-Place $v }; [BitConverter]::GetBytes([uint32]([long]$v -band 0xffffffffL)).CopyTo($b,32*$i+8+4*($j-1)) }
        [BitConverter]::GetBytes($flags).CopyTo($b,32*$i) }
    $given.Parts.Add(@($LAT[$n],$b)) }
$null=New-Item -ItemType Directory -Force $Out; $pieces=[Collections.Generic.List[long[]]]::new()
function piece([long]$frm,[long]$n){ if($pieces.Count -and $frm -ge 0 -and $pieces[-1][0] -ge 0 -and $pieces[-1][0]+$pieces[-1][1] -eq $frm){ $pieces[-1][1]+=$n } else { $pieces.Add([long[]]@($frm,$n)) } }
$o=[IO.File]::Create("$Out/weights.bin"); try{
    $front=$given.Image(); $o.Write($front,0,$front.Length); if($o.Position -ne $FrontBytes){ throw "the front is $($o.Position) bytes, $FrontBytes planned" }
    foreach($m in $raw){ $n,$d,$pad,$at=$m; $o.Write($d,0,$d.Length); piece $at $d.Length; if($pad.Length){ $o.Write($pad,0,$pad.Length); piece -1 $pad.Length } }
    $e=$q4.Tensors['model.embed_tokens.weight']; $block=$q4.Read($e.At+4096*$EOS,4096*32769)
    foreach($r in $rows){ if($r -ge $EOS){ $o.Write($block,4096*($r-$EOS),4096) } else { $b=$q4.Read($e.At+4096*$r,4096); $o.Write($b,0,4096) }; piece ($e.At+4096*$r) 4096 }
    if($o.Position -ne $WB){ throw "weights.bin is $($o.Position) bytes, $WB planned" } } finally { $o.Dispose() }
$hash=[Security.Cryptography.IncrementalHash]::CreateHash('SHA256'); $s=[IO.File]::OpenRead("$Out/weights.bin"); try{ $s.Position=$FrontBytes; $buf=[byte[]]::new(1 -shl 24); while(($k=$s.Read($buf,0,$buf.Length)) -gt 0){ $hash.AppendData($buf,0,$k) } } finally { $s.Dispose() }
[pscustomobject][ordered]@{ Url="https://huggingface.co/audio-cpp/Yue2-3B-GGUF/resolve/$REV/yue2-3b-q4_0.gguf"; Bytes=$WB-$FrontBytes; Sha256=[Convert]::ToHexString($hash.GetHashAndReset()).ToLower(); Pieces=@($pieces|ForEach-Object{ ,@($_[0],$_[1]) }) }|Export-Clixml -Depth 4 -LiteralPath "$Out/pieces.clixml"
$program=[pscustomobject][ordered]@{ Kv=@($KVAT|ForEach-Object{ ,@($_) }); Routines=@($names); Once=[pscustomobject]@{ At=$LAT[0]; Steps=$plain }; KeptSteps=$once.Count; KeptFrom=$KEPT; Room=$ROOM
    Lists=@(for($i=1;$i -lt $all.Count;$i++){ [pscustomobject]@{ At=$LAT[$i]; Steps=$all[$i].Count } }); Count=$CountAll; Turns=$Turns; Weights=$WB; Front=$FrontBytes; Tensors=[long]([Math]::Floor(($tens.Top+4095)/4096))*4096; Results=$results.Offset
    Records=$recimg.Length; Fast=$ring0+$RING; Ticks=$TICKS; Desc=$DESC; Chunks=$chunks.Count; Marks=$Ln+2; Prompt=$prompt.Length; Ids=@($ids); F4=0 }
$program|Export-Clixml -Depth 4 -LiteralPath "$Out/program.clixml"
"{0} chunks, {1} pieces, weights {2:N1} MB, front {3:N1} MB, steps {4}, once {5}" -f $chunks.Count,$pieces.Count,($script:rawtop/1e6),($FrontBytes/1e6),(($lists|ForEach-Object{ $_.Count }) -join ' '),$once.Count
