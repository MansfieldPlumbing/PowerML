. /home/user/w/s/SongPlan.ps1
function New-Dub([switch]$Full){
  $p=[SongPlan]@{ Tempo=150; Key='Fm'; Style='dubstep'; Voice='confident female rapper, low smooth voice, rapid double-time flow, crisp consonants, dry close vocal'; Chords='Fm','Fm','Db','C' }
  $v1=[Section]@{ Name='Verse1'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble'; Energy='Build'; Lines="Battery is boiling and I'm buzzin' in the basement","Pressure in the pavement, put a crack in the foundation","Flicker in the wire and I'm quicker than the current","Speaker gettin' weaker when I'm speakin' like a turbine" }
  $v2=[Section]@{ Name='Verse2'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble'; Energy='Build'; Lines="Copper in the rafters and it's rattlin' the ceiling","Static on the asphalt, I can feel it in my breathin'","Double on the double and I'm trouble on the level","Rattle like a kettle when I settle with the devil" }
  $h="Hold your breath","Let it drop","Floor is gone","I don't stop"
  $ch=[Section]@{ Name='Chorus'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble','Synth'; Energy='Full'; Lines=$h }
  $br=[Section]@{ Name='Bridge'; Bars=8; Lead='Rapper'; Players='Bells','Synth'; Energy='Low'; Lines="Kill the lights","Hear the hum","One more breath","Here it comes" }
  $ou=[Section]@{ Name='Outro'; Bars=8; Lead='Rapper'; Players='Beat','Sub808','Wobble','Synth'; Energy='Full'; Lines=$h }
  if($Full){ $v1.Players='Beat','Bells'; $v1.Energy='Low'; $v2.Players='Beat','Sub808','Synth'; $ou.Players='Beat','Sub808','Wobble','Synth','Choir'; $ou.Energy='Biggest'; $br.Players='Bells'; $p.Sections=$v1,$v2,$ch,$br,$ou; $p.BridgeAt=0.6 } else { $p.Sections=$v1,$ch }; $p.Check(); $p }
