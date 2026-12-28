#requires -Version 7.7
<#
.SYNOPSIS
Makes what Test-MageLayer.ps1 needs, byte for byte, from the public Mage-Flow file and the sources in this repository.
.DESCRIPTION
1. Downloads this layer's part of the published file (453 of 8,232 MB) and checks its SHA-256.
2. Makes weights.bin from it (243 MB): 8-bit weights, the input rows, the small records and the lists of steps.
3. Builds the two phone libraries with PSC, one for one thread and one for six.
Everything is checked against the hashes in layer.psd1, and nothing is kept that doesn't match. It all goes into build/mage-layer-test, which git ignores.
Needs a clone of PSC beside this checkout, or $env:POWERML_PSC set to its PSC.ps1.
.EXAMPLE
./mage/phone-test/New-MageLayer.ps1
.EXAMPLE
./mage/phone-test/New-MageLayer.ps1 -Published D:\models\mage_flow_edit_turbo_bf16.safetensors
Reads the published file from disk. It has to be one of the copies in layer.psd1.
#>
param([string]$Out,[string]$Published)
$ErrorActionPreference='Stop'; $root=(Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; if(!$Out){ $Out="$root/build/mage-layer-test" }; $Out=[IO.Path]::GetFullPath($Out,$PWD.Path); $null=New-Item -ItemType Directory -Force -Path "$Out/one","$Out/six"
$layer=Import-PowerShellDataFile -LiteralPath "$PSScriptRoot/layer.psd1"; $program=$layer.Program; $culture=[Globalization.CultureInfo]::InvariantCulture

# ---- 1. The published weights, only the byte ranges of this layer, one after another in one file
function Get-Published([string]$File){
    $about=$layer.Published; [long]$all=0; foreach($range in $about.Ranges){ $all+=$range.To-$range.From }
    $good={ $in=[IO.File]::OpenRead($File); try{ if($in.Length -ne $all){ return $false }; $buffer=[byte[]]::new(4194304); foreach($range in $about.Ranges){ $hash=[Security.Cryptography.IncrementalHash]::CreateHash('SHA256'); [long]$left=$range.To-$range.From; while($left){ [int]$g=$in.Read($buffer,0,[int][Math]::Min($buffer.Length,$left)); if(!$g){ return $false }; $hash.AppendData($buffer,0,$g); $left-=$g }; if([Convert]::ToHexString($hash.GetHashAndReset()) -ne $range.Sha256){ return $false } }; $true }finally{ $in.Dispose() } }
    if((Test-Path -LiteralPath $File) -and (& $good)){ return 'already here' }
    if($Published){ $in=[IO.File]::OpenRead((Resolve-Path -LiteralPath $Published).Path); try{ if($in.Length -ne $about.Bytes){ throw "$Published is not the published file: it has $($in.Length) bytes, not $($about.Bytes)." }; $to=[IO.File]::Create($File); try{ $buffer=[byte[]]::new(4194304); foreach($range in $about.Ranges){ $in.Position=$range.From; [long]$left=$range.To-$range.From; while($left){ [int]$g=$in.Read($buffer,0,[int][Math]::Min($buffer.Length,$left)); if(!$g){ throw 'The file ended early.' }; $to.Write($buffer,0,$g); $left-=$g } } }finally{ $to.Dispose() } }finally{ $in.Dispose() }
        if(!(& $good)){ Remove-Item -LiteralPath $File; throw "The layer in $Published is not the one this test was made from." }; return "from $Published" }
    $handler=[Net.Http.HttpClientHandler]::new(); $handler.AllowAutoRedirect=$false; $ask=[Net.Http.HttpClient]::new($handler); $client=[Net.Http.HttpClient]::new(); $client.Timeout=[TimeSpan]::FromMinutes(30); $buffer=[byte[]]::new(1048576); $why=@()
    try{ foreach($copy in $about.Copies){ [string]$url="https://huggingface.co/$($copy.Repository)/resolve/$($copy.Revision)/$($copy.File)"
        try{
            # The site says which file it is about to send: its size and SHA-256
            $head=$ask.Send([Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Head,$url)); $said=@{}; foreach($name in 'X-Linked-Etag','X-Linked-Size'){ $values=$null; if($head.Headers.TryGetValues($name,[ref]$values)){ $said[$name]=@($values)[0].Trim('"') } }
            if($said['X-Linked-Etag'] -ne $about.Sha256 -or $said['X-Linked-Size'] -ne "$($about.Bytes)"){ throw "it answers $([int]$head.StatusCode) with SHA-256 '$($said['X-Linked-Etag'])' and $($said['X-Linked-Size']) bytes" }
            Write-Host ([string]::Format($culture,'Downloading {0:0} of {1:0} MB from {2} at {3}',$all/1e6,$about.Bytes/1e6,$copy.Repository,$copy.Revision)); [long]$done=0; [int]$tenth=0; $to=[IO.File]::Create($File)
            try{ foreach($range in $about.Ranges){ [long]$have=0; [long]$count=$range.To-$range.From
                for([int]$try=1;$have -lt $count;$try++){ try{
                    $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get,$url); $request.Headers.Range=[Net.Http.Headers.RangeHeaderValue]::new($range.From+$have,$range.To-1); $answer=$client.Send($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead)
                    try{ if([int]$answer.StatusCode -ne 206){ throw "the server answered $([int]$answer.StatusCode)" }; $stream=$answer.Content.ReadAsStream(); while($have -lt $count -and ($g=$stream.Read($buffer,0,[int][Math]::Min($buffer.Length,$count-$have))) -gt 0){ $to.Write($buffer,0,$g); $have+=$g; $done+=$g; if([Math]::Floor(10*$done/$all) -gt $tenth){ $tenth=[Math]::Floor(10*$done/$all); Write-Host "  $(10*$tenth)%" } } }finally{ $answer.Dispose() }
                }catch{ if($try -ge 8){ throw }; Start-Sleep -Seconds (2*$try) } } } }finally{ $to.Dispose() }
            if(!(& $good)){ throw 'the bytes that came are not the ones this test was made from' }; return "from $($copy.Repository)"
        }catch{ $why+="$($copy.Repository): $($_.Exception.Message)" } } }finally{ $ask.Dispose(); $client.Dispose() }
    Remove-Item -LiteralPath $File -ErrorAction Ignore; throw "None of the public copies gave this layer. $($why -join '; ')"
}
$clock=[Diagnostics.Stopwatch]::StartNew(); [string]$raw="$Out/published-layer.bf16"; "Published weights: $(Get-Published $raw), SHA-256 of both ranges as expected ($([int]$clock.Elapsed.TotalSeconds) s)"

