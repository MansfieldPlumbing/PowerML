<#
.SYNOPSIS
Demucs v4, six stems, on a processor: writes the model as an ONNX file and runs it with ONNX Runtime. No Python.
.DESCRIPTION
Split-Song.ps1 loads this file when there is no graphics card to use, or when it is asked for with -Device Processor. By itself it only
defines functions: Open-DemucsProcessor gets everything ready, Invoke-DemucsProcessor runs one chunk, Close-DemucsProcessor lets go.
ONNX Runtime 1.32 (MIT licence, by Microsoft) comes from nuget.org the first time, 7 to 14 MB, and is checked before it is used.
Nothing is installed. Runs on Windows, Linux and macOS.
#>
#requires -Version 7.4
# ---- writing an ONNX file, with nothing but PowerShell and the .NET base library ----

class OnnxTensor {
    [string]$Name
    [int]$Type            # 1 float, 6 int32, 7 int64, 9 bool, 10 float16
    [long[]]$Dims = @()
    [byte[]]$Raw
}
class OnnxNode {
    [string]$Name
    [string]$Op
    [string]$Domain = ''
    [string[]]$In = @()
    [string[]]$Out = @()
    [System.Collections.Specialized.OrderedDictionary]$Attr = [ordered]@{}
}
class OnnxValue { [string]$Name; [int]$Type; [object[]]$Dims = @() }
class OnnxGraph {
    [string]$Name = 'graph'
    [string]$Producer = ''
    [long]$Opset = 17
    [long]$IrVersion = 8
    [System.Collections.Generic.List[OnnxNode]]$Nodes = [System.Collections.Generic.List[OnnxNode]]::new()
    [System.Collections.Specialized.OrderedDictionary]$Tensors = [ordered]@{}
    [System.Collections.Generic.List[OnnxValue]]$Inputs = [System.Collections.Generic.List[OnnxValue]]::new()
    [System.Collections.Generic.List[OnnxValue]]$Outputs = [System.Collections.Generic.List[OnnxValue]]::new()
    [System.Collections.Specialized.OrderedDictionary]$Shapes = [ordered]@{}      # value_info: name -> OnnxValue
}

class ProtoWriter {
    [IO.MemoryStream]$S = [IO.MemoryStream]::new()
    [void] Varint([long]$v) {
        [ulong]$u = [BitConverter]::ToUInt64([BitConverter]::GetBytes($v), 0)
        while ($u -ge 128) { $this.S.WriteByte([byte](($u -band 127) -bor 128)); $u = $u -shr 7 }
        $this.S.WriteByte([byte]$u)
    }
    [void] Int([int]$f, [long]$v) { $this.Varint(($f -shl 3)); $this.Varint($v) }
    [void] Float([int]$f, [float]$v) { $this.Varint(($f -shl 3) -bor 5); $b = [BitConverter]::GetBytes($v); $this.S.Write($b, 0, 4) }
    [void] Bytes([int]$f, [byte[]]$b) { $this.Varint(($f -shl 3) -bor 2); $this.Varint($b.Length); $this.S.Write($b, 0, $b.Length) }
    [void] Slice([int]$f, [byte[]]$b, [int]$o, [int]$n) { $this.Varint(($f -shl 3) -bor 2); $this.Varint($n); $this.S.Write($b, $o, $n) }
    [void] Text([int]$f, [string]$t) { $this.Bytes($f, [Text.Encoding]::UTF8.GetBytes($t)) }
    [void] Sub([int]$f, [ProtoWriter]$w) { $this.Varint(($f -shl 3) -bor 2); $this.Varint($w.S.Length); $w.S.WriteTo($this.S) }
}
function ConvertTo-OnnxTensorProto([OnnxTensor]$t) {
    $w = [ProtoWriter]::new()
    foreach ($d in $t.Dims) { $w.Int(1, $d) }
    $w.Int(2, $t.Type)
    if ($t.Name) { $w.Text(8, $t.Name) }
    $w.Bytes(9, $t.Raw)
    return $w
}
function Write-Onnx([OnnxGraph]$g, [string]$Path) {
    $gw = [ProtoWriter]::new()
    foreach ($n in $g.Nodes) {
        $w = [ProtoWriter]::new()
        foreach ($x in $n.In) { $w.Text(1, $x) }
        foreach ($x in $n.Out) { $w.Text(2, $x) }
        $w.Text(3, $n.Name); $w.Text(4, $n.Op)
        foreach ($k in $n.Attr.Keys) {
            $a = [ProtoWriter]::new(); $a.Text(1, $k); $v = $n.Attr[$k]
            if ($v -is [OnnxTensor]) { $a.Sub(5, (ConvertTo-OnnxTensorProto $v)); $a.Int(20, 4) }
            elseif ($v -is [float] -or $v -is [double]) { $a.Float(2, [float]$v); $a.Int(20, 1) }
            elseif ($v -is [string]) { $a.Text(4, $v); $a.Int(20, 3) }
            elseif ($v -is [array]) { foreach ($i in $v) { $a.Int(8, [long]$i) }; $a.Int(20, 7) }
            else { $a.Int(3, [long]$v); $a.Int(20, 2) }
            $w.Sub(5, $a)
        }
        $gw.Sub(1, $w)
    }
    $gw.Text(2, $g.Name)
    foreach ($k in $g.Tensors.Keys) { $gw.Sub(5, (ConvertTo-OnnxTensorProto $g.Tensors[$k])) }
    foreach ($pair in @(@(11, $g.Inputs), @(12, $g.Outputs), @(13, @($g.Shapes.Values)))) {
        foreach ($v in $pair[1]) {
            $sh = [ProtoWriter]::new()
            foreach ($d in $v.Dims) { $dw = [ProtoWriter]::new(); if ($d -is [string]) { $dw.Text(2, $d) } else { $dw.Int(1, [long]$d) }; $sh.Sub(1, $dw) }
            $tt = [ProtoWriter]::new(); $tt.Int(1, $v.Type); if ($v.Dims.Count) { $tt.Sub(2, $sh) }
            $ty = [ProtoWriter]::new(); $ty.Sub(1, $tt)
            $w = [ProtoWriter]::new(); $w.Text(1, $v.Name); $w.Sub(2, $ty); $gw.Sub($pair[0], $w)
        }
    }
    $m = [ProtoWriter]::new()
    $m.Int(1, $g.IrVersion); $m.Text(2, $g.Producer)
    $m.Sub(7, $gw)
    $op = [ProtoWriter]::new(); $op.Text(1, ''); $op.Int(2, $g.Opset); $m.Sub(8, $op)
    $f = [IO.File]::Create($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)); try { $m.S.WriteTo($f) } finally { $f.Dispose() }
}
# ---- weights ----
# The author's own safetensors file as a table of name -> tensor. It is a JSON header followed by raw numbers: nothing in it runs.

