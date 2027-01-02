<#
.SYNOPSIS
Read the bass and the drums of a song from its separated stems. The bass becomes the ABC score that YuE2 reads, the drums a
16-step grid. Then play the score back and grade it against the real sound.
.DESCRIPTION
Plain arithmetic, no model. Give it 16-bit WAV files:

    ./Read-Stem.ps1 -Bass bass.wav -Other other.wav -Drums drums.wav -Abc bass.abc -Beat drums.txt
    ./Read-Stem.ps1 -Bass bass.wav -Other other.wav -Drums drums.wav -Song song.wav -Clip clip.wav -ClipStart 48 -ClipSeconds 27
    ./Read-Stem.ps1 -Bass bass.wav -Other other.wav -Drums drums.wav -Abc riff.abc -FirstBar 37 -Bars 16 -Lift 36
    ./Read-Stem.ps1 -Restyle riff.abc -As Bossa -Abc bossa.abc
    ./Read-Stem.ps1 -Restyle riff.abc -As Bossa -Abc croon.abc -Croon -Pace 126
    ./Read-Stem.ps1 -Take take.wav -Against bossa.abc
    ./Read-Stem.ps1 -Practice 16

1. Tempo and beat: loudness jumps in the drums, and the tempo whose clicks line up with them best.
2. Drums: a kick knocks near 200 Hz and booms below it, a snare still rattles above 2 kHz after 50 ms, a hat sizzles above 7 kHz.
   Each sixteenth gets a yes or a no for each of the three.
3. Pitch: slide a copy of the sound along itself until the two line up. How far it slid is one cycle.
4. A note is held until the pitch really moves, the sound stops or it is struck again. Starts and ends snap to sixteenths.
5. The grader does not reuse those pitches. It asks the sound about each written note: is it there (within half a semitone),
   in the right octave, on time and the right length? Sound that no note covers counts as a missed note.
6. Notes that fail are nudged (pitch, octave, start, length, split, removed) and a change stays only if the grade rises.
   Bars that come back in the song vote on a doubtful bar, and the key breaks ties between two notes that both pass.
   Then it grades scores that are wrong on purpose, which must fail.

A separator smears a bass into the "other" stem: often its low end stays in one and its overtones go to the other. With -Other the
pitch is read and graded from the two together, while the bass stem says where the bass plays. Both grades are printed.

-Lift writes the notes higher. YuE2's own scores put a melody there, around the B above middle C, and never go as low as a bass.
Three octaves up, -Lift 36, puts a bass in their usual range.
-Clip plays a stretch of the untouched song (-Song), then the score alone with plain bass and drum sounds. No stem is heard. Putting
the score in place of one stem sounds bad: the real part's overtones are still in the other stems, and their damage is laid bare.
-FirstBar and -Bars write only those bars to -Abc.
-Restyle writes the tune again in another style. Bossa puts its notes on the five hits of the bossa clave, gives the chords their sevenths,
lets passing notes in and turns a repeated last note into the chord's seventh or ninth.
With -Croon the tune is a four-bar intro, then a singer gets a melody of their own over the chords, eight syllables and then six in every
four bars, and the tune answers at the end of each. -Pace sets another tempo.
-Take asks whether a recording plays a score, in any octave. It needs no separated stems: at each note it asks whether the written
name is the strongest of the twelve. "Fight Back" against its own score gets 90%, and 1 to 3% when the score is moved off by a semitone or more.
-Practice makes that many drum patterns with known answers, reads them and counts what it got right.

PSC compiles every class here as it stands. In PowerShell 7.7, with PSC beside this checkout:

    $file = [Management.Automation.Language.Parser]::ParseFile("$PWD/yue2/song/Read-Stem.ps1", [ref] $null, [ref] $null)
    $text = $file.FindAll({ $args[0] -is [Management.Automation.Language.TypeDefinitionAst] }, $false).Extent.Text -join "`n"
    & ../PSC/PSC.ps1 -SourceAst ([scriptblock]::Create($text).Ast) -ClassName StemReader -DeclarationsOnly -Deterministic -OutputPath "$PWD/build/ReadStem.dll"

Measured on December 28, 2026, with PSC b438e25 on 4 cloud processor cores, on the 197 second song "Fight Back" by NEFFEX (CC BY 3.0):
reading it takes 84 s as a script and 4 s compiled, and both write the same score, drum grid and clip byte for byte.

The lining-up in step 3 is the normalised difference of the McLeod pitch method (McLeod and Wyvill, 2005), a relative of
YIN (de Cheveigne and Kawahara, 2002). Written from the published idea; no code from another project is here.
#>
[CmdletBinding(DefaultParameterSetName = 'Read')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Read')][string] $Bass,
    [Parameter(Mandatory, ParameterSetName = 'Read')][string] $Drums,
    [Parameter(ParameterSetName = 'Read')][string] $Other,
    [Parameter(ParameterSetName = 'Read')][string] $Song,
    [Parameter(ParameterSetName = 'Read')][Parameter(Mandatory, ParameterSetName = 'Restyle')][string] $Abc,
    [Parameter(ParameterSetName = 'Read')][string] $Beat,
    [Parameter(ParameterSetName = 'Read')][string] $Clip,
    [Parameter(ParameterSetName = 'Read')][double] $ClipStart = 0,
    [Parameter(ParameterSetName = 'Read')][double] $ClipSeconds = 30,
    [Parameter(ParameterSetName = 'Read')][ValidateSet(0, 12, 24, 36)][int] $Lift = 0,
    [Parameter(ParameterSetName = 'Read')][int] $FirstBar = 1,
    [Parameter(ParameterSetName = 'Read')][int] $Bars = 0,
    [Parameter(Mandatory, ParameterSetName = 'Practice')][int] $Practice,
    [Parameter(Mandatory, ParameterSetName = 'Follow')][string] $Take,
    [Parameter(Mandatory, ParameterSetName = 'Follow')][string] $Against,
    [Parameter(Mandatory, ParameterSetName = 'Restyle')][string] $Restyle,
    [Parameter(Mandatory, ParameterSetName = 'Restyle')][ValidateSet('Bossa')][string] $As,
    [Parameter(ParameterSetName = 'Restyle')][switch] $Croon,
    [Parameter(ParameterSetName = 'Restyle')][int] $Pace = 0
)
$ErrorActionPreference = 'Stop'

class StemSound {
    [float[]] $Data
    [int] $Rate
    StemSound([float[]] $samples, [int] $speed) { $this.Data = $samples; $this.Rate = $speed }

    static [StemSound] Read([string] $path) {
        [StemSound[]] $side = [StemSound]::Sides($path); if ($side[0] -eq $side[1]) { return $side[0] }
        [float[]] $l = $side[0].Data; [float[]] $r = $side[1].Data; [float[]] $mono = [float[]]::new($l.Length); for ([int] $i = 0; $i -lt $l.Length; $i++) { $mono[$i] = ($l[$i] + $r[$i]) / 2 }
        return [StemSound]::new($mono, $side[0].Rate)
    }
    static [StemSound[]] Sides([string] $path) {
        [byte[]] $file = [IO.File]::ReadAllBytes($path)
        if ([BitConverter]::ToInt32($file, 0) -ne 0x46464952) { throw "$path is not a WAV file" }
        [int] $at = 12; [int] $channels = 0; [int] $hertz = 0; [int] $bits = 0; [int] $from = 0; [int] $size = 0
        while ($at + 8 -le $file.Length) {
            [int] $id = [BitConverter]::ToInt32($file, $at); [int] $length = [BitConverter]::ToInt32($file, $at + 4)
            if ($id -eq 0x20746d66) { $channels = [BitConverter]::ToInt16($file, $at + 10); $hertz = [BitConverter]::ToInt32($file, $at + 12); $bits = [BitConverter]::ToInt16($file, $at + 22) }
            if ($id -eq 0x61746164) { $from = $at + 8; $size = [Math]::Min($length, $file.Length - $from); break }
            $at += 8 + $length + ($length -band 1)
        }
        if ($bits -ne 16 -or $from -eq 0) { throw "$path has to be a 16-bit WAV file" }
        [int16[]] $raw = [int16[]]::new([int][Math]::Floor($size / 2)); [Buffer]::BlockCopy($file, $from, $raw, 0, $raw.Length * 2)
        [int] $n = [int][Math]::Floor($raw.Length / $channels); [float[]] $left = [float[]]::new($n); for ([int] $i = 0; $i -lt $n; $i++) { $left[$i] = $raw[$i * $channels] / 32768.0 }
        [StemSound] $one = [StemSound]::new($left, $hertz); if ($channels -eq 1) { return @($one, $one) }
        [float[]] $right = [float[]]::new($n); for ([int] $i = 0; $i -lt $n; $i++) { $right[$i] = $raw[$i * $channels + 1] / 32768.0 }
        return @($one, [StemSound]::new($right, $hertz))
    }

    # keep one sample in $by, after a windowed low-pass so nothing folds back
    [StemSound] Thin([int] $by) {
        [int] $half = $by * 4; [double[]] $taps = [double[]]::new(2 * $half + 1); [double] $sum = 0
        for ([int] $i = -$half; $i -le $half; $i++) {
            [double] $x = $i * 0.8 / $by; [double] $sinc = 1.0; if ($i -ne 0) { $sinc = [Math]::Sin([Math]::PI * $x) / ([Math]::PI * $x) }
            [double] $w = $sinc * (0.5 + 0.5 * [Math]::Cos([Math]::PI * $i / ($half + 1))); $taps[$i + $half] = $w; $sum += $w
        }
        [float[]] $in = $this.Data; [int] $n = [int][Math]::Floor($in.Length / $by); [float[]] $out = [float[]]::new($n); [int] $m = $taps.Length
        for ([int] $k = 0; $k -lt $n; $k++) {
            [int] $s = $k * $by - $half; if ($s -lt 0 -or $s + $m -gt $in.Length) { continue }
            [double] $y = 0; for ([int] $j = 0; $j -lt $m; $j++) { $y += $in[$s + $j] * $taps[$j] }
            $out[$k] = $y / $sum
        }
        return [StemSound]::new($out, [int]0)
    }

    [StemSound] Plus([StemSound] $other) {
        if ($other.Rate -ne $this.Rate) { throw 'The stems have to have the same sample rate' }
        [int] $n = [Math]::Min($this.Data.Length, $other.Data.Length); [float[]] $sum = [float[]]::new($n); for ([int] $i = 0; $i -lt $n; $i++) { $sum[$i] = $this.Data[$i] + $other.Data[$i] }; return [StemSound]::new($sum, $this.Rate)
    }

    static [void] WriteStereo([string] $path, [float[]] $left, [float[]] $right, [int] $hertz) {
        [int16[]] $raw = [int16[]]::new($left.Length * 2)
        for ([int] $i = 0; $i -lt $left.Length; $i++) {
            $raw[2 * $i] = [int16][Math]::Round(32767 * [Math]::Clamp($left[$i], -1.0, 1.0)); $raw[2 * $i + 1] = [int16][Math]::Round(32767 * [Math]::Clamp($right[$i], -1.0, 1.0))
        }
        [byte[]] $tone = [byte[]]::new($raw.Length * 2); [Buffer]::BlockCopy($raw, 0, $tone, 0, $tone.Length)
        [IO.BinaryWriter] $out = [IO.BinaryWriter]::new([IO.File]::Create($path))
        try {
            $out.Write([int]0x46464952); $out.Write([int](36 + $tone.Length)); $out.Write([int]0x45564157); $out.Write([int]0x20746d66); $out.Write([int]16)
            $out.Write([int16]1); $out.Write([int16]2); $out.Write($hertz); $out.Write([int]($hertz * 4)); $out.Write([int16]4); $out.Write([int16]16)
            $out.Write([int]0x61746164); $out.Write([int]$tone.Length); $out.Write($tone)
        } finally { $out.Dispose() }
    }
}

# Kick, snare and hats, from how loud four bands of the drum stem are
class StemDrums {
    [int] $Count
    [double] $Frame
    [double[]] $Low       # kick, under 110 Hz
    [double[]] $Body      # the drum of a snare, around 200 Hz
    [double[]] $Crack     # its rattle, 1.5 to 5 kHz
    [double[]] $High      # hats, over 7 kHz
    [bool[]] $Kick        # one for each sixteenth, from the first bar
    [bool[]] $Snare
    [bool[]] $Hat
    [double[][]] $Force    # how hard each step was hit, against that drum's usual hit

    # the usual two-pole filter: 0 low-pass, 1 high-pass, 2 band-pass
    static [double[]] Filter([int] $kind, [double] $hertz, [double] $q, [double] $rate) {
        [double] $w = 2 * [Math]::PI * $hertz / $rate; [double] $c = [Math]::Cos($w); [double] $a = [Math]::Sin($w) / (2 * $q); [double] $g = 1 + $a
        if ($kind -eq 0) { return [double[]]@(((1 - $c) / 2 / $g), ((1 - $c) / $g), ((1 - $c) / 2 / $g), (-2 * $c / $g), ((1 - $a) / $g)) }
        if ($kind -eq 1) { return [double[]]@(((1 + $c) / 2 / $g), (-(1 + $c) / $g), ((1 + $c) / 2 / $g), (-2 * $c / $g), ((1 - $a) / $g)) }
        return [double[]]@(($a / $g), 0.0, (-$a / $g), (-2 * $c / $g), ((1 - $a) / $g))
    }
    static [double[]] Loudness([float[]] $x, [int] $hop, [double[]] $f, [int] $times) {
        [int] $n = [int][Math]::Floor($x.Length / $hop); [double[]] $out = [double[]]::new($n); [double] $b0 = $f[0]; [double] $b1 = $f[1]; [double] $b2 = $f[2]; [double] $a1 = $f[3]; [double] $a2 = $f[4]
        [double] $p = 0; [double] $q = 0; [double] $r = 0; [double] $s = 0; [bool] $twice = $times -eq 2
        for ([int] $k = 0; $k -lt $n; $k++) {
            [double] $e = 0; [int] $end = ($k + 1) * $hop
            for ([int] $i = $k * $hop; $i -lt $end; $i++) {
                [double] $v = $x[$i]; [double] $y = $b0 * $v + $p; $p = $b1 * $v - $a1 * $y + $q; $q = $b2 * $v - $a2 * $y
                if ($twice) { $v = $y; $y = $b0 * $v + $r; $r = $b1 * $v - $a1 * $y + $s; $s = $b2 * $v - $a2 * $y }
                $e += $y * $y
            }
            $out[$k] = 10 * [Math]::Log10($e / $hop + 1e-8)
        }
        return $out
    }
    StemDrums([StemSound] $drums) {
        [int] $hop = [int]($drums.Rate / 200); $this.Frame = $hop / [double]$drums.Rate; [float[]] $x = $drums.Data; [double] $rate = $drums.Rate
        $this.Low = [StemDrums]::Loudness($x, $hop, [StemDrums]::Filter(0, 110, 0.7, $rate), 2); $this.Body = [StemDrums]::Loudness($x, $hop, [StemDrums]::Filter(2, 210, 1.2, $rate), 1)
        $this.Crack = [StemDrums]::Loudness($x, $hop, [StemDrums]::Filter(2, 2800, 0.9, $rate), 1); $this.High = [StemDrums]::Loudness($x, $hop, [StemDrums]::Filter(1, 7000, 0.7, $rate), 2); $this.Count = $this.Low.Length
    }

