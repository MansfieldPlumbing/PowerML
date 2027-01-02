class Yue2Gguf { [string]$File; [hashtable]$Tensors=@{}
    Yue2Gguf([string]$path){ $this.File=$path; $s=[IO.File]::OpenRead($path); $r=[IO.BinaryReader]::new($s)
        if($r.ReadUInt32() -ne 0x46554747){ throw "$path is not a GGUF file" }; $null=$r.ReadUInt32(); [long]$nt=$r.ReadUInt64(); [long]$nk=$r.ReadUInt64(); [long]$align=32
        for($i=0;$i -lt $nk;$i++){ $k=[Yue2Gguf]::Str($r); $v=[Yue2Gguf]::Value($r,$r.ReadUInt32()); if($k -eq 'general.alignment'){ $align=$v } }
        $infos=[Collections.Generic.List[object]]::new()
        for($i=0;$i -lt $nt;$i++){ $n=[Yue2Gguf]::Str($r); $d=$r.ReadUInt32(); $dims=[long[]]::new($d); for($j=0;$j -lt $d;$j++){ $dims[$j]=$r.ReadUInt64() }; $type=$r.ReadUInt32(); $off=$r.ReadUInt64(); $infos.Add(@($n,$dims,$type,$off)) }
        [long]$start=[long]([Math]::Ceiling($s.Position/$align))*$align; $s.Dispose()
        foreach($x in $infos){ $this.Tensors[([string]$x[0]).Replace('model_weights/','')]=@{ Dims=[long[]]$x[1]; Type=[int]$x[2]; At=$start+[long]$x[3] } } }
    static [string] Str([IO.BinaryReader]$r){ $n=[int]$r.ReadUInt64(); return [Text.Encoding]::UTF8.GetString($r.ReadBytes($n)) }
    static [object] Value([IO.BinaryReader]$r,[uint32]$t){
        switch($t){ 0{ return $r.ReadByte() } 1{ return $r.ReadSByte() } 2{ return $r.ReadUInt16() } 3{ return $r.ReadInt16() } 4{ return $r.ReadUInt32() } 5{ return $r.ReadInt32() } 6{ return $r.ReadSingle() } 7{ return $r.ReadByte() } 8{ return [Yue2Gguf]::Str($r) }
            9{ $it=$r.ReadUInt32(); [long]$n=$r.ReadUInt64(); for($i=0;$i -lt $n;$i++){ $null=[Yue2Gguf]::Value($r,$it) }; return $n } 10{ return $r.ReadUInt64() } 11{ return $r.ReadInt64() } 12{ return $r.ReadDouble() } }
        throw "GGUF value type $t" }
    [byte[]] Read([long]$at,[long]$n){ $s=[IO.File]::OpenRead($this.File); try{ $s.Position=$at; $b=[byte[]]::new($n); $k=0; while($k -lt $n){ $k+=$s.Read($b,$k,$n-$k) }; return $b } finally { $s.Dispose() } }
    # Q4_0 rows (18 bytes a block of 32 inputs): [inputs, outputs, file offset of the first row]
    [object[]] Raw([string]$name,[long]$first,[long]$rows){ $ti=$this.Tensors[$name]; if($ti.Type -ne 2){ throw "$name is not Q4_0" }; [long]$In=$ti.Dims[0]; if($rows -lt 0){ $rows=$ti.Dims[1] }; [long]$each=$In/32*18; $at=$ti.At+$first*$each; return @($In,$rows,$at,$this.Read($at,$rows*$each)) }
    [double[]] Numbers([string]$name){ $ti=$this.Tensors[$name]; if($ti.Type -ne 30){ throw "$name is not BF16" }; [long]$n=1; foreach($d in $ti.Dims){ $n*=$d }; $b=$this.Read($ti.At,2*$n); $o=[double[]]::new($n)
        for($i=0;$i -lt $n;$i++){ $o[$i]=[BitConverter]::Int32BitsToSingle(([int]$b[2*$i] -shl 16) -bor ([int]$b[2*$i+1] -shl 24)) }; return $o } }