class Weight { [int[]]$Dims; [float[]]$Data }

function ConvertFrom-RawTensor([byte[]]$file, [long]$Offset, [long]$Length, [string]$Type) {
    if ($Type -eq 'F32') { $f = [float[]]::new($Length / 4); [Buffer]::BlockCopy($file, $Offset, $f, 0, $Length); return , $f }
    if ($Type -eq 'F16') {
        $h = [ushort[]]::new($Length / 2); [Buffer]::BlockCopy($file, $Offset, $h, 0, $Length)
        $f = [float[]]::new($h.Length)
        for ($i = 0; $i -lt $h.Length; $i++) { $f[$i] = [float][BitConverter]::UInt16BitsToHalf($h[$i]) }
        return , $f
    }
    throw "tensor type $Type is not handled"
}

function Import-SafeTensors([string]$Path) {
    $b = [IO.File]::ReadAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    $n = [int][BitConverter]::ToUInt64($b, 0)
    $head = [Text.Encoding]::UTF8.GetString($b, 8, $n) | ConvertFrom-Json -AsHashtable
    $w = [ordered]@{}
    foreach ($k in $head.Keys) {
        if ($k -eq '__metadata__') { continue }
        $e = $head[$k]; $o = $e.data_offsets
        $t = [Weight]::new(); $t.Dims = [int[]]$e.shape
        $t.Data = ConvertFrom-RawTensor $b (8 + $n + $o[0]) ($o[1] - $o[0]) $e.dtype
        $w[$k] = $t
    }
    return $w
}

function ConvertTo-HalfBytes([float[]]$f) {
    $u = [ushort[]]::new($f.Length)
    for ($i = 0; $i -lt $u.Length; $i++) { $u[$i] = [BitConverter]::HalfToUInt16Bits([Half]$f[$i]) }
    $b = [byte[]]::new($u.Length * 2); [Buffer]::BlockCopy($u, 0, $b, 0, $b.Length); return , $b
}
function ConvertTo-Transposed([float[]]$f, [int]$Rows, [int]$Cols) {
    $o = [float[]]::new($f.Length)
    for ($r = 0; $r -lt $Rows; $r++) { $p = $r * $Cols; for ($c = 0; $c -lt $Cols; $c++) { $o[$c * $Rows + $r] = $f[$p + $c] } }
    return , $o
}

