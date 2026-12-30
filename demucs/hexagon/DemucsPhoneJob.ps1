#requires -Version 7.7
# Demucs on the phone as one job for this repository's phone runner: the lists of steps that DemucsPhone.ps1 works out, with PSC's kernels.
# Dot-sourcing it compiles Demucs.ps1 with DemucsPhone.ps1, once, and loads PSC's kernels.
#   New-DemucsPhoneProgram works out the steps for one passage of music. New-DemucsPhoneJob makes them a library and a file of weights:
#   -Threads 6 has the matrix unit, four vector threads and the copies side by side: each thread goes through its own list, and waits where a step needs
#   another thread's result. -Threads 1 runs everything in turn.
#   -Emulate makes the same job for QEMU: Linux threads in place of QuRT's, and plain copies in place of the phone's DMA.
. "$PSScriptRoot/../../Invoke-HexagonDevelopment.ps1"; . "$PSScriptRoot/../../src/jobs/PowerML.ResBlockRun.ps1"
. "$PSScriptRoot/../../src/jobs/PowerML.ResidentPayload.ps1"; . "$PSScriptRoot/../../src/hexagon/PowerML.DmaCopy.ps1"

# PSC's kernels: beside PSC.ps1 in a checkout, or else from the same commit on GitHub
$script:PhoneKernels = Join-Path (Split-Path $script:Psc.Path) 'transfer/hexagon-kernels'; $null = [IO.Directory]::CreateDirectory($script:PhoneKernels)
foreach ($part in 'Kernels', 'Layouts', 'Norms', 'Matrix') {
    $file = "$($script:PhoneKernels)/$part.ps1"
    if (-not (Test-Path -LiteralPath $file)) { Invoke-WebRequest "https://raw.githubusercontent.com/MansfieldPlumbing/PSC/$($script:Psc.Commit)/transfer/hexagon-kernels/$part.ps1" -OutFile "$file.part"; [IO.File]::Move("$file.part", $file) }
    . $file
}
if (-not [LayoutKernels].GetMethods().Where({ $_.Name -ceq 'LinesIn' -and $_.GetParameters().Count -eq 2 })) { throw "The PSC in $(Split-Path $script:Psc.Path) is too old for this. Bring it up to date first: git -C '$(Split-Path $script:Psc.Path)' pull" }