# ---- PSC and the kernels
. "$root/Invoke-HexagonDevelopment.ps1"; . "$root/src/jobs/PowerML.ResBlockRun.ps1"; . "$root/src/jobs/PowerML.ResidentPayload.ps1"; . "$root/src/hexagon/PowerML.DmaCopy.ps1"
$psc=$script:Psc; [string]$kernels=Join-Path (Split-Path $psc.Path) 'transfer/hexagon-kernels'; [string[]]$parts='Kernels','Layouts','Norms','Matrix'
if(!(Test-Path -LiteralPath $kernels)){ throw "PSC's kernels are not beside $($psc.Path). Clone https://github.com/MansfieldPlumbing/PSC beside this checkout." }
foreach($part in $parts){ . "$kernels/$part.ps1" }; . "$PSScriptRoot/MageKernels.ps1"
$dll="$($psc.Folder)/MageWeights-$((Get-FileHash -LiteralPath "$PSScriptRoot/MageWeights.ps1").Hash.Substring(0,16)).dll"
if(!(Test-Path -LiteralPath $dll)){ $said=& ([Environment]::ProcessPath) -NoProfile -File $psc.Path -Mode Compile -SourcePath "$PSScriptRoot/MageWeights.ps1" -ClassName MageWeights -OutputPath $dll -Deterministic 2>&1; if(!(Test-Path -LiteralPath $dll)){ throw "PSC could not compile MageWeights.ps1: $($said|Out-String)" } }
$make=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $dll).Path).GetType('MageWeights',$true)
"PSC: $($psc.Path), commit $($psc.Commit), SHA-256 $($psc.SHA256.Substring(0,8))"