# ---- the model ----
function New-DemucsGraph {
<#
.SYNOPSIS
Writes the six stem Demucs v4 model (htdemucs_6s) as one ONNX graph: waveform in, six stems out.
No Python, no PyTorch, no exporter. Every shape is fixed, no tensor has more than five dimensions, and there is
no Shape/Gather/Cast bookkeeping in the graph.
.PARAMETER Weights
The author's 5c90dfd2.safetensors.
.PARAMETER Precision
Float: 32 bit throughout. Half: 16 bit storage. ONNX Runtime quietly computes most of it at 32 bits, so this is for file size only.
Real 16 bit hardware must keep the sums inside every normalization, both transforms, the final sum and decoder.3's residual branches at 32 bits.
.PARAMETER Fold
Folds layer scales into the weights next to them. The arithmetic is the same with 52 fewer operations.
#>
param(
    [Parameter(Mandatory)][string]$Weights,
    [Parameter(Mandatory)][string]$out,
    [ValidateSet('Float', 'Half')][string]$Precision = 'Float',
    [switch]$Fold,
    [string]$Report
)
$ErrorActionPreference = 'Stop'
$w = Import-SafeTensors $Weights

$g = [OnnxGraph]::new(); $g.Name = 'htdemucs_6s'; $g.Producer = 'PowerML'; $g.Opset = 20; $g.IrVersion = 9
$Shape = @{}                                                   # tensor name -> dimensions
$Type = @{ mix = 1 }                                           # tensor name -> element type
$Stat = [System.Collections.Generic.List[object]]::new()       # one row per operation: multiplies and tensor sizes
$RealType = if ($Precision -eq 'Half') { 10 } else { 1 }
$script:Wide = $false                                          # true while writing the 32 bit statistics
$Used = [System.Collections.Generic.HashSet[string]]::new()

function Size([int[]]$d) { $n = 1L; foreach ($x in $d) { $n *= $x }; return $n }
function Const([string]$name, [int[]]$dims, [float[]]$Data) {
    $Type = if ($Wide) { 1 } else { $RealType }
    if ($Wide) { $name += '.wide' }
    if (!$g.Tensors.Contains($name)) {
        if ((Size $dims) -ne $Data.Length) { throw "$name has $($Data.Length) values for [$($dims -join ',')]" }
        $t = [OnnxTensor]::new(); $t.Name = $name; $t.Type = $Type; $t.Dims = [long[]]$dims
        if ($Type -eq 10) { $t.Raw = ConvertTo-HalfBytes $Data } else { $t.Raw = [byte[]]::new($Data.Length * 4); [Buffer]::BlockCopy($Data, 0, $t.Raw, 0, $t.Raw.Length) }
        $g.Tensors[$name] = $t; $Shape[$name] = $dims
    }
    return $name
}
function Num([float]$v) { return Const "n$v" @() @($v) }
function Ints([long[]]$v) {
    $name = 'i' + ($v -join '_')
    if (!$g.Tensors.Contains($name)) { $t = [OnnxTensor]::new(); $t.Name = $name; $t.Type = 7; $t.Dims = @($v.Length); $t.Raw = [byte[]]::new($v.Length * 8); [Buffer]::BlockCopy($v, 0, $t.Raw, 0, $t.Raw.Length); $g.Tensors[$name] = $t }
    return $name
}
function Param([string]$name, [int[]]$dims) { [void]$Used.Add($name); return Const $name $dims $w[$name].Data }
function Emit([string]$op, [string]$name, [string[]]$in, [int[]]$OutShape, $attr = @{}, [long]$Macs = 0) {
    $n = [OnnxNode]::new(); $n.Op = $op; $n.Name = $name; $n.In = $in; $n.Out = @($name)
    foreach ($k in ($attr.Keys | Sort-Object)) { $n.Attr[$k] = $attr[$k] }
    $g.Nodes.Add($n); $Shape[$name] = $OutShape
    $Type[$name] = if ($op -eq 'Cast') { $attr.to } else { $(foreach ($i in $in) { if ($Type.ContainsKey($i)) { $Type[$i]; break } }) }
    $Stat.Add([pscustomobject]@{ Op = $op; Name = $name; Macs = $Macs; In = ($Shape[$in[0]] -join 'x'); Out = ($OutShape -join 'x'); InValues = (Size $Shape[$in[0]]); OutValues = (Size $OutShape) })
    return $name
}
function Reshape([string]$n, $x, [int[]]$s) { return Emit Reshape $n @($x, (Ints $s)) $s }
function Transpose([string]$n, $x, [int[]]$p) { $d = $Shape[$x]; return Emit Transpose $n @($x) ([int[]]($p | ForEach-Object { $d[$_] })) @{ perm = [long[]]$p } }
function Slice([string]$n, $x, [int]$axis, [int]$from, [int]$to) { $s = [int[]]$Shape[$x].Clone(); $s[$axis] = $to - $from; return Emit Slice $n @($x, (Ints $from), (Ints $to), (Ints $axis)) $s }
function MatMul([string]$n, $a, $b) {
    $da = $Shape[$a]; $db = $Shape[$b]
    if ($da.Count -ge $db.Count) { $s = [int[]]$da.Clone(); $s[-1] = $db[-1] } else { $s = [int[]]$db.Clone(); $s[-2] = $da[-2] }
    return Emit MatMul $n @($a, $b) $s @{} ((Size $s) * $da[-1])
}
function Same([string]$op, [string]$n, [string[]]$in, $attr = @{}) {
    $s = $Shape[$in[0]]; foreach ($i in $in) { if ((Size $Shape[$i]) -gt (Size $s)) { $s = $Shape[$i] } }
    return Emit $op $n $in $s $attr
}
function Convert-Real([string]$n, $x, [int]$to) { if ($Precision -eq 'Float') { return $x }; return Emit Cast $n @($x) $Shape[$x] @{ to = $to } }

# ---------- layers ----------
function Conv([string]$n, $x, [string]$p, [int[]]$k, [int[]]$stride = @(1, 1), [int[]]$pads = @(0, 0, 0, 0), [int[]]$dil = @(1, 1)) {
    $d = $Shape[$x]; $w0 = $w["$p.weight"]; $c = $w0.Dims[0]
    $h = [Math]::Floor(($d[2] + $pads[0] + $pads[2] - $dil[0] * ($k[0] - 1) - 1) / $stride[0]) + 1
    $t = [Math]::Floor(($d[3] + $pads[1] + $pads[3] - $dil[1] * ($k[1] - 1) - 1) / $stride[1]) + 1
    $s = [int[]]@(1, $c, $h, $t)
    return Emit Conv $n @($x, (Param "$p.weight" @($c, $d[1], $k[0], $k[1])), (Param "$p.bias" @($c))) $s `
        @{ kernel_shape = [long[]]$k; strides = [long[]]$stride; pads = [long[]]$pads; dilations = [long[]]$dil } ((Size $s) * $d[1] * $k[0] * $k[1])
}
function ConvUp([string]$n, $x, [string]$p, [int[]]$k, [int[]]$stride, [int[]]$pads) {
    $d = $Shape[$x]; $c = $w["$p.weight"].Dims[1]
    $s = [int[]]@(1, $c, (($d[2] - 1) * $stride[0] + $k[0] - $pads[0] - $pads[2]), (($d[3] - 1) * $stride[1] + $k[1] - $pads[1] - $pads[3]))
    return Emit ConvTranspose $n @($x, (Param "$p.weight" @($d[1], $c, $k[0], $k[1])), (Param "$p.bias" @($c))) $s `
        @{ kernel_shape = [long[]]$k; strides = [long[]]$stride; pads = [long[]]$pads } ((Size $d) * $c * $k[0] * $k[1])
}
# Average over two axes, the long one first. One running 32 bit sum over half a million values loses digits;
# an average of short averages doesn't, and it can be computed a tile at a time.
function Average([string]$n, $x, [int[]]$axes) {
    foreach ($a in ($axes | Sort-Object -Descending)) {
        $m = [int[]]$Shape[$x].Clone(); $m[$a] = 1
        $x = Emit ReduceMean "$n/axis$a" @($x, (Ints $a)) $m @{ keepdims = 1L }
    }
    return $x
}
# zero mean and unit variance over the given axes, then a learned scale and offset per channel
function Normalize([string]$n, $x, [string]$p, [int[]]$axes, [int[]]$chan, [float[]]$scale) {
    $d = Same Sub "$n/centered" @($x, (Average "$n/mean" $x $axes))
    $var = Average "$n/variance" (Same Mul "$n/squared" @($d, $d)) $axes
    $dev = Same Sqrt "$n/deviation" @((Same Add "$n/variance_eps" @($var, (Num 1e-5))))
    $y = Same Div "$n/unit" @($d, $dev)
    if ($scale) {
        $a = [float[]]$w["$p.weight"].Data.Clone(); $b = [float[]]$w["$p.bias"].Data.Clone()
        for ($i = 0; $i -lt $scale.Length; $i++) { $a[$i] *= $scale[$i]; $b[$i] *= $scale[$i] }      # the first half feeds the value side of the gate
        [void]$Used.Add("$p.weight"); [void]$Used.Add("$p.bias")
        $wn = Const "$p.weight" $chan $a; $bn = Const "$p.bias" $chan $b
    }
    else { $wn = Param "$p.weight" $chan; $bn = Param "$p.bias" $chan }
    return Same Add "$n/out" @((Same Mul "$n/scaled" @($y, $wn)), $bn)
}
function Gate([string]$n, $x) {       # GLU: half the channels switch the other half
    $c = $Shape[$x][1] / 2
    $a = Slice "$n/value" $x 1 0 $c; $b = Slice "$n/switch" $x 1 $c (2 * $c)
    return Same Mul "$n/out" @($a, (Same Sigmoid "$n/sigmoid" @($b)))
}
function Residual([string]$n, $x, [string]$p) {      # DConv: two small dilated branches added back
    foreach ($i in 0, 1) {
        $q = "$p.dconv.layers.$i"; $m = "$n/dconv$i"; $dil = 1 -shl $i
        $h = $w["$q.0.weight"].Dims[0]; $c = $w["$q.3.weight"].Dims[0]
        $y = Conv "$m/squeeze" $x "$q.0" @(1, 3) @(1, 1) @(0, $dil, 0, $dil) @(1, $dil)
        $y = Normalize "$m/norm1" $y "$q.1" @(1, 3) @(1, $h, 1, 1)
        $y = Same Gelu "$m/gelu" @($y)
        $y = Conv "$m/expand" $y "$q.3" @(1, 1)
        $scale = $w["$q.6.scale"].Data
        if ($Fold) { [void]$Used.Add("$q.6.scale"); $y = Normalize "$m/norm2" $y "$q.4" @(1, 3) @(1, $c, 1, 1) $scale; $y = Gate "$m/gate" $y }
        else { $y = Normalize "$m/norm2" $y "$q.4" @(1, 3) @(1, $c, 1, 1); $y = Gate "$m/gate" $y; $y = Same Mul "$m/scale" @($y, (Param "$q.6.scale" @(1, ($c / 2), 1, 1))) }
        $x = Same Add "$m/add" @($x, $y)
    }
    return $x
}
function Encoder([string]$p, $x, [bool]$freq) {
    if ($freq) { $y = Conv "$p/conv" $x "$p.conv" @(8, 1) @(4, 1) @(2, 0, 2, 0) }
    else { $extra = (4 - $Shape[$x][3] % 4) % 4; $y = Conv "$p/conv" $x "$p.conv" @(1, 8) @(1, 4) @(0, 2, 0, (2 + $extra)) }
    $y = Residual $p (Same Gelu "$p/gelu" @($y)) $p
    return Gate "$p/gate" (Conv "$p/rewrite" $y "$p.rewrite" @(1, 1))
}
function Decoder([string]$p, $x, $skip, [int]$Length, [bool]$freq, [bool]$last) {
    $x = Same Add "$p/skip" @($x, $skip)
    $y = if ($freq) { Conv "$p/rewrite" $x "$p.rewrite" @(3, 3) @(1, 1) @(1, 1, 1, 1) } else { Conv "$p/rewrite" $x "$p.rewrite" @(1, 3) @(1, 1) @(0, 1, 0, 1) }
    $y = Residual $p (Gate "$p/gate" $y) $p
    $y = if ($freq) { ConvUp "$p/up" $y "$p.conv_tr" @(8, 1) @(4, 1) @(2, 0, 2, 0) }
    else { ConvUp "$p/up" $y "$p.conv_tr" @(1, 8) @(1, 4) @(0, 2, 0, ($Shape[$y][3] * 4 + 2 - $Length)) }
    if (!$last) { $y = Same Gelu "$p/gelu_out" @($y) }
    return $y
}
function LayerNorm([string]$n, $x, [string]$p) { return Same LayerNormalization $n @($x, (Param "$p.weight" @(384)), (Param "$p.bias" @(384))) @{ axis = -1L; epsilon = [float]1e-5 } }
function Linear([string]$n, $x, [string]$name, [float[]]$w, [float[]]$b, [int]$cin, [int]$cout, [float[]]$scale) {
    # PyTorch keeps [out, in]; MatMul wants [in, out]
    $t = ConvertTo-Transposed $w $cout $cin; $b = [float[]]$b.Clone()
    if ($scale) { for ($r = 0; $r -lt $cin; $r++) { $o = $r * $cout; for ($c = 0; $c -lt $cout; $c++) { $t[$o + $c] *= $scale[$c] } }; for ($c = 0; $c -lt $cout; $c++) { $b[$c] *= $scale[$c] } }
    $y = MatMul "$n/matmul" $x (Const "$name.weight" @($cin, $cout) $t)
    return Same Add "$n/out" @($y, (Const "$name.bias" @($cout) $b))
}
function Part([float[]]$a, [int]$from, [int]$Len) { $o = [float[]]::new($Len); [Array]::Copy($a, $from, $o, 0, $Len); return , $o }
function Attention([string]$n, $q, $k, [string]$p, [float[]]$scale) {
    foreach ($s in 'in_proj_weight', 'in_proj_bias', 'out_proj.weight', 'out_proj.bias') { [void]$Used.Add("$p.$s") }
    $iw = $w["$p.in_proj_weight"].Data; $ib = $w["$p.in_proj_bias"].Data; $sz = 384 * 384
    $l = $Shape[$q][1]; $s = $Shape[$k][1]
    $soft = [float[]]::new(384); [Array]::Fill($soft, [float](1 / [Math]::Sqrt(48)))        # the 1/sqrt(d) of the score goes into the query weights
    $a = Linear "$n/query" $q "$p.query" (Part $iw 0 $sz) (Part $ib 0 384) 384 384 $soft
    $b = Linear "$n/key" $k "$p.key" (Part $iw $sz $sz) (Part $ib 384 384) 384 384
    $c = Linear "$n/value" $k "$p.value" (Part $iw (2 * $sz) $sz) (Part $ib 768 384) 384 384
    $a = Transpose "$n/query_heads" (Reshape "$n/query_split" $a @($l, 8, 48)) @(1, 0, 2)
    $b = Transpose "$n/key_heads" (Reshape "$n/key_split" $b @($s, 8, 48)) @(1, 2, 0)
    $c = Transpose "$n/value_heads" (Reshape "$n/value_split" $c @($s, 8, 48)) @(1, 0, 2)
    $y = MatMul "$n/mix" (Same Softmax "$n/softmax" @((MatMul "$n/score" $a $b)) @{ axis = -1L }) $c
    $y = Reshape "$n/merge" (Transpose "$n/merge_heads" $y @(1, 0, 2)) @(1, $l, 384)
    return Linear "$n/project" $y "$p.out_proj" $w["$p.out_proj.weight"].Data $w["$p.out_proj.bias"].Data 384 384 $scale
}
function Scaled([string]$n, $y, [string]$p) { if ($Fold) { return $y }; return Same Mul $n @($y, (Param $p @(384))) }
function TransformerLayer([string]$p, $x, $other) {
    $g1 = $null; $g2 = $null
    if ($Fold) { $g1 = $w["$p.gamma_1.scale"].Data; $g2 = $w["$p.gamma_2.scale"].Data; [void]$Used.Add("$p.gamma_1.scale"); [void]$Used.Add("$p.gamma_2.scale") }
    $q = LayerNorm "$p/norm1" $x "$p.norm1"
    if ($other) { $y = Attention "$p/attention" $q (LayerNorm "$p/norm2" $other "$p.norm2") "$p.cross_attn" $g1; $nf = 'norm3' }
    else { $y = Attention "$p/attention" $q $q "$p.self_attn" $g1; $nf = 'norm2' }
    $x = Same Add "$p/add1" @($x, (Scaled "$p/scale1" $y "$p.gamma_1.scale"))
    foreach ($l in 'linear1', 'linear2') { [void]$Used.Add("$p.$l.weight"); [void]$Used.Add("$p.$l.bias") }
    $y = Linear "$p/widen" (LayerNorm "$p/$nf" $x "$p.$nf") "$p.linear1" $w["$p.linear1.weight"].Data $w["$p.linear1.bias"].Data 384 1536
    $y = Linear "$p/narrow" (Same Gelu "$p/gelu" @($y)) "$p.linear2" $w["$p.linear2.weight"].Data $w["$p.linear2.bias"].Data 1536 384 $g2
    $x = Same Add "$p/add2" @($x, (Scaled "$p/scale2" $y "$p.gamma_2.scale"))
    return Normalize "$p/norm_out" $x "$p.norm_out" @(1, 2) @(1, 1, 384)
}

# ---------- the transforms ----------
$n = 4096; $Tau = 2 * [Math]::PI
$Hann = [double[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $Hann[$i] = 0.5 - 0.5 * [Math]::Cos($Tau * $i / $n) }
# A 4096 point transform as a 64 x 64 grid: sample n = 64*a + b, frequency k = c + 64*d.
#   window, 64 point transform down the columns, turn each cell by its twiddle, 64 point transform along the rows.
# Each frame stays in its own 64 x 64 block from start to finish, so any number of frames can be done at a time.
# "Planes" means all real parts, then all imaginary parts.
function Get-FourierMatrices {
    $m = @{}
    foreach ($k in 'Window', 'Cos', 'Sin', 'TwCos', 'TwSin', 'OutWindow') { $m[$k] = [float[]]::new(4096) }
    $m.Rows = [float[]]::new(128 * 64); $m.RowsBack = [float[]]::new(64 * 128); $m.ColsBack = [float[]]::new(64 * 128)
    for ($a = 0; $a -lt 64; $a++) { for ($b = 0; $b -lt 64; $b++) {
            $i = 64 * $a + $b
            $m.Window[$i] = $Hann[$i] / 64
            $m.OutWindow[$i] = $Hann[$i] / 1.5 / 64
            $m.Cos[$i] = [Math]::Cos($Tau * (($a * $b) % 64) / 64); $m.Sin[$i] = - [Math]::Sin($Tau * (($a * $b) % 64) / 64)
            $m.TwCos[$i] = [Math]::Cos($Tau * $a * $b / 4096); $m.TwSin[$i] = [Math]::Sin($Tau * $a * $b / 4096)
            $m.ColsBack[$a * 128 + $b] = $m.Cos[$i]; $m.ColsBack[$a * 128 + 64 + $b] = $m.Sin[$i]
        } }
    for ($b = 0; $b -lt 64; $b++) { for ($d = 0; $d -lt 32; $d++) {
            $u = [Math]::Cos($Tau * (($b * $d) % 64) / 64); $v = [Math]::Sin($Tau * (($b * $d) % 64) / 64)
            $m.Rows[$b * 64 + $d] = $u; $m.Rows[$b * 64 + 32 + $d] = - $v; $m.Rows[(64 + $b) * 64 + $d] = $v; $m.Rows[(64 + $b) * 64 + 32 + $d] = $u
            $m.RowsBack[$d * 128 + $b] = $u; $m.RowsBack[$d * 128 + 64 + $b] = $v; $m.RowsBack[(32 + $d) * 128 + $b] = - $v; $m.RowsBack[(32 + $d) * 128 + 64 + $b] = $u
        } }
    return $m
}
# (re, im) times (c, s) or its mirror image
function Turn([string]$n, $re, $im, $c, $s, [bool]$forward) {
    $rc = Same Mul "$n/re_cos" @($re, $c); $is = Same Mul "$n/im_sin" @($im, $s); $ic = Same Mul "$n/im_cos" @($im, $c); $rs = Same Mul "$n/re_sin" @($re, $s)
    if ($forward) { return @((Same Add "$n/re" @($rc, $is)), (Same Sub "$n/im" @($ic, $rs))) }
    return @((Same Sub "$n/re" @($rc, $is)), (Same Add "$n/im" @($ic, $rs)))
}

# ---------- the model ----------
$Len = 343980; $t = 336; $Stems = 6
$v = [OnnxValue]::new(); $v.Name = 'mix'; $v.Type = 1; $v.Dims = @(1, 2, $Len); $g.Inputs.Add($v); $Shape['mix'] = @(1, 2, $Len)

function Standardize([string]$n, $x, [int[]]$axes) {       # always 32 bit: these sum hundreds of thousands of values
    $script:Wide = $true
    $count = Size $Shape[$x]
    $mean = Average "$n/mean" $x $axes
    $d = Same Sub "$n/centered" @($x, $mean)
    $var = Average "$n/variance" (Same Mul "$n/squared" @($d, $d)) $axes
    $dev = Same Sqrt "$n/deviation" @((Same Mul "$n/unbiased" @($var, (Num ($count / ($count - 1))))))
    $y = Same Div "$n/unit" @($d, (Same Add "$n/deviation_eps" @($dev, (Num 1e-5))))
    $script:Wide = $false
    return @{ Mean = $mean; Dev = $dev; Out = $y }
}

$pad = Emit Pad 'stft/pad' @('mix', (Ints @(0, 0, 1536, 0, 0, 1620))) @(1, 2, 347136) @{ mode = 'reflect' }
$m = Get-FourierMatrices
$hops = Reshape 'stft/hops' $pad @(2, 339, 1024)
$fr = Emit Concat 'stft/frames' @(0..3 | ForEach-Object { Slice "stft/hop$_" $hops 1 $_ ($_ + $t) }) @(2, $t, 4096) @{ axis = 2L }
$f = $t * 2
$x = Same Mul 'stft/windowed' @((Reshape 'stft/grid' (Convert-Real 'stft/half' $fr 10) @($f, 64, 64)), (Const 'stft.window' @(64, 64) $m.Window))
$tc = Const 'twiddle.cos' @(64, 64) $m.TwCos; $ts = Const 'twiddle.sin' @(64, 64) $m.TwSin
$re, $im = Turn 'stft/turn' (MatMul 'stft/columns_re' (Const 'stft.cos' @(64, 64) $m.Cos) $x) (MatMul 'stft/columns_im' (Const 'stft.sin' @(64, 64) $m.Sin) $x) $tc $ts $true
$x = Emit Concat 'stft/planes' @($re, $im) @($f, 64, 128) @{ axis = 2L }
$x = MatMul 'stft/rows' $x (Const 'stft.rows' @(128, 64) $m.Rows)                                  # [frame, c, (re|im) d]
$x = Transpose 'stft/time_last' (Reshape 'stft/flat' $x @(2, $t, 4096)) @(0, 2, 1)
$x = Transpose 'stft/order' (Reshape 'stft/bins' $x @(2, 64, 64, $t)) @(0, 2, 1, 3)
$spec = Reshape 'stft/spectrum' $x @(1, 4, 2048, $t)
$sf = Standardize 'spectrum' (Convert-Real 'spectrum/full' $spec 1) @(1, 2, 3)
$st = Standardize 'waveform' 'mix' @(1, 2)
$x = Convert-Real 'spectrum/half' $sf.Out 10
$xt = Reshape 'waveform/image' (Convert-Real 'waveform/half' $st.Out 10) @(1, 2, 1, $Len)

$skips = @(); $skipsT = @(); $lengths = @()
foreach ($i in 0..3) {
    $lengths += $Shape[$xt][3]
    $xt = Encoder "tencoder.$i" $xt $false; $skipsT += $xt
    $x = Encoder "encoder.$i" $x $true
    if ($i -eq 0) {
        [void]$Used.Add('freq_emb.embedding.weight')
        $e = ConvertTo-Transposed $w['freq_emb.embedding.weight'].Data 512 48; for ($j = 0; $j -lt $e.Length; $j++) { $e[$j] = $e[$j] * 10 * 0.2 }
        $x = Same Add 'encoder.0/frequency' @($x, (Const 'freq_emb' @(1, 48, 512, 1) $e))
    }
    $skips += $x
}

# sine positions: one table for time, one for time and frequency
$pt = [float[]]::new(1344 * 384); for ($p = 0; $p -lt 1344; $p++) { for ($i = 0; $i -lt 192; $i++) { $a = $p / [Math]::Pow(10000, $i / 191); $pt[$p * 384 + $i] = [Math]::Cos($a); $pt[$p * 384 + 192 + $i] = [Math]::Sin($a) } }
$pf = [float[]]::new(2688 * 384)
for ($i = 0; $i -lt 96; $i++) {
    $f = [Math]::Exp(2 * $i * - ([Math]::Log(10000) / 192))
    for ($t1 = 0; $t1 -lt $t; $t1++) { for ($fq = 0; $fq -lt 8; $fq++) {
            $o = ($t1 * 8 + $fq) * 384
            $pf[$o + 2 * $i] = [Math]::Sin($t1 * $f); $pf[$o + 2 * $i + 1] = [Math]::Cos($t1 * $f); $pf[$o + 192 + 2 * $i] = [Math]::Sin($fq * $f); $pf[$o + 193 + 2 * $i] = [Math]::Cos($fq * $f)
        } }
}
$x = Reshape 'crosstransformer/tokens' (Transpose 'crosstransformer/to_tokens' $x @(0, 3, 2, 1)) @(1, 2688, 384)
$x = Same Add 'crosstransformer/positions' @((LayerNorm 'crosstransformer/norm_in' $x 'crosstransformer.norm_in'), (Const 'positions' @(1, 2688, 384) $pf))
$xt = Reshape 'crosstransformer/tokens_t' (Transpose 'crosstransformer/to_tokens_t' $xt @(0, 2, 3, 1)) @(1, 1344, 384)
$xt = Same Add 'crosstransformer/positions_t' @((LayerNorm 'crosstransformer/norm_in_t' $xt 'crosstransformer.norm_in_t'), (Const 'positions_t' @(1, 1344, 384) $pt))
foreach ($i in 0..4) {
    if ($i % 2) { $old = $x; $x = TransformerLayer "crosstransformer.layers.$i" $x $xt; $xt = TransformerLayer "crosstransformer.layers_t.$i" $xt $old }
    else { $x = TransformerLayer "crosstransformer.layers.$i" $x $null; $xt = TransformerLayer "crosstransformer.layers_t.$i" $xt $null }
}
$x = Transpose 'crosstransformer/from_tokens' (Reshape 'crosstransformer/grid' $x @(1, $t, 8, 384)) @(0, 3, 2, 1)
$xt = Transpose 'crosstransformer/from_tokens_t' (Reshape 'crosstransformer/grid_t' $xt @(1, 1, 1344, 384)) @(0, 3, 1, 2)

foreach ($i in 0..3) {
    $x = Decoder "decoder.$i" $x $skips[3 - $i] 0 $true ($i -eq 3)
    $xt = Decoder "tdecoder.$i" $xt $skipsT[3 - $i] $lengths[3 - $i] $false ($i -eq 3)
}

$k = $Stems * 2
$sdev = Convert-Real 'spectrum/deviation_half' $sf.Dev 10; $smean = Convert-Real 'spectrum/mean_half' $sf.Mean 10
$x = Same Add 'istft/offset' @((Same Mul 'istft/loudness' @($x, $sdev)), $smean)
$f = $k * $t
$x = Transpose 'istft/order' (Reshape 'istft/bins' $x @($k, 64, 64, $t)) @(0, 2, 1, 3)
$x = Transpose 'istft/time_first' (Reshape 'istft/flat' $x @($k, 4096, $t)) @(0, 2, 1)
$wt = [float[]]::new(4096); [Array]::Fill($wt, [float]2); $wt[0] = 1; $wt[32] = 1       # half the spectrum is stored, so it counts twice, except the constant term
$x = Same Mul 'istft/weighted' @((Reshape 'istft/planes' $x @($f, 64, 64)), (Const 'istft.weight' @(64, 64) $wt))
$x = MatMul 'istft/rows' $x (Const 'istft.rows' @(64, 128) $m.RowsBack)                            # [frame, c, (re|im) b]
$re, $im = Turn 'istft/turn' (Slice 'istft/re' $x 2 0 64) (Slice 'istft/im' $x 2 64 128) $tc $ts $false
$x = MatMul 'istft/columns' (Const 'istft.columns' @(64, 128) $m.ColsBack) (Emit Concat 'istft/stack' @($re, $im) @($f, 128, 64) @{ axis = 1L })
$fr = Reshape 'istft/frames' (Same Mul 'istft/windowed' @($x, (Const 'istft.window' @(64, 64) $m.OutWindow))) @($k, $t, 4096)
$sum = $null
foreach ($j in 0..3) {
    $piece = Slice "istft/piece$j" $fr 2 (1024 * $j) (1024 * ($j + 1))
    $piece = Emit Pad "istft/shift$j" @($piece, (Ints @(0, $j, 0, 0, (3 - $j), 0))) @($k, 339, 1024) @{ mode = 'constant' }
    $sum = if ($sum) { Same Add "istft/overlap$j" @($sum, $piece) } else { $piece }
}
$x = Reshape 'istft/line' $sum @($k, 347136)
$x = Reshape 'istft/stems' (Slice 'istft/trim' $x 1 1536 (1536 + $Len)) @(1, $Stems, 2, $Len)
$tdev = Convert-Real 'waveform/deviation_half' $st.Dev 10; $tmean = Convert-Real 'waveform/mean_half' $st.Mean 10
$xt = Reshape 'waveform/stems' $xt @(1, $Stems, 2, $Len)
$xt = Same Add 'waveform/offset' @((Same Mul 'waveform/loudness' @($xt, $tdev)), $tmean)
$x = Convert-Real 'stems_full' (Same Add 'stems_sum' @($x, $xt)) 1
$last = $g.Nodes[$g.Nodes.Count - 1]; $last.Out = @('stems')
$v = [OnnxValue]::new(); $v.Name = 'stems'; $v.Type = 1; $v.Dims = @(1, $Stems, 2, $Len); $g.Outputs.Add($v)

$left = @($w.Keys | Where-Object { !$Used.Contains($_) }); if ($left) { throw "weights never used: $($left -join ', ')" }
# every tensor's shape goes into the file, so a compiler has nothing to work out
foreach ($n in $g.Nodes) {
    if ($n.Out[0] -eq 'stems') { continue }
    $v = [OnnxValue]::new(); $v.Name = $n.Out[0]; $v.Dims = [object[]]$Shape[$n.Out[0]]; $v.Type = $Type[$n.Out[0]]; $g.Shapes[$v.Name] = $v
}
Write-Onnx $g $out
if ($Report) { $Stat | Export-Csv $Report }
"{0}: {1} operations, {2} tensors, {3:n1} billion multiplies, {4:n0} MB" -f (Split-Path $out -Leaf), $g.Nodes.Count, $g.Tensors.Count, (($Stat | Measure-Object Macs -Sum).Sum / 1e9), ((Get-Item $out).Length / 1e6)
}
# ---- running it ----
# ONNX Runtime's two files and the one of Microsoft's that it is built on, taken out of their packages on nuget.org without downloading the other platforms (185 MB): where the packed
# file starts, how many bytes it is, and the SHA-256 of what must come out.
$script:RuntimeFiles = @{
    'tensors'     = 'system.numerics.tensors', '9.0.0', 'System.Numerics.Tensors.dll', 41955, 132042, '0E59EB423D5A7D82998A0537653565D05033B07C606D59ED0756C2FF028343DA'
    'managed'     = 'microsoft.ml.onnxruntime.managed', '1.32.0', 'Microsoft.ML.OnnxRuntime.dll', 184257, 97874, 'E05BC3AF19364B5CB8DA143A3E0F295E1A277F035DB52DF6AA3FDA3CE4202158'
    'win-x64'     = 'microsoft.ml.onnxruntime', '1.32.0', 'onnxruntime.dll', 171375657, 7192376, '348C3D29D6995EEE37E3451825EADDB7EA7400BE3AFDA6CA2286B12BC775F042'
    'win-arm64'   = 'microsoft.ml.onnxruntime', '1.32.0', 'onnxruntime.dll', 159012461, 6884614, 'D9DB6113549A3BD1EAE55DBCB96BD95EE1F35C2823F39A42972664ABAB6517D2'
    'linux-x64'   = 'microsoft.ml.onnxruntime', '1.32.0', 'libonnxruntime.so', 132385594, 13161265, '4213D6D8C42AC4754865849CB139D31FC39127DB6A326BABF90BBC81A6EB52FC'
    'linux-arm64' = 'microsoft.ml.onnxruntime', '1.32.0', 'libonnxruntime.so', 121475244, 10908162, 'FD1DB07C49CB1AD11370EF4393A405EEF959FA9622FB5B2880F85D025757E719'
    'osx-arm64'   = 'microsoft.ml.onnxruntime', '1.32.0', 'libonnxruntime.dylib', 145548702, 13463688, '21FF304871400E846A30C8A1165D15173ADD56598AFB45F98227E2DFC716A497'
}
function Get-RuntimeFile([string]$What, [string]$Folder) {
    $package, $version, $name, $from, $bytes, $hash = $script:RuntimeFiles[$What]; $path = Join-Path $Folder $name
    if (Test-Path -LiteralPath $path) { if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $hash) { return $path }; Remove-Item -LiteralPath $path }
    $null = [IO.Directory]::CreateDirectory($Folder); $part = "$path.$PID.part"
    $web = [Net.Http.HttpClient]::new(); $web.Timeout = [TimeSpan]::FromMinutes(15)
    try {
        $ask = [Net.Http.HttpRequestMessage]::new('Get', "https://api.nuget.org/v3-flatcontainer/$package/$version/$package.$version.nupkg")
        $ask.Headers.Range = [Net.Http.Headers.RangeHeaderValue]::new($from, $from + $bytes - 1)
        $said = $web.Send($ask)
        if ([int]$said.StatusCode -ne 206) { throw "nuget.org answered $([int]$said.StatusCode) to a request for part of $package $version." }
        $flat = [IO.Compression.DeflateStream]::new($said.Content.ReadAsStream(), [IO.Compression.CompressionMode]::Decompress); $out = [IO.File]::Create($part)
        try { $flat.CopyTo($out) } finally { $out.Dispose(); $flat.Dispose() }
    } finally { $web.Dispose() }
    if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $hash) { Remove-Item -LiteralPath $part; throw "$name did not arrive intact from nuget.org. Run this again." }
    [IO.File]::Move($part, $path, $true)
    return $path
}