# The model and the phone's plan as one library, which PSC compiles once for each version of the source
$bits = if ([System.Runtime.Intrinsics.Vector512]::IsHardwareAccelerated) { 512 } elseif ([System.Runtime.Intrinsics.Vector256]::IsHardwareAccelerated) { 256 } else { 128 }
$source = ([IO.File]::ReadAllText("$PSScriptRoot/../Demucs.ps1") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot/DemucsPhone.ps1")).Replace('Vector512', "Vector$bits")
$hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($source))).Substring(0, 16)
$script:PhoneBuild = [IO.Path]::GetFullPath("$PSScriptRoot/../../build/demucs/phone-$hash-$($script:Psc.SHA256.Substring(0, 16))"); $dll = "$($script:PhoneBuild)/DemucsPhone.dll"
if (-not (Test-Path -LiteralPath $dll)) {
    Write-Host 'Compiling with PSC, once. This takes about a minute.'
    $null = [IO.Directory]::CreateDirectory($script:PhoneBuild); $one = "$($script:PhoneBuild)/$PID.ps1"; $new = "$($script:PhoneBuild)/$PID.dll"; [IO.File]::WriteAllText($one, $source)
    $classes = [regex]::Matches($source, '(?m)^class (\w+)').ForEach({ $_.Groups[1].Value }) -join ','; $quoted = { "'$($args[0].Replace("'", "''"))'" }
    $said = & (Get-Process -Id $PID).Path -NoProfile -Command "& $(& $quoted $script:Psc.Path) -Mode Compile -SourcePath $(& $quoted $one) -OutputPath $(& $quoted $new) -Deterministic -ClassName DemucsSong -ClassNames $classes" 2>&1
    if (-not (Test-Path -LiteralPath $new)) { throw "PSC could not compile DemucsPhone.ps1:`n$($said | Out-String)" }
    [IO.File]::Move($new, $dll, $true); Remove-Item -LiteralPath $one
}
$null = [Reflection.Assembly]::LoadFrom($dll)

# The whole program for one passage: the author's file, what PhoneEars heard, and the passage as DemucsModel.Split takes it.
function New-DemucsPhoneProgram([byte[]]$Bytes,$Ears,[float[]]$Piece) {
    $model=[PhoneModel]::Open($Bytes); $Ears.Tell($model); $tables=[Collections.Generic.Dictionary[string,byte[]]]::new(); $tables['gelu']=[VectorKernels]::GeluScaledTable(); $tables['sigmoid']=[VectorKernels]::SigmoidTable()
    $tables['rfft4096.tables']=[VectorKernels]::RealFftTable(4096,$true); $tables['irfft4096.tables']=[VectorKernels]::RealFftTable(4096,$false)
    # 16-bit sound, with the headroom that the first layer has. A passage louder than that goes in quieter, and comes out as much louder again.
    [double]$step=[PhoneMath]::Head*$Ears.Tops['mix'][0]/32767; [double]$peak=1e-5; foreach($one in $Piece){ $peak=[Math]::Max($peak,[Math]::Abs($one)) }; [double]$gain=[Math]::Min(1,32767*$step/$peak)
    $plan=[PhoneLayers]::Create([PhoneNet]::Create($model,$tables)); $plan.All([PhoneSound]::Whole($Piece,$gain/$step)); $program=[PhoneProgram]::Create($plan); $program.Watch(); $program.Weigh(); $program.Share(400)
    [pscustomobject]@{Program=$program;Packed=$program.Pack();Gain=$gain}
}

function Get-DemucsKernel([string]$Name,[string]$Spec){
    if($Spec){ $f=$Spec.Split(':'); $taps=if($f[4] -eq 'image'){ [HexagonTap]::Image($f[5],$f[6],$f[7]) }else{ [HexagonTap]::Line($f[5],$f[6],$f[7]) }; return ,[HexagonMatrixBuilder]::Build($script:Hexagon,$Name,([MatrixNumbers]::Kernel([HexagonStep].Assembly,$f[0],$f[1],$taps,$f[3],$f[2]))) }
    $steps=switch -Regex ($Name){
        '^(fill|blanklines|blankodd|zeros|movehalves|splitphases|joinphases|linesin|pcm)$'{ [LayoutKernels]::$Name($Name); break }
        '^soundin$'{ [LayoutKernels]::StereoIn($Name); break }  '^framesin$'{ [LayoutKernels]::FramesIn($Name,4096,1024); break }  '^framesout$'{ [LayoutKernels]::FramesOut($Name,4096,1024); break }
        '^linesout(\d)$'{ [LayoutKernels]::LinesOut($Name,4,[int]$Matches[1],$true); break }  '^linesdown$'{ [LayoutKernels]::LinesIn($Name,$true); break }  '^soundout(\d)$'{ [LayoutKernels]::PhasesOut($Name,[int]$Matches[1]); break }
        '^copyvectors$'{ $c=[StepList]::new($Name); $c.Loop(0,2,'v'); $c.Load('vload',0,1,0); $c.Store('vstore',0,0,0); $c.I('addi',1,1,128); $c.I('addi',0,0,128); $c.Op('endloop0'); $c.Op('return'); $c.Steps.ToArray(); break }
        '^(backnumbers|shiftrecord)$'{ [NormKernels]::$Name($Name); break }  '^normnumbers$'{ [NormKernels]::NormNumbers($Name,$false); break }  '^normagain$'{ [NormKernels]::NormNumbers($Name,$true); break }  '^moments(\d+)$'{ [NormKernels]::Moments($Name,[int]$Matches[1]); break }
        '^join$'{ [MatrixKernels]::JoinPlanes($Name,$false); break }  '^joinall$'{ [MatrixKernels]::JoinPlanes($Name,$false,$true); break }  '^joinscale$'{ [MatrixKernels]::JoinPlanes($Name,$true); break }  '^(liveweights|livetables|sharenumbers)$'{ [MatrixKernels]::$Name($Name); break }
        '^rfft4096$'{ [VectorKernels]::RealFft($Name,4096,$true); break }  '^irfft4096$'{ [VectorKernels]::RealFft($Name,4096,$false); break }  '^(layernorm|transpose|scaleadd|geluscaled)$'{ [VectorKernels]::$Name($Name); break }
        '^softmaxdown(\d)$'{ [VectorKernels]::SoftmaxDown($Name,[int]$Matches[1]); break }  '^normglu(\d+)$'{ [VectorKernels]::NormGlu($Name,[int]$Matches[1]); break }  '^partglu(\d+)$'{ [VectorKernels]::NormGlu($Name,[int]$Matches[1],$true); break }  '^partadd$'{ [VectorKernels]::ScaleAdd($Name,$true); break }
        default{ throw "No kernel is called $Name." } }
    ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$steps),[HexagonPacketOptions]::Create(4,15,$true))
}

