#requires -Version 7.4
<#
.SYNOPSIS
Times one real Mage-Flow layer on the phone's Hexagon chip and checks its answer, number for number.

.DESCRIPTION
The layer is number 6 of 12, at the second of two steps, for a picture of 512 by 512: 1,024 picture rows and 128 word rows, 3,072 wide.
All of it runs: norms with the step's fixed scales, queries, keys and values, turning by position, attention, both halves of the wide part, for the picture and for the words. Weights have 8 bits, data 16.
Needs what New-MageLayer.ps1 makes, in build/mage-layer-test; if it isn't there yet, this runs New-MageLayer.ps1 first.
The input rows are made up from a formula, with the mean and the spread that each channel had when the real model painted. The work and its time don't depend on what the numbers are.
Job "one" does everything in turn on one thread, three times. Job "six" has the matrix unit, four vector threads and the copies side by side, twenty times. "six" gives the time that counts.
It runs through this repository's own runner (tools/Invoke-GeneratorTailProbe.ps1), which borrows the speech app for a minute and puts its files back. Nothing plays, nothing is installed. The 243 MB of weights go to the phone and come off again at the end.
Writes mage-result.txt beside the weights after every step, so a stop loses nothing.

.EXAMPLE
./mage/phone-test/Test-MageLayer.ps1
.EXAMPLE
./mage/phone-test/Test-MageLayer.ps1 -Jobs six -Times 5
.EXAMPLE
./mage/phone-test/Test-MageLayer.ps1 -DeviceCloud
For a phone of Qualcomm Device Cloud. Those keep /data at mode 777, which run-as refuses; this sets it to 771 just before each run-as.
#>
param([ValidateSet('one','six')][string[]]$Jobs=@('one','six'),[ValidateRange(1,20)][int]$Times=1,[ValidateSet('SM8550')][string]$Soc='SM8550',[switch]$DeviceCloud,[string]$Adb,[string]$Library)
$ErrorActionPreference='Stop'; $culture=[Globalization.CultureInfo]::InvariantCulture; $PowerML=(Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $runner="$PowerML/tools/Invoke-GeneratorTailProbe.ps1"; if(!$Library){ $Library="$PowerML/build/mage-layer-test" }; $layer=Import-PowerShellDataFile -LiteralPath "$PSScriptRoot/layer.psd1"
if(!(Test-Path -LiteralPath "$Library/weights.bin")){ & "$PSScriptRoot/New-MageLayer.ps1" -Out $Library|Out-Host }; $Library=(Resolve-Path -LiteralPath $Library).Path
if(!$Adb){ Import-Module (Join-Path $PowerML 'tools/PowerML.Evaluator.psm1') -Force; $Adb=Get-PowerMLAdbClient }
if($DeviceCloud){ $null=New-Item -ItemType Directory -Force -Path "$Library/device-cloud"
    [IO.File]::WriteAllText("$Library/device-cloud/adb.ps1",'param([Parameter(Position=0)][string]$Verb,[switch]$Api,[string]$Device,[Parameter(Position=1,ValueFromRemainingArguments)][string[]]$Rest)
$to=@{}; if($Device){ $to.Device=$Device }; if($Verb -in ''shell'',''exec-out''){ $Rest=@(($Rest -join '' '') -replace ''\brun-as (?=\S)'',''chmod 771 /data && run-as '') }; & ''INNER'' $Verb -Api @to @Rest'.Replace('INNER',"$Adb".Replace("'","''"))); $Adb="$Library/device-cloud/adb.ps1" }
$file=Join-Path $Library 'mage-result.txt'; if(Test-Path -LiteralPath $file){ Move-Item -LiteralPath $file -Destination (Join-Path $Library "mage-result-before-$(Get-Date -Format yyyyMMdd-HHmmss).txt") }
$lines=[Collections.Generic.List[string]]::new(); function Say([string]$text){ $lines.Add($text); Write-Host $text; [IO.File]::WriteAllLines($file,$lines) }; function Show([string]$format){ [string]::Format($culture,$format,[object[]]$args) }
function Middle([double[]]$v){ $s=[double[]]($v|Sort-Object); ($s[[int][Math]::Floor(($s.Length-1)/2)]+$s[[int][Math]::Floor($s.Length/2)])/2 }
Say "Mage layer test 3, $([DateTime]::Now.ToString('yyyy-MM-dd HH:mm',$culture)), $Soc. Measured by the chip's own 19.2 MHz clock, unless a line says otherwise."

# The files are the ones that layer.psd1 describes
foreach($name in $layer.Hashes.Keys|Sort-Object){ if((Get-FileHash -LiteralPath "$Library/$name").Hash -ne $layer.Hashes[$name]){ throw "$name is not the file this test was made with. Delete it and run New-MageLayer.ps1 again." }; Say "  $name $($layer.Hashes[$name])" }
[byte[]]$tiles=[IO.File]::ReadAllBytes("$Library/answer-tiles.bin"); [int]$size=$layer.Program.Answer; [string[]]$names=$layer.Program.Layers; $best=[Collections.Generic.List[double]]::new()

function Read-Answer([byte[]]$got,[string]$Job){
    $m=Import-Clixml -LiteralPath "$Library/$Job/times.clixml"; [int]$n=$names.Length; [int]$many=$m.Threads
    if([BitConverter]::ToInt32($got,44) -eq 2){ . "$PowerML/src/jobs/PowerML.StepJob.ps1"; Say '  A thread waited a second for another, and the job gave up.'; Say (Get-PowerMLStepStall $PowerML "$Library/$Job/runner.txt" $got ([IO.File]::ReadAllBytes("$Library/weights.bin"))); return }
    if([BitConverter]::ToInt32($got,44) -ne 1){ Say "  It did not run to its end (stage $([BitConverter]::ToInt32($got,36)), $([BitConverter]::ToInt32($got,24)) bytes of fast memory). At stage 2 the phone had no fast memory in pages of 4 MB to give."; return }
    if($got.Length -ne $m.Head+$size){ Say "  The phone sent $($got.Length) bytes, not $($m.Head+$size)."; return }
    [string]$hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([ArraySegment[byte]]::new($got,$m.Head,$size).ToArray())); [bool]$right=$hash -eq $layer.Answer
    if($right){ Say (Show '  RIGHT: all {0:N0} numbers of the layer''s answer are the simulator''s. SHA-256 {1}' ($size/2) $hash) }
    else{ [int]$bad=0; $tile=[byte[]]::new(2048); for([int]$k=0;$k -lt $size/2048;$k++){ [Buffer]::BlockCopy($got,$m.Head+2048*$k,$tile,0,2048); if([BitConverter]::ToInt32([Security.Cryptography.SHA256]::HashData($tile),0) -ne [BitConverter]::ToInt32($tiles,4*$k)){ $bad++; if($bad -le 5){ Say "    differs: rows $(32*[Math]::Floor($k/96)) and on, channels $(32*($k%96)) and on" } } }
        Say (Show '  WRONG: {0:N0} of {1:N0} tiles (32 rows by 32 channels) differ. SHA-256 {2}. Do not use the times below.' $bad ($size/2048) $hash) }
    # A row of ticks for each thread of each turn: when it came to each part, when all were done, and last how long it waited
    $at={ param([int]$turn,[int]$thread,[int]$k) [BitConverter]::ToInt64($got,$m.Ticks+$m.Row*($turn*$many+$thread)+8*$k)/19200.0 }; $ms=[double[]]::new($m.Turns); $parts=[double[,]]::new($n,$m.Turns); $waits=[double[,]]::new($many,$m.Turns)
    for([int]$t=0;$t -lt $m.Turns;$t++){ $x=[double[]]::new($n+1); for([int]$k=0;$k -le $n;$k++){ $x[$k]=[double]::MaxValue; for([int]$h=0;$h -lt $many;$h++){ $x[$k]=[Math]::Min($x[$k],(& $at $t $h $k)) } }; [double]$end=0; for([int]$h=0;$h -lt $many;$h++){ $end=[Math]::Max($end,(& $at $t $h $n)); $waits[$h,$t]=[BitConverter]::ToUInt32($got,$m.Ticks+$m.Row*($t*$many+$h)+$m.Row-4)/19200.0 }
        $x[$n]=$end; $ms[$t]=$end-$x[0]; for([int]$k=0;$k -lt $n;$k++){ $parts[$k,$t]=$x[$k+1]-$x[$k] } }
    $row={ param($table,[int]$k) ,[double[]]@(for([int]$t=0;$t -lt $m.Turns;$t++){ $table[$k,$t] }) }
    [double]$mid=Middle $ms; Say (Show '  The layer: median {0:0.00} ms, slowest {1:0.00}, fastest {2:0.00}, first {3:0.00}, over {4} turns.' $mid ($ms|Measure-Object -Maximum).Maximum ($ms|Measure-Object -Minimum).Minimum $ms[0] $m.Turns)
    [double]$ticks=[BitConverter]::ToInt64($got,8)-[BitConverter]::ToInt64($got,0); Say (Show '  The chip''s clock over the job: {0:0} MHz.' (([BitConverter]::ToInt64($got,1008)-[BitConverter]::ToInt64($got,1000))/$ticks*19.2))
    Say "  Parts, median ms$($many -gt 1 ? ' (they overlap; each counts until the next one starts)' : ''):"; for([int]$k=0;$k -lt $n;$k++){ Say (Show '    {0,-28}{1,7:0.00}' $names[$k] (Middle (& $row $parts $k))) }
    if($many -gt 1){ [double]$idle=Middle (& $row $waits 0); Say (Show '  The matrix unit worked {0:0.00} ms and waited {1:0.00}. That is {2:0.0} million products a second of 64 rows of bytes by 32 by 32.' ($mid-$idle) $idle (4.4776/($mid-$idle)*1000))
        Say ('  Waiting, median ms: '+((1..($many-1)|ForEach-Object{ Show '{0} {1:0.0}' ($_ -eq $many-1 ? 'copies' : "vector $_") (Middle (& $row $waits $_)) }) -join ', '))
        if($right){ $best.Add($mid) } }
}
$folder='files/kokoro/generator-tail'; $app='dev.mansfieldplumbing.kokoro'
# The runner leaves a file that was not there before. The weights are large, so they come off; anything else with that name stays.
function Remove-Weights{
    $found=@(& $Adb devices -Api|Where-Object{ $_.IsAccessible -or $_.Connected }|ForEach-Object{ [string]$_.Index }|Where-Object{ ([string](& $Adb shell -Api -Device $_ 'getprop ro.soc.model').Stdout).Trim() -eq $Soc }); if($found.Count -ne 1){ throw "expected one phone with $Soc, found $($found.Count)" }
    $ask={ param([string]$c) ([string](& $Adb shell -Api -Device $found[0] $c).Stdout).Trim() }; [string]$ours=(Get-FileHash -LiteralPath "$Library/weights.bin").Hash
    if((& $ask "run-as $app sha256sum $folder/weights.bin 2>/dev/null || true").Split(' ')[0] -eq $ours){ $null=& $ask "run-as $app rm -f $folder/weights.bin"; Say '  The 243 MB of weights are off the phone again.' }else{ Say '  No weights of this test are left on the phone.' }
}
try{ foreach($job in $Jobs){ foreach($time in 1..($job -eq 'six' ? $Times : 1)){
    Say ''; Say "== $($job -eq 'one' ? 'Everything in turn, one thread' : 'Side by side, six threads')$($job -eq 'six' -and $Times -gt 1 ? ", run $time of $Times" : '')"; $said=@()
    try{ & $runner -EmissionDirectory "$Library/$job" -FixtureDirectory $Library -Soc $Soc -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds 300|ForEach-Object{ $said+=[string]$_ } }catch{ Say "  The runner stopped: $($_.Exception.Message)" }
    [string]$text=$said -join "`n"; $path=[regex]::Match($text,'(?m)^PcmPath=(.+?)\s*$')
    if($path.Success){ Read-Answer ([IO.File]::ReadAllBytes($path.Groups[1].Value)) $job; Remove-Item -LiteralPath $path.Groups[1].Value }else{ Say '  The phone gave no answer. What the runner said:'; Say $text }
    Say "  StartupRestored: $($text -match '(?m)^StartupRestored=True')" } }
}finally{ Say ''; try{ Remove-Weights }catch{ Say "  The weights may still be on the phone: $($_.Exception.Message)" } }
if($best.Count){ [double]$ms=Middle $best.ToArray(); Say ''; Say (Show 'RESULT: {0:0.0} ms a layer, side by side ({1} run(s), median of medians; slowest run {2:0.0}). The matrix unit''s floor was put at 22 ms (calculated). Above 60 ms the idea is dropped.' $ms $best.Count ($best|Measure-Object -Maximum).Maximum)
    Say (Show 'Twelve layers would take {0:0.00} s for a two-step picture and {1:0.00} s for four steps, without the reader and the decoder (calculated from this layer).' (24*$ms/1000) (48*$ms/1000)); Say ($ms -gt 60 ? 'VERDICT: over 60 ms. Drop it.' : 'VERDICT: under 60 ms. It goes on.') }
Say ''; Say "Written to $file. Please send that file back."
