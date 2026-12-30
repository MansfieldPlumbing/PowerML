#requires -Version 7.7
# Chatterbox's vocoder on a PC's processor: a mel of 80 bands at 50 frames a second to sound at 24,000 samples a second. Compiled by
# PSC, on top of Kernels.ps1. It is the same family of generator as Kokoro's, with other sizes. Written from the shapes and the order
# of steps of Chatterbox's own code (MIT); none of its text is here.
#
# Every tensor is rows (time) by channels, with 32 blank rows in front and behind: what a convolution finds outside the sound. Threads
# run the same steps side by side, each on its own stretch of time, and wait for each other where one needs its neighbour's rows.

# Three pairs of convolutions, each pair with its Snakes and a way past; the first of a pair takes frames that lie 1, 3 and 5 apart.
class ChatterboxTube {
    [int] $Taps
    [ChatterboxMatrix[]] $One
    [ChatterboxMatrix[]] $Two
    [float[][]] $RateOne
    [float[][]] $RateTwo
    [float[][]] $TurnOne             # one over the rates
    [float[][]] $TurnTwo
}

class ChatterboxVocoder {
    [int] $Threads
    [ChatterboxGate] $Gate
    [ChatterboxMatrix[]] $Pitch      # five convolutions over three frames
    [float[]] $PitchEnd              # 512 weights and an offset
    [float[]] $Mix                   # nine harmonics' weights and an offset
    [ChatterboxMatrix] $Front
    [ChatterboxMatrix[]] $Down       # the source to each step's rate
    [ChatterboxTube[]] $DownTubes
    [ChatterboxMatrix[][]] $Up       # each step up, one matrix for each place between two frames
    [int[]] $Taps                    # of each step up
    [ChatterboxTube[]] $Tubes        # three for each step
    [ChatterboxMatrix] $Leave

    [float[]] $Mel                   # frames by 80, natural logarithm
    [float[]] $Hertz                 # the pitch, if it is known; $null reads it from the mel
    [float[]] $Start                 # nine draws from 0 to 1
    [float[]] $Noise                 # nine normal draws a sample
    [float[]] $Sound
    [bool] $Measure                  # keep the largest value of each channel of each tensor, for the phone's whole numbers
    [float[][]] $Tops                # for each tensor, in the order that Get-ChatterboxTops names, one for each thread

    [int] $Frames
    [int] $Slices                    # of the source's transform: one more than 120 a frame
    [float[]] $F0
    [double[]] $Turns
    [float[]] $Source
    [float[]] $Waves
    [float[]] $Field
    [float[]] $Spare
    [float[]] $State
    [float[]] $Total
    [float[]] $BufferA
    [float[]] $BufferB
    [float[]] $BufferC
    [float[]] $Pieces
    [float[]] $Bell
    [float[]] $Cos
    [float[]] $Sin

    # A step up by $stride, from inputs by outputs by $taps: an output between two frames sees every $stride-th tap, and the frames before it.
    static [ChatterboxMatrix[]] Rise([float[]] $weight, [float[]] $offsets, [int] $from, [int] $made, [int] $count, [int] $stride) {
        [ChatterboxMatrix[]] $all = [ChatterboxMatrix[]]::new($stride)
        for ([int] $p = 0; $p -lt $stride; $p++) {
            [int] $many = [int][Math]::Ceiling([double]($count - $p) / [double]$stride)
            [ChatterboxMatrix] $m = [ChatterboxMatrix]::Room($made, $many * $from)
            [Array]::Copy($offsets, 0, $m.Bias, 0, $made)
            for ([int] $o = 0; $o -lt $made; $o++) {
                [int] $to = ($o -shr 5) * 32 * $m.Inputs + ($o -band 31)
                for ([int] $k = 0; $k -lt $many; $k++) {
                    [int] $tap = $p + ($many - 1 - $k) * $stride
                    for ([int] $i = 0; $i -lt $from; $i++) { $m.Panels[$to + 32 * ($k * $from + $i)] = $weight[($i * $made + $o) * $count + $tap] }
                }
            }
            $all[$p] = $m
        }
        return $all
    }