    # the biggest jump within 30 ms of a moment: how big, how loud it gets, how loud it still is 50 ms and 25 ms later
    [void] Hit([double[]] $band, [double] $second, [double[]] $out) {
        [int] $c = [int][Math]::Round($second / $this.Frame); $out[0] = 0; $out[1] = -80; $out[2] = -80; $out[3] = -80; [int] $at = -1
        for ([int] $f = $c - 6; $f -le $c + 6; $f++) { if ($f -ge 3 -and $f + 6 -lt $this.Count) { [double] $up = [Math]::Max($band[$f], $band[$f + 1]) - [Math]::Min($band[$f - 2], $band[$f - 3]); if ($up -gt $out[0]) { $out[0] = $up; $at = $f } } }
        if ($at -ge 0) { for ([int] $f = $at; $f -le $at + 5; $f++) { $out[1] = [Math]::Max($out[1], $band[$f]) }; for ([int] $f = $at + 9; $f -le $at + 12 -and $f -lt $this.Count; $f++) { $out[2] = [Math]::Max($out[2], $band[$f]) }; for ([int] $f = $at + 5; $f -le $at + 7 -and $f -lt $this.Count; $f++) { $out[3] = [Math]::Max($out[3], $band[$f]) } }
    }
    # where loud hits part from soft ones: the split that leaves both sides tightest. If the sides are close, all of them count
    static [double] Part([System.Collections.Generic.List[double]] $v) {
        if ($v.Count -lt 4) { return -200 }; $v.Sort(); [double] $floor = $v[[int][Math]::Floor(0.95 * ($v.Count - 1))] - 22; while ($v[0] -lt $floor) { $v.RemoveAt(0) }   # far too soft to be one
        [int] $n = $v.Count; [double] $all = 0; foreach ($x in $v) { $all += $x }; [double] $sum = 0; [double] $best = 0; [double] $at = $floor
        for ([int] $i = 1; $i -lt $n; $i++) {
            $sum += $v[$i - 1]; [double] $soft = $sum / $i; [double] $hard = ($all - $sum) / ($n - $i); [double] $gain = [double]$i * ($n - $i) * ($hard - $soft) * ($hard - $soft)
            if ($gain -gt $best -and $hard - $soft -gt 6) { $best = $gain; $at = ($v[$i - 1] + $v[$i]) / 2 }
        }
        return $at
    }
    static [string] Row([bool[]] $on, [int] $from) { [char[]] $row = [char[]]::new(16); for ([int] $k = 0; $k -lt 16; $k++) { $row[$k] = [char]46; if ($on[$from + $k]) { $row[$k] = [char]120 } }; return [string]::new($row) }
    # one line a bar, 16 steps for each drum
    [string] Write([StemGrid] $grid) {
        [Text.StringBuilder] $out = [Text.StringBuilder]::new(); $null = $out.Append("tempo $($grid.Tempo), 16 steps a bar, bar 1 starts at $($grid.Start().ToString('n3')) s`n bar  kick              snare             hat`n")
        for ([int] $b = 0; 16 * $b + 16 -le $this.Kick.Length; $b++) {
            $null = $out.Append(([string]($b + 1)).PadLeft(4) + '  ' + [StemDrums]::Row($this.Kick, 16 * $b) + '  ' + [StemDrums]::Row($this.Snare, 16 * $b) + '  ' + [StemDrums]::Row($this.Hat, 16 * $b) + "`n")
        }
        return $out.ToString()
    }
    # how hard each hit is against the usual one, held within a few dB
    static [double[]] Against([bool[]] $on, [double[]] $loud) {
        [System.Collections.Generic.List[double]] $v = [System.Collections.Generic.List[double]]::new(); for ([int] $k = 0; $k -lt $on.Length; $k++) { if ($on[$k]) { $v.Add($loud[$k]) } }; $v.Sort(); [double] $usual = 0; if ($v.Count -gt 0) { $usual = $v[$v.Count -shr 1] }
        [double[]] $gains = [double[]]::new($on.Length); for ([int] $k = 0; $k -lt $on.Length; $k++) { $gains[$k] = [Math]::Pow(10, [Math]::Max(-9.0, [Math]::Min(3.0, $loud[$k] - $usual)) / 20) }; return $gains
    }
    [void] Read([StemGrid] $grid) {
        [int] $n = [int][Math]::Floor(($this.Count * $this.Frame - $grid.Start()) / $grid.Sixteenth()); [double[]] $t = [double[]]::new(4); [double[]] $ring = [double[]]::new($n); [double[]] $tail = [double[]]::new($n)
        [double[]] $lj = [double[]]::new($n); [double[]] $ll = [double[]]::new($n); [double[]] $bl = [double[]]::new($n); [double[]] $bj = [double[]]::new($n); [double[]] $cj = [double[]]::new($n); [double[]] $hj = [double[]]::new($n)
        for ([int] $k = 0; $k -lt $n; $k++) {
            [double] $s = $grid.At($k); $this.Hit($this.Low, $s, $t); $lj[$k] = $t[0]; $ll[$k] = $t[1]; $this.Hit($this.Body, $s, $t); $bj[$k] = $t[0]; $bl[$k] = $t[1]
            $this.Hit($this.Crack, $s, $t); $cj[$k] = $t[0]; $ring[$k] = $t[2]; $this.Hit($this.High, $s, $t); $hj[$k] = $t[0]; $tail[$k] = $t[3]
        }
        [System.Collections.Generic.List[double]] $v = $null
        $v = [System.Collections.Generic.List[double]]::new(); for ([int] $k = 0; $k -lt $n; $k++) { if ($bj[$k] -ge 7) { $v.Add($bl[$k]) } }; $v.Sort(); [double] $tone = -80; if ($v.Count -gt 0) { $tone = $v[[int][Math]::Floor(0.95 * ($v.Count - 1))] }   # how loud the drums' own tone gets
        # a kick's click is loud in the rattle's band too, but it is gone at once. A snare still rattles 50 ms later
        $v = [System.Collections.Generic.List[double]]::new(); for ([int] $k = 0; $k -lt $n; $k++) { if ($cj[$k] -ge 6 -and $ring[$k] -gt -60) { $v.Add($ring[$k]) } }; [double] $snares = [StemDrums]::Part($v)
        $v = [System.Collections.Generic.List[double]]::new(); for ([int] $k = 0; $k -lt $n; $k++) { if ($hj[$k] -ge 5 -and $tail[$k] -gt -70) { $v.Add($tail[$k]) } }; $v.Sort(); [double] $hats = -70; if ($v.Count -gt 0) { $hats = $v[$v.Count -shr 1] - 9 }
        $this.Kick = [bool[]]::new($n); $this.Snare = [bool[]]::new($n); $this.Hat = [bool[]]::new($n)
        for ([int] $k = 0; $k -lt $n; $k++) {
            $this.Snare[$k] = $cj[$k] -ge 6 -and $ring[$k] -gt -60 -and $ring[$k] -ge $snares -and $bj[$k] -ge 4 -and $bl[$k] -ge $tone - 11
            $this.Hat[$k] = $hj[$k] -ge 5 -and $tail[$k] -ge $hats
        }
        # A kick knocks at 200 Hz as well as booming, and a bass note that leaked in does not. So the knock says there was a drum
        # and no rattle says it was the kick. Under a snare, whose own tone
        # reaches both, only a fresh boom with a knock as loud as the other kicks counts
        $v = [System.Collections.Generic.List[double]]::new(); [System.Collections.Generic.List[double]] $w = [System.Collections.Generic.List[double]]::new()
        for ([int] $k = 0; $k -lt $n; $k++) { $this.Kick[$k] = !$this.Snare[$k] -and $bj[$k] -ge 9 -and $bl[$k] -ge $tone - 10 -and $ll[$k] -ge $bl[$k] - 14; if ($this.Kick[$k]) { $v.Add($ll[$k]); $w.Add($bl[$k]) } }
        $v.Sort(); $w.Sort(); [double] $boom = 0; [double] $knock = 0; if ($v.Count -gt 0) { $boom = $v[$v.Count -shr 1]; $knock = $w[$w.Count -shr 1] }
        for ([int] $k = 0; $k -lt $n; $k++) { if ($this.Snare[$k]) { $this.Kick[$k] = $lj[$k] -ge 7 -and $ll[$k] -ge $boom - 6 -and $bl[$k] -ge $knock - 2 } }
        $this.Force = [double[][]]::new(3); $this.Force[0] = [StemDrums]::Against($this.Kick, $bl); $this.Force[1] = [StemDrums]::Against($this.Snare, $ring); $this.Force[2] = [StemDrums]::Against($this.Hat, $tail)
        # a snare hides a hat. Believe one there only where there is one a beat before and a beat after
        [bool[]] $seen = $this.Hat.Clone()
        for ([int] $k = 0; $k -lt $n; $k++) {
            if (!$seen[$k] -or !$this.Snare[$k]) { continue }
            $this.Hat[$k] = $k -ge 4 -and $k + 4 -lt $n -and $seen[$k - 4] -and $seen[$k + 4]
        }
    }
}

# The beat, from the drums. Time is in seconds from the start of the file.
class StemGrid {
    [double] $Tempo
    [double] $Beat        # when the first beat falls
    [int] $One = 0        # which of the first four beats starts a bar
    [double] $Sure        # how far this tempo stands above the next unrelated one
    [double[]] $OneVotes = [double[]]::new(4)
    [double] $Frame       # seconds between the loudness readings
    [double[]] $Hits      # loudness jumps
    [double[]] $LowHits

    [double] Sixteenth() { return 15.0 / $this.Tempo }
    [double] Start() { return $this.Beat + $this.One * 60.0 / $this.Tempo }
    [double] At([double] $step) { return $this.Start() + $step * $this.Sixteenth() }

    [double] Pull([double[]] $jumps, [double] $bpm, [double[]] $turn) {
        [double] $step = 2 * [Math]::PI * $bpm / 60 * $this.Frame; [double] $cs = [Math]::Cos($step); [double] $sn = [Math]::Sin($step)
        [double] $c = 1; [double] $s = 0; [double] $re = 0; [double] $im = 0
        for ([int] $i = 0; $i -lt $jumps.Length; $i++) { $re += $jumps[$i] * $c; $im += $jumps[$i] * $s; [double] $t = $c * $cs - $s * $sn; $s = $s * $cs + $c * $sn; $c = $t }
        $turn[0] = [Math]::Atan2($im, $re) / (2 * [Math]::PI)
        return [Math]::Sqrt($re * $re + $im * $im)
    }

