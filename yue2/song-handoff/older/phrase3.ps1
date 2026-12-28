# The singer, phrase by phrase, from a typed plan and an instrumental she can hear.
# out seed feed bandsong: every phrase is 4 bars. She knows only this section and the one before it. The pull of the words on what she just sang is
# measured as she goes; a phrase that loses the words is taken again from its bar line, with a new seed, then with firmer guidance.
$ErrorActionPreference="Stop"; $out,$seed,$feed,$bs,$form,$resume,$at=$args; if(!$form){ $form='full' }; . /home/user/w/s/dubplan.ps1
if(!(Test-Path /home/user/w/s/Cal7.dll)){ Add-Type -TypeDefinition (Get-Content -Raw /home/user/w/s/Cal7.cs) -CompilerOptions "-unsafe","-optimize+" -OutputType Library -OutputAssembly /home/user/w/s/Cal7.dll }
Add-Type -Path /home/user/w/s/Cal7.dll; $net=[Cal7]::new('/home/user/w/q8.gguf'); $log="/home/user/w/live-$out.log"; Set-Content $log "start $(Get-Date -f HH:mm:ss)"
[int[]]$band=(Get-Content "/home/user/w/songs-$bs.txt") -split ' '; $p=New-Dub -Full:($form -eq 'full'); $bl=$p.CodeAt(1); $tot=$p.CodeAt($p.Bars()); $end=if($env:BARS){ $p.CodeAt([int]$env:BARS) }else{ $tot }; [int[]]$h=[int[]]::new(0); $ph=4*$bl; if($resume){ $h=[int[]]((Get-Content "/home/user/w/songs-$resume.txt") -split ' ')[0..([int]$at*$bl-1)] }
$tries=@(@(0,0),@(0,1000),@(0.5,2000),@(1,3000),@(1,4000))
while($h.Count -lt $end){ $w=New-Dub -Full:($form -eq 'full'); $bar=$h.Count/$bl; $s=$w.Sections|?{ $bar -ge $_.Start -and $bar -lt $_.Start+$_.Bars }; $i=[Array]::IndexOf($w.Sections,$s); $a=[Math]::Max(0,$i-1); $z=[Math]::Max(1,$i)
  $ret=$s.Name -eq 'Outro'
  if($ret){ # the chorus returns: she remembers how she sang its first four bars, not the bridge she just left
    $c=$w.Sections|? Name -eq 'Chorus'; $cs=$w.CodeAt($c.Start); $c.Bars=4; $c.BarsPerLine=1; $os=$w.CodeAt($s.Start); $s.BarsPerLine=1; $s.Lines=$s.Lines+$s.Lines; $w.Sections=$c,$s; $w.BridgeAt=0; $w.Check()
    [int[]]$hh=$h[$cs..($cs+$ph-1)]; if($h.Count -gt $os){ $hh+=$h[$os..($h.Count-1)] }; [int[]]$near=$band[$cs..($cs+$ph-1)]+$band[$os..($tot-1)] }
  else{   $from=$w.CodeAt($w.Sections[$a].Start); $to=$w.CodeAt($w.Sections[$z].Start+$w.Sections[$z].Bars); $w.Sections=$w.Sections[$a..$z]; $w.BridgeAt=0; $w.Check()
  [int[]]$hh=[int[]]::new(0); if($h.Count -gt $from){ $hh=$h[$from..($h.Count-1)] }; [int[]]$near=$band[$from..($to-1)] }; $need=if($s.BarsPerLine -eq 2 -and $s.Lines[0].Length -gt 30){ 0.55 }else{ 0.12 }; $best=-9; $h0=$hh.Count
  $main=$w.Prompt($s,$false,$false); $bare=$w.Prompt($s,$false,$true); $ip=$w.Prompt($s,$true,$false); [int[]]$aw=$w.Away($s,$false); if($null -eq $aw){ $aw=[int[]]::new(0) }
  foreach($t in $tries){ $look=[Func[int,bool]]{ param($q) $d=$q-$h0; $d -eq 2*$bl -and (($net.Pull[0..($d-1)]|Measure-Object -Average).Average -lt $need*0.4) }
    $x=$net.SingP($main,$bare,$hh,$ph,[float]($s.Push+$t[0]),[int]$seed+$h.Count+$t[1],$ip,$near,[float]$feed,$bl,$look,$bl,$aw,[float]$s.AvoidPush)
    $m=($net.Pull[0..($x.Count-1)]|Measure-Object -Average).Average; Add-Content $log "$(Get-Date -f HH:mm:ss) bar $bar $($s.Name) guidance $(1+$s.Push+$t[0]) take $($t[1]/1000+1): pull $($m.ToString('n2')) over $($x.Count) codes"
    if($x.Count -eq $ph -and $m -gt $best){ $best=$m; $keep=$x }; if($x.Count -eq $ph -and $m -ge $need){ break } }
  if($best -eq -9){ Add-Content $log "bar ${bar}: every take lost the words early, singing it through"; $keep=$net.SingP($main,$bare,$hh,$ph,[float]($s.Push+1),[int]$seed+$h.Count+5000,$ip,$near,[float]$feed,$bl,$null,0,$aw,[float]$s.AvoidPush) }
  $h+=$keep; $h -join ' '|Set-Content "/home/user/w/songs-$out.txt" }
$p.Prompt($p.Sections[0],$false,$false) -join ' '|Set-Content "/home/user/w/prompt-$out.txt"; "$out done, $($h.Count) codes; $(Get-Date -f HH:mm:ss)"