    # The draws for a sound: nine from 0 to 1, then nine normal ones a sample. The same seed gives the same.
    [void] Roll([int] $seed, [int] $samples) {
        [Random] $random = [Random]::new($seed)
        $this.Start = [float[]]::new(9)
        $this.Noise = [float[]]::new(9 * $samples)
        for ([int] $i = 0; $i -lt 9; $i++) { $this.Start[$i] = $random.NextSingle() }
        [float[]] $n = $this.Noise
        for ([int] $i = 0; $i -lt $n.Length; $i += 2) {
            [double] $one = $random.NextDouble()
            while ($one -le [double]0) { $one = $random.NextDouble() }
            [double] $far = [Math]::Sqrt([double]-2 * [Math]::Log($one))
            [double] $turn = [double]6.283185307179586 * $random.NextDouble()
            $n[$i] = [float]($far * [Math]::Cos($turn))
            if ($i + 1 -lt $n.Length) { $n[$i + 1] = [float]($far * [Math]::Sin($turn)) }
        }
    }

    [void] Ready() {
        [int] $n = [int]($this.Mel.Length / 80)
        if ($n -lt 2 -or $n * 80 -ne $this.Mel.Length -or $this.Noise.Length -ne 9 * 480 * $n) { throw [ArgumentException]::new('The mel must be 80 bands by at least two frames, with nine draws a sample.') }
        $this.Frames = $n; $this.Slices = 120 * $n + 1
        $this.F0 = [float[]]::new($n); $this.Turns = [double[]]::new(9 * $n); $this.Source = [float[]]::new(480 * $n); $this.Waves = [float[]]::new(18 * ($this.Slices + 64))
        [int] $size = [Math]::Max(512 * ($n + 64), [Math]::Max(256 * (8 * $n + 64), [Math]::Max(128 * (40 * $n + 64), 64 * ($this.Slices + 64))))
        $this.Field = [float[]]::new($size); $this.Spare = [float[]]::new($size); $this.State = [float[]]::new($size); $this.Total = [float[]]::new($size)
        $this.BufferA = [float[]]::new($size); $this.BufferB = [float[]]::new($size); $this.BufferC = [float[]]::new($size)
        $this.Pieces = [float[]]::new(16 * $this.Slices); $this.Sound = [float[]]::new(480 * $n)
        $this.Bell = [float[]]::new(16); $this.Cos = [float[]]::new(144); $this.Sin = [float[]]::new(144)
        for ([int] $i = 0; $i -lt 16; $i++) {
            [double] $turn = [double]6.283185307179586 * [double]$i / [double]16
            $this.Bell[$i] = [float]([double]0.5 * ([double]1 - [Math]::Cos($turn)))
            for ([int] $k = 0; $k -lt 9; $k++) { $this.Cos[16 * $k + $i] = [float][Math]::Cos($turn * [double]$k); $this.Sin[16 * $k + $i] = [float][Math]::Sin($turn * [double]$k) }
        }
        $this.Gate = [ChatterboxGate]::Create($this.Threads)
        if ($this.Measure -and $null -eq $this.Tops) {
            $this.Tops = [float[][]]::new(199 * $this.Threads)
            for ([int] $i = 0; $i -lt $this.Tops.Length; $i++) { $this.Tops[$i] = [float[]]::new(512) }
        }
    }

    # The largest values of $channels numbers over $many rows that begin at $at.
    [void] Top([int] $me, [int] $tensor, [float[]] $x, [int] $at, [int] $channels, [int] $many, [float] $by) {
        if (!$this.Measure) { return }
        [float[]] $top = $this.Tops[$tensor * $this.Threads + $me]
        for ([int] $r = 0; $r -lt $many; $r++) {
            for ([int] $c = 0; $c -lt $channels; $c++) { $top[$c] = [MathF]::Max($top[$c], [float]([MathF]::Abs($x[$at + $channels * $r + $c]) * $by)) }
        }
    }

    [int] Low([int] $me, [int] $count) { if ($me -eq $this.Threads) { return $count }; return 6 * [int][Math]::Floor([double]$count * $me / $this.Threads / 6) }

