<#
.SYNOPSIS
Checks the model in Demucs.ps1 against the plain formulas. Takes about a minute.
.DESCRIPTION
Each kind of layer is worked out twice on a small made-up input. Once by the compiled classes. Once here, in 64-bit numbers, straight from
the weight file, with the formula written as a textbook has it. Nothing is shared between the two but the input. The answers must agree to
90 dB, which is an error 30,000 times smaller than the signal. The way to the spectrogram is checked against a Fourier sum, and the way back
by returning a sound to itself.

Without -Weights it makes up random weights of the same shapes, so it runs anywhere. With them it also runs the whole model on made-up music
and compares 64 numbers of the stems with what ONNX Runtime worked out from the same weights.
.PARAMETER Weights
The author's 5c90dfd2.safetensors.
.PARAMETER Phone
Instead of the layers, builds the phone's program from the made-up weights and checks that its six threads together do each step once. Needs
PowerShell 7.7. No phone.
.PARAMETER Wide
Which of the compiled widths to check, in bits. Default: the one this processor would use.
.EXAMPLE
./Test-Layers.ps1
.EXAMPLE
./Test-Layers.ps1 -Weights ./downloads/5c90dfd2.safetensors
#>
#requires -Version 7.5
param([string]$Weights, [ValidateSet(0, 512, 256, 128)][int]$Wide = 0, [switch]$Phone)
. (Join-Path $PSScriptRoot 'Split-Song.ps1')
$ErrorActionPreference = 'Stop'; Set-StrictMode -Off
if (-not $Phone) { Import-Demucs $Wide }; $Weights = $PSBoundParameters['Weights']