    StemGrid([StemDrums] $drums) {
        [int] $n = $drums.Count; $this.Frame = $drums.Frame; $this.Hits = [double[]]::new($n); $this.LowHits = [double[]]::new($n); [double] $sum = 0
        for ([int] $f = 2; $f -lt $n; $f++) {
            [double] $up = [Math]::Max(0, $drums.Low[$f] - $drums.Low[$f - 2]) / 10; $this.LowHits[$f] = $up
            $this.Hits[$f] = $up + [Math]::Max(0, $drums.Crack[$f] - $drums.Crack[$f - 2]) / 10 + [Math]::Max(0, $drums.High[$f] - $drums.High[$f - 2]) / 10; $sum += $this.Hits[$f]
        }
        [double[]] $flat = [double[]]::new($n); for ([int] $f = 0; $f -lt $n; $f++) { $flat[$f] = $this.Hits[$f] - $sum / $n }
        [double[]] $turn = [double[]]::new(1); [int] $count = 734; [double[]] $pulls = [double[]]::new($count); [double] $top = 0
        for ([int] $i = 0; $i -lt $count; $i++) { $pulls[$i] = $this.Pull($flat, 70 + 0.15 * $i, $turn); $top = [Math]::Max($top, $pulls[$i]) }
        # beats alone are vague and syncopation bends them, so the likely tempos also have to line up with eighths and sixteenths
        [double] $score = 0; [double] $best = 0
        for ([int] $i = 1; $i -lt $count - 1; $i++) {
            if ($pulls[$i] -lt 0.25 * $top -or $pulls[$i] -lt $pulls[$i - 1] -or $pulls[$i] -lt $pulls[$i + 1]) { continue }
            [double] $near = 0; [double] $most = 0; for ([int] $j = -12; $j -le 12; $j++) { [double] $bpm = 70 + 0.15 * $i + 0.05 * $j; [double] $v = $this.Lines($flat, $bpm, $turn); if ($v -gt $most) { $most = $v; $near = $bpm } }
            $most *= $this.OnLines($near, 4, 0, $turn, $flat); if ($most -gt $score) { $score = $most; $best = $near }
        }
        [double] $middle = $best; $score = 0; for ([int] $j = -10; $j -le 10; $j++) { [double] $v = $this.Lines($flat, $middle + 0.005 * $j, $turn); if ($v -gt $score) { $score = $v; $best = $middle + 0.005 * $j } }
        # eighths line up with a tempo half again as fast too, but only the right one brings the same bar round again
        [double] $found = $best; $score = -1
        foreach ($times in [double[]]@(1.0, 0.5, 2.0, 1.5, 0.75, 0.6666666666666666, 1.3333333333333333)) {
            [double] $bpm = $found * $times; if ($bpm -lt 70 -or $bpm -gt 180) { continue }
            [double] $v = $this.OnLines($bpm, 4, 0, $turn, $flat) * $this.Again($flat, 240 / $bpm / $this.Frame); if ($v -gt $score + 0.02) { $score = $v; $best = $bpm }
        }
        # twice as fast is the same song counted another way. Count fast only when hits land where the slow count has no line, or it would be under 75
        if ($best -lt 90 -and ($best -lt 75 -or $this.OnLines($best * 2, 4, 0, $turn, $flat) -gt $this.OnLines($best, 4, 0, $turn, $flat) + 0.015)) { $best *= 2 }
        elseif ($best -ge 150 -and $this.OnLines($best, 4, 0, $turn, $flat) -le $this.OnLines($best / 2, 4, 0, $turn, $flat) + 0.015) { $best /= 2 }
        [double] $own = $this.Pull($flat, $best, $turn); [double] $other = 1e-9
        for ([int] $i = 0; $i -lt $count; $i++) { [double] $ratio = 8 * (70 + 0.15 * $i) / $best; if ([Math]::Abs($ratio - [Math]::Round($ratio)) -gt 0.03) { $other = [Math]::Max($other, $pulls[$i]) } }
        $this.Sure = $own / $other
        $this.Place($best)
    }
    # the sixteenths say exactly where the lines are, the beats say which line is a beat
    [void] Place([double] $best) {
        [double] $sum = 0; [int] $n = $this.Hits.Length; for ([int] $f = 0; $f -lt $n; $f++) { $sum += $this.Hits[$f] }; [double[]] $flat = [double[]]::new($n); for ([int] $f = 0; $f -lt $n; $f++) { $flat[$f] = $this.Hits[$f] - $sum / $n }
        [double[]] $turn = [double[]]::new(1); $null = $this.Pull($flat, $best, $turn); [double] $beatTurn = $turn[0]; $this.Tempo = [Math]::Round($best, 2)
        $null = $this.Pull($flat, $best * 4, $turn); [double] $fine = $turn[0] / 4; $fine += [Math]::Round(($beatTurn - $fine) * 4) / 4
        $this.Beat = $fine * 60.0 / $best - $this.Frame / 2; while ($this.Beat -lt 0) { $this.Beat += 60.0 / $best }
    }
    # a tempo close to the one that was asked for, where the hits line up best
    [void] Near([double] $asked) {
        [double[]] $turn = [double[]]::new(1); [double] $best = $asked; [double] $score = -1; for ([int] $j = -30; $j -le 30; $j++) { [double] $bpm = $asked * (1 + 0.001 * $j); [double] $v = $this.Lines($this.Hits, $bpm, $turn); if ($v -gt $score) { $score = $v; $best = $bpm } }; $this.Place($best)
    }
    # how alike the hits are to themselves this many readings later: 1 is the same, 0 is no more than chance
    [double] Again([double[]] $flat, [double] $later) {
        [int] $n = $flat.Length; [double[]] $soft = [double[]]::new($n); for ([int] $f = 2; $f -lt $n - 2; $f++) { $soft[$f] = $flat[$f - 2] + $flat[$f - 1] + $flat[$f] + $flat[$f + 1] + $flat[$f + 2] }
        [double] $best = 0
        for ([int] $lag = [int][Math]::Round($later) - 1; $lag -le [int][Math]::Round($later) + 1; $lag++) {
            [double] $xy = 0; [double] $xx = 1e-9; [double] $yy = 1e-9; for ([int] $f = $lag; $f -lt $n; $f++) { [double] $x = $soft[$f]; [double] $y = $soft[$f - $lag]; $xy += $x * $y; $xx += $x * $x; $yy += $y * $y }
            $best = [Math]::Max($best, $xy / [Math]::Sqrt($xx * $yy))
        }
        return $best
    }
    # how much of all the hitting lands within 15 ms of the lines, beyond what chance would put there
    [double] OnLines([double] $bpm, [int] $lines, [double] $shift, [double[]] $turn, [double[]] $flat) {
        $null = $this.Pull($flat, $bpm * $lines, $turn); [double] $phase = $turn[0] + $shift; [double] $period = 60 / $bpm / $lines; [double] $near = 0; [double] $all = 1e-9; [double] $luck = 0.03 / $period
        for ([int] $f = 0; $f -lt $this.Hits.Length; $f++) { [double] $h = $this.Hits[$f]; if ($h -lt 0.4) { continue }; $all += $h; [double] $x = $f * $this.Frame / $period - $phase; $x -= [Math]::Round($x); if ([Math]::Abs($x) * $period -le 0.015) { $near += $h } }
        return [Math]::Max(0.0, ($near / $all - $luck) / (1 - $luck))
    }
    [double] Lines([double[]] $flat, [double] $bpm, [double[]] $turn) { return $this.Pull($flat, $bpm, $turn) + 0.7 * $this.Pull($flat, 2 * $bpm, $turn) + 0.7 * $this.Pull($flat, 4 * $bpm, $turn) }

    # the one: the beat of four where the kick and new bass notes land most
    [void] FindOne([System.Collections.Generic.List[StemNote]] $raw, [double] $second) {
        [double[]] $kick = [double[]]::new(4); [double[]] $new = [double[]]::new(4); [double] $beatLength = 60.0 / $this.Tempo
        for ([int] $k = 0; ; $k++) {
            [int] $f = [int][Math]::Round(($this.Beat + $k * $beatLength) / $this.Frame); if ($f + 6 -ge $this.LowHits.Length) { break }
            [double] $m = 0; for ([int] $j = [Math]::Max(0, $f - 6); $j -le $f + 6; $j++) { $m = [Math]::Max($m, $this.LowHits[$j]) }; $kick[$k -band 3] += $m
        }
        [int] $was = -1
        foreach ($note in $raw) {
            [double] $b = ($note.From * $second - $this.Beat) / $beatLength; [int] $k = [int][Math]::Round($b)
            if ($note.Midi -ne $was -and $k -ge 0 -and [Math]::Abs($b - $k) -lt 0.2) { $new[$k -band 3] += 1 }; $was = $note.Midi
        }
        [double] $sumKick = $kick[0] + $kick[1] + $kick[2] + $kick[3] + 1e-9; [double] $sumNew = $new[0] + $new[1] + $new[2] + $new[3] + 1e-9
        for ([int] $k = 0; $k -lt 4; $k++) { $this.OneVotes[$k] = $kick[$k] / $sumKick / 2 + $new[$k] / $sumNew / 2; if ($this.OneVotes[$k] -gt $this.OneVotes[$this.One]) { $this.One = $k } }
    }
}

class StemNote {
    [int] $Midi
    [int] $From           # raw: frame. written: sixteenth, counted from the first bar
    [int] $Length
    StemNote([int] $pitch, [int] $start, [int] $steps) { $this.Midi = $pitch; $this.From = $start; $this.Length = $steps }
}

class StemReader {
    [float[]] $Sound      # thinned
    [double] $Rate
    [int] $Hop = 32
    [double[]] $Level     # loudness in dB, one per hop
    [double] $Quiet

    # pitch comes from $stem, and $guide says where the bass plays. They can be the same sound
    StemReader([StemSound] $stem, [StemSound] $guide) {
        [int] $by = [int][Math]::Round($stem.Rate / 2756.25); $this.Sound = $stem.Thin($by).Data; $this.Rate = $stem.Rate / [double]$by
        [int] $n = [int][Math]::Floor($this.Sound.Length / $this.Hop) - 8; $this.Level = [double[]]::new($n); [float[]] $x = $this.Sound; if ($guide -ne $stem) { $x = $guide.Thin($by).Data }
        for ([int] $f = 0; $f -lt $n; $f++) {   # over 70 ms around the hop, more than one cycle of the lowest note
            [double] $e = 0; [int] $a = [Math]::Max(0, $f * $this.Hop - 96); [int] $b = $a + 192; for ([int] $i = $a; $i -lt $b; $i++) { $e += $x[$i] * $x[$i] }
            $this.Level[$f] = 10 * [Math]::Log10($e / 192 + 1e-9)
        }
        [double[]] $sorted = $this.Level.Clone(); [Array]::Sort($sorted); $this.Quiet = $sorted[[int](0.95 * $n)] - 28
    }
    [double] Second() { return $this.Hop / $this.Rate }

    # pitch of each hop as a MIDI number, 0 where nothing lines up
    [double[]] Pitch() {
        [int] $n = $this.Level.Length; [double[]] $out = [double[]]::new($n); [float[]] $x = $this.Sound
        [int] $short = [int]($this.Rate / 260); [int] $long = [int]($this.Rate / 27); [int] $w = 160; [double[]] $fit = [double[]]::new($long + 2)
        for ([int] $f = 0; $f -lt $n; $f++) {
            if ($this.Level[$f] -lt $this.Quiet) { continue }; if ($f % 2 -eq 1) { $out[$f] = $out[$f - 1]; continue }   # every other hop is enough
            [int] $s = $f * $this.Hop - [int](($w + $long) / 2); if ($s -lt 0 -or $s + $w + $long + 1 -ge $x.Length) { continue }
            [double] $own = 1e-12; for ([int] $i = $s; $i -lt $s + $w; $i++) { $own += $x[$i] * $x[$i] }; [double] $slid = $own; [double] $top = 0
            for ([int] $lag = 1; $lag -le $long + 1; $lag++) {
                [double] $gone = $x[$s + $lag - 1]; [double] $new = $x[$s + $lag + $w - 1]; $slid += $new * $new - $gone * $gone
                if ($lag -lt $short - 1) { continue }
                [double] $r = 0; [int] $end = $s + $w; for ([int] $i = $s; $i -lt $end; $i++) { $r += $x[$i] * $x[$i + $lag] }
                $fit[$lag] = 2 * $r / ($own + $slid); if ($lag -ge $short -and $fit[$lag] -gt $top) { $top = $fit[$lag] }
            }
            if ($top -lt 0.55) { continue }
            for ([int] $lag = $short; $lag -le $long; $lag++) {   # the shortest slide that fits nearly as well as the best
                if ($fit[$lag] -ge 0.9 * $top -and $fit[$lag] -ge $fit[$lag - 1] -and $fit[$lag] -ge $fit[$lag + 1]) {
                    [double] $bend = $fit[$lag - 1] - 2 * $fit[$lag] + $fit[$lag + 1]; [double] $peak = $lag; if ($bend -lt -1e-9) { $peak += 0.5 * ($fit[$lag - 1] - $fit[$lag + 1]) / $bend }
                    $out[$f] = 69 + 12 * [Math]::Log2($this.Rate / $peak / 440); break
                }
            }
        }
        return $out
    }

    # hold a note until the pitch stays somewhere else, the sound stops, or it is struck again.
    # A buzzy bass lines up an octave or a twelfth away for a moment: that is still the same note, and the octave held longest wins
    [System.Collections.Generic.List[StemNote]] Hold([double[]] $pitch) {
        [System.Collections.Generic.List[StemNote]] $notes = [System.Collections.Generic.List[StemNote]]::new(); [int] $n = $pitch.Length; [int] $settle = 4
        [int] $held = 0; [int] $from = 0; [int] $away = 0; [int] $down = 0; [int] $same = 0; [int] $up = 0; [int] $free = 0
        for ([int] $f = 0; $f -le $n; $f++) {
            [double] $p = 0; if ($f -lt $n) { $p = $pitch[$f] }
            if ($held -gt 0) {
                [double] $d = $p - $held; [bool] $still = $false
                if ([Math]::Abs($d) -le 0.7) { $same++; $still = $true } elseif ([Math]::Abs($d + 12) -le 0.7) { $down++; $still = $true } elseif ([Math]::Abs($d - 12) -le 0.7) { $up++; $still = $true } elseif ([Math]::Abs($d - 19) -le 0.7) { $still = $true }
                [bool] $again = $false; if ($still) { $away = 0; $again = $f - $from -gt 6 -and $this.Level[$f] - $this.Level[$f - 5] -gt 5; if (!$again) { continue } }
                else { $away++; if ($away -lt $settle -and $f -lt $n) { continue } }
                [int] $end = [Math]::Min($f, $n - 1) - $away + 1; if ($again) { $end = $f - 3 }
                [int] $midi = $held; if ($down -gt $same -and $down -ge $up) { $midi -= 12 } elseif ($up -gt $same) { $midi += 12 }
                if ($end - $from -ge 4) { $notes.Add([StemNote]::new($midi, $from, $end - $from)); $free = $end }
                $held = 0; $away = 0; $f = [Math]::Max($end, $from + 1) - 1; continue
            }
            if ($p -le 0 -or $f + $settle -gt $n) { continue }
            [int] $near = [int][Math]::Round($p); [bool] $steady = $true
            for ([int] $j = 0; $j -lt $settle; $j++) { if ([Math]::Abs($pitch[$f + $j] - $near) -gt 0.6) { $steady = $false; break } }
            if (!$steady) { continue }
            # the first moments of a note are a thump with no clear pitch. They belong to it, so go back to where the sound jumped up
            $held = $near; $from = $f; $down = 0; $same = 0; $up = 0
            [double] $jump = 4; for ([int] $j = [Math]::Max($free, [Math]::Max(3, $f - 16)); $j -le $f; $j++) { [double] $rise = $this.Level[$j + 3] - $this.Level[$j - 3]; if ($rise -gt $jump) { $jump = $rise; $from = $j } }
        }
        return $notes
    }

    # a slide into a note, or a sag out of one, is a scrap of pitch that was never struck. Give it to the note beside it
    [System.Collections.Generic.List[StemNote]] Join([System.Collections.Generic.List[StemNote]] $raw) {
        [System.Collections.Generic.List[StemNote]] $out = [System.Collections.Generic.List[StemNote]]::new()
        foreach ($note in $raw) {
            if ($out.Count -gt 0) {
                [StemNote] $last = $out[$out.Count - 1]; [int] $gap = $note.From - $last.From - $last.Length
                if ($gap -le 8 -and !$this.Struck($note.From)) {
                    if ($last.Length -lt 11 -and $note.Length -gt $last.Length) { $last.Length = $note.From + $note.Length - $last.From; $last.Midi = $note.Midi; continue }
                    if ($note.Midi -eq $last.Midi -or ($note.Length -lt 11 -and [Math]::Abs($note.Midi - $last.Midi) -le 3)) { $last.Length = $note.From + $note.Length - $last.From; continue }
                }
            }
            $out.Add([StemNote]::new($note.Midi, $note.From, $note.Length))
        }
        return $out
    }
    [bool] Struck([int] $f) {
        for ([int] $j = -3; $j -le 5; $j++) { [int] $a = $f + $j; if ($a -ge 3 -and $a + 3 -lt $this.Level.Length -and $this.Level[$a + 3] - $this.Level[$a - 3] -gt 4) { return $true } }; return $false
    }

    [System.Collections.Generic.List[StemNote]] Snap([System.Collections.Generic.List[StemNote]] $raw, [StemGrid] $grid) {
        [System.Collections.Generic.List[StemNote]] $out = [System.Collections.Generic.List[StemNote]]::new(); [double] $sixteenth = $grid.Sixteenth()
        foreach ($note in $raw) {
            [int] $a = [int][Math]::Round(($note.From * $this.Second() - $grid.Start()) / $sixteenth); [int] $b = [int][Math]::Round((($note.From + $note.Length) * $this.Second() - $grid.Start()) / $sixteenth)
            if ($a -lt 0) { continue }; if ($b -le $a) { $b = $a + 1 }
            if ($out.Count -gt 0) {
                [StemNote] $last = $out[$out.Count - 1]
                if ($last.From -eq $a) { if ($last.Length -ge $b - $a) { continue }; $out.RemoveAt($out.Count - 1) }   # two in one sixteenth: keep the longer
                elseif ($last.From + $last.Length -gt $a) { $last.Length = $a - $last.From }
            }
            $out.Add([StemNote]::new($note.Midi, $a, $b - $a))
        }
        return $out
    }
}

