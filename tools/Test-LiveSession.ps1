# The live session on this PC with the real front end, and in the DSP's place a stand-in that keeps its side of the protocol and
# "speaks" the pitch: every sample is its tick's pitch. So each sound that comes out can be checked, tick by tick, against what the
# front end made. -Pair is a folder from Build-PowerML.ps1. It also checks that overlapping parts of consecutive spans agree. It says nothing about the generator itself.
param([Parameter(Mandatory)][string]$Assembly,[Parameter(Mandatory)][string]$Tables,[Parameter(Mandatory)][string]$Scales,[Parameter(Mandatory)][string]$Pair,[ValidateSet('Document','Talk','Voices','Pieces','Long','Failure')][string]$Part='Document',[int]$Workers=2,[int]$SpanMs=23,[switch]$OwnState,[switch]$FollowPitch)
$ErrorActionPreference='Stop'; $M=[Runtime.InteropServices.Marshal]
. "$PSScriptRoot/../src/runspace/Kokoro.LiveSession.ps1"; $systemScript=(Resolve-Path "$Pair/PowerML.ps1").Path; . $systemScript
$ring=@{Slots=4;At=4096;SlotBytes=462848;XBytes=458752;SeedsAt=460416;PcmAt=1855488;PcmSlotBytes=233472;LevelsAt=2789376;LevelSlotBytes=446464;LoopFirst=2;Closing=2;Tiles=5299;InputBytes=4575232;OutputBytes=4096}
$standIn=@'
param($Invoke,$Arguments) $ErrorActionPreference='Stop'; $M=[Runtime.InteropServices.Marshal]; $base=$Invoke.Base; $r=$Invoke.Ring; $tail=$null; $pitch=@{}; $last=$null
for($k=0;;$k++){
    $w=[Diagnostics.Stopwatch]::StartNew(); while($M::ReadInt32($base,0) -le $k -or $M::ReadInt32($base,4)+$r.Slots -le $k){ if($w.ElapsedMilliseconds -gt 60000){ return 1 }; [Threading.Thread]::Sleep(1) }
    $w.Restart(); $slot=[IntPtr]::Add($base,[int]($r.At+($k%$r.Slots)*$r.SlotBytes)); $x=[byte[]]::new(458752); $M::Copy($slot,$x,0,$x.Length); $f=[int[]]::new(404); $M::Copy([IntPtr]::Add($slot,458752),$f,0,404)
    # This span's first two tiles are the last two of the one before (one, after span 0).
    if($k){ if(-not [Linq.Enumerable]::SequenceEqual([ArraySegment[byte]]::new($x,0,65536),[ArraySegment[byte]]::new($tail,$(if($k -eq 1){11}else{12})*32768,65536))){ throw "Span $k does not overlap the one before." } }
    $tail=$x; $from=if($k){384*$k+16}else{0}; for($i=0;$i -lt $(if($k){388}else{404});$i++){ $t=$from+$i; if($pitch.ContainsKey($t) -and $pitch[$t] -ne $f[$i]){ throw "Pitch at tick $t changed." }; $pitch[$t]=$f[$i] }
    $level=[int[]]::new(16); $levelAt=[IntPtr]::Add($base,[int]($r.LevelsAt+($k%$r.Slots)*$r.LevelSlotBytes)); $M::Copy($levelAt,$level,0,16); for($e=0;$e -lt 4;$e++){ if($level[2*$e] -ne 2147483647){ $b=[byte[]]::new(55296); $M::Copy([IntPtr]::Add($levelAt,128+55296*$level[2*$e+1]),$b,0,55296); $null=$Invoke.Levels.Add(@{Tick=384*$k+$(if($e){3.2*$level[2*$e]}else{-26}); Hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))}) } }
    $first=[Math]::Max(0,115200*$k-4640); $n=115200*$k+110560-$first; $pcm=[int16[]]::new($n)
    for($s=0;$s -lt $n;){ $t=[Math]::Floor(($first+$s)/300); $e=[Math]::Min($n,300*($t+1)-$first); $v=[int16](($pitch[[int]$t] -shr 10) -band 32767); [Array]::Fill($pcm,$v,$s,$e-$s); $s=$e }
    $M::Copy($pcm,0,[IntPtr]::Add($base,[int]($r.PcmAt+($k%$r.Slots)*$r.PcmSlotBytes)),$n)
    foreach($t in @($pitch.Keys)){ if($t -lt 384*$k-64){ $pitch.Remove($t) } }
    while($w.ElapsedMilliseconds -lt $Invoke.SpanMs){ [Threading.Thread]::Sleep(1) }; $M::Copy([long[]]@($k,0,($k*2+38400),(1400000+$k)),0,[IntPtr]::Add($base,160),4); [Threading.Thread]::MemoryBarrier(); $M::WriteInt32($base,128,$k+1)
    # The loop's end mark, read after each span from 2 on; then the two closing spans.
    if($null -eq $last -and $k -ge 2){ $mark=$M::ReadInt32($base,8); if($k+1 -eq $mark-2){ $last=$mark-1 } }; if($null -ne $last -and $k -eq $last){ return 0 } }