# Weights shaped like the author's, with random numbers in them.
function New-MadeUpWeights {
    $shapes = [ordered]@{ 'freq_emb.embedding.weight' = 512, 48 }
    $layer = { param($n, $dims) $shapes["$n.weight"] = $dims; $shapes["$n.bias"] = , $dims[0] }; $norm = { param($n, $c) $shapes["$n.weight"] = , $c; $shapes["$n.bias"] = , $c }
    $residual = { param($n, $c) foreach ($k in 0, 1) { $q = "$n.dconv.layers.$k"; & $layer "$q.0" @(($c / 8), $c, 3); & $norm "$q.1" ($c / 8); & $layer "$q.3" @((2 * $c), ($c / 8), 1); & $norm "$q.4" (2 * $c); $shapes["$q.6.scale"] = , $c } }
    foreach ($i in 0..3) { foreach ($side in '', 't') {
        $c = 48 -shl $i; $more = if ($side) { @() } else { , 1 }; & $layer "${side}encoder.$i.conv" (@($c, $(if ($i) { $c / 2 } elseif ($side) { 2 } else { 4 }), 8) + $more); & $layer "${side}encoder.$i.rewrite" (@((2 * $c), $c, 1) + $more); & $residual "${side}encoder.$i" $c
        $c = 384 -shr $i; $out = if ($i -lt 3) { $c / 2 } elseif ($side) { 12 } else { 24 }; & $layer "${side}decoder.$i.rewrite" (@((2 * $c), $c, 3) + @(if (-not $side) { 3 })); & $residual "${side}decoder.$i" $c
        $shapes["${side}decoder.$i.conv_tr.weight"] = @($c, $out, 8) + $more; $shapes["${side}decoder.$i.conv_tr.bias"] = , $out
    } }
    foreach ($side in 'norm_in', 'norm_in_t') { & $norm "crosstransformer.$side" 384 }
    foreach ($i in 0..4) { foreach ($side in 'layers', 'layers_t') {
        $n = "crosstransformer.$side.$i"; $a = "$n.$(if ($i % 2) { 'cross' } else { 'self' })_attn"; $shapes["$a.in_proj_weight"] = 1152, 384; $shapes["$a.in_proj_bias"] = , 1152; & $layer "$a.out_proj" @(384, 384)
        & $layer "$n.linear1" @(1536, 384); & $layer "$n.linear2" @(384, 1536); foreach ($k in 'norm1', 'norm2', 'norm_out') { & $norm "$n.$k" 384 }; if ($i % 2) { & $norm "$n.norm3" 384 }
        $shapes["$n.gamma_1.scale"] = , 384; $shapes["$n.gamma_2.scale"] = , 384
    } }
    # one long row of random numbers, read from a new place for every table; the more inputs a layer adds up, the smaller its weights
    $random = [Random]::new(5); $pool = @{}; $at = 0L; $file = [IO.MemoryStream]::new(); $entries = [Collections.Generic.List[string]]::new()
    foreach ($n in $shapes.Keys) {
        $dims = [int[]]$shapes[$n]; $size = 1; foreach ($d in $dims) { $size *= $d }; $ins = if ($dims.Length -gt 1) { $size / $dims[0] } else { 1 }; $scale = [int][Math]::Round([Math]::Log2($ins) / 2)
        if (-not $pool[$scale]) { $h = [uint16[]]::new(65536); for ($i = 0; $i -lt 65536; $i++) { $h[$i] = [BitConverter]::HalfToUInt16Bits([Half](($random.NextDouble() * 2 - 1) / (1 -shl $scale))) }; $b = [byte[]]::new(131072); [Buffer]::BlockCopy($h, 0, $b, 0, 131072); $pool[$scale] = $b }
        $entries.Add(('"{0}":{{"dtype":"F16","shape":[{1}],"data_offsets":[{2},{3}]}}' -f $n, ($dims -join ','), $at, ($at + 2 * $size))); $at += 2 * $size; $left = 2 * $size
        while ($left) { $from = 2 * $random.Next(65536); $k = [Math]::Min($left, 131072 - $from); $file.Write($pool[$scale], $from, $k); $left -= $k }
    }
    $head = [Text.Encoding]::ASCII.GetBytes('{' + ($entries -join ',') + '}')
    return , [byte[]]([BitConverter]::GetBytes([long]$head.Length) + $head + $file.ToArray())
}
if ($Phone) {
    . "$PSScriptRoot/hexagon/DemucsPhoneJob.ps1"
    $bytes = New-MadeUpWeights; $ears = [PhoneEars]::Create([DemucsModel]::Open($bytes, [Environment]::ProcessorCount)); $random = [Random]::new(9); $x = [float[]]::new(2 * [PhoneSound]::Size)
    for ($i = 0; $i -lt $x.Length; $i++) { $x[$i] = [float](0.4 * $random.NextDouble() - 0.2) }; $null = $ears.Listen($x); $made = New-DemucsPhoneProgram $bytes $ears $x; $p = $made.Program; $extra = 'wait', 'tell', 'mark'
    $tally = { param($lists) $n = [Collections.Generic.SortedDictionary[string, int]]::new(); foreach ($l in $lists) { for ($i = 0; $i -lt $l.Count; $i++) { $name = $p.Routines[[BitConverter]::ToInt32($made.Packed, $l.At + 32 * $i + 4)]; if ($name -notin $extra) { $n[$name] = $n.ContainsKey($name) ? $n[$name] + 1 : 1 } } }; ($n.Keys | ForEach-Object { "$_ $($n[$_])" }) -join ', ' }
    $one = & $tally $p.Lists[0]; $six = & $tally $p.Lists[1..6]; if ($one -cne $six) { "WRONG: one thread does $one`nbut six do $six"; exit 1 }
    foreach ($threads in 1, 6) { $job = New-DemucsPhoneJob -Program $p -Weights $made.Packed -Threads $threads; "$threads thread(s): a library of $($job.Library.Length) bytes, $($job.Weights.Length) bytes of weights and lists" }
    "$($p.Steps.Count) steps, each done once by one of the six threads"; 'ALL RIGHT'; exit 0
}
# Everything in this class is slow and plain on purpose. x is [channel][row, column] flattened as channel * rows * cols + row * cols + col.
class Plain {
    static [byte[]] $File; static [hashtable] $Index; static [int] $Start
    static [double[]] W([string]$name) {
        $e = [Plain]::Index[$name]; if (-not $e) { throw "no weight $name" }; $at = [Plain]::Start + $e.data_offsets[0]; $n = ($e.data_offsets[1] - $e.data_offsets[0]) / 2; $x = [double[]]::new($n)
        for ($i = 0; $i -lt $n; $i++) { $x[$i] = [double][BitConverter]::ToHalf([Plain]::File, $at + 2 * $i) }
        return $x
    }
    static [int] D([string]$name, [int]$axis) { $s = [Plain]::Index[$name].shape; if ($axis -ge $s.Count) { return 1 }; return $s[$axis] }

