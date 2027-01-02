#requires -Version 7.7
# Demucs on the phone as one job for this repository's phone runner: the lists of steps that DemucsPhone.ps1 works out, with PSC's kernels.
# Dot-sourcing it compiles Demucs.ps1 with DemucsPhone.ps1, once, and loads PSC's kernels.
#   New-DemucsPhoneProgram works out the steps for one passage of music. New-DemucsPhoneJob makes them a library and a file of weights:
#   -Threads 6 has the matrix unit, four vector threads and the copies side by side: each thread goes through its own list, and waits where a step needs
#   another thread's result. -Threads 1 runs everything in turn.
#   -Emulate makes the same job for QEMU: Linux threads in place of QuRT's, and plain copies in place of the phone's DMA.
. "$PSScriptRoot/../../Invoke-HexagonDevelopment.ps1"; . "$PSScriptRoot/../../src/jobs/PowerML.ResBlockRun.ps1"
. "$PSScriptRoot/../../src/jobs/PowerML.ResidentPayload.ps1"; . "$PSScriptRoot/../../src/jobs/PowerML.StepJob.ps1"

# PSC's kernels: beside PSC.ps1 in a checkout, or else from the same commit on GitHub
$script:PhoneKernels = Join-Path (Split-Path $script:Psc.Path) 'transfer/hexagon-kernels'; $null = [IO.Directory]::CreateDirectory($script:PhoneKernels)
. "$PSScriptRoot/../../src/hexagon/PowerML.Execution.ps1"; Import-PowerMLExecution "$PSScriptRoot/../.."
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

# Patience: how long a thread waits for another before the job gives up, in ticks of 19.2 MHz; 0 waits for ever.
function New-DemucsPhoneJob {
param([Parameter(Mandatory)]$Program,[Parameter(Mandatory)][byte[]]$Weights,[ValidateSet(1,6)][int]$Threads=6,[ValidateRange(1,20)][int]$Turns=3,[switch]$Emulate,[long]$Patience=($Emulate ? $script:StepPatience*200 : $script:StepPatience))
$ErrorActionPreference='Stop'; [object[]]$lists=if($Threads -eq 1){ ,$Program.Lists[0] }else{ $Program.Lists[1..6] }; [int]$row=320
if(8*($Program.Names.Count+1)+8 -gt $row){ throw 'A row of times is too short.' }
$phase=[StepPhase]::new([long[]]$lists.At,[int[]]@(foreach($l in $lists){ $l.Count }),$Turns,$Program.Steps.Count+1); $runner=[StepRunner]::new($Threads,[StepPhase[]]@($phase),$row,$Program.TensorRoom,@{Patience=$Patience;Emulate=[bool]$Emulate})
$kernels=[Collections.Generic.List[object]]::new(); foreach($one in $Program.Routines){ if($one -cnotin 'copy','wait','tell','mark'){ $kernels.Add((Get-DemucsKernel $one $(if($Program.Calls.Specs.ContainsKey($one)){ $Program.Calls.Specs[$one] }))) } }
New-PowerMLStepJob -Runner $runner -Routines $Program.Routines -Kernels $kernels.ToArray() -Given $Weights -Fast $Program.Calls.Fast -OutputBytes (($runner.Small+$Program.RecordBytes+$Program.More+4095) -band -4096L) -AnswerEnd ($runner.Head+$Program.AnswerBytes)
}