# Asks the real stem about each written note. It never sees the pitches the reader found.
class StemGrader {
    [StemReader] $Stem
    [StemGrid] $Grid
    [int] $Steps
    [bool[]] $Sounds      # does the stem sound during this sixteenth
    [System.Collections.Generic.Dictionary[string, int]] $Known = [System.Collections.Generic.Dictionary[string, int]]::new()

    StemGrader([StemReader] $reader, [StemGrid] $beats) {
        $this.Stem = $reader; $this.Grid = $beats
        $this.Steps = [int][Math]::Floor(($reader.Sound.Length / $reader.Rate - $beats.Start()) / $beats.Sixteenth()) - 1; $this.Sounds = [bool[]]::new($this.Steps)
        for ([int] $k = 0; $k -lt $this.Steps; $k++) {
            [int] $a = [int]($beats.At($k + 0.1) / $reader.Second()); [int] $b = [int]($beats.At($k + 0.9) / $reader.Second()); [int] $on = 0
            for ([int] $f = $a; $f -le $b; $f++) { if ($this.Loud($f) -ge $reader.Quiet) { $on++ } }; $this.Sounds[$k] = 2 * $on -gt $b - $a + 1
        }
    }
    [double] Loud([int] $f) { if ($f -lt 0 -or $f -ge $this.Stem.Level.Length) { return -90 }; return $this.Stem.Level[$f] }

    # how much of the sound between two samples turns at this many hertz, and at what angle
    [void] Turn([double] $hertz, [int] $a, [int] $b, [double[]] $out) {
        [float[]] $x = $this.Stem.Sound; [int] $n = $b - $a; [double] $step = 2 * [Math]::PI * $hertz / $this.Stem.Rate; [double] $cs = [Math]::Cos($step); [double] $sn = [Math]::Sin($step)
        [double] $c = [Math]::Cos($step * $a); [double] $s = [Math]::Sin($step * $a); [double] $re = 0; [double] $im = 0; [double] $w = 2 * [Math]::PI / $n
        for ([int] $i = 0; $i -lt $n; $i++) { [double] $v = $x[$a + $i] * (1 - [Math]::Cos($w * ($i + 0.5))); $re += $v * $c; $im -= $v * $s; [double] $t = $c * $cs - $s * $sn; $s = $s * $cs + $c * $sn; $c = $t }
        $out[0] = 2 * ($re * $re + $im * $im) / $n / $n; $out[1] = [Math]::Atan2($im, $re)
    }

    # In short overlapping looks, four cycles each: how much of the sound sits on this note's first four overtones (1 to 4),
    # at a half (5) and one and a half (6) times the note, and
    # on a very low note's next two overtones (7), since a small speaker's worth of its sound is up there. Returns how many cents the overtones turn away from the note
    [double] Look([double] $f0, [int] $from, [int] $to, [double[]] $part) {
        [int] $n = $to - $from; [int] $size = [int](4.2 * $this.Stem.Rate / $f0); if ($size * 3 -gt $n * 2) { $size = [int][Math]::Floor($n * 2 / 3) }; [int] $step = [Math]::Max(1, $size -shr 1); [double] $e = 1e-12; [int] $looks = 0
        [double[]] $re = [double[]]::new(5); [double[]] $im = [double[]]::new(5); [double[]] $wasRe = [double[]]::new(5); [double[]] $wasIm = [double[]]::new(5); [double[]] $t = [double[]]::new(2)
        for ([int] $a = $from; $a + $size -le $to; $a += $step) {
            [double] $own = 0; for ([int] $i = 0; $i -lt $size; $i++) { [double] $v = $this.Stem.Sound[$a + $i]; $own += $v * $v * (1 - [Math]::Cos(2 * [Math]::PI * ($i + 0.5) / $size)) }; $e += $own / $size
            for ([int] $h = 1; $h -le 4; $h++) {
                $this.Turn($f0 * $h, $a, $a + $size, $t); $part[$h] += $t[0]; [double] $r = [Math]::Sqrt($t[0]); [double] $x = $r * [Math]::Cos($t[1]); [double] $y = $r * [Math]::Sin($t[1])
                if ($looks -gt 0) { $re[$h] += $x * $wasRe[$h] + $y * $wasIm[$h]; $im[$h] += $y * $wasRe[$h] - $x * $wasIm[$h] }; $wasRe[$h] = $x; $wasIm[$h] = $y
            }
            $this.Turn($f0 * 0.5, $a, $a + $size, $t); $part[5] += $t[0]; $this.Turn($f0 * 1.5, $a, $a + $size, $t); $part[6] += $t[0]; $looks++
            if ($f0 -lt 65) { $this.Turn($f0 * 5, $a, $a + $size, $t); $part[7] += $t[0]; $this.Turn($f0 * 6, $a, $a + $size, $t); $part[7] += $t[0] }
        }
        for ([int] $h = 1; $h -le 7; $h++) { $part[$h] /= $e }
        [double] $sum = 0; [double] $weight = 1e-12
        for ([int] $h = 1; $h -le 4; $h++) {   # an overtone too high for the step could turn past half a circle and look right
            if ($h -gt 1 -and $f0 * $h * 0.0595 -gt 0.45 * $this.Stem.Rate / $step) { break }
            [double] $off = [Math]::Atan2($im[$h], $re[$h]) / (2 * [Math]::PI) * $this.Stem.Rate / $step; $sum += $part[$h] * 1200 * [Math]::Log2([Math]::Max(0.1, 1 + $off / ($f0 * $h))); $weight += $part[$h]
        }
        return $sum / $weight
    }

    # 1 pitch, 2 octave, 4 start, 8 length. 15 is a pass.
    [int] Check([StemNote] $note) {
        [string] $key = "$($note.Midi) $($note.From) $($note.Length)"; [int] $got = 0; if ($this.Known.TryGetValue($key, [ref] $got)) { return $got }
        [double] $second = $this.Stem.Second(); [double] $hertz = $this.Stem.Rate; [double] $f0 = 440 * [Math]::Pow(2, ($note.Midi - 69) / 12.0)
        [int] $a = [int]($this.Grid.At($note.From) * $hertz); [int] $b = [int]($this.Grid.At($note.From + $note.Length) * $hertz); 
        if ($a -lt 0 -or $b -ge $this.Stem.Sound.Length) { return 0 }
        [int] $edge = [int](0.012 * $hertz)
        # a struck bass slides into its pitch, so listen past the first 60 ms when the note is long enough
        [int] $slide = $edge; if ($b - $a -gt 0.2 * $hertz) { $slide = [int](0.06 * $hertz) }; [int] $from = $a + $slide; [int] $to = [Math]::Min($b - $edge, $from + [int](0.8 * $hertz)); [int] $n = $to - $from
        [double[]] $part = [double[]]::new(8); [double] $cents = $this.Look($f0, $from, $to, $part); [double] $share = $part[1] + $part[2] + $part[3] + $part[4] + $part[7]
        if ([Math]::Abs($cents) -le 50 -and $share -ge 0.35) { $got = $got -bor 1 }
        # octave: too low leaves the odd overtones empty, too high leaves sound at one and a half times the note
        if ($part[1] + $part[3] -ge 0.12 * ($part[2] + $part[4]) -and $part[5] + $part[6] -le 0.2 * ($part[1] + $part[2] + $part[3])) { $got = $got -bor 2 }
        # start: the sound jumps up within 50 ms, or with no jump near, this note takes over from another
        [int] $s = [int][Math]::Round($this.Grid.At($note.From) / $second); [double] $jump = 4; [int] $where = 99
        for ([int] $j = -9; $j -le 9; $j++) { [double] $rise = $this.Loud($s + $j + 3) - $this.Loud($s + $j - 3); if ($rise -gt $jump) { $jump = $rise; $where = $j } }
        [int] $w = [int](0.09 * $hertz); [bool] $starts = [Math]::Abs($where) -le 4
        if ($where -eq 99 -and $a - $w -gt 0) { $starts = $this.Holds($f0, $a + $edge, $a + $edge + $w) - $this.Holds($f0, $a - $edge - $w, $a - $edge) -gt 0.3 }
        if ($starts) { $got = $got -bor 4 }
        # length: it sounds nearly all the way, and doesn't ring on past the end by more than a sixteenth and a half
        [int] $f1 = [int]($b / $hertz / $second); [int] $on = 0; for ([int] $f = $s + 1; $f -lt $f1; $f++) { if ($this.Loud($f) -ge $this.Stem.Quiet) { $on++ } }
        [int] $far = [int](1.5 * $this.Grid.Sixteenth() / $second); [int] $ring = 0; for ([int] $f = $f1 + 2; $f -lt $f1 + $far; $f++) { if ($this.Loud($f) -ge $this.Stem.Quiet -and $this.Loud($f + 2) -le $this.Loud($f - 2) + 3) { $ring++ } else { break } }
        [bool] $rings = $ring -ge $far - 3 -and $this.Holds($f0, $b + $edge, $b + $edge + $w) -ge 0.5
        if ($on -ge 0.75 * ($f1 - $s - 1) -and !$rings) { $got = $got -bor 8 }
        $this.Known[$key] = $got; return $got
    }
    [double] Holds([double] $f0, [int] $a, [int] $b) {
        if ($a -lt 0 -or $b -ge $this.Stem.Sound.Length) { return 0 }
        [double] $e = 1e-9; for ([int] $i = $a; $i -lt $b; $i++) { [double] $v = $this.Stem.Sound[$i]; $e += $v * $v }; $e /= ($b - $a); [double[]] $t = [double[]]::new(2); [double] $p = 0
        for ([int] $h = 1; $h -le 3; $h++) { $this.Turn($f0 * $h, $a, $b, $t); $p += $t[0] }; return [Math]::Min(1.0, $p / $e)
    }

    # sound that no note covers: every two sixteenths in a row count as one missed note
    [int] Missed([System.Collections.Generic.List[StemNote]] $notes) { return $this.MissedIn($notes, 0, $this.Steps) }
    [int] MissedIn([System.Collections.Generic.List[StemNote]] $notes, [int] $from, [int] $to) {
        [int] $missed = 0; [int] $at = $from
        for ([int] $i = 0; $i -le $notes.Count; $i++) {
            [int] $stop = $to; if ($i -lt $notes.Count) { $stop = [Math]::Min($to, $notes[$i].From) }
            [int] $run = 0; for ([int] $k = $at; $k -lt $stop; $k++) { if ($this.Sounds[$k]) { $run++; if ($run % 2 -eq 0) { $missed++ } } else { $run = 0 } }
            if ($i -lt $notes.Count) { $at = [Math]::Max($at, $notes[$i].From + $notes[$i].Length) }
        }
        return $missed
    }
    [int[]] Tally([System.Collections.Generic.List[StemNote]] $notes) {   # passed, notes, missed, then right pitch, octave, start, length
        [int[]] $t = [int[]]::new(7); $t[1] = $notes.Count; $t[2] = $this.Missed($notes)
        foreach ($note in $notes) { [int] $c = $this.Check($note); if ($c -eq 15) { $t[0]++ }; if ($c -band 1) { $t[3]++ }; if ($c -band 2) { $t[4]++ }; if ($c -band 4) { $t[5]++ }; if ($c -band 8) { $t[6]++ } }; return $t
    }
    static [double] Grade([int[]] $t) { if ($t[1] + $t[2] -eq 0) { return 0 }; return 100.0 * $t[0] / ($t[1] + $t[2]) }

