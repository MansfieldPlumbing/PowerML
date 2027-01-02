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
.PARAMETER Emulate
Also writes emulate/, the same job for QEMU with Linux threads and plain copies. Its answer must have the SHA-256 that layer.psd1 calls Answer.
#>
param([string]$Out,[string]$Published,[switch]$Emulate)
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
. "$root/Invoke-HexagonDevelopment.ps1"; . "$root/src/jobs/PowerML.ResBlockRun.ps1"; . "$root/src/jobs/PowerML.ResidentPayload.ps1"; . "$root/src/jobs/PowerML.StepJob.ps1"
$psc=$script:Psc; [string]$kernels=Join-Path (Split-Path $psc.Path) 'transfer/hexagon-kernels'; [string[]]$parts='Kernels','Layouts','Norms','Matrix'
if(!(Test-Path -LiteralPath $kernels)){ throw "PSC's kernels are not beside $($psc.Path). Clone https://github.com/MansfieldPlumbing/PSC beside this checkout." }
. "$root/src/hexagon/PowerML.Execution.ps1"; Import-PowerMLExecution $root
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

# ---- 3. The phone's libraries: PSC's kernels and runner behind this repository's wrapper
# PSC's StepRunner goes through the lists, a thread for each. A thread that waits a second for another gives up, and the page says why.
$packed=@(foreach($one in $program.Routines){ $name,$spec=$one.Split('='); if($name -cnotin 'copy','wait','tell','mark'){ ,(Get-Kernel $name $spec) } }); [string[]]$routines=$program.Routines.ForEach({ $_.Split('=')[0] })
function New-Job([int]$Threads,[int]$Turns,[string]$To,[switch]$Emulate){
    [int]$row=320; if(8*($program.Layers.Count+1)+8 -gt $row){ throw 'A row of times is too short.' }; [object[]]$lists=if($Threads -eq 1){ $program.One }else{ $program.Six }
    $runner=[StepRunner]::new($Threads,[StepPhase[]]@([StepPhase]::new([long[]]$lists.At,[int[]]$lists.Steps,$Turns,$program.Count)),$row,$program.Room,@{Patience=($Emulate ? 200*$script:StepPatience : $script:StepPatience);Emulate=[bool]$Emulate})
    $job=New-PowerMLStepJob -Runner $runner -Routines $routines -Kernels $packed -Given $script:weights -Fast $program.Fast -OutputBytes (($runner.Small+$program.Records+$program.More+4095) -band -4096L) -AnswerEnd ($runner.Head+$program.Answer); $script:weights=$job.Weights
    $null=New-Item -ItemType Directory -Force -Path $To; [IO.File]::WriteAllText("$To/runner.txt",$runner.Write())
    if($Emulate){ [IO.File]::WriteAllBytes("$To/job.bin",$job.Library); [IO.File]::WriteAllLines("$To/layout.txt",[string[]]@("Threads=$Threads","Turns=$Turns","Head=$($job.Head)","At=0","Bytes=$($program.Answer)","FastBytes=$($program.Fast)","OutputBytes=$($job.Layout.OutputBytes)")); return }
    [IO.File]::WriteAllBytes("$To/libkokoro_generator_tail_skel.so",$job.Library); $job.Layout|Export-Clixml -LiteralPath "$To/runner-layout.clixml"; [pscustomobject]@{Threads=$Threads;Turns=$Turns;Ticks=$job.Ticks;Row=$row;Head=$job.Head}|Export-Clixml -LiteralPath "$To/times.clixml"
}
if($Emulate){ $plain=[byte[]]$weights.Clone() }
$clock.Restart(); New-Job 1 3 "$Out/one"; New-Job 6 20 "$Out/six"; "Libraries: $([int]$clock.Elapsed.TotalSeconds) s"
[IO.File]::WriteAllBytes("$Out/weights.bin",$weights); if($Emulate){ $weights=$plain; New-Job 6 1 "$Out/emulate" -Emulate; [IO.File]::WriteAllBytes("$Out/emulate/weights.bin",$weights) }; foreach($name in 'activations','tables'){ [IO.File]::WriteAllBytes("$Out/$name.bin",[byte[]]::new(4096)) }; [IO.File]::WriteAllBytes("$Out/answer-tiles.bin",$recipe.Answer)   # the runner wants the first two; this job has nothing in them

# ---- All as in layer.psd1?
[int]$wrong=0; foreach($name in $layer.Hashes.Keys|Sort-Object){ $hash=(Get-FileHash -LiteralPath "$Out/$name").Hash; if($hash -eq $layer.Hashes[$name]){ "OK     $name  $hash" }else{ $wrong++; "WRONG  $name  $hash, not $($layer.Hashes[$name])"; Remove-Item -LiteralPath "$Out/$name" } }
if($wrong){ throw "$wrong file(s) came out different and were removed. If it is a library, PSC has changed since: check out PSC at $($layer.Psc) and name its PSC.ps1 in `$env:POWERML_PSC." }
"Ready: $Out"