function New-DemucsPhoneJob {
param([Parameter(Mandatory)]$Program,[Parameter(Mandatory)][byte[]]$Weights,[ValidateSet(1,6)][int]$Threads=6,[ValidateRange(1,20)][int]$Turns=3,[switch]$Emulate)
$ErrorActionPreference='Stop'

# ---- Where things stand. The job's own page comes first, then the answer, so that both come back together.
# The page: 0 and 8 start and end, 44 set to 1 at the end; 128 times thread + 1: how far that thread is; 1024 and on: 128 bytes about each thread (0 its list, 4 steps, 8 its times, 12 done,
# 16 its number, 20 the page, 24 for join, 64 what QuRT is asked for); 2048 the six places; 4096 and on: each turn's times, 320 bytes a thread; then 4 KB for the copies' descriptors; then the threads' stacks
[int]$layers=$Program.Names.Count; [int]$row=320; [int]$ticks=4096; [int]$chain=($ticks+$row*$Threads*$Turns+4095) -band -4096; [int]$stacks=$chain+4096; [int]$stack=16384; [long]$head=$stacks+$stack*($Threads-1)
if(8*($layers+1)+8 -gt $row){ throw 'A row of times is too short.' }
[long]$small=$head+$Program.TensorRoom; [long]$records=$Program.FixedBytes; [object[]]$lists=if($Threads -eq 1){ ,$Program.Lists[0] }else{ $Program.Lists[1..6] }
[long]$outBytes=($small+$Program.RecordBytes+$Program.More+4095) -band -4096L
$layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=[long]$Weights.Length;ParameterBytes=4096;OutputBytes=$outBytes;VtcmBytes=[long]$Program.Calls.Fast;PcmOffset=0;Samples=($head+$Program.AnswerBytes)/2;ResidentPayloads=$true}

