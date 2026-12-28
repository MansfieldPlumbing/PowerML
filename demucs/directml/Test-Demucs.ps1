<#
.SYNOPSIS
Checks Demucs.ps1 against a real DirectML with no weights and no song. Runs on Microsoft's software renderer too.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Test-Demucs.ps1 -AdapterIndex 1
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Test-Demucs.ps1 -Split -AdapterIndex 1
.PARAMETER AdapterIndex
Which graphics card, counting from 0. Left out, it picks the one with the most memory. The software renderer has to be asked for by number.
.PARAMETER Software
Uses Microsoft's software renderer, whichever number it has.
.PARAMETER Split
Takes DirectML's SPLIT apart: which half each reader gets, in graphs that differ in one thing at a time. Reports, and fails nothing.
#>
#requires -Version 7.4
param([int] $AdapterIndex = -1, [switch] $Software, [switch] $Split)
$which = $AdapterIndex; $soft = $Software; $study = $Split
. (Join-Path $PSScriptRoot 'Demucs.ps1')
$ErrorActionPreference = 'Stop'

function Open-Card {
    if (-not $soft) { return [D3D12Context]::new($which) }
    for ($i = 0; $i -lt 16; $i++) { $c = [D3D12Context]::new($i); if ($c.AdapterInfo.Flags -band 2) { return $c }; $c.Dispose() }
}

# SPLIT with parts of any size, described the way DmlGraph.Split does it
function Add-Split($g, $x, [uint[]] $parts, [uint] $axis) {
    $outs = [DmlTensorSpec[]]@(foreach ($p in $parts) { $s = [uint[]]$x.Spec.Sizes.Clone(); $s[$axis] = $p; [DmlGraph]::MakeSpec(1, 0, $s, $null) })
    $list = $g.Ctx.Arena.Alloc(16 * $outs.Count); for ($i = 0; $i -lt $outs.Count; $i++) { $g.WriteTensorDescAt([IntPtr]::Add($list, 16 * $i), $outs[$i]) }
    $d = $g.Ctx.Arena.Alloc(32)
    [NativeArena]::WP($d, 0, $g.AllocTensorDesc($x.Spec)); [NativeArena]::W32($d, 8, [uint]$outs.Count); [NativeArena]::WP($d, 16, $list); [NativeArena]::W32($d, 24, $axis)
    return , $g.AddNode(62, $d, [DmlTensorRef[]]@($x), $outs)
}
# the same parts worked out here
function Get-Parts([float[]] $x, [int[]] $sizes, [int[]] $parts, [int] $axis) {
    $inner = 1; for ($i = $axis + 1; $i -lt $sizes.Count; $i++) { $inner *= $sizes[$i] }
    $outer = [int]($x.Length / $inner / $sizes[$axis]); $from = 0
    $all = foreach ($p in $parts) {
        $y = [float[]]::new($outer * $p * $inner)
        for ($o = 0; $o -lt $outer; $o++) { [Array]::Copy($x, ($o * $sizes[$axis] + $from) * $inner, $y, $o * $p * $inner, $p * $inner) }
        $from += $p; , $y
    }
    return , @($all)
}
function Get-Sigmoid([float[]] $a) { $y = [float[]]::new($a.Length); for ($i = 0; $i -lt $y.Length; $i++) { $y[$i] = 1 / (1 + [Math]::Exp(-$a[$i])) }; return , $y }
function Get-Product([float[]] $a, [float[]] $b) { $y = [float[]]::new($a.Length); for ($i = 0; $i -lt $y.Length; $i++) { $y[$i] = $a[$i] * $b[$i] }; return , $y }
function Get-Sum([float[]] $a, [float[]] $b) { $y = [float[]]::new($a.Length); for ($i = 0; $i -lt $y.Length; $i++) { $y[$i] = $a[$i] + $b[$i] }; return , $y }

