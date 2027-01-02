#requires -Version 7.4
<#
.SYNOPSIS
Measures on the phone how fast its Hexagon chip reads main memory while it computes, then how fast it writes YuE2's music tokens.

.DESCRIPTION
Part 1, the memory probe: random bytes made on the chip, nothing copied but a few KB. About 5 minutes.
Part 2, YuE2's token writer at 4 bits: 750 music tokens, then 48 tokens with 5,000 kept. The first time it downloads 965 MB of YuE2's published weights to the library folder and checks them. It copies 970 MB to the phone.
Nothing plays and nothing is installed. The repository's own runner (tools/Invoke-GeneratorTailProbe.ps1) borrows the Kokoro app and puts its files back; this script takes its 970 MB off the phone at the end.
Writes phone-result.txt after every step, so a stop loses nothing.

.EXAMPLE
./Test-OnPhone.ps1 -PowerML C:\src\PowerML
.EXAMPLE
./Test-OnPhone.ps1 -PowerML C:\src\PowerML -Parts writer -Times 15
.EXAMPLE
./Test-OnPhone.ps1 -PowerML C:\src\PowerML -Parts writer -Times 5 -Builds now,row,row-and-back
Builds of the writer against each other, in turn: folders in library/writer, each with its own front.bin, plain, song and kept. They share one copy of the weights on the phone.
#>
param([Parameter(Mandatory)][string]$PowerML,[ValidateSet('probe','writer')][string[]]$Parts=@('probe','writer'),[ValidateRange(1,50)][int]$Times=1,[string[]]$Builds=@(''),[ValidateSet('SM8550')][string]$Soc='SM8550',[string]$Adb)
$ErrorActionPreference='Stop'; $Builds=@($Builds -split ','); $library=Join-Path $PSScriptRoot 'library'; $runner=Join-Path $PowerML 'tools/Invoke-GeneratorTailProbe.ps1'; $culture=[Globalization.CultureInfo]::InvariantCulture
if(!(Test-Path -LiteralPath $runner)){ throw "There is no checkout of PowerML in $PowerML." }
if(!$Adb){ Import-Module (Join-Path $PowerML 'tools/PowerML.Evaluator.psm1') -Force; $Adb=Get-PowerMLAdbClient }
$numbers=Import-PowerShellDataFile -LiteralPath (Join-Path $library 'test.psd1'); $file=Join-Path $PSScriptRoot 'phone-result.txt'; $lines=[Collections.Generic.List[string]]::new()
function Say([string]$text){ $lines.Add($text); Write-Host $text; [IO.File]::WriteAllLines($file,$lines) }
function Show([string]$format){ [string]::Format($culture,$format,[object[]]$args) }
Say "YuE2 phone test 3, $([DateTime]::Now.ToString('yyyy-MM-dd HH:mm',$culture)), $Soc. Every figure below was measured by the chip's own 19.2 MHz clock."

# One job through the repository's runner. Gives the bytes that came back, or nothing, with the runner's words
function Invoke-Job([string]$Emission,[string]$Fixture,[int]$Seconds){
    try{ $said=@(& $runner -EmissionDirectory $Emission -FixtureDirectory $Fixture -Soc $Soc -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds $Seconds); $text=$said -join "`n" }
    catch{ Say "  It stopped: $($_.Exception.Message)"; if($said){ Say ($said -join "`n") }; return }
    $found=[regex]::Match($text,'(?m)^PcmPath=(.+?)\s*$'); if(!$found.Success){ Say '  The phone gave no answer. What the runner said:'; Say $text; return }
    $script:said=$text; [byte[]]$got=[IO.File]::ReadAllBytes($found.Groups[1].Value); Remove-Item -LiteralPath $found.Groups[1].Value
    if([BitConverter]::ToInt32($got,44) -eq 2){ $root=Split-Path (Split-Path $runner); . "$root/src/jobs/PowerML.StepJob.ps1"; Say "  A thread waited a second for another, and the job gave up."; Say (Get-PowerMLStepStall $root "$Emission/runner.txt" $got ([IO.File]::ReadAllBytes("$Emission/front.bin"))); return }
    if([BitConverter]::ToInt32($got,44) -ne 1){ Say "  The job did not run to its end (stage $([BitConverter]::ToInt32($got,36)), $([BitConverter]::ToInt32($got,24)) bytes of fast memory)."; return }
    ,$got
}