# ---- 2. weights.bin: rows, weights and positions; then the records; then the lists of steps
$clock.Restart(); $packed=[IO.MemoryStream]::new([IO.File]::ReadAllBytes("$PSScriptRoot/layer.br")); $open=[IO.Compression.BrotliStream]::new($packed,[IO.Compression.CompressionMode]::Decompress); $recipe=@{}
foreach($name in 'Spread','Records','Steps','Ratios','Norms','Answer'){ $bytes=[byte[]]::new($layer.Parts[$name]); $open.ReadExactly($bytes,0,$bytes.Length); $recipe[$name]=$bytes }; $open.Dispose()
[byte[]]$source=[IO.File]::ReadAllBytes($raw); $first,$second=$layer.Published.Ranges; $here={ param([long]$at) [int]($at -lt $first.To ? $at-$first.From : $at-$second.From+$first.To-$first.From) }   # a place in the published file, as a place in what was downloaded
[byte[]]$weights=[byte[]]::new($program.Given+$program.Records+$recipe.Steps.Length); [Buffer]::BlockCopy($recipe.Records,0,$weights,$program.Given,$program.Records); [Buffer]::BlockCopy($recipe.Steps,0,$weights,$program.Given+$program.Records,$recipe.Steps.Length)
[int]$words=2048; [int]$picture=$words+128*6144; $make::Rows(128,1,$recipe.Spread,0,$weights,$words); $make::Rows(1024,2,$recipe.Spread,12288,$weights,$picture)
[double[]]$numbers=$make::Numbers(); [int[]]$ratios=[int[]]::new(64*864); [int]$at=$picture+1024*6144; [int]$group=0
foreach($m in $layer.Matrices){
    if($m.Name -eq 'attn.to_q'){ $make::Positions($weights,$at); $at+=1024*256 }                                                       # they lie before the picture's first matrix
    $at=$make::Matrix($numbers,$source,(& $here $m.Weight),(& $here $m.Bias),$m.Inputs,$m.Outputs,$m.Pairs,$m.Sx,$m.Sy,$weights,$at,$ratios,64*$group); $group+=$m.Outputs/64 }
# The records leave room for what comes from the weights. Ratios: group, half, place. Norms: which of the 6 matrices of queries, keys and values it follows and the head, place.
$three={ param([byte[]]$from) $all=[int[]]::new($from.Length/4); [Buffer]::BlockCopy($from,0,$all,0,$from.Length); ,$all }
$list=& $three $recipe.Ratios; for([int]$n=0;$n -lt $list.Length;$n+=3){ for([int]$k=0;$k -lt 32;$k++){ [int]$v=$ratios[64*$list[$n]+32*$list[$n+1]+$k]; [BitConverter]::GetBytes([int]($v -bor ($v -shl 16))).CopyTo($weights,$program.Given+$list[$n+2]+128+4*$k) } }
$list=& $three $recipe.Norms; for([int]$n=0;$n -lt $list.Length;$n+=2){ [int]$which=[Math]::Floor($list[$n]/24); $norm=$layer.Norms[$which -lt 3 ? $which : $which-1]; $make::Norm($numbers,$source,(& $here $norm.Gains),$layer.HeadSteps[$norm.Steps][$list[$n]%24],$weights,$program.Given+$list[$n+1]) }
Remove-Variable source; "Weights to 8 bits: $($group*64) outputs, $([int]$clock.Elapsed.TotalSeconds) s"

