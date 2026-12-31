#requires -Version 7.4
# A model's lists of steps as one job for the phone: PSC's StepRunner (transfer/hexagon-kernels/Runner.ps1) behind this repository's wrapper, which asks for power and fast memory and takes
# the locks. Every model that goes through lists uses this. Needs PowerML.ResBlockRun.ps1, PowerML.ResidentPayload.ps1 and Runner.ps1.

# How long a thread waits for another before the job gives up, in ticks of 19.2 MHz: a second, as Kokoro's generator does. For QEMU, which counts packets
# and is slow, jobs take 200 times that.
$script:StepPatience=19200000

# Runner: a [StepRunner]. Routines: their names, in the order that the lists number them. Kernels: one for each that isn't the runner's own, packed. Given: the bytes with the lists in them,
# which are left as they are, and which can be only the front of GivenBytes. Fast: fast memory in bytes. OutputBytes: what the job writes in, from its page on. AnswerEnd: how much of that comes back.
# LinkOnce: how many steps of the runner's Once to put addresses in, where another job uses more of them than this one. AnyPage: for a job without the matrix unit, gathers and scatters, which
# alone need what they touch to lie in one page of fast memory; the others ask for pages of 4 MB.
function New-PowerMLStepJob {
    param([Parameter(Mandatory)]$Runner,[Parameter(Mandatory)][string[]]$Routines,[Parameter(Mandatory)][object[]]$Kernels,[Parameter(Mandatory)][byte[]]$Given,
        [Parameter(Mandatory)][long]$Fast,[Parameter(Mandatory)][long]$OutputBytes,[Parameter(Mandatory)][long]$AnswerEnd,[long]$GivenBytes=$Given.Length,[int]$LinkOnce,[switch]$AnyPage)
    [string]$wrong=$Runner.Check($Routines,$Given); if($wrong){ throw "The threads could not all get to the end. $wrong" }
    $layout=[pscustomobject][ordered]@{Tiles=1;InputBytes=4096;WeightBytes=$GivenBytes;ParameterBytes=4096;OutputBytes=$OutputBytes;VtcmBytes=$Fast;PcmOffset=0;Samples=$AnswerEnd/2;ResidentPayloads=$true}
    [hashtable[]]$front=$Runner.Job(); if(!$Runner.Emulate){ $front=@(Add-PowerMLResidentPayloadEntry -Steps ([hashtable[]]((Get-PowerMLStepWrapper $layout -AnyPage:$AnyPage)+$front)) -Layout $layout) }
    [byte[]]$bytes=$Given.Clone(); $all,$code=$Runner.Link([HexagonStep].Assembly,$script:Hexagon,$front,$Routines,$Kernels,$bytes,$LinkOnce)
    [byte[]]$library=if($Runner.Emulate){ [StepRunner]::Image([HexagonStep].Assembly,$script:Hexagon,$all,$code) }else{ [HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',$all).Bytes }
    [int]$turns=0; foreach($p in $Runner.Phases){ $turns+=$p.Turns }
    [pscustomobject]@{Library=$library;Weights=$bytes;Layout=$layout;Threads=$Runner.Threads;Turns=$turns;Ticks=$Runner.Ticks;Row=$Runner.Row;Head=$Runner.Head;Runner=$Runner;Steps=$all}
}

# The wrapper up to the job, with this job's sizes in place of its own.
function Get-PowerMLStepWrapper($Layout,[switch]$AnyPage) {
    $w=[Collections.Generic.List[hashtable]]::new(); $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $base=@($wrapper.Steps); [int]$start=-1; for([int]$i=0;$i -lt $base.Count;$i++){ if($base[$i].Op -eq 'label' -and $base[$i].Name -eq 'connected_job'){ $start=$i; break } }
    if($start -lt 0){ throw 'The wrapper has no connected_job.' }; $least=@(4,$Layout.InputBytes,$Layout.WeightBytes,$Layout.ParameterBytes,$Layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [long]$vtcm=$Layout.VtcmBytes; [int]$asked=0; [int]$checked=0; [int]$lengths=0; [int]$paged=0; [int]$placed=0
    for([int]$i=0;$i -lt $start;$i++){ $step=$base[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $base[$i-1].Op -eq 'load' -and $base[$i-1].s -eq 3){ [long]$v=$least[[int](($base[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$v -shr 16; $lengths++ }
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $base[$i+1].Op -eq 'hi' -and $base[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$base[$i+1].i -shl 16); [long]$new=-1
            if($step.x -eq 1 -and $v -eq $old){ $new=$vtcm; $asked++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$vtcm-1; $checked++ }
            if($new -ge 0){ $step.i=$new -band 65535; $base[$i+1]=$base[$i+1].Clone(); $base[$i+1].i=$new -shr 16 } }
        # The matrix unit names a tile and the next one, and both must lie in one page of fast memory, or the phone's chip stops the whole job. The planners place them so for pages of 4 MB.
        # The wrapper asks for no page size and would get 1 MB ones, so ask for 4 MB; and where fast memory doesn't start on such a page, give it back and run nothing.
        if(!$AnyPage -and $step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $base[$i+2].Op -eq 'got-call' -and $base[$i+2].Import -eq 'compute_resource_attr_set_vtcm_param_v2'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $paged++; continue }
        $w.Add($step)
        if(!$AnyPage -and $step.Op -eq 'label' -and $step.Name -eq 'vtcm_ok'){ $w.Add(@{Op='lo';x=15;i=0xFFFF}); $w.Add(@{Op='hi';x=15;i=0x3F}); $w.Add(@{Op='and';d=15;s=18;t=15}); $w.Add(@{Op='imm';d=14;i=0}); $w.Add(@{Op='eq';d=0;s=15;t=14}); $w.Add(@{Op='jump-p';u=0;Label='page_ok'})
            $w.Add(@{Op='eq';d=0;s=14;t=14}); $w.Add(@{Op='jump-p';u=0;Label='release'}); $w.Add(@{Op='label';Name='page_ok'}); $placed++ } }
    if($asked -ne 1 -or $checked -ne 1 -or $lengths -ne 5 -or $paged -ne [int]!$AnyPage -or $placed -ne [int]!$AnyPage){ throw "The wrapper's sizes were not found ($asked, $checked, $lengths, $paged, $placed)." }
    return $w.ToArray()
}

# Why a job gave up: which thread was at which step and waited for whom. From the text that [StepRunner].Write gave, the page that came back, and the bytes with the lists in them.
function Get-PowerMLStepStall([string]$Root,[string]$Runner,[byte[]]$Page,[byte[]]$Given) {
    if(-not ('StepRunner' -as [type])){ if(-not (Get-Command Get-PowerMLPsc -ErrorAction Ignore)){ . "$Root/src/hexagon/PowerML.Psc.ps1" }; $from=Join-Path (Split-Path (Get-PowerMLPsc $Root).Path) 'transfer/hexagon-kernels'; . "$from/Kernels.ps1"; . "$from/Runner.ps1" }
    [StepRunner]::Read([IO.File]::ReadAllText($Runner)).Explain($Page,$Given)
}
