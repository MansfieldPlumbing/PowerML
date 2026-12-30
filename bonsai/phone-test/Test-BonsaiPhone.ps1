#requires -Version 7.4
<#
.SYNOPSIS
Tries the two risky parts of running Bonsai 2.5 27B on a phone with 16 GB: holding 7.25 GB of weights within reach of the Hexagon chip, and a scale for every 128 inputs. One command, made-up weights, no download of a model.

.DESCRIPTION
Four parts, in this order; each is kept as soon as it has ended, so the same command goes on where a stop left off:
  memory   the phone's memory, total and free
  kernels  matrices of 5,120 x 5,120, 5,120 x 17,408 and 17,408 x 5,120 with 2-bit weights and 16-bit numbers, for 1, 2 and 4 words at once: the scales the plain way and with every group of inputs in rows of its own. Every output is compared with plain arithmetic
  limit    how much memory one session on the chip takes, in steps, written and read back
  hold     7.25 GB over several sessions, a row handed from one to the next, a whole word's worth of multiplies; then the same by one session that swaps pieces in and out. The rows that come out are compared with plain arithmetic
Then an estimate of words a second, with what was measured and what was not kept apart.
It uses PowerML's own runner, which borrows the speech app (dev.mansfieldplumbing.kokoro) for a moment and puts its files back. Nothing is installed and nothing plays. Memory is only taken while the phone keeps 1.2 GB free.
Everything goes to build/bonsai, which git ignores. The file to send back is build/bonsai/bonsai-result.txt.

.EXAMPLE
./bonsai/phone-test/Test-BonsaiPhone.ps1
.EXAMPLE
./bonsai/phone-test/Test-BonsaiPhone.ps1 -Again hold -CloseApps
Runs one part anew, after asking Android to end the apps that only wait in the background.
.EXAMPLE
./bonsai/phone-test/Test-BonsaiPhone.ps1 -BuildOnly
Builds everything and works out the answers without a phone.
#>
param([ValidateSet('kernels','limit','hold')][string[]]$Again=@(),[switch]$CloseApps,[switch]$BuildOnly,[ValidateSet('SM8550')][string]$Soc='SM8550',[string]$Adb,[ValidateRange(1200,8000)][int]$Reserve=1200,[string]$Out)
$ErrorActionPreference='Stop'; $culture=[Globalization.CultureInfo]::InvariantCulture; $PowerML=(Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; if(!$Out){ $Out="$PowerML/build/bonsai" }; $null=New-Item -ItemType Directory -Force -Path "$Out/kernels","$Out/sessions"; $Out=(Resolve-Path -LiteralPath $Out).Path
. "$PSScriptRoot/BonsaiTasks.ps1"; $runner="$PowerML/tools/Invoke-GeneratorTailProbe.ps1"; $app='dev.mansfieldplumbing.kokoro'; $folder='files/kokoro/generator-tail'; $file="$Out/bonsai-result.txt"
function Show([string]$format){ [string]::Format($culture,$format,[object[]]$args) }; function Middle([double[]]$v){ $s=[double[]]($v|Sort-Object); ($s[[int][Math]::Floor(($s.Length-1)/2)]+$s[[int][Math]::Floor($s.Length/2)])/2 }
function Get-Hash([byte[]]$b){ [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)) }

# ---- What the PC makes: the library, and plain arithmetic compiled by PSC. Both again only when their sources change
Import-Module "$PowerML/tools/PowerML.Evaluator.psm1" -Force
$sources=(Get-FileHash -LiteralPath @(@('BonsaiKernels.ps1','New-BonsaiLibrary.ps1','BonsaiArithmetic.ps1'|ForEach-Object{ "$PSScriptRoot/$_" })+@("$PowerML/yue2/phone-test/LowBit.Common.ps1","$PowerML/Invoke-HexagonDevelopment.ps1","$PowerML/PowerML.psd1"|Where-Object{ Test-Path -LiteralPath $_ }))).Hash -join ','
$made="$Out/made.txt"; $plain="$Out/BonsaiPlain.dll"
if(!(Test-Path -LiteralPath $made) -or [IO.File]::ReadAllLines($made)[0] -ne $sources){ Write-Host 'Building the library and the arithmetic. About a minute.'
    $said=@(& "$PSScriptRoot/New-BonsaiLibrary.ps1" -Out "$Out/kernels" -PowerML $PowerML); Copy-Item "$Out/kernels/libkokoro_generator_tail_skel.so","$Out/kernels/tables.bin" "$Out/sessions"
    . "$PowerML/Invoke-HexagonDevelopment.ps1"; $plain="$Out/BonsaiPlain-$([Guid]::NewGuid().ToString('N').Substring(0,8)).dll"; Get-ChildItem "$Out/BonsaiPlain-*.dll" -ErrorAction Ignore|Remove-Item -ErrorAction Ignore
    & $script:Psc.Path -Mode Compile -SourcePath "$PSScriptRoot/BonsaiArithmetic.ps1" -OutputPath $plain -Deterministic -ClassName BonsaiPlain|Out-Null; [IO.File]::WriteAllLines($made,[string[]]@($sources,$plain,($said -join ' '))) }
