#requires -Version 7.7
# The parts of the source and the sound that depend on the transform's size. Compiled by PSC.
class GeneratorTransform {
    [int] $Size          # samples in one transform
    [int] $Hop           # samples between transforms
    [int] $FrameSamples  # samples in one field frame
    [float] $LevelLimit
    [float] $SoundLimit
    [float[]] $Window
    [float[]] $Cosine
    [float[]] $Sine

    [void] Prepare() {
        $n = $this.Size; $bins = [int]($n / 2) + 1
        $this.Window = [float[]]::new($n); $this.Cosine = [float[]]::new($bins * $n); $this.Sine = [float[]]::new($bins * $n)
        for ($i = 0; $i -lt $n; $i++) {
            $turn = [double]6.283185307179586 * [double]$i / [double]$n
            $this.Window[$i] = [float]([double]0.5 * ([double]1 - [Math]::Cos($turn)))
            for ($k = 0; $k -lt $bins; $k++) { $this.Cosine[$k * $n + $i] = [float][Math]::Cos($turn * [double]$k); $this.Sine[$k * $n + $i] = [float][Math]::Sin($turn * [double]$k) }
        }
    }
    # Nine harmonics of the pitch and a little noise, mixed to one sound. A frame without a voice is noise only.
    [float[]] Source([float[]] $f0, [float[]] $start, [float[]] $noise, [float[]] $unused, [float[]] $weight, [float[]] $bias, [float[]] $components) {
        $samples = $this.FrameSamples * $f0.Length; $harmonics = $weight.Length
        if ($start.Length -ne $harmonics -or $noise.Length -ne $harmonics * $samples -or $bias.Length -ne 1) { throw [ArgumentException]::new('Harmonic source shape mismatch.') }
        $output = [float[]]::new($samples); $sums = [double[]]::new($harmonics); $t = 0
        for ($frame = 0; $frame -lt $f0.Length; $frame++) {
            $voiced = $f0[$frame] -gt [float]10; $amount = [float]([float]0.1 / [float]3)
            if ($voiced) { $amount = [float]0.003 }
            for ($i = 0; $i -lt $this.FrameSamples; $i++) {
                $level = [float]0
                for ($h = 0; $h -lt $harmonics; $h++) {
                    $value = [float]($amount * $noise[$t * $harmonics + $h])
                    $sums[$h] += [double][float]([float]($f0[$frame] * [float]($h + 1)) / [float]24000)
                    if ($voiced) {
                        # The first harmonic starts at zero, the others where the draw says, within half a turn each way.
                        $turns = [float]$sums[$h]; $turns = [float]($turns - [MathF]::Floor($turns)); $offset = [double]0
                        if ($h -gt 0) { $offset = [double]$start[$h] - [double]0.5 }
                        $value = [float]($value + [float]([float]0.1 * [float][Math]::Sin([double]6.283185307179586 * ([double]$turns + $offset))))
                    }
                    $level = [float]($level + [float]($value * $weight[$h]))
                }
                $output[$t] = [MathF]::Tanh([float]($level + $bias[0])); $t++
            }
        }
        return $output
    }
    # Real parts, then imaginary parts, each bins by frames.
    [float[]] Analyze([float[]] $values) {
        $n = $this.Size; $step = $this.Hop; $bins = [int]($n / 2) + 1; $half = [int]($n / 2); $w = $this.Window; $cs = $this.Cosine; $sn = $this.Sine
        $frames = [int](($values.Length - $values.Length % $step) / $step) + 1
        $output = [float[]]::new(2 * $bins * $frames); $piece = [float[]]::new($n)
        for ($t = 0; $t -lt $frames; $t++) {
            for ($i = 0; $i -lt $n; $i++) {
                $at = $t * $step + $i - $half
                if ($at -lt 0) { $at = -$at }; if ($at -ge $values.Length) { $at = 2 * $values.Length - 2 - $at }
                $piece[$i] = [float]($values[$at] * $w[$i])
            }
            for ($k = 0; $k -lt $bins; $k++) {
                $real = [float]0; $imaginary = [float]0; $row = $k * $n
                for ($i = 0; $i -lt $n; $i++) { $v = $piece[$i]; $real = [float]($real + [float]($v * $cs[$row + $i])); $imaginary = [float]($imaginary - [float]($v * $sn[$row + $i])) }
                if ($k -eq 0 -or $k -eq $half) { $imaginary = [float]0 }
                $output[$k * $frames + $t] = $real; $output[($k + $bins) * $frames + $t] = $imaginary
            }
        }
        return $output
    }
    # Logarithms of the levels, then the angles, each bins by frames. The angle goes through a sine first, as it was trained.
    [float[]] Synthesize([float[]] $values, [int] $frames) {
        $n = $this.Size; $step = $this.Hop; $bins = [int]($n / 2) + 1; $half = [int]($n / 2); $w = $this.Window; $cs = $this.Cosine; $sn = $this.Sine
        if ($values.Length -ne 2 * $bins * $frames) { throw [ArgumentException]::new('Inverse transform shape mismatch.') }
        $length = ($frames - 1) * $step + $n; $wave = [float[]]::new($length); $envelope = [float[]]::new($length)
        $real = [float[]]::new($bins); $imaginary = [float[]]::new($bins)
        for ($t = 0; $t -lt $frames; $t++) {
            for ($k = 0; $k -lt $bins; $k++) {
                $level = [MathF]::Min([MathF]::Exp($values[$k * $frames + $t]), $this.LevelLimit); $angle = [MathF]::Sin($values[($k + $bins) * $frames + $t])
                $real[$k] = [float]($level * [MathF]::Cos($angle)); $imaginary[$k] = [float]($level * [MathF]::Sin($angle))
            }
            for ($i = 0; $i -lt $n; $i++) {
                $sum = [float]0
                for ($k = 0; $k -lt $bins; $k++) {
                    $term = [float]([float]($real[$k] * $cs[$k * $n + $i]) - [float]($imaginary[$k] * $sn[$k * $n + $i]))
                    if ($k -gt 0 -and $k -lt $half) { $term = [float]($term * [float]2) }
                    $sum = [float]($sum + $term)
                }
                $at = $t * $step + $i; $wave[$at] = [float]($wave[$at] + [float]([float]($sum / [float]$n) * $w[$i]))
                $envelope[$at] = [float]($envelope[$at] + [float]($w[$i] * $w[$i]))
            }
        }
        $output = [float[]]::new($length - $n); $limit = $this.SoundLimit
        for ($i = 0; $i -lt $output.Length; $i++) { $output[$i] = [MathF]::Max(-$limit, [MathF]::Min($limit, [float]($wave[$i + $half] / $envelope[$i + $half]))) }
        return $output
    }
    # A sound as Chatterbox's mel: Bands rows on the Slaney scale up to 8 kHz, natural logarithms, windows of four hops.
    static [float[]] Mel([float[]] $values, [int] $every, [int] $bands) {
        $n = 4 * $every; $edge = [int](($n - $every) / 2); $bins = [int]($n / 3); $frames = [int](($values.Length - $values.Length % $every) / $every)
        if ($values.Length -le $edge) { throw [ArgumentException]::new('The sound is too short for one window.') }
        $bell = [float[]]::new($n); $cs = [float[]]::new($n); $sn = [float[]]::new($n)
        for ($i = 0; $i -lt $n; $i++) {
            $turn = [double]6.283185307179586 * [double]$i / [double]$n; $cs[$i] = [float][Math]::Cos($turn); $sn[$i] = [float][Math]::Sin($turn)
            $bell[$i] = [float]([double]0.5 * ([double]1 - [Math]::Cos($turn)))
        }
        # Band edges: even steps of 200/3 Hz up to 1 kHz, then even ratios. 8 kHz is 15 + ln(8) / (ln(6.4) / 27) steps.
        $ratio = [Math]::Log([double]6.4) / [double]27; $top = [double]15 + [Math]::Log([double]8) / $ratio; $edges = [double[]]::new($bands + 2)
        for ($b = 0; $b -lt $bands + 2; $b++) {
            $at = $top * [double]$b / [double]($bands + 1); $edges[$b] = $at * [double]200 / [double]3
            if ($at -ge [double]15) { $edges[$b] = [double]1000 * [Math]::Exp($ratio * ($at - [double]15)) }
        }
        $levels = [float[]]::new($bins + 1); $piece = [float[]]::new($n); $output = [float[]]::new($bands * $frames); $step = [double]24000 / [double]$n
        for ($t = 0; $t -lt $frames; $t++) {
            for ($i = 0; $i -lt $n; $i++) {
                $at = $t * $every + $i - $edge
                if ($at -lt 0) { $at = -$at }; if ($at -ge $values.Length) { $at = 2 * $values.Length - 2 - $at }
                $piece[$i] = [float]($values[$at] * $bell[$i])
            }
            for ($k = 0; $k -le $bins; $k++) {
                $real = [double]0; $imaginary = [double]0; $turn = 0
                for ($i = 0; $i -lt $n; $i++) {
                    $v = $piece[$i]; $real += [double]($v * $cs[$turn]); $imaginary += [double]($v * $sn[$turn]); $turn += $k
                    if ($turn -ge $n) { $turn -= $n }
                }
                $levels[$k] = [float][Math]::Sqrt($real * $real + $imaginary * $imaginary + [double]0.000000001)
            }
            for ($b = 0; $b -lt $bands; $b++) {
                $low = $edges[$b]; $middle = $edges[$b + 1]; $high = $edges[$b + 2]; $sum = [double]0
                for ($k = 0; $k -le $bins; $k++) {
                    $hertz = [double]$k * $step; $share = [Math]::Min(($hertz - $low) / ($middle - $low), ($high - $hertz) / ($high - $middle))
                    if ($share -gt [double]0) { $sum += $share * [double]$levels[$k] }
                }
                $output[$b * $frames + $t] = [float][Math]::Log([Math]::Max([double]0.00001, $sum * [double]2 / ($high - $low)))
            }
        }
        return $output
    }
    # ELU, in place: the pitch reader's activation.
    [void] Elu([float[]] $values) {
        for ($i = 0; $i -lt $values.Length; $i++) { if ($values[$i] -lt [float]0) { $values[$i] = [float]([MathF]::Exp($values[$i]) - [float]1) } }
    }
    # One number a frame from a field of channels by frames, never below zero.
    [float[]] Read([float[]] $values, [int] $frames, [float[]] $weight, [float[]] $bias) {
        $output = [float[]]::new($frames)
        for ($t = 0; $t -lt $frames; $t++) {
            $sum = $bias[0]
            for ($c = 0; $c -lt $weight.Length; $c++) { $sum = [float]($sum + [float]($values[$c * $frames + $t] * $weight[$c])) }
            $output[$t] = [MathF]::Abs($sum)
        }
        return $output
    }
}