# ---- The job. The runner gives r18 fast memory, r21 what is given, r23 what comes back.
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$place={ param([int]$r,[int]$base,[long]$offset) & $imm $r $offset; & $op @{Op='add';d=$r;s=$base;t=$r} }
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$unless0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='gtu';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # clobbers r0
[int]$script:at=0; $address={ param([int]$r,[string]$to) $l=@{Op='lo';x=$r;i=0}; $h=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $script:far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
$script:far=[Collections.Generic.List[hashtable]]::new(); $saved=16,18,20,22,24,26
$callBody={ & $address 14 'whole_body'; & $op @{Op='callr';s=14} }
& $label 'connected_job'; & $op @{Op='allocframe';Bytes=64}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }
if($Emulate){ & $op @{Op='addi';d=18;s=0;i=0}; & $op @{Op='addi';d=21;s=1;i=0}; & $op @{Op='addi';d=23;s=5;i=0} }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}                                                                      # the runner wants the job's start and end in its first 16 bytes, and keeps things of its own in the 112 after
& $op @{Op='addi';d=1;s=23;i=128}; & $imm 2 ($stacks/8-16); & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='loop0-r';s=2;Label='whole_clear'}; & $label 'whole_clear'; & $op @{Op='store-d';s=1;t=4;Offset=0}; & $op @{Op='addi';d=1;s=1;i=8}; & $op @{Op='endloop0'}
& $place 16 23 2048; & $op @{Op='imm';d=0;i=0}; & $op @{Op='store';s=16;t=0;Offset=0}; & $op @{Op='store';s=16;t=21;Offset=4}; & $place 1 23 $head; & $op @{Op='store';s=16;t=1;Offset=8}; & $op @{Op='store';s=16;t=18;Offset=12}; & $place 1 23 $small; & $op @{Op='store';s=16;t=1;Offset=16}; & $op @{Op='store';s=16;t=23;Offset=20}
foreach($t in 0..($Threads-1)){ & $place 16 23 (1024+128*$t); & $place 1 21 $lists[$t].At; & $op @{Op='store';s=16;t=1;Offset=0}; & $imm 1 $lists[$t].Count; & $op @{Op='store';s=16;t=1;Offset=4}; & $place 1 23 ($ticks+$row*$t); & $op @{Op='store';s=16;t=1;Offset=8}; & $imm 1 $t; & $op @{Op='store';s=16;t=1;Offset=16}; & $op @{Op='store';s=16;t=23;Offset=20} }
& $op @{Op='syncht'}
if($Threads -gt 1){
    if(!$Emulate){ & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }                                     # this thread drives the matrix unit and leaves the vectors to the others
    foreach($t in 1..($Threads-1)){ & $place 16 23 (1024+128*$t); [string]$entry=if($t -eq $Threads-1){ 'whole_plain' }else{ 'whole_vector' }
        if($Emulate){ & $imm 0 0x50F00; & $place 1 23 ($stacks+$stack*$t-256); & $op @{Op='imm';d=2;i=0}; & $op @{Op='imm';d=3;i=0}; & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $imm 6 220; & $op @{Op='trap0';i=1}; & $op @{Op='addi';d=1;s=0;i=0}; & $unless0 1 "whole_made_$t"; & $op @{Op='addi';d=0;s=16;i=0}; & $address 14 $entry; & $op @{Op='callr';s=14}; & $label "whole_made_$t" }
        else{ & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $op @{Op='store';s=1;t=0;Offset=16}; & $imm 0 0xFFFEFF00L; & $op @{Op='store';s=1;t=0;Offset=20}; & $imm 0 $stack; & $op @{Op='store';s=1;t=0;Offset=24}; & $place 0 23 ($stacks+$stack*($t-1)); & $op @{Op='store';s=1;t=0;Offset=28}; & $op @{Op='syncht'}
            & $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 $entry; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $op @{Op='store';s=16;t=0;Offset=32} } } }
& $place 0 23 1024; & $callBody
if($Threads -gt 1){
    foreach($t in 1..($Threads-1)){ & $place 16 23 (1024+128*$t); & $label "whole_join_$t"; & $op @{Op='load';d=1;s=16;Offset=12}; & $unless0 1 "whole_joined_$t"
        if($Emulate){ & $imm 6 124; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=128} }; & $jump "whole_join_$t"; & $label "whole_joined_$t"
        if(!$Emulate){ & $op @{Op='load';d=0;s=16;Offset=28}; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14} } }
    if(!$Emulate){ & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} } }
