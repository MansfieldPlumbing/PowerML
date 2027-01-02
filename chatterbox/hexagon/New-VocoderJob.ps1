#requires -Version 7.7

<#
.SYNOPSIS
Builds Chatterbox's vocoder for the phone's Hexagon chip, for any mel of up to so many frames.

.DESCRIPTION
Writes the vocoder down as calls (Chatterbox.Program.ps1 with PSC's ProgramBuilder), shares them between threads (PSC's ProgramPlan) and packs all of it as one job for this
repository's phone runner, tools/Invoke-GeneratorTailProbe.ps1. The mel and the source's spectra have places of their own in weights.bin: [ChatterboxProgram]::Fill puts a passage
there, and nothing else changes from one passage to the next.

What it makes in -Out:
  weights.bin                  weights, their tables, blank places for the mel and the spectra, the kernels' records, and the lists of steps for one thread and for six
  slots.clixml                 where those places are, and the answer's rows and steps
  one, six                     the Hexagon library that goes through the lists, on one thread and on six; layout.txt, runner.txt and runner-layout.clixml say where things stand
  activations.bin, tables.bin  4 KB of zeros each: the runner wants them, the job doesn't read them

Fast memory: the job asks the phone for 8 MB in pages of 4 MB. The matrix unit reads two tiles at a time, both must lie in one page, and a phone gives pages of 1 MB when none are
asked for. The builder keeps each tensor inside one page and refuses a program that would read across.

-Largest has the largest value of each channel of each tensor, as Get-ChatterboxTops gives them. -Emulate also writes emulate/, the same job for QEMU, with Linux threads in place of
QuRT's and plain copies in place of the phone's DMA. The runner for that is in pull request 19: it is C, and stays out of this repository.

-Patience is how long a thread waits for another before the job gives up, in ticks of 19.2 MHz: a second. 0 waits for ever.
#>
param([Parameter(Mandatory)][string] $Weights, [Parameter(Mandatory)][Collections.IDictionary] $Largest, [int] $Frames = 256, [Parameter(Mandatory)][string] $Out, [switch] $Emulate, [long] $Patience = 19200000)
$ErrorActionPreference='Stop'; $root=(Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $Out=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out); $library=$Out; $null=[IO.Directory]::CreateDirectory($library)
. "$root/Invoke-HexagonDevelopment.ps1"; . "$root/src/jobs/PowerML.ResBlockRun.ps1"; . "$root/src/jobs/PowerML.ResidentPayload.ps1"; . "$root/src/jobs/PowerML.StepJob.ps1"; . "$root/chatterbox/Chatterbox.Generator.ps1"; . "$PSScriptRoot/Chatterbox.Program.ps1"
$kernelFolder=Join-Path (Split-Path (Get-PowerMLPsc $root).Path) 'transfer/hexagon-kernels'; if(!(Test-Path -LiteralPath "$kernelFolder/Builder.ps1")){ throw 'This needs a whole PSC checkout beside this one, with transfer/hexagon-kernels/Builder.ps1 in it.' }
. "$root/src/hexagon/PowerML.Execution.ps1"; Import-PowerMLExecution $root
foreach($part in 'Kernels','Layouts','Norms','Matrix','Builder'){ . "$kernelFolder/$part.ps1" }

# ---- The vocoder as calls, and who does which when. 2.6 MB of fast memory hold weights; results of 64 tile blocks wait in one of two places to be joined
$net=[ProgramBuilder]::new([HexagonStep].Assembly,8MB,2726912,64,2); $voice=[ChatterboxProgram]::new($net,(Read-ChatterboxWeights $Weights),$Largest,$Frames)
$plan=[ProgramPlan]::Create($net.Calls.ToArray(),4,400); [long]$answerAt=$voice.Answer-2*[ProgramBuilder]::Memory; [long]$answerBytes=2048L*$voice.AnswerTiles
'{0} calls, {1:0.00} million matrix products, {2:0.0} million packets expected, {3:0.00} MB of tensors in fast memory' -f $net.Calls.Count,($net.Products/1e6),($net.Packets/1e6),($net.FastUsed/1MB)
[pscustomobject]@{Frames=$Frames;Slots=$voice.Slots.ToArray();Rows=$voice.AnswerRows;Step=[double[]]$voice.AnswerStep[0..17]}|Export-Clixml -LiteralPath "$library/slots.clixml" -Depth 4