# ---- Part 1
function Read-Probe([byte[]]$got){
    [string[]]$loads='chip idle','4 vector threads','matrix unit','both'; $p=$numbers.Probe; $records=[Collections.Generic.List[object]]::new()
    for([int]$at=$p.Records;$at+64 -le $got.Length;$at+=64){ [int]$kind=[BitConverter]::ToInt32($got,$at); if($kind -eq 0){ break }; [double]$seconds=[BitConverter]::ToInt64($got,$at+16)/19.2e6; [int]$batches=[BitConverter]::ToInt32($got,$at+40)
        $records.Add([pscustomobject]@{Kind=$kind;MB=[BitConverter]::ToInt32($got,$at+4)*2.097152;Piece=[BitConverter]::ToInt32($got,$at+8);Load=[BitConverter]::ToInt32($got,$at+12);Rate=$batches*0.002097152/$seconds;MHz=[BitConverter]::ToInt64($got,$at+24)/$seconds/1e6
            Weights=[BitConverter]::ToUInt32($got,$at+32)*[double]$p.WeightsPerRound/$seconds/1e9;Pairs=[BitConverter]::ToUInt32($got,$at+36)*[double]$p.PairsPerRound/$seconds/1e6;Batches=$batches;Wrong=[BitConverter]::ToInt32($got,$at+44);Repeat=[BitConverter]::ToInt32($got,$at+48)}) }
    [int]$wrong=($records|Measure-Object Wrong -Sum).Sum; Say "  $($records.Count) measurements. Wrong 2 MB blocks: $wrong$(if($wrong){ '. DO NOT TRUST THE RATES BELOW' }else{ ' (every byte was checked once in each round, and the last 4 MB of each measurement)' })"
    $table=$records.Where({ $_.Kind -eq 1 }); foreach($repeat in ($table.Repeat|Sort-Object -Unique)){ Say "  Round $($repeat+1), GB/s by size of one copy (chained, one block of 2 MB ahead)"; Say ('    {0,-9} {1,-17}{2,8}{3,8}{4,8}{5,8}   {6}' -f 'read from','meanwhile','4 KB','64 KB','512 KB','2 MB','clock, work done meanwhile')
        foreach($row in ($table.Where({ $_.Repeat -eq $repeat })|Group-Object MB,Load)){ $g=$row.Group; $one=$g[-1]; [string]$also=(Show '{0:0} MHz' $one.MHz); if($one.Load -band 1){ $also+=(Show ', {0:0.0} billion 4-bit weights/s' $one.Weights) }; if($one.Load -band 2){ $also+=(Show ', {0:0} million matrix steps/s' $one.Pairs) }
            Say ('    {0,-9} {1,-17}{2}   {3}' -f (Show '{0:0} MB' $one.MB),$loads[$one.Load],((4096,65536,524288,2097152|ForEach-Object{ $s=$_; $m=$g.Where({ $_.Piece -eq $s }); $m ? (Show '{0,8:0.0}' $m[0].Rate) : '       -' }) -join ''),$also) } }
    $long=$records.Where({ $_.Kind -eq 2 }); [int]$n=0; [int]$round=0; while($n -lt $long.Count){ [int]$to=$n; while($to+1 -lt $long.Count -and $long[$to+1].Repeat -gt $long[$to].Repeat){ $to++ }; $part=$long[$n..$to]; $round++
        $sorted=[double[]]($part.Rate|Sort-Object); Say (Show '  30 seconds without a pause, round {0}: {1:0} MB, copies of {2} KB, vectors and matrix unit both busy. Median {3:0.0} GB/s, slowest second {4:0.0}, first {5:0.0}, last {6:0.0}' $round $part[0].MB ($part[0].Piece/1024) $sorted[[int][Math]::Floor($sorted.Length/2)] $sorted[0] $part[0].Rate $part[-1].Rate)
        for([int]$k=0;$k -lt $part.Count;$k+=10){ $few=$part[$k..([Math]::Min($k+9,$part.Count-1))]; Say ('    GB/s '+(($few|ForEach-Object{ Show '{0,6:0.0}' $_.Rate }) -join '')); Say ('    MHz  '+(($few|ForEach-Object{ Show '{0,6:0}' $_.MHz }) -join '')) }
        $n=$to+1 }
}
function Invoke-Probe{
    Say ''; Say '== 1. How fast the chip reads main memory'; $done=$false
    foreach($size in $numbers.Probe.Main){ Say "  A region of $size MB ..."; $got=Invoke-Job "$library/probe/$size" "$library/probe/$size" 500; if($got){ Read-Probe $got; $done=$true; break } }
    [int]$largest=$done ? $size : 0; foreach($size in $numbers.Probe.Room){ Say "  Does the chip accept $size MB in one piece?"; $got=Invoke-Job "$library/probe/$size" "$library/probe/$size" 180
        if($got){ [int]$at=$numbers.Probe.Records; [int]$bad=[BitConverter]::ToInt32($got,$at+44); Say "  Yes, written and read back, $bad wrong blocks of $([BitConverter]::ToInt32($got,$at+40))."; if(!$bad){ $largest=$size } }else{ Say '  No.'; break } }
    Say "  Largest region accepted: $largest MB (of those tried, up to $($numbers.Probe.Room[-1]))."
}