    # share of the bell curve below x
    static [double] Below([double]$x) {
        $a = [Math]::Abs($x); if ($a -gt 12) { return $(if ($x -gt 0) { 1.0 } else { 0.0 }) }
        $n = 2000; $h = $a / $n; $sum = 1 + [Math]::Exp(-$a * $a / 2)       # Simpson's rule
        for ($i = 1; $i -lt $n; $i++) { $t = $i * $h; $sum += $(if ($i % 2) { 4 } else { 2 }) * [Math]::Exp(-$t * $t / 2) }
        $half = $sum * $h / 3 / [Math]::Sqrt(2 * [Math]::PI); return $(if ($x -gt 0) { 0.5 + $half } else { 0.5 - $half })
    }
    static [double[]] Gelu([double[]]$x) { $y = [double[]]::new($x.Length); for ($i = 0; $i -lt $x.Length; $i++) { $y[$i] = $x[$i] * [Plain]::Below($x[$i]) }; return $y }
    static [double[]] Glu([double[]]$x) { $n = [int]($x.Length / 2); $y = [double[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $y[$i] = $x[$i] / (1 + [Math]::Exp(-$x[$n + $i])) }; return $y }

    # y[o, r, c] = b[o] + sum over i, kr, kc of x[i, sr r + kr - pr, sc c + d kc - pc] w[o, i, kr, kc]
    static [double[]] Conv([double[]]$x, [int]$rows, [int]$cols, [string]$name, [int]$kr, [int]$kc, [int]$sr, [int]$sc, [int]$pr, [int]$pc, [int]$d, [int]$outR, [int]$outC) {
        $w = [Plain]::W("$name.weight"); $b = [Plain]::W("$name.bias"); $no = $b.Length; $ni = [int]($w.Length / $no / $kr / $kc); $y = [double[]]::new($no * $outR * $outC); $n = 0
        for ($o = 0; $o -lt $no; $o++) { for ($r = 0; $r -lt $outR; $r++) { for ($c = 0; $c -lt $outC; $c++) {
            $sum = $b[$o]
            for ($p = 0; $p -lt $kr; $p++) { $a = $sr * $r + $p - $pr; if ($a -lt 0 -or $a -ge $rows) { continue }
                for ($q = 0; $q -lt $kc; $q++) { $e = $sc * $c + $d * $q - $pc; if ($e -lt 0 -or $e -ge $cols) { continue }
                    for ($i = 0; $i -lt $ni; $i++) { $sum += $x[($i * $rows + $a) * $cols + $e] * $w[(($o * $ni + $i) * $kr + $p) * $kc + $q] } } }
            $y[$n] = $sum; $n++
        } } }
        return $y
    }
    # every input place adds its kernel to the output, 4 apart; then 2 are cut off the front
    static [double[]] Spread([double[]]$x, [int]$rows, [int]$cols, [string]$name, [bool]$alongCols, [int]$outR, [int]$outC) {
        $w = [Plain]::W("$name.weight"); $b = [Plain]::W("$name.bias"); $no = $b.Length; $ni = [int]($w.Length / $no / 8); $y = [double[]]::new($no * $outR * $outC)
        for ($o = 0; $o -lt $no; $o++) { for ($i = 0; $i -lt $outR * $outC; $i++) { $y[$o * $outR * $outC + $i] = $b[$o] } }
        for ($i = 0; $i -lt $ni; $i++) { for ($r = 0; $r -lt $rows; $r++) { for ($c = 0; $c -lt $cols; $c++) { $v = $x[($i * $rows + $r) * $cols + $c]
            for ($k = 0; $k -lt 8; $k++) {
                $a = $r; $e = $c; if ($alongCols) { $e = 4 * $c + $k - 2 } else { $a = 4 * $r + $k - 2 }
                if ($a -lt 0 -or $a -ge $outR -or $e -lt 0 -or $e -ge $outC) { continue }
                for ($o = 0; $o -lt $no; $o++) { $y[($o * $outR + $a) * $outC + $e] += $v * $w[($i * $no + $o) * 8 + $k] }
            } } } }
        return $y
    }
    # one mean and deviation for each row, over channels and columns
    static [double[]] Norm([double[]]$x, [int]$rows, [int]$cols, [string]$name) {
        $w = [Plain]::W("$name.weight"); $b = [Plain]::W("$name.bias"); $n = $w.Length; $y = [double[]]::new($x.Length)
        for ($r = 0; $r -lt $rows; $r++) {
            $s = 0.0; $v = 0.0
            for ($o = 0; $o -lt $n; $o++) { for ($c = 0; $c -lt $cols; $c++) { $s += $x[($o * $rows + $r) * $cols + $c] } }; $s /= $n * $cols
            for ($o = 0; $o -lt $n; $o++) { for ($c = 0; $c -lt $cols; $c++) { $z = $x[($o * $rows + $r) * $cols + $c] - $s; $v += $z * $z } }; $v = [Math]::Sqrt($v / $n / $cols + 1e-5)
            for ($o = 0; $o -lt $n; $o++) { for ($c = 0; $c -lt $cols; $c++) { $i = ($o * $rows + $r) * $cols + $c; $y[$i] = ($x[$i] - $s) / $v * $w[$o] + $b[$o] } }
        }
        return $y
    }
    static [double[]] Residual([double[]]$x, [int]$rows, [int]$cols, [string]$name) {
        foreach ($k in 0, 1) {
            $q = "$name.dconv.layers.$k"; $d = $k + 1; $s = [Plain]::W("$q.6.scale"); $n = $rows * $cols
            $y = [Plain]::Gelu([Plain]::Norm([Plain]::Conv($x, $rows, $cols, "$q.0", 1, 3, 1, 1, 0, $d, $d, $rows, $cols), $rows, $cols, "$q.1"))
            $y = [Plain]::Glu([Plain]::Norm([Plain]::Conv($y, $rows, $cols, "$q.3", 1, 1, 1, 1, 0, 0, 1, $rows, $cols), $rows, $cols, "$q.4"))
            $z = [double[]]::new($x.Length); for ($i = 0; $i -lt $x.Length; $i++) { $z[$i] = $x[$i] + $y[$i] * $s[[Math]::Floor($i / $n)] }; $x = $z
        }
        return $x
    }
    # Attention and what follows it. Places are columns here; a is what listens and b is what it listens to.
    static [double[]] Transformer([double[]]$a, [int]$na, [double[]]$b, [int]$nb, [string]$name) {
        $cross = $null -ne $b; $kind = if ($cross) { 'cross_attn' } else { 'self_attn' }; $c = 384
        $q = [Plain]::Places($a, $na, "$name.norm1"); $k = $q; if ($cross) { $k = [Plain]::Places($b, $nb, "$name.norm2") } else { $nb = $na }
        $w = [Plain]::W("$name.$kind.in_proj_weight"); $e = [Plain]::W("$name.$kind.in_proj_bias")
        $qq = [Plain]::Table($q, $na, $w, $e, 0, $c); $kk = [Plain]::Table($k, $nb, $w, $e, 384, $c); $vv = [Plain]::Table($k, $nb, $w, $e, 768, $c); $y = [double[]]::new($c * $na)
        for ($h = 0; $h -lt 8; $h++) { for ($i = 0; $i -lt $na; $i++) {
            $p = [double[]]::new($nb); $sum = 0.0
            for ($j = 0; $j -lt $nb; $j++) { $s = 0.0; for ($o = 48 * $h; $o -lt 48 * $h + 48; $o++) { $s += $qq[$o * $na + $i] * $kk[$o * $nb + $j] }; $p[$j] = [Math]::Exp($s / [Math]::Sqrt(48)); $sum += $p[$j] }
            for ($o = 48 * $h; $o -lt 48 * $h + 48; $o++) { $s = 0.0; for ($j = 0; $j -lt $nb; $j++) { $s += $p[$j] / $sum * $vv[$o * $nb + $j] }; $y[$o * $na + $i] = $s }
        } }
        $y = [Plain]::Table($y, $na, [Plain]::W("$name.$kind.out_proj.weight"), [Plain]::W("$name.$kind.out_proj.bias"), 0, $c); $g = [Plain]::W("$name.gamma_1.scale")
        $x = [double[]]::new($c * $na); for ($i = 0; $i -lt $x.Length; $i++) { $x[$i] = $a[$i] + $y[$i] * $g[[Math]::Floor($i / $na)] }
        $z = [Plain]::Places($x, $na, "$name.$(if ($cross) { 'norm3' } else { 'norm2' })"); $z = [Plain]::Gelu([Plain]::Table($z, $na, [Plain]::W("$name.linear1.weight"), [Plain]::W("$name.linear1.bias"), 0, 1536))
        $z = [Plain]::Table($z, $na, [Plain]::W("$name.linear2.weight"), [Plain]::W("$name.linear2.bias"), 0, $c); $g = [Plain]::W("$name.gamma_2.scale")
        for ($i = 0; $i -lt $x.Length; $i++) { $x[$i] += $z[$i] * $g[[Math]::Floor($i / $na)] }
        return [Plain]::Norm($x, 1, $na, "$name.norm_out")
    }
    static [double[]] Table([double[]]$x, [int]$n, [double[]]$w, [double[]]$b, [int]$first, [int]$outs) {
        $ins = [int]($x.Length / $n); $y = [double[]]::new($outs * $n)
        for ($o = 0; $o -lt $outs; $o++) { for ($c = 0; $c -lt $n; $c++) { $s = $b[$first + $o]; $at = ($first + $o) * $ins; for ($i = 0; $i -lt $ins; $i++) { $s += $w[$at + $i] * $x[$i * $n + $c] }; $y[$o * $n + $c] = $s } }
        return $y
    }
    static [double[]] Places([double[]]$x, [int]$n, [string]$name) {
        $w = [Plain]::W("$name.weight"); $b = [Plain]::W("$name.bias"); $y = [double[]]::new($x.Length); $c = $w.Length
        for ($i = 0; $i -lt $n; $i++) { $s = 0.0; $v = 0.0; for ($o = 0; $o -lt $c; $o++) { $s += $x[$o * $n + $i] }; $s /= $c; for ($o = 0; $o -lt $c; $o++) { $z = $x[$o * $n + $i] - $s; $v += $z * $z }; $v = [Math]::Sqrt($v / $c + 1e-5)
            for ($o = 0; $o -lt $c; $o++) { $y[$o * $n + $i] = ($x[$o * $n + $i] - $s) / $v * $w[$o] + $b[$o] } }
        return $y
    }
}

$raw = if ($Weights) { [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Weights).Path) } else { New-MadeUpWeights }
$m = [DemucsModel]::Open($raw, [Environment]::ProcessorCount)
[Plain]::File = $raw; [Plain]::Index = @{}; [Plain]::Start = 8 + [BitConverter]::ToInt32($raw, 0)
foreach ($e in [regex]::Matches([Text.Encoding]::ASCII.GetString($raw, 8, [Plain]::Start - 8), '"([\w.]+)":\{"dtype":"F16","shape":\[([\d, ]*)\],"data_offsets":\[(\d+), ?(\d+)\]\}')) {
    [Plain]::Index[$e.Groups[1].Value] = @{ shape = [int[]]($e.Groups[2].Value -split ','); data_offsets = [long[]]($e.Groups[3].Value, $e.Groups[4].Value) }
}