# changes every tensor description of the operators used here, after the graph is written and before DirectML sees it
function Edit-Tensors($g, [scriptblock] $change) {
    foreach ($n in $g.Nodes) {
        $d = $n.OpDescPtr; $one = switch ([int]$n.OpType) {
            62 { [NativeArena]::RP($d, 0); $l = [NativeArena]::RP($d, 16); for ($i = 0; $i -lt [NativeArena]::R32($d, 8); $i++) { [IntPtr]::Add($l, 16 * $i) } }
            63 { [NativeArena]::RP($d, 16); $l = [NativeArena]::RP($d, 8); for ($i = 0; $i -lt [NativeArena]::R32($d, 0); $i++) { [IntPtr]::Add($l, 16 * $i) } }
            { $_ -in 47, 1 } { [NativeArena]::RP($d, 0); [NativeArena]::RP($d, 8) }
            { $_ -in 24, 4 } { [NativeArena]::RP($d, 0); [NativeArena]::RP($d, 8); [NativeArena]::RP($d, 16) }
            default { throw "Edit-Tensors doesn't know operator $($n.OpType)." }
        }
        foreach ($t in $one) { & $change $g ([NativeArena]::RP($t, 8)) }
    }
}
$align0 = { param($g, $b) [NativeArena]::W32($b, 40, 0) }
$strides = { param($g, $b)
    $n = [int][NativeArena]::R32($b, 8); $s = [NativeArena]::RP($b, 16); $w = [uint[]]::new($n); [uint]$run = 1
    for ($i = $n - 1; $i -ge 0; $i--) { $w[$i] = $run; $run *= [NativeArena]::R32($s, 4 * $i) }
    [NativeArena]::WP($b, 24, $g.Ctx.Arena.UInt32Array($w)) }

