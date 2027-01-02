# The kernels of the one-layer test: PSC's, and four small ones made from PSC's own. Dot-source after PSC's Kernels, Layouts, Norms and Matrix.
# LayerNorm for wide rows: 512 = 1, so a value may stand 64 spreads out (PSC's stops at 32). RmsNorm: the same without taking the mean off.
function Get-WideNorm([string]$Name){ return Edit-LayerNorm ([VectorKernels]::LayerNorm($Name)) $false }
function Get-RmsNorm([string]$Name){ return Edit-LayerNorm ([VectorKernels]::LayerNorm($Name)) $true }
function Edit-LayerNorm([hashtable[]]$Steps,[bool]$Rms){ [int]$found=0
    for([int]$n=1;$n -lt $Steps.Length;$n++){ $a=$Steps[$n]
        if(!$Rms -and $a.Op -eq 'hi' -and $a.x -eq 24 -and $a.i -eq 0x4480 -and $Steps[$n-1].Op -eq 'lo' -and $Steps[$n-1].i -eq 0){ $a.i=0x4400; $found++ }
        if($Rms -and $a.Op -eq 'sfmpy' -and $a.d -in 18,19 -and $a.s -eq $a.d -and $a.t -eq 28){ $Steps[$n]=@{Op='sfsub';d=$a.d;s=$a.d;t=$a.d}; $found++ } }
    if($found -ne 2){ throw "LayerNorm is not the one this was made from ($found)." }; return $Steps }
# JoinPlanes for weights of one byte: four planes, y = (A + B) ratio. r0 = planes, r1 = y, r2 = record: 0 blocks, 4 bytes between planes, 8 and 12 bytes between blocks; 128 the ratios, Q15
function Get-JoinBytes([string]$Name){
    $k=[StepList]::new($Name); $k.Imm(6,0x80008000L); $k.R2('vsplat',31,6); $k.Load('vload',30,2,128); $k.Load('load',10,2,0); $k.Load('load',11,2,4); $k.Load('load',12,2,8); $k.Load('load',13,2,12); $k.I('addi',12,12,-2048); $k.I('addi',13,13,-2048)
    $k.I('addi',3,0,0); foreach($p in 0..2){ $k.R3('add',4+$p,3+$p,11) }; $k.Imm(9,4); $k.Loop(1,10,'block'); $k.Loop(0,9,'four')
    foreach($q in 0..3){ foreach($p in 0..3){ $k.Load('vload',4*$q+$p,3+$p,128*$q) } }
    foreach($q in 0..3){ [int]$v=4*$q; $k.R3('vshuffo-b',$v,$v,$v+1); $k.R3('vshuffe-b',$v+2,$v+2,$v+3); $k.R3('vxor',$v,$v,31); $k.R3('vadd-h-sat',$v,$v,$v+2); $k.R3('vmpy-h-rnd-sat',$v,$v,30); $k.R3('vxor',$v,$v,31); $k.Store('vstore',$v,1,128*$q) }
    foreach($p in 0..3){ $k.I('addi',3+$p,3+$p,512) }; $k.I('addi',1,1,512); $k.Op('endloop0'); foreach($p in 0..3){ $k.R3('add',3+$p,3+$p,12) }; $k.R3('add',1,1,13); $k.Op('endloop1'); $k.Op('return'); return $k.Steps.ToArray() }
