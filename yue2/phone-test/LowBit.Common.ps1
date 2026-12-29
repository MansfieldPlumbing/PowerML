# What New-LowBitCheck.ps1 and New-FeedTest.ps1 share: short names for writing Hexagon steps, the phone wrapper with a job's own sizes, the one replaced instruction, the run on the phone.
# Dot-source it with $PowerML set. The steps gather in $j.
$j=[Collections.Generic.List[hashtable]]::new(); $op={ param([hashtable]$One) $j.Add($One) }; $label={ param([string]$n) $j.Add(@{Op='label';Name=$n}) }
$imm={ param([int]$r,[long]$v) $u=$v -band 0xFFFFFFFFL; $j.Add(@{Op='lo';x=$r;i=$u -band 65535}); $j.Add(@{Op='hi';x=$r;i=$u -shr 16}) }
$place={ param([int]$r,[int]$from,[long]$offset) [int]$with=$r -eq $from ? 15 : $r; & $imm $with $offset; & $op @{Op='add';d=$r;s=$from;t=$with} }   # r15 is lost where both are the same
$read={ param([int]$d,[int]$s,[int]$o) & $op @{Op='load';d=$d;s=$s;Offset=$o} }; $write={ param([int]$s,[int]$o,[int]$t) & $op @{Op='store';s=$s;t=$t;Offset=$o} }
$when={ param([int]$r,[int]$is,[string]$to) & $op @{Op='imm';d=0;i=$is}; & $op @{Op='eq';d=0;s=$r;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }   # r0 is lost
$jump={ param([string]$to) & $op @{Op='eq';d=0;s=0;t=0}; & $op @{Op='jump-p';u=0;Label=$to} }
$copy={ & $op @{Op='got-call';Import='memcpy';d=14} }
$enter={ param([int]$room) & $op @{Op='allocframe';Bytes=(48+$room)}; foreach($k in 0..5){ & $op @{Op='store-d';s=29;t=(16+2*$k);Offset=(8*$k)} } }
$leave={ foreach($k in 0..5){ & $op @{Op='load-d';d=(16+2*$k);s=29;Offset=(8*$k)} }; & $op @{Op='dealloc-return'} }
# The last eight bits of the weight load's instruction word, from LLVM's HexagonDepInstrInfo.td
$loads=@{c=0xE2;ubit=0xE3;sbit=0xE4;sc=0xF0;sm=0xF1}
$bitsOf=@{b=8;n=4;c=2;sc=2;ubit=1;sbit=1;sm=8}

function Get-LowBitFront([hashtable[]]$Job,[Collections.IDictionary]$Layout){
    # The phone wrapper up to the job, as in New-MemoryProbe.ps1: this job's sizes, fast memory in pages of 4 MB, and the entry for data that stays on the phone; then the job
    $w=[Collections.Generic.List[hashtable]]::new(); $wrapper=New-PowerMLResBlockRunSteps -Frames 32 -Kernel 11 -WrapperOnly; $steps=@($wrapper.Steps); [int]$start=-1
    for([int]$i=0;$i -lt $steps.Count;$i++){ if($steps[$i].Op -eq 'label' -and $steps[$i].Name -eq 'connected_job'){ $start=$i; break } }; if($start -lt 0){ throw 'The wrapper has no connected_job.' }
    $least=@(4,$Layout.InputBytes,$Layout.WeightBytes,$Layout.ParameterBytes,$Layout.OutputBytes); [long]$old=$wrapper.Layout.VtcmBytes; [int[]]$found=0,0,0,0
    for([int]$i=0;$i -lt $start;$i++){ $step=$steps[$i].Clone()
        if($step.Op -eq 'lo' -and $step.x -eq 1 -and $i -ge 2 -and $steps[$i-1].Op -eq 'load' -and $steps[$i-1].s -eq 3){ [long]$v=$least[[int](($steps[$i-1].Offset-4)/8)]-1; $step.i=$v -band 65535; $steps[$i+1]=$steps[$i+1].Clone(); $steps[$i+1].i=$v -shr 16; $found[2]++ }
        elseif($step.Op -eq 'lo' -and $i+1 -lt $start -and $steps[$i+1].Op -eq 'hi' -and $steps[$i+1].x -eq $step.x){ [long]$v=[long]$step.i -bor ([long]$steps[$i+1].i -shl 16); [long]$new=-1
            if($step.x -eq 1 -and $v -eq $old){ $new=$Layout.VtcmBytes; $found[0]++ }elseif($step.x -eq 15 -and $v -eq $old-1){ $new=$Layout.VtcmBytes-1; $found[1]++ }
            if($new -ge 0){ $step.i=$new -band 65535; $steps[$i+1]=$steps[$i+1].Clone(); $steps[$i+1].i=$new -shr 16 } }
        if($step.Op -eq 'imm' -and $step.d -eq 2 -and $step.i -eq 0 -and $steps[$i+1].Op -eq 'imm' -and $steps[$i+1].d -eq 3 -and $i -ge 2 -and $steps[$i-1].Op -eq 'hi' -and $steps[$i-1].x -eq 1 -and $steps[$i-2].Op -eq 'lo'){ $w.Add(@{Op='lo';x=2;i=0}); $w.Add(@{Op='hi';x=2;i=0x40}); $found[3]++; continue }
        $w.Add($step) }
    if("$found" -ne '1 1 5 1'){ throw "The wrapper's sizes were not found ($found)." }
    Add-PowerMLResidentPayloadEntry -Steps ([hashtable[]]($w.ToArray()+$Job)) -Layout ([pscustomobject]$Layout) }

function Save-LowBitLibrary([hashtable[]]$Job,[Collections.IDictionary]$Layout,[string]$Load,[string]$Folder){
    $front=@(Get-LowBitFront $Job $Layout)
    $made=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),'libkokoro_generator_tail_skel.so','kokoro_generator_tail_skel_handle_invoke',[HexagonStep]::FromTables($script:Hexagon,[object[]]$front)); [byte[]]$library=$made.Bytes; [byte[]]$before=$library.Clone()
    # The third loop's weight word, { activation; weight.n = mxmem(r12,r13) }, stands twice in the program, the weight.n loop's before the third's: only the second is replaced
    [uint32]$known=0x920CEDE1L; [int[]]$where=for([int]$i=0;$i -lt $library.Length;$i+=4){ if([BitConverter]::ToUInt32($library,$i) -eq $known){ $i } }; if($where.Count -ne 2){ throw "The weight.n word stands $($where.Count) times, not 2." }
    $library[$where[1]]=$loads[$Load]; [int]$changed=0; for([int]$i=0;$i -lt $library.Length;$i+=4){ if([BitConverter]::ToUInt32($library,$i) -ne [BitConverter]::ToUInt32($before,$i)){ $changed++ } }; if($changed -ne 1){ throw "$changed words changed, not 1." }
    [IO.File]::WriteAllBytes("$Folder/libkokoro_generator_tail_skel.so",$library); [pscustomobject]$Layout|Export-Clixml -LiteralPath "$Folder/runner-layout.clixml"
    "Library $((Get-FileHash "$Folder/libkokoro_generator_tail_skel.so").Hash), $($library.Length) bytes, one word changed. PSC $($script:Psc.Commit)" }

