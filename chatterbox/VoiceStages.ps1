#requires -Version 7.7
# From a recording to a voice, for Chatterbox Turbo, on a PC's processor: what the text model and the mel stage need to know of a
# speaker. Compiled by PSC, on top of SpeechStages.ps1, whose matrices, norms and attention it uses. Written from the shapes and
# the order of steps of Chatterbox's own code (MIT) and of the parts that it takes from others; none of their text is here.
#
#   ChatterboxRecording   a wave file, other sample rates, the loudness, and the four kinds of mel
#   ChatterboxEar         a mel of 128 bands to speech tokens, 25 a second
#   ChatterboxPrint       a mel of 80 bands to the 192 numbers that the mel stage takes
#   ChatterboxSpeaker     a mel of 40 bands to the 256 numbers that the text model takes
#
# Tensors are rows (time) by channels, as in SpeechStages.ps1.

# The Fourier transform of a frame, for sizes made of twos, threes and fives.
class ChatterboxFourier {
    [int] $Points
    [int[]] $Factors
    [double[]] $Cos
    [double[]] $Sin
    [double[]] $Re
    [double[]] $Im
    [double[]] $Re2
    [double[]] $Im2

    static [ChatterboxFourier] Create([int] $size) {
        [ChatterboxFourier] $f = [ChatterboxFourier]::new()
        $f.Points = $size
        [int[]] $found = [int[]]::new(32)
        [int] $count = 0
        [int] $left = $size
        for ([int] $p = 2; $p -le 5; $p++) { while (($left % $p) -eq 0) { $found[$count] = $p; $count++; $left = [int]($left / $p) } }
        if ($left -ne 1) { throw [ArgumentException]::new('The size must be made of twos, threes and fives.') }
        $f.Factors = [int[]]::new($count)
        [Array]::Copy($found, 0, $f.Factors, 0, $count)
        $f.Cos = [double[]]::new($size)
        $f.Sin = [double[]]::new($size)
        for ([int] $i = 0; $i -lt $size; $i++) { [double] $a = [double]-2 * [Math]::PI * [double]$i / [double]$size; $f.Cos[$i] = [Math]::Cos($a); $f.Sin[$i] = [Math]::Sin($a) }
        $f.Re = [double[]]::new($size); $f.Im = [double[]]::new($size); $f.Re2 = [double[]]::new($size); $f.Im2 = [double[]]::new($size)
        return $f
    }

    # The power of each frequency of what stands in Re, from 0 to half the size. Im is taken as zero.
    [void] Power([double[]] $power) {
        [Array]::Clear($this.Im, 0, $this.Points)
        [double[]] $ar = $this.Re
        [double[]] $ai = $this.Im
        [double[]] $br = $this.Re2
        [double[]] $bi = $this.Im2
        [int] $n = $this.Points
        [int] $s = 1
        for ([int] $turn = 0; $turn -lt $this.Factors.Length; $turn++) {
            [int] $p = $this.Factors[$turn]
            [int] $m = [int]($n / $p)
            [int] $apart = [int]($this.Points / $p)
            for ([int] $k = 0; $k -lt $m; $k++) {
                for ([int] $u = 0; $u -lt $p; $u++) {
                    for ([int] $j = 0; $j -lt $s; $j++) {
                        [double] $x = 0
                        [double] $y = 0
                        for ([int] $v = 0; $v -lt $p; $v++) {
                            [int] $w = ((($u * $v) % $p) * $apart + $u * $k * $s) % $this.Points
                            [int] $from = $j + $s * ($k + $v * $m)
                            $x += $ar[$from] * $this.Cos[$w] - $ai[$from] * $this.Sin[$w]
                            $y += $ar[$from] * $this.Sin[$w] + $ai[$from] * $this.Cos[$w]
                        }
                        [int] $to = $j + $s * ($p * $k + $u)
                        $br[$to] = $x
                        $bi[$to] = $y
                    }
                }
            }
            [double[]] $swap = $ar; $ar = $br; $br = $swap
            $swap = $ai; $ai = $bi; $bi = $swap
            $n = $m
            $s = $s * $p
        }
        for ([int] $i = 0; $i -le [int]($this.Points / 2); $i++) { $power[$i] = $ar[$i] * $ar[$i] + $ai[$i] * $ai[$i] }
    }
}

class ChatterboxRecording {
    # A wave file's samples as one channel between -1 and 1. $rate[0] becomes the samples a second.
    static [float[]] Read([byte[]] $file, [int[]] $rate) {
        if ($file.Length -lt 44 -or [BitConverter]::ToUInt32($file, 0) -ne [uint]0x46464952 -or [BitConverter]::ToUInt32($file, 8) -ne [uint]0x45564157) { throw [System.IO.InvalidDataException]::new('This is not a wave file.') }
        [long] $at = 12
        [int] $kind = 0
        [int] $channels = 0
        [int] $bits = 0
        while ($at + 8 -le $file.Length) {
            [uint] $name = [BitConverter]::ToUInt32($file, [int]$at)
            [long] $size = [long][BitConverter]::ToUInt32($file, [int]$at + 4)
            $at += 8
            if ($name -eq [uint]0x20746D66) {
                $kind = [int][BitConverter]::ToUInt16($file, [int]$at)
                $channels = [int][BitConverter]::ToUInt16($file, [int]$at + 2)
                $rate[0] = [BitConverter]::ToInt32($file, [int]$at + 4)
                $bits = [int][BitConverter]::ToUInt16($file, [int]$at + 14)
                if ($kind -eq 65534 -and $size -ge 40) { $kind = [int][BitConverter]::ToUInt16($file, [int]$at + 24) }
            }
            if ($name -eq [uint]0x61746164) {
                # A recorder that never finished its file leaves a length that is too long.
                if ($at + $size -gt $file.Length) { $size = $file.Length - $at }
                [bool] $whole = ($kind -eq 1 -and ($bits -eq 8 -or $bits -eq 16 -or $bits -eq 24 -or $bits -eq 32))
                if ($channels -lt 1 -or (!$whole -and !($kind -eq 3 -and ($bits -eq 32 -or $bits -eq 64)))) { throw [System.IO.InvalidDataException]::new('Only plain wave files: 8, 16, 24 or 32 bits, or 32 or 64 bit floating point.') }
                [int] $wide = $bits -shr 3
                [int] $count = [int][Math]::Floor([double]$size / [double]($wide * $channels))
                [float[]] $x = [float[]]::new($count)
                for ([int] $i = 0; $i -lt $count; $i++) {
                    [float] $sum = 0
                    for ([int] $c = 0; $c -lt $channels; $c++) {
                        [int] $p = [int]$at + ($i * $channels + $c) * $wide
                        [float] $v = 0
                        if ($kind -eq 3 -and $bits -eq 32) { $v = [BitConverter]::ToSingle($file, $p) }
                        elseif ($kind -eq 3) { $v = [float][BitConverter]::ToDouble($file, $p) }
                        elseif ($bits -eq 16) { $v = [float]([float][BitConverter]::ToInt16($file, $p) / [float]32768) }
                        elseif ($bits -eq 24) { $v = [float]([float]([int][BitConverter]::ToUInt16($file, $p) + 65536 * ([int]$file[$p + 2] - 256 * ([int]$file[$p + 2] -shr 7))) / [float]8388608) }
                        elseif ($bits -eq 32) { $v = [float]([double][BitConverter]::ToInt32($file, $p) / [double]2147483648) }
                        else { $v = [float](([float][int]$file[$p] - [float]128) / [float]128) }
                        $sum = [float]($sum + $v)
                    }
                    $x[$i] = [float]($sum / [float]$channels)
                }
                return $x
            }
            $at += $size + ($size -band [long]1)
        }
        throw [System.IO.InvalidDataException]::new('The wave file holds no sound.')
    }

