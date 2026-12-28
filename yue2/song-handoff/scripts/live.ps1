# sing a typed plan, reading it again at every bar line. A change (section, player, lead, energy, guidance) swaps the instructions and the same performance carries on.
# out form(short|full) kind(band|main) seed feed bandsong frames(0 = all) [slide]
# slide: each section is sung knowing only itself and the section before (its words, score, codes and band), so she can't fall behind
$ErrorActionPreference="Stop"; $out,$form,$kind,$seed,$feed,$bs,$cap,$slide=$args; . /home/user/w/s/dubplan.ps1
if(!(Test-Path /home/user/w/s/Cal7.dll)){ Add-Type -TypeDefinition (Get-Content -Raw /home/user/w/s/Cal7.cs) -CompilerOptions "-unsafe","-optimize+" -OutputType Library -OutputAssembly /home/user/w/s/Cal7.dll }
Add-Type -Path /home/user/w/s/Cal7.dll; $net=[Cal7]::new('/home/user/w/q8.gguf'); $log="/home/user/w/live-$out.log"; Set-Content $log "start $(Get-Date -f HH:mm:ss)"
$knobs="/home/user/w/knobs-$out.json"; $bo=$kind -eq 'band'; [float]$feed=$feed; [int[]]$band=@(); if($bs -and $bs -ne "-"){ $band=(Get-Content "/home/user/w/songs-$bs.txt") -split " " }
function now([int]$bar){ $p=New-Dub -Full:($form -eq 'full'); if(Test-Path $knobs){ $j=Get-Content -Raw $knobs|ConvertFrom-Json -AsHashtable; foreach($n in $j.Keys){ $s=$p.Sections|? Name -eq $n; if(!$s){ throw "No section named $n" }; foreach($f in $j[$n].Keys){ $s.$f=$j[$n][$f] } }; $p.Check() }
  $s=$p.Sections|?{ $bar -ge $_.Start -and $bar -lt $_.Start+$_.Bars }; if($bo -and !$j){ $s.Push=1.5 }; @{ p=$p; s=$s; key="$($p.Tags($s,$bo))|$($s.Push)" } }
$p=New-Dub -Full:($form -eq 'full'); $bl=$p.CodeAt(1); $tot=if([int]$cap){ [int]$cap }else{ $p.CodeAt($p.Bars()) }; [int[]]$h=@()
while($h.Count -lt $tot){ $c=now ($h.Count/$bl); $script:key=$c.key; Add-Content $log "$(Get-Date -f HH:mm:ss) bar $($h.Count/$bl) $($c.s.Name) guidance $(1+$c.s.Push): $($c.key)"
  $stop=[Func[int,bool]]{ param($s) $s+=$from; Add-Content $log "$(Get-Date -f HH:mm:ss) bar $($s/$bl)"; try{ (now ($s/$bl)).key -ne $script:key }catch{ Add-Content $log "ignored a bad change: $_"; $false } }
  $ip=if($band.Count){ $c.p.Prompt($c.s,$true,$false) }else{ [int[]]@(1) }
  $w=$c.p; $script:from=0; $band2=$band
  if($slide){ $i=[Array]::IndexOf($w.Sections,$c.s); $a=[Math]::Max(0,$i-1); $z=[Math]::Max(1,$i); $from=$w.CodeAt($w.Sections[$a].Start); $to=$w.CodeAt($w.Sections[$z].Start+$w.Sections[$z].Bars); $cc=$w.Chords; $w.Sections=$w.Sections[$a..$z]; $w.BridgeAt=0; $w.Check(); if($band.Count){ $band2=$band[$from..($to-1)] } }
  $ip=if($band.Count){ $w.Prompt($c.s,$true,$false) }else{ [int[]]@(1) }; [int[]]$hh=[int[]]::new(0); if($h.Count -gt $from){ $hh=$h[$from..($h.Count-1)] }
  $as=if($bo){ $c.s.BandAvoidPush }else{ $c.s.AvoidPush }; [int[]]$aw=if($as -gt 0){ $w.Away($c.s,$bo) }else{ [int[]]::new(0) }; if($null -eq $aw){ $aw=[int[]]::new(0) }
  $h+=$net.SingP($w.Prompt($c.s,$bo,$false),$w.Prompt($c.s,$bo,$true),$hh,$tot-$h.Count,[float]$c.s.Push,[int]$seed+$h.Count,$ip,[int[]]$band2,$feed,$bl,$stop,$bl,$aw,[float]$as)
  $h -join ' '|Set-Content "/home/user/w/songs-$out.txt" }
$p.Prompt($p.Sections[0],$bo,$false) -join ' '|Set-Content "/home/user/w/prompt-$out.txt"
if($band.Count){ $e=0; for($i=0;$i -lt $h.Count;$i++){ if($h[$i] -eq $band[$i]){ $e++ } }; "$e of $($h.Count) codes the same as the band's" }; "$out done, $($h.Count) codes, $(@($h|Sort-Object -Unique).Count) different; $(Get-Date -f HH:mm:ss)"