function Invoke-LowBitRun([string]$Folder,[string]$PowerML,[string]$Adb,[int]$Seconds=60){
    # Runs a folder once. Gives what came back, or stops with what the runner said
    if(!$Adb){ Import-Module "$PowerML/tools/PowerML.Evaluator.psm1" -Force; $Adb=Get-PowerMLAdbClient }
    $said=[Collections.Generic.List[string]]::new()
    try{ & "$PowerML/tools/Invoke-GeneratorTailProbe.ps1" -EmissionDirectory $Folder -FixtureDirectory $Folder -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds $Seconds|ForEach-Object{ $said.Add([string]$_) } }catch{ $said.Add("The runner stopped: $($_.Exception.Message)") }
    [string]$text=$said -join "`n"; [IO.File]::WriteAllText("$Folder/runner.txt",$text); Write-Host "StartupRestored: $($text -match '(?m)^StartupRestored=True')"
    $path=[regex]::Match($text,'(?m)^PcmPath=(.+?)\s*$'); if(!$path.Success){ throw "No answer from the program. What the runner said:`n$text" }
    [byte[]]$bytes=[IO.File]::ReadAllBytes($path.Groups[1].Value); if([BitConverter]::ToInt32($bytes,44) -ne 1){ throw "It did not run to its end, stage $([BitConverter]::ToInt32($bytes,36)).`n$text" }
    ,$bytes }
