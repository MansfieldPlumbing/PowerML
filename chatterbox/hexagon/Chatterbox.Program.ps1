#requires -Version 7.7
<#
.SYNOPSIS
Chatterbox's vocoder as a program for the Hexagon chip: from the mel and the source to the 18 numbers of each short transform, a passage at a time.

.DESCRIPTION
What is Chatterbox's own is here: the order of the stages, their sizes, and where each tensor's step comes from. The kernels and the builder that lays them out are PSC's
(transfer/hexagon-kernels). The calls all touch at most 8 MB of fast memory: one step up after another, each in windows with the rows around that its convolutions reach.

The program is made once for a length, in frames of the mel, and takes any mel of that length: Slots says where the mel and the source's spectra stand in what the job is given, and
Fill puts others there. A step is 1.4 times the largest value of its channel over some sentences on the PC, over 32,767.
#>

class ChatterboxProgram {
    static [int[]]$Up = @(8, 5, 3); static [int[]]$UpKernel = @(16, 11, 7); static [int[]]$UpPad = @(4, 3, 1)   # the last pad is 2; 1 moves it down by the row that Chatterbox adds in front
    static [int[]]$SourceKernel = @(7, 7, 11); static [int[]]$SourceStride = @(15, 3, 1)
    static [int[]]$Window = @(24, 40, 72); static [int]$Around = 4                                               # tiles of 32 rows that a window hands on, and those before and after it
    $Builder; $Tensors; $Largest; [int]$Frames; [long]$Answer; [int]$AnswerRows; [int]$AnswerTiles; [double[]]$AnswerStep
    [Collections.Generic.List[object]]$Slots = [Collections.Generic.List[object]]::new()                         # At, Stage (-1 the mel, or a step up), Rows in all, Step
    [Collections.Generic.List[object]]$Stages = [Collections.Generic.List[object]]::new()

    [double[]] Step([string]$name) { $v = $this.Largest[$name]; [double]$top = 0; foreach ($one in $v) { $top = [Math]::Max($top, $one) }; $s = [double[]]::new($v.Length); for ([int]$n = 0; $n -lt $s.Length; $n++) { $s[$n] = [Math]::Max($v[$n] * 1.4, $top * 0.02) / 32767 }; return $s }
    # A weight in the order that the chip wants: tap, input, output. The file has output, input, tap.
    [double[,,]] Weights([string]$name) {
        $t = $this.Tensors["decoder.module.generator.$name.weight"]; if (!$t) { return $this.Normed($name) }
        return [ChatterboxProgram]::Turn($t.Values, $t.Shape)
    }
    static [double[,,]] Turn([float[]]$v, [int[]]$shape) { $o, $i, $k = $shape; $w = [double[,,]]::new($k, $i, $o); [int]$n = 0; for ([int]$a = 0; $a -lt $o; $a++) { for ([int]$b = 0; $b -lt $i; $b++) { for ([int]$c = 0; $c -lt $k; $c++) { $w[$c, $b, $a] = $v[$n++] } } }; return $w }
    # Stored as a direction and a length for each first index
    hidden [double[,,]] Normed([string]$name) {
        $g = $this.Tensors["decoder.module.generator.$name.weight_g"].Values; $t = $this.Tensors["decoder.module.generator.$name.weight_v"]; $v = $t.Values; $w = [float[]]::new($v.Length); [int]$each = $v.Length / $g.Length
        for ([int]$a = 0; $a -lt $g.Length; $a++) { [double]$sum = 0; for ([int]$n = $a * $each; $n -lt ($a + 1) * $each; $n++) { $sum += [double]$v[$n] * $v[$n] }; [double]$scale = $g[$a] / [Math]::Sqrt($sum); for ([int]$n = $a * $each; $n -lt ($a + 1) * $each; $n++) { $w[$n] = [float]($v[$n] * $scale) } }
        return [ChatterboxProgram]::Turn($w, $t.Shape)
    }
    [double[]] Numbers([string]$name) { return [double[]]$this.Tensors["decoder.module.generator.$name"].Values }
    # Rows by channels to tiles of biased 16-bit numbers, with one blank tile before and after
    static [byte[]] Tiles([double[,]]$x, [double[]]$step) {
        [int]$rows = $x.GetLength(0); [int]$channels = $x.GetLength(1); [int]$blocks = ($channels + 31) -shr 5; [int]$tiles = (($rows + 31) -shr 5) + 2; $t = [uint16[]]::new(1024 * $blocks * $tiles); [Array]::Fill($t, [uint16]32768)
        for ([int]$r = 0; $r -lt $rows; $r++) { for ([int]$c = 0; $c -lt $channels; $c++) { $t[1024 * ((($r -shr 5) + 1) * $blocks + ($c -shr 5)) + 64 * (($r -band 31) -shr 1) + 2 * ($c -band 31) + ($r -band 1)] = [uint16]([Math]::Clamp([Math]::Round($x[$r, $c] / $step[$c]), -32768, 32767) + 32768) } }
        $b = [byte[]]::new(2 * $t.Length); [Buffer]::BlockCopy($t, 0, $b, 0, $b.Length); return $b
    }
    [void] Convolve([string]$name, [long]$x, [double[]]$stepX, [long]$y, [double[]]$stepY, [int]$tiles, [int]$gap) {
        $w = $this.Cached($name); [int]$taps = $w.GetLength(0); $this.Builder.Convolution($name, $x, $tiles, $w, $this.Numbers("$name.bias"), -$gap * (($taps - 1) -shr 1), $gap, $stepX, $stepY, $y)
    }
    hidden [Collections.Generic.Dictionary[string,object]]$cache = [Collections.Generic.Dictionary[string,object]]::new()
    hidden [double[,,]] Cached([string]$name) { if (!$this.cache.ContainsKey($name)) { $this.cache[$name] = $this.Weights($name) }; return $this.cache[$name] }