    # change what fails, keep a change only if the grade rises, stop when a whole pass finds nothing.
    # A note's neighbours close off its stretch of the song, so only that stretch has to be graded again
    [System.Collections.Generic.List[StemNote]] Fix([System.Collections.Generic.List[StemNote]] $notes, [int[]] $counts) {
        [System.Collections.Generic.List[StemNote]] $song = [System.Collections.Generic.List[StemNote]]::new($notes); [int[]] $t = $this.Tally($song); [double] $good = $t[0]; [double] $all = $t[1] + $t[2]
        for ([int] $pass = 1; $pass -le 6; $pass++) {
            [int] $kept = 0
            for ([int] $i = 0; $i -lt $song.Count; $i++) {
                [StemNote] $was = $song[$i]; if ($this.Check($was) -eq 15) { continue }
                [int] $floor = 0; if ($i -gt 0) { $floor = $song[$i - 1].From + $song[$i - 1].Length }; [int] $roof = $this.Steps; if ($i + 1 -lt $song.Count) { $roof = $song[$i + 1].From }
                [System.Collections.Generic.List[StemNote]] $one = [System.Collections.Generic.List[StemNote]]::new(); $one.Add($was); [int] $gap = $this.MissedIn($one, $floor, $roof)
                [double] $best = $good / $all; [double] $newGood = 0; [double] $newAll = 0; [System.Collections.Generic.List[StemNote]] $winner = $null
                foreach ($try in $this.Tries($was, $floor, $roof)) {
                    [double] $g = $good; [bool] $clean = $true; foreach ($note in $try) { if ($this.Check($note) -eq 15) { $g++ } else { $clean = $false } }; if (!$clean) { continue }; [double] $a = $all - 1 - $gap + $try.Count + $this.MissedIn($try, $floor, $roof)
                    if ($a -gt 0 -and $g / $a -gt $best + 1e-9) { $best = $g / $a; $newGood = $g; $newAll = $a; $winner = $try }
                }
                if ($null -ne $winner) { $song.RemoveAt($i); $song.InsertRange($i, $winner); $good = $newGood; $all = $newAll; $kept++; $i += $winner.Count - 1 }
            }
            $counts[0] = $pass; $counts[1] += $kept; if ($kept -eq 0) { break }
        }
        return $song
    }
    # A riff comes back. Where a bar has a note that fails or sound that nothing covers, try what the same place in the bars 1, 2, 4, 8 and
    # 16 away says, and what the bass stem read by itself says ($also). The sound of this bar still decides: a borrowed bar stays only if all its notes pass here
    [System.Collections.Generic.List[StemNote]] Repeat([System.Collections.Generic.List[StemNote]] $notes, [System.Collections.Generic.List[StemNote]] $also, [int[]] $counts) {
        [System.Collections.Generic.List[StemNote]] $song = [System.Collections.Generic.List[StemNote]]::new($notes); [int] $bars = [int][Math]::Floor($this.Steps / 16)
        for ([int] $b = 0; $b -lt $bars; $b++) {
            [int] $lo = 16 * $b; [int] $hi = $lo + 16; [int] $i = 0; while ($i -lt $song.Count -and $song[$i].From -lt $lo) { $i++ }; [int] $j = $i; while ($j -lt $song.Count -and $song[$j].From -lt $hi) { $j++ }
            [int] $floor = $lo; if ($i -gt 0) { $floor = [Math]::Max($lo, $song[$i - 1].From + $song[$i - 1].Length) }; [int] $roof = $this.Steps; if ($j -lt $song.Count) { $roof = $song[$j].From }
            [System.Collections.Generic.List[StemNote]] $mine = $song.GetRange($i, $j - $i); [int] $pass = 0; foreach ($note in $mine) { if ($this.Check($note) -eq 15) { $pass++ } }
            [int] $gap = $this.MissedIn($mine, $floor, $roof); [int] $wrong = $mine.Count - $pass + $gap; if ($wrong -eq 0) { continue }
            [System.Collections.Generic.List[string]] $names = [System.Collections.Generic.List[string]]::new(); [System.Collections.Generic.List[int]] $votes = [System.Collections.Generic.List[int]]::new(); [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]] $bodies = [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]]::new()
            foreach ($far in [int[]]@(0, -1, 1, -2, 2, -4, 4, -8, 8, -16, 16)) {
                [int] $o = $b + $far; if ($o -lt 0 -or $o -ge $bars) { continue }; [System.Collections.Generic.List[StemNote]] $theirs = [System.Collections.Generic.List[StemNote]]::new(); [string] $name = ''; [System.Collections.Generic.List[StemNote]] $from = $song; if ($far -eq 0) { $from = $also }
                foreach ($note in $from) {
                    if ($note.From -lt 16 * $o -or $note.From -ge 16 * $o + 16) { continue }; [int] $at = $note.From - 16 * $far; if ($at -lt $floor) { continue }
                    [int] $length = [Math]::Min($note.Length, $roof - $at); if ($length -gt 0) { $theirs.Add([StemNote]::new($note.Midi, $at, $length)); $name += "$($note.Midi) $at $length," }
                }
                if ($theirs.Count -eq 0) { continue }; [int] $which = $names.IndexOf($name); if ($which -ge 0) { $votes[$which] = $votes[$which] + 1 } else { $names.Add($name); $votes.Add(1); $bodies.Add($theirs) }
            }
            [int] $best = $pass - $wrong; [int] $bestVotes = 0; [System.Collections.Generic.List[StemNote]] $winner = $null
            for ([int] $which = 0; $which -lt $names.Count; $which++) {
                [System.Collections.Generic.List[StemNote]] $theirs = $bodies[$which]; [int] $good = 0; foreach ($note in $theirs) { if ($this.Check($note) -eq 15) { $good++ } }; if ($good -lt $theirs.Count) { continue }
                [int] $worth = 2 * $good - $theirs.Count - $this.MissedIn($theirs, $floor, $roof); if ($worth -gt $best -or ($null -ne $winner -and $worth -eq $best -and $votes[$which] -gt $bestVotes)) { $best = $worth; $bestVotes = $votes[$which]; $winner = $theirs }
            }
            if ($null -ne $winner) { $song.RemoveRange($i, $j - $i); $song.InsertRange($i, $winner); $counts[0]++ }
        }
        return $song
    }
    # how many cents the sound is above the note
    [double] Off([StemNote] $note) {
        [double] $hertz = $this.Stem.Rate; [int] $a = [int](($this.Grid.At($note.From) + 0.012) * $hertz); [int] $b = [Math]::Min([int](($this.Grid.At($note.From + $note.Length) - 0.012) * $hertz), $a + [int](0.8 * $hertz))
        if ($a -lt 0 -or $b -ge $this.Stem.Sound.Length) { return 0 }; [double[]] $part = [double[]]::new(8); return $this.Look(440 * [Math]::Pow(2, ($note.Midi - 69) / 12.0), $a, $b, $part)
    }
    # The key only breaks ties: a note outside it moves a semitone only when the sound passes both,
    # and either the bass stem by itself does not speak for the note as written, or the pitch is near the middle between the two
    [void] Settle([System.Collections.Generic.List[StemNote]] $notes, [StemGrader] $alone, [int[]] $counts) {
        [int] $key = [StemScore]::Key($notes)
        # the same goes for octaves: when both pass, a note sides with its own neighbours of the same name, within a bar on either side
        for ([int] $i = 0; $i -lt $notes.Count; $i++) {
            [StemNote] $note = $notes[$i]; [int] $here = 0; [int[]] $there = [int[]]::new(2)
            foreach ($o in $notes) { if ([Math]::Abs($o.From - $note.From) -le 16) { if ($o.Midi -eq $note.Midi) { $here += $o.Length } elseif ($o.Midi -eq $note.Midi - 12) { $there[0] += $o.Length } elseif ($o.Midi -eq $note.Midi + 12) { $there[1] += $o.Length } } }
            for ([int] $w = 0; $w -lt 2; $w++) { [StemNote] $try = [StemNote]::new($note.Midi - 12 + 24 * $w, $note.From, $note.Length); if ($there[$w] -gt $here -and $this.Check($try) -eq 15) { $notes[$i] = $try; $counts[2]++; break } }
        }
        for ([int] $i = 0; $i -lt $notes.Count; $i++) {
            [StemNote] $note = $notes[$i]; if ([StemScore]::InKey($note.Midi, $key)) { continue }; $counts[1]++
            if ($note.Length -eq 1 -and ($this.Check($note) -band 13) -ne 13) { $notes.RemoveAt($i); $i--; $counts[3]++; continue }   # a sag at the end of a note, not a note
            if ($this.Check($note) -ne 15) { continue }
            foreach ($up in [int[]]@(-1, 1)) { [StemNote] $try = [StemNote]::new($note.Midi + $up, $note.From, $note.Length); if ([StemScore]::InKey($try.Midi, $key) -and $this.Check($try) -eq 15 -and ($alone.Check($try) -eq 15 -or $alone.Check($note) -ne 15 -or $this.Off($note) * $up -ge 35)) { $notes[$i] = $try; $counts[0]++; break } }
        }
    }
    # what could go where a failing note is: moved, longer, shorter, nothing, or two notes in place of one
    [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]] Tries([StemNote] $was, [int] $floor, [int] $roof) {
        [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]] $all = [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]]::new()
        foreach ($up in [int[]]@(0, 12, -12, 1, -1, 2, -2)) { foreach ($a in [int[]]@(0, -1, 1)) { foreach ($b in [int[]]@(0, -1, 1, -2, 2)) {
            [int] $from = $was.From + $a; [int] $end = $was.From + $was.Length + $b; if (($up -eq 0 -and $a -eq 0 -and $b -eq 0) -or $from -lt $floor -or $end -gt $roof -or $end -le $from) { continue }
            [System.Collections.Generic.List[StemNote]] $t = [System.Collections.Generic.List[StemNote]]::new(); $t.Add([StemNote]::new($was.Midi + $up, $from, $end - $from)); $all.Add($t)
        } } }
        $all.Add([System.Collections.Generic.List[StemNote]]::new())
        for ([int] $cut = 2; $cut -le [Math]::Min($was.Length - 2, 16); $cut++) { foreach ($up in [int[]]@(0, 12, -12)) { foreach ($down in [int[]]@(0, 12, -12)) {
            [System.Collections.Generic.List[StemNote]] $t = [System.Collections.Generic.List[StemNote]]::new(); $t.Add([StemNote]::new($was.Midi + $up, $was.From, $cut)); $t.Add([StemNote]::new($was.Midi + $down, $was.From + $cut, $was.Length - $cut)); $all.Add($t)
        } } }
        [int] $low = 24; for ([int] $i = $all.Count - 1; $i -ge 0; $i--) { foreach ($note in $all[$i]) { if ($note.Midi -lt $low) { $all.RemoveAt($i); break } } }   # below what the reader listens for
        return $all
    }
}

# A drum kit made of arithmetic. It plays the drum score back, and it plays practice patterns whose right answer is known
# Does a recording play a score at all? It works on a whole mix, with nothing separated. For each written note it asks which of the
# twelve names is strongest in the note's own octave while the note lasts. By chance one in twelve agrees.
class StemFollow {
    [float[]] $Sound; [double] $Rate; [StemGrid] $Grid
    StemFollow([StemSound] $mix, [StemGrid] $beats) { [int] $by = [int][Math]::Round($mix.Rate / 2756.25); $this.Sound = $mix.Thin($by).Data; $this.Rate = $mix.Rate / [double]$by; $this.Grid = $beats }
    [double] Tone([double] $hertz, [int] $a, [int] $b) {
        [double] $step = 2 * [Math]::PI * $hertz / $this.Rate; [double] $cs = [Math]::Cos($step); [double] $sn = [Math]::Sin($step); [double] $c = 1; [double] $s = 0; [double] $re = 0; [double] $im = 0; [double] $w = 2 * [Math]::PI / ($b - $a)
        for ([int] $i = $a; $i -lt $b; $i++) { [double] $v = $this.Sound[$i] * (1 - [Math]::Cos($w * ($i - $a + 0.5))); $re += $v * $c; $im -= $v * $s; [double] $t = $c * $cs - $s * $sn; $s = $s * $cs + $c * $sn; $c = $t }
        return [Math]::Sqrt($re * $re + $im * $im)
    }
    # is the written name the strongest of the twelve around it: 1 yes, 0 no, -1 outside the recording or too short to tell
    [int] Ask([int] $midi, [int] $from, [int] $steps) {
        [int] $a = [int](($this.Grid.At($from) + 0.02) * $this.Rate); [int] $b = [int](($this.Grid.At($from + $steps) - 0.01) * $this.Rate); $b = [Math]::Min($b, $a + [int](0.8 * $this.Rate)); if ($a -lt 0 -or $b -ge $this.Sound.Length -or $steps -lt 2) { return -1 }
        [double] $best = -1; [int] $who = 0
        for ([int] $up = -6; $up -le 5; $up++) {
            [double] $f0 = 440 * [Math]::Pow(2, ($midi + $up - 69) / 12.0); [double] $sum = 0
            for ([int] $h = 1; $h -le 4; $h++) { if ($f0 * $h -lt 0.42 * $this.Rate) { $sum += $this.Tone($f0 * $h, $a, $b) / $h } }
            if ($sum -gt $best) { $best = $sum; $who = $up }
        }
        if ($who -eq 0) { return 1 }; return 0
    }
    # agreed and asked, with the score moved this many semitones and sixteenths, over the notes from step $lo to $hi
    [int[]] Count([System.Collections.Generic.List[StemNote]] $notes, [int] $up, [int] $later, [int] $lo, [int] $hi) {
        [int[]] $t = [int[]]::new(2); foreach ($note in $notes) { if ($note.From -lt $lo -or $note.From -ge $hi) { continue }; [int] $said = $this.Ask($note.Midi + $up, $note.From + $later, $note.Length); if ($said -ge 0) { $t[1]++; $t[0] += $said } }; return $t
    }
}