# Position by turning: channels 0 to 63 are the first halves of the pairs, 64 to 127 the second. r0 = x, four blocks a tile, turned in place; r1 = cosines, then sines, signed Q15, laid out as x; r2 = tiles
function Get-Rotate([string]$Name){
    $k=[StepList]::new($Name); $k.Imm(6,0x80008000L); $k.R2('vsplat',31,6); $k.Imm(9,4096); $k.Imm(8,8); $k.R3('add',3,0,9); $k.R3('add',4,1,9); $k.Loop(1,2,'tile'); $k.Loop(0,8,'four')
    foreach($q in 0..3){ $k.Load('vload',6*$q,0,128*$q); $k.Load('vload',6*$q+1,3,128*$q); $k.Load('vload',6*$q+2,1,128*$q); $k.Load('vload',6*$q+3,4,128*$q) }
    foreach($q in 0..3){ [int]$v=6*$q; $k.R3('vxor',$v,$v,31); $k.R3('vxor',$v+1,$v+1,31); $k.R3('vmpy-h-rnd-sat',$v+4,$v,$v+2); $k.R3('vmpy-h-rnd-sat',$v+5,$v+1,$v+3); $k.R3('vmpy-h-rnd-sat',$v,$v,$v+3); $k.R3('vmpy-h-rnd-sat',$v+1,$v+1,$v+2)
        $k.R3('vsub-h',$v+4,$v+4,$v+5); $k.R3('vadd-h-sat',$v,$v,$v+1); $k.R3('vxor',$v+4,$v+4,31); $k.R3('vxor',$v,$v,31); $k.Store('vstore',$v+4,0,128*$q); $k.Store('vstore',$v,3,128*$q) }
    foreach($r in 0,1,3,4){ $k.I('addi',$r,$r,512) }; $k.Op('endloop0'); foreach($r in 0,1,3,4){ $k.R3('add',$r,$r,9) }; $k.Op('endloop1'); $k.Op('return'); return $k.Steps.ToArray() }
# A matrix kernel for 16-bit data by 8-bit weights: PSC's builder, one plane of weights, four planes out. Spec: input blocks:groups:halves:bytes between planes:line:taps...
function Get-ByteMatrix([Reflection.Assembly]$Library,[string]$Spec){ $f=$Spec.Split(':'); $k=[MatrixNumbers]::Kernel($Library,$f[0],$f[1],([HexagonTap]::Line($f[5],$f[6],$f[7])),$f[3],$f[2]); $k.Sums=[HexagonSum[]]@($k.Sums[0]); return $k }
function Get-VectorKernel([string]$Name){
    switch -Regex -CaseSensitive ($Name){
        '^fill$'{ return [LayoutKernels]::Fill($Name) }  '^zeros$'{ return [LayoutKernels]::Zeros($Name) }  '^joinscale$'{ return [MatrixKernels]::JoinPlanes($Name,$true) }  '^(liveweights|livetables|sharenumbers)$'{ return [MatrixKernels]::$Name($Name) }
        '^copyvectors$'{ $c=[StepList]::new($Name); $c.Loop(0,2,'v'); $c.Load('vload',0,1,0); $c.Store('vstore',0,0,0); $c.I('addi',1,1,128); $c.I('addi',0,0,128); $c.Op('endloop0'); $c.Op('return'); return $c.Steps.ToArray() }
        '^(transpose|geluscaled|scaleadd)$'{ return [VectorKernels]::$Name($Name) }  '^partadd$'{ return [VectorKernels]::ScaleAdd($Name,$true) }  '^softmaxdown(\d)$'{ return [VectorKernels]::SoftmaxDown($Name,[int]$Matches[1]) }
        '^widenorm$'{ return Get-WideNorm $Name }  '^rmsnorm$'{ return Get-RmsNorm $Name }  '^joinbytes$'{ return Get-JoinBytes $Name }  '^rotate$'{ return Get-Rotate $Name } }
    throw "No kernel is called $Name." }
function Get-Kernel([string]$Name,[string]$Spec){
    if($Spec){ return ,[HexagonMatrixBuilder]::Build($script:Hexagon,$Name,($Name[0] -eq 'b' ? (Get-ByteMatrix ([HexagonStep].Assembly) $Spec) : [MatrixNumbers]::Kernel([HexagonStep].Assembly,$Spec.Split(':')[0],1,[HexagonTap]::Line(1,1,0),$Spec.Split(':')[3],2))) }
    ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]](Get-VectorKernel $Name)),[HexagonPacketOptions]::Create(4,15,$true)) }