# ---- Part 2
# The weights: what this test brings, then pieces of the published file, in the file's own bytes
function Get-Weights{
    $w=$numbers.Weights; $target="$library/writer/weights.bin"; if((Test-Path -LiteralPath $target) -and (Get-Item -LiteralPath $target).Length -eq $w.Bytes){ return $target }
    Say (Show '  Getting {0:0} MB of YuE2''s weights from {1} ...' (($w.Bytes-$w.Front)/1e6) $w.Url); $part="$target.part"; $client=[Net.Http.HttpClient]::new(); $client.Timeout=[TimeSpan]::FromMinutes(30); $hash=[Security.Cryptography.IncrementalHash]::CreateHash('SHA256'); $buffer=[byte[]]::new(1048576)
    try{ $out=[IO.File]::Create($part); try{
        [byte[]]$front=[IO.File]::ReadAllBytes("$library/writer/front.bin"); $out.Write($front,0,$front.Length); $pieces=[IO.File]::ReadAllBytes("$library/writer/pieces.bin"); [long]$done=0; [int]$tenth=0
        for([int]$n=0;$n -lt $pieces.Length;$n+=16){ [long]$from=[BitConverter]::ToInt64($pieces,$n); [long]$count=[BitConverter]::ToInt64($pieces,$n+8)
            if($from -lt 0){ $pad=[byte[]]::new($count); [Array]::Fill($pad,[byte]0x88); for([int]$b=0;$b -lt $count;$b+=18){ $pad[$b]=0; $pad[$b+1]=0 }; $out.Write($pad,0,$pad.Length); $hash.AppendData($pad); $done+=$count; continue }   # rows of nothing: scale 0
            [long]$have=0; for([int]$try=1;$have -lt $count;$try++){ try{
                $ask=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get,$w.Url); $ask.Headers.Range=[Net.Http.Headers.RangeHeaderValue]::new($from+$have,$from+$count-1); $answer=$client.Send($ask,[Net.Http.HttpCompletionOption]::ResponseHeadersRead)
                try{ if([int]$answer.StatusCode -ne 206){ throw "the server answered $([int]$answer.StatusCode)" }; $stream=$answer.Content.ReadAsStream(); while($have -lt $count -and ($g=$stream.Read($buffer,0,[int][Math]::Min($buffer.Length,$count-$have))) -gt 0){ $out.Write($buffer,0,$g); $hash.AppendData($buffer,0,$g); $have+=$g; $done+=$g } }finally{ $answer.Dispose() }
                }catch{ if($try -ge 8){ throw }; Start-Sleep -Seconds (2*$try) } }
            [int]$now=[Math]::Floor(10*$done/($w.Bytes-$w.Front)); if($now -gt $tenth){ $tenth=$now; Write-Host "    $(10*$tenth)%" } } }finally{ $out.Dispose() }
        if([Convert]::ToHexString($hash.GetHashAndReset()) -ne $w.Sha256){ Remove-Item -LiteralPath $part; throw 'The weights are not the ones this test was made for.' }; Move-Item -LiteralPath $part -Destination $target -Force }finally{ $client.Dispose() }
    $target
}
$folder='files/kokoro/generator-tail'; $app='dev.mansfieldplumbing.kokoro'
function Invoke-Phone([string]$Command){ for([int]$try=1;;$try++){ try{ $r=& $Adb shell -Api -Device $script:phone $Command; break }catch [IO.IOException]{ if($try -ge 5){ throw }; Start-Sleep -Seconds 3 } }; if([int]$r.ExitCode){ throw "The phone refused: $Command`n$($r.Stderr)" }; ([string]$r.Stdout).Trim() }
# Puts the weights where the runner looks for them, in parts, so that no single step takes long. A file that was there is moved aside and comes back at the end.
function Send-Weights([string]$Path){
    $found=@(& $Adb devices -Api|Where-Object{ $_.IsAccessible -or $_.Connected }|ForEach-Object{ [string]$_.Index }|Where-Object{ ([string](& $Adb shell -Api -Device $_ 'getprop ro.soc.model').Stdout).Trim() -eq $Soc }); if($found.Count -ne 1){ throw "Expected one phone with $Soc on USB, found $($found.Count)." }; $script:phone=$found[0]
    [long]$free=1024L*[long]((Invoke-Phone "df -k /data/local/tmp | tail -n 1 | awk '{print `$4}'") -replace '\D',''); if($free -and $free -lt 2.5e9){ throw (Show 'The phone has {0:0.0} GB free. This test needs 2.5.' ($free/1e9)) }
    $null=Invoke-Phone "run-as $app mkdir -p $folder"; [long]$bytes=(Get-Item -LiteralPath $Path).Length; $there=Invoke-Phone "run-as $app stat -c %s $folder/weights.bin 2>/dev/null || true"
    if($there -and $there -ne "$bytes"){ $null=Invoke-Phone "run-as $app mv $folder/weights.bin $folder/weights.bin.before-yue2"; $there='' }; $script:ours=$true
    if($there){ Say '  The weights are still on the phone.'; return }
    Say (Show '  Copying {0:0} MB to the phone ...' ($bytes/1e6)); $temp='/data/local/tmp/yue2-part'; $null=Invoke-Phone "run-as $app rm -f $folder/weights.bin.yue2"; $piece=Join-Path ([IO.Path]::GetTempPath()) 'yue2-part'; $in=[IO.File]::OpenRead($Path); $buffer=[byte[]]::new(134217728)
    try{ while(($g=$in.Read($buffer,0,$buffer.Length)) -gt 0){ $o=[IO.File]::Create($piece); $o.Write($buffer,0,$g); $o.Dispose(); $null=& $Adb push -Api -Device $script:phone $piece $temp; $null=Invoke-Phone "run-as $app sh -c 'cat $temp >> $folder/weights.bin.yue2'"; Write-Host "    $([int](100*$in.Position/$bytes))%" } }finally{ $in.Dispose(); Remove-Item -LiteralPath $piece -ErrorAction Ignore; $null=Invoke-Phone "rm -f $temp" }
    if((Invoke-Phone "run-as $app stat -c %s $folder/weights.bin.yue2") -ne "$bytes"){ throw 'The copy on the phone has another length.' }; $null=Invoke-Phone "run-as $app mv $folder/weights.bin.yue2 $folder/weights.bin"
}
# Another build's first bytes (its tables and lists of steps) over the ones in the weights, here and on the phone. The rest is the same for every build, and the runner finds the file unchanged.
function Set-Front([string]$Path,[string]$From){ $front="$From/front.bin"; [byte[]]$bytes=[IO.File]::ReadAllBytes($front); if($bytes.Length -ne $numbers.Weights.Front){ throw "$front has another length." }
    $file_=[IO.File]::OpenWrite($Path); try{ $file_.Write($bytes,0,$bytes.Length) }finally{ $file_.Dispose() }; $temp='/data/local/tmp/yue2-front'
    try{ $null=& $Adb push -Api -Device $script:phone $front $temp; $null=Invoke-Phone "run-as $app sh -c 'cat $temp | dd of=$folder/weights.bin bs=65536 conv=notrunc 2>/dev/null'" }finally{ $null=Invoke-Phone "rm -f $temp" }
    $hash=(Get-FileHash -LiteralPath $front).Hash; if((Invoke-Phone "run-as $app head -c $($bytes.Length) $folder/weights.bin | sha256sum").Split(' ')[0] -ne $hash){ throw 'The first bytes on the phone are not this build''s.' } }