class StemKit {
    [double] $KickLow = 48; [double] $KickHigh = 150; [double] $KickFade = 0.22; [double] $Click = 0.25
    [double] $SnareTone = 190; [double] $SnareFade = 0.13; [double] $HatFade = 0.045; [double] $HatEdge = 0.75
    [uint32] $Seed = 1
    [double] Noise() { [uint64] $x = [uint64]$this.Seed * 1664525 + 1013904223; $this.Seed = [uint32]($x -band 4294967295); return $this.Seed / 2147483648.0 - 1 }
    [double] Between([double] $a, [double] $b) { $null = $this.Noise(); return $a + ($b - $a) * ($this.Noise() + 1) / 2 }
    static [StemKit] Any([uint32] $number) {
        [StemKit] $k = [StemKit]::new(); $k.Seed = $number * 7919 + 17; for ([int] $i = 0; $i -lt 5; $i++) { $null = $k.Noise() }
        $k.KickLow = $k.Between(42, 60); $k.KickHigh = $k.Between(110, 230); $k.KickFade = $k.Between(0.10, 0.40); $k.Click = $k.Between(0.05, 0.5); $k.SnareTone = $k.Between(165, 240); $k.SnareFade = $k.Between(0.07, 0.2); $k.HatFade = $k.Between(0.025, 0.09); $k.HatEdge = $k.Between(0.6, 0.85)
        return $k
    }
    # 0 kick, 1 snare, 2 hat
    [void] Hit([float[]] $out, [int] $rate, [double] $second, [int] $what, [double] $gain) {
        [int] $a = [int]($second * $rate); [int] $n = [int](0.5 * $rate); [double] $turn = 0; [double] $was = 0; [double] $was2 = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $at = $a + $i; if ($at -lt 0) { continue }; if ($at -ge $out.Length) { break }
            [double] $t = $i / [double]$rate; [double] $v = 0; [double] $w = $this.Noise(); [double] $edge = $w - $was; $was = $w
            if ($what -eq 0) { $turn += 2 * [Math]::PI * ($this.KickLow + $this.KickHigh * [Math]::Exp(-$t / 0.025)) / $rate; $v = [Math]::Sin($turn) * [Math]::Exp(-$t / $this.KickFade) + $this.Click * $edge * [Math]::Exp(-$t / 0.004) }
            elseif ($what -eq 1) { $turn += 2 * [Math]::PI * $this.SnareTone / $rate; $v = 0.55 * [Math]::Sin($turn) * [Math]::Exp(-$t / 0.07) + 0.5 * $w * [Math]::Exp(-$t / $this.SnareFade) }
            else { [double] $sharp = $edge - $this.HatEdge * $was2; $was2 = $edge; $v = 0.28 * $sharp * [Math]::Exp(-$t / $this.HatFade) }
            $out[$at] = $out[$at] + $gain * $v
        }
    }
    # one clean hit of each drum, for listening. Noise is kept to the band where the real drum has it, so nothing hisses
    [double[][]] Clean([int] $rate) {
        [int] $n = [int](0.6 * $rate); [double[]] $kick = [double[]]::new($n); [double[]] $snare = [double[]]::new($n); [double[]] $hat = [double[]]::new($n); [double] $turn = 0; [double] $tau = 2 * [Math]::PI
        for ([int] $i = 0; $i -lt $n; $i++) { $snare[$i] = $this.Noise(); $hat[$i] = $this.Noise() }
        $snare = [StemKit]::Band($snare, 500, 6500, $rate); $hat = [StemKit]::Band($hat, 6000, 11000, $rate)
        for ([int] $i = 0; $i -lt $n; $i++) {
            [double] $t = $i / [double]$rate; [double] $in = [Math]::Min(1.0, $t / 0.003); [double] $out = [Math]::Min(1.0, ($n - $i) / (0.03 * $rate)); $turn += $tau * (58 + 130 * [Math]::Exp(-$t / 0.03)) / $rate
            $kick[$i] = $in * $out * (0.8 * [Math]::Sin($turn) * [Math]::Exp(-$t / 0.09) + 0.3 * [Math]::Sin($tau * 420 * $t) * [Math]::Exp(-$t / 0.015) + 0.12 * [Math]::Sin($tau * 1700 * $t) * [Math]::Exp(-$t / 0.006))
            $snare[$i] = $in * $out * (0.24 * [Math]::Sin($tau * 190 * $t) * [Math]::Exp(-$t / 0.06) + 0.16 * [Math]::Sin($tau * 335 * $t) * [Math]::Exp(-$t / 0.045) + 0.9 * $snare[$i] * [Math]::Exp(-$t / 0.10))
            $hat[$i] = $in * $out * 0.55 * $hat[$i] * [Math]::Exp(-$t / 0.04)
        }
        return @($kick, $snare, $hat)
    }
    static [double[]] Band([double[]] $x, [double] $from, [double] $to, [double] $rate) {
        [double[]] $up = [StemDrums]::Filter(1, $from, 0.7, $rate); [double[]] $down = [StemDrums]::Filter(0, $to, 0.7, $rate)
        return [StemKit]::Pass([StemKit]::Pass([StemKit]::Pass([StemKit]::Pass($x, $up), $up), $down), $down)
    }
    static [double[]] Pass([double[]] $x, [double[]] $f) {
        [double[]] $y = [double[]]::new($x.Length); [double] $x1 = 0; [double] $x2 = 0; [double] $y1 = 0; [double] $y2 = 0
        for ([int] $i = 0; $i -lt $x.Length; $i++) { [double] $v = $x[$i]; [double] $o = $f[0] * $v + $f[1] * $x1 + $f[2] * $x2 - $f[3] * $y1 - $f[4] * $y2; $x2 = $x1; $x1 = $v; $y2 = $y1; $y1 = $o; $y[$i] = $o }; return $y
    }
    # the bass steps back for a tenth of a second when the kick lands, so the two never push the speaker together
    static [void] Duck([float[]] $bass, [StemDrums] $score, [StemGrid] $grid, [int] $rate, [double] $from) {
        [int] $in = [int](0.008 * $rate); [int] $hold = [int](0.06 * $rate); [int] $back = [int](0.07 * $rate)
        for ([int] $k = 0; $k -lt $score.Kick.Length; $k++) {
            if (!$score.Kick[$k]) { continue }; [int] $a = [int](($grid.At($k) - $from) * $rate) - $in
            for ([int] $i = 0; $i -lt $in + $hold + $back; $i++) { [int] $at = $a + $i; if ($at -lt 0 -or $at -ge $bass.Length) { continue }; [double] $dip = 1; if ($i -lt $in) { $dip = $i / [double]$in } elseif ($i -gt $in + $hold) { $dip = 1 - ($i - $in - $hold) / [double]$back }; $bass[$at] = $bass[$at] * (1 - 0.65 * $dip) }
        }
    }
    # play a grid of kicks, snares and hats
    [float[]] Play([StemDrums] $score, [StemGrid] $grid, [int] $rate, [double] $from, [double] $seconds) {
        [float[]] $out = [float[]]::new([int]($seconds * $rate)); [double[][]] $drums = $this.Clean($rate); [double[]] $mix = @(0.62, 0.5, 0.6)
        for ([int] $which = 0; $which -lt 3; $which++) {
            [bool[]] $on = $score.Kick; if ($which -eq 1) { $on = $score.Snare } elseif ($which -eq 2) { $on = $score.Hat }; [double[]] $gains = $score.Force[$which]; [double[]] $hit = $drums[$which]
            for ([int] $k = 0; $k -lt $on.Length; $k++) {
                if (!$on[$k]) { continue }; [int] $a = [int](($grid.At($k) - $from) * $rate); if ($a + $hit.Length -lt 0 -or $a -ge $out.Length) { continue }
                [double] $g = $mix[$which] * $gains[$k]; if ($which -eq 0 -and $score.Snare[$k]) { $g *= 0.6 }   # a kick under a snare, so they don't stack into one spike
                for ([int] $i = [Math]::Max(0, -$a); $i -lt $hit.Length -and $a + $i -lt $out.Length; $i++) { $out[$a + $i] = $out[$a + $i] + $g * $hit[$i] }
            }
        }
        return $out
    }
    # eight bars: a common beat, changed at random, played by a human hand, with some bass bleeding in
    static [StemSound] Practice([uint32] $number, [double[]] $tempo, [bool[][]] $answer) {
        [string[]] $beats = @('x.......x.......|....x.......x...|x.x.x.x.x.x.x.x.', 'x.....x...x.....|........x.......|x.x.x.x.x.xxx.x.', 'x...x...x...x...|....x.......x...|..x...x...x...x.', 'x..x....x.x.....|....x.......x..x|x.x.x.x.x.x.x.x.', 'x.......x.x.....|....x..x.x..x...|xxxxxxxxxxxxxxxx', 'x.........x.....|....x.......x...|x...x...x...x...')
        [StemKit] $kit = [StemKit]::Any($number); [int] $rate = 44100; $tempo[0] = [Math]::Round($kit.Between(72, 168), 1); [double] $step = 15 / $tempo[0]; [double] $lead = $kit.Between(0.02, 0.4); [int] $n = 128
        [float[]] $out = [float[]]::new([int](($lead + $n * $step + 0.6) * $rate)); [string[]] $rows = $beats[[int]$number % $beats.Length].Split('|')
        for ([int] $w = 0; $w -lt 3; $w++) {
            [bool[]] $a = [bool[]]::new($n); [double[]] $base = @(0.8, 0.8, 0.7)
            for ([int] $k = 0; $k -lt $n; $k++) {
                [bool] $on = $rows[$w][$k % 16] -eq [char]120; if ($k -ge 16 -and $kit.Between(0, 1) -lt 0.04) { $on = !$on }; $a[$k] = $on
                if ($on) { $kit.Hit($out, $rate, $lead + $k * $step + $kit.Between(-0.007, 0.007), $w, $base[$w] * $kit.Between(0.55, 1)) }
            }
            $answer[$w] = $a
        }
        [double] $hum = 2 * [Math]::PI * $kit.Between(45, 95) / $rate; for ([int] $i = 0; $i -lt $out.Length; $i++) { $out[$i] = 0.5 * $out[$i] + 0.012 * [Math]::Sin($hum * $i) + 0.0015 * $kit.Noise() }
        return [StemSound]::new($out, $rate)
    }
}

class StemScore {
    static [string[]] $Sharps = @('C', '^C', 'D', '^D', 'E', 'F', '^F', 'G', '^G', 'A', '^A', 'B')
    # the minor key whose seven notes hold most of the bass, weighed by length; the root counts double
    static [int] Key([System.Collections.Generic.List[StemNote]] $notes) {
        [double[]] $w = [double[]]::new(12); foreach ($note in $notes) { $w[$note.Midi % 12] += $note.Length }; [int] $best = 0; [double] $top = -1
        for ([int] $k = 0; $k -lt 12; $k++) { [double] $s = $w[$k]; foreach ($d in [int[]]@(0, 2, 3, 5, 7, 8, 10)) { $s += $w[($k + $d) % 12] }; if ($s -gt $top) { $top = $s; $best = $k } }; return $best
    }
    static [bool] InKey([int] $midi, [int] $key) { foreach ($d in [int[]]@(0, 2, 3, 5, 7, 8, 10)) { if (($midi - $key + 12) % 12 -eq $d) { return $true } }; return $false }
    # D#m has a sharp on every letter but B, so in that key only natural notes need a sign
    static [string] Name([int] $midi, [int] $key, [System.Collections.Generic.Dictionary[string, string]] $bar) {
        [int] $class = $midi % 12; [int] $octave = [int][Math]::Floor($midi / 12) - 5; [string] $sign = ''; [string] $letter = [StemScore]::Sharps[$class]
        if ($letter.Length -eq 2) { $sign = '^'; $letter = $letter.Substring(1) }
        if ($key -eq 3 -and $class -eq 5) { $sign = '^'; $letter = 'E' }
        [string] $signed = ''; [int[]] $minor = @(0, 2, 3, 5, 7, 8, 10)
        foreach ($d in $minor) { [string] $x = [StemScore]::Sharps[($key + $d) % 12]; if ($key -eq 3 -and ($key + $d) % 12 -eq 5) { $x = '^E' }; if ($x.EndsWith($letter) -and $x.Length -eq 2) { $signed = '^' } }
        [string] $spot = "$letter$octave"; [string] $now = $signed; if ($bar.ContainsKey($spot)) { $now = $bar[$spot] }
        [string] $mark = ''; if ($sign -ne $now) { $mark = $sign; if ($sign -eq '') { $mark = '=' }; $bar[$spot] = $sign }
        if ($octave -ge 1) { return $mark + $letter.ToLowerInvariant() + [string]::new([char]39, $octave - 1) }
        return $mark + $letter + [string]::new([char]44, -$octave)
    }
    # some bars of the song as a score of their own. A note that is cut at either end keeps the part inside
    static [System.Collections.Generic.List[StemNote]] Bars([System.Collections.Generic.List[StemNote]] $notes, [int] $first, [int] $count) {
        [System.Collections.Generic.List[StemNote]] $out = [System.Collections.Generic.List[StemNote]]::new(); [int] $lo = 16 * ($first - 1); [int] $hi = $lo + 16 * $count
        foreach ($note in $notes) { [int] $a = [Math]::Max($lo, $note.From); [int] $b = [Math]::Min($hi, $note.From + $note.Length); if ($b -gt $a) { $out.Add([StemNote]::new($note.Midi, $a - $lo, $b - $a)) } }; return $out
    }
    # YuE2's own scores name a chord in every bar. A bass gives the root, the name that sounds longest. Major or minor is only what the
    # key would have there. A silent bar keeps the chord before it
    static [string[]] Chords([System.Collections.Generic.List[StemNote]] $notes, [int] $key, [int] $bars) {
        [string[]] $names = @('C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'); [string[]] $out = [string[]]::new($bars); [string] $now = $names[$key] + 'm'
        for ([int] $b = 0; $b -lt $bars; $b++) {
            [double[]] $w = [double[]]::new(12); foreach ($note in $notes) { [int] $in = [Math]::Min(16 * $b + 16, $note.From + $note.Length) - [Math]::Max(16 * $b, $note.From); if ($in -gt 0) { $w[$note.Midi % 12] += $in } }
            [int] $root = 0; for ([int] $k = 1; $k -lt 12; $k++) { if ($w[$k] -gt $w[$root]) { $root = $k } }
            if ($w[$root] -gt 0) { [int] $step = ($root - $key + 12) % 12; $now = $names[$root]; if ($step -eq 0 -or $step -eq 5 -or $step -eq 7) { $now = $now + 'm' } }; $out[$b] = $now
        }
        return $out
    }
    static [string] Write([System.Collections.Generic.List[StemNote]] $notes, [StemGrid] $grid, [int] $lift) {
        [int] $key = [StemScore]::Key($notes); return [StemScore]::Page($notes, [int][Math]::Round($grid.Tempo), $lift, $key, [StemScore]::Chords($notes, $key, [StemScore]::Size($notes)))
    }
    static [int] Size([System.Collections.Generic.List[StemNote]] $notes) { if ($notes.Count -eq 0) { return 0 }; [StemNote] $final = $notes[$notes.Count - 1]; return [int][Math]::Ceiling(($final.From + $final.Length) / 16.0) }
    static [string] Page([System.Collections.Generic.List[StemNote]] $notes, [int] $tempo, [int] $lift, [int] $key, [string[]] $chords) { return [StemScore]::Page([System.Collections.Generic.List[StemNote]]::new(), $notes, $tempo, $lift, $key, $chords) }
    # a sung part and an instrument. Where nobody sings yet it is an intro
    static [string] Page([System.Collections.Generic.List[StemNote]] $sung, [System.Collections.Generic.List[StemNote]] $notes, [int] $tempo, [int] $lift, [int] $key, [string[]] $chords) {
        [int] $bars = $chords.Length; [string[]] $text = [StemScore]::Lines($notes, $lift, $key, $bars); [string[]] $words = [StemScore]::Lines($sung, 0, $key, $bars); [int] $enter = -1; if ($sung.Count -gt 0) { [StemNote] $opening = $sung[0]; $enter = [int][Math]::Floor($opening.From / 64.0) * 4 }
        [string] $label = 'interlude'; if ($enter -gt 0) { $label = 'intro' } elseif ($enter -eq 0) { $label = 'verse' }; [Text.StringBuilder] $out = [Text.StringBuilder]::new()
        $null = $out.Append("X:1`nT:`nM:4/4`nL:1/16`nQ:1/4=$tempo`nV: Vocal clef=treble name=`"Vocal Melody`" snm=`"Vocal`"`nV: Ins clef=treble name=`"Ins Melody`" snm=`"Inst.`"`nK:$([StemScore]::Sharps[$key].TrimStart([char]94))$(if ([StemScore]::Sharps[$key].Length -eq 2) { '#' })m`n% $label`n")
        for ([int] $b = 0; $b -lt $bars; $b += 4) { if ($b -gt 0 -and $b -eq $enter) { $null = $out.Append("% verse`n") }; [int] $n = [Math]::Min(4, $bars - $b); [string] $top = ''; for ([int] $k = 0; $k -lt $n; $k++) { $top += '"' + $chords[$b + $k] + '"' + $words[$b + $k] }; $null = $out.Append("V: Vocal`n" + $top + "`nV: Ins`n" + [string]::Join('', $text, $b, $n) + "`n") }
        return $out.ToString()
    }
    static [string[]] Lines([System.Collections.Generic.List[StemNote]] $notes, [int] $lift, [int] $key, [int] $bars) {
        [string[]] $text = [string[]]::new($bars); [int] $i = 0; [int] $at = 0
        for ([int] $b = 0; $b -lt $bars; $b++) {
            [Text.StringBuilder] $line = [Text.StringBuilder]::new(); [System.Collections.Generic.Dictionary[string, string]] $signs = [System.Collections.Generic.Dictionary[string, string]]::new(); [int] $end = 16 * ($b + 1)
            while ($at -lt $end) {
                while ($i -lt $notes.Count -and $notes[$i].From + $notes[$i].Length -le $at) { $i++ }
                [int] $stop = $end; [string] $what = 'z'; [string] $tie = ''
                if ($i -lt $notes.Count) {
                    if ($notes[$i].From -gt $at) { $stop = [Math]::Min($end, $notes[$i].From) }
                    else { [int] $over = $notes[$i].From + $notes[$i].Length; $stop = [Math]::Min($end, $over); if ($over -gt $end) { $tie = '-' }; $what = [StemScore]::Name($notes[$i].Midi + $lift, $key, $signs) }
                }
                [int] $length = $stop - $at; $null = $line.Append($what); if ($length -gt 1) { $null = $line.Append($length) }; $null = $line.Append($tie); $at = $stop
            }
            $text[$b] = $line.ToString() + '|'
        }
        return $text
    }

