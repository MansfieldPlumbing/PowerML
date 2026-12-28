# How passage-clues.txt was made. tune tries settings on four folds of the labelled sentences; final FILE opens the sealed ones and writes the clues.
# Input: the Wikipedia homograph sentences and the WordNet definition terms already used by the pronunciation candidate.
$ErrorActionPreference='Stop'; [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); $A='C:/Dev/Kokoroku-Heart-release-assets'; . C:/Dev/Kokoroku-heart-production/PowerML.ps1
$base="$env:LOCALAPPDATA/Build/PSPerception/inputs/WikipediaHomographData/data"
$want=@{bass=@{bass=0;bass_corp=1}; bow=@{'bow_nou-ship'=0;'bow_nou-knot'=1}; lead=@{lead_nou=0;'lead_nou-vrb'=1}}
$phone=@{bass=@{'bAs'=0;'bæs'=1};bow=@{'bW'=0;'bO'=1};lead=@{'lɛd'=0;'lid'=1}}
function Get-Terms([string]$t,[string]$not){ $s=[Collections.Generic.HashSet[string]]::new(); $all=Split-StudentWords $t; foreach($w in $all){ if(!$w.Mark -and $w.Lower.Length -gt 2 -and $w.Lower -cmatch '^[a-z]+$'){ $q=Get-StudentStem $w.Lower; if($q -cne $not){ $null=$s.Add($q) } } }; ,[string[]]@($s) }
$rows=@{train=[Collections.Generic.List[object]]::new();eval=[Collections.Generic.List[object]]::new()}; $bg=[Collections.Generic.Dictionary[string,double]]::new(); $bgN=0; $fill=[Collections.Generic.List[object]]::new()
foreach($set in 'train','eval'){ foreach($f in Get-ChildItem "$base/$set/*.tsv"){ foreach($x in Import-Csv $f -Delimiter "`t"){ $h=$x.homograph.ToLowerInvariant()
  if($want.ContainsKey($h)){ if($want[$h].ContainsKey($x.wordid)){ $rows[$set].Add([pscustomobject]@{W=$h;K=$want[$h][$x.wordid];T=(Get-Terms $x.sentence $h);S=$x.sentence}) } }
  elseif($set -ceq 'train'){ $got=Get-Terms $x.sentence $h; foreach($q in $got){ $bg[$q]=1+$(if($bg.ContainsKey($q)){$bg[$q]}else{0}) }; $bgN++ }
  else { $fill.Add([pscustomobject]@{T=(Get-Terms $x.sentence $h);N=$x.sentence.Split(' ').Count;S=$x.sentence}) } } } }
"$bgN ordinary sentences, $($fill.Count) filler, labelled $($rows.train.Count) + $($rows.eval.Count)"
$gl=@{}; foreach($l in [IO.File]::ReadLines("$A/pronunciation-qualification/work/senses.tsv")){ $c=$l.Split("`t"); if($c[0] -ceq 'S' -and $phone.ContainsKey($c[1])){ $k=$phone[$c[1]][$c[2]]; if($null -ne $k){ $gl["$($c[1]) $k $($c[3])"]=[double]$c[4] } } }
# Share of sentences holding a term with one meaning, shrunk to its share of ordinary sentences; the weight is the log of how much more.
function Build($set,[double]$Mu,[double]$G){ $c=@{}; $n=@{}; foreach($r in $set){ $n["$($r.W) $($r.K)"]++; foreach($t in $r.T){ $c["$($r.W) $($r.K) $t"]+=1.0 } }; foreach($e in $gl.Keys){ $c[$e]+=$G*$gl[$e] }
  $m=@{}; foreach($key in @($c.Keys)){ $f=$key.Split(' '); $o="$($f[0]) $(1-[int]$f[1]) $($f[2])"; $b=0.0; $null=$bg.TryGetValue($f[2],[ref]$b); $b=($b+0.3)/($bgN+1); $p=($c[$key]+$Mu*$b)/($n["$($f[0]) $($f[1])"]+$Mu); $q=([double]$c[$o]+$Mu*$b)/($n["$($f[0]) $(1-[int]$f[1])"]+$Mu)
   $d=[Math]::Min([Math]::Log($p/$b),[Math]::Log($p/$q)); if($d -gt 0){ if(!$m[$f[2]]){$m[$f[2]]=@()}; $m[$f[2]]+=,@($f[0],[int]$f[1],$d) } }; $m }
function Hear($m,$list,[double]$Tau){ $s=@{bass=[double[]](0,0);bow=[double[]](0,0);lead=[double[]](0,0)}; $done=@{}; foreach($terms in $list){ foreach($t in $terms){ $e=$m[$t]; if($e -and !$done[$t]){ $done[$t]=1; foreach($x in $e){ if($x[2] -ge $Tau){ $s[$x[0]][$x[1]]+=$x[2] } } } } }; $s }
$rng=[Random]::new(7); $mids=foreach($i in 1..60){ $n=0; $p=[Collections.Generic.List[object]]::new(); while($n -lt 500){ $z=$fill[$rng.Next($fill.Count)]; $p.Add($z.T); $n+=$z.N }; ,$p }
function Score($name,$m,$test,$Tau){ 
  $noise=foreach($p in $mids){ ,(Hear $m $p $Tau) }; $out=[Collections.Generic.List[object]]::new(); $i=0
  foreach($r in $test){ $s=(Hear $m @(,$r.T) $Tau)[$r.W]; $z=$noise[$i++%$noise.Count][$r.W]; $a=$s[0]+$z[0]; $b=$s[1]+$z[1]; $out.Add([pscustomobject]@{W=$r.W;K=$r.K;D=($r.K ? $b-$a : $a-$b);C=($r.K ? $s[1]-$s[0] : $s[0]-$s[1]);S=$r.S}) }
  [pscustomobject]@{Out=$out;Noise=@(foreach($z in $noise){ foreach($w in 'bass','bow','lead'){ [Math]::Abs($z[$w][0]-$z[$w][1]) } })} }