& $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $op @{Op='store';s=23;t=0;Offset=44}
foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
if($Threads -gt 1){ foreach($kind in 'vector','plain'){
    & $label "whole_$kind"; & $op @{Op='allocframe';Bytes=16}; & $op @{Op='addi';d=16;s=0;i=0}
    if(!$Emulate -and $kind -eq 'vector'){ & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
    & $op @{Op='addi';d=0;s=16;i=0}; & $callBody
    if(!$Emulate -and $kind -eq 'vector'){ & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
    & $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $op @{Op='store';s=16;t=1;Offset=12}; & $op @{Op='imm';d=0;i=0}
    if($Emulate){ & $imm 6 93; & $op @{Op='trap0';i=1} }else{ & $op @{Op='got-call';Import='qurt_thread_exit';d=14} } } }

# A thread's work. r16 next step, r17 clocks spent waiting, r18 about this thread, r19 the code, r20 what earlier turns add to how far a thread is, r21 its list, r22 where this turn's
# times go, r23 how many steps, r24 the copies' descriptors, r25 turns left, r26 steps left, r27 the six places
& $label 'whole_body'; & $op @{Op='allocframe';Bytes=192}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }
& $op @{Op='addi';d=18;s=0;i=0}; 
& $label 'whole_here'; & $op @{Op='add-pc';d=19;i=0}
& $op @{Op='load';d=27;s=18;Offset=20}; & $place 24 27 $chain; & $op @{Op='addi';d=27;s=27;i=2048}; & $op @{Op='load';d=21;s=18;Offset=0}; & $op @{Op='load';d=23;s=18;Offset=4}; & $op @{Op='load';d=22;s=18;Offset=8}; & $op @{Op='imm';d=20;i=0}; & $imm 25 $Turns
& $label 'whole_turn'; & $op @{Op='imm';d=17;i=0}; & $op @{Op='imm';d=16;i=0}; & $op @{Op='addi';d=16;s=21;i=0}; & $op @{Op='addi';d=26;s=23;i=0}
& $label 'whole_step'; & $op @{Op='load';d=12;s=16;Offset=0}; & $op @{Op='load';d=14;s=16;Offset=4}; & $op @{Op='imm';d=13;i=7}
foreach($a in 0..5){ & $op @{Op='load';d=$a;s=16;Offset=(8+4*$a)}; if($a){ & $op @{Op='lsr-i';d=8;s=12;i=(3*$a)} }else{ & $op @{Op='addi';d=8;s=12;i=0} }; & $op @{Op='and';d=8;s=8;t=13}; & $op @{Op='asl-i';d=8;s=8;i=2}; & $op @{Op='add';d=8;s=8;t=27}; & $op @{Op='load';d=9;s=8;Offset=0}; & $op @{Op='add';d=$a;s=$a;t=9} }
& $op @{Op='addi';d=16;s=16;i=32}; & $op @{Op='add';d=14;s=14;t=19}; & $op @{Op='callr';s=14}
& $op @{Op='addi';d=26;s=26;i=-1}; & $unless0 26 'whole_step'
& $op @{Op='store';s=22;t=17;Offset=($row-4)}; & $imm 0 ($Program.Steps.Count+1); & $op @{Op='add';d=20;s=20;t=0}; & $imm 0 ($row*$Threads); & $op @{Op='add';d=22;s=22;t=0}; & $op @{Op='addi';d=25;s=25;i=-1}; & $unless0 25 'whole_turn'
foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
# mark: r0 bytes into this turn's times.  tell: r0 where, r1 how far.  wait: until the thread that tells at r0 is as far as r1.  copy: to r0 from r1, r2 bytes; r3 times, r4 bytes further on in the one and r5 in the other each time
& $label 'routine_mark'; & $op @{Op='add';d=2;s=22;t=0}; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=2;t=0;Offset=0}; & $op @{Op='return'}
& $label 'routine_tell'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='syncht'}; & $op @{Op='store';s=0;t=1;Offset=0}; & $op @{Op='return'}
& $label 'routine_wait'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='load';d=2;s=0;Offset=0}; & $op @{Op='gtu';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label='wait_long'}; & $op @{Op='return'}
& $label 'wait_long'; & $op @{Op='addi';d=8;s=0;i=0}; & $op @{Op='addi';d=9;s=1;i=0}; & $op @{Op='hwticks';d=10}
& $label 'wait_more'; if($Emulate){ & $imm 6 124; & $op @{Op='trap0';i=1} }else{ & $op @{Op='pause';i=16} }
& $op @{Op='load';d=2;s=8;Offset=0}; & $op @{Op='gtu';d=0;s=9;t=2}; & $op @{Op='jump-p';u=0;Label='wait_more'}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='syncht'}; & $op @{Op='return'}
& $label 'routine_copy'
if($Emulate){ & $op @{Op='addi';d=6;s=1;i=0}; & $op @{Op='addi';d=7;s=0;i=0}; & $op @{Op='addi';d=9;s=3;i=0}
    & $label 'copy_piece'; & $op @{Op='addi';d=8;s=6;i=0}; & $op @{Op='addi';d=10;s=7;i=0}; & $op @{Op='lsr-i';d=11;s=2;i=7}; & $op @{Op='loop0-r';s=11;Label='copy_one'}
    & $label 'copy_one'; & $op @{Op='vload';d=0;s=8;Offset=0}; & $op @{Op='vstore';s=10;t=0;Offset=0}; & $op @{Op='addi';d=8;s=8;i=128}; & $op @{Op='addi';d=10;s=10;i=128}; & $op @{Op='endloop0'}
    & $op @{Op='add';d=6;s=6;t=4}; & $op @{Op='add';d=7;s=7;t=5}; & $op @{Op='addi';d=9;s=9;i=-1}; & $unless0 9 'copy_piece'; & $op @{Op='return'} }