    # read the ABC back, so what is graded and played is the text itself
    static [System.Collections.Generic.List[StemNote]] Read([string] $abc, [int] $lift) {
        [System.Collections.Generic.List[StemNote]] $notes = [System.Collections.Generic.List[StemNote]]::new(); [int] $key = 0; [bool] $ins = $false; [int] $at = 0; [bool] $tied = $false
        foreach ($line in $abc.Split("`n")) {
            if ($line.StartsWith('K:')) { $key = [Array]::IndexOf([string[]]@('Cm', 'C#m', 'Dm', 'D#m', 'Em', 'Fm', 'F#m', 'Gm', 'G#m', 'Am', 'A#m', 'Bm'), $line.Substring(2).Trim()); continue }
            if ($line.StartsWith('V:')) { $ins = $line.Trim() -ceq 'V: Ins'; continue }
            if (!$ins) { continue }
            foreach ($bar in $line.Split('|')) {
                [System.Collections.Generic.Dictionary[string, string]] $signs = [System.Collections.Generic.Dictionary[string, string]]::new()
                foreach ($m in [regex]::Matches($bar, "([\^=]?)([A-Ga-gz])([,']*)(\d*)(-?)")) {
                    [int] $length = 1; if ($m.Groups[4].Value) { $length = [int]$m.Groups[4].Value }
                    if ($m.Groups[2].Value -ceq 'z') { $at += $length; $tied = $false; continue }
                    [string] $upper = $m.Groups[2].Value.ToUpperInvariant(); [int] $octave = 0; if ($m.Groups[2].Value -cne $upper) { $octave = 1 }
                    foreach ($c in $m.Groups[3].Value.ToCharArray()) { if ($c -eq [char]44) { $octave-- } else { $octave++ } }
                    [string] $spot = "$upper$octave"; [string] $sign = $m.Groups[1].Value; if ($sign) { $signs[$spot] = $sign } elseif ($signs.ContainsKey($spot)) { $sign = $signs[$spot] }
                    else { foreach ($d in [int[]]@(0, 2, 3, 5, 7, 8, 10)) { [string] $x = [StemScore]::Sharps[($key + $d) % 12]; if ($key -eq 3 -and ($key + $d) % 12 -eq 5) { $x = '^E' }; if ($x -ceq "^$upper") { $sign = '^' } } }
                    [int] $midi = 60 + 12 * $octave + [Array]::IndexOf([StemScore]::Sharps, $upper) - $lift; if ($sign -ceq '^') { $midi++ }
                    if ($tied) { [StemNote] $held = $notes[$notes.Count - 1]; $held.Length = $held.Length + $length } else { $notes.Add([StemNote]::new($midi, $at, $length)) }
                    $at += $length; $tied = $m.Groups[5].Value -ceq '-'
                }
            }
        }
        return $notes
    }

    # play it as loud as the real one
    static [void] Match([float[]] $played, [float[]] $real) {
        [double] $a = 1e-9; [double] $b = 1e-9; for ([int] $i = 0; $i -lt $played.Length; $i++) { $a += $played[$i] * $played[$i]; $b += $real[$i] * $real[$i] }
        [double] $gain = [Math]::Sqrt($b / $a); for ([int] $i = 0; $i -lt $played.Length; $i++) { $played[$i] = $played[$i] * $gain }
    }

    # a plain round bass. A low D sharp turns 39 times a second, which a small speaker can't move enough air for: it only strains and buzzes.
    # So the lowest tone is kept small and fifteen overtones carry the note, softer the higher they are
    static [float[]] Play([System.Collections.Generic.List[StemNote]] $notes, [StemGrid] $grid, [int] $rate, [double] $from, [double] $seconds) {
        [float[]] $out = [float[]]::new([int]($seconds * $rate)); [int] $n = $out.Length
        foreach ($note in $notes) {
            [int] $a = [int](($grid.At($note.From) - $from) * $rate); [int] $b = [int](($grid.At($note.From + $note.Length) - $from) * $rate); if ($b -le 0 -or $a -ge $n) { continue }
            [double] $f0 = 440 * [Math]::Pow(2, ($note.Midi - 69) / 12.0); [double] $attack = 0.012 * $rate; [double] $release = 0.03 * $rate
            for ([int] $h = 1; $h -le 16; $h++) {
                [double] $step = 2 * [Math]::PI * $f0 * $h / $rate; [double] $cs = [Math]::Cos($step); [double] $sn = [Math]::Sin($step); [double] $c = 1; [double] $s = 0; [double] $deep = $f0 * $h / 60; [double] $amp = 0.2 * [Math]::Exp(-($h - 1) / 6) * $deep * $deep / (1 + $deep * $deep); [double] $fade = [Math]::Exp(-(0.4 + 0.3 * $h) / $rate)
                for ([int] $i = $a; $i -lt $b; $i++) {
                    if ($i -ge 0 -and $i -lt $n) { [double] $g = [Math]::Min(1.0, [Math]::Min(($i - $a) / $attack, ($b - $i) / $release)); $out[$i] = $out[$i] + $amp * $g * $s }
                    [double] $t = $c * $cs - $s * $sn; $s = $s * $cs + $c * $sn; $c = $t; $amp *= $fade
                }
            }
        }
        return $out
    }
}

# The same tune in another style, by rule. A style is a rhythm of hits over two bars, and which sevenths its chords take
class StemStyle {
    [int[]] $Hits; [int] $Longest; [int] $Kept = 0; [int] $Turned = 0; [int] $Added = 0; [int] $Dropped = 0; [int] $Moved = 0
    StemStyle([int[]] $twoBars, [int] $hold) { $this.Hits = $twoBars; $this.Longest = $hold }
    # bossa nova's clave: 1, the and of 2, 4, then 2 and the and of 3
    static [StemStyle] Bossa() { return [StemStyle]::new([int[]]@(0, 6, 12, 20, 26), 6) }

    # minor chords take a minor seventh and major ones a major seventh. In a minor key the fourth and the fifth become dominant sevenths,
    # unless the tune itself has their minor third in that bar
    static [string[]] Sevenths([string[]] $plain, [System.Collections.Generic.List[StemNote]] $notes, [int] $key) {
        [string[]] $names = @('C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'); [string[]] $out = [string[]]::new($plain.Length)
        for ([int] $b = 0; $b -lt $plain.Length; $b++) {
            [string] $name = $plain[$b].TrimEnd([char]109); [int] $root = [Array]::IndexOf($names, $name); [int] $step = ($root - $key + 12) % 12; [bool] $minor = $plain[$b].EndsWith('m')
            if ($step -eq 5 -or $step -eq 7) { $minor = $false; foreach ($note in $notes) { if ($note.From -lt 16 * $b + 16 -and $note.From + $note.Length -gt 16 * $b -and $note.Midi % 12 -eq ($root + 3) % 12) { $minor = $true } } }
            if ($minor) { $out[$b] = $name + 'm7' } elseif ($step -eq 5 -or $step -eq 7 -or $step -eq 10) { $out[$b] = $name + '7' } else { $out[$b] = $name + 'maj7' }
        }
        return $out
    }
    # the note of that name closest to another note
    static [int] Close([int] $class, [int] $midi) { [int] $up = ($class - $midi % 12 + 12) % 12; if ($up -gt 6) { $up -= 12 }; return $midi + $up }
    # the scale note nearest the middle of two, or one scale step under them when they are the same or neighbours
    static [int] Between([int] $a, [int] $b, [int] $key) {
        if ([Math]::Abs($a - $b) -lt 3) { [int] $x = [Math]::Min($a, $b) - 1; while (![StemScore]::InKey($x, $key)) { $x-- }; return $x }
        [int] $mid = [int][Math]::Floor(($a + $b) / 2.0); if ([StemScore]::InKey($mid, $key)) { return $mid }; return $mid + 1
    }

    # two bars at a time. The tune's notes go to the hits, in order, as near as they can. The shortest are left out if there are too many
    # and passing notes take the hits left over. A note struck twice in a row turns into the chord's seventh or ninth on the last hit
    [System.Collections.Generic.List[StemNote]] Restyle([System.Collections.Generic.List[StemNote]] $notes, [string[]] $chords, [int] $key) {
        [System.Collections.Generic.List[StemNote]] $out = [System.Collections.Generic.List[StemNote]]::new(); [string[]] $names = @('C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'); [int] $n = $this.Hits.Length
        for ([int] $cell = 0; 2 * $cell -lt $chords.Length; $cell++) {
            [int] $at = 32 * $cell; [System.Collections.Generic.List[StemNote]] $here = [System.Collections.Generic.List[StemNote]]::new(); foreach ($note in $notes) { if ($note.From -ge $at -and $note.From -lt $at + 32) { $here.Add($note) } }
            if ($here.Count -eq 0) { continue }
            while ($here.Count -gt $n) { [int] $least = 1; for ([int] $i = 1; $i -lt $here.Count; $i++) { if ($here[$i].Length -lt $here[$least].Length) { $least = $i } }; $here.RemoveAt($least); $this.Dropped++ }
            [int[]] $spot = [int[]]::new($here.Count); [int[]] $try = [int[]]::new($here.Count); [int] $cheap = 1000000
            # every way to choose the hits in order, few enough to try them all
            for ([int] $mask = 0; $mask -lt (1 -shl $n); $mask++) {
                [int] $k = 0; [int] $cost = 0; for ([int] $h = 0; $h -lt $n; $h++) { if (($mask -shr $h) -band 1) { if ($k -lt $here.Count) { $try[$k] = $h; [int] $d = $here[$k].From - $at - $this.Hits[$h]; $cost += $d * $d }; $k++ } }
                if ($k -eq $here.Count -and $cost -lt $cheap) { $cheap = $cost; for ([int] $i = 0; $i -lt $k; $i++) { $spot[$i] = $try[$i] } }
            }
            [int[]] $pitch = [int[]]::new($n); [int] $next = 0
            for ([int] $i = 0; $i -lt $here.Count; $i++) { $pitch[$spot[$i]] = $here[$i].Midi; if ($here[$i].From - $at -ne $this.Hits[$spot[$i]]) { $this.Moved++ } }
            [int] $last = $spot[$here.Count - 1]
            for ([int] $h = 0; $h -lt $n; $h++) {
                [int] $midi = $pitch[$h]
                if ($midi -eq 0) {
                    [int] $before = 0; for ([int] $j = $h - 1; $j -ge 0; $j--) { if ($pitch[$j] -gt 0) { $before = $pitch[$j]; break } }; [int] $after = 0; for ([int] $j = $h + 1; $j -lt $n; $j++) { if ($pitch[$j] -gt 0) { $after = $pitch[$j]; break } }
                    if ($before -eq 0) { $before = $after }; if ($after -eq 0) { $after = $before }; $midi = [StemStyle]::Between($before, $after, $key); $this.Added++
                }
                elseif ($h -eq $last -and $h -gt 0 -and $h -eq $n - 1 -and $pitch[$h - 1] % 12 -eq $midi % 12) {
                    [string] $chord = $chords[[Math]::Min($chords.Length - 1, 2 * $cell + [int][Math]::Floor($this.Hits[$h] / 16.0))]; [string] $root = $chord.Substring(0, 1); if ($chord.Length -gt 1 -and $chord[1] -eq [char]35) { $root = $chord.Substring(0, 2) }
                    [int] $colour = 2; if ($cell % 2 -eq 0) { $colour = 10; if ($chord.EndsWith('maj7')) { $colour = 11 } }; $midi = [StemStyle]::Close(([Array]::IndexOf($names, $root) + $colour) % 12, $midi); $this.Turned++
                }
                else { $this.Kept++ }
                $next = 32; if ($h + 1 -lt $n) { $next = $this.Hits[$h + 1] }; $out.Add([StemNote]::new($midi, $at + $this.Hits[$h], [Math]::Min($this.Longest, $next - $this.Hits[$h])))
            }
        }
        return $out
    }

    # a tune to sing over the chords, for words that go eight syllables and then six, weak and strong in turn, every four bars.
    # The strong ones land on the clave's hits and take the chord note nearest a line that rises and comes to rest, the third time higher.
    # The weak ones come an eighth before, a scale step from the note they lead to
    static [System.Collections.Generic.List[StemNote]] Croon([string[]] $chords, [int] $key, [int] $firstBar) {
        [System.Collections.Generic.List[StemNote]] $out = [System.Collections.Generic.List[StemNote]]::new(); [string[]] $names = @('C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B')
        [int[]] $weak = @(4, 10, 18, 24, 36, 42, 46); [int[]] $strong = @(6, 12, 20, 26, 38, 44, 48); [int[]] $hold = @(4, 6, 4, 8, 4, 2, 6); [int[]] $line = @(3, 7, 5, 2, 5, 2, 0); [int] $home = 60 + $key; if ($key -gt 5) { $home -= 12 }
        for ([int] $b = $firstBar; $b + 4 -le $chords.Length; $b += 4) {
            [int] $high = 0; if (($b - $firstBar) % 16 -eq 8) { $high = 3 }; [int] $was = 0
            for ([int] $i = 0; $i -lt 7; $i++) {
                [string] $chord = $chords[$b + [int][Math]::Floor($strong[$i] / 16.0)]; [string] $root = $chord.Substring(0, 1); if ($chord.Length -gt 1 -and $chord[1] -eq [char]35) { $root = $chord.Substring(0, 2) }; [int] $third = 4; [int] $seventh = 10
                if ($chord.Substring($root.Length).StartsWith('maj')) { $seventh = 11 } elseif ($chord.Substring($root.Length).StartsWith('m')) { $third = 3 }
                [int] $aim = $home + $line[$i] + $high; if ($i -eq 6) { $aim = $home }; [int] $midi = 0; [int] $far = 99
                foreach ($d in [int[]]@(0, $third, 7, $seventh, 2)) { [int] $x = [StemStyle]::Close(([Array]::IndexOf($names, $root) + $d) % 12, $aim); [int] $away = [Math]::Abs($x - $aim); if ($x -eq $was) { $away += 3 }; if ($away -lt $far) { $far = $away; $midi = $x } }
                [int] $lead = $midi - 1; if ($was -gt $midi) { $lead = $midi + 1 }; while (![StemScore]::InKey($lead, $key)) { if ($was -gt $midi) { $lead++ } else { $lead-- } }
                $out.Add([StemNote]::new($lead, 16 * $b + $weak[$i], 2)); $out.Add([StemNote]::new($midi, 16 * $b + $strong[$i], $hold[$i])); $was = $midi
            }
        }
        return $out
    }
    # the instrument plays the tune by itself for the first bars, and after that only its last three notes and the next one, when the singer is done
    static [System.Collections.Generic.List[StemNote]] Answer([System.Collections.Generic.List[StemNote]] $tune, [int] $firstBar, [int] $bars) {
        [System.Collections.Generic.List[StemNote]] $out = [System.Collections.Generic.List[StemNote]]::new(); [int] $end = 16 * $firstBar
        foreach ($note in $tune) { if ($note.From -lt $end) { $out.Add([StemNote]::new($note.Midi, $note.From, [Math]::Min($note.Length, $end - $note.From))) } }
        for ([int] $b = $firstBar; $b -lt $bars; $b += 4) {
            [int] $from = 16 * ($b - $firstBar); [System.Collections.Generic.List[StemNote]] $here = [System.Collections.Generic.List[StemNote]]::new(); foreach ($note in $tune) { if ($note.From -ge $from -and $note.From -lt $from + 64) { $here.Add($note) } }; if ($here.Count -lt 3) { continue }
            [StemNote] $one = $here[0]; $out.Add([StemNote]::new($one.Midi, 16 * $b, 4)); for ([int] $i = 0; $i -lt 3; $i++) { [StemNote] $late = $here[$here.Count - 3 + $i]; $out.Add([StemNote]::new($late.Midi, 16 * $b + 54 + 4 * $i, [Math]::Min(4, 10 - 4 * $i))) }
        }
        return $out
    }
}