    static [double] Bessel([double] $x) {
        [double] $sum = 1
        [double] $term = 1
        for ([int] $k = 1; $k -lt 200; $k++) { $term = $term * ($x / [double](2 * $k)) * ($x / [double](2 * $k)); $sum += $term; if ($term -lt $sum * [double]1e-17) { break } }
        return $sum
    }

    # Another sample rate, by one long low-pass that keeps 91% of the band: the same curve as the resampler that Chatterbox
    # reads files with (soxr's high quality), measured from its answer to single samples.
    static [float[]] Resample([float[]] $x, [int] $from, [int] $to) {
        if ($from -eq $to) { return $x }
        [int] $a = $from
        [int] $b = $to
        while ($b -ne 0) { [int] $rest = $a % $b; $a = $b; $b = $rest }
        [int] $up = [int]($to / $a)
        [int] $down = [int]($from / $a)
        [double] $slow = [Math]::Max([double]1, [double]$from / [double]$to)
        [double] $edge = [double]0.95687182 / $slow
        [double] $reach = [double]96.83 * $slow
        [int] $half = [int][Math]::Ceiling($reach)
        [int] $taps = (2 * $half + 2 + 15) -band -16
        [double] $most = [ChatterboxRecording]::Bessel([double]13.04)
        [float[]] $curves = [float[]]::new($up * $taps)
        for ([int] $p = 0; $p -lt $up; $p++) {
            for ([int] $k = 0; $k -lt $taps; $k++) {
                [double] $t = [double]($k - $half) - [double]$p / [double]$up
                [double] $u = $t / $reach
                if ([Math]::Abs($u) -ge [double]1) { continue }
                [double] $z = [Math]::PI * $edge * $t
                [double] $h = 1
                if ([Math]::Abs($z) -gt [double]1e-12) { $h = [Math]::Sin($z) / $z }
                $curves[$p * $taps + $k] = [float]($edge * $h * [ChatterboxRecording]::Bessel([double]13.04 * [Math]::Sqrt([double]1 - $u * $u)) / $most)
            }
        }
        [float[]] $room = [float[]]::new($x.Length + 2 * $taps + $down)
        [Array]::Copy($x, 0, $room, $half, $x.Length)
        [int] $count = [int][Math]::Ceiling([double]$x.Length * ([double]$to / [double]$from))
        [float[]] $y = [float[]]::new($count)
        for ([int] $i = 0; $i -lt $count; $i++) {
            [long] $place = [long]$i * [long]$down
            [int] $p = [int]($place % [long]$up)
            [int] $n = [int](($place - [long]$p) / [long]$up)
            [int] $c = $p * $taps
            [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $k = 0; $k -lt $taps; $k += 16) { $sum = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($room, $n + $k), [System.Runtime.Intrinsics.Vector512]::Create($curves, $c + $k), $sum) }
            $y[$i] = [System.Runtime.Intrinsics.Vector512]::Sum($sum)
        }
        return $y
    }

    # From 24,000 samples a second to 16,000 by a short filter: what the mel stage's half of the voice is made from. It is not the
    # same as the long one, and Chatterbox uses both.
    static [float[]] Shorten([float[]] $x) {
        [float[]] $curves = [float[]]::new(46)
        for ([int] $p = 0; $p -lt 2; $p++) {
            for ([int] $k = 0; $k -lt 23; $k++) {
                [double] $t = [Math]::Max([double]-6, [Math]::Min([double]6, ([double]($k - 10) / [double]3 - [double]$p / [double]2) * [double]1.98))
                [double] $w = [Math]::Cos($t * [Math]::PI / [double]12)
                [double] $h = 1
                if ([Math]::Abs($t) -gt [double]1e-12) { $h = [Math]::Sin([Math]::PI * $t) / ([Math]::PI * $t) }
                $curves[23 * $p + $k] = [float]($h * $w * $w * [double]0.66)
            }
        }
        [float[]] $room = [float[]]::new($x.Length + 40)
        [Array]::Copy($x, 0, $room, 10, $x.Length)
        [int] $count = [int][Math]::Ceiling([double](2 * $x.Length) / [double]3)
        [float[]] $y = [float[]]::new($count)
        for ([int] $i = 0; $i -lt $count; $i++) {
            [int] $n = 3 * ($i -shr 1)
            [int] $c = 23 * ($i -band 1)
            [double] $sum = 0
            for ([int] $k = 0; $k -lt 23; $k++) { $sum += [double]$room[$n + $k] * [double]$curves[$c + $k] }
            $y[$i] = [float]$sum
        }
        return $y
    }

    # Two poles and two zeros, over the whole sound.
    static [float[]] Weigh([float[]] $x, [double] $b0, [double] $b1, [double] $b2, [double] $a0, [double] $a1, [double] $a2) {
        [float[]] $y = [float[]]::new($x.Length)
        [double] $one = 0
        [double] $two = 0
        for ([int] $i = 0; $i -lt $x.Length; $i++) {
            [double] $v = [double]$x[$i]
            [double] $o = $b0 / $a0 * $v + $one
            $one = $b1 / $a0 * $v - $a1 / $a0 * $o + $two
            $two = $b2 / $a0 * $v - $a2 / $a0 * $o
            $y[$i] = [float]$o
        }
        return $y
    }

    # The loudness of the whole recording in LUFS (ITU-R BS.1770-4), without its quiet parts.
    static [double] Loudness([float[]] $x, [int] $rate) {
        [double] $a = [Math]::Pow([double]10, [double]4 / [double]40)
        [double] $w = [double]2 * [Math]::PI * [double]1500 / [double]$rate
        [double] $c = [Math]::Cos($w)
        [double] $r = [double]2 * [Math]::Sqrt($a) * [Math]::Sin($w) / ([double]2 * [Math]::Sqrt([double]0.5))
        [float[]] $y = [ChatterboxRecording]::Weigh($x, $a * (($a + [double]1) + ($a - [double]1) * $c + $r), [double]-2 * $a * (($a - [double]1) + ($a + [double]1) * $c), $a * (($a + [double]1) + ($a - [double]1) * $c - $r), ($a + [double]1) - ($a - [double]1) * $c + $r, [double]2 * (($a - [double]1) - ($a + [double]1) * $c), ($a + [double]1) - ($a - [double]1) * $c - $r)
        $w = [double]2 * [Math]::PI * [double]38 / [double]$rate
        $c = [Math]::Cos($w)
        $r = [Math]::Sin($w)
        $y = [ChatterboxRecording]::Weigh($y, ([double]1 + $c) / [double]2, -([double]1 + $c), ([double]1 + $c) / [double]2, [double]1 + $r, [double]-2 * $c, [double]1 - $r)
        [int] $count = [int][Math]::Round(([double]$x.Length / [double]$rate - [double]0.4) / ([double]0.4 * [double]0.25)) + 1
        [double[]] $z = [double[]]::new($count)
        for ([int] $j = 0; $j -lt $count; $j++) {
            [int] $low = [int][Math]::Floor([double]0.4 * ([double]$j * [double]0.25) * [double]$rate)
            [int] $high = [Math]::Min($y.Length, [int][Math]::Floor([double]0.4 * ([double]$j * [double]0.25 + [double]1) * [double]$rate))
            [double] $sum = 0
            for ([int] $i = $low; $i -lt $high; $i++) { $sum += [double]$y[$i] * [double]$y[$i] }
            $z[$j] = $sum / ([double]0.4 * [double]$rate)
        }
        [double] $least = [Math]::Pow([double]10, ([double]-70 + [double]0.691) / [double]10)
        [double] $level = 0
        for ([int] $turn = 0; $turn -lt 2; $turn++) {
            [double] $total = 0
            [int] $kept = 0
            for ([int] $j = 0; $j -lt $count; $j++) { if ($z[$j] -ge $least) { $total += $z[$j]; $kept++ } }
            if ($kept -eq 0) { return [double]::NegativeInfinity }
            $level = $total / [double]$kept
            $least = [Math]::Max($least, $level / [double]10)
        }
        return [double]-0.691 + [double]10 * [Math]::Log10($level)
    }

    # Where the sound is, without the quiet at both ends: from and to. Quiet is 20 dB below the loudest frame.
    static [int[]] Trim([float[]] $x) {
        [int] $frames = 1 + [int][Math]::Floor([double]$x.Length / [double]512)
        [double[]] $power = [double[]]::new($frames)
        [double] $most = 1e-10
        for ([int] $f = 0; $f -lt $frames; $f++) {
            [double] $sum = 0
            for ([int] $i = [Math]::Max(0, 512 * $f - 1024); $i -lt [Math]::Min($x.Length, 512 * $f + 1024); $i++) { $sum += [double]$x[$i] * [double]$x[$i] }
            $power[$f] = [Math]::Max([double]1e-10, $sum / [double]2048)
            $most = [Math]::Max($most, $power[$f])
        }
        [int[]] $ends = [int[]]::new(2)
        [bool] $any = $false
        for ([int] $f = 0; $f -lt $frames; $f++) {
            if ($power[$f] -gt $most / [double]100) { if (!$any) { $ends[0] = 512 * $f; $any = $true }; $ends[1] = [Math]::Min($x.Length, 512 * ($f + 1)) }
        }
        return $ends
    }

    # Triangles that are even on the scale of pitch as heard, each with the same area: bands by frequencies.
    static [float[]] Bands([int] $rate, [int] $size, [int] $bands) {
        [double] $step = [Math]::Log([double]6.4) / [double]27
        [double] $end = [double]15 + [Math]::Log([double]8000 / [double]1000) / $step
        [double[]] $hz = [double[]]::new($bands + 2)
        for ([int] $i = 0; $i -lt $bands + 2; $i++) {
            [double] $m = $end * [double]$i / [double]($bands + 1)
            if ($m -lt [double]15) { $hz[$i] = $m * [double]200 / [double]3 } else { $hz[$i] = [double]1000 * [Math]::Exp($step * ($m - [double]15)) }
        }
        [int] $wide = [int]($size / 2) + 1
        [float[]] $y = [float[]]::new($bands * $wide)
        for ([int] $b = 0; $b -lt $bands; $b++) {
            for ([int] $i = 0; $i -lt $wide; $i++) {
                [double] $f = [double]$i * [double]$rate / [double]$size
                [double] $v = [Math]::Min(($f - $hz[$b]) / ($hz[$b + 1] - $hz[$b]), ($hz[$b + 2] - $f) / ($hz[$b + 2] - $hz[$b + 1]))
                if ($v -gt [double]0) { $y[$b * $wide + $i] = [float]($v * [double]2 / ($hz[$b + 2] - $hz[$b])) }
            }
        }
        return $y
    }

    # The sound with $n samples of its own mirror image at either end.
    static [float[]] Mirror([float[]] $x, [int] $n) {
        [float[]] $y = [float[]]::new($x.Length + 2 * $n)
        [Array]::Copy($x, 0, $y, $n, $x.Length)
        for ([int] $i = 1; $i -le $n; $i++) { $y[$n - $i] = $x[$i]; $y[$n + $x.Length - 1 + $i] = $x[$x.Length - 1 - $i] }
        return $y
    }

    # Frames by bands, from the power of each frequency, or, Level, from its size. $x has its ends already.
    static [double[]] Mel([float[]] $x, [int] $frames, [int] $size, [int] $hop, [float[]] $filters, [bool] $level) {
        [int] $wide = [int]($size / 2) + 1
        [int] $bands = [int]($filters.Length / $wide)
        [int[]] $low = [int[]]::new($bands)
        [int[]] $high = [int[]]::new($bands)
        for ([int] $b = 0; $b -lt $bands; $b++) {
            $low[$b] = $wide
            for ([int] $i = 0; $i -lt $wide; $i++) { if ($filters[$b * $wide + $i] -ne [float]0) { $low[$b] = [Math]::Min($low[$b], $i); $high[$b] = $i + 1 } }
        }
        [double[]] $window = [double[]]::new($size)
        for ([int] $i = 0; $i -lt $size; $i++) { $window[$i] = [double]0.5 - [double]0.5 * [Math]::Cos([double]2 * [Math]::PI * [double]$i / [double]$size) }
        [ChatterboxFourier] $f = [ChatterboxFourier]::Create($size)
        [double[]] $power = [double[]]::new($wide)
        [double[]] $y = [double[]]::new($frames * $bands)
        for ([int] $t = 0; $t -lt $frames; $t++) {
            for ([int] $i = 0; $i -lt $size; $i++) { $f.Re[$i] = [double]$x[$t * $hop + $i] * $window[$i] }
            $f.Power($power)
            if ($level) { for ([int] $i = 0; $i -lt $wide; $i++) { $power[$i] = [Math]::Sqrt($power[$i] + [double]1e-9) } }
            for ([int] $b = 0; $b -lt $bands; $b++) {
                [double] $sum = 0
                for ([int] $i = $low[$b]; $i -lt $high[$b]; $i++) { $sum += $power[$i] * [double]$filters[$b * $wide + $i] }
                $y[$t * $bands + $b] = $sum
            }
        }
        return $y
    }

    # For the text model's speaker: 40 bands of power, 100 frames a second.
    static [float[]] SpeakerMel([float[]] $x) {
        [double[]] $m = [ChatterboxRecording]::Mel([ChatterboxRecording]::Mirror($x, 200), 1 + [int][Math]::Floor([double]$x.Length / [double]160), 400, 160, [ChatterboxRecording]::Bands(16000, 400, 40), $false)
        [float[]] $y = [float[]]::new($m.Length)
        for ([int] $i = 0; $i -lt $m.Length; $i++) { $y[$i] = [float]$m[$i] }
        return $y
    }

    # For the speech tokens: 128 bands, 100 frames a second, the logarithm no more than 8 below the greatest.
    static [float[]] EarMel([float[]] $x, [float[]] $filters) {
        [double[]] $m = [ChatterboxRecording]::Mel([ChatterboxRecording]::Mirror($x, 200), [int][Math]::Floor([double]$x.Length / [double]160), 400, 160, $filters, $false)
        [double] $most = [double]::NegativeInfinity
        for ([int] $i = 0; $i -lt $m.Length; $i++) { $m[$i] = [Math]::Log10([Math]::Max([double]1e-10, $m[$i])); $most = [Math]::Max($most, $m[$i]) }
        [float[]] $y = [float[]]::new($m.Length)
        for ([int] $i = 0; $i -lt $m.Length; $i++) { $y[$i] = [float](([Math]::Max($m[$i], $most - [double]8) + [double]4) / [double]4) }
        return $y
    }

    # The mel itself, as the vocoder takes it: 80 bands, 50 frames a second, natural logarithm.
    static [float[]] VoiceMel([float[]] $x) {
        [double[]] $m = [ChatterboxRecording]::Mel([ChatterboxRecording]::Mirror($x, 720), [int][Math]::Floor([double]$x.Length / [double]480), 1920, 480, [ChatterboxRecording]::Bands(24000, 1920, 80), $true)
        [float[]] $y = [float[]]::new($m.Length)
        for ([int] $i = 0; $i -lt $m.Length; $i++) { $y[$i] = [float][Math]::Log([Math]::Max([double]1e-5, $m[$i])) }
        return $y
    }

    # For the voice print: 80 bands on another scale (Kaldi's), each less its own mean.
    static [float[]] PrintMel([float[]] $x) {
        [int] $frames = 1 + [int][Math]::Floor([double]($x.Length - 400) / [double]160)
        [double] $low = [double]1127 * [Math]::Log([double]1 + [double]20 / [double]700)
        [double] $apart = ([double]1127 * [Math]::Log([double]1 + [double]8000 / [double]700) - $low) / [double]81
        [double[]] $filters = [double[]]::new(80 * 257)
        for ([int] $b = 0; $b -lt 80; $b++) {
            for ([int] $i = 0; $i -lt 256; $i++) {
                [double] $m = ([double]1127 * [Math]::Log([double]1 + [double]31.25 * [double]$i / [double]700) - $low) / $apart - [double]$b
                $filters[$b * 257 + $i] = [Math]::Max([double]0, [Math]::Min($m, [double]2 - $m))
            }
        }
        [double[]] $window = [double[]]::new(400)
        for ([int] $i = 0; $i -lt 400; $i++) { $window[$i] = [Math]::Pow([double]0.5 - [double]0.5 * [Math]::Cos([double]2 * [Math]::PI * [double]$i / [double]399), [double]0.85) }
        [ChatterboxFourier] $f = [ChatterboxFourier]::Create(512)
        [double[]] $power = [double[]]::new(257)
        [double[]] $y = [double[]]::new(80 * $frames)
        for ([int] $t = 0; $t -lt $frames; $t++) {
            [double] $mean = 0
            for ([int] $i = 0; $i -lt 400; $i++) { $mean += [double]$x[160 * $t + $i] }
            $mean = $mean / [double]400
            [double] $before = [double]$x[160 * $t] - $mean
            for ([int] $i = 0; $i -lt 400; $i++) { [double] $v = [double]$x[160 * $t + $i] - $mean; $f.Re[$i] = ($v - [double]0.97 * $before) * $window[$i]; $before = $v }
            for ([int] $i = 400; $i -lt 512; $i++) { $f.Re[$i] = [double]0 }
            $f.Power($power)
            for ([int] $b = 0; $b -lt 80; $b++) {
                [double] $sum = 0
                for ([int] $i = 0; $i -lt 256; $i++) { $sum += $power[$i] * $filters[$b * 257 + $i] }
                $y[80 * $t + $b] = [Math]::Log([Math]::Max([double]1.1920928955078125e-07, $sum))
            }
        }
        [float[]] $out = [float[]]::new(80 * $frames)
        for ([int] $b = 0; $b -lt 80; $b++) {
            [double] $mean = 0
            for ([int] $t = 0; $t -lt $frames; $t++) { $mean += $y[80 * $t + $b] }
            $mean = $mean / [double]$frames
            for ([int] $t = 0; $t -lt $frames; $t++) { $out[80 * $t + $b] = [float]($y[80 * $t + $b] - $mean) }
        }
        return $out
    }
}