'@
$payloads=[Collections.Generic.List[object]]::new(); $abi=[pscustomobject]@{NewSharedPayload={param($Library,[byte[]]$Bytes,[int]$AllocationBytes=0) $n=[Math]::Max($AllocationBytes,$Bytes.Length); [pscustomobject]@{Pointer=[Runtime.InteropServices.Marshal]::AllocHGlobal($n)}}}
$raw=[IO.File]::ReadAllBytes($Scales); $scale=[double[]]::new(512); [Buffer]::BlockCopy($raw,0,$scale,0,4096)
$type=[Reflection.Assembly]::LoadFile((Resolve-Path -LiteralPath $Assembly).Path).GetType('KokoroLiveInput',$true)
$stand=@{Levels=[Collections.ArrayList]::new();Ring=$ring;Type=$type;SpanMs=$SpanMs;Base=[IntPtr]::Zero}
$live=Open-KokoroLive @{Abi=$abi;Native=[IntPtr]::Zero;Invoke=$stand;Handle=0;Weights=[byte[]]::new(4);Tables=[IO.File]::ReadAllBytes($Tables);Payloads=$payloads;Ring=$ring;InputType=$type;System=$systemScript;Composition='Preferred';Scales=$scale;Workers=$Workers;CallScript=$standIn;IdleMs=400;FollowPitch=[bool]$FollowPitch;Heights=@{af_alloy=0.9};State=$(if($OwnState){[initialsessionstate]::CreateDefault2()})}
$stand.Base=$live.Base
$text='The kettle was already warm.','Nobody had touched it since morning, so she stood by the window and tried to remember who else had a key.','Yes.','It took the better part of an hour to find the drawer, and when it opened there was only a folded map, two pencils, and a note that said, "Not here."','Try the shed.'
# The generator has to get each voice's steady levels, or with -FollowPitch those of its running pitch: worked out here from the passages' own pitch, laid end to end from tick 0.
$own={param($lines,$systems) $state=@{}; $at=0; $n=0; $step=$FollowPitch ? 0.0041579966 : 0.0; $list=[Collections.Generic.List[object]]::new(); $was=$null
    for($q=0;$q -lt $lines.Count;$q++){ $from=$systems ? $systems[$q] : $live.Kokoro; $made=Invoke-KokoroStages $from $lines[$q]; $name=$from.Composition.Voice; $size=$name -ceq 'af_alloy' ? 0.9 : 1.0
        if(!$state[$name]){ $state[$name]=[double[]]@((184*$size),(51*$size*51*$size)) }; $x=$state[$name]
        for($i=0;$i -lt $made.F0.Length;$i++){ if(($at+$i)%128 -eq 0 -or $name -cne $was){ $was=$name; $list.Add(@{Tick=$at+$i;Style=$made.Style;Voice=$name;Size=$size;Mean=$x[0];Spread=[Math]::Sqrt($x[1])}) }
            if($made.F0[$i] -gt 10){ $off=[double]$made.F0[$i]-$x[0]; $x[0]+=$step*$off; $x[1]=(1-$step)*($x[1]+$step*$off*$off) } }; $at+=$made.F0.Length }
    foreach($l in $list){ $kms=Get-KokoroGeneratorCoefficients $live.Style $l.Style (Get-KokoroVoiceLevels $live.Kokoro $live.Style $l.Voice -Follow:$FollowPitch -Middle (184*$l.Size) -Wide (51*$l.Size)) ([float[]]$type::Typical($l.Mean,$l.Spread)); $b=[byte[]]::new(55296); [Array]::Copy($kms,$b,55296); $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))
        $heard=@($stand.Levels).Where({ $_.Tick -le $l.Tick+4 }) | Sort-Object { $_.Tick } | Select-Object -Last 1; if($heard.Hash -cne $hash){ throw "The level at tick $($l.Tick) is another." }; $n++ }; "$n levels right" }
