<#
.SYNOPSIS
Read a one-note-at-a-time stem, such as a bass, into the ABC score that YuE2 reads. Then play the score back and grade it against the real stem.
.DESCRIPTION
Plain arithmetic, no model. Give it the bass and drum stems as 16-bit WAV files:

    ./Read-Bass.ps1 -Bass bass.wav -Drums drums.wav -Abc bass.abc -Clip clip.wav -ClipStart 60 -ClipSeconds 30

1. Drums give the tempo and the beat: loudness jumps, and the tempo whose clicks line up with them best.
2. Pitch: slide a copy of the sound along itself until the two line up. How far it slid is one cycle.
3. A note is held until the pitch really moves, the sound stops or it is struck again. Starts and ends snap to sixteenths.
4. The grader does not reuse those pitches. It asks the stem about each written note: is it there (within half a semitone),
   in the right octave, on time and the right length? Sound that no note covers counts as a missed note.
5. Notes that fail are nudged (pitch, octave, start, length, split, removed) and a change stays only if the grade rises.
   Then it grades scores that are wrong on purpose, which must fail.

-Lift writes the notes higher. YuE2's own scores don't go as low as a real bass, so -Lift 24 puts it where YuE2 writes.
The clip has the real stem on the left and the score, played with simple arithmetic, on the right.

The lining-up in step 2 is the normalised difference of the McLeod pitch method (McLeod and Wyvill, 2005), a relative of
YIN (de Cheveigne and Kawahara, 2002). Written from the published idea; no code from another project is here.
#>
param(
    [Parameter(Mandatory)][string] $Bass,
    [Parameter(Mandatory)][string] $Drums,
    [string] $Abc,
    [string] $Clip,
    [double] $ClipStart = 0,
    [double] $ClipSeconds = 30,
    [ValidateSet(0, 12, 24, 36)][int] $Lift = 0
)
$ErrorActionPreference = 'Stop'

class StemSound {
    [float[]] $Data
    [int] $Rate
    StemSound([float[]] $data, [int] $rate) { $this.Data = $data; $this.Rate = $rate }

    static [StemSound] Read([string] $path) {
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
        [int] $n = [int][Math]::Floor($raw.Length / $channels); [float[]] $mono = [float[]]::new($n)
        if ($channels -eq 1) { for ([int] $i = 0; $i -lt $n; $i++) { $mono[$i] = $raw[$i] / 32768.0 } }
        else { for ([int] $i = 0; $i -lt $n; $i++) { $mono[$i] = ($raw[$i * $channels] + $raw[$i * $channels + 1]) / 65536.0 } }
        return [StemSound]::new($mono, $hertz)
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

    static [void] WriteStereo([string] $path, [float[]] $left, [float[]] $right, [int] $hertz) {
        [int16[]] $raw = [int16[]]::new($left.Length * 2)
        for ([int] $i = 0; $i -lt $left.Length; $i++) {
            $raw[2 * $i] = [int16][Math]::Round(32767 * [Math]::Clamp($left[$i], -1.0, 1.0)); $raw[2 * $i + 1] = [int16][Math]::Round(32767 * [Math]::Clamp($right[$i], -1.0, 1.0))
        }
        [byte[]] $body = [byte[]]::new($raw.Length * 2); [Buffer]::BlockCopy($raw, 0, $body, 0, $body.Length)
        [IO.BinaryWriter] $out = [IO.BinaryWriter]::new([IO.File]::Create($path))
        try {
            $out.Write([int]0x46464952); $out.Write([int](36 + $body.Length)); $out.Write([int]0x45564157); $out.Write([int]0x20746d66); $out.Write([int]16)
            $out.Write([int16]1); $out.Write([int16]2); $out.Write($hertz); $out.Write([int]($hertz * 4)); $out.Write([int16]4); $out.Write([int16]16)
            $out.Write([int]0x61746164); $out.Write([int]$body.Length); $out.Write($body)
        } finally { $out.Dispose() }
    }
}

# The beat, from the drums. Time is in seconds from the start of the file.
class StemGrid {
    [double] $Tempo
    [double] $Beat        # when the first beat falls
    [int] $One = 0        # which of the first four beats starts a bar
    [double] $Sure        # how far this tempo stands above the next unrelated one
    [double[]] $OneVotes = [double[]]::new(4)
    [double[]] $Hits      # loudness jumps, 100 a second
    [double[]] $LowHits