# One sentence at a time; the strongest sentence for each word is what is remembered.
function Remember($m,$list){ $best=@{}; $n=0; foreach($terms in $list){ $s=Hear $m @(,$terms) 1.5; foreach($w in 'bass','bow','lead'){ $d=$s[$w][1]-$s[$w][0]; if(!$best[$w] -or [Math]::Abs($d) -gt [Math]::Abs($best[$w][0])){ $best[$w]=@($d,$n) } }; $n++ }; $best }
function Keep($m,$set,$least){ $c=@{}; foreach($r in $set){ foreach($t in $r.T){ $c["$($r.W) $($r.K) $t"]++ } }; $o=@{}; foreach($t in $m.Keys){ $l=@(foreach($x in $m[$t]){ $g=$gl["$($x[0]) $($x[1]) $t"]; if([int]$c["$($x[0]) $($x[1]) $t"] + $(if($g){1}else{0}) -ge $least){ ,$x } }); if($l.Count){ $o[$t]=$l } }; $o }
function Trial($tr,$te,$Mu,$G,$least){ $m=Keep (Build $tr $Mu $G) $tr $least; $noise=foreach($p in $mids){ ,(Remember $m $p) }; $i=0
  foreach($r in $te){ $s=(Remember $m @(,$r.T))[$r.W][0]; $z=$noise[$i++%$noise.Count][$r.W][0]; $d=[Math]::Abs($s) -ge [Math]::Abs($z) ? $s : $z; [pscustomobject]@{Kind='clue';W=$r.W;D=($r.K ? $d : -$d);S=$r.S} }
  foreach($z in $noise){ foreach($w in 'bass','bow','lead'){ [pscustomobject]@{Kind='none';W=$w;D=[Math]::Abs($z[$w][0]);S=''} } } }
if($args[0] -ceq 'tune'){
 foreach($Mu in 5,20){ foreach($G in 0.5,2){ foreach($least in 1,2,3){ $all=@(foreach($q in 0..3){ $tr=@(for($i=0;$i -lt $rows.train.Count;$i++){ if($i%4 -ne $q){$rows.train[$i]} }); $te=@(for($i=0;$i -lt $rows.train.Count;$i++){ if($i%4 -eq $q){$rows.train[$i]} }); Trial $tr $te $Mu $G $least }); $c=@($all|? Kind -ceq clue); $n=@($all|? Kind -ceq none)
  "mu $Mu gloss $G seen $least | "+((3,4,5,6,8|%{ $h=$_; "at $h`: $(@($c|? D -ge $h).Count) right $(@($c|? D -le (-$h)).Count) wrong, filler $([Math]::Round(100*@($n|? D -ge $h).Count/$n.Count))%" }) -join ' | ') } } } }
if($args[0] -ceq 'final'){ $m=Keep (Build $rows.train 20 0.5) $rows.train 3
 $all=@(foreach($turn in 0..4){ $z=[Math]::DivRem($turn*13,60)[1]; $mids=@($mids[$z..59])+@(if($z){$mids[0..($z-1)]}); $m2=$m; $noise=foreach($p in $mids){ ,(Remember $m2 $p) }; $i=0; foreach($r in $rows.eval){ $s=(Remember $m2 @(,$r.T))[$r.W][0]; $q=$noise[$i++%$noise.Count][$r.W][0]; $d=[Math]::Abs($s) -ge [Math]::Abs($q) ? $s : $q; [pscustomobject]@{W=$r.W;Own=($r.K ? $s : -$s);D=($r.K ? $d : -$d)} } })
 foreach($w in 'bass','bow','lead'){ $x=@($all|? W -ceq $w); "sealed $w, each sentence with 5 different fillers: right $(@($x|? D -ge 5).Count) wrong $(@($x|? D -le -5).Count) silent $(@($x|? {[Math]::Abs($_.D) -lt 5}).Count)" }
 $out=foreach($t in $m.Keys){ foreach($x in $m[$t]){ if($x[2] -ge 1.5){ $sound=@($phone[$x[0]].Keys|? {$phone[$x[0]][$_] -eq $x[1]})[0]; "$($x[0])`t$sound`t$t`t$($x[2].ToString('0.0',[cultureinfo]::InvariantCulture))" } } }
 $out=[string[]]@($out); [Array]::Sort($out,[StringComparer]::Ordinal); [IO.File]::WriteAllText("$args".Split(' ')[1],(($out -join "`n")+"`n"),[Text.UTF8Encoding]::new($false)); "$($out.Count) clues written" }