else{
    if($Threads -eq 1){ & $op @{Op='syncht'} }
    # Many pieces: a descriptor each, 32 bytes apart, as PowerML.DmaCopy.ps1 writes them. Each is linked behind the one before while the engine is already at work, so there is one wait for all.
    & $op @{Op='imm';d=8;i=1}; & $op @{Op='gtu';d=0;s=3;t=8}; & $op @{Op='jump-p';u=0;Label='copy_many'}; & $jump 'copy_whole'
    & $label 'copy_many'; & $imm 7 0x30000000L; & $op @{Op='or';d=7;s=2;t=7}; & $op @{Op='imm';d=9;i=0}; & $op @{Op='addi';d=6;s=24;i=0}
    & $op @{Op='store';s=6;t=9;Offset=0}; & $op @{Op='store';s=6;t=7;Offset=4}; & $op @{Op='store';s=6;t=1;Offset=8}; & $op @{Op='store';s=6;t=0;Offset=12}; & $op @{Op='release-at';s=6}; & $op @{Op='dmstart';s=6}
    & $op @{Op='addi';d=3;s=3;i=-1}; & $op @{Op='loop0-r';s=3;Label='copy_link'}
    & $label 'copy_link'; & $op @{Op='addi';d=8;s=6;i=32}; & $op @{Op='add';d=1;s=1;t=4}; & $op @{Op='add';d=0;s=0;t=5}
    & $op @{Op='store';s=8;t=9;Offset=0}; & $op @{Op='store';s=8;t=7;Offset=4}; & $op @{Op='store';s=8;t=1;Offset=8}; & $op @{Op='store';s=8;t=0;Offset=12}
    & $op @{Op='release-at';s=8}; & $op @{Op='dmlink';s=6;t=8}; & $op @{Op='addi';d=6;s=8;i=0}; & $op @{Op='endloop0'}; & $op @{Op='dmwait';d=0}; & $op @{Op='return'}
    & $label 'copy_whole'; & $op @{Op='addi';d=3;s=2;i=0}; & $op @{Op='addi';d=2;s=0;i=0}; & $op @{Op='addi';d=0;s=24;i=0}; foreach($step in (New-PowerMLDmaCopySteps -LabelPrefix 'whole_dma')){ $j.Add($step) } }