    # One residual stack: three times Snake, a dilated convolution, Snake, a plain one, and the sum with what went in. x stays as it was.
    [double[]] Residual([string]$name, [long]$x, [double[]]$step, [long]$y, [int]$tiles, [int]$rows) {
        $b = $this.Builder; [int]$blocks = ($step.Length + 31) -shr 5; [long]$mark = $b.Mark(); [long]$one = $b.Tensor($tiles, $blocks, $true); [long]$two = $b.Tensor($tiles, $blocks, $true)
        for ([int]$j = 0; $j -lt 3; $j++) {
            $first = $b.Snake($x, $one, $tiles, $this.Numbers("$name.alpha1.$j"), $step, $this.Step("$name.$j.s1")); $b.Blank($one, $rows, $tiles, $blocks)
            $middle = $this.Step("$name.$j.c1"); $this.Convolve("$name.convs1.$j", $one, $first, $two, $middle, $tiles, 2 * $j + 1)
            $next = $b.Snake($two, $two, $tiles, $this.Numbers("$name.alpha2.$j"), $middle, $this.Step("$name.$j.s2")); $b.Blank($two, $rows, $tiles, $blocks)
            $last = $this.Step("$name.$j.c2"); $this.Convolve("$name.convs2.$j", $two, $next, $one, $last, $tiles, 1)
            $sum = $this.Step("$name.$j.x"); $b.Add($x, $one, $y, $tiles, [ChatterboxProgram]::Over($step, $sum, 1), [ChatterboxProgram]::Over($last, $sum, 1)); $x = $y; $step = $sum
        }
        $b.Back($mark); return $step
    }
    static [double[]] Over([double[]]$a, [double[]]$b, [double]$by) { $r = [double[]]::new($a.Length); for ([int]$n = 0; $n -lt $r.Length; $n++) { $r[$n] = $a[$n] / $b[$n] / $by }; return $r }
    # Some tiles of a tensor in ordinary memory, with the one before and the one after
    hidden [long] Bring([long]$from, [int]$first, [int]$last, [int]$blocks) { [int]$line = 2048 * $blocks; [long]$x = $this.Builder.Take([long]($last - $first + 2) * $line) + $line; $this.Builder.Copy($from + ([long]$first - 1) * $line, $x - $line, [long]($last - $first + 2) * $line); return $x }

    # Another passage into what the job is given. Mel: frames by 80. Spectrum: 120 rows a frame and one more, 9 real and 9 imaginary numbers each.
    static [void] Fill([byte[]]$given, [object[]]$places, [float[]]$mel, [float[]]$spectrum) {
        foreach ($slot in $places) {
            [double[]]$steps = $slot.Step; [int]$many = $slot.Rows; [int]$width = $steps.Length; $rows = [double[,]]::new($many, $width)
            if ($slot.Stage -lt 0) { [int]$have = $mel.Length / 80; for ([int]$r = 0; $r -lt $have; $r++) { for ([int]$c = 0; $c -lt 80; $c++) { $rows[$r, $c] = $mel[80 * $r + $c] } } }
            else {
                # The spectra, so many side by side as lie in one row of this step's rate
                [int]$have = $spectrum.Length / 18; [int]$side = [ChatterboxProgram]::SourceStride[$slot.Stage]
                for ([int]$r = 0; $r -lt $many; $r++) { for ([int]$q = 0; $q -lt $side; $q++) { [int]$t = $r * $side + $q - ($side -shr 1); if ($t -ge 0 -and $t -lt $have -and $r -lt $slot.Real) { for ([int]$k = 0; $k -lt 18; $k++) { $rows[$r, (18 * $q + $k)] = $spectrum[18 * $t + $k] } } } }
            }
            [byte[]]$tiles = [ChatterboxProgram]::Tiles($rows, $steps); [Buffer]::BlockCopy($tiles, 0, $given, $slot.At, $tiles.Length)
        }
    }
    hidden [long] Slot([int]$stage, [int]$rows, [int]$real, [double[]]$step) {
        [long]$place = $this.Builder.Give([byte[]]::new(2048L * (($step.Length + 31) -shr 5) * (($rows -shr 5) + 2))); $this.Slots.Add([pscustomobject]@{ At = $place -band 0xFFFFFFFFFFL; Stage = $stage; Rows = $rows; Real = $real; Step = $step }); return $place
    }