$has=[IO.File]::ReadAllLines($made); $plain=$has[1]; if(!('BonsaiPlain' -as [type])){ $null=[Reflection.Assembly]::LoadFrom($plain) }
[string]$library=(Get-FileHash -LiteralPath "$Out/kernels/libkokoro_generator_tail_skel.so").Hash

# ---- The matrices, the numbers and the tasks of part kernels. The same every time, from seeds
[int]$free=32768; [int]$numbers=16384; [int]$step=34816; $x=[BonsaiPlain]::Numbers(3,4*17408); $list=[Collections.Generic.List[object]]::new(); [long]$out0=$free+4*$step
$shapes=@([pscustomobject]@{Name='5,120 x 5,120';Tiles=160;Panels=160;Batch=16;Rounds=16;Plain=$true;Seed=1;At=0;Bytes=0;M=$null;Y=$null},[pscustomobject]@{Name='5,120 x 17,408';Tiles=160;Panels=544;Batch=16;Rounds=6;Plain=$true;Seed=2;At=0;Bytes=0;M=$null;Y=$null},[pscustomobject]@{Name='17,408 x 5,120';Tiles=544;Panels=160;Batch=5;Rounds=6;Plain=$false;Seed=3;At=0;Bytes=0;M=$null;Y=$null}); [int]$at=0
foreach($s in $shapes){ $s.At=$at; $s.Bytes=$s.Panels*(Get-BonsaiPanel $s.Tiles); $at+=$s.Bytes }; [int]$weightBytes=$at
$ways=[ordered]@{plain='read out and scale after every 128 inputs';rows='every group in rows of its own';other='the same, a second thread scales'}
foreach($turn in 1..3){ foreach($s in $shapes){ foreach($words in 1,2,4){ foreach($way in $ways.Keys){ foreach($stay in $false,$true){
    if(($way -eq 'plain' -and !$s.Plain) -or ($stay -and ($s.Panels -ne 160 -or !$s.Plain -or $way -eq 'other'))){ continue }
    $t=New-BonsaiMultiply -Tiles $s.Tiles -Panels $s.Panels -Batch $s.Batch -Words $words -Rounds $s.Rounds -Address $s.At -OutAt $out0 -Step $step -Relative -Together:($way -ne 'plain') -OtherThread:($way -eq 'other') -Stay:$stay
    $list.Add([pscustomobject]@{Shape=$s;Words=$words;Way=$way;Stay=$stay;Task=$t;Out=$out0}); $out0+=128*$words*$s.Panels } } } } }
if($list.Count -gt 127){ throw 'Too many tasks.' }; [int]$outputBytes=$out0

function New-KernelInput{
    [byte[]]$w=[byte[]]::new($weightBytes); foreach($s in $shapes){ [byte[]]$m=[BonsaiPlain]::Matrix($s.Seed,$s.Tiles,$s.Panels,(Get-BonsaiPanel $s.Tiles)); [Buffer]::BlockCopy($m,0,$w,$s.At,$m.Length) }; [IO.File]::WriteAllBytes("$Out/kernels/weights.bin",$w)
    [byte[]]$in=[byte[]]::new($numbers+2*$x.Length); [Buffer]::BlockCopy($x,0,$in,$numbers,2*$x.Length); for([int]$n=0;$n -lt $list.Count;$n++){ [Buffer]::BlockCopy($list[$n].Task,0,$in,128*$n,128) }; [IO.File]::WriteAllBytes("$Out/kernels/activations.bin",$in)
    $l=Import-Clixml -LiteralPath "$Out/kernels/library-layout.clixml"; $l.InputBytes=$in.Length; $l.WeightBytes=$w.Length; $l.OutputBytes=[long]$outputBytes; $l.Samples=[int]($outputBytes/2); $l.PcmOffset=0; $l|Export-Clixml -LiteralPath "$Out/kernels/runner-layout.clixml" }