    # Blank rows around $rows rows, for a buffer that held something else before.
    static [void] Blank([float[]] $x, [int] $channels, [int] $rows) { [Array]::Clear($x, 0, 32 * $channels); [Array]::Clear($x, (32 + $rows) * $channels, 32 * $channels) }

    # This thread's stretch of a convolution, its middle tap on the row itself, its taps $gap rows apart.
    [void] Convolve([int] $me, [ChatterboxMatrix] $m, [int] $count, [int] $gap, [float[]] $x, [int] $channels, [float[]] $y, [int] $rows) {
        [int] $low = $this.Low($me, $rows)
        [int] $high = $this.Low($me + 1, $rows)
        [int] $back = $gap * (($count - 1) -shr 1)
        [int] $parts = 1
        if ($gap -gt 1) { $parts = $count }
        # Few enough rows at a time that they stay near while every panel passes over them.
        [int] $tile = 6 * [Math]::Max(1, [int][Math]::Floor([double]10000 / [double]$channels))
        for ([int] $r = $low; $r -lt $high; $r += $tile) {
            [ChatterboxMath]::Reach($x, $channels * (32 + $r - $back), $channels, [Math]::Min($tile, $high - $r), $m.Panels, $m.Inputs, $parts, ($gap - 1) * $channels, $m.Bias, $y, $m.Wide * (32 + $r), $m.Wide, 0, $m.Wide -shr 5)
        }
    }

    # $this.State through a tube, in place.
    [void] Pass([int] $me, [ChatterboxTube] $t, [int] $channels, [int] $rows, [int] $tensor) {
        [int] $low = $this.Low($me, $rows)
        [int] $count = $this.Low($me + 1, $rows) - $low
        [int] $at = $channels * (32 + $low)
        for ([int] $s = 0; $s -lt 3; $s++) {
            [ChatterboxMath]::Snake($this.State, $at, $count, $channels, $t.RateOne[$s], $t.TurnOne[$s], $this.BufferA, $at)
            $this.Top($me, $tensor + 5 * $s, $this.BufferA, $at, $channels, $count, [float]1)
            $this.Gate.Wait($me)
            $this.Convolve($me, $t.One[$s], $t.Taps, 1 + 2 * $s, $this.BufferA, $channels, $this.BufferB, $rows)
            $this.Top($me, $tensor + 5 * $s + 1, $this.BufferB, $at, $channels, $count, [float]1)
            [ChatterboxMath]::Snake($this.BufferB, $at, $count, $channels, $t.RateTwo[$s], $t.TurnTwo[$s], $this.BufferC, $at)
            $this.Top($me, $tensor + 5 * $s + 2, $this.BufferC, $at, $channels, $count, [float]1)
            $this.Gate.Wait($me)
            $this.Convolve($me, $t.Two[$s], $t.Taps, 1, $this.BufferC, $channels, $this.BufferB, $rows)
            $this.Top($me, $tensor + 5 * $s + 3, $this.BufferB, $at, $channels, $count, [float]1)
            [ChatterboxMath]::Add($this.BufferB, $at, $this.State, $at, $channels * $count)
            $this.Top($me, $tensor + 5 * $s + 4, $this.State, $at, $channels, $count, [float]1)
        }
        $this.Gate.Wait($me)
    }

    # The pitch of each frame, in hertz.
    [void] Listen([int] $me) {
        [int] $n = $this.Frames
        if ($me -eq 0) { [Array]::Clear($this.BufferA, 0, $this.BufferA.Length); [Array]::Copy($this.Mel, 0, $this.BufferA, 80 * 32, 80 * $n) }
        $this.Gate.Wait($me)
        [int] $low = $this.Low($me, $n)
        [int] $high = $this.Low($me + 1, $n)
        [float[]] $x = $this.BufferA
        [float[]] $y = $this.BufferB
        [int] $channels = 80
        for ([int] $l = 0; $l -lt 5; $l++) {
            $this.Convolve($me, $this.Pitch[$l], 3, 1, $x, $channels, $y, $n)
            [ChatterboxMath]::Elu($y, 512 * (32 + $low), 512 * ($high - $low))
            $channels = 512
            $this.Gate.Wait($me)
            if ($me -eq 0) { [ChatterboxVocoder]::Blank($y, 512, $n) }
            $this.Gate.Wait($me)
            [float[]] $swap = $x; $x = $y; $y = $swap
        }
        for ([int] $r = $low; $r -lt $high; $r++) {
            [float] $sum = $this.PitchEnd[512]
            for ([int] $c = 0; $c -lt 512; $c++) { $sum = [float]($sum + $x[512 * (32 + $r) + $c] * $this.PitchEnd[$c]) }
            $this.F0[$r] = [MathF]::Abs($sum)
        }
        $this.Gate.Wait($me)
    }