    ChatterboxProgram($layout, $weightTensors, $measured, [int]$passage) {
        $this.Builder = $layout; $this.Tensors = $weightTensors; $this.Largest = $measured; $this.Frames = $passage
        $b = $layout; [int]$channels = 512; [int]$rows = $this.Frames; [int]$tiles = ($rows + 32) -shr 5; $this.Stages.Add(@('way in', 0)); $sh = $this.Step('h')
        $in = $this.Step('mel'); [long]$x = $b.KeepTensor($tiles, 16); $step = $this.Step('pre')
        [long]$far = $this.Slot(-1, 32 * $tiles, $rows, $in) + 6144; [long]$mark = $b.Mark(); [long]$a = $this.Bring($far, 0, $tiles, 3); [long]$y = $b.Tensor($tiles, 16, $true)
        $this.Convolve('conv_pre', $a, $in, $y, $step, $tiles, 1); $b.Blank($y, $rows, $tiles, 16); $b.Copy($y, $x, [long]$tiles * 32768); $b.Back($mark)
        for ([int]$i = 0; $i -lt 3; $i++) { $this.StepUp($i, [ref]$x, [ref]$step, [ref]$channels, [ref]$rows, [ref]$tiles, $sh) }
        $this.Answer = $x; $this.AnswerRows = $rows; $this.AnswerTiles = $tiles; $this.AnswerStep = $step
    }
    # More rows, fewer channels: a transposed convolution, the source added, the mean of three residual stacks.
    hidden [void] StepUp([int]$i, [ref]$x, [ref]$step, [ref]$channels, [ref]$rows, [ref]$tiles, [double[]]$sh) {
        $b = $this.Builder; $this.Stages.Add(@("step up $($i + 1)", $b.Calls.Count)); [int]$ratio = [ChatterboxProgram]::Up[$i]; [int]$kernel = [ChatterboxProgram]::UpKernel[$i]; [int]$pad = [ChatterboxProgram]::UpPad[$i]; [bool]$last = $i -eq 2; [int]$margin = [ChatterboxProgram]::Around
        [int]$c = $channels.Value; [int]$c2 = $c / 2; [int]$in = $c / 32; [int]$out = $c2 / 32; [int]$allRows = $rows.Value * $ratio + ($last ? 1 : 0); [int]$all = $tiles.Value * $ratio; [int]$line = 2048 * $out; $sx = $step.Value; $sy = $this.Step("up$i"); $w = $this.Weights("ups.$i")
        # The source's spectra, so many side by side as lie in one row of this rate
        [int]$side = [ChatterboxProgram]::SourceStride[$i]; [int]$sourceTaps = $last ? 1 : 2; $f = $this.Weights("noise_convs.$i"); [int]$wide = (18 * $side + 31) -shr 5; $stepH = [double[]]::new(18 * $side); for ([int]$q = 0; $q -lt $side; $q++) { [Array]::Copy($sh, 0, $stepH, 18 * $q, 18) }
        [long]$source = $this.Slot($i, 32 * $all, $allRows + $sourceTaps - 1, $stepH) + 2048 * $wide
        $ws = [double[,,]]::new($sourceTaps, 18 * $side, $c2); for ([int]$t = 0; $t -lt $sourceTaps; $t++) { for ([int]$q = 0; $q -lt $side; $q++) { for ([int]$k = 0; $k -lt 18; $k++) { for ([int]$o = 0; $o -lt $c2; $o++) { $ws[$t, (18 * $q + $k), $o] = $f[($t * $side + $q), $k, $o] } } } }
        # The transposed convolution, a plain one for each of its phases. The file has its weights with inputs first.
        $phases = @(for ([int]$p = 0; $p -lt $ratio; $p++) { $at = @(for ([int]$d = -2; $d -le 2; $d++) { [int]$t = -$d * $ratio + $p + $pad; if ($t -ge 0 -and $t -lt $kernel) { $d } }); $one = [double[,,]]::new($at.Count, $c, $c2)
                for ([int]$t = 0; $t -lt $at.Count; $t++) { [int]$tap = -$at[$t] * $ratio + $p + $pad; for ([int]$j = 0; $j -lt $c; $j++) { for ([int]$o = 0; $o -lt $c2; $o++) { $one[$t, $j, $o] = $w[$tap, $o, $j] } } }; @{ First = $at[0]; Weights = $one } })
        [long]$to = $last ? $b.Keep(2048L * $all) : $b.KeepTensor($all, $out); $st = $this.Step("out$i"); $so = $this.Step('post'); $si = $this.Step("in$i"); $s2 = $this.Step("two$i"); $sd = $this.Step("down$i"); [long]$from = $x.Value
        for ([int]$start = 0; $start -lt $all; $start += [ChatterboxProgram]::Window[$i]) {
            [int]$end = [Math]::Min($all, $start + [ChatterboxProgram]::Window[$i]); [int]$a0 = [Math]::Max(0, $start - $margin); [int]$a1 = [Math]::Min($all, $end + $margin); [int]$h = $a1 - $a0; [int]$i0 = [Math]::Floor($a0 / $ratio); [int]$i1 = [Math]::Ceiling($a1 / $ratio); [int]$hi = $i1 - $i0; [int]$r = [Math]::Clamp($allRows - 32 * $a0, 0, 32 * $h)
            [long]$mark = $b.Mark(); [long]$whole = $b.Tensor($hi * $ratio, $out, $true); [long]$y = $whole + [long]($a0 - $i0 * $ratio) * $line; [long]$inner = $b.Mark()
            [long]$near = $this.Bring($from, $i0, $i1, $in); $b.LeakyRelu($near - 2048 * $in, $near - 2048 * $in, ($hi + 2) * $in, 0.1); [long]$apart = $b.Tensor($hi * $ratio, $out, $false)
            for ([int]$p = 0; $p -lt $ratio; $p++) { $places = [long[]]@(for ([int]$o = 0; $o -lt $out; $o++) { $apart + 2048L * ($p * $hi * $out + $o) }); $b.Convolution("ups.$i phase $p", $near, $hi, $phases[$p].Weights, $this.Numbers("ups.$i.bias"), $phases[$p].First, 1, $sx, $sy, $places, $line) }
            $b.JoinRows($apart, $whole, $ratio, $hi, $out); if ($last -and $start -eq 0) { $b.CopyRow($y, 2, 0, $out) }                          # the row in front mirrors the one after the first
            $b.Back($inner); [long]$m0 = $b.Tensor($h, $out, $true); [long]$second = $b.Mark(); [long]$z = $b.Tensor($h, $out, $true); [long]$third = $b.Mark()
            [long]$s = $this.Bring($source, $a0, $a1, $wide); $b.Convolution("noise_convs.$i", $s, $h, $ws, $this.Numbers("noise_convs.$i.bias"), 0, 1, $stepH, $sd, $m0); $b.Back($third); $b.Blank($m0, $r, $h, $out)
            $sz = $this.Residual("noise_res.$i", $m0, $sd, $z, $h, $r); $b.Add($y, $z, $y, $h, [ChatterboxProgram]::Over($sy, $si, 1), [ChatterboxProgram]::Over($sz, $si, 1)); $b.Blank($y, $r, $h, $out)
            $b.Back($second); [long]$m1 = $b.Tensor($h, $out, $true); $b.Edges($m0, $h, $out)
            $g0 = $this.Residual("resblocks.$(3 * $i)", $y, $si, $m0, $h, $r); $g1 = $this.Residual("resblocks.$(3 * $i + 1)", $y, $si, $m1, $h, $r); $b.Add($m0, $m1, $m0, $h, [ChatterboxProgram]::Over($g0, $s2, 3), [ChatterboxProgram]::Over($g1, $s2, 3))
            $g2 = $this.Residual("resblocks.$(3 * $i + 2)", $y, $si, $m1, $h, $r); $b.Add($m0, $m1, $y, $h, [ChatterboxProgram]::Over($s2, $st, 1), [ChatterboxProgram]::Over($g2, $st, 3)); $b.Blank($y, $r, $h, $out)
            if ($last) { $b.LeakyRelu($y, $y, $h * $out, 0.01); $this.Convolve('conv_post', $y, $st, $m1, $so, $h, 1); $b.Copy($m1 + 2048L * ($start - $a0), $to + 2048L * $start, 2048L * ($end - $start)) }
            else { $b.Copy($y + [long]($start - $a0) * $line, $to + [long]$start * $line, [long]($end - $start) * $line) }
            $b.Back($mark)
        }
        $b.ReleaseTensor($from, $in); $x.Value = $to; $step.Value = $last ? $so : $st; $channels.Value = $c2; $rows.Value = $allRows; $tiles.Value = $all
    }
}