# A mel of 128 bands to speech tokens: two convolutions that halve the rows, 6 layers of 1,280 channels and 20 heads that look both
# ways, and 8 numbers of three steps each, which make a token below 6,561. Share does twelve rows of one step; the starter runs
# them side by side and waits for all before the next step.
class ChatterboxEar {
    [ChatterboxMatrix] $EnterOne
    [ChatterboxMatrix] $EnterTwo
    [ChatterboxMatrix[]] $Query
    [ChatterboxMatrix[]] $Key
    [ChatterboxMatrix[]] $Value
    [ChatterboxMatrix[]] $Join
    [ChatterboxMatrix[]] $Widen
    [ChatterboxMatrix[]] $Narrow
    [float[][]] $Memory              # 1,280 channels by 31 rows of the values around each
    [float[][]] $NormOne
    [float[][]] $NormTwo
    [ChatterboxMatrix] $Down
    [float[]] $Filters               # 128 bands by 201 frequencies

    [int[]] $Tokens
    [bool] $Keep                     # for checks
    [float[][]] $Kept                # each layer's rows, then the 8 numbers

    [int] $Step
    [int] $Layer
    [int] $Rows
    [float[]] $MelRows
    [float[]] $First
    [float[]] $Field
    [float[]] $Normed
    [float[]] $Queries
    [float[]] $KeyRows
    [float[]] $ValueRows
    [float[]] $Keys                  # head by head
    [float[]] $Values
    [float[]] $Mixed
    [float[]] $Added
    [float[]] $Wide
    [float[]] $Eight
    [float[]] $Cos
    [float[]] $Sin
    [double[]] $Bell

