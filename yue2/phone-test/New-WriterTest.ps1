#requires -Version 7.4
# YuE2's token writer as one job for the phone runner in PowerML: the lists of steps that New-WriterProgram.ps1 worked out, with PSC's row kernels.
#   -Data holds program.clixml and weights.bin. One thread copies weights into fast memory; four vector threads each go through a list of their own and wait where a step needs another thread's result.
#   -Queue keeps two copies on their way at once; without it each copy is waited for before the next.
#   -Emulate writes the same job for QEMU: Linux threads in place of QuRT's, and plain copies in place of the phone's DMA.
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$Data,[Parameter(Mandatory)][string]$PowerML,[Parameter(Mandatory)][string]$PscKernels,[switch]$Queue,[int]$Kept,[int]$Stop,[switch]$Emulate,[switch]$KeepWeights)
$ErrorActionPreference='Stop'
. "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"; . "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"; . "$PowerML/src/jobs/PowerML.StepJob.ps1"
. "$PowerML/src/hexagon/PowerML.Execution.ps1"; Import-PowerMLExecution $PowerML
foreach($part in 'Kernels','Rows'){ . "$PscKernels/$part.ps1" }
$program=Import-Clixml -LiteralPath "$Data/program.clixml"; [int]$threads=$program.Lists.Count; [int]$turns=$Kept ? $Kept : ($Stop ? $Stop : $program.Turns)
function Get-Kernel([string]$Name){
    [hashtable[]]$steps=switch($Name){
        'rowbytes'{ [RowKernels]::RowBytes($Name,$false) } 'rownorm'{ [RowKernels]::RowBytes($Name,$true) } 'query'{ [RowKernels]::HeadBytes($Name,$true,$false) } 'key'{ [RowKernels]::HeadBytes($Name,$true,$true) } 'value'{ [RowKernels]::HeadBytes($Name,$false,$true) }
        'gate'{ [RowKernels]::GateBytes($Name) } 'add'{ [RowKernels]::AddScaled($Name) } 'scores'{ [RowKernels]::HeadScores($Name) } 'sum'{ [RowKernels]::HeadSum($Name) } 'next'{ [RowKernels]::NextPosition($Name) }
        'copyvectors'{ $c=[StepList]::new($Name); $c.Loop(0,2,'v'); $c.Load('vload',0,1,0); $c.Store('vstore',0,0,0); $c.I('addi',1,1,128); $c.I('addi',0,0,128); $c.Op('endloop0'); $c.Op('return'); $c.Steps.ToArray() }
        default{ [RowKernels]::$Name($Name) } }
    ,[HexagonPackets]::Group($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,[object[]]$steps),[HexagonPacketOptions]::Create(4,31,$true))
}
# ---- The job: PSC's StepRunner goes through the lists. Its page comes first, then the tokens written, so that both come back together. This job has no matrix unit: thread 0 copies, the others
# have the vectors. The page keeps the copying engine's requests before the times, and word 24 of the six places is 1 once that engine runs.
[int]$row=256; if(8*$program.Marks+8 -gt $row){ throw 'A row of times is too short.' }; [int]$answers=8*$program.Room
# Its own routines, as steps of the runner's: they may use r0 to r15, r17 counts the ticks spent waiting, r27 is the six places.
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$unless0={ param([int]$r,[string]$to) & $op @{Op='imm';d=0;i=0}; & $op @{Op='gtu';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # clobbers r0
$load={ param([int]$d,[int]$s,[int]$at) & $op @{Op='load';d=$d;s=$s;Offset=$at} }; $store={ param([int]$s,[int]$at,[int]$t) & $op @{Op='store';s=$s;t=$t;Offset=$at} }
# send: request r0, to r1 from r2, r3 bytes, after request r4.  landed: until request r0 is done
& $label 'whole_send'
if($Emulate){ & $op @{Op='lsr-i';d=3;s=3;i=6}; & $op @{Op='loop0-r';s=3;Label='send_one'}; & $label 'send_one'; foreach($e in 0..7){ & $op @{Op='load-d';d=4;s=2;Offset=(8*$e)}; & $op @{Op='store-d';s=1;t=4;Offset=(8*$e)} }; & $op @{Op='addi';d=1;s=1;i=64}; & $op @{Op='addi';d=2;s=2;i=64}; & $op @{Op='endloop0'}; & $op @{Op='return'}; & $label 'whole_landed'; & $op @{Op='return'} }
else{ & $op @{Op='imm';d=5;i=0}; & $store 0 0 5; & $imm 5 0x30000000L; & $op @{Op='or';d=5;s=5;t=3}; & $store 0 4 5; & $store 0 8 2; & $store 0 12 1; & $op @{Op='dccleana';s=0}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=0}
    # Both ways are in every job, so that the weights' file, which holds the routines' addresses, serves both.
    & $op @{Op='addi';d=6;s=0;i=0}; & $op @{Op='imm';d=7;i=[int][bool]$Queue}; & $unless0 7 'send_queue'
    & $op @{Op='hwticks';d=10}; & $op @{Op='dmstart';s=6}; & $op @{Op='dmwait';d=0}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='return'}
    & $label 'send_queue'; & $load 5 27 24; & $unless0 5 'send_after'; & $op @{Op='dmstart';s=6}; & $op @{Op='imm';d=5;i=1}; & $store 27 24 5; & $op @{Op='return'}; & $label 'send_after'; & $op @{Op='dmlink';s=4;t=6}; & $op @{Op='dmpoll';d=0}; & $op @{Op='return'}
    & $label 'whole_landed'; & $op @{Op='imm';d=7;i=[int][bool]$Queue}; & $op @{Op='addi';d=8;s=0;i=0}; & $unless0 7 'landed_look'; & $op @{Op='return'}
    & $label 'landed_look'; & $op @{Op='hwticks';d=10}; & $label 'landed_more'; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=8}; & $op @{Op='syncht'}; & $load 2 8 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $unless0 2 'landed_done'; & $op @{Op='pause';i=16}; & $jump 'landed_more'
    & $label 'landed_done'; & $op @{Op='hwticks';d=0}; & $op @{Op='sub';d=0;s=0;t=10}; & $op @{Op='add';d=17;s=17;t=0}; & $op @{Op='return'} }
