. /home/user/w/s/bpe.ps1
$t='English, dubstep, 140 BPM, half-time drums, heavy wobble bass, dark synths, tense build and a big drop, confident female rapper, rapid double-time flow, crisp consonants, dry close vocal, no guitar'
$l="[Verse]`nBattery is boiling and I'm buzzin' in the basement`nPressure in the pavement, put a crack in the foundation`nFlicker in the wire and I'm quicker than the current`nSpeaker gettin' weaker when I'm speakin' like a turbine`n[Chorus]`nHold your breath`nLet it drop`nFloor is gone`nI don't stop"
song 'dub' $t $l
# 140 BPM, half-time: a line is two bars of eighths, then four bars of hook, then eight of drop
$h="X:1`nT:`nM:4/4`nL:1/32`nQ:1/4=140`nV: Vocal clef=treble name=`"Vocal Melody`" snm=`"Vocal`"`nV: Ins clef=treble name=`"Ins Melody`" snm=`"Inst.`"`nK:Fm`n"
$v1='"Fm"F4F4F4A4F4F4F4A4|F4F4F4A4F4F4z8|'; $v2='"Fm"F4F4F4A4F4F4F4A4|F4F4A4F4c4F4z8|'; $v3='"Db"F4F4F4A4F4F4F4A4|F4F4F4A4F4F4z8|'; $v4='"C"G4G4G4B4G4G4G4B4|G4G4G4B4c4G4z8|'
$w='F,8z4F,4A,4F,4C8|F,4F,4z4F,4_E4C4A,4F,4|'; $w2='D,8z4D,4F,4D,4A,8|C,4C,4z4C,4=E,4G,4C8|'
$s=$h+"% intro`nV: Vocal`n`"Fm`"z32|`"Fm`"z32|`nV: Ins`nF,16z16|F,16A,16|`n% verse`nV: Vocal`n$v1$v2`nV: Ins`nZ4|`nV: Vocal`n$v3$v4`nV: Ins`nZ4|`n% chorus`nV: Vocal`n`"Fm`"c8c8f16|`"Fm`"c8c8f16|`"Db`"f8f8_a16|`"C`"g8g8c'16|`nV: Ins`nZ4|`nV: Vocal`n`"Fm`"z32|`"Fm`"z32|`"Db`"z32|`"C`"z32|`nV: Ins`n$w$w2`nV: Vocal`n`"Fm`"z32|`"Fm`"z32|`"Db`"z32|`"C`"z32|`nV: Ins`n$w$w2`n"
[IO.File]::WriteAllText('/home/user/w/score-dub.abc',$s); song 'dubabc' $t $l $s