# ---- 3. The phone's libraries: PSC's kernels, this job's own small routines, and the wrapper of the live generator with this job's sizes
function New-Job([int]$Threads,[int]$Turns,[string]$To){
    # Where things stand. The job's own page comes first, then the answer, so that both come back together.
    # The page: 0 and 8 start and end, 44 set to 1 at the end; 128 times thread + 1: how far that thread is; 1024 and on: 128 bytes about each thread (0 its list, 4 steps, 8 its times, 12 done,
    # 16 its number, 20 the page, 24 for join, 64 what QuRT is asked for); 2048 the six places; 4096 and on: each turn's times, 320 bytes a thread; then 4 KB for the copies' descriptors; then the threads' stacks
    [int]$layers=$program.Layers.Count; [int]$row=320; [int]$ticks=4096; [int]$chain=($ticks+$row*$Threads*$Turns+4095) -band -4096; [int]$stacks=$chain+4096; [int]$stack=16384; [long]$head=$stacks+$stack*($Threads-1)
    if(8*($layers+1)+8 -gt $row){ throw 'A row of times is too short.' }
    [long]$small=$head+$program.Room; [long]$records=$program.Given; [object[]]$lists=if($Threads -eq 1){ $program.One }else{ $program.Six }
    [long]$outBytes=($small+$program.Records+$program.More+4095) -band -4096L
    $layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=$weights.Length;ParameterBytes=4096;OutputBytes=$outBytes;VtcmBytes=[long]$program.Fast;PcmOffset=0;Samples=($head+$program.Answer)/2;ResidentPayloads=$true}

    # The job. The runner gives r18 fast memory, r21 what is given, r23 what comes back.
    $j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
    $imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
    $place={ param([int]$r,[int]$base,[long]$offset) & $imm $r $offset; & $op @{Op='add';d=$r;s=$base;t=$r} }
    $jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
    $unless0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='gtu';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # clobbers r0
    [int]$script:at=0; $address={ param([int]$r,[string]$to) $l=@{Op='lo';x=$r;i=0}; $h=@{Op='hi';x=$r;i=0}; $pc=@{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=$r;s=$r;t=15}); $script:far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}) }
    $script:far=[Collections.Generic.List[hashtable]]::new(); $saved=16,18,20,22,24,26
    $callBody={ & $address 14 'whole_body'; & $op @{Op='callr';s=14} }
    & $label 'connected_job'; & $op @{Op='allocframe';Bytes=64}; foreach($r in $saved){ & $op @{Op='store-d';s=29;t=$r;Offset=($r-16)*4} }
    & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}                                                                      # the runner wants the job's start and end in its first 16 bytes, and keeps things of its own in the 112 after
    & $op @{Op='addi';d=1;s=23;i=128}; & $imm 2 ($stacks/8-16); & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='loop0-r';s=2;Label='whole_clear'}; & $label 'whole_clear'; & $op @{Op='store-d';s=1;t=4;Offset=0}; & $op @{Op='addi';d=1;s=1;i=8}; & $op @{Op='endloop0'}
    & $place 16 23 2048; & $op @{Op='imm';d=0;i=0}; & $op @{Op='store';s=16;t=0;Offset=0}; & $op @{Op='store';s=16;t=21;Offset=4}; & $place 1 23 $head; & $op @{Op='store';s=16;t=1;Offset=8}; & $op @{Op='store';s=16;t=18;Offset=12}; & $place 1 23 $small; & $op @{Op='store';s=16;t=1;Offset=16}; & $op @{Op='store';s=16;t=23;Offset=20}
    foreach($t in 0..($Threads-1)){ & $place 16 23 (1024+128*$t); & $place 1 21 $lists[$t].At; & $op @{Op='store';s=16;t=1;Offset=0}; & $imm 1 $lists[$t].Steps; & $op @{Op='store';s=16;t=1;Offset=4}; & $place 1 23 ($ticks+$row*$t); & $op @{Op='store';s=16;t=1;Offset=8}; & $imm 1 $t; & $op @{Op='store';s=16;t=1;Offset=16}; & $op @{Op='store';s=16;t=23;Offset=20} }
    & $op @{Op='upcycle';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=1000}                                                  # the chip's own clock, before and after
    & $op @{Op='syncht'}
    if($Threads -gt 1){
        & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55}                                     # this thread drives the matrix unit and leaves the vectors to the others
        foreach($t in 1..($Threads-1)){ & $place 16 23 (1024+128*$t); [string]$entry=if($t -eq $Threads-1){ 'whole_plain' }else{ 'whole_vector' }
            & $op @{Op='addi';d=1;s=16;i=64}; & $imm 0 0x007F0000L; & $op @{Op='store';s=1;t=0;Offset=16}; & $imm 0 0xFFFEFF00L; & $op @{Op='store';s=1;t=0;Offset=20}; & $imm 0 $stack; & $op @{Op='store';s=1;t=0;Offset=24}; & $place 0 23 ($stacks+$stack*($t-1)); & $op @{Op='store';s=1;t=0;Offset=28}; & $op @{Op='syncht'}
                & $op @{Op='addi';d=0;s=16;i=28}; & $op @{Op='addi';d=1;s=16;i=64}; & $address 2 $entry; & $op @{Op='addi';d=3;s=16;i=0}; & $op @{Op='got-call';Import='qurt_thread_create';d=14}; & $op @{Op='store';s=16;t=0;Offset=32} } }
    & $place 0 23 1024; & $callBody
    if($Threads -gt 1){
        foreach($t in 1..($Threads-1)){ & $place 16 23 (1024+128*$t); & $label "whole_join_$t"; & $op @{Op='load';d=1;s=16;Offset=12}; & $unless0 1 "whole_joined_$t"
            & $op @{Op='pause';i=128}; & $jump "whole_join_$t"; & $label "whole_joined_$t"
            & $op @{Op='load';d=0;s=16;Offset=28}; & $op @{Op='addi';d=1;s=16;i=24}; & $op @{Op='got-call';Import='qurt_thread_join';d=14} }
        & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
    & $op @{Op='upcycle';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=1008}; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $op @{Op='store';s=23;t=0;Offset=44}
    foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
    if($Threads -gt 1){ foreach($kind in 'vector','plain'){
        & $label "whole_$kind"; & $op @{Op='allocframe';Bytes=16}; & $op @{Op='addi';d=16;s=0;i=0}
        if($kind -eq 'vector'){ & $op @{Op='imm';d=0;i=1}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
        & $op @{Op='addi';d=0;s=16;i=0}; & $callBody
        if($kind -eq 'vector'){ & $op @{Op='imm';d=0;i=3}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='trap0';i=0x55} }
        & $op @{Op='syncht'}; & $op @{Op='imm';d=1;i=1}; & $op @{Op='store';s=16;t=1;Offset=12}; & $op @{Op='imm';d=0;i=0}
        & $op @{Op='got-call';Import='qurt_thread_exit';d=14} } }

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
    & $op @{Op='store';s=22;t=17;Offset=($row-4)}; & $imm 0 $program.Count; & $op @{Op='add';d=20;s=20;t=0}; & $imm 0 ($row*$Threads); & $op @{Op='add';d=22;s=22;t=0}; & $op @{Op='addi';d=25;s=25;i=-1}; & $unless0 25 'whole_turn'
    foreach($r in $saved){ & $op @{Op='load-d';d=$r;s=29;Offset=($r-16)*4} }; & $op @{Op='dealloc-return'}
    # mark: r0 bytes into this turn's times.  tell: r0 where, r1 how far.  wait: until the thread that tells at r0 is as far as r1.  copy: to r0 from r1, r2 bytes; r3 times, r4 bytes further on in the one and r5 in the other each time
    & $label 'routine_mark'; & $op @{Op='add';d=2;s=22;t=0}; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=2;t=0;Offset=0}; & $op @{Op='return'}
    & $label 'routine_tell'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='syncht'}; & $op @{Op='store';s=0;t=1;Offset=0}; & $op @{Op='return'}
    & $label 'routine_wait'; & $op @{Op='add';d=1;s=1;t=20}; & $op @{Op='load';d=2;s=0;Offset=0}; & $op @{Op='gtu';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label='wait_long'}; & $op @{Op='return'}
    & $label 'wait_long'; & $op @{Op='addi';d=8;s=0;i=0}; & $op @{Op='addi';d=9;s=1;i=0}; & $op @{Op='hwticks';d=10}
    & $label 'wait_more'; & $op @{Op='pause';i=16}
    & $op @{Op='load';d=2;s=8;Offset=0}; & $op @{Op='gtu';d=0;s=9;t=2}; & $op @{Op='jump-p';u=0;Label='wait_more'}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='syncht'}; & $op @{Op='return'}
    & $label 'routine_copy'
    if($Threads -eq 1){ & $op @{Op='syncht'} }
        # Many pieces: a descriptor each, 32 bytes apart, as PowerML.DmaCopy.ps1 writes them. Each is linked behind the one before while the engine is already at work, so there is one wait for all.
        & $op @{Op='imm';d=8;i=1}; & $op @{Op='gtu';d=0;s=3;t=8}; & $op @{Op='jump-p';u=0;Label='copy_many'}; & $jump 'copy_whole'
        & $label 'copy_many'; & $imm 7 0x30000000L; & $op @{Op='or';d=7;s=2;t=7}; & $op @{Op='imm';d=9;i=0}; & $op @{Op='addi';d=6;s=24;i=0}
        & $op @{Op='store';s=6;t=9;Offset=0}; & $op @{Op='store';s=6;t=7;Offset=4}; & $op @{Op='store';s=6;t=1;Offset=8}; & $op @{Op='store';s=6;t=0;Offset=12}; & $op @{Op='release-at';s=6}; & $op @{Op='dmstart';s=6}
        & $op @{Op='addi';d=3;s=3;i=-1}; & $op @{Op='loop0-r';s=3;Label='copy_link'}
        & $label 'copy_link'; & $op @{Op='addi';d=8;s=6;i=32}; & $op @{Op='add';d=1;s=1;t=4}; & $op @{Op='add';d=0;s=0;t=5}
        & $op @{Op='store';s=8;t=9;Offset=0}; & $op @{Op='store';s=8;t=7;Offset=4}; & $op @{Op='store';s=8;t=1;Offset=8}; & $op @{Op='store';s=8;t=0;Offset=12}
        & $op @{Op='release-at';s=8}; & $op @{Op='dmlink';s=6;t=8}; & $op @{Op='addi';d=6;s=8;i=0}; & $op @{Op='endloop0'}; & $op @{Op='dmwait';d=0}; & $op @{Op='return'}
        & $label 'copy_whole'; & $op @{Op='addi';d=3;s=2;i=0}; & $op @{Op='addi';d=2;s=0;i=0}; & $op @{Op='addi';d=0;s=24;i=0}; foreach($step in (New-PowerMLDmaCopySteps -LabelPrefix 'whole_dma')){ $j.Add($step) }

    # The live generator's wrapper up to the job: power, fast memory, the locks, with this job's sizes, and its entry for weights that stay on the phone
    $w=[Collections.Generic.List[hashtable]]::new()
    $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $base=@($wrapper.Steps); [int]$start=-1; for([int]$i=0;$i -lt $base.Count;$i++){ if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){ $start=$i; break } }
        if($start -lt 0){ throw 'The wrapper has no connected_job.' }; $least=@(4,$layout.InputBytes,$layout.WeightBytes,$layout.ParameterBytes,$layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [long]$vtcm=$layout.VtcmBytes; [int]$asked=0; [int]$checked=0; [int]$lengths=0; [int]$paged=0; [int]$placed=0
        for([int]$i=0;$i -lt $start;$i++){ $step=$base[$i].Clone()
            if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){ [long]$v=$least[[int](($base[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$v -shr 16; $lengths++ }
            elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); [long]$new=-1
                if($step.x -eq 1 -and $v -eq $old){ $new=$vtcm; $asked++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$vtcm-1; $checked++ }
                if($new -ge 0){ $step.i=$new -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$new -shr 16 } }
            # The matrix unit names a tile and the next one, and both must lie in one page of fast memory, or the phone's chip stops the whole job. program.py places them so for
            # pages of 4 MB. The wrapper asks for no page size and would get 1 MB ones, so ask for 4 MB; and where fast memory doesn't start on such a page, give it back and run nothing.
            if($step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $base[$i+2].Op -eq 'got-call' -and $base[$i+2].Import -eq 'compute_resource_attr_set_vtcm_param_v2'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $paged++; continue }
            $w.Add($step)
            if($step.Op -eq 'label' -and $step.Name -eq 'vtcm_ok'){ $w.Add(@{Op='lo';x=15;i=0xFFFF}); $w.Add(@{Op='hi';x=15;i=0x3F}); $w.Add(@{Op='and';d=15;s=18;t=15}); $w.Add(@{Op='imm';d=14;i=0}); $w.Add(@{Op='eq';d=0;s=15;t=14}); $w.Add(@{Op='jump-p';u=0;Label='page_ok'})
                $w.Add(@{Op='eq';d=0;s=14;t=14}); $w.Add(@{Op='jump-p';u=0;Label='release'}); $w.Add(@{Op='label';Name='page_ok'}); $placed++ } }
        if($asked -ne 1 -or $checked -ne 1 -or $lengths -ne 5 -or $paged -ne 1 -or $placed -ne 1){ throw "The wrapper's sizes were not found ($asked, $checked, $lengths, $paged, $placed)." }
    [hashtable[]]$front=$w.ToArray()+$j.ToArray(); $front=@(Add-PowerMLResidentPayloadEntry -Steps $front -Layout ([pscustomobject]$layout))
    $all=[Collections.Generic.List[HexagonStep]]::new(); [Collections.Generic.List[hashtable]]$list=$front; [string[]]$labels=@()
    $make={ $all.Clear(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon,[object[]]$list.ToArray())); foreach($k in $kernels){ $all.AddRange([HexagonStep[]]$k) }; [HexagonLayout]::Create($script:Hexagon,$all.ToArray()) }
    $kernels=[Collections.Generic.List[object]]::new(); [int]$n=0
    foreach($one in $program.Routines){ $name,$spec=$one.Split('='); if($name -in 'copy','wait','tell','mark'){ $labels+="routine_$name" }else{ $labels+="body_$n"; $kernels.Add([HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op='label';Name="body_$n"}))); $kernels.Add([HexagonStep[]](Get-Kernel $name $spec)) }; $n++ }
    # Addresses of labels: a name on each place that asks for one, then the distances
    [int]$n=0; foreach($f in $far){ $list.Insert($list.IndexOf($f.Pc),@{Op='label';Name="asks_$n"}); $n++ }; $code=& $make
    [int]$n=0; foreach($f in $far){ [long]$d=($code.Labels[$f.To]-$code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i=$d -band 65535; $f.High.i=$d -shr 16; $n++ }; $code=& $make
    # The steps name routines by number; here they get their distance from the place that r19 holds.
    # The steps name routines by number; here they get their distance from the place that r19 holds.
    [long]$from=$code.Labels.whole_here; $where=[uint32[]]@(foreach($l in $labels){ [uint32](($code.Labels[$l]-$from) -band 0xFFFFFFFFL) })
    foreach($l in $lists){ $steps=[uint32[]]::new(8*$l.Steps); [Buffer]::BlockCopy($weights,$l.At,$steps,0,4*$steps.Length); for([int]$i=1;$i -lt $steps.Length;$i+=8){ $steps[$i]=$where[$steps[$i]] }; [Buffer]::BlockCopy($steps,0,$weights,$l.At,4*$steps.Length) }
    $made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all.ToArray()); [IO.File]::WriteAllBytes("$To/libkokoro_generator_tail_skel.so",$made.Bytes)
    [pscustomobject]$layout|Export-Clixml -LiteralPath "$To/runner-layout.clixml"; [pscustomobject]@{Threads=$Threads;Turns=$Turns;Ticks=$ticks;Row=$row;Head=$head}|Export-Clixml -LiteralPath "$To/times.clixml"
}
$clock.Restart(); New-Job 1 3 "$Out/one"; New-Job 6 20 "$Out/six"; "Libraries: $([int]$clock.Elapsed.TotalSeconds) s"
[IO.File]::WriteAllBytes("$Out/weights.bin",$weights); foreach($name in 'activations','tables'){ [IO.File]::WriteAllBytes("$Out/$name.bin",[byte[]]::new(4096)) }; [IO.File]::WriteAllBytes("$Out/answer-tiles.bin",$recipe.Answer)   # the runner wants the first two; this job has nothing in them

# ---- All as in layer.psd1?
[int]$wrong=0; foreach($name in $layer.Hashes.Keys|Sort-Object){ $hash=(Get-FileHash -LiteralPath "$Out/$name").Hash; if($hash -eq $layer.Hashes[$name]){ "OK     $name  $hash" }else{ $wrong++; "WRONG  $name  $hash, not $($layer.Hashes[$name])"; Remove-Item -LiteralPath "$Out/$name" } }
if($wrong){ throw "$wrong file(s) came out different and were removed. If it is a library, PSC has changed since: check out PSC at $($layer.Psc) and name its PSC.ps1 in `$env:POWERML_PSC." }
"Ready: $Out"
