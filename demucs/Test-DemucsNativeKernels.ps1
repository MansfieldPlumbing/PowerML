#requires -Version 7.7
<#
.SYNOPSIS
Checks PSC emission and, with an explicitly selected device owner, Demucs native kernels.
.DESCRIPTION
Uses the pinned model weights and the existing CPU implementation as the reference. Host mode
checks deterministic shader emission. Device mode compares every output against the existing
90 dB gate. No default device is selected. FullShape tests the first layers at model dimensions.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Weights,
    [Parameter(Mandatory)][string]$PscPath,
    [Parameter(Mandatory)][string[]]$ComputeAssembly,
    [object]$DeviceOwner,
    [long]$AdapterLuid,
    [string]$Layer,
    [switch]$FullShape
)
$ErrorActionPreference='Stop'
if((Get-FileHash -LiteralPath $Weights -Algorithm SHA256).Hash -ne 'D2A1745F0744721F6B8CA5BF469B67C651EA5ED1B52998CAB033B2158609D411'){
    throw 'The weights do not match the pinned Demucs model'
}
if('DemucsModel' -as [type]){throw 'Run the kernel test in a fresh PowerShell process'}
if($null -ne $DeviceOwner){
    if($DeviceOwner.GetType().Name -cne 'PscD3D12Device' -or !$PSBoundParameters.ContainsKey('AdapterLuid')){
        throw 'Pass an explicitly selected PscD3D12Device and its LUID'
    }
    $identity=[PscD3D12Adapters]::SelectLuid([PscD3D12Adapters]::List(),$AdapterLuid)
    $scratch=[PscD3D12Native]::Memory(8)
    try{
        $address=$DeviceOwner.DeviceAddress()
        $null=[PscD3D12Native]::AdapterLuid([PscD3D12Native]::Slot($address,43),$address,$scratch)
        if([Runtime.InteropServices.Marshal]::ReadInt64($scratch) -ne $AdapterLuid){throw 'The device uses a different adapter'}
    }finally{[Runtime.InteropServices.Marshal]::FreeHGlobal($scratch)}
}
$references=@(foreach($path in $ComputeAssembly){(Resolve-Path -LiteralPath $path).Path})
foreach($path in $references){$null=[Reflection.Assembly]::LoadFrom($path)}
$folder=Join-Path ([IO.Path]::GetTempPath()) ('powerml-kernels-'+[Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($folder)
$native=$null
try{
    # The CPU build uses the same width conversion as Build-Demucs.ps1.
    $source=(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Demucs.ps1') -Raw).Replace('Vector512','Vector256')
    $sourcePath=Join-Path $folder 'Demucs.ps1'
    [IO.File]::WriteAllText($sourcePath,$source)
    $classes=[regex]::Matches($source,'(?m)^class (\w+)').ForEach({$_.Groups[1].Value})
    $dll=Join-Path $folder 'Demucs.dll'
    & $PscPath -Mode Compile -SourcePath $sourcePath -ClassName DemucsSong -ClassNames $classes `
        -ContractReferences $references -OutputPath $dll -Deterministic | Out-Null
    $null=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dll))
    $raw=[IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Weights).Path)
    $model=[DemucsModel]::Open($raw,1)
    if($null -ne $DeviceOwner){$native=[DemucsNative]::Open($DeviceOwner.DeviceAddress())}
    $cases=@(
        @{Name='encoder.0.conv'; Rows=if($FullShape){2048}else{8}; Cols=if($FullShape){336}else{13}; In=4; Out=48; KR=8; KC=1; RS=4; CS=1; RP=2; CP=0; RD=1; CD=1},
        @{Name='tencoder.0.conv'; Rows=1; Cols=if($FullShape){343980}else{50}; In=2; Out=48; KR=1; KC=8; RS=1; CS=4; RP=0; CP=2; RD=1; CD=1}
    )
    if(!$FullShape){
        $cases+=@(
            @{Name='encoder.0.conv'; Rows=68; Cols=129; In=4; Out=48; KR=8; KC=1; RS=4; CS=1; RP=2; CP=0; RD=1; CD=1},
            @{Name='tencoder.0.conv'; Rows=1; Cols=8197; In=2; Out=48; KR=1; KC=8; RS=1; CS=4; RP=0; CP=2; RD=1; CD=1},
            @{Name='encoder.0.dconv.layers.0.0'; Rows=2; Cols=13; In=48; Out=6; KR=1; KC=3; RS=1; CS=1; RP=0; CP=1; RD=1; CD=1},
            @{Name='encoder.0.dconv.layers.1.0'; Rows=2; Cols=13; In=48; Out=6; KR=1; KC=3; RS=1; CS=1; RP=0; CP=2; RD=1; CD=2},
            @{Name='decoder.3.rewrite'; Rows=2; Cols=9; In=48; Out=96; KR=3; KC=3; RS=1; CS=1; RP=1; CP=1; RD=1; CD=1},
            @{Name='crosstransformer.layers.0.linear1'; Rows=1; Cols=2; In=384; Out=1536; KR=1; KC=1; RS=1; CS=1; RP=0; CP=0; RD=1; CD=1}
        )
    }
    if($Layer){
        $cases=@($cases | Where-Object Name -CEQ $Layer)
        if(!$cases.Count -and $Layer -cnotin @('GELU','OPS')){throw 'Unknown test layer'}
    }
    $random=[Random]::new(7)
    foreach($case in $cases){
        $grid=$model.Grid($case.Rows,$case.Cols,$case.In)
        for($r=0;$r -lt $grid.Rows;$r++){
            for($c=0;$c -lt $grid.Cols;$c++){
                for($ch=0;$ch -lt $case.In;$ch++){
                    $grid.V[$grid.At+$r*$grid.Row+$c*$grid.Step+$ch]=[float](3*$random.NextDouble()-1.4)
                }
            }
        }
        $rows=[int][Math]::Ceiling($case.Rows/[double]$case.RS)
        $cols=[int][Math]::Ceiling($case.Cols/[double]$case.CS)
        $mix=$model.Mixers[$case.Name]
        $reference=$model.Grid($rows,$cols,$mix.Step)
        $taps=[int[]]::new($case.KR*$case.KC)
        for($tr=0;$tr -lt $case.KR;$tr++){
            for($tc=0;$tc -lt $case.KC;$tc++){
                $taps[$tr*$case.KC+$tc]=($tr*$case.RD-$case.RP)*$grid.Row+($tc*$case.CD-$case.CP)*$grid.Step
            }
        }
        $null=$model.Mix($grid,$case.Name,$taps,$reference,$case.RS,$case.CS,0)
        $shader=[DemucsPackedMixShader]::Build($grid.At,$grid.Row,$grid.Step,$reference.At,$reference.Row,$reference.Step,
            $rows,$cols,$mix.Step,$mix.Ins,$taps.Length,$case.RS,$case.CS,$mix.Pair)
        $again=[DemucsPackedMixShader]::Build($grid.At,$grid.Row,$grid.Step,$reference.At,$reference.Row,$reference.Step,
            $rows,$cols,$mix.Step,$mix.Ins,$taps.Length,$case.RS,$case.CS,$mix.Pair)
        if([Text.Encoding]::ASCII.GetString($shader,0,4) -cne 'DXBC' -or ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($shader,$again)){
            throw 'Mix shader emission is not deterministic DXBC'
        }
        if($null -eq $native){
            [pscustomobject]@{Layer=$case.Name;Evidence='Host emission only';ShaderBytes=$shader.Length;Rows=$rows;Columns=$cols}
            continue
        }
        $actual=$model.Grid($rows,$cols,$mix.Step)
        $native.Mix($grid,$mix,$taps,$actual,$case.RS,$case.CS)
        [double]$power=0; [double]$errorPower=0; [int]$elements=0
        $samples=[Collections.Generic.List[string]]::new()
        for($r=0;$r -lt $rows;$r++){
            for($c=0;$c -lt $cols;$c++){
                for($ch=0;$ch -lt $case.Out;$ch++){
                    [double]$right=$reference.V[$reference.At+$r*$reference.Row+$c*$reference.Step+$ch]
                    [double]$got=$actual.V[$actual.At+$r*$actual.Row+$c*$actual.Step+$ch]
                    if(![double]::IsFinite($right) -or ![double]::IsFinite($got)){throw 'Nonfinite native mix output'}
                    $delta=$got-$right
                    if([Math]::Abs($delta) -gt 0.0001 -and $samples.Count -lt 8){$samples.Add("[$r,$c,$ch] $right -> $got")}
                    $power+=$right*$right; $errorPower+=$delta*$delta; $elements++
                }
            }
        }
        $db=10*[Math]::Log10($power/[Math]::Max($errorPower,1e-300))
        if(![double]::IsFinite($db) -or $db -lt 90){throw "$($case.Name): $db dB, requires 90 dB. $($samples -join '; ')"}
        [pscustomobject]@{Layer=$case.Name;Evidence='Real-device component parity';Adapter=$identity.Description;VendorId=$identity.VendorId;
            DeviceId=$identity.DeviceId;Luid=$identity.Luid;AgreementDb=$db;Elements=$elements;Rows=$rows;Columns=$cols}
    }
    if(!$Layer -or $Layer -ceq 'GELU'){
    $values=[float[]]::new(4096)
    for($i=0;$i -lt $values.Length;$i++){$values[$i]=[float](40*$random.NextDouble()-20)}
    $values[8]=-100; $values[9]=100; $values[10]=0
    $expected=[float[]]$values.Clone()
    [DemucsLoops]::SetGelu($expected,8,4080,$model.Gelu)
    $shader=[DemucsGeluShader]::Build(4088,$model.Gelu)
    $again=[DemucsGeluShader]::Build(4088,$model.Gelu)
    if([Text.Encoding]::ASCII.GetString($shader,0,4) -cne 'DXBC' -or ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($shader,$again)){
        throw 'GELU shader emission is not deterministic DXBC'
    }
    if($null -eq $native){[pscustomobject]@{Layer='GELU';Evidence='Host emission only';ShaderBytes=$shader.Length}}
    else{
    $actual=[float[]]$values.Clone()
    $native.Gelu($actual,8,4080,$model.Gelu)
    [double]$power=0; [double]$errorPower=0
    for($i=0;$i -lt $values.Length;$i++){
        [double]$right=$expected[$i]; [double]$got=$actual[$i]
        if(![double]::IsFinite($right) -or ![double]::IsFinite($got)){throw "Nonfinite GELU output at $i"}
        $delta=$got-$right; $power+=$right*$right; $errorPower+=$delta*$delta
    }
    $db=10*[Math]::Log10($power/[Math]::Max($errorPower,1e-300))
    if(![double]::IsFinite($db) -or $db -lt 90){throw "GELU: $db dB, requires 90 dB"}
    [pscustomobject]@{Layer='GELU';Evidence='Real-device component parity';Adapter=$identity.Description;VendorId=$identity.VendorId;
        DeviceId=$identity.DeviceId;Luid=$identity.Luid;AgreementDb=$db;Elements=$values.Length}
    }
    }
    if($Layer -and $Layer -cne 'OPS'){return}
    foreach($kind in @('Scores','Softmax','Values')){
        $a=[DemucsOpsShader]::Attention($kind,3,5);$b=[DemucsOpsShader]::Attention($kind,3,5)
        if([Text.Encoding]::ASCII.GetString($a,0,4) -cne 'DXBC' -or ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($a,$b)){
            throw "Non-deterministic $kind emission"
        }
    }
    foreach($kind in @('Normalize','Center','Add','Gate')){
        $a=[DemucsOpsShader]::Element($kind,384,3,2,384,$true);$b=[DemucsOpsShader]::Element($kind,384,3,2,384,$true)
        if([Text.Encoding]::ASCII.GetString($a,0,4) -cne 'DXBC' -or ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($a,$b)){
            throw "Non-deterministic $kind emission"
        }
    }
    foreach($pairs in @($false,$true)){
        $a=[DemucsOpsShader]::Stats(17001,3,$pairs);$b=[DemucsOpsShader]::Stats(17001,3,$pairs)
        if([Text.Encoding]::ASCII.GetString($a,0,4) -cne 'DXBC' -or ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($a,$b)){
            throw 'Non-deterministic reduction emission'
        }
    }
    if($null -eq $native){[pscustomobject]@{Layer='OPS';Evidence='Host emission only'};return}
    function Assert-Agreement([string]$Name,[float[]]$Reference,[float[]]$Actual){
        if($Reference.Length -ne $Actual.Length){throw "$Name length mismatch"}
        [double]$power=0;[double]$errorPower=0
        for($i=0;$i -lt $Reference.Length;$i++){
            [double]$r=$Reference[$i];[double]$v=$Actual[$i]
            if(![double]::IsFinite($r) -or ![double]::IsFinite($v)){throw "$Name nonfinite at $i"}
            $power+=$r*$r;$errorPower+=($r-$v)*($r-$v)
        }
        $db=10*[Math]::Log10($power/[Math]::Max($errorPower,1e-300))
        if(![double]::IsFinite($db) -or $db -lt 90){throw "$Name $db dB, requires 90 dB"}
        [pscustomobject]@{Layer=$Name;Evidence='Synthetic real-device component parity';Adapter=$identity.Description;
            Luid=$identity.Luid;AgreementDb=$db;Elements=$Reference.Length}
    }
    # More than 128 partial blocks exercises the second reduction pass.
    $values=[float[]]::new(3*17001)
    for($i=0;$i -lt $values.Length;$i++){$values[$i]=[float](2*$random.NextDouble()-1)}
    $expected=[float[]]::new(6)
    for($g=0;$g -lt 3;$g++){
        [double]$sum=0;[double]$square=0
        for($i=0;$i -lt 17001;$i++){[double]$v=$values[$g*17001+$i];$sum+=$v;$square+=$v*$v}
        $expected[2*$g]=[float]$sum;$expected[2*$g+1]=[float]$square
    }
    Assert-Agreement 'Reduction' $expected ($native.Stats($values,3,17001))
    $x=$model.Grid(2,3,384);$y=$model.Grid(2,3,384);$want=$model.Grid(2,3,384)
    $norm=[DemucsNorm]::new();$norm.W=[float[]]::new(384);$norm.B=[float[]]::new(384)
    for($i=0;$i -lt 384;$i++){$norm.W[$i]=[float](0.5+$random.NextDouble());$norm.B[$i]=[float](0.2*$random.NextDouble()-0.1)}
    for($r=0;$r -lt 2;$r++){for($c=0;$c -lt 3;$c++){
        $p=$x.At+$r*$x.Row+$c*$x.Step;$q=$want.At+$r*$want.Row+$c*$want.Step
        for($i=0;$i -lt 384;$i++){$x.V[$p+$i]=[float](4*$random.NextDouble()-2)}
        [DemucsLoops]::NormalizeTile($x.V,$p,384,1,$norm.W,$norm.B,$want.V,$q)
    }}
    $native.NormalizeGrid($x,$y,$norm,6,1,384)
    Assert-Agreement 'LayerNorm' $want.V $y.V
    $gated=$model.Grid(2,3,768);$gateOut=$model.Grid(2,3,384);$gateWant=$model.Grid(2,3,384)
    $scale=[float[]]::new(384)
    for($i=0;$i -lt 384;$i++){$scale[$i]=[float](0.5+$random.NextDouble())}
    for($r=0;$r -lt 2;$r++){for($c=0;$c -lt 3;$c++){
        $p=$gated.At+$r*$gated.Row+$c*$gated.Step;$q=$gateWant.At+$r*$gateWant.Row+$c*$gateWant.Step
        $o=$gateOut.At+$r*$gateOut.Row+$c*$gateOut.Step
        for($i=0;$i -lt 768;$i++){$gated.V[$p+$i]=[float](6*$random.NextDouble()-3)}
        for($i=0;$i -lt 384;$i++){$gateWant.V[$q+$i]=[float](2*$random.NextDouble()-1);$gateOut.V[$o+$i]=$gateWant.V[$q+$i]}
        [DemucsLoops]::AddGated($gated.V,$p,384,1,$scale,[float]1,$gateWant.V,$q)
    }}
    $native.GateGrid($gated,$gateOut,$scale,$true)
    Assert-Agreement 'Gated residual' $gateWant.V $gateOut.V
    $query=$model.Grid(1,3,384);$kv=$model.Grid(1,5,768);$got=$model.Grid(1,3,384);$want=$model.Grid(1,3,384)
    for($i=0;$i -lt 3*384;$i++){$query.V[$query.At+$i]=[float](2*$random.NextDouble()-1)}
    for($i=0;$i -lt 5*768;$i++){$kv.V[$kv.At+$i]=[float](2*$random.NextDouble()-1)}
    for($h=0;$h -lt 8;$h++){for($q=0;$q -lt 3;$q++){
        $scores=[double[]]::new(5);$top=[double]::NegativeInfinity
        for($k=0;$k -lt 5;$k++){
            [double]$dot=0
            for($d=0;$d -lt 48;$d++){$dot+=[double]$query.V[$query.At+$q*384+$h*48+$d]*$kv.V[$kv.At+$k*768+$h*48+$d]}
            $scores[$k]=$dot/[Math]::Sqrt(48);$top=[Math]::Max($top,$scores[$k])
        }
        [double]$den=0
        for($k=0;$k -lt 5;$k++){$scores[$k]=[Math]::Exp($scores[$k]-$top);$den+=$scores[$k]}
        for($d=0;$d -lt 48;$d++){
            [double]$sum=0
            for($k=0;$k -lt 5;$k++){$sum+=$scores[$k]*$kv.V[$kv.At+$k*768+384+$h*48+$d]}
            $want.V[$want.At+$q*384+$h*48+$d]=[float]($sum/$den)
        }
    }}
    $native.Attend($query,$kv,$got)
    Assert-Agreement 'Eight-head attention' $want.V $got.V
}finally{
    if($null -ne $native){$native.Dispose()}
    if(Test-Path -LiteralPath $folder){Remove-Item -LiteralPath $folder -Recurse -Force}
}