    # Nine harmonics of the pitch and a little noise, mixed to one sound; a frame without a voice is noise only. Then its transform, 16
    # samples every 4: nine real parts and nine imaginary ones.
    [void] Hum([int] $me) {
        [int] $n = $this.Frames
        if ($me -eq 0) {
            for ([int] $r = 1; $r -lt $n; $r++) { for ([int] $h = 0; $h -lt 9; $h++) { $this.Turns[9 * $r + $h] = $this.Turns[9 * $r - 9 + $h] + [double]480 * [double][float]([float]($this.F0[$r - 1] * [float]($h + 1)) / [float]24000) } }
        }
        $this.Gate.Wait($me)
        for ([int] $r = $this.Low($me, $n); $r -lt $this.Low($me + 1, $n); $r++) {
            [bool] $voiced = $this.F0[$r] -gt [float]10
            [float] $amount = [float]([float]0.1 / [float]3)
            if ($voiced) { $amount = [float]0.003 }
            for ([int] $i = 0; $i -lt 480; $i++) {
                [int] $t = 480 * $r + $i
                [float] $level = 0
                for ([int] $h = 0; $h -lt 9; $h++) {
                    [float] $value = [float]($amount * $this.Noise[9 * $t + $h])
                    if ($voiced) {
                        # The first harmonic starts at zero, the others where the draw says, within half a turn each way.
                        [float] $turn = [float]($this.Turns[9 * $r + $h] + [double]($i + 1) * [double][float]([float]($this.F0[$r] * [float]($h + 1)) / [float]24000))
                        $turn = [float]($turn - [MathF]::Floor($turn))
                        [double] $offset = 0
                        if ($h -gt 0) { $offset = [double]$this.Start[$h] - [double]0.5 }
                        $value = [float]($value + [float]([float]0.1 * [float][Math]::Sin([double]6.283185307179586 * ([double]$turn + $offset))))
                    }
                    $level = [float]($level + [float]($value * $this.Mix[$h]))
                }
                $this.Source[$t] = [MathF]::Tanh([float]($level + $this.Mix[9]))
            }
        }
        $this.Gate.Wait($me)
        [float[]] $piece = [float[]]::new(16)
        [int] $end = 480 * $n
        for ([int] $s = $this.Low($me, $this.Slices); $s -lt $this.Low($me + 1, $this.Slices); $s++) {
            for ([int] $i = 0; $i -lt 16; $i++) {
                [int] $at = 4 * $s + $i - 8
                if ($at -lt 0) { $at = -$at }
                if ($at -ge $end) { $at = 2 * $end - 2 - $at }
                $piece[$i] = [float]($this.Source[$at] * $this.Bell[$i])
            }
            for ([int] $k = 0; $k -lt 9; $k++) {
                [float] $real = 0
                [float] $other = 0
                for ([int] $i = 0; $i -lt 16; $i++) { $real = [float]($real + $piece[$i] * $this.Cos[16 * $k + $i]); $other = [float]($other - $piece[$i] * $this.Sin[16 * $k + $i]) }
                if ($k -eq 0 -or $k -eq 8) { $other = [float]0 }
                $this.Waves[18 * (32 + $s) + $k] = $real
                $this.Waves[18 * (32 + $s) + 9 + $k] = $other
            }
        }
        $this.Gate.Wait($me)
    }