$random = [Random]::new(7); $script:bad = 0
function New-Input([int]$channels, [int]$rows, [int]$cols, [int]$step) {      # the same made-up numbers, laid out both ways
    $x = [double[]]::new($channels * $rows * $cols); $g = $m.Grid($rows, $cols, $step)
    for ($i = 0; $i -lt $x.Length; $i++) {
        $v = [float](3 * $random.NextDouble() - 1.4); $x[$i] = $v; $c = $i % $cols; $r = [int][Math]::Floor($i / $cols) % $rows; $o = [int][Math]::Floor($i / $cols / $rows)
        $g.V[$g.At + $r * $g.Row + $c * $step + $o] = $v
    }
    return $x, $g
}
function Get-Agreement([double[]]$right, [double[]]$got) {
    $p = $e = 0.0; for ($i = 0; $i -lt $right.Length; $i++) { $p += $right[$i] * $right[$i]; $d = $got[$i] - $right[$i]; $e += $d * $d }
    return 10 * [Math]::Log10($p / [Math]::Max($e, 1e-300))
}
function Show-Result([string]$what, [double]$db) { $ok = $db -ge 90; if (-not $ok) { $script:bad++ }; '{0}  {1,4:n0} dB  {2}' -f $(if ($ok) { 'ok   ' } else { 'WRONG' }), $db, $what }
function Compare-Grid([string]$what, [double[]]$right, $g) {
    $channels = $right.Length / $g.Rows / $g.Cols; $got = [double[]]::new($right.Length); $i = 0
    for ($o = 0; $o -lt $channels; $o++) { for ($r = 0; $r -lt $g.Rows; $r++) { for ($c = 0; $c -lt $g.Cols; $c++) { $got[$i] = $g.V[$g.At + $r * $g.Row + $c * $g.Step + $o]; $i++ } } }
    Show-Result $what (Get-Agreement $right $got)
}