# ---- weights.bin: what is given, the records, and the lists of steps. A step is eight words: which memory each argument is in (three bits each), the routine, six arguments.
#   Memories: 0 none, a plain number; 1 given; 2 room outside fast memory; 3 fast memory; 4 records; 5 how far each thread is
[string[]]$routines=@('copy','wait','tell','mark')+@($net.Names|Where-Object{ $_ -cne 'copy' })+@('copyvectors'); $number=[Collections.Generic.Dictionary[string,int]]::new(); foreach($name in $routines){ $number.Add($name,$number.Count) }
$file=[IO.MemoryStream]::new(); $pad={ while($file.Length%4096){ $file.WriteByte(0) } }; $net.Given.WriteTo($file); & $pad; [long]$given=$file.Length; $net.Records.WriteTo($file); & $pad; [long]$recordBytes=$file.Length-$given; [int]$stages=$voice.Stages.Count
$entry={ param([string]$name,[int[]]$memory,[long[]]$value) $q=[uint32[]]::new(8); $q[1]=$number[$name]; for([int]$k=0;$k -lt $value.Length;$k++){ $q[0]=$q[0] -bor ([uint32]$memory[$k] -shl (3*$k)); $q[2+$k]=[uint32]($value[$k] -band 0xFFFFFFFFL) }; $b=[byte[]]::new(32); [Buffer]::BlockCopy($q,0,$b,0,32); $file.Write($b,0,32) }
$mark={ param([int]$n) & $entry mark 0 (8*$n) }; $told={ param([string]$what,[int]$thread,[long]$count) & $entry $what 5,0 (128*($thread+1)),$count }; $records={ & $entry copyvectors 4,1,0 0,$given,($recordBytes/128) }   # kernels read records through the cache, so a thread copies them
$begins=[Collections.Generic.Dictionary[int,int]]::new(); for([int]$n=0;$n -lt $stages;$n++){ $begins[[int]$voice.Stages[$n][1]]=$n+1 }
$lists=[Collections.Generic.List[object]]::new(); $list={ param([scriptblock]$write) [long]$from=$file.Length; . $write; $lists.Add([pscustomobject]@{At=$from;Steps=($file.Length-$from)/32}) }
& $list { & $mark 0; & $records; for([int]$n=0;$n -lt $net.Calls.Count;$n++){ $c=$net.Calls[$n]; if($begins.ContainsKey($n)){ & $mark $begins[$n] }; & $entry $net.Names[$c.Routine] $c.Memories $c.Values }; & $mark ($stages+1) }
foreach($thread in 0..5){ & $list { & $mark 0; if($thread -eq 1){ & $records; & $told tell 1 1 }else{ & $told wait 1 1 }                    # what comes before the plan's first call counts as one step
        foreach($e in $plan.Lists[$thread]){ if($e.Kind -eq 'Call'){ $c=$plan.Calls[$e.Of]; & $entry $net.Names[$c.Routine] $c.Memories $c.Values }else{ & $told ($e.Kind -eq 'Wait' ? 'wait' : 'tell') $e.Of ($e.Count+1) } }
        foreach($n in 1..($stages+1)){ & $mark $n } } }
& $pad; [byte[]]$bytes=$file.ToArray(); [int]$count=$net.Calls.Count+3; [string[]]$layerNames=@('records')+@($voice.Stages|ForEach-Object{ $_[0] })