    [double] Sixteenth() { return 15.0 / $this.Tempo }
    [double] Start() { return $this.Beat + $this.One * 60.0 / $this.Tempo }
    [double] At([double] $step) { return $this.Start() + $step * $this.Sixteenth() }

    static [double] Pull([double[]] $hits, [double] $bpm, [double[]] $turn) {
        [double] $step = 2 * [Math]::PI * $bpm / 6000.0; [double] $cs = [Math]::Cos($step); [double] $sn = [Math]::Sin($step)
        [double] $c = 1; [double] $s = 0; [double] $re = 0; [double] $im = 0
        for ([int] $i = 0; $i -lt $hits.Length; $i++) { $re += $hits[$i] * $c; $im += $hits[$i] * $s; [double] $t = $c * $cs - $s * $sn; $s = $s * $cs + $c * $sn; $c = $t }
        $turn[0] = [Math]::Atan2($im, $re) / (2 * [Math]::PI)
        return [Math]::Sqrt($re * $re + $im * $im)
    }

    StemGrid([StemSound] $drums) {
        [float[]] $x = $drums.Data; [int] $hop = [int]($drums.Rate / 100); [int] $n = [int][Math]::Floor($x.Length / $hop)
        [double] $kLow = 1 - [Math]::Exp(-2 * [Math]::PI * 110 / $drums.Rate); [double] $kHigh = 1 - [Math]::Exp(-2 * [Math]::PI * 4000 / $drums.Rate)
        [double] $a = 0; [double] $b = 0; [double] $h = 0; [double] $wasLow = -7; [double] $wasMid = -7; [double] $wasHigh = -7
        $this.Hits = [double[]]::new($n); $this.LowHits = [double[]]::new($n); [double] $sum = 0
        for ([int] $f = 0; $f -lt $n; $f++) {
            [double] $low = 0; [double] $mid = 0; [double] $high = 0; [int] $end = ($f + 1) * $hop
            for ([int] $i = $f * $hop; $i -lt $end; $i++) {
                [double] $v = $x[$i]; $a += $kLow * ($v - $a); $b += $kLow * ($a - $b); $h += $kHigh * ($v - $h)
                [double] $u = $v - $h; [double] $m = $h - $b; $low += $b * $b; $mid += $m * $m; $high += $u * $u
            }
            $low = [Math]::Log10($low / $hop + 1e-7); $mid = [Math]::Log10($mid / $hop + 1e-7); $high = [Math]::Log10($high / $hop + 1e-7)
            [double] $up = [Math]::Max(0, $low - $wasLow); $this.LowHits[$f] = $up
            $this.Hits[$f] = $up + [Math]::Max(0, $mid - $wasMid) + [Math]::Max(0, $high - $wasHigh); $sum += $this.Hits[$f]
            $wasLow = $low; $wasMid = $mid; $wasHigh = $high
        }
        [double[]] $flat = [double[]]::new($n); for ([int] $f = 0; $f -lt $n; $f++) { $flat[$f] = $this.Hits[$f] - $sum / $n }
        [double[]] $turn = [double[]]::new(1); [double] $top = 0; [double] $best = 0; [int] $count = 734; [double[]] $pulls = [double[]]::new($count)
        for ([int] $i = 0; $i -lt $count; $i++) { [double] $p = [StemGrid]::Pull($flat, 70 + 0.15 * $i, $turn); $pulls[$i] = $p; if ($p -gt $top) { $top = $p; $best = 70 + 0.15 * $i } }
        [double] $middle = $best; for ([int] $i = -30; $i -le 30; $i++) { [double] $p = [StemGrid]::Pull($flat, $middle + 0.005 * $i, $turn); if ($p -gt $top) { $top = $p; $best = $middle + 0.005 * $i } }
        [double] $other = 0; for ([int] $i = 0; $i -lt $count; $i++) {
            [double] $ratio = 8 * (70 + 0.15 * $i) / $best; if ([Math]::Abs($ratio - [Math]::Round($ratio)) -gt 0.03 -and $pulls[$i] -gt $other) { $other = $pulls[$i] }
        }
        $null = [StemGrid]::Pull($flat, $best, $turn); $this.Tempo = [Math]::Round($best, 2); $this.Sure = $top / $other
        # each value is a jump into its 10 ms, so the hit sits at the start of it
        $this.Beat = $turn[0] * 60.0 / $best; while ($this.Beat -lt 0) { $this.Beat += 60.0 / $best }
    }