    [void] Ready([float[]] $mel) {
        [int] $frames = [int]($mel.Length / 128)
        $this.MelRows = [float[]]::new(128 * ($frames + 3))
        [Array]::Copy($mel, 0, $this.MelRows, 128, $mel.Length)
        [int] $half = (($frames - 1) -shr 1) + 1
        $this.First = [float[]]::new(1280 * ($half + 3))
        $this.Rows = (($half - 1) -shr 1) + 1
        [int] $n = $this.Rows
        $this.Field = [float[]]::new(1280 * $n); $this.Normed = [float[]]::new(1280 * $n); $this.Queries = [float[]]::new(1280 * $n); $this.KeyRows = [float[]]::new(1280 * $n)
        $this.ValueRows = [float[]]::new(1280 * $n); $this.Keys = [float[]]::new(1280 * $n); $this.Values = [float[]]::new(1280 * $n); $this.Mixed = [float[]]::new(1280 * $n)
        $this.Added = [float[]]::new(1280 * $n); $this.Wide = [float[]]::new(5120 * $n); $this.Eight = [float[]]::new(32 * $n); $this.Tokens = [int[]]::new($n)
        $this.Bell = [ChatterboxMath]::BellTable()
        $this.Cos = [float[]]::new(32 * $n); $this.Sin = [float[]]::new(32 * $n)
        for ([int] $r = 0; $r -lt $n; $r++) {
            for ([int] $i = 0; $i -lt 32; $i++) { [double] $a = [double]$r / [Math]::Pow([double]10000, [double]$i / [double]32); $this.Cos[32 * $r + $i] = [float][Math]::Cos($a); $this.Sin[32 * $r + $i] = [float][Math]::Sin($a) }
        }
        $this.Kept = [float[][]]::new(7)
        $this.Step = 0
        $this.Layer = 0
    }