# One vector or matrix kernel as steps, packed
$emit={ param([string]$name)
    if($name -ceq 'copyvectors'){ $c=[StepList]::new($name); $c.Loop(0,2,'v'); $c.Load('vload',0,1,0); $c.Store('vstore',0,0,0); $c.I('addi',1,1,128); $c.I('addi',0,0,128); $c.Op('endloop0'); $c.Op('return'); $made=$c.Steps.ToArray() }else{ $made=$net.Routines[$net.Names.IndexOf($name)] }
    if($made.GetType().Name -ceq 'HexagonMatrixKernel'){ return ,[HexagonMatrixBuilder]::Build($script:Hexagon,$name.Replace(' ','_').Replace('-','m'),$made) }
    ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$made),[HexagonPacketOptions]::Create(4,15,$true)) }

$packed=@(foreach($one in $routines){ if($one -cnotin 'copy','wait','tell','mark'){ ,(& $emit $one) } })

# ---- One job: the library, or with -Emulate the same code for QEMU, and what each routine's number in this job's lists became. PSC's StepRunner goes through the lists, a thread for each.
function New-VocoderJob([string]$Folder,[ValidateSet(1,6)][int]$Threads,[int]$Turns,[switch]$Emulate){
[int]$row=320; if(8*($layerNames.Count+1)+8 -gt $row){ throw 'A row of times is too short.' }; [object[]]$mine=if($Threads -eq 1){ ,$lists[0] }else{ $lists.GetRange(1,6) }
$runner=[StepRunner]::new($Threads,[StepPhase[]]@([StepPhase]::new([long[]]$mine.At,[int[]]$mine.Steps,$Turns,$count)),$row,$net.Room,@{Patience=($Emulate ? 200*$Patience : $Patience);Emulate=[bool]$Emulate}); [long]$outBytes=($runner.Small+$recordBytes+4095) -band -4096L
$job=New-PowerMLStepJob -Runner $runner -Routines $routines -Kernels $packed -Given $script:bytes -Fast $net.Fast -OutputBytes $outBytes -AnswerEnd ($runner.Head+$answerAt+$answerBytes); $script:bytes=$job.Weights
$null=New-Item -ItemType Directory -Force -Path $Folder; [IO.File]::WriteAllBytes("$Folder/$($Emulate ? 'job.bin' : 'libkokoro_generator_tail_skel.so')",$job.Library); [IO.File]::WriteAllText("$Folder/runner.txt",$runner.Write()); if(!$Emulate){ $job.Layout|Export-Clixml -LiteralPath "$Folder/runner-layout.clixml" }
# At and Bytes: the answer, from the head on. Row: bytes of a thread's times in a turn, from Ticks on
[IO.File]::WriteAllLines("$Folder/layout.txt",[string[]]@("Threads=$Threads","Turns=$Turns","Ticks=$($job.Ticks)","Row=$row","Head=$($job.Head)","At=$answerAt","Bytes=$answerBytes","Layers=$($layerNames -join ', ')","FastBytes=$($job.Layout.VtcmBytes)","OutputBytes=$outBytes"))
}
# Both libraries hold their kernels in other places, so each job writes its own lists' distances into the one weights.bin.
if($Emulate){ $plain=[byte[]]$bytes.Clone() }; New-VocoderJob "$library/one" 1 3; New-VocoderJob "$library/six" 6 5; [IO.File]::WriteAllBytes("$library/weights.bin",$bytes); foreach($name in 'activations','tables'){ [IO.File]::WriteAllBytes("$library/$name.bin",[byte[]]::new(4096)) }
if($Emulate){ $bytes=$plain; New-VocoderJob "$library/emulate" 6 2 -Emulate; [IO.File]::WriteAllBytes("$library/emulate/weights.bin",$bytes) }
Get-ChildItem -LiteralPath $library -Recurse -File|ForEach-Object{ '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName).Hash.Substring(0,16),[IO.Path]::GetRelativePath($Out,$_.FullName).Replace('\','/') }
