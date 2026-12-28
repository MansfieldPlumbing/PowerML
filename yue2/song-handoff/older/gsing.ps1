# prompt song-prefix push-list(comma) seeds(comma) leave(dots or -): one file per push, one seed a line
. /home/user/w/s/cal2.ps1; $pn,$out,$ps,$sd,$lv=$args; $ps=@("$ps" -split ',|\s+'); $sd=@("$sd" -split ',|\s+'); [int[]]$sk=@("$lv" -split '\.'|?{$_ -and $_ -ne '-'}); $net=[Cal]::new('/home/user/w/q8.gguf')
[float[]]$pu=@(foreach($a in $ps){ foreach($b in $sd){ $a } }); [int[]]$se=@(foreach($a in $ps){ $sd }); $r=$net.SingG((prompt-of $pn),$(if(Test-Path "/home/user/w/prompt-$pn-nolyr.txt"){ prompt-of "$pn-nolyr" }else{ prompt-of $pn }),([int]($env:FRAMES ? $env:FRAMES : 750)),$pu,$se,$sk)
$i=0; foreach($a in $ps){ @(foreach($b in $sd){ $r[$i] -join ' '; $i++ })|Set-Content "/home/user/w/songs-$out-g$a.txt" }; "$out $($ps -join '/') done"