    # From logarithms of levels and angles to sound: each slice's 16 samples, then for each sample the slices that reach it.
    [void] Speak([int] $me, [float[]] $x) {
        [float[]] $real = [float[]]::new(9)
        [float[]] $other = [float[]]::new(9)
        for ([int] $s = $this.Low($me, $this.Slices); $s -lt $this.Low($me + 1, $this.Slices); $s++) {
            [int] $from = 32 * (32 + $s)
            for ([int] $k = 0; $k -lt 9; $k++) {
                [float] $level = [MathF]::Min([MathF]::Exp($x[$from + $k]), [float]100)
                # The angle goes through a sine first, as it was trained.
                [float] $angle = [MathF]::Sin($x[$from + 9 + $k])
                $real[$k] = [float]($level * [MathF]::Cos($angle)); $other[$k] = [float]($level * [MathF]::Sin($angle))
            }
            for ([int] $i = 0; $i -lt 16; $i++) {
                [float] $sum = 0
                for ([int] $k = 0; $k -lt 9; $k++) {
                    [float] $term = [float]([float]($real[$k] * $this.Cos[16 * $k + $i]) - [float]($other[$k] * $this.Sin[16 * $k + $i]))
                    if ($k -gt 0 -and $k -lt 8) { $term = [float]($term * [float]2) }
                    $sum = [float]($sum + $term)
                }
                $this.Pieces[16 * $s + $i] = [float]([float]($sum / [float]16) * $this.Bell[$i])
            }
        }
        $this.Gate.Wait($me)
        for ([int] $t = $this.Low($me, $this.Sound.Length); $t -lt $this.Low($me + 1, $this.Sound.Length); $t++) {
            [int] $at = $t + 8
            [float] $wave = 0
            [float] $weight = 0
            for ([int] $s = [Math]::Max(0, ($at - 12) -shr 2); $s -le [Math]::Min($this.Slices - 1, $at -shr 2); $s++) {
                [int] $i = $at - 4 * $s
                if ($i -ge 16) { continue }
                $wave = [float]($wave + $this.Pieces[16 * $s + $i])
                $weight = [float]($weight + [float]($this.Bell[$i] * $this.Bell[$i]))
            }
            $this.Sound[$t] = [MathF]::Max([float]-0.99, [MathF]::Min([float]0.99, [float]($wave / $weight)))
        }
        $this.Gate.Wait($me)
    }