"$([DemucsModel]::Pad(1)) numbers at a time"
# down
$x, $g = New-Input 4 8 13 4
$y = [Plain]::Gelu([Plain]::Conv($x, 8, 13, 'encoder.0.conv', 8, 1, 4, 1, 2, 0, 1, 2, 13)); $y = [Plain]::Residual($y, 2, 13, 'encoder.0')
Compare-Grid 'encoder, spectrogram side' ([Plain]::Glu([Plain]::Conv($y, 2, 13, 'encoder.0.rewrite', 1, 1, 1, 1, 0, 0, 1, 2, 13))) $m.Encoder($g, 'encoder.0', 48)
$x, $g = New-Input 48 1 50 48
$y = [Plain]::Gelu([Plain]::Conv($x, 1, 50, 'tencoder.1.conv', 1, 8, 1, 4, 0, 2, 1, 1, 13)); $y = [Plain]::Residual($y, 1, 13, 'tencoder.1')
Compare-Grid 'encoder, waveform side' ([Plain]::Glu([Plain]::Conv($y, 1, 13, 'tencoder.1.rewrite', 1, 1, 1, 1, 0, 0, 1, 1, 13))) $m.Encoder($g, 'tencoder.1', 96)
# across
$a, $ga = New-Input 384 2 4 384; $b, $gb = New-Input 384 1 7 384
Compare-Grid 'transformer, listening to the other side' ([Plain]::Transformer($a, 8, $b, 7, 'crosstransformer.layers.1')) $m.Listen($ga, $gb, 'crosstransformer.layers.1')
Compare-Grid 'transformer, listening to itself' ([Plain]::Transformer($b, 7, $null, 0, 'crosstransformer.layers_t.2')) $m.Listen($gb, $null, 'crosstransformer.layers_t.2')
# up
foreach ($last in $false, $true) {
    $i = if ($last) { 3 } else { 2 }; $c = if ($last) { 48 } else { 96 }
    $x, $g = New-Input $c 2 9 $c; $s, $gs = New-Input $c 2 9 $c; $z = [double[]]::new($x.Length); for ($k = 0; $k -lt $x.Length; $k++) { $z[$k] = $x[$k] + $s[$k] }
    $y = [Plain]::Residual([Plain]::Glu([Plain]::Conv($z, 2, 9, "decoder.$i.rewrite", 3, 3, 1, 1, 1, 1, 1, 2, 9)), 2, 9, "decoder.$i"); $y = [Plain]::Spread($y, 2, 9, "decoder.$i.conv_tr", $false, 8, 9); if (-not $last) { $y = [Plain]::Gelu($y) }
    Compare-Grid "decoder $i, spectrogram side" $y $m.Decoder($g, $gs, "decoder.$i", $c, 9, $last)
    $x, $g = New-Input $c 1 14 $c; $s, $gs = New-Input $c 1 14 $c; $z = [double[]]::new($x.Length); for ($k = 0; $k -lt $x.Length; $k++) { $z[$k] = $x[$k] + $s[$k] }
    $y = [Plain]::Residual([Plain]::Glu([Plain]::Conv($z, 1, 14, "tdecoder.$i.rewrite", 1, 3, 1, 1, 0, 1, 1, 1, 14)), 1, 14, "tdecoder.$i"); $y = [Plain]::Spread($y, 1, 14, "tdecoder.$i.conv_tr", $true, 1, 55); if (-not $last) { $y = [Plain]::Gelu($y) }
    Compare-Grid "decoder $i, waveform side" $y $m.Decoder($g, $gs, "tdecoder.$i", $c, 55, $last)
}
$size = [DemucsSong]::Size; $lanes = [DemucsModel]::Pad(1)
function Get-Spectrum([float[]]$sound) {
    $f = $m.Grid(2048, 336, 4); $j = $m.Job('ToSpectrum', $f, $f); $j.ListA = $sound; $j.Places = $size; $m.Crew.Run($j, [int][Math]::Ceiling(336 / $lanes)); return $f
}
# Fourier: a few bins of a few frames against the sum that defines them
$mix = [float[]]::new(2 * $size); for ($i = 0; $i -lt $mix.Length; $i++) { $mix[$i] = $random.NextDouble() - 0.5 }
$f = Get-Spectrum $mix
$right = [Collections.Generic.List[double]]::new(); $got = [Collections.Generic.List[double]]::new()
foreach ($t in 0, 1, 2, 173, 334, 335) { foreach ($k in 0, 1, 5, 1023, 2047) { foreach ($c in 0, 1) {
    $re = $im = 0.0
    for ($j = 0; $j -lt 4096; $j++) {
        $p = 1024 * $t - 1536 + $j; if ($p -lt 0) { $p = -$p } elseif ($p -ge $size) { $p = 2 * ($size - 1) - $p }
        $v = $mix[2 * $p + $c] * (0.5 - 0.5 * [Math]::Cos(2 * [Math]::PI * $j / 4096)) / 64; $w = 2 * [Math]::PI * (($k * $j) % 4096) / 4096; $re += $v * [Math]::Cos($w); $im -= $v * [Math]::Sin($w)
    }
    $right.Add($re); $right.Add($im); $at = $f.At + $k * $f.Row + 4 * $t + 2 * $c; $got.Add($f.V[$at]); $got.Add($f.V[$at + 1])
} } }
Show-Result 'sound to spectrogram' (Get-Agreement $right $got)
# and back. The highest bin is dropped on the way, as in the original, so the sound here must have nothing there.
for ($i = 0; $i -lt $size; $i++) { $mix[2 * $i] = [Math]::Sin($i * 0.05) + 0.3 * [Math]::Sin($i * 0.9); $mix[2 * $i + 1] = [Math]::Cos($i * 0.011) - 0.2 * [Math]::Sin($i * 1.7) }
$f = Get-Spectrum $mix
$g = $m.Grid(2048, 336, 32); for ($k = 0; $k -lt 2048; $k++) { for ($t = 0; $t -lt 336; $t++) { [Array]::Copy($f.V, $f.At + $k * $f.Row + 4 * $t, $g.V, $g.At + $k * $g.Row + 32 * $t + 12, 4) } }      # as the fourth stem
$frames = [float[]]::new(6 * 336 * 8192); $stems = [float[]]::new(12 * $size); $still = $m.Grid(1, $size, 16)
$j = $m.Job('FromSpectrum', $g, $g); $j.ListA = $frames; $j.Gain = 1; $m.Crew.Run($j, [int](2016 / $lanes))
$j = $m.Job('JoinSides', $still, $still); $j.ListA = $frames; $j.ListB = $stems; $j.Places = $size; $m.Crew.Run($j, 2016)
$right.Clear(); $got.Clear()      # away from the ends, where a whole frame is missing
for ($i = 4000; $i -lt $size - 4000; $i += 7) { $right.Add($mix[2 * $i]); $right.Add($mix[2 * $i + 1]); $got.Add($stems[6 * $size + $i]); $got.Add($stems[7 * $size + $i]) }
Show-Result 'spectrogram back to sound' (Get-Agreement $right $got)

