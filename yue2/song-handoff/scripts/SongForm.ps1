# A song as one typed plan. The plan writes every section's description and the shared score; a bad plan fails before anything is sung.
. $PSScriptRoot/Tokenizer.ps1
enum Player { Beat; Sub808; Wobble; Synth; Bells; Brass; Pluck }
enum Lead { Rapper; Band }
enum Energy { Low; Build; Full; Biggest; Drop; End }
class Section {
  [ValidateNotNullOrEmpty()][string]$Name; [ValidateRange(1,64)][int]$Bars; [Lead]$Lead; [Player[]]$Players; [Energy]$Energy; [ValidateRange(0.0,4.0)][double]$Push=1; [string]$Avoid=''; [ValidateRange(0.0,4.0)][double]$AvoidPush=0; [string]$BandAvoid=''; [ValidateRange(0.0,4.0)][double]$BandAvoidPush=0; [string[]]$Lines=@(); [int]$BarsPerLine=2; [string]$Sing=''; [string]$Remember=''; [string]$BandRemember=''; [string[]]$AvoidLines=@(); [string[]]$Notes=@('c','f'); [string[]]$Part=@(); [int]$Start
}
class SongPlan {
  [ValidateRange(60,200)][int]$Tempo; [string]$Key; [string]$Style; [string]$Voice; [string[]]$Chords; [Section[]]$Sections; [double]$BridgeAt=0; [bool]$WriteBells=$true
  static [hashtable]$Say=@{ Beat='half-time beat, big clap, tight hats'; Sub808='808, sub'; Wobble='heavy wobble bass'; Synth='dark synths'; Bells='sparse bells'; Brass='huge brass stabs'; Pluck='short tight 808 hits with gaps' }
  static [hashtable]$Mood=@{ Low='quiet, bare, tense'; Build='rising tension'; Full='huge drop, full energy'; Biggest='final drop, biggest and loudest moment of the song'; Drop='bare, instruments almost silent, one soft bell'; End='sudden clean ending' }
  [int] CodeAt([int]$bar){ return [int][Math]::Round($bar*4*60*25/$this.Tempo) }
  [int] Bars(){ return ($this.Sections|Measure-Object Bars -Sum).Sum }
  [void] Check(){
    if(!$this.Sections){ throw 'The plan has no sections' }; if(!$this.Chords){ throw 'The plan has no chords' }; $b=0
    foreach($s in $this.Sections){
      if(!$s.Name -or $s.Bars -lt 1){ throw "Section '$($s.Name)' has no name or no bars" }; if(!$s.Players){ throw "Section '$($s.Name)' has nobody playing" }
      if($s.Lead -eq 'Rapper' -and !$s.Lines){ throw "Section '$($s.Name)' is led by the rapper but has no lyrics" }; if($s.Lines.Count*$s.BarsPerLine -gt $s.Bars){ throw "Section '$($s.Name)' has more lyrics than bars" }
      if($s.Lead -eq 'Band' -and $s.Lines){ throw "Section '$($s.Name)' is band only but has lyrics" }; if($s.Part -and $s.Part.Count -ne $s.Bars){ throw "Section '$($s.Name)' has a written part of the wrong length" }; if($s.Remember -and $this.Sections.Name -notcontains $s.Remember){ throw "Section '$($s.Name)' remembers a section that isn't there" }
      $s.Start=$b; $b+=$s.Bars }
    if($this.BridgeAt){ $br=$this.Sections|Where-Object Name -eq 'Bridge'; if(!$br -or [Math]::Abs($br.Start/$b-$this.BridgeAt) -gt 0.02){ throw "The bridge does not start at $($this.BridgeAt) of the song" } } }
  [string] Tags([Section]$s,[bool]$bandOnly){ $w=@($s.Players|ForEach-Object{ [SongPlan]::Say["$_"] })+[SongPlan]::Mood["$($s.Energy)"]; if($bandOnly){ return "Instrumental, $($this.Style), $($this.Tempo) BPM, $($w -join ', ')" }; return "English, $($this.Style), $($this.Tempo) BPM, $($this.Voice)$(if($s.Sing){ ", $($s.Sing)" }), $($w -join ', ')" }
  [string] Lyrics(){ return (($this.Sections|ForEach-Object{ "[$($_.Name -replace '\d','' -replace 'Soar','Chorus')]`n"+($_.Lines -join "`n") }) -join "`n") }
  static [int] Syllables([string]$t){ $n=0; foreach($w in ($t.ToLower() -split "[^a-z']+")){ if(!$w){ continue }; $n+=[Math]::Max(1,[regex]::Matches(($w -replace "e$",''),'[aeiouy]+').Count) }; return $n }
  [string] Score([bool]$bandOnly){
    $root=@{ Fm='F';Db='D';C='C';Bbm='B';Ab='A';Eb='E' }; $o=[Text.StringBuilder]::new(); $null=$o.Append("X:1`nT:`nM:4/4`nL:1/32`nQ:1/4=$($this.Tempo)`nV: Vocal clef=treble name=`"Vocal Melody`" snm=`"Vocal`"`nV: Ins clef=treble name=`"Ins Melody`" snm=`"Inst.`"`nK:$($this.Key)`n")
    foreach($s in $this.Sections){ $null=$o.Append("% $(($s.Name -replace '\d','' -replace 'Soar',($bandOnly ? 'Break' : 'Chorus')).ToLower())`n"); $vo=@(); $in=@(); $rest=0
      for($b=0;$b -lt $s.Bars;$b++){ $c=$this.Chords[($s.Start+$b)%$this.Chords.Count]; $n=$root[$c]; $li=[Math]::Floor($b/$s.BarsPerLine); $sing=!$bandOnly -and $b%$s.BarsPerLine -eq 0 -and $li -lt $s.Lines.Count; $m='z32'
        if($rest){ $m=''; for($q=0;$q -lt $rest;$q++){ $m+=($q%4 -eq 2 ? 'A4':'F4') }; if($rest -lt 8){ $m+="z$(32-4*$rest)" }; $rest=0 }
        if($sing){ $k=[SongPlan]::Syllables($s.Lines[$li]); if($s.BarsPerLine -eq 2 -and $k -gt 8){ $m='' ; for($q=0;$q -lt 8;$q++){ $m+=($q%4 -eq 2 ? 'A4':'F4') }; $rest=[Math]::Min($k,16)-8 } else { $u=[Math]::Floor(32/($k+1)/2)*2; $m=''; for($q=0;$q -lt $k-1;$q++){ $m+="$($s.Notes[0])$u" }; $m+="$($s.Notes[1])$(32-$u*($k-1))" } }
        $vo+="`"$c`"$m|"; $wob=$s.Players -contains 'Wobble'; $in+=$(if($s.Part){ "$($s.Part[$b])|" }elseif(!$wob){ $s.Players -contains 'Sub808' ? "$n,32|" : ($this.WriteBells -and $s.Players -contains 'Bells' ? "$($n.ToLower())4z4$($n.ToLower())'4z4$($n.ToLower())4z12|" : 'z32|') }elseif($b%2){ "$n,4$n,4z4$n,4${n}4$n,4$n,8|" }else{ "$n,8z4$n,4${n}4$n,4$n,8|" }) }
      for($b=0;$b -lt $s.Bars;$b+=4){ $e=[Math]::Min($s.Bars,$b+4)-1; $null=$o.Append("V: Vocal`n$(-join $vo[$b..$e])`nV: Ins`n$(-join $in[$b..$e])`n") } }
    return $o.ToString() }
  # prompt for one section: its description, the whole song's lyrics and score. kind: main, or 'bare' (same without lyrics)
  # what to steer away from: the same section and score with the unwanted things named. For the band that is a singer with no words given
  [int[]] Away([Section]$s,[bool]$bandOnly){ $av=if($bandOnly){ $s.BandAvoid }else{ $s.Avoid }; if(!$av -and !($s.AvoidLines -and !$bandOnly)){ return [int[]]::new(0) }; $tg=($this.Tags($s,$bandOnly) -replace '^Instrumental','English')+($av ? ", $av" : ''); $keep=$s.Lines; if($s.AvoidLines -and !$bandOnly){ $s.Lines=$s.AvoidLines }; $ly=if($bandOnly){ '' }else{ $this.Lyrics()+"`n" }; $s.Lines=$keep
    return [int[]](@(151643)+(toks "Generate a chord-annotated ABC transcription, then generate music with codec tokens from the given conditions.`n[Tags]`n$tg`n[Lyrics]`n$ly`n")+151847+(toks $this.Score($false))+151848,151851) }
  [int[]] Prompt([Section]$s,[bool]$bandOnly,[bool]$bare){ $f="Generate a chord-annotated ABC transcription, then generate music with codec tokens from the given conditions."; $ly=if($bandOnly){ "[Instrumental]`n" }else{ $this.Lyrics()+"`n" }; $tg=$this.Tags($s,$bandOnly); if($bare){ $ly=''; if($bandOnly){ $tg='' } }
    return [int[]](@(151643)+(toks "$f`n[Tags]`n$tg`n[Lyrics]`n$ly`n")+151847+(toks $this.Score($bandOnly))+151848,151851) }
}