# ---- The live generator's wrapper up to the job: power, fast memory, the locks, with this job's sizes, and its entry for weights that stay on the phone
$w=[Collections.Generic.List[hashtable]]::new()
if(!$Emulate){ $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $base=@($wrapper.Steps); [int]$start=-1; for([int]$i=0;$i -lt $base.Count;$i++){ if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){ $start=$i; break } }
    if($start -lt 0){ throw 'The wrapper has no connected_job.' }; $least=@(4,$layout.InputBytes,$layout.WeightBytes,$layout.ParameterBytes,$layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [long]$vtcm=$layout.VtcmBytes; [int]$asked=0; [int]$checked=0; [int]$lengths=0; [int]$paged=0; [int]$placed=0
    for([int]$i=0;$i -lt $start;$i++){ $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){ [long]$v=$least[[int](($base[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$v -shr 16; $lengths++ }
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); [long]$new=-1
            if($step.x -eq 1 -and $v -eq $old){ $new=$vtcm; $asked++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$vtcm-1; $checked++ }
            if($new -ge 0){ $step.i=$new -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$new -shr 16 } }
        # The matrix unit names a tile and the next one, and both must lie in one page of fast memory, or the phone's chip stops the whole job. DemucsPhone.ps1 places them so for
        # pages of 4 MB. The wrapper asks for no page size and would get 1 MB ones, so ask for 4 MB; and where fast memory doesn't start on such a page, give it back and run nothing.
        if($step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $base[$i+2].Op -eq 'got-call' -and $base[$i+2].Import -eq 'compute_resource_attr_set_vtcm_param_v2'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $paged++; continue }
        $w.Add($step)
        if($step.Op -eq 'label' -and $step.Name -eq 'vtcm_ok'){ $w.Add(@{Op='lo';x=15;i=0xFFFF}); $w.Add(@{Op='hi';x=15;i=0x3F}); $w.Add(@{Op='and';d=15;s=18;t=15}); $w.Add(@{Op='imm';d=14;i=0}); $w.Add(@{Op='eq';d=0;s=15;t=14}); $w.Add(@{Op='jump-p';u=0;Label='page_ok'})
            $w.Add(@{Op='eq';d=0;s=14;t=14}); $w.Add(@{Op='jump-p';u=0;Label='release'}); $w.Add(@{Op='label';Name='page_ok'}); $placed++ } }
    if($asked -ne 1 -or $checked -ne 1 -or $lengths -ne 5 -or $paged -ne 1 -or $placed -ne 1){ throw "The wrapper's sizes were not found ($asked, $checked, $lengths, $paged, $placed)." } }
[hashtable[]]$front=$w.ToArray()+$j.ToArray(); if(!$Emulate){ $front=@(Add-PowerMLResidentPayloadEntry -Steps $front -Layout ([pscustomobject]$layout)) }

$all=[Collections.Generic.List[HexagonStep]]::new(); [Collections.Generic.List[hashtable]]$list=$front; [string[]]$labels=@()
$make={ $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon,[object[]]$list.ToArray())); foreach($k in $kernels){ $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon,$all.ToArray()) }
$kernels=[Collections.Generic.List[object]]::new(); [int]$n=0
foreach($one in $Program.Routines){ if($one -in 'copy','wait','tell','mark'){ $labels+="routine_$one" }else{ $labels+="body_$n"; $kernels.Add([HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op='label';Name="body_$n"}))); $kernels.Add([HexagonStep[]](Get-DemucsKernel $one $(if($Program.Calls.Specs.ContainsKey($one)){ $Program.Calls.Specs[$one] }))) }; $n++ }
# Addresses of labels: a name on each place that asks for one, then the distances
[int]$n=0; foreach($f in $far){ $list.Insert($list.IndexOf($f.Pc),@{Op='label';Name="asks_$n"}); $n++ }; $code=& $make
[int]$n=0; foreach($f in $far){ [long]$d=($code.Labels[$f.To]-$code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i=$d -band 65535; $f.High.i=$d -shr 16; $n++ }; $code=& $make
# The steps name routines by number; here they get their distance from the place that r19 holds.
[byte[]]$bytes=$Weights.Clone(); [long]$here=$code.Labels.whole_here; $where=[uint32[]]@(foreach($l in $labels){ [uint32](($code.Labels[$l]-$here) -band 0xFFFFFFFFL) })
foreach($l in $lists){ $steps=[uint32[]]::new(8*$l.Count); [Buffer]::BlockCopy($bytes,$l.At,$steps,0,4*$steps.Length); for([int]$i=1;$i -lt $steps.Length;$i+=8){ $steps[$i]=$where[$steps[$i]] }; [Buffer]::BlockCopy($steps,0,$bytes,$l.At,4*$steps.Length) }
if($Emulate){ $image=[byte[]]::new($code.Size); [HexagonEncoder]::Encode([HexagonEncoder]::Create($script:Hexagon),$all.ToArray(),$code,0L,[Collections.Generic.Dictionary[string,long]]::new(),$image,0)
    for([int]$i=0;$i -lt $image.Length;$i+=4){ [long]$u=[BitConverter]::ToUInt32($image,$i); if(($u -band 0xFFFFFFE0L) -eq 0x681EC000L){ [BitConverter]::GetBytes([uint32]($u-0xA0000L)).CopyTo($image,$i) } } }      # QEMU has no phone clock, so count packets
else{ $image=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all.ToArray()).Bytes }
[pscustomobject]@{Library=$image;Weights=$bytes;Layout=[pscustomobject]$layout;Threads=$Threads;Turns=$Turns;Ticks=$ticks;Row=$row;Head=[long]$head}
}