function Copy-Tensor($g, $x) { return $g.Permute($x, $x.Spec.Sizes, [DemucsGraph]::Packed($x.Spec.Sizes)) }      # IDENTITY
function Get-SplitCases {
    $two = 1, 1; $s = 1, 2, 3, 4
    $both = { param($g, $h) $h[0], $h[1] }; $bothWant = { param($p) , $p[0]; , $p[1] }
    $gate = { param($g, $h) , $g.Times($h[1], $g.Sigmoid($h[0])) }; $gateWant = { param($p) , (Get-Product $p[1] (Get-Sigmoid $p[0])) }
    $case = { param($name, $sizes, $axis, $parts, $make, $want, $flags = 0, $edit = $null, $alone = $false, $first = $false)
        [pscustomobject]@{ Name = $name; Sizes = [uint[]]$sizes; Axis = $axis; Parts = [int[]]$parts; Make = $make; Want = $want; Flags = $flags; Edit = $edit; Alone = $alone; First = $first } }
    & $case 'SPLIT by itself, compiled with no graph' $s 1 $two $both $bothWant -alone $true
    & $case 'SPLIT alone in a graph, both halves out' $s 1 $two $both $bothWant
    & $case 'the same, second half first' $s 1 $two { param($g, $h) $h[1], $h[0] } { param($p) , $p[1]; , $p[0] }
    & $case 'only the first half out' $s 1 $two { param($g, $h) , $h[0] } { param($p) , $p[0] }
    & $case 'only the second half out' $s 1 $two { param($g, $h) , $h[1] } { param($p) , $p[1] }
    & $case 'each half through an IDENTITY' $s 1 $two { param($g, $h) (Copy-Tensor $g $h[0]), (Copy-Tensor $g $h[1]) } $bothWant
    & $case 'each half through a SIGMOID' $s 1 $two { param($g, $h) $g.Sigmoid($h[0]), $g.Sigmoid($h[1]) } { param($p) , (Get-Sigmoid $p[0]); , (Get-Sigmoid $p[1]) }
    & $case 'only the second half used, by a SIGMOID' $s 1 $two { param($g, $h) , $g.Sigmoid($h[1]) } { param($p) , (Get-Sigmoid $p[1]) }
    & $case 'second x sigmoid(first)' $s 1 $two $gate $gateWant
    & $case 'first x sigmoid(second), as in the model' $s 1 $two { param($g, $h) , $g.Times($h[0], $g.Sigmoid($h[1])) } { param($p) , (Get-Product $p[0] (Get-Sigmoid $p[1])) }
    & $case 'first + second' $s 1 $two { param($g, $h) , $g.Plus($h[0], $h[1]) } { param($p) , (Get-Sum $p[0] $p[1]) }
    & $case 'first x second' $s 1 $two { param($g, $h) , $g.Times($h[0], $h[1]) } { param($p) , (Get-Product $p[0] $p[1]) }
    & $case 'JOIN of second and first' $s 1 $two { param($g, $h) , $g.Join(@($h[1], $h[0]), 1) } { param($p) , [float[]]($p[1] + $p[0]) }
    & $case "Demucs.ps1's own test: JOIN of the gate and the first" $s 1 $two { param($g, $h) , $g.Join(@($g.Times($h[1], $g.Sigmoid($h[0])), $h[0]), 1) } { param($p) , [float[]]((Get-Product $p[1] (Get-Sigmoid $p[0])) + $p[0]) }
    & $case 'the gate, after an operator and not a graph input' $s 1 $two $gate $gateWant -first $true
    & $case 'the gate, SPLIT along the last axis' (1, 1, 3, 8) 3 (4, 4) $gate $gateWant
    & $case 'the gate, SPLIT along axis 2' (1, 3, 8, 4) 2 (4, 4) $gate $gateWant
    & $case 'the gate, larger' (1, 96, 32, 64) 1 (48, 48) $gate $gateWant
    & $case 'unequal parts, 1 and 2, both out' (1, 3, 3, 4) 1 (1, 2) $both $bothWant
    & $case 'unequal parts, each through a SIGMOID' (1, 3, 3, 4) 1 (1, 2) { param($g, $h) $g.Sigmoid($h[0]), $g.Sigmoid($h[1]) } { param($p) , (Get-Sigmoid $p[0]); , (Get-Sigmoid $p[1]) }
    & $case 'three parts, each through a SIGMOID' (1, 3, 3, 4) 1 (1, 1, 1) { param($g, $h) foreach ($q in $h) { $g.Sigmoid($q) } } { param($p) foreach ($q in $p) { , (Get-Sigmoid $q) } }
    & $case 'the gate, promising no alignment' $s 1 $two $gate $gateWant -edit $align0
    & $case 'the gate, strides written out' $s 1 $two $gate $gateWant -edit $strides
    & $case 'the gate, factors the other way round' $s 1 $two { param($g, $h) , $g.Times($g.Sigmoid($h[0]), $h[1]) } $gateWant
    & $case 'second + sigmoid(first)' $s 1 $two { param($g, $h) , $g.Plus($h[1], $g.Sigmoid($h[0])) } { param($p) , (Get-Sum $p[1] (Get-Sigmoid $p[0])) }
    & $case 'sigmoid(second) x sigmoid(first)' $s 1 $two { param($g, $h) , $g.Times($g.Sigmoid($h[1]), $g.Sigmoid($h[0])) } { param($p) , (Get-Product (Get-Sigmoid $p[1]) (Get-Sigmoid $p[0])) }
    & $case 'the gate, an IDENTITY before the SIGMOID' $s 1 $two { param($g, $h) , $g.Times($h[1], $g.Sigmoid((Copy-Tensor $g $h[0]))) } $gateWant
    & $case 'the gate, an IDENTITY on the other factor' $s 1 $two { param($g, $h) , $g.Times((Copy-Tensor $g $h[1]), $g.Sigmoid($h[0])) } $gateWant
    & $case 'the gate, each half from its own SPLIT' $s 1 $two { param($g, $h, $x) , $g.Times($h[1], $g.Sigmoid((Add-Split $g $x @(1, 1) 1)[0])) } $gateWant
    & $case 'the gate, on two of three parts' (1, 3, 3, 4) 1 (1, 1, 1) { param($g, $h) , $g.Times($h[2], $g.Sigmoid($h[0])) } { param($p) , (Get-Product $p[2] (Get-Sigmoid $p[0])) }
    & $case "the gate, driver's own kernels off" $s 1 $two $gate $gateWant -flags 2
}

