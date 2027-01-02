#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Psc,[Parameter(Mandatory)][string]$FacultyDirectory,
      [Parameter(Mandatory)][string]$NativeAssembly,[Parameter(Mandatory)][string]$OutputDirectory,[switch]$DiagnosticReadback)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$env:POWERML_PSC=(Resolve-Path -LiteralPath $Psc).Path
# The faculties the native builder was compiled against load first, so that one Hexagon assembly serves the wrapper and the builder.
foreach($name in 'NativeEncoding','ElfEncoding','Hexagon','HexagonExecution'){
    [void][Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath (Join-Path $FacultyDirectory "$name.dll")).Path)
}
$native=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $NativeAssembly).Path).GetType('BonsaiGateNative',$true)
# PowerML's checked resource wrapper.
. (Join-Path $root 'Invoke-HexagonDevelopment.ps1')
$source=Get-PowerMLPsc -Root $root
. (Join-Path $root 'src/jobs/PowerML.ResBlockRun.ps1')
$wrapper=New-PowerMLResBlockRunSteps -Frames 64 -Kernel 11 -WrapperOnly
$clock=[Diagnostics.Stopwatch]::StartNew()
$assembly=[HexagonStep].Assembly
if($assembly.Location -ne (Resolve-Path -LiteralPath (Join-Path $FacultyDirectory 'Hexagon.dll')).Path){throw "Hexagon was loaded from $($assembly.Location), not the faculty directory."}
$built=$native::'New-BonsaiGateResidentLibrary'($assembly,$script:Hexagon,[hashtable[]]$wrapper.Steps,[long]$wrapper.Layout.VtcmBytes,[bool]$DiagnosticReadback)[0]
$plan=$built.Composition;$library=$built.Library
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$path=Join-Path $OutputDirectory 'libbonsai_gate_skel.so'
[IO.File]::WriteAllBytes($path,$library.Bytes)
$map=[Collections.Generic.List[string]]::new()
for($i=0;$i -lt $plan.Steps.Length;$i++){
    $s=$plan.Steps[$i]; $op=$script:Hexagon.All[$s.Op].Name
    $map.Add(('{0:X8} {1} d={2} s={3} t={4} i={5}' -f ($library.Entry+$library.Layout.At[$i]),$op,$s.d,$s.s,$s.t,$s.i))
}
[IO.File]::WriteAllLines((Join-Path $OutputDirectory 'code-map.txt'),$map)
[IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'given-template.bin'),$plan.Given)
$record=[ordered]@{PscCommit=$source.Commit;PscSHA256=$source.SHA256;Layout=$plan.Layout;Head=$plan.Runner.Head;Small=$plan.Runner.Small;
    TickOffset=$plan.Runner.Ticks;TickRowBytes=$plan.Runner.Row;TickHz=19200000;
    DiagnosticReadback=$plan.DiagnosticReadback;Calls=$plan.Plan.Calls.Length;Waits=$plan.Plan.Waits;Threads=$plan.Runner.Threads;Seconds=$clock.Elapsed.TotalSeconds;LibrarySHA256=(Get-FileHash $path).Hash}
$scheduled=[ordered]@{Matrix=0;Vector=0;Copy=0;Wait=0;Tell=0;MatrixCompletionBarriers=0;DmaBytes=0;DmaDescriptors=0}
foreach($call in $plan.Plan.Calls){
    $scheduled[[string]$call.Unit]++
    if($call.Unit -eq 'Copy'){$scheduled.DmaBytes+=$call.Values[2];$scheduled.DmaDescriptors+=2}
    if($call.Unit -eq 'Matrix'){$scheduled.MatrixCompletionBarriers++}
}
foreach($list in $plan.Plan.Lists){foreach($entry in $list){if($entry.Kind -in 'Wait','Tell'){$scheduled[[string]$entry.Kind]++}}}
$record.Scheduled=$scheduled
$record | Export-Clixml -LiteralPath (Join-Path $OutputDirectory 'plan.clixml') -Depth 6
[pscustomobject]$record