function Read-Kernels([byte[]]$got){
    # Compares every output, then the times
    if([BitConverter]::ToInt32($got,44) -ne 1){ "The job did not run to its end, stage $([BitConverter]::ToInt32($got,36))."; return }
    [long]$compared=0; [long]$allWrong=0; $rows=foreach($k in 0..($list.Count-1)){ $c=$list[$k]; $s=$c.Shape; $r=Read-BonsaiRecord $got $k
        if($null -eq $s.Y){ $s.Y=[BonsaiPlain]::Wanted([BonsaiPlain]::Matrix($s.Seed,$s.Tiles,$s.Panels,(Get-BonsaiPanel $s.Tiles)),$s.Tiles,$s.Panels,(Get-BonsaiPanel $s.Tiles),$x,[int]($step/2),4) }
        [int]$each=32*$s.Panels; [int]$count=$c.Words*$each; [int[]]$y=[int[]]::new($count); [Buffer]::BlockCopy($s.Y,0,$y,0,4*$count); [int[]]$h=[int[]]::new($count); [Buffer]::BlockCopy($got,$c.Out,$h,0,4*$count)
        # Weights that stay are two batches, over and over
        if($c.Stay){ [int]$b=32*$s.Batch; for([int]$n=0;$n -lt $c.Words;$n++){ for([int]$q=2;$q*$b -lt $each;$q++){ [Array]::Copy($y,$n*$each+($q%2)*$b,$y,$n*$each+$q*$b,$b) } } }
        [int]$wrong=0; $first=$null; [byte[]]$hb=[byte[]]::new(4*$count); [Buffer]::BlockCopy($h,0,$hb,0,$hb.Length); [byte[]]$yb=[byte[]]::new(4*$count); [Buffer]::BlockCopy($y,0,$yb,0,$yb.Length); if((Get-Hash $hb) -ne (Get-Hash $yb)){ for([int]$n=0;$n -lt $count;$n++){ if($h[$n] -ne $y[$n]){ $wrong++; if(!$first){ $first=@($n,$h[$n],$y[$n]) } } } }
        $compared+=$count; $allWrong+=$wrong; [pscustomobject]@{Case=$c;Ran=$r.State -eq 1;State=$r.State;Wrong=$wrong;First=$first;Us=1000*$r.Ms/$s.Rounds;MHz=$r.Cycles/$r.Ms/1000;Waits=100.0*$r.WaitCopies/$r.Cycles} }
    Show 'Outputs compared with plain arithmetic: {0:N0}, wrong: {1:N0}. {2}' $compared $allWrong ($allWrong -or @($rows|Where-Object{ !$_.Ran }).Count ? 'FAIL: the times below do not count.' : 'PASS')
    foreach($r in $rows|Where-Object{ !$_.Ran }){ "  stopped: $($r.Case.Shape.Name), $($r.Case.Words) words, $($r.Case.Way), state $($r.State)" }
    foreach($r in $rows|Where-Object Wrong){ Show '  wrong: {0}, {1} word(s), {2}{3}: {4:N0} of {5:N0}, the first is output {6}: {7} for {8}' $r.Case.Shape.Name $r.Case.Words $r.Case.Way ($r.Case.Stay ? ', weights in fast memory' : '') $r.Wrong (32*$r.Case.Words*$r.Case.Shape.Panels) $r.First[0] $r.First[1] $r.First[2] }
    Show 'Clock {0:0} to {1:0} MHz. Microseconds for a whole matrix, median of 3 (each over several rounds); in brackets the words a second that rate would give for 25.6 thousand million weights:' ($rows|Measure-Object MHz -Minimum).Minimum ($rows|Measure-Object MHz -Maximum).Maximum
    foreach($s in $shapes){ foreach($stay in $false,$true){ foreach($words in 1,2,4){ [string[]]$parts=@(); [double]$slow=0
        foreach($way in $ways.Keys){ $g=@($rows|Where-Object{ $_.Case.Shape -eq $s -and $_.Case.Stay -eq $stay -and $_.Case.Words -eq $words -and $_.Case.Way -eq $way }); if(!$g.Count){ continue }; [double]$us=Middle $g.Us; if($way -eq 'plain'){ $slow=$us }
            [double]$rate=$words*1e6/($us*25.6e9/(1.0*$s.Tiles*32*$s.Panels*32)); $parts+=Show '{0} {1:0} ({2:0.0}{3})' $way $us $rate ($way -ne 'plain' -and $slow ? (Show ', {0:0.00} times as fast' ($slow/$us)) : '') }
        if($parts.Count){ Show '  {0}, {1} word{2}{3}: {4}' $s.Name $words ($words -gt 1 ? 's' : '') ($stay ? ', weights already in fast memory' : '') ($parts -join '; ') } } } }
    "  $(@($ways.Keys|ForEach-Object{ "$_`: $($ways[$_])" }) -join '; ')." }

# ---- What the rows of part hold have to be: a word through made-up memory, by plain arithmetic
[byte[]]$row=[byte[]]::new(10240); [Buffer]::BlockCopy([BonsaiPlain]::Numbers(7,5120),0,$row,0,10240); [int]$pieceBytes=268435456; [int]$panel=Get-BonsaiPanel 160; [int]$matrix=160*$panel; [int]$many=[Math]::Floor($pieceBytes/$matrix)
function Get-Walked([int[]]$which,[int]$number){ [short[]]$v=[short[]]::new(5120); [Buffer]::BlockCopy($row,0,$v,0,10240)
    foreach($p in $which){ [long]$from=[long]$number*$matrix; [int]$block=[Math]::Floor($from/1048576); [byte[]]$m=[BonsaiPlain]::Blocks(256L*$p+$block,8); $v=[BonsaiPlain]::Walked($m,[int]($from-1048576L*$block),160,160,$panel,$v,16) }
    [byte[]]$b=[byte[]]::new(10240); [Buffer]::BlockCopy($v,0,$b,0,10240); Get-Hash $b }
function Read-Facts([string]$text){ $f=@{}; foreach($l in $text -split "`r?`n"){ $p=$l.Split('=',2); if($p.Count -eq 2){ if(!$f.ContainsKey($p[0])){ $f[$p[0]]=[Collections.Generic.List[string]]::new() }; $f[$p[0]].Add($p[1]) } }; $f }
function Read-Number([string]$t){ [double]::Parse(([regex]::Match($t,'^-?[0-9.]+').Value),$culture) }

if($BuildOnly){ New-KernelInput; "Built. Library $library. $($has[2])"; "Kernels: $($list.Count) tasks, $weightBytes bytes of weights, $outputBytes bytes back. $many matrices in a piece."; return }
if(!$Adb){ $Adb=Get-PowerMLAdbClient }
$found=@(& $Adb devices -Api|Where-Object{ $_.IsAccessible -or $_.Connected }|ForEach-Object{ [string]$_.Index }|Where-Object{ ([string](& $Adb shell -Api -Device $_ 'getprop ro.soc.model').Stdout).Trim() -eq $Soc }); if($found.Count -ne 1){ throw "Expected one phone with $Soc on USB, unlocked and allowed for debugging; found $($found.Count)." }
$ask={ param([string]$c) ([string](& $Adb shell -Api -Device $found[0] $c).Stdout).Trim() }

foreach($part in $Again){ Remove-Item -LiteralPath "$Out/$part.bin","$Out/$part.txt","$Out/$part-unfinished.txt" -ErrorAction Ignore }
# A part is done when its file is there and it is from this library and these scripts. The runner's own words are kept beside it
[string]$version="$library $((Get-FileHash -LiteralPath "$PSScriptRoot/Bonsai.Sessions.ps1","$PSScriptRoot/BonsaiTasks.ps1").Hash)"; if((Test-Path "$Out/of.txt") -and [IO.File]::ReadAllText("$Out/of.txt") -ne $version){ Remove-Item "$Out/kernels.bin","$Out/limit.txt","$Out/hold.txt","$Out/limit-unfinished.txt","$Out/hold-unfinished.txt" -ErrorAction Ignore }; [IO.File]::WriteAllText("$Out/of.txt",$version)
$state=[ordered]@{}; $restored=[Collections.Generic.List[string]]::new()
function Invoke-Runner([string]$part,[hashtable]$more,[int]$seconds){
    $said=[Collections.Generic.List[string]]::new(); try{ & $runner -EmissionDirectory "$Out/$($part -eq 'kernels' ? 'kernels' : 'sessions')" -FixtureDirectory "$Out/$($part -eq 'kernels' ? 'kernels' : 'sessions')" -Soc $Soc -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds $seconds @more|ForEach-Object{ $said.Add([string]$_) } }catch{ $said.Add("The runner stopped: $($_.Exception.Message)") }
    [string]$text=$said -join "`n"; [IO.File]::WriteAllText("$Out/$part-runner.txt",$text); $restored.Add("$part $($text -match '(?m)^StartupRestored=True')"); $path=[regex]::Match($text,'(?m)^PcmPath=(.+?)\s*$'); if($path.Success){ [byte[]]$b=[IO.File]::ReadAllBytes($path.Groups[1].Value); Remove-Item -LiteralPath $path.Groups[1].Value; return ,$b }; return $null }
# What this part's files were on the phone comes off again
function Clear-Phone{ foreach($n in "$Out/kernels/weights.bin","$Out/sessions/weights.bin","$PSScriptRoot/Bonsai.Sessions.ps1","$PSScriptRoot/BonsaiTasks.ps1","$Out/sessions/bonsai-row.bin"){ if(!(Test-Path -LiteralPath $n)){ continue }; $to="$folder/$(Split-Path $n -Leaf)"; if((& $ask "run-as $app sha256sum $to 2>/dev/null || true").Split(' ')[0] -eq (Get-FileHash -LiteralPath $n).Hash){ $null=& $ask "run-as $app rm -f $to" } }; $null=& $ask "run-as $app rm -f $folder/bonsai-progress.txt" }
function Invoke-Sessions([string]$part,[string]$arguments){
    [IO.File]::WriteAllBytes("$Out/sessions/bonsai-row.bin",$row); [IO.File]::WriteAllBytes("$Out/sessions/weights.bin",[byte[]]::new(4096)); [IO.File]::WriteAllBytes("$Out/sessions/activations.bin",[byte[]]::new(26624)); Import-Clixml "$Out/kernels/library-layout.clixml"|Export-Clixml "$Out/sessions/runner-layout.clixml"
    $null=& $ask "run-as $app rm -f $folder/bonsai-progress.txt"
    $b=Invoke-Runner $part @{HostScript='Bonsai.Sessions.ps1';HostArguments="Part:$part;Reserve:$Reserve;$arguments";StageFiles=@{'kokoro/generator-tail/Bonsai.Sessions.ps1'="$PSScriptRoot/Bonsai.Sessions.ps1";'kokoro/generator-tail/BonsaiTasks.ps1'="$PSScriptRoot/BonsaiTasks.ps1";'kokoro/generator-tail/bonsai-row.bin'="$Out/sessions/bonsai-row.bin"}} 600
    [string]$text=if($null -ne $b){ [Text.Encoding]::UTF8.GetString($b) }else{ (& $ask "run-as $app cat $folder/bonsai-progress.txt 2>/dev/null || true")+"`nerror=The app did not end the part by itself; these are the lines it had written." }
    [IO.File]::WriteAllText("$Out/$part$($text -match "(?m)^finished=$part" ? '' : '-unfinished').txt",$text) }

# ---- Go
$phone="$(& $ask 'getprop ro.product.model'), $(& $ask 'getprop ro.soc.model'), Android $(& $ask 'getprop ro.build.version.release'), build $(& $ask 'getprop ro.build.display.id')"; [string]$memory=& $ask 'cat /proc/meminfo'; $mem={ param([string]$n) [long]([regex]::Match($memory,"(?m)^$n`:\s+(\d+)").Groups[1].Value)/1024 }; [double]$total=& $mem 'MemTotal'; [double]$open=& $mem 'MemAvailable'
Write-Host "$phone. Memory: $([int]$total) MB, $([int]$open) MB free to use."; if($CloseApps){ $null=& $ask 'am kill-all'; Start-Sleep -Seconds 3; $memory=& $ask 'cat /proc/meminfo'; $open=& $mem 'MemAvailable'; Write-Host "After ending background apps: $([int]$open) MB." }
[bool]$small=$total -lt 9500
try{
    if(!(Test-Path "$Out/kernels.bin")){ Write-Host 'Part kernels. About two minutes, most of it copying 55 MB.'; New-KernelInput; $b=Invoke-Runner 'kernels' @{} 120; if($null -ne $b){ [IO.File]::WriteAllBytes("$Out/kernels.bin",$b) } }
    if(!(Test-Path "$Out/limit.txt")){ Write-Host 'Part limit. A minute or two.'; Invoke-Sessions 'limit' '' }
    if(!$small -and !(Test-Path "$Out/hold.txt")){ Write-Host 'Part hold. Two or three minutes.'; $f=Read-Facts ((Test-Path "$Out/limit.txt") ? [IO.File]::ReadAllText("$Out/limit.txt") : ''); [int]$per=$f.limit_pieces ? [Math]::Max("$($f.limit_by)".StartsWith('the phone') ? 12 : 2,[int]$f.limit_pieces[0]) : 12; Invoke-Sessions 'hold' "Pieces:27;PerSession:$per" }
}finally{ try{ Clear-Phone }catch{ Write-Host "Files of this test may still be on the phone: $($_.Exception.Message)" } }

# ---- The result file
$lines=[Collections.Generic.List[string]]::new(); function Say([string]$text){ $lines.Add($text); Write-Host $text }
[string]$commit=try{ (git -C $PowerML rev-parse HEAD 2>$null) }catch{ '' }
Say "Bonsai phone test, $([DateTime]::Now.ToString('yyyy-MM-dd HH:mm',$culture)). $phone. PowerML $commit. Library $library. Made-up weights; times are the chip's own 19.2 MHz clock unless a line says otherwise."
Say ''; Say "== 1. Memory"; Say (Show 'Total {0:N0} MB, free to use {1:N0} MB when this began.{2}' $total $open ($small ? ' This phone has 8 GB, so part 4 is skipped: the 27B cannot fit.' : ''))
Say ''; Say '== 2. Scales for every 128 inputs'; if(Test-Path "$Out/kernels.bin"){ Read-Kernels ([IO.File]::ReadAllBytes("$Out/kernels.bin"))|ForEach-Object{ Say $_ } }else{ Say 'FAIL: no answer. What the runner said:'; Say ([IO.File]::ReadAllText("$Out/kernels-runner.txt")) }
$lay={ param([string]$part) [string]$p=(Test-Path "$Out/$part.txt") ? "$Out/$part.txt" : (Test-Path "$Out/$part-unfinished.txt") ? "$Out/$part-unfinished.txt" : ''; if(!$p){ return $null }; [IO.File]::ReadAllText($p) }
$text=& $lay 'limit'; $f=Read-Facts "$text"; Say ''; Say '== 3. The most one session holds'
if($f.limit_mb){ Say (Show '{0}: {1:N0} MB ({2:0.00} GB) in one session, written by the chip and read back, wrong blocks: {3}.' ([int]$f.limit_wrong[0] -eq 0 ? 'PASS' : 'FAIL') ([int]$f.limit_mb[0]) ([int]$f.limit_mb[0]*1048576/1e9) $f.limit_wrong[0]) }else{ Say 'FAIL: it did not get to its end.' }
if($f.error){ Say 'FAIL: this part stopped before its end; the line with error= below says how.' }
if($text){ $text.Trim() -split "`n"|ForEach-Object{ Say "  $_" } }
$text=& $lay 'hold'; $h=Read-Facts "$text"; Say ''; Say '== 4. About 7 GB at once'; [bool]$rowsFine=$false
if($small){ Say 'Skipped, 8 GB phone.' }elseif(!$h.held_pieces){ Say 'FAIL: it did not get to its end.' }else{
    [int]$n=[int]$h.held_pieces[0]; [double]$gb=[double]$h.held_bytes[0]/1e9; [int[]]$share=$h.held_share[0].Split(','); [int[]]$firsts=@(for([int]$k=0;$k -lt $share.Length;$k++){ [int]$sum=0; for([int]$q=0;$q -lt $k;$q++){ $sum+=$share[$q] }; $sum })
    Say (Show '{0}: {1:0.00} GB of the 7.25 held at once by {2} session(s), wrong blocks: {3}.' ($n -eq 27 -and $h.held_wrong -and [int]$h.held_wrong[0] -eq 0 ? 'PASS' : 'FAIL') $gb $share.Length ($h.held_wrong ? $h.held_wrong[0] : 'not checked'))
    if($h.window_pieces){ [int]$m=[int]$h.window_pieces[0]; Say (Show '{0}: {1:0.00} GB of the 7.25 held by the phone and swapped through one session, wrong blocks: {2}.' ($m -eq 27 -and [int]$h.window_wrong[0] -eq 0 ? 'PASS' : 'FAIL') ($m*$pieceBytes/1e9) $h.window_wrong[0]) }
    if($n -lt 27){ Say "  The phone or a session gave no more. If a line with stopped= below says guard, run again with -Again hold -CloseApps after a restart of the phone." }
    [string]$walked=Get-Walked (0..($n-1)) ($many-1); [string]$handed=Get-Walked $firsts 0; $rows=[ordered]@{}; if($h.row_walk){ $rows['one word through every matrix held, session after session']=@($walked,$h.row_walk) }; if($h.row_window){ $rows['the same by one session with windows']=@(($m -eq $n ? $walked : (Get-Walked (0..($m-1)) ($many-1))),$h.row_window) }; foreach($k in 0,1){ if($h["row_change_$k"]){ $rows["a row handed from session to session$($k ? ', driver told to answer fast' : '')"]=@($handed,$h["row_change_$k"]) } }
    $rowsFine=$rows.Count -gt 0; foreach($what in $rows.Keys){ [string]$right=$rows[$what][0]; [bool]$same=@($rows[$what][1]|Where-Object{ $_ -ne $right }).Count -eq 0; if(!$same){ $rowsFine=$false }; Say "$($same ? 'PASS' : 'FAIL'): $what, $($rows[$what][1].Count) time(s), against plain arithmetic." } }
if($h.error){ Say 'FAIL: this part stopped before its end; the line with error= below says how.' }
if($text){ $text.Trim() -split "`n"|ForEach-Object{ Say "  $_" } }
Say ''; Say '== 5. Words a second for the whole model'
if($h.walk -and $rowsFine){ [double[]]$ms=$h.walk|ForEach-Object{ Read-Number $_ }; [double]$held=[double][regex]::Match($h.walk[0],'for (\d+) bytes').Groups[1].Value; [double]$weights=$held/$matrix*5120*5120; [double]$word=(Middle $ms)*25.6e9/$weights
    Say (Show 'MEASURED: one word through {0:0.0} thousand million weights held in memory takes {1:0.0} ms, with every hand-off between sessions (median of {2}). Scaled to the model''s 25.6 thousand million: {3:0.0} ms, {4:0.0} words a second.' ($weights/1e9) (Middle $ms) $ms.Length $word (1000/$word))
    if($h.window_walk){ [double]$swept=[double][regex]::Match($h.window_walk[0],'for (\d+) bytes').Groups[1].Value/$matrix*5120*5120; [double]$wm=(Middle ([double[]]($h.window_walk|ForEach-Object{ Read-Number $_ })))*25.6e9/$swept; Say (Show 'MEASURED: the same by one session with windows: {0:0.0} ms, {1:0.0} words a second.' $wm (1000/$wm)) }
    Say (Show 'ESTIMATED: with everything else taking a quarter to a half of the matrices'' time, {0:0.0} to {1:0.0} words a second.' (1000/($word*1.5)) (1000/($word*1.25))) }
else{ Say 'No number: the rows of part 4 were not there or not right.' }
Say 'NOT MEASURED: attention and linear attention, norms, the word table and the last matrix, words read in at the start, heat over minutes, and the real weights. The quarter to a half above is a guess.'
Say ''; Say "The runner put the app's startup files back: $($restored.Count ? ($restored -join ', ') : 'nothing ran this time')."; [IO.File]::WriteAllLines($file,$lines); Write-Host ''; Write-Host "Written to $file. Please send that file back."