$want={param([string[]]$lines) $all=[Collections.Generic.List[int16]]::new(); foreach($l in $lines){ foreach($h in (Invoke-KokoroStages $live.Kokoro $l).F0){ $v=[int16](([int][Math]::Round([double]$h*65536) -shr 10) -band 32767); for($i=0;$i -lt 300;$i++){ $all.Add($v) } } }; ,$all.ToArray() }
$got={ $b=Get-KokoroLiveSound $live; $o=[int16[]]::new($b.Length/2); [Buffer]::BlockCopy($b,0,$o,0,$b.Length); ,$o }
$same={param([int16[]]$a,[int16[]]$b,$what) if(-not [Linq.Enumerable]::SequenceEqual($a,$b)){ throw "$what : $($a.Length) samples, wanted $($b.Length)." } }
trap { $x=$_.Exception; while($x){ "$($x.GetType().Name): $($x.Message) $($x.ErrorRecord.ScriptStackTrace)"; $x=$x.InnerException }; $_.ScriptStackTrace; exit 1 }
$mark={ param($x) [Console]::Error.WriteLine("$([DateTime]::Now.ToString('HH:mm:ss.f')) $x") }
try{ try{
    if($Part -ceq 'Document'){
        $expected=& $want $text; foreach($pass in 1,2){ Start-KokoroLive $live; Add-KokoroLiveText $live $text; Wait-KokoroLive $live -Stop; & $same (& $got) $expected "Document pass $pass"; & $own $text; $stand.Levels.Clear()
            "Document pass=$pass Seconds=$($live.Samples/24000) Ms=$([int]$live.Clock.Elapsed.TotalMilliseconds) FirstMs=$([int]$live.FirstAt) Spans=$($live.Feed.Spans) LevelSets=$($live.LevelSets) LevelMs=$([int]$live.LevelMs) PackMs=$([int]$live.PackMs) CopyMs=$([int]$live.CopyMs) $(Get-KokoroLivePace $live) Clock=$(Get-KokoroLiveSpanClock $live)"
        $wrong=@($live.Spans).Where({ $_.Cycles -ne 1400000+$_.Span }).Count; if($wrong){ throw "$wrong spans have another's times." }; if($live.Spans.Count -lt $live.Feed.Next/2){ throw "Only $($live.Spans.Count) of $($live.Feed.Next) spans have their times." }; if($live.Spans.Count -lt $live.Feed.Next-2){ "$($live.Feed.Next-$live.Spans.Count) of $($live.Feed.Next) spans passed too quickly to be timed, on a busy PC" } } }
    if($Part -ceq 'Talk'){
        # A line, a pause, a line; then a line interrupted while it is being said, and the answer to it; then the stop.
        $a=& $want $text[0]; $b=& $want $text[2]; $c=& $want $text[4]; Start-KokoroLive $live; Add-KokoroLiveText $live $text[0]; Wait-KokoroLive $live; "First sound after $([int]$live.FirstAt) ms"; & $same (& $got) $a 'First line'
        # The app's loop goes on through the pause; the stand-in asks for a sign of life every 400 ms here.
        $w=[Diagnostics.Stopwatch]::StartNew(); while($w.ElapsedMilliseconds -lt 1500){ $null=Step-KokoroLive $live; [Threading.Thread]::Sleep(1) }; if($live.IdleSpans -lt 2){ throw 'No silent spans in the pause.' }; & $same (& $got) $a 'Silence during the pause'; Add-KokoroLiveText $live $text[2]; Wait-KokoroLive $live; & $same (& $got) ([int16[]]($a+$b)) 'After a pause'
        Add-KokoroLiveText $live $text[3]; while($live.Samples -le $a.Length+$b.Length){ if(-not (Step-KokoroLive $live)){ [Threading.Thread]::Sleep(0) } }; $said=$live.Samples; $prefix=[int16[]](& $got)
        $w=[Diagnostics.Stopwatch]::StartNew(); Clear-KokoroLive $live; Add-KokoroLiveText $live $text[4]; Wait-KokoroLive $live; "Answer after an interruption in $([int]$w.Elapsed.TotalMilliseconds) ms"; & $same (& $got) ([int16[]]($prefix+$c)) 'After an interruption'
        # Prepared while something else is said: not heard until asked for, kept through an interruption, never heard once dropped.
        $prefix=[int16[]](& $got); $early=Start-KokoroLiveText $live $text[2]; $never=Start-KokoroLiveText $live $text[1]; Stop-KokoroLiveText $never; Clear-KokoroLive $live; while(-not $early.Done){ [Threading.Thread]::Sleep(1) }; & $same (& $got) $prefix 'Prepared only'
        $w=[Diagnostics.Stopwatch]::StartNew(); Add-KokoroLivePrepared $live $early; Wait-KokoroLive $live; "Prepared text said in $([int]$w.Elapsed.TotalMilliseconds) ms"; & $same (& $got) ([int16[]]($prefix+$b)) 'Prepared'
        $w.Restart(); Wait-KokoroLive $live -Stop; "Stopped in $([int]$w.Elapsed.TotalMilliseconds) ms, $($live.Feed.Spans) spans" }
    if($Part -ceq 'Voices'){
        # A line in the composition's voice, one in another, and the first again: each as that voice alone says it. The other is given a
        # height of its own, since the stand-in speaks only the pitch.
        $packs=$live.Kokoro.Manifest.VoicePacks; $packs.Height['af_alloy']=0.9; if(!$packs['Calibrated']){ $packs.Calibrated=@{af_alloy=@{GainDb=-1.7}} }; "Own calibration: $([bool]$packs.Calibrated.af_alloy.File)"; $a=& $want $text[0]; $other=Select-Kokoro $live.Kokoro @{Voice='af_alloy'}; $first=$live.Kokoro; $live.Kokoro=$other; $b=& $want $text[1]; $live.Kokoro=$first; $heart=& $want $text[1]
        $b=[int16[]]@(foreach($v in $b){ [Math]::Floor($v*[Math]::Round(32768*[Math]::Pow(10,-1.7/20))/32768+0.5) })
        if([Linq.Enumerable]::SequenceEqual([int16[]]$b,[int16[]]$heart)){ throw 'The two voices are the same.' }
        Start-KokoroLive $live; Add-KokoroLiveText $live $text[0]; Add-KokoroLiveText $live $text[1] -Voice af_alloy; Add-KokoroLiveText $live $text[0]; Wait-KokoroLive $live -Stop; & $same (& $got) ([int16[]]($a+$b+$a)) 'Two voices'; & $own @($text[0],$text[1],$text[0]) @($first,$other,$first)
        if((Get-KokoroGeneratorCoefficients $live.Style (Invoke-KokoroStages $other $text[0]).Style (Get-KokoroVoiceLevels $first $live.Style 'af_alloy')) -join ',' -ceq ((Get-KokoroGeneratorCoefficients $live.Style (Invoke-KokoroStages $first $text[0]).Style (Get-KokoroVoiceLevels $first $live.Style 'Heart')) -join ',')){ throw 'Both voices have the same levels.' }
        # The kernel refuses a level outside the generator's range, so every pack's row is worked out once.
        foreach($name in $packs.LevelRows){ $null=Get-KokoroGeneratorCoefficients $live.Style (Invoke-KokoroStages $first $text[2]).Style (Get-KokoroVoiceLevels $first $live.Style $name) }
        "Voices Seconds=$($live.Samples/24000) LevelSets=$($live.LevelSets)" }
    if($Part -ceq 'Pieces'){
        # Passages cut into pieces, as finished speech from outside: the same sound as the passages whole, and with an interruption.
        $cut={param($made,[int]$size) $n=$made.F0.Length; for($at=0;$at -lt $n;$at+=$size){ $m=[Math]::Min($size,$n-$at); $f=[float[]]::new(512*$m); for($c=0;$c -lt 512;$c++){ [Array]::Copy($made.Field,$c*$n+$at,$f,$c*$m,$m) }; $h=[float[]]::new($m); [Array]::Copy($made.F0,$at,$h,0,$m); [pscustomobject]@{Field=$f;F0=$h;Style=$made.Style} } }
        $expected=& $want $text; $made=@(foreach($l in $text){ Invoke-KokoroStages $live.Kokoro $l })
        foreach($size in 384,100){ Start-KokoroLive $live; foreach($one in $made){ Add-KokoroLivePiece $live @(& $cut $one $size) }; Wait-KokoroLive $live -Stop; & $same (& $got) $expected "Pieces of $size"; "Pieces of $size right" }
        Start-KokoroLive $live; Add-KokoroLivePiece $live @(& $cut $made[1] 384); while(-not $live.Samples){ $null=Step-KokoroLive $live }; Clear-KokoroLive $live; $heard=[int16[]](& $got); Add-KokoroLivePiece $live @(& $cut $made[0] 384); Wait-KokoroLive $live -Stop; & $same (& $got) ([int16[]]($heard+(& $want $text[0]))) 'After an interruption' }
    if($Part -ceq 'Long'){
        # One line of forty short sentences is longer than the feed's room, and one of eighty, or of many numbers, more than the front end
        # reads at once. All of it has to be said, with other text before and after.
        $few='Yes. No. Stop. Go. Wait. Look. Run. Sit.'; $forty=@($few)*5 -join ' '; $numbers=@(1..40 | ForEach-Object { [string](1234+977*$_) }) -join ', '
        $a=& $want $text[0]; $b=& $want $forty; $refused=$false; try{ $null=Invoke-KokoroStages $live.Kokoro "$forty $forty" } catch { $refused=$true }; if(-not $refused){ throw 'The front end takes eighty sentences now: this tests nothing.' }
        Start-KokoroLive $live; Add-KokoroLiveText $live $text[0],$forty,"$forty $forty",$text[0]; Wait-KokoroLive $live -Stop; & $same (& $got) ([int16[]]($a+$b+$b+$b+$a)) 'Long lines'
        Start-KokoroLive $live; Add-KokoroLiveText $live "$forty $forty"; Wait-KokoroLive $live -Stop; & $same (& $got) ([int16[]]($b+$b)) 'A long line first'
        Start-KokoroLive $live; Add-KokoroLiveText $live $numbers,$text[0]; Wait-KokoroLive $live -Stop; $all=[int16[]](& $got); $tail=[int16[]]::new($a.Length); if($all.Length -lt $a.Length+24000*20){ throw 'Numbers are missing.' }; [Array]::Copy($all,$all.Length-$a.Length,$tail,0,$a.Length); & $same $tail $a 'After the numbers'
        "Long lines said in full: $($b.Length/24000) s in one piece, twice that in two, numbers $(($all.Length-$a.Length)/24000) s" }
    if($Part -ceq 'Failure'){
        # A passage that fails: before anything of it was promised, after its pitch was, and with its beginning laid down already. It is
        # reported once, and the text after it is said in full.
        $a=& $want $text[0]; $made=Invoke-KokoroStages $live.Kokoro $text[1]; $n=$made.F0.Length; $begin=200; $some=[float[]]::new(512*$begin); for($c=0;$c -lt 512;$c++){ [Array]::Copy($made.Field,$c*$n,$some,$c*$begin,$begin) }; $first=[int16[]](& $want $text[1])[0..(300*$begin-1)]
        foreach($when in 'Before','Planned','Begun'){ Start-KokoroLive $live; Add-KokoroLiveText $live $text[0]; $job=[hashtable]::Synchronized(@{Voice='';Done=$false;Error=$null;Dropped=$false}); $live.Waiting.Enqueue($job); Add-KokoroLiveText $live $text[0],$text[0]
            if($when -cne 'Before'){ $job.F0=$made.F0; $job.Style=$made.Style; $job.Shaped=$true }; if($when -ceq 'Begun'){ $job.Early=$type::Round($some,$scale) }
            $limit=[Diagnostics.Stopwatch]::StartNew(); while($when -ceq 'Before' ? $live.Waiting.Peek() -ne $job : $when -ceq 'Planned' ? !$job.Planned : !$job.Laid){ $null=Step-KokoroLive $live -Hold; if($limit.ElapsedMilliseconds -gt 20000){ throw "Never $when." } }
            $job.Error='Made to fail.'; $told=0; for($try=0;$try -lt 3;$try++){ try{ Wait-KokoroLive $live; break } catch { if("$_" -cne 'Made to fail.'){ throw }; $told++ } }; if($told -ne 1){ throw "Told $told times." }
            Wait-KokoroLive $live -Stop; & $same (& $got) ([int16[]]($when -ceq 'Begun' ? $a+$first+$a+$a : $a+$a+$a)) "After a failure: $when"; "$when, then told once, and the rest was said" } }
    'Passed'
    } catch { & $mark "$($_.Exception.Message) $($_.ScriptStackTrace) sent $($live.Feed.Next) done $($M::ReadInt32($live.Base,128)) taken $($live.Taken) end $($live.Feed.Spans) call $($live.Calling.IsCompleted) $($live.Call.Streams.Error)"; throw }
} finally { Close-KokoroLive $live; foreach($p in $payloads){ $M::FreeHGlobal($p.Pointer) } }