function Show-Grade([string] $Name, [int[]] $Tally) {
    '{0,-28}{1,5:n1}%  {2} of {3} notes pass, {4} missed | right pitch {5}, octave {6}, start {7}, length {8}' -f $Name, [StemGrader]::Grade($Tally), $Tally[0], $Tally[1], $Tally[2], $Tally[3], $Tally[4], $Tally[5], $Tally[6]
}
function Move-Score([System.Collections.Generic.List[StemNote]] $Notes, [int] $Up, [int] $Later, [double] $Stretch = 1) {
    $out = [System.Collections.Generic.List[StemNote]]::new(); foreach ($n in $Notes) { $out.Add([StemNote]::new($n.Midi + $Up, $n.From + $Later, [Math]::Max(1, [int][Math]::Floor($n.Length * $Stretch)))) }; , $out
}

function Test-Practice([int] $Songs) {
    # the seeds start at 201 because the rules above were tuned on 1 to 16 and 101 to 116
    $sum = [int[]]::new(9); $right = 0
    foreach ($seed in 201..(200 + $Songs)) {
        $tempo = [double[]]::new(1); $answer = [bool[][]]::new(3); $sound = [StemKit]::Practice($seed, $tempo, $answer); $drums = [StemDrums]::new($sound); $grid = [StemGrid]::new($drums); $ratio = $grid.Tempo / $tempo[0]
        if ([Math]::Abs($ratio - 1) -gt 0.01) { "$seed  made at $($tempo[0]) BPM, read as $($grid.Tempo): wrong by x$($ratio.ToString('n2')), so its hits are not counted"; continue }
        $right++; $drums.Read($grid); $got = @($drums.Kick, $drums.Snare, $drums.Hat); $shift = 0; $best = -1   # bar 1 may be read a few steps off; the tally lines the two up
        foreach ($s in -8..8) { $same = 0; foreach ($w in 0..2) { for ($k = 0; $k -lt 128; $k++) { if ($answer[$w][$k] -and $k + $s -ge 0 -and $k + $s -lt $got[$w].Length -and $got[$w][$k + $s]) { $same++ } } }; if ($same -gt $best) { $best = $same; $shift = $s } }
        $line = "$seed  $($tempo[0]) BPM"
        foreach ($w in 0..2) {
            $hit = 0; $lost = 0; $extra = 0; for ($k = 0; $k -lt 128; $k++) { $on = $k + $shift -ge 0 -and $k + $shift -lt $got[$w].Length -and $got[$w][$k + $shift]; if ($answer[$w][$k]) { if ($on) { $hit++ } else { $lost++ } } elseif ($on) { $extra++ } }
            $line += "  $(('kick', 'snare', 'hat')[$w]) $hit of $($hit + $lost), $extra extra"; $sum[3 * $w] += $hit; $sum[3 * $w + 1] += $lost; $sum[3 * $w + 2] += $extra
        }
        $line
    }
    "Tempo right on $right of $Songs"
    foreach ($w in 0..2) { $hit, $lost, $extra = $sum[(3 * $w)..(3 * $w + 2)]; '{0,-6} found {1:p1}, and {2:p1} of what it wrote is right' -f ('kick', 'snare', 'hat')[$w], ($hit / [Math]::Max(1, $hit + $lost)), ($hit / [Math]::Max(1, $hit + $extra)) }
}
function Get-Stretch([StemSound] $Sound) { $n = [int]($ClipSeconds * $Sound.Rate); $a = [int]($ClipStart * $Sound.Rate); $out = [float[]]::new($n); [Array]::Copy($Sound.Data, $a, $out, 0, [Math]::Max(0, [Math]::Min($n, $Sound.Data.Length - $a))); return , $out }
function Get-FullPath([string] $Path) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) }

# Does a take play its score? The take may start late and may play the line in another octave, so both are tried.
# A score a semitone off gets a few percent on a recording that plays it, so the gap between the two is the answer
function Test-Take([string] $Take, [string] $Against) {
    $mix = [StemSound]::Read((Resolve-Path $Take).Path); $drums = [StemDrums]::new($mix); $grid = [StemGrid]::new($drums); $follow = [StemFollow]::new($mix, $grid)
    $text = [IO.File]::ReadAllText((Resolve-Path $Against).Path); $notes = [StemScore]::Read($text, 0); $asked = [int]([regex]::Match($text, 'Q:1/4=(\d+)').Groups[1].Value); $end = 0; foreach ($note in $notes) { $end = [Math]::Max($end, $note.From + $note.Length) }
    # half a minute is short for finding a tempo, so a take that seems to ignore the tempo is also held against the one it was asked for
    "Tempo asked $asked, heard $($grid.Tempo)"; if ($asked -and [Math]::Abs($grid.Tempo / $asked - 1) -gt 0.03) { $grid.Near($asked); "Graded at $($grid.Tempo)" }; $drums.Read($grid)
    "$([Math]::Round($drums.Kick.Length / 16.0, 1)) bars in the take, $($end / 16) in the score"
    $best = @(-1.0, 0, 0)
    foreach ($up in -36, -24, -12, 0, 12) {
        if (($notes | Measure-Object Midi -Minimum).Minimum + $up -lt 24) { continue }
        foreach ($later in -8, -4, 0, 4, 8, 12, 16) { $t = $follow.Count($notes, $up, $later, 0, $end); $v = $t[0] / [Math]::Max(1, $t[1]); if ($t[1] -ge 0.35 * $notes.Count -and $v -gt $best[0] + 0.02) { $best = @($v, $up, $later) } }
    }
    $up = $best[1]; $later = $best[2]
    'Best fit: {0} octaves from the score, starting {1} sixteenths late' -f ($up / 12), $later
    foreach ($row in @('as written', 0), @('a semitone up', 1), @('a semitone down', -1), @('two semitones up', 2), @('five semitones up', 5)) { $t = $follow.Count($notes, $up + $row[1], $later, 0, $end); '  {0,-18} {1,3} of {2} notes, {3:p0}' -f $row[0], $t[0], $t[1], ($t[0] / [Math]::Max(1, $t[1])) }
    for ($b = 0; $b -lt $end; $b += 64) { $t = $follow.Count($notes, $up, $later, $b, $b + 64); '  bars {0} to {1}: {2} of {3}' -f ($b / 16 + 1), ($b / 16 + 4), $t[0], $t[1] }
    $drums.Write($grid)
}
if ($Practice -gt 0) { Test-Practice $Practice; return }
if ($Take) { Test-Take $Take $Against; return }
if ($Restyle) {
    $text = [IO.File]::ReadAllText((Resolve-Path $Restyle).Path); $tune = [StemScore]::Read($text, 0); $key = [StemScore]::Key($tune); $style = [StemStyle]::Bossa()
    $chords = [StemStyle]::Sevenths([StemScore]::Chords($tune, $key, [StemScore]::Size($tune)), $tune, $key); $new = $style.Restyle($tune, $chords, $key)
    if (!$Pace) { $Pace = [int]([regex]::Match($text, 'Q:1/4=(\d+)').Groups[1].Value) }
    if ($Croon) { $all = [string[]]($chords[0..3] + $chords); $page = [StemScore]::Page([StemStyle]::Croon($all, $key, 4), [StemStyle]::Answer($new, 4, $all.Length), $Pace, 0, $key, $all) } else { $page = [StemScore]::Page($new, $Pace, 0, $key, $chords) }
    [IO.File]::WriteAllText((Get-FullPath $Abc), $page)
    "$As`: $($tune.Count) notes became $($new.Count). $($style.Kept) kept their pitch, $($style.Moved) moved in time, $($style.Turned) turned into a seventh or ninth, $($style.Added) passing notes added, $($style.Dropped) left out"
    return
}

$clock = [Diagnostics.Stopwatch]::StartNew(); $marks = [System.Collections.Generic.List[string]]::new()
$drum = [StemSound]::Read((Resolve-Path $Drums).Path); $real = [StemSound]::Read((Resolve-Path $Bass).Path); $smear = $null; $both = $real
if ($Other) { $smear = [StemSound]::Read((Resolve-Path $Other).Path); $both = $real.Plus($smear) }; $marks.Add("read files $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$beats = [StemDrums]::new($drum); $grid = [StemGrid]::new($beats); $marks.Add("tempo $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$alone = [StemReader]::new($real, $real); $raw = $alone.Join($alone.Hold($alone.Pitch())); $grid.FindOne($raw, $alone.Second()); $beats.Read($grid); $first = $alone.Snap($raw, $grid); $judge = [StemGrader]::new($alone, $grid); $counts = [int[]]::new(2)
$fixed = $judge.Fix($first, $counts); $changes = $counts[1]; $borrowed = [int[]]::new(1); $settled = [int[]]::new(4); $jury = $judge; $also = $fixed; $marks.Add("bass alone $($clock.Elapsed.TotalSeconds.ToString('n1'))")
if ($Other) {
    # what the bass stem said by itself is kept where the two together agree, and nudged where they don't
    $pair = [StemReader]::new($both, $real); $jury = [StemGrader]::new($pair, $grid); $also = $jury.Fix($pair.Snap($pair.Join($pair.Hold($pair.Pitch())), $grid), [int[]]::new(2))
    $counts = [int[]]::new(2); $fixed = $jury.Fix($fixed, $counts); $changes += $counts[1]; $marks.Add("with other $($clock.Elapsed.TotalSeconds.ToString('n1'))")
}
$fixed = $jury.Repeat($fixed, $also, $borrowed); $jury.Settle($fixed, $judge, $settled)
$text = [StemScore]::Write($fixed, $grid, $Lift); $back = [StemScore]::Read($text, $Lift)
'Tempo {0} BPM, {1:n1} times the pull of any unrelated tempo. First beat at {2:n3} s. Beat {3} of the first four is taken as the one; votes {4}' -f $grid.Tempo, $grid.Sure, $grid.Beat, ($grid.One + 1), (($grid.OneVotes | ForEach-Object { $_.ToString('p0') }) -join ' ')
"$changes nudges, $($borrowed[0]) bars borrowed from a repeat, $($settled[2]) octaves and $($settled[0]) of $($settled[1]) notes outside the key settled as ties, $($settled[3]) scraps outside the key dropped"
if ($back.Count -ne $fixed.Count) { Write-Warning "The ABC reads back as $($back.Count) notes, not $($fixed.Count)" }
foreach ($pass in 0..[int][bool]$Other) {
    $grader = @($judge, $jury)[$pass]; ('Graded on the bass stem alone', 'Graded on bass and other together')[$pass]
    Show-Grade '  first reading' $grader.Tally($first); Show-Grade '  the score' $grader.Tally($back)
    Show-Grade '  a semitone up' $grader.Tally((Move-Score $back 1 0)); Show-Grade '  a semitone down' $grader.Tally((Move-Score $back -1 0))
    Show-Grade '  an octave up' $grader.Tally((Move-Score $back 12 0)); Show-Grade '  an octave down' $grader.Tally((Move-Score $back -12 0))
    Show-Grade '  a sixteenth late' $grader.Tally((Move-Score $back 0 1)); Show-Grade '  a beat late' $grader.Tally((Move-Score $back 0 4)); Show-Grade '  half as long' $grader.Tally((Move-Score $back 0 0 0.5))
}
'Drums: {0} kicks, {1} snares, {2} hats' -f @($beats.Kick -eq $true).Count, @($beats.Snare -eq $true).Count, @($beats.Hat -eq $true).Count
if ($Abc) { if ($Bars -gt 0) { $text = [StemScore]::Write([StemScore]::Bars($back, $FirstBar, $Bars), $grid, $Lift) }; [IO.File]::WriteAllText((Get-FullPath $Abc), $text) }
if ($Beat) { [IO.File]::WriteAllText((Get-FullPath $Beat), $beats.Write($grid)) }
if ($Clip) {
    $n = [int]($ClipSeconds * $real.Rate); $rate = $real.Rate
    # bass and drums balanced as in the stems, a little lower, since nothing covers them here
    $low = [StemScore]::Play($back, $grid, $rate, $ClipStart, $ClipSeconds); [StemKit]::Duck($low, $beats, $grid, $rate, $ClipStart); [StemScore]::Match($low, (Get-Stretch $real)); $kit = [StemKit]::new().Play($beats, $grid, $rate, $ClipStart, $ClipSeconds); [StemScore]::Match($kit, (Get-Stretch $drum))
    $score = [float[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $score[$i] = ($low[$i] * 0.65 + $kit[$i] * 0.55) * [Math]::Min(1.0, [Math]::Min($i, $n - $i) / 2000.0) }
    $parts = , @($score, $score); if ($Song) { $sides = [StemSound]::Sides((Resolve-Path $Song).Path); $parts = @((Get-Stretch $sides[0]), (Get-Stretch $sides[1])), $parts[0] }
    # one gain for both, so the score's low end is as loud as it is in the song. No peak over 0.6, so nothing after this has to squash it
    $top = 1e-9; foreach ($part in $parts) { foreach ($side in $part) { for ($i = 0; $i -lt $n; $i++) { $top = [Math]::Max($top, [Math]::Abs($side[$i])) } } }; $gain = [Math]::Min(1.0, 0.6 / $top)
    $gap = [int](0.8 * $rate); $ears = foreach ($side in 0, 1) {
        $out = [float[]]::new($parts.Count * $n + ($parts.Count - 1) * $gap)
        for ($p = 0; $p -lt $parts.Count; $p++) { $x = $parts[$p][$side]; $at = $p * ($n + $gap); for ($i = 0; $i -lt $n; $i++) { $out[$at + $i] = $x[$i] * $gain } }; , $out
    }
    [StemSound]::WriteStereo((Get-FullPath $Clip), $ears[0], $ears[1], $rate)
}
$marks.Add("all $($clock.Elapsed.TotalSeconds.ToString('n1'))"); "Seconds: $($marks -join ', ')"
