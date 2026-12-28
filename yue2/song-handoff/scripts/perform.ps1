# performs a typed form. kind band: the instrumental, section by section. kind lead: the singer, 4 bars at a time, hearing the band; where the band leads, the band's own bars are the song.
# Each section knows itself plus one other: the section named in Remember (its first 4 bars), or the one before.
# out kind(band|lead) seed feed bandsong(-)
$ErrorActionPreference="Stop"; $out,$kind,$seed,$feed,$bs=$args; . /home/user/w/s/form.ps1; Add-Type -Path /home/user/w/s/Cal7.dll; $net=[Cal7]::new('/home/user/w/q8.gguf'); $log="/home/user/w/live-$out.log"; Set-Content $log "start $(Get-Date -f HH:mm:ss)"
$bo=$kind -eq 'band'; [int[]]$band=[int[]]::new(0); if(!$bo){ $band=(Get-Content "/home/user/w/songs-$bs.txt") -split ' ' }; $all=New-Form; $bl=$all.CodeAt(1); $ph=4*$bl; [int[]]$h=[int[]]::new(0); $tot=$all.CodeAt($all.Bars())
if(Test-Path "/home/user/w/songs-$out.txt"){ $h=[int[]]((Get-Content "/home/user/w/songs-$out.txt") -split ' ') }
$tries=@(@(0,0,1),@(0,1000,0.3),@(0.5,2000,0.3),@(1,3000,0.1),@(1,4000,0))  # more guidance, new seed, share of the band feed
[int[]]$old=@(); if($env:REDO){ $old=(Get-Content "/home/user/w/songs-$env:OLD.txt") -split ' ' }
while($h.Count -lt $tot){ $w=New-Form; $bar=$h.Count/$bl; $s=$w.Sections|?{ $bar -ge $_.Start -and $bar -lt $_.Start+$_.Bars }; $i=[Array]::IndexOf($w.Sections,$s); $ss=$s.Start*$bl; $se=$ss+$s.Bars*$bl
  if($bo -and $s.BandRemember){ $s.Remember=$s.BandRemember }
  if($env:REDO -and $s.Name -notin ($env:REDO -split ',')){ $h+=$old[$ss..($se-1)]; continue }
  if(!$bo -and $s.Lead -eq 'Band'){ $h+=$band[$ss..($se-1)]; Add-Content $log "bar $bar $($s.Name): the band plays"; continue }
  $r=if($s.Remember){ $w.Sections|? Name -eq $s.Remember }elseif($i -gt 0 -and ($bo -or $w.Sections[$i-1].Lead -ne 'Band')){ $w.Sections[$i-1] }else{ $null }
  [int[]]$hh=[int[]]::new(0); [int[]]$near=[int[]]::new(0); if($r){ $rs=$r.Start*$bl; if($s.Remember){ if($r.Bars -gt 4){ if($r.Part){ $r.Part=$r.Part[0..3] }; $r.Lines=$r.Lines[0..([Math]::Min($r.Lines.Count,4/$r.BarsPerLine)-1)]; $r.Bars=4 } }; $re=$rs+$r.Bars*$bl; $hh=$h[$rs..($re-1)]; if(!$bo){ $near=$band[$rs..($re-1)] }; $w.Sections=$r,$s }else{ $w.Sections=@($s) }
  if(!$bo){ $near+=$band[$ss..($se-1)] }; if($h.Count -gt $ss){ $hh+=$h[$ss..($h.Count-1)] }; foreach($q in $w.Sections){ $q.Remember='' }; $w.Check(); $h0=$hh.Count
  $main=$w.Prompt($s,$bo,$false); $bare=$w.Prompt($s,$bo,$true); [int[]]$ip=if($bo){ 1 }else{ $w.Prompt($s,$true,$false) }; $as=$bo ? $s.BandAvoidPush : $s.AvoidPush; [int[]]$aw=[int[]]::new(0); if($as -gt 0){ $aw=$w.Away($s,$bo) }; $push=$bo ? 1.5 : $s.Push; $n=$bo ? ($se-$h.Count) : $ph
  $need=if($bo){ -99 }elseif($s.BarsPerLine -eq 2 -and $s.Lines[0].Length -gt 34){ 0.55 }elseif($s.Name -match "Chorus|Soar" -and ($s.Remember -match "Chorus" -or $bar -gt $s.Start)){ 0.04 }else{ 0.15 }; $best=-99; $keep=$null
  foreach($t in $tries){ $look=[Func[int,bool]]{ param($q) $d=$q-$h0; !$bo -and $d -eq 2*$bl -and (($net.Pull[0..($d-1)]|Measure-Object -Average).Average -lt $need*0.4) }
    $x=$net.SingP($main,$bare,$hh,$n,[float]($push+$t[0]),[int]$seed+$h.Count+$t[1],$ip,$near,([float]$feed*$t[2]),$bl,$look,$bl,$aw,[float]$as)
    $m=($net.Pull[0..($x.Count-1)]|Measure-Object -Average).Average; $v=($net.Voice[0..($x.Count-1)]|Measure-Object -Average).Average; $wrong=!$bo -and $s.AvoidLines -and $v -gt 0
    Add-Content $log "$(Get-Date -f HH:mm:ss) bar $bar $($s.Name) guidance $(1+$push+$t[0]) take $($t[1]/1000+1) band $([float]$feed*$t[2]): pull $($m.ToString('n2')) over $($x.Count) codes, avoided $((-$v).ToString('n2'))"
    if($x.Count -eq $n -and ($null -eq $keep -or $m-($wrong ? 5 : 0) -gt $best)){ $best=$m-($wrong ? 5 : 0); $keep=$x }; if($x.Count -eq $n -and $m -ge $need -and !$wrong){ break } }
  if($null -eq $keep){ Add-Content $log "bar ${bar}: every take lost the words early, singing it through"; $keep=$net.SingP($main,$bare,$hh,$n,[float]($push+1),[int]$seed+$h.Count+5000,$ip,$near,([float]$feed*0.1),$bl,$null,0,$aw,[float]$as) }
  $h+=$keep; $h -join ' '|Set-Content "/home/user/w/songs-$out.txt" }
$h -join ' '|Set-Content "/home/user/w/songs-$out.txt"
$all.Prompt($all.Sections[$bo ? 0 : 4],$bo,$false) -join ' '|Set-Content "/home/user/w/prompt-$out.txt"; "$out done, $($h.Count) codes; $(Get-Date -f HH:mm:ss)"