    # How many shares the step has.
    [int] Shares() {
        [int] $n = $this.Rows
        if ($this.Step -eq 0) { $n = [int]($this.First.Length / 1280) - 3 }
        return [int][Math]::Ceiling([double]$n / [double]12)
    }

    # On to the next step. False when the tokens are there.
    [bool] Next() {
        if ($this.Step -eq 4) { if ($this.Keep) { $this.Kept[$this.Layer] = [float[]]$this.Field.Clone() }; $this.Layer++; if ($this.Layer -lt $this.Query.Length) { $this.Step = 2; return $true } }
        $this.Step++
        return $this.Step -lt 6
    }

    # The place of each row, turned into its queries and keys.
    [void] Turn([float[]] $x, [int] $r) {
        for ([int] $h = 0; $h -lt 20; $h++) {
            [int] $at = 1280 * $r + 64 * $h
            for ([int] $i = 0; $i -lt 32; $i++) {
                [float] $a = $x[$at + $i]
                [float] $b = $x[$at + 32 + $i]
                [float] $c = $this.Cos[32 * $r + $i]
                [float] $s = $this.Sin[32 * $r + $i]
                $x[$at + $i] = [float]($a * $c - $b * $s)
                $x[$at + 32 + $i] = [float]($b * $c + $a * $s)
            }
        }
    }