# put: r1 at r0.  take: the token of place r2 in the list r1, to r0.  keep: the answer at r1 and its number in r3, to place r2 - 1 of r0.  clean: r1 lines from r0 out of the caches
& $label 'whole_put'; & $store 0 0 1; & $op @{Op='return'}
& $label 'whole_take'; & $load 3 2 0; & $op @{Op='asl-i';d=3;s=3;i=2}; & $op @{Op='add';d=3;s=3;t=1}; & $load 3 3 0; & $store 0 0 3; & $op @{Op='return'}
& $label 'whole_keep'; & $load 4 2 0; & $op @{Op='addi';d=4;s=4;i=-1}; & $op @{Op='asl-i';d=4;s=4;i=3}; & $op @{Op='add';d=0;s=0;t=4}; & $load 5 1 0; & $store 0 0 5; & $op @{Op='asl-i';d=5;s=5;i=2}; & $op @{Op='add';d=5;s=5;t=3}; & $load 5 5 0; & $store 0 4 5; & $op @{Op='return'}
& $label 'whole_clean'; if(!$Emulate){ & $op @{Op='loop0-r';s=1;Label='clean_one'}; & $label 'clean_one'; & $op @{Op='dccleana';s=0}; & $op @{Op='addi';d=0;s=0;i=32}; & $op @{Op='endloop0'}; & $op @{Op='syncht'} }; & $op @{Op='return'}

[string[]]$own='send','landed','put','take','keep','clean'
$once=$program.KeptSteps; if(!$Kept){ $once=$program.Once.Steps }
$runner=[StepRunner]::new($threads,[StepPhase[]]@([StepPhase]::new([long[]]@($program.Lists.At),[int[]]@($program.Lists.Steps),$turns,$program.Count)),$row,$program.Tensors,@{Patience=($Emulate ? 200*$script:StepPatience : $script:StepPatience);Emulate=[bool]$Emulate;Matrix=$false;Once=[long[]]($program.Once.At,$once);Own=$program.Ticks-4096;More=$j.ToArray();MoreNames=$own})
$packed=@(foreach($one in $program.Routines){ if($one -cnotin $own+@('tell','wait','mark','copy')){ ,(Get-Kernel $one) } })
$file=[IO.File]::OpenRead("$Data/weights.bin"); $front=[byte[]]::new($program.Front); $file.ReadExactly($front,0,$front.Length); $file.Dispose()
$job=New-PowerMLStepJob -Runner $runner -Routines $program.Routines -Kernels $packed -Given $front -GivenBytes $program.Weights -LinkOnce $program.KeptSteps -Fast $program.Fast -OutputBytes (($runner.Small+$program.Records+4095) -band -4096L) -AnswerEnd ($runner.Head+$answers) -AnyPage
# Fast memory is asked for with no page size, and the phone may then give pages of 1 MB. Only the matrix unit, gathers and scatters need what they touch to lie in one page: this job has none of them, and must not get any without a page size.
[int[]]$codes=@(foreach($kind in $script:Hexagon.ByName.Keys){ if($kind -match 'mxmem|^hmx|gather|scatter'){ [HexagonStep]::FromTables($script:Hexagon,[object[]]@(,@{Op=$kind}))[0].Op } }); if($codes.Count -lt 4){ throw 'The matrix operations were not found in the catalog.' }
[object[]]$paged=@($job.Steps.Where({ $_.Op -in $codes })); if($paged.Count){ throw "$($paged.Count) operations need their fast memory in one page." }; "operations that need one page ($($codes.Count) kinds looked for): 0 of $($job.Steps.Count)"
$null=New-Item -ItemType Directory -Force -Path $Out; [IO.File]::WriteAllBytes("$Out/front.bin",$job.Weights); [IO.File]::WriteAllText("$Out/runner.txt",$runner.Write()); [IO.File]::WriteAllBytes("$Out/$($Emulate ? 'job.packed.bin' : 'libkokoro_generator_tail_skel.so')",$job.Library)
$job.Layout|Export-Clixml -LiteralPath "$Out/runner-layout.clixml"; [pscustomobject][ordered]@{Threads=$threads;Turns=$turns;Ticks=$job.Ticks;Row=$row;Head=$job.Head;Marks=$program.Marks;Prompt=$program.Prompt;From=$($Kept ? $program.KeptFrom : 0);Queue=[bool]$Queue}|Export-Clixml -LiteralPath "$Out/test.clixml"
($job.Layout.PSObject.Properties|ForEach-Object{ "$($_.Name)=$($_.Value)" }) -join ' '
