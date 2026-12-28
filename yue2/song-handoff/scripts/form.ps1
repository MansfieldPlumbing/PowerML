# Scott's form: intro, verse 1, interlude, verse 2, chorus, verse 3, harder chorus, bridge, music drops out under a soaring chorus, band back in as hard, one last line and a clean stop
. /home/user/w/s/SongForm.ps1
function New-Form{
  $p=[SongPlan]@{ Tempo=150; Key='Fm'; Style='dubstep'; Voice=$env:VOICE ? $env:VOICE : 'confident young female pop star, rapping and singing, sassy, breathy and close, tight on the beat, short clipped syllables, simple catchy hook'; Chords='Fm','Fm','Db','C' }
  $hook="f4a4c'4a4f4c4z8","f4a4c'4e'4c'8z8","d4f4a4f4d'8c'8","c4=e4g4=e4c16"
  $gap="F,4z12F,4z12","z24F,4F,4","D,4z12D,4z12","z24C,4C,4"; $gap=$gap+$gap  # verse bass: short notes under her, answers after her lines; held sub waits for the chorus
  $h="Hold your breath","Let it drop","Floor is gone","I don't stop"
  $p.Sections=@(
   [Section]@{ Name='Intro'; Bars=4; Lead='Band'; Players='Synth','Bells'; Energy='Low'; Part=$hook }
   [Section]@{ Name='Verse1'; Bars=8; Lead='Rapper'; Players='Beat','Bells'; Energy='Build'; Lines="Battery is boiling and I'm buzzin' in the basement","Pressure in the pavement, put a crack in the foundation","Flicker in the wire and I'm quicker than the current","Speaker gettin' weaker when I'm speakin' like a turbine" }
   [Section]@{ Name='Interlude'; Bars=4; Lead='Band'; Players='Beat','Sub808','Synth'; Energy='Build'; Part=$hook }
   [Section]@{ Name='Verse2'; Bars=8; Lead='Rapper'; Players='Beat','Pluck','Bells'; Energy='Build'; Part=$gap; Sing='clear voice on top of the beat'; Remember='Verse1'; Lines="Copper in the rafters and it's rattlin' the ceiling","Static on the asphalt, I can feel it in my breathin'","Double on the double and I'm trouble on the level","Rattle like a kettle when I settle with the devil" }
   [Section]@{ Name='Chorus1'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble','Synth'; Energy='Full'; BarsPerLine=1; Lines=$h+$h; Sing='big catchy sung hook' }
   [Section]@{ Name='Verse3'; Bars=8; Lead='Rapper'; Players='Beat','Pluck','Synth'; Energy='Build'; Part=$gap; Sing='clear voice on top of the beat'; Remember='Verse2'; Lines="Thunder in the cables and I'm shakin' every neighbor","Sugar in the static, got a flavor like a laser","Meter in the red and I'm ahead of the explosion","Pressure like the ocean when I'm settin' it in motion" }
   [Section]@{ Name='Chorus2'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble','Synth','Brass'; Energy='Biggest'; Remember='Chorus1'; BarsPerLine=1; Lines=$h+$h; Sing='big catchy sung hook' }
   [Section]@{ Name='Bridge'; Bars=8; Lead='Rapper'; Players='Bells'; Energy='Low'; Remember='Verse3'; BandRemember='Intro'; Lines="Kill the lights","Hear the hum","One more breath","Here it comes"; AvoidLines=$h; AvoidPush=1; Notes='F','A'; Sing='low, almost whispered' }
   [Section]@{ Name='Soar'; Bars=4; Lead='Rapper'; Players='Bells'; Energy='Drop'; Remember='Chorus1'; BandRemember='Intro'; BarsPerLine=1; Lines=$h; Notes='f',"c'"; Sing='soaring high belted chorus, nearly a cappella'; Part="f4z28","f4z28","d4z28","c4z28" }
   [Section]@{ Name='Chorus3'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble','Synth','Brass'; Energy='Biggest'; Remember='Chorus2'; BarsPerLine=1; Lines=$h+$h; Sing='big catchy sung hook' }
   [Section]@{ Name='Outro'; Bars=4; Lead='Rapper'; Players='Bells'; Energy='End'; Remember='Verse3'; BandRemember='Intro'; Lines="Now the battery's dead, goodnight"; Part="f4z28","z32","F,8z24","z32"; Sing='one calm last line, spoken close' }
  )
  foreach($s in $p.Sections){ $s.BandAvoid='female vocals, singing, rapping, humming'; $s.BandAvoidPush=1.5; if($env:AVOID -and !$s.AvoidLines){ $s.Avoid=$env:AVOID; $s.AvoidPush=[double]$env:AVOIDPUSH } }
  foreach($s in $p.Sections|? Name -in 'Verse2','Verse3'){ $s.BandAvoid+=', sustained sub bass, long bass notes' };  foreach($s in $p.Sections|? BandRemember){ $s.BandAvoid+=', beat, drop, 808, sub bass, wobble bass, heavy bass, loud'; $s.BandAvoidPush=2 }
 $p.Sections[-1].BandAvoid+=', fade out'; $p.Check(); $p }