function Test-SplitCase($gpu, $t) {
    $n = 1; foreach ($v in $t.Sizes) { $n *= $v }; $r = [Random]::new(7); $x = [float[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $x[$i] = $r.NextDouble() * 2 - 1 }
    $none = New-Inputs @{}; $g = [DemucsGraph]::new($gpu, $none); $g.ExecutionFlags = $t.Flags; $g.Alone = $t.Alone; $g.Label = $t.Name
    $in = $g.Input('x', $t.Sizes, 1); if ($t.First) { $in = (Copy-Tensor $g $in) }
    foreach ($o in (& $t.Make $g (Add-Split $g $in $t.Parts $t.Axis) $in)) { $g.Outputs.Add($o) }
    if ($t.Edit) { Edit-Tensors $g $t.Edit }
    $c = $g.Compile($none)
    try { $c.Run((New-Inputs @{ x = (ConvertTo-Bytes $x) })); $got = @(for ($i = 0; $i -lt $g.Outputs.Count; $i++) { , (ConvertTo-Floats $c.ReadOutput($i)) }) } finally { $c.Dispose() }
    $parts = Get-Parts $x $t.Sizes $t.Parts $t.Axis; $k = $parts.Count
    $score = { param($p) $w = @(& $t.Want $p); $low = 200; for ($i = 0; $i -lt $w.Count; $i++) { $low = [Math]::Min($low, (Get-Match $w[$i] $got[$i])) }; $low }
    $db = & $score $parts
    if ($db -ge 80) { return "  ok      {0,4:n0} dB  {1}" -f $db, $t.Name }
    $why = 'fits no mix-up of whole parts'      # which part would each reader have to get for these numbers to come out?
    if (@($t.Parts | Select-Object -Unique).Count -eq 1) {
        for ($m = 0; $m -lt [Math]::Pow($k, $k); $m++) {
            $map = @(for ($i = 0; $i -lt $k; $i++) { [int]([Math]::Floor($m / [Math]::Pow($k, $i)) % $k) })
            if ((& $score @(foreach ($q in $map) { , $parts[$q] })) -ge 80) { $why = 'readers of part ' + ((0..($k - 1) | ForEach-Object { "$($_ + 1) got part $($map[$_] + 1)" }) -join ', of part '); break }
        }
    }
    return "  WRONG   {0,4:n0} dB  {1}: {2}" -f $db, $t.Name, $why
}

$gpu = Open-Card; $bad = 0
try {
    "PowerShell $($PSVersionTable.PSVersion), $([Environment]::OSVersion.VersionString)"; Write-CardLine $gpu
    if ($study) {
        ''; "DirectML's SPLIT, one graph at a time"
        foreach ($t in Get-SplitCases) { try { Test-SplitCase $gpu $t } catch { "  FAILED           $($t.Name): $($_.Exception.Message)" } }
        return
    }
    ''; 'One small sum for every operator'
    Test-Operators $gpu; $bad += $script:WrongSums
    ''; 'The answer key never uses the operator under test'
    [DemucsGraph]::UseSplit = $true; $steps = [DemucsModel]::Steps(); $none = New-Inputs @{}; $tested = 0
    foreach ($s in $steps) {
        $tested += @([DemucsModel]::Graph($gpu, $none, @(, $s), $s[2]).Nodes | Where-Object OpType -EQ 62).Count
        $key = @((New-RightGraph $gpu $none $s).Nodes | Where-Object OpType -EQ 62).Count
        if ($key) { $bad++; "  WRONG   the key for $($s[0]) has $key SPLIT" }
    }
    if (-not $tested) { $bad++; '  WRONG   -UseSplit puts no SPLIT in the model, so it tests nothing' }
    if (-not [DemucsGraph]::UseSplit) { $bad++; '  WRONG   working out the key turned -UseSplit off' }
    [DemucsGraph]::UseSplit = $false
    if (@($steps | ForEach-Object { [DemucsModel]::Graph($gpu, $none, @(, $_), $_[2]).Nodes } | Where-Object OpType -EQ 62).Count) { $bad++; '  WRONG   the model uses SPLIT without being asked' }
    "  $tested SPLIT in the model with -UseSplit, none in the key"
    ''; if ($bad) { "$bad WRONG" } else { 'ALL RIGHT' }
} finally { $gpu.Dispose() }
if ($bad) { exit 1 }