    [void] Share([int] $n) {
        [int] $l = $this.Layer
        [int] $low = 12 * $n
        [int] $all = $this.Rows
        if ($this.Step -eq 0) { $all = [int]($this.First.Length / 1280) - 3 }
        [int] $high = [Math]::Min($all, $low + 12)
        [int] $count = $high - $low
        [int] $at = 1280 * $low
        if ($this.Step -eq 0) {
            [ChatterboxMath]::Times($this.MelRows, 256 * $low, 256, $count, $this.EnterOne, $this.First, 1280 + $at, 0, 40)
            [ChatterboxMath]::Gelu($this.First, 1280 + $at, 1280 * $count, $this.Bell)
        }
        elseif ($this.Step -eq 1) {
            [ChatterboxMath]::Times($this.First, 2560 * $low, 2560, $count, $this.EnterTwo, $this.Field, $at, 0, 40)
            [ChatterboxMath]::Gelu($this.Field, $at, 1280 * $count, $this.Bell)
        }
        elseif ($this.Step -eq 2) {
            [ChatterboxMath]::Norm($this.Field, $at, $count, 1280, $this.NormOne[$l], [double]1e-5, $this.Normed, $at)
            [ChatterboxMath]::Times($this.Normed, $at, 1280, $count, $this.Query[$l], $this.Queries, $at, 0, 40)
            [ChatterboxMath]::Times($this.Normed, $at, 1280, $count, $this.Key[$l], $this.KeyRows, $at, 0, 40)
            [ChatterboxMath]::Times($this.Normed, $at, 1280, $count, $this.Value[$l], $this.ValueRows, $at, 0, 40)
            for ([int] $r = $low; $r -lt $high; $r++) {
                $this.Turn($this.Queries, $r)
                $this.Turn($this.KeyRows, $r)
                for ([int] $h = 0; $h -lt 20; $h++) {
                    [Array]::Copy($this.KeyRows, 1280 * $r + 64 * $h, $this.Keys, 64 * ($h * $all + $r), 64)
                    [Array]::Copy($this.ValueRows, 1280 * $r + 64 * $h, $this.Values, 64 * ($h * $all + $r), 64)
                }
            }
        }
        elseif ($this.Step -eq 3) {
            [float[]] $scores = [float[]]::new($all + 16)
            for ([int] $r = $low; $r -lt $high; $r++) {
                for ([int] $h = 0; $h -lt 20; $h++) {
                    [Array]::Clear($scores, 0, $all)
                    [ChatterboxMath]::Dots($this.Queries, 1280 * $r + 64 * $h, $this.Keys, 64 * $h * $all, $all, $scores)
                    [ChatterboxMath]::Softmax($scores, $all, [float]0.125)
                    [ChatterboxMath]::Gather($scores, $this.Values, 64 * $h * $all, $all, $this.Mixed, 1280 * $r + 64 * $h)
                }
            }
            [ChatterboxMath]::Times($this.Mixed, $at, 1280, $count, $this.Join[$l], $this.Added, $at, 0, 40)
            [ChatterboxMath]::Add($this.Added, $at, $this.Field, $at, 1280 * $count)
            [ChatterboxMath]::Add($this.ValueRows, $at, $this.Field, $at, 1280 * $count)
            # Each channel also hears its own values of the 15 rows before and after.
            [float[]] $m = $this.Memory[$l]
            for ([int] $r = $low; $r -lt $high; $r++) {
                for ([int] $c = 0; $c -lt 1280; $c += 16) {
                    [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512]::Create($this.Field, 1280 * $r + $c)
                    for ([int] $k = [Math]::Max(0, 15 - $r); $k -lt [Math]::Min(31, $all + 15 - $r); $k++) {
                        $sum = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($this.ValueRows, 1280 * ($r + $k - 15) + $c), [System.Runtime.Intrinsics.Vector512]::Create($m, 1280 * $k + $c), $sum)
                    }
                    [System.Runtime.Intrinsics.Vector512]::CopyTo($sum, $this.Field, 1280 * $r + $c)
                }
            }
        }
        elseif ($this.Step -eq 4) {
            [ChatterboxMath]::Norm($this.Field, $at, $count, 1280, $this.NormTwo[$l], [double]1e-5, $this.Normed, $at)
            [ChatterboxMath]::Times($this.Normed, $at, 1280, $count, $this.Widen[$l], $this.Wide, 4 * $at, 0, 160)
            [ChatterboxMath]::Gelu($this.Wide, 4 * $at, 5120 * $count, $this.Bell)
            [ChatterboxMath]::Times($this.Wide, 4 * $at, 5120, $count, $this.Narrow[$l], $this.Added, $at, 0, 40)
            [ChatterboxMath]::Add($this.Added, $at, $this.Field, $at, 1280 * $count)
        }
        else {
            [ChatterboxMath]::Times($this.Field, $at, 1280, $count, $this.Down, $this.Eight, 32 * $low, 0, 1)
            for ([int] $r = $low; $r -lt $high; $r++) {
                [int] $token = 0
                for ([int] $i = 7; $i -ge 0; $i--) { $token = 3 * $token + 1 + [int][Math]::Round([Math]::Tanh([double]$this.Eight[32 * $r + $i]) * [double]0.999) }
                $this.Tokens[$r] = $token
            }
        }
    }
}

# One layer of the voice print's second half: what it heard so far, through 128 channels, to 32 new ones.
class ChatterboxHearing {
    [float[]] $NormOne               # gains, then offsets
    [ChatterboxMatrix] $Narrow
    [float[]] $NormTwo
    [ChatterboxMatrix] $Local
    [ChatterboxMatrix] $AskOne
    [ChatterboxMatrix] $AskTwo
}

# A mel of 80 bands to a voice print: 13 convolutions over time and pitch, then 52 layers over time that each see all before them,
# then the mean and the spread of each channel over the whole recording.
class ChatterboxPrint {
    [ChatterboxMatrix[]] $Plane      # the way in, two for each of four blocks, the way out
    [float[][]] $PlaneNorm
    [ChatterboxMatrix[]] $Past       # the way past the first and the third block
    [float[][]] $PastNorm
    [ChatterboxMatrix] $Enter
    [float[]] $EnterNorm
    [ChatterboxHearing[]] $Layers
    [float[][]] $HalfNorm
    [ChatterboxMatrix[]] $Half
    [float[]] $LastNorm
    [ChatterboxMatrix] $Out
    [float[]] $OutNorm

    [float[]] $Answer
    [bool] $Keep                     # for checks
    [float[][]] $Kept                # after the planes, the way in, each half, and the mean and spread

    # A gain and an offset for each channel, and nothing below zero if $above.
    static [void] Level([float[]] $x, [int] $at, [int] $step, [int] $rows, [int] $channels, [float[]] $numbers, [bool] $above, [float[]] $y, [int] $wide) {
        for ([int] $r = 0; $r -lt $rows; $r++) {
            for ([int] $c = 0; $c -lt $channels; $c++) {
                [float] $v = [float]($x[$at + $r * $step + $c] * $numbers[$c] + $numbers[$channels + $c])
                if ($above -and $v -lt [float]0) { $v = [float]0 }
                $y[$r * $wide + $c] = $v
            }
        }
    }

    # Three frames by three bands to 32 channels, every $stride-th band. The matrix takes frame by frame, band by band.
    static [float[]] Over([float[]] $x, [int] $frames, [int] $bands, [int] $channels, [int] $stride, [ChatterboxMatrix] $m) {
        [int] $many = [int][Math]::Ceiling([double]$bands / [double]$stride)
        [float[]] $y = [float[]]::new($frames * $many * 32)
        [float[]] $near = [float[]]::new($many * 9 * $channels)
        for ([int] $t = 0; $t -lt $frames; $t++) {
            [Array]::Clear($near, 0, $near.Length)
            for ([int] $b = 0; $b -lt $many; $b++) {
                [int] $low = [Math]::Max(0, $stride * $b - 1)
                [int] $high = [Math]::Min($bands, $stride * $b + 2)
                for ([int] $d = 0; $d -lt 3; $d++) {
                    [int] $s = $t + $d - 1
                    if ($s -lt 0 -or $s -ge $frames) { continue }
                    [Array]::Copy($x, ($s * $bands + $low) * $channels, $near, ($b * 9 + 3 * $d + $low - $stride * $b + 1) * $channels, ($high - $low) * $channels)
                }
            }
            [ChatterboxMath]::Times($near, 0, 9 * $channels, $many, $m, $y, $t * $many * 32, 0, 1)
        }
        return $y
    }