if ($Weights) {
    # A kick drum, a hi-hat, a bass, a chord, something plucked and something like a voice.
    class Music {
        static [float[]] Make([int]$n) {
            [float[]]$x = [float[]]::new(2 * $n); [long]$s = 2463534242; [double]$turn = 2 * [Math]::PI
            for ([int]$i = 0; $i -lt $n; $i++) {
                [double]$t = $i / 44100.0; [double]$beat = ($i % 22050) / 44100.0; [double]$tick = ($i % 11025) / 44100.0; [double]$bar = ($i % 88200) / 44100.0
                $s = ($s -bxor ($s -shl 13)) -band 0xFFFFFFFFL; $s = $s -bxor ($s -shr 17); $s = ($s -bxor ($s -shl 5)) -band 0xFFFFFFFFL
                [double]$kick = 0.5 * [Math]::Exp(-12 * $beat) * [Math]::Sin($turn * 55 * $beat); [double]$hat = 0.15 * [Math]::Exp(-60 * $tick) * ($s / 2147483648.0 - 1)
                [double]$bass = 0.2 * [Math]::Sin($turn * 82.5 * $t); [double]$chord = 0; [double]$pluck = 0; [double]$voice = 0
                for ([int]$k = 1; $k -le 5; $k++) { $chord += ([Math]::Sin($turn * 220 * $k * $t) + [Math]::Sin($turn * 277.5 * $k * $t)) / $k; $pluck += [Math]::Exp(-3 * $k * $bar) * [Math]::Sin($turn * 330 * $k * $bar) / $k }
                for ([int]$k = 1; $k -le 8; $k++) { $voice += [Math]::Sin($turn * 440 * $k * $t + 3 * [Math]::Sin($turn * 5 * $t)) / ($k * $k) }
                $x[$i] = [float]($kick + $hat + $bass + 0.06 * $chord + 0.05 * $pluck + 0.08 * $voice); $x[$n + $i] = [float]($kick + 0.6 * $hat + $bass + 0.03 * $chord + 0.1 * $pluck + 0.08 * $voice)
            }
            return $x
        }
    }
    $b = [Convert]::FromBase64String('yg2vu3xACL2o8Ki5qTwuvkZfMj51sEu9wWy/PaVZFL1gdp84wKt2OABpfThAljg5JbWMve3D773sp4684Pwwust2dryr0E0+i4atvbohCj43eCK9vV/wvQB48zUAzHI3gAqvuIBv3LdApKA4yH7IOzo1Uzx8RxY9Vg31vHrFW7ttex89B/BJvlSD9bwQiik9rXXavEDAQLiAcvS34Kv/OMDkrTjCfAM9ffTAvF89RjwUbiq72OIEPelxFr46zj0+rF15uq5SQb2KuIy9gLSYN4BnxDdgpwE5YDTpOAAk2Tc3QBM9LntNvfV00j1S5MS6kEgavGFI0j1OIPE9Vh0iPQ==')
    $stems = $m.Split([Music]::Make($size)); $right.Clear(); $got.Clear()
    for ($i = 0; $i -lt 64; $i++) { $right.Add([BitConverter]::ToSingle($b, 4 * $i)); $got.Add($stems[(([long]$i * 2654435761 + 12345) % $stems.Length)]) }
    Show-Result 'the whole model, against what ONNX Runtime gives' (Get-Agreement $right $got)
}
if ($script:bad) { "$script:bad WRONG"; exit 1 } else { 'ALL RIGHT' }