    [void] Run([int] $me) {
        [int] $n = $this.Frames
        if ($null -eq $this.Hertz) { $this.Listen($me) } elseif ($me -eq 0) { [Array]::Copy($this.Hertz, 0, $this.F0, 0, $n) }
        $this.Hum($me)
        if ($me -eq 0) { [Array]::Clear($this.BufferA, 0, 80 * ($n + 64)); [Array]::Copy($this.Mel, 0, $this.BufferA, 80 * 32, 80 * $n) }
        $this.Gate.Wait($me)
        [float[]] $x = $this.Field
        [float[]] $y = $this.Spare
        $this.Convolve($me, $this.Front, 7, 1, $this.BufferA, 80, $x, $n)
        [int] $mine = $this.Low($me, $n)
        $this.Top($me, 0, $this.Mel, 80 * $mine, 80, $this.Low($me + 1, $n) - $mine, [float]1)
        $this.Top($me, 2, $x, 512 * (32 + $mine), 512, $this.Low($me + 1, $n) - $mine, [float]1)
        $mine = $this.Low($me, $this.Slices)
        $this.Top($me, 1, $this.Waves, 18 * (32 + $mine), 18, $this.Low($me + 1, $this.Slices) - $mine, [float]1)
        $this.Gate.Wait($me)
        [int] $rows = $n
        [int] $channels = 512
        [int] $rate = 120
        for ([int] $s = 0; $s -lt 3; $s++) {
            [int] $stride = $this.Up[$s].Length
            [int] $low = $this.Low($me, $rows)
            [ChatterboxMath]::Leaky($x, $channels * (32 + $low), $channels * ($this.Low($me + 1, $rows) - $low), [float]0.1)
            [int] $next = $rows * $stride
            [int] $late = 0
            if ($s -eq 2) { $next++; $late = 1 }
            $channels = $channels -shr 1
            $rate = [int]($rate / $stride)
            $this.Gate.Wait($me)
            if ($me -eq 0) {
                [ChatterboxVocoder]::Blank($x, 2 * $channels, $rows)
                foreach ($one in $this.State, $this.BufferA, $this.BufferB, $this.BufferC) { [ChatterboxVocoder]::Blank($one, $channels, $next) }
            }
            $this.Gate.Wait($me)
            # The source at this step's rate, through its own tube.
            $low = $this.Low($me, $next)
            [int] $count = $this.Low($me + 1, $next) - $low
            [int] $at = $channels * (32 + $low)
            [ChatterboxMatrix] $m = $this.Down[$s]
            [ChatterboxMath]::Times($this.Waves, 18 * (32 + $low * $rate - ($rate -shr 1)), 18 * $rate, $count, $m, $this.State, $at, 0, $channels -shr 5)
            [int] $tensor = 3 + 65 * $s
            $this.Top($me, $tensor, $this.State, $at, $channels, $count, [float]1)
            $this.Gate.Wait($me)
            $this.Pass($me, $this.DownTubes[$s], $channels, $next, $tensor + 1)
            # The step up: the threads share the frames it comes from.
            [int] $past = ($this.Taps[$s] - $stride) -shr 1
            [int] $from = $this.Low($me, $rows)
            [int] $many = $this.Low($me + 1, $rows) - $from
            for ([int] $p = 0; $p -lt $stride; $p++) {
                [ChatterboxMatrix] $u = $this.Up[$s][($p + $past) % $stride]
                [int] $back = [int]($u.Inputs / (2 * $channels)) - 1 - [int][Math]::Floor([double]($p + $past) / [double]$stride)
                [ChatterboxMath]::Reach($x, 2 * $channels * (32 + $from - $back), 2 * $channels, $many, $u.Panels, $u.Inputs, 1, 0, $u.Bias, $y, $channels * (32 + $late + $from * $stride + $p), $channels * $stride, 0, $channels -shr 5)
            }
            $this.Gate.Wait($me)
            # The last step has one row more: the second one again, in front.
            if ($me -eq 0 -and $late -eq 1) { [Array]::Copy($y, $channels * 34, $y, $channels * 32, $channels) }
            $this.Gate.Wait($me)
            $this.Top($me, $tensor + 16, $y, $at, $channels, $count, [float]1)
            [ChatterboxMath]::Add($this.State, $at, $y, $at, $channels * $count)
            $this.Top($me, $tensor + 17, $y, $at, $channels, $count, [float]1)
            for ([int] $b = 0; $b -lt 3; $b++) {
                [Array]::Copy($y, $at, $this.State, $at, $channels * $count)
                $this.Pass($me, $this.Tubes[3 * $s + $b], $channels, $next, $tensor + 18 + 15 * $b)
                if ($b -eq 0) { [Array]::Copy($this.State, $at, $this.Total, $at, $channels * $count) } else { [ChatterboxMath]::Add($this.State, $at, $this.Total, $at, $channels * $count) }
                if ($b -gt 0) { $this.Top($me, $tensor + 62 + $b, $this.Total, $at, $channels, $count, [float]0.33333334) }
            }
            for ([int] $i = $at; $i -lt $at + $channels * $count; $i++) { $y[$i] = [float]($this.Total[$i] / [float]3) }
            $this.Gate.Wait($me)
            [float[]] $swap = $x; $x = $y; $y = $swap
            $rows = $next
        }
        [int] $first = $this.Low($me, $rows)
        [ChatterboxMath]::Leaky($x, 64 * (32 + $first), 64 * ($this.Low($me + 1, $rows) - $first), [float]0.01)
        $this.Gate.Wait($me)
        if ($me -eq 0) { [ChatterboxVocoder]::Blank($x, 64, $rows) }
        $this.Gate.Wait($me)
        $this.Convolve($me, $this.Leave, 7, 1, $x, 64, $y, $rows)
        $this.Top($me, 198, $y, 32 * (32 + $first), 32, $this.Low($me + 1, $rows) - $first, [float]1)
        $this.Gate.Wait($me)
        $this.Speak($me, $y)
    }
    # One thread, by its number.
    [void] Enter([object] $me) { try { $this.Run([int]$me) } finally { $this.Gate.Leave([int]$me) } }
}