    [void] Run([float[]] $mel) {
        [int] $frames = [int]($mel.Length / 80)
        $this.Kept = [float[][]]::new(6)
        [float[]] $x = [ChatterboxPrint]::Over($mel, $frames, 80, 1, 1, $this.Plane[0])
        [ChatterboxPrint]::Level($x, 0, 32, 80 * $frames, 32, $this.PlaneNorm[0], $true, $x, 32)
        [int] $bands = 80
        for ([int] $b = 0; $b -lt 4; $b++) {
            [int] $stride = 2 - ($b -band 1)
            [int] $next = [int]($bands / $stride)
            [float[]] $y = [ChatterboxPrint]::Over($x, $frames, $bands, 32, $stride, $this.Plane[2 * $b + 1])
            [ChatterboxPrint]::Level($y, 0, 32, $next * $frames, 32, $this.PlaneNorm[2 * $b + 1], $true, $y, 32)
            $y = [ChatterboxPrint]::Over($y, $frames, $next, 32, 1, $this.Plane[2 * $b + 2])
            [ChatterboxPrint]::Level($y, 0, 32, $next * $frames, 32, $this.PlaneNorm[2 * $b + 2], $false, $y, 32)
            if ($stride -eq 2) {
                [float[]] $z = [float[]]::new(32 * $next * $frames)
                [ChatterboxMath]::Times($x, 0, 64, $next * $frames, $this.Past[$b -shr 1], $z, 0, 0, 1)
                [ChatterboxPrint]::Level($z, 0, 32, $next * $frames, 32, $this.PastNorm[$b -shr 1], $false, $z, 32)
                $x = $z
            }
            for ([int] $i = 0; $i -lt $y.Length; $i++) { $y[$i] = [MathF]::Max([float]0, [float]($y[$i] + $x[$i])) }
            $x = $y
            $bands = $next
        }
        $x = [ChatterboxPrint]::Over($x, $frames, 20, 32, 2, $this.Plane[9])
        [ChatterboxPrint]::Level($x, 0, 32, 10 * $frames, 32, $this.PlaneNorm[9], $true, $x, 32)

        # From here on time alone: channel by channel, each with its ten bands.
        [float[]] $flat = [float[]]::new(320 * ($frames + 5))
        for ([int] $t = 0; $t -lt $frames; $t++) { for ([int] $b = 0; $b -lt 10; $b++) { for ([int] $c = 0; $c -lt 32; $c++) { $flat[320 * ($t + 2) + 10 * $c + $b] = $x[32 * (10 * $t + $b) + $c] } } }
        [int] $rows = (($frames - 1) -shr 1) + 1
        [float[]] $all = [float[]]::new(1024 * $rows)
        [float[]] $made = [float[]]::new(512 * $rows)
        [ChatterboxMath]::Times($flat, 0, 640, $rows, $this.Enter, $made, 0, 0, 4)
        [ChatterboxPrint]::Level($made, 0, 128, $rows, 128, $this.EnterNorm, $true, $all, 1024)
        if ($this.Keep) { $this.Kept[0] = [float[]]::new(320 * $frames); [Array]::Copy($flat, 640, $this.Kept[0], 0, 320 * $frames); $this.Kept[1] = [ChatterboxPrint]::Rows($all, $rows, 128) }
        [int] $channels = 128
        [int] $n = 0
        for ([int] $block = 0; $block -lt 3; $block++) {
            [int] $gap = 2
            [int] $more = 16
            if ($block -eq 0) { $gap = 1; $more = 12 }
            if ($block -eq 1) { $more = 24 }
            for ([int] $k = 0; $k -lt $more; $k++) { $this.Hear($this.Layers[$n], $all, $rows, $channels, $gap); $channels += 32; $n++ }
            [float[]] $normed = [float[]]::new($channels * $rows)
            [ChatterboxPrint]::Level($all, 0, 1024, $rows, $channels, $this.HalfNorm[$block], $true, $normed, $channels)
            [ChatterboxMatrix] $m = $this.Half[$block]
            [ChatterboxMath]::Times($normed, 0, $channels, $rows, $m, $made, 0, 0, $m.Wide -shr 5)
            $channels = $m.Outputs
            for ([int] $r = 0; $r -lt $rows; $r++) { [Array]::Copy($made, $channels * $r, $all, 1024 * $r, $channels) }
            if ($this.Keep) { $this.Kept[2 + $block] = [ChatterboxPrint]::Rows($all, $rows, $channels) }
        }
        [float[]] $last = [float[]]::new(512 * $rows)
        [ChatterboxPrint]::Level($all, 0, 1024, $rows, 512, $this.LastNorm, $true, $last, 512)
        [float[]] $both = [float[]]::new(1024)
        for ([int] $c = 0; $c -lt 512; $c++) {
            [double] $mean = 0
            for ([int] $r = 0; $r -lt $rows; $r++) { $mean += [double]$last[512 * $r + $c] }
            $mean = $mean / [double]$rows
            [double] $sum = 0
            for ([int] $r = 0; $r -lt $rows; $r++) { [double] $d = [double]$last[512 * $r + $c] - $mean; $sum += $d * $d }
            $both[$c] = [float]$mean
            $both[512 + $c] = [float][Math]::Sqrt($sum / [double]($rows - 1))
        }
        $this.Kept[5] = $both
        [float[]] $made2 = [float[]]::new(192)
        [ChatterboxMath]::Times($both, 0, 1024, 1, $this.Out, $made2, 0, 0, 6)
        $this.Answer = [float[]]::new(192)
        [ChatterboxPrint]::Level($made2, 0, 192, 1, 192, $this.OutNorm, $false, $this.Answer, 192)
    }

    static [float[]] Rows([float[]] $x, [int] $rows, [int] $channels) {
        [float[]] $y = [float[]]::new($rows * $channels)
        for ([int] $r = 0; $r -lt $rows; $r++) { [Array]::Copy($x, 1024 * $r, $y, $channels * $r, $channels) }
        return $y
    }

