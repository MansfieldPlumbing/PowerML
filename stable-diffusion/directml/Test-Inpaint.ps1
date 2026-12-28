# Runs Generate from the patched script with stand-ins for the four networks: no graphics card, no weights.
param([string]$Script,[switch]$Old)
$ErrorActionPreference='Stop'; $src=[IO.File]::ReadAllText($Script)
$src=$src -replace '\[CompiledDmlGraph\] (\$(Clip|Unet|VaeDec|VaeEnc)Graph)','[object] $1' -replace '    DiffusionPipeline\(\[string\] \$ckptPath',"    DiffusionPipeline() { `$this.Scheduler=[LcmScheduler]::new(); `$this.Tokenizer=`$null }`n    DiffusionPipeline([string] `$ckptPath"
$src=$src -replace '(?s)    \[byte\[\]\] EncodePrompt\(\[string\] \$prompt\) \{','    [byte[]] EncodePrompt([string] $prompt) { return [byte[]]::new(2) }
    [byte[]] EncodePromptReal([string] $prompt) {'
$src=$src.Substring(0,$src.IndexOf('if ($SelfTest) {')); $f=Join-Path ([IO.Path]::GetTempPath()) "sd-inpaint-$PID.ps1"; [IO.File]::WriteAllText($f,$src); try{ . $f }finally{ Remove-Item $f }
class Fake {
    [scriptblock]$Do; [byte[]]$Answer; [Collections.Generic.List[float[]]]$Seen=[Collections.Generic.List[float[]]]::new()
    [void] Run($m){ $this.Answer=& $this.Do $this $m }
    [byte[]] ReadOutput([int]$i){ return $this.Answer }
    [void] Dispose(){}
}
$p=[DiffusionPipeline]::new(); $p.LatentW=16; $p.LatentH=16; $N=256
$half={ param([float[]]$v) ,[SafeTensorFile]::FloatsToHalfBytes($v) }
$p.VaeEncGraph=[Fake]@{Do={ param($s,$m) $x=[SafeTensorFile]::HalfBytesToFloats($m['sample'],3*128*128); $s.Seen.Add($x); $o=[float[]]::new(4*256); foreach($c in 0..2){ foreach($i in 0..255){ $o[$c*256+$i]=$x[$c*16384+([Math]::Floor($i/16)*8+4)*128+($i%16)*8+4]/0.18215 } }; ,[SafeTensorFile]::FloatsToHalfBytes($o) }}
$p.VaeDecGraph=[Fake]@{Do={ param($s,$m) $o=[float[]]::new(3*128*128); foreach($i in 0..16383){ $o[$i]=-1; $o[16384+$i]=1; $o[32768+$i]=-1 }; ,[SafeTensorFile]::FloatsToHalfBytes($o) }}
$p.UnetGraph=[Fake]@{Do={ param($s,$m) $x=[SafeTensorFile]::HalfBytesToFloats($m['sample'],[int]($m['sample'].Length/2)); $s.Seen.Add($x); ,[SafeTensorFile]::FloatsToHalfBytes([float[]]::new(1024)) }}
$img=[ImageBuffer]::new(200,120); foreach($y in 0..119){ foreach($x in 0..199){ $o=($y*200+$x)*3; $img.Rgb[$o]=[byte]220; $img.Rgb[$o+1]=[byte]30; $img.Rgb[$o+2]=[byte](40+$x) } }
$mask=[float[]]::new(200*120); foreach($y in 40..69){ foreach($x in 60..99){ $mask[$y*200+$x]=1 } }
$say={ param($t,$ok) "{0} {1}" -f $(if($ok){'pass'}else{'FAIL'}),$t }
function Go($ch,$full,$right){ $p.UnetInChannels=$ch; $p.UnetGraph.Seen.Clear(); $p.VaeEncGraph.Seen.Clear(); $m0=if($right){$null}else{$mask}; if($Old){ $p.Generate('x',$img,$m0,4,7,1.0,8,32,$full,0,0,$right,0) }else{ $p.Generate('x',$img,$m0,4,7,1.0,8,32,$full,0,0,$right,0,32) } }
foreach($ch in 4,9){ foreach($full in $false,$true){
    $r=Go $ch $full 0; $left=0; $moved=0; foreach($y in 0..119){ foreach($x in 0..199){ $o=($y*200+$x)*3; if($mask[$y*200+$x]){ if($r.Rgb[$o] -gt 2){ $left++ } } elseif([Math]::Max([Math]::Max(60-$x,$x-99),[Math]::Max(40-$y,$y-69)) -gt 9){ foreach($c in 0..2){ if($r.Rgb[$o+$c] -ne $img.Rgb[$o+$c]){ $moved++ } } } } }
    & $say "$ch channels, crop ${full}: nothing old left under the mask ($left pixels), nothing changed far from it ($moved bytes)" ($left -eq 0 -and $moved -eq 0)
    $first=$p.UnetGraph.Seen[0]; if($ch -eq 4){ $k=@(0..15|%{ $first[$_] })+@(240..255|%{ $first[$_] }); $rms=[Math]::Sqrt(($k|%{ $_*$_ }|Measure-Object -Average).Average); & $say ("4 channels: kept cells go in noisy (their size {0:n2}, clean would be {1:n2})" -f $rms,(220/127.5-1)) ([Math]::Abs($rms-1) -lt .2) }
    else{ $see=$p.VaeEncGraph.Seen[1]; $bad=0; foreach($i in 0..16383){ $l=[Math]::Floor($i/128/8)*16+[Math]::Floor(($i%128)/8); if($first[1024+$l] -gt .5 -and [Math]::Abs($see[$i]) -gt .02){ $bad++ } }; & $say "9 channels: the picture shown to the model is blank in every painted cell ($bad pixels not)" ($bad -eq 0) }
} }
$r=Go 9 $true 64; $lost=0; foreach($y in 0..119){ foreach($x in 0..155){ foreach($c in 0..2){ if($r.Rgb[($y*264+$x)*3+$c] -ne $img.Rgb[($y*200+$x)*3+$c]){ $lost++ } } } }; & $say "new side of 64: $($r.Width) by $($r.Height), old picture untouched up to the overlap ($lost bytes changed)" ($r.Width -eq 264 -and $lost -eq 0)