function Import-Runtime([string]$Folder) {
    $system = if ($IsWindows) { 'win' } elseif ($IsMacOS) { 'osx' } else { 'linux' }
    $what = "$system-$([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant())"
    if (!$script:RuntimeFiles.ContainsKey($what)) { throw "ONNX Runtime 1.32 has no build for this computer ($what)." }
    $kept = Join-Path $Folder "onnxruntime-1.32.0-$what"
    $tensors = Get-RuntimeFile tensors $kept; $managed = Get-RuntimeFile managed $kept; $native = Get-RuntimeFile $what $kept
    if (-not ('Microsoft.ML.OnnxRuntime.InferenceSession' -as [type])) {
        $null = [Runtime.InteropServices.NativeLibrary]::Load($native)
        $null = [Reflection.Assembly]::LoadFrom($tensors); $null = [Reflection.Assembly]::LoadFrom($managed)
    }
}
function New-Session([string]$Model, [int]$Threads) {
    $o = [Microsoft.ML.OnnxRuntime.SessionOptions]::new()
    $o.AddSessionConfigEntry('session.intra_op.allow_spinning', '0')      # the threads that finish the stems need the cores in between
    $o.IntraOpNumThreads = $Threads; $o.GraphOptimizationLevel = 'ORT_ENABLE_ALL'; $o.LogSeverityLevel = 'ORT_LOGGING_LEVEL_ERROR'
    return [Microsoft.ML.OnnxRuntime.InferenceSession]::new($Model, $o)
}