    # 32 new channels behind the $channels that are there. How much of each is let through follows from the mean of the whole
    # recording and from that of the 100 rows around.
    [void] Hear([ChatterboxHearing] $l, [float[]] $all, [int] $rows, [int] $channels, [int] $gap) {
        [float[]] $a = [float[]]::new($channels * $rows)
        [ChatterboxPrint]::Level($all, 0, 1024, $rows, $channels, $l.NormOne, $true, $a, $channels)
        [float[]] $b = [float[]]::new(128 * $rows)
        [ChatterboxMath]::Times($a, 0, $channels, $rows, $l.Narrow, $b, 0, 0, 4)
        [ChatterboxPrint]::Level($b, 0, 128, $rows, 128, $l.NormTwo, $true, $b, 128)
        [float[]] $near = [float[]]::new(384 * $rows)
        [double[]] $mean = [double[]]::new(128)
        for ([int] $r = 0; $r -lt $rows; $r++) {
            if ($r -ge $gap) { [Array]::Copy($b, 128 * ($r - $gap), $near, 384 * $r, 128) }
            [Array]::Copy($b, 128 * $r, $near, 384 * $r + 128, 128)
            if ($r + $gap -lt $rows) { [Array]::Copy($b, 128 * ($r + $gap), $near, 384 * $r + 256, 128) }
            for ([int] $c = 0; $c -lt 128; $c++) { $mean[$c] = $mean[$c] + [double]$b[128 * $r + $c] / [double]$rows }
        }
        [float[]] $new = [float[]]::new(32 * $rows)
        [ChatterboxMath]::Times($near, 0, 384, $rows, $l.Local, $new, 0, 0, 1)
        [float[]] $ask = [float[]]::new(128)
        [float[]] $two = [float[]]::new(64)
        [float[]] $let = [float[]]::new(32)
        for ([int] $low = 0; $low -lt $rows; $low += 100) {
            [int] $high = [Math]::Min($rows, $low + 100)
            for ([int] $c = 0; $c -lt 128; $c++) {
                [double] $sum = 0
                for ([int] $r = $low; $r -lt $high; $r++) { $sum += [double]$b[128 * $r + $c] }
                $ask[$c] = [float]($mean[$c] + $sum / [double]($high - $low))
            }
            [ChatterboxMath]::Times($ask, 0, 128, 1, $l.AskOne, $two, 0, 0, 2)
            for ([int] $c = 0; $c -lt 64; $c++) { $two[$c] = [MathF]::Max([float]0, $two[$c]) }
            [ChatterboxMath]::Times($two, 0, 64, 1, $l.AskTwo, $let, 0, 0, 1)
            for ([int] $c = 0; $c -lt 32; $c++) { $let[$c] = [float]([double]1 / ([double]1 + [Math]::Exp(-[double]$let[$c]))) }
            for ([int] $r = $low; $r -lt $high; $r++) { for ([int] $c = 0; $c -lt 32; $c++) { $all[1024 * $r + $channels + $c] = [float]($new[32 * $r + $c] * $let[$c]) } }
        }
    }
}

# A mel of 40 bands to the text model's speaker: three layers that remember (LSTM, 256 cells) over pieces of 1.6 s, every 0.77 s.
# Share does one piece; End takes the mean of all.
class ChatterboxSpeaker {
    [ChatterboxMatrix[]] $Layers     # a row and what the cells said before, to the four gates of each cell
    [ChatterboxMatrix] $Out

    [float[]] $Heard
    [int] $Pieces
    [float[]] $Each                  # 256 numbers for each piece
    [float[]] $Answer

    [void] Ready([float[]] $mel) {
        [int] $over = [Math]::Max([int]($mel.Length / 40) - 160 + 77, 0)
        [int] $rest = $over % 77
        $this.Pieces = [int](($over - $rest) / 77)
        # The last piece counts if at least 80% of it is there; what is missing is silence.
        if ($this.Pieces -eq 0 -or [double]($rest + 83) / [double]160 -ge [double]0.8) { $this.Pieces++ }
        [int] $rows = 160 + 77 * ($this.Pieces - 1)
        $this.Heard = [float[]]::new(40 * $rows)
        [Array]::Copy($mel, 0, $this.Heard, 0, [Math]::Min($mel.Length, 40 * $rows))
        $this.Each = [float[]]::new(256 * $this.Pieces)
    }

    [void] Share([int] $n) {
        [float[]] $x = [float[]]::new(40 * 160)
        [Array]::Copy($this.Heard, 40 * 77 * $n, $x, 0, 40 * 160)
        [int] $wide = 40
        [float[]] $gates = [float[]]::new(1024)
        [float[]] $said = [float[]]::new(256)
        for ([int] $l = 0; $l -lt 3; $l++) {
            [float[]] $y = [float[]]::new(256 * 160)
            [float[]] $row = [float[]]::new($wide + 256)
            [float[]] $cell = [float[]]::new(256)
            $said = [float[]]::new(256)
            for ([int] $t = 0; $t -lt 160; $t++) {
                [Array]::Copy($x, $wide * $t, $row, 0, $wide)
                [Array]::Copy($said, 0, $row, $wide, 256)
                [ChatterboxMath]::Times($row, 0, $wide + 256, 1, $this.Layers[$l], $gates, 0, 0, 32)
                for ([int] $c = 0; $c -lt 256; $c++) {
                    [float] $in = [float]([float]1 / ([float]1 + [MathF]::Exp(-$gates[$c])))
                    [float] $keep = [float]([float]1 / ([float]1 + [MathF]::Exp(-$gates[256 + $c])))
                    [float] $out1 = [float]([float]1 / ([float]1 + [MathF]::Exp(-$gates[768 + $c])))
                    $cell[$c] = [float]($keep * $cell[$c] + $in * [MathF]::Tanh($gates[512 + $c]))
                    $said[$c] = [float]($out1 * [MathF]::Tanh($cell[$c]))
                }
                [Array]::Copy($said, 0, $y, 256 * $t, 256)
            }
            $x = $y
            $wide = 256
        }
        [float[]] $made = [float[]]::new(256)
        [ChatterboxMath]::Times($said, 0, 256, 1, $this.Out, $made, 0, 0, 8)
        for ([int] $c = 0; $c -lt 256; $c++) { $made[$c] = [MathF]::Max([float]0, $made[$c]) }
        [ChatterboxSpeaker]::Unit($made, $this.Each, 256 * $n)
    }

    static [void] Unit([float[]] $x, [float[]] $y, [int] $to) {
        [double] $size = 0
        for ([int] $c = 0; $c -lt 256; $c++) { $size += [double]$x[$c] * [double]$x[$c] }
        $size = [Math]::Sqrt($size)
        for ([int] $c = 0; $c -lt 256; $c++) { $y[$to + $c] = [float]([double]$x[$c] / $size) }
    }

    [void] End() {
        [float[]] $mean = [float[]]::new(256)
        for ([int] $c = 0; $c -lt 256; $c++) {
            [double] $sum = 0
            for ([int] $n = 0; $n -lt $this.Pieces; $n++) { $sum += [double]$this.Each[256 * $n + $c] }
            $mean[$c] = [float]($sum / [double]$this.Pieces)
        }
        $this.Answer = [float[]]::new(256)
        [ChatterboxSpeaker]::Unit($mean, $this.Answer, 0)
    }
}