function Remove-Weights{ if($script:ours){ $null=Invoke-Phone "run-as $app rm -f $folder/weights.bin $folder/weights.bin.yue2"; $null=Invoke-Phone "run-as $app sh -c 'if test -f $folder/weights.bin.before-yue2; then mv $folder/weights.bin.before-yue2 $folder/weights.bin; fi'"; $script:ours=$false; Say '  The weights are off the phone again.' } }

function Read-Writer([byte[]]$got,[hashtable]$m){
    [byte[]]$want=[IO.File]::ReadAllBytes("$library/writer/$($m.Expected)"); [int]$from=$m.Head+8*$m.From; [int]$same=0; [int]$first=-1; for([int]$n=0;$n -lt $m.Turns;$n++){ if([BitConverter]::ToInt64($got,$from+8*$n) -eq [BitConverter]::ToInt64($want,8*$n)){ $same++ }elseif($first -lt 0){ $first=$n } }
    Say $($same -eq $m.Turns ? "  All $same tokens are the simulator's, number for number." : "  NOT the simulator's: $same of $($m.Turns) tokens are the same, the first other one is number $($first+1).")
    $end=[double[]]::new($m.Turns+1); for([int]$n=0;$n -lt $m.Turns;$n++){ [double]$last=0; for([int]$t=1;$t -lt $m.Threads;$t++){ $last=[Math]::Max($last,[BitConverter]::ToInt64($got,$m.Ticks+$m.Row*($n*$m.Threads+$t)+8*($m.Marks-1))/19200.0) }; $end[$n+1]=$last }
    $end[0]=[BitConverter]::ToInt64($got,$m.Ticks+$m.Row+0)/19200.0; $ms=[double[]]::new($m.Turns); for([int]$n=0;$n -lt $m.Turns;$n++){ $ms[$n]=$end[$n+1]-$end[$n] }
    [int]$skip=$m.Turns -gt $m.Prompt+20 -and !$m.From ? $m.Prompt : 0; [double[]]$music=$ms[$skip..($m.Turns-1)]; $sorted=[double[]]($music|Sort-Object); [double]$all=($music|Measure-Object -Sum).Sum; [double]$rate=1000*$music.Length/$all
    Say (Show '  {0} {1} tokens in {2:0.00} s: {3:0.0} tokens a second. A token: median {4:0.0} ms, slowest {5:0.0} ms. The very first took {6:0.0} ms.' $music.Length ($skip ? 'music' : $m.From ? 'later' : 'first') ($all/1000) $rate $sorted[[int][Math]::Floor($sorted.Length/2)] $sorted[-1] $ms[0])
    Say (Show '  Weights read while computing: {0:0.0} GB/s. Getting the weights ready after opening: {1:0.00} s. Clock: {2:0} MHz.' ($rate*$m.TokenBytes/1e9) (([BitConverter]::ToInt64($got,1016)-[BitConverter]::ToInt64($got,0))/19.2e6) (([BitConverter]::ToInt64($got,1008)-[BitConverter]::ToInt64($got,1000))/(([BitConverter]::ToInt64($got,8)-[BitConverter]::ToInt64($got,0))/19.2)))
    if($music.Length -ge 200){ Say ('  Tokens a second, 50 at a time: '+((0..([int][Math]::Floor($music.Length/50)-1)|ForEach-Object{ Show '{0:0.0}' (50000/($music[(50*$_)..(50*$_+49)]|Measure-Object -Sum).Sum) }) -join ' ')) }
    $wait=0..($m.Threads-1)|ForEach-Object{ [int]$t=$_; [double]$sum=0; for([int]$n=$skip;$n -lt $m.Turns;$n++){ $sum+=[BitConverter]::ToUInt32($got,$m.Ticks+$m.Row*($n*$m.Threads+$t)+$m.Row-4)/19200.0 }; Show '{0} {1:0.0}' ($t ? "vector $t" : 'copies') ($sum/$music.Length) }; Say "  Waiting, ms a token: $($wait -join ', ')"
    $rate
}
function Invoke-Writer{
    Say ''; Say '== 2. YuE2''s token writer, 4-bit weights, vector unit only'; $weights=Get-Weights; $script:ours=$false
    try{ Send-Weights $weights; $rates=@{}; foreach($build in $Builds){ $rates[$build]=@{song=[Collections.Generic.List[double]]::new();kept=[Collections.Generic.List[double]]::new()} }
        foreach($time in 1..$Times){ foreach($build in $Builds){ [string]$place=$build ? "$library/writer/$build" : "$library/writer"; if($build){ Set-Front $weights $place }; [string]$which=($build ? ", build '$build'" : '')+($Times -gt 1 ? ", run $time of $Times" : '')
            foreach($name in 'plain','song','kept'){ if($name -eq 'plain' -and $time -gt 1){ continue }; $m=$numbers.Writer[$name]; Say "  -- $($m.Title)$which"; $got=Invoke-Job "$place/$name" "$library/writer" 600; if(!$got){ continue }
                $rate=Read-Writer $got $m; if($name -ne 'plain'){ $rates[$build][$name].Add($rate) }; $load=[regex]::Match($script:said,'MappingMs=([\d.]+)'); if($load.Success){ Say (Show '  Loading the weights into shared memory: {0:0.0} s' ([double]::Parse($load.Groups[1].Value,$culture)/1000)) }
                $back=[regex]::Match($script:said,'StartupRestored=\w+'); if($back.Success){ Say "  $($back.Value)" } } } }
        foreach($build in $Builds){ foreach($name in 'song','kept'){ $s=[double[]]($rates[$build][$name]|Sort-Object); if($s.Length){ Say (Show '  {0}{1}, {2} run(s): median {3:0.0} tokens a second, slowest {4:0.0}, first run {5:0.0}.' ($build ? "$build, " : '') ($name -eq 'song' ? '750 tokens' : 'near the end of a full song') $s.Length $s[[int][Math]::Floor($s.Length/2)] $s[0] $rates[$build][$name][0]) } } }
        Say '  The music plays at 25. llama.cpp on a OnePlus 11 (measured December 26, 2026, median of 15): 40.6, and 15.8 near the end of a full song.'
    }finally{ try{ Remove-Weights }catch{ Say "  The weights may still be on the phone: $($_.Exception.Message)" } }
}
foreach($part in $Parts){ try{ if($part -eq 'probe'){ Invoke-Probe }else{ Invoke-Writer } }catch{ Say "  Part '$part' stopped: $($_.Exception.Message)" } }
Say ''; Say "Written to $file. Please send that file back."