# Folder: where the runtime and the written model stay for next time.
function Open-DemucsProcessor([string]$Weights, [string]$Folder, [int]$Threads = 0) {
    Import-Runtime $Folder
    $model = Join-Path $Folder 'htdemucs_6s-1.onnx'          # a new number when New-DemucsGraph changes what it writes
    if (!(Test-Path -LiteralPath $model)) {
        $part = "$model.$PID.part"; $null = New-DemucsGraph -Weights $Weights -Out $part
        [IO.File]::Move($part, $model, $true)
    }
    return New-Session $model $Threads
}
# 343,980 numbers for the left channel and then for the right, at mean 0 and spread 1. Hands back the same for each of the six stems.
function Invoke-DemucsProcessor($Session, [float[]]$Mix, [int]$Size = 343980) {
    $in = [System.Collections.Generic.List[Microsoft.ML.OnnxRuntime.NamedOnnxValue]]::new()
    $in.Add([Microsoft.ML.OnnxRuntime.NamedOnnxValue]::CreateFromTensor[float]('mix', [Microsoft.ML.OnnxRuntime.Tensors.DenseTensor[float]]::new([Memory[float]]::new($Mix), [int[]]@(1, 2, $Size), $false)))
    $got = $Session.Run($in)
    try { return , $got[0].AsTensor[float]().Buffer.ToArray() } finally { $got.Dispose() }
}
function Close-DemucsProcessor($Session) { $Session.Dispose() }