    # the one: the beat of four where the kick and new bass notes land most
    [void] FindOne([System.Collections.Generic.List[StemNote]] $raw, [double] $second) {
        [double[]] $kick = [double[]]::new(4); [double[]] $new = [double[]]::new(4); [double] $beatLength = 60.0 / $this.Tempo
        for ([int] $k = 0; ; $k++) {
            [int] $f = [int][Math]::Round(100 * ($this.Beat + $k * $beatLength)); if ($f + 3 -ge $this.LowHits.Length) { break }
            [double] $m = 0; for ([int] $j = [Math]::Max(0, $f - 3); $j -le $f + 3; $j++) { $m = [Math]::Max($m, $this.LowHits[$j]) }; $kick[$k -band 3] += $m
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
    StemNote([int] $midi, [int] $from, [int] $length) { $this.Midi = $midi; $this.From = $from; $this.Length = $length }
}

class StemReader {
    [float[]] $Sound      # thinned
    [double] $Rate
    [int] $Hop = 32
    [double[]] $Level     # loudness in dB, one per hop
    [double] $Quiet

    StemReader([StemSound] $stem) {
        [int] $by = [int][Math]::Round($stem.Rate / 2756.25); $this.Sound = $stem.Thin($by).Data; $this.Rate = $stem.Rate / [double]$by
        [int] $n = [int][Math]::Floor($this.Sound.Length / $this.Hop) - 8; $this.Level = [double[]]::new($n); [float[]] $x = $this.Sound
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

    StemGrader([StemReader] $stem, [StemGrid] $grid) {
        $this.Stem = $stem; $this.Grid = $grid
        $this.Steps = [int][Math]::Floor(($stem.Sound.Length / $stem.Rate - $grid.Start()) / $grid.Sixteenth()) - 1; $this.Sounds = [bool[]]::new($this.Steps)
        for ([int] $k = 0; $k -lt $this.Steps; $k++) {
            [int] $a = [int]($grid.At($k + 0.1) / $stem.Second()); [int] $b = [int]($grid.At($k + 0.9) / $stem.Second()); [int] $on = 0
            for ([int] $f = $a; $f -le $b; $f++) { if ($this.Loud($f) -ge $stem.Quiet) { $on++ } }; $this.Sounds[$k] = 2 * $on -gt $b - $a + 1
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
    # and at a half (5) and one and a half (6) times the note. Returns how many cents the overtones turn away from the note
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
        }
        for ([int] $h = 1; $h -le 6; $h++) { $part[$h] /= $e }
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
        [double[]] $part = [double[]]::new(7); [double] $cents = $this.Look($f0, $from, $to, $part); [double] $share = $part[1] + $part[2] + $part[3] + $part[4]
        if ([Math]::Abs($cents) -le 50 -and $share -ge 0.35) { $got = $got -bor 1 }
        # octave: too low leaves the odd overtones empty, too high leaves sound at one and a half times the note
        if ($part[1] + $part[3] -ge 0.12 * ($part[2] + $part[4]) -and $part[5] + $part[6] -le 0.3 * ($part[1] + $part[2] + $part[3])) { $got = $got -bor 2 }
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
    # what could go where a failing note is: moved, longer, shorter, nothing, or two notes in place of one
    [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]] Tries([StemNote] $was, [int] $floor, [int] $roof) {
        [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]] $all = [System.Collections.Generic.List[System.Collections.Generic.List[StemNote]]]::new()
        foreach ($up in 0, 12, -12, 1, -1, 2, -2) { foreach ($a in 0, -1, 1) { foreach ($b in 0, -1, 1, -2, 2) {
            [int] $from = $was.From + $a; [int] $end = $was.From + $was.Length + $b; if (($up -eq 0 -and $a -eq 0 -and $b -eq 0) -or $from -lt $floor -or $end -gt $roof -or $end -le $from) { continue }
            [System.Collections.Generic.List[StemNote]] $t = [System.Collections.Generic.List[StemNote]]::new(); $t.Add([StemNote]::new($was.Midi + $up, $from, $end - $from)); $all.Add($t)
        } } }
        $all.Add([System.Collections.Generic.List[StemNote]]::new())
        for ([int] $cut = 2; $cut -le [Math]::Min($was.Length - 2, 16); $cut++) { foreach ($up in 0, 12, -12) { foreach ($down in 0, 12, -12) {
            [System.Collections.Generic.List[StemNote]] $t = [System.Collections.Generic.List[StemNote]]::new(); $t.Add([StemNote]::new($was.Midi + $up, $was.From, $cut)); $t.Add([StemNote]::new($was.Midi + $down, $was.From + $cut, $was.Length - $cut)); $all.Add($t)
        } } }
        [int] $low = 24; for ([int] $i = $all.Count - 1; $i -ge 0; $i--) { foreach ($note in $all[$i]) { if ($note.Midi -lt $low) { $all.RemoveAt($i); break } } }   # below what the reader listens for
        return $all
    }
}

class StemScore {
    static [string[]] $Sharps = @('C', '^C', 'D', '^D', 'E', 'F', '^F', 'G', '^G', 'A', '^A', 'B')
    # the minor key whose seven notes hold most of the bass, weighed by length; the root counts double
    static [int] Key([System.Collections.Generic.List[StemNote]] $notes) {
        [double[]] $w = [double[]]::new(12); foreach ($note in $notes) { $w[$note.Midi % 12] += $note.Length }; [int] $best = 0; [double] $top = -1
        for ([int] $k = 0; $k -lt 12; $k++) { [double] $s = $w[$k]; foreach ($d in 0, 2, 3, 5, 7, 8, 10) { $s += $w[($k + $d) % 12] }; if ($s -gt $top) { $top = $s; $best = $k } }; return $best
    }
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
    static [string] Write([System.Collections.Generic.List[StemNote]] $notes, [StemGrid] $grid, [int] $lift) {
        [int] $key = [StemScore]::Key($notes); [int] $bars = 0; if ($notes.Count -gt 0) { [StemNote] $end = $notes[$notes.Count - 1]; $bars = [int][Math]::Ceiling(($end.From + $end.Length) / 16.0) }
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
        [Text.StringBuilder] $out = [Text.StringBuilder]::new()
        $null = $out.Append("X:1`nT:`nM:4/4`nL:1/16`nQ:1/4=$([int][Math]::Round($grid.Tempo))`nV: Vocal clef=treble name=`"Vocal Melody`" snm=`"Vocal`"`nV: Ins clef=treble name=`"Ins Melody`" snm=`"Inst.`"`nK:$([StemScore]::Sharps[$key].TrimStart([char]94))$(if ([StemScore]::Sharps[$key].Length -eq 2) { '#' })m`n")
        for ([int] $b = 0; $b -lt $bars; $b += 4) { [int] $n = [Math]::Min(4, $bars - $b); $null = $out.Append("V: Vocal`n$('z16|' * $n)`nV: Ins`n$(-join $text[$b..($b + $n - 1)])`n") }
        return $out.ToString()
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
                    else { foreach ($d in 0, 2, 3, 5, 7, 8, 10) { [string] $x = [StemScore]::Sharps[($key + $d) % 12]; if ($key -eq 3 -and ($key + $d) % 12 -eq 5) { $x = '^E' }; if ($x -ceq "^$upper") { $sign = '^' } } }
                    [int] $midi = 60 + 12 * $octave + [Array]::IndexOf([StemScore]::Sharps, $upper) - $lift; if ($sign -ceq '^') { $midi++ }
                    if ($tied) { $notes[$notes.Count - 1].Length += $length } else { $notes.Add([StemNote]::new($midi, $at, $length)) }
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

    # a plain bass: eight overtones, a quick start and a slow fade
    static [float[]] Play([System.Collections.Generic.List[StemNote]] $notes, [StemGrid] $grid, [int] $rate, [double] $from, [double] $seconds) {
        [float[]] $out = [float[]]::new([int]($seconds * $rate)); [int] $n = $out.Length
        foreach ($note in $notes) {
            [int] $a = [int](($grid.At($note.From) - $from) * $rate); [int] $b = [int](($grid.At($note.From + $note.Length) - $from) * $rate); if ($b -le 0 -or $a -ge $n) { continue }
            [double] $f0 = 440 * [Math]::Pow(2, ($note.Midi - 69) / 12.0); [double] $attack = 0.006 * $rate; [double] $release = 0.02 * $rate
            for ([int] $h = 1; $h -le 8; $h++) {
                [double] $step = 2 * [Math]::PI * $f0 * $h / $rate; [double] $cs = [Math]::Cos($step); [double] $sn = [Math]::Sin($step); [double] $c = 1; [double] $s = 0; [double] $amp = 0.32 / [Math]::Pow($h, 0.9); [double] $fade = [Math]::Exp(-(0.4 + 0.5 * $h) / $rate)
                for ([int] $i = $a; $i -lt $b; $i++) {
                    if ($i -ge 0 -and $i -lt $n) { [double] $g = [Math]::Min(1.0, [Math]::Min(($i - $a) / $attack, ($b - $i) / $release)); $out[$i] = $out[$i] + $amp * $g * $s }
                    [double] $t = $c * $cs - $s * $sn; $s = $s * $cs + $c * $sn; $c = $t; $amp *= $fade
                }
            }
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

$clock = [Diagnostics.Stopwatch]::StartNew(); $marks = [System.Collections.Generic.List[string]]::new()
$drum = [StemSound]::Read((Resolve-Path $Drums).Path); $real = [StemSound]::Read((Resolve-Path $Bass).Path); $marks.Add("read files $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$grid = [StemGrid]::new($drum); $marks.Add("tempo $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$reader = [StemReader]::new($real); $raw = $reader.Join($reader.Hold($reader.Pitch())); $grid.FindOne($raw, $reader.Second()); $marks.Add("notes $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$first = $reader.Snap($raw, $grid); $grader = [StemGrader]::new($reader, $grid); $before = $grader.Tally($first); $marks.Add("grade $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$counts = [int[]]::new(2); $fixed = $grader.Fix($first, $counts); $marks.Add("fix $($clock.Elapsed.TotalSeconds.ToString('n1'))")
$text = [StemScore]::Write($fixed, $grid, $Lift); $back = [StemScore]::Read($text, $Lift)
'Tempo {0} BPM, {1:n1} times the pull of any unrelated tempo. First beat at {2:n3} s. Beat {3} of the first four is taken as the one; votes {4}' -f $grid.Tempo, $grid.Sure, $grid.Beat, ($grid.One + 1), (($grid.OneVotes | ForEach-Object { $_.ToString('p0') }) -join ' ')
Show-Grade 'First reading' $before
Show-Grade "After $($counts[1]) changes" $grader.Tally($back)
if ($back.Count -ne $fixed.Count) { Write-Warning "The ABC reads back as $($back.Count) notes, not $($fixed.Count)" }
'Wrong on purpose:'
Show-Grade '  a semitone up' $grader.Tally((Move-Score $back 1 0)); Show-Grade '  a semitone down' $grader.Tally((Move-Score $back -1 0))
Show-Grade '  an octave up' $grader.Tally((Move-Score $back 12 0)); Show-Grade '  an octave down' $grader.Tally((Move-Score $back -12 0))
Show-Grade '  a sixteenth late' $grader.Tally((Move-Score $back 0 1)); Show-Grade '  a beat late' $grader.Tally((Move-Score $back 0 4)); Show-Grade '  half as long' $grader.Tally((Move-Score $back 0 0 0.5))
if ($Abc) { [IO.File]::WriteAllText($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Abc), $text) }
if ($Clip) {
    $n = [int]($ClipSeconds * $real.Rate); $left = [float[]]::new($n); [Array]::Copy($real.Data, [int]($ClipStart * $real.Rate), $left, 0, [Math]::Min($n, $real.Data.Length - [int]($ClipStart * $real.Rate)))
    $right = [StemScore]::Play($back, $grid, $real.Rate, $ClipStart, $ClipSeconds); [StemScore]::Match($right, $left)
    [StemSound]::WriteStereo($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Clip), $left, $right, $real.Rate)
}
$marks.Add("all $($clock.Elapsed.TotalSeconds.ToString('n1'))"); "Seconds: $($marks -join ', ')"
