# Compares two builds of the writer step by step: same routines, same order, same numbers; addresses may differ only by where moved numbers live.
param([string]$Old,[string]$New,[long[]]$Sizes)
$ErrorActionPreference='Stop'; $a=[IO.File]::ReadAllBytes("$Old/song/front.bin"); $b=[IO.File]::ReadAllBytes("$New/song/front.bin"); $pa=Import-Clixml "$Old/program.clixml"; $pb=Import-Clixml "$New/program.clixml"
if($a.Length -ne $b.Length){ throw 'front length' }; [int]$steps=0; [int]$moved=0; [int]$shifted=0; $shift=@{}; $map=@{}; $lists=@($pa.Once)+@($pa.Lists); $listsB=@($pb.Once)+@($pb.Lists); $inLists=[Collections.BitArray]::new($a.Length)
$routine=@{}
for([int]$n=0;$n -lt $lists.Count;$n++){ if($lists[$n].At -ne $listsB[$n].At -or $lists[$n].Steps -ne $listsB[$n].Steps){ throw "list $n" }; [int]$count=$n ? $lists[$n].Steps : $pa.KeptSteps
    for([int]$i=0;$i -lt $count;$i++){ [int]$o=$lists[$n].At+32*$i; $steps++; $fa=[BitConverter]::ToUInt32($a,$o); $fb=[BitConverter]::ToUInt32($b,$o); $ra=[BitConverter]::ToUInt32($a,$o+4); $rb=[BitConverter]::ToUInt32($b,$o+4)
        if($routine.ContainsKey($ra)){ if($routine[$ra] -ne $rb){ throw "routine at list $n step $i" } }else{ $routine[$ra]=$rb }
        for([int]$j=0;$j -lt 6;$j++){ $ka=($fa -shr (3*$j)) -band 7; $kb=($fb -shr (3*$j)) -band 7; $va=[BitConverter]::ToUInt32($a,$o+8+4*$j); $vb=[BitConverter]::ToUInt32($b,$o+8+4*$j)
            if($ka -eq $kb -and $va -eq $vb){ if($ka -eq 3){ $map["3:$va"]="3:$vb" }; continue }
            if($ka -eq 2 -and $kb -eq 2){ $shift[[long]$vb-[long]$va]=1; $shifted++; continue }
            if($ka -eq 3 -and $kb -eq 2){ if($map.ContainsKey("3:$va") -and $map["3:$va"] -ne "2:$vb"){ throw "address 3:$va goes to two places" }; $map["3:$va"]="2:$vb"; $moved++; continue }
            throw "list $n step $i argument ${j}: ${ka}:$va became ${kb}:$vb" } } }
if(@($routine.Values|Sort-Object -Unique).Count -ne $routine.Count){ throw 'two routines became one' }
# everything outside the lists: tables, records, the copies' list
[long]$other=0; [int]$l0=($lists.At|Measure-Object -Minimum).Minimum; for([int]$i=0;$i -lt $l0;$i++){ if($a[$i] -ne $b[$i]){ $other++ } }
$went=$map.GetEnumerator()|Where-Object{ $_.Value -like '2:*' }|ForEach-Object{ [pscustomobject]@{From=[long]$_.Key.Substring(2);To=[long]$_.Value.Substring(2)} }|Sort-Object From
$deltas=$went|Group-Object{ $_.To-$_.From }; "$steps steps the same; $moved addresses moved, $shifted shifted by $($shift.Keys -join ',') bytes; bytes that differ outside the lists: $other; routines $($routine.Count)"
foreach($g in $deltas){ "  moved together: $($g.Count) places, fast $($g.Group[0].From) to $($g.Group[-1].From) -> memory $($g.Group[0].To) to $($g.Group[-1].To)" }
$stay=$map.GetEnumerator()|Where-Object{ $_.Value -like '3:*' }|ForEach-Object{ [long]$_.Key.Substring(2) }; [int]$left=0; $spans=foreach($g in $deltas){ ,@($g.Group[0].From,$g.Group[-1].From) }; foreach($x in $stay){ foreach($s in $spans){ if($x -ge $s[0] -and $x -le $s[1]){ $left++ } } }; "  addresses left behind inside a moved stretch: $left"
$to=[long[]]$went.To; "  new places all between the results ($(8*$pa.Room)) and the next thing in memory ($(8*$pa.Room+($shift.Keys|Measure-Object -Maximum).Maximum) or more): $(@($to|Where-Object{ $_ -lt 8*$pa.Room -or $_ -ge 8*$pa.Room+($shift.Keys|Measure-Object -Maximum).Maximum }).Count) outside"
foreach($job in 'plain','song','kept'){ $x=[IO.File]::ReadAllBytes("$Old/$job/libkokoro_generator_tail_skel.so"); $y=[IO.File]::ReadAllBytes("$New/$job/libkokoro_generator_tail_skel.so"); if($x.Length -ne $y.Length){ throw "$job library length" }; [int]$d=0; [int]$odd=0
    for([int]$i=0;$i+4 -le $x.Length;$i+=4){ $u=[BitConverter]::ToUInt32($x,$i); $v=[BitConverter]::ToUInt32($y,$i); if($u -ne $v){ $d++; if((($u -bxor $v) -band 0xFF200000L) -or (($u -shr 24) -notin 0x71,0x72)){ $odd++ } } }; "  $job library: $($x.Length/4) words, $d differ, $odd of them anything but a loaded constant" }
