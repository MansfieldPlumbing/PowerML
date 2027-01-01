#requires -Version 7.7
<#
.SYNOPSIS
Reference values for layers of Bonsai, step by step, for the chip to be held against. No phone.
.DESCRIPTION
-Layers says which: as given, layer 0 (recurrent) and layer 3 (full attention). Each on two blocks of 64 tokens in a row, so that what a layer hands on to
the next block is checked too. The input is the first 128 tokens of passage.txt; a layer gets what the exact layers before it make of them.

Two sets of values for each layer. "exact": double precision, nothing rounded, exact SiLU, exp and sigmoid. "coded": the same, but each ternary
matrix takes its inputs as the matrix unit does, a row of whole numbers from -127 to 127 times the row's largest over 127. Its codes (.i8), the
rows' steps (.f64) and the folded whole numbers N (.i32, sum = N 2^(least - 25)) are exact: a chip that is given the same codes has to give the
same N, to the bit. Everything else is .f32, rows of 64 after each other.

The exact set is itself checked against qwen/Layers.ps1, PowerML's own layer in 32-bit floating point.
Weights: qwen/Convert-BonsaiGguf.ps1 -Weights <folder> -Fetch. Values go into -Out, outside what git tracks; reference.csv has their SHA-256.
-Steps keeps only the files of these names in the table that is written (x, x1, x2, ...); the folder always gets all of them, about 150 MB a layer.
.EXAMPLE
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values
.EXAMPLE
./experiments/bonsai-layer-reference/New-LayerReference.ps1 -Weights ../bonsai-gguf -Out build/bonsai-layer-reference/values -Layers (0..15).ForEach({ 4 * $_ + 3 }) -Steps x, x1, x2 -Table attention.csv
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Out, [string]$Table, [ValidateRange(0, 63)][int[]]$Layers = @(0, 3), [string[]]$Steps, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $given = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Table = $Table; Threads = $Threads; Here = $PSScriptRoot; Layers = @($Layers | Sort-Object -Unique); Steps = $Steps }
$null = New-Item -ItemType Directory -Force $Out; $given.Out = (Resolve-Path -LiteralPath $Out).Path; $given.Root = Split-Path (Split-Path $PSScriptRoot)
. "$($given.Root)/qwen/Qwen.ps1"; Import-Qwen; . "$($given.Root)/src/hexagon/PowerML.Psc.ps1"; $psc = Get-PowerMLPsc $given.Root
$clock = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock.Elapsed.TotalSeconds, $text) }
$source = "$($given.Here)/Layer.Arithmetic.ps1"; $dll = "$($given.Root)/build/bonsai-layer-reference/$((Get-FileHash $source).Hash.Substring(0, 16))-$($psc.SHA256.Substring(0, 16)).dll"; $null = New-Item -ItemType Directory -Force (Split-Path $dll)
if (!(Test-Path -LiteralPath $dll)) {
    $said = & (Get-Process -Id $PID).Path -NoProfile -Command { param($psc, $source, $dll) & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName BonsaiPlain } -args $psc.Path, $source, $dll 2>&1
    if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile the reference: $($said | Out-String)" }
}
$P = [Reflection.Assembly]::LoadFrom($dll).GetType('BonsaiPlain', $true); $file = ([type]'Safetensors')::Open("$($given.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])")
$find = { param($name) $file.Find($name) ?? $(throw "The weights have no $name.") }
function Get-Numbers([string]$name) { $t = & $find $name; , [double[]]$P::Wide($t.Floats(0, $t.Count())) }
function Invoke-Each([int]$count, [scriptblock]$do, [hashtable]$with) {
    # -Parallel takes the block as text: its numbers come in $with
    $text = $do.ToString(); 0..($count - 1) | ForEach-Object -ThrottleLimit $given.Threads -Parallel { $P = $using:P; $w = $using:with; & ([scriptblock]::Create($using:text)) $_ }
}
$matrices = @{}
function Get-Matrix([string]$name) {
    if (!$matrices.ContainsKey($name)) {
        $t = & $find "$name.weight"; $outputs = [int]$t.Dimensions[0]; $groups = [int]$t.Dimensions[1]; $raw = $t.Bytes(0, $t.Length)
        $m = @{ Name = $name; Outputs = $outputs; Inputs = 128 * $groups; T = [sbyte[]]::new([long]$outputs * 128 * $groups); S = $P::Scales($raw, $outputs * $groups); Least = [int[]]::new($outputs) }
        Invoke-Each $given.Threads { param($i) $P::Codes($w.Raw, $w.Groups, $w.T, [int][Math]::Floor($w.Outputs * $i / $w.Of), [int][Math]::Floor($w.Outputs * ($i + 1) / $w.Of)) } @{ Raw = $raw; Groups = $groups; T = $m.T; Outputs = $outputs; Of = $given.Threads }
        $m.Most = $P::Least($m.S, $groups, $m.Least); $matrices[$name] = $m
    }
    $matrices[$name]
}
# z: rows of 64, turned (Spin), or codes. Returns sums, rows of 64.
function Invoke-Matrix($m, [double[]]$z) {
    $y = [double[]]::new(64 * $m.Outputs); $about = $P::About($z)
    Invoke-Each $given.Threads { param($i) $m = $w.M; $P::Ternary($m.T, $m.S, $m.Outputs, $m.Inputs, $w.Z, $w.Y, [int][Math]::Floor($m.Outputs * $i / $w.Of), [int][Math]::Floor($m.Outputs * ($i + 1) / $w.Of)) } @{ M = $m; Z = $about; Y = $y; Of = $given.Threads }
    , $y
}
$rows = [Collections.Generic.List[object]]::new(); $exact = @{}
function Save-Bytes([string]$name, [byte[]]$b, [string]$shape, [string]$what, $range, $off) {
    $path = "$($given.Out)/$name"; $null = New-Item -ItemType Directory -Force (Split-Path $path); [IO.File]::WriteAllBytes($path, $b)
    $rows.Add([pscustomobject][ordered]@{ File = $name; Shape = $shape; What = $what; Smallest = $range ? $range[0].ToString('R') : ''; Largest = $range ? $range[1].ToString('R') : ''; RootMeanSquare = $range ? $range[2].ToString('R') : ''; RelativeRms = $off ? $off[0].ToString('0.0e+0') : ''; WorstOfRowPeak = $off ? $off[1].ToString('0.0e+0') : ''; SHA256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)) })
}
function Save-Step($c, [string]$name, [double[]]$x, [int]$width, [string]$what) {
    if (!$c.Save) { return }
    $f = $P::Single($x); $b = [byte[]]::new(4 * $f.Length); [Buffer]::BlockCopy($f, 0, $b, 0, $b.Length); $key = "$($c.Layer)-$($c.Block)-$name"; $off = $null
    if ($c.Coded) { $off = $P::Off($exact[$key], $x, $width) } else { $exact[$key] = $x }
    Save-Bytes "layer$($c.Layer)/block$($c.Block)/$($c.Coded ? 'coded' : 'exact')/$name.f32" $b "$($x.Length / $width) x $width" $what ($P::Range($x)) $off
}
# Turned inputs, and as codes with their steps when the set is the coded one
function Get-Turned($c, [string]$name, [double[]]$x, [double[]]$signs, [string]$what) {
    $z = $P::Spin($x, $signs); Save-Step $c "$name-turned" $z $signs.Length "$what, times signs and through the transform"
    if (!$c.Coded) { return @{ Z = $z } }
    $steps = [double[]]::new(64); $codes = $P::Coded($z, $steps); $b = [byte[]]::new($codes.Length); for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [byte]([int]$codes[$i] -band 255) }
    if ($c.Save) { $at = "layer$($c.Layer)/block$($c.Block)/coded/$name-turned"; Save-Bytes "$at.i8" $b "64 x $($signs.Length)" "its codes, -127 to 127"; $s = [byte[]]::new(512); [Buffer]::BlockCopy($steps, 0, $s, 0, 512); Save-Bytes "$at-steps.f64" $s '64' 'what a code of 1 is worth in each row' }
    @{ Z = $codes; Steps = $steps }
}
function Get-Product($c, [string]$name, [string]$matrix, $z, [string]$what) {
    $m = Get-Matrix $matrix; $y = Invoke-Matrix $m $z.Z
    if ($c.Coded) {
        $b = [byte[]]::new(4 * $y.Length); $most = $P::Whole($y, $m.Least, $b); if ($c.Save) { $m.Bits = [Math]::Max([double]$m.Bits, 1 + [Math]::Log2([Math]::Max(1, $most))); if ($most -lt 2147483648) { Save-Bytes "layer$($c.Layer)/block$($c.Block)/coded/$name.i32" $b "64 x $($m.Outputs)" "N, the folded whole numbers of $what" } }
        $y = $P::Stepped($y, $z.Steps)
    }
    Save-Step $c $name $y $m.Outputs $what; , $y
}
$signs = @{}; foreach ($width in 5120, 6144, 17408) { $signs[$width] = [double[]]((& $find "signs.$width").Bytes(0, $width).ForEach({ $_ -gt 127 ? -1 : 1 })) }
$fixed = @{}; function Get-Fixed([string]$name) { if (!$fixed.ContainsKey($name)) { $fixed[$name] = Get-Numbers $name }; , $fixed[$name] }

function Invoke-Layer($c, [double[]]$x, [hashtable]$held) {
    $at = "model.language_model.layers.$($c.Layer)"; Save-Step $c 'x' $x 5120 'what comes in'
    $n1 = $P::Norm($x, (Get-Fixed "$at.input_layernorm.weight"), 1.0 / 5120); Save-Step $c 'n1' $n1 5120 'after the first norm'; $z = Get-Turned $c 'n1' $n1 $signs[5120] 'the first norm'
    if ($c.Layer % 4 -ne 3) {
        $a = "$at.linear_attn"; if (!$held.State) { $held.State = [double[]]::new(48 * 16384); $held.Rows = [double[]]::new(3 * 10240) }
        $mixed = Get-Product $c 'mixed' "$a.in_proj_qkv" $z 'queries, keys and values'; $side = Get-Product $c 'side' "$a.in_proj_z" $z 'the gate'
        $fade = $P::Dense((Get-Fixed "$a.in_proj_a.weight"), 48, 5120, $n1); Save-Step $c 'fade' $fade 48 'the dense matrix for the fade'; $rate = $P::Dense((Get-Fixed "$a.in_proj_b.weight"), 48, 5120, $n1); Save-Step $c 'rate' $rate 48 'the dense matrix for the rate'
        $bent = [double[]]::new($mixed.Length); $taps = $P::Taps($mixed, (Get-Fixed "$a.conv1d.weight"), $held.Rows, $bent); Save-Step $c 'taps' $taps 10240 'four rows of each channel by its four weights'; Save-Step $c 'bent' $bent 10240 'its SiLU'
        $w = @{ Y = $bent; Side = $side; Fade = $fade; Rate = $rate; Speed = [double[]]((Get-Fixed "$a.A").ForEach({ -$_ })); Shift = (Get-Fixed "$a.dt_bias"); Gains = (Get-Fixed "$a.norm.weight"); State = $held.State; Used = [double[]]::new(64 * 96); Out = [double[]]::new(64 * 6144); E = [double[]]::new(64 * 6144) }
        Invoke-Each 48 { param($h) $P::Recall($h, $w.Y, $w.Side, $w.Fade, $w.Rate, $w.Speed, $w.Shift, $w.Gains, $w.State, $w.Used, $w.Out, $w.E) } $w
        Save-Step $c 'used' $w.Used 96 '48 fades and 48 rates as used'; Save-Step $c 'read' $w.Out 6144 'what the queries read, normed'; Save-Step $c 'e' $w.E 6144 'and gated'
        Save-Step $c 'state' $held.State 16384 'the 48 tables after the block, 128 keys by 128 values, all written in'; Save-Step $c 'rows' $held.Rows 10240 'the three rows of queries, keys and values that the next block needs'
        $join = "$a.out_proj"; $e = $w.E
    } else {
        $a = "$at.self_attn"; $room = 128; $past = 64 * $c.Block; if (!$held.KeptKeys) { $held.KeptKeys = [double[]]::new(4 * $room * 256); $held.KeptValues = [double[]]::new(4 * $room * 256) }
        $asks = Get-Product $c 'asks' "$a.q_proj" $z '24 heads of 256 queries and 256 gates'; $keys = Get-Product $c 'keys' "$a.k_proj" $z 'keys, 4 heads of 256'; $values = Get-Product $c 'values' "$a.v_proj" $z 'values, 4 heads of 256'
        $w = @{ Asks = $asks; AskGains = (Get-Fixed "$a.q_norm.weight"); KeptKeys = $held.KeptKeys; KeptValues = $held.KeptValues; Past = $past; Room = $room; Turned = [double[]]::new(64 * 6144); Shares = [double[]]::new(24 * 64 * $room); Read = [double[]]::new(64 * 6144); E = [double[]]::new(64 * 6144) }
        $gains = Get-Fixed "$a.k_norm.weight"; for ($h = 0; $h -lt 4; $h++) { $P::Keep($h, $keys, $gains, $past, $room, $held.KeptKeys); $P::KeepValues($h, $values, $past, $room, $held.KeptValues) }
        Invoke-Each 24 { param($h) $P::Look($h, $w.Asks, $w.AskGains, $w.KeptKeys, $w.KeptValues, $w.Past, $w.Room, $w.Turned, $w.Shares, $w.Read, $w.E) } $w
        Save-Step $c 'kept-keys' $held.KeptKeys 256 'the keys, normed and turned, 4 heads by 128 positions'; Save-Step $c 'turned' $w.Turned 256 'the queries, normed and turned, 24 heads a row'
        Save-Step $c 'shares' $w.Shares $room 'the softmax, 24 heads, 64 rows, 128 positions'; Save-Step $c 'read' $w.Read 6144 'what the queries read'; Save-Step $c 'e' $w.E 6144 'and gated'
        $join = "$a.o_proj"; $e = $w.E
    }
    $joined = Get-Product $c 'joined' $join (Get-Turned $c 'e' $e $signs[6144] 'the heads') 'the heads back to the model''s width'; $x1 = $P::Plus($x, $joined); Save-Step $c 'x1' $x1 5120 'added to what came in'
    $n2 = $P::Norm($x1, (Get-Fixed "$at.post_attention_layernorm.weight"), 1.0 / 5120); Save-Step $c 'n2' $n2 5120 'after the second norm'; $z = Get-Turned $c 'n2' $n2 $signs[5120] 'the second norm'
    $gate = Get-Product $c 'gate' "$at.mlp.gate_proj" $z 'gate'; $up = Get-Product $c 'up' "$at.mlp.up_proj" $z 'up'; $inner = $P::Gate($gate, $up); Save-Step $c 'inner' $inner 17408 'SiLU of gate times up'
    $down = Get-Product $c 'down' "$at.mlp.down_proj" (Get-Turned $c 'inner' $inner $signs[17408] 'SiLU of gate times up') 'down'
    $x2 = $P::Plus($x1, $down); Save-Step $c 'x2' $x2 5120 'added: what goes out'; , $x2
}

$tokens = ([type]'QwenWords')::Create([IO.File]::ReadAllLines("$($given.Weights)/merges.txt"), $script:QwenUnmade, $script:QwenSigns).Tokens([IO.File]::ReadAllText("$($given.Here)/passage.txt").Replace("`r`n", "`n"))
if ($tokens.Length -lt 128) { throw "passage.txt has only $($tokens.Length) tokens." }; $tokens = [int[]]$tokens[0..127]; [IO.File]::WriteAllText("$($given.Out)/tokens.txt", $tokens -join ' ')
$words = & $find 'model.language_model.embed_tokens.weight'; $came = @{}; $went = @{}; $flow = @{}; $sizes = [Collections.Generic.List[object]]::new()
foreach ($block in 0, 1) {
    $raw = [byte[]]::new(64 * 1120); for ($r = 0; $r -lt 64; $r++) { [Array]::Copy($words.Bytes(1120L * $tokens[64 * $block + $r], 1120), 0, $raw, 1120 * $r, 1120) }
    $t = [sbyte[]]::new(64 * 5120); $P::Codes($raw, 40, $t, 0, 64); $flow[$block] = $P::Embed($t, $P::Scales($raw, 64 * 40), $signs[5120])
}
# a layer at a time, both blocks, so that only one layer's weights are open
foreach ($n in 0..$given.Layers[-1]) {
    $held = @{}; $heldCoded = @{}; $save = $n -in $given.Layers
    foreach ($block in 0, 1) {
        $x = $flow[$block]; $next = Invoke-Layer @{ Layer = $n; Block = $block; Coded = $false; Save = $save } $x $held; Say "layer $n, block ${block}: exact"
        if ($save) { $came["$n-$block"] = $x; $went["$n-$block"] = $next; $null = Invoke-Layer @{ Layer = $n; Block = $block; Coded = $true; Save = $true } $x $heldCoded; Say "layer $n, block ${block}: coded" }
        $flow[$block] = $next
    }
    foreach ($m in $matrices.Values.Where({ $_.Bits })) { $sizes.Add([pscustomobject]@{ Name = $m.Name; Outputs = $m.Outputs; Inputs = $m.Inputs; Most = $m.Most; Bits = $m.Bits }) }; $matrices.Clear(); $fixed.Clear(); $exact.Clear()
}
$file.Close()
# PowerML's own layer on the same rows
$checks = foreach ($n in $given.Layers) {
    $q = (Open-Qwen $given.Weights -Only $n -Threads $given.Threads -Room 128).Model; $q.Since = $n; $q.Until = $n + 1
    foreach ($block in 0, 1) {
        $in = $P::Single($came["$n-$block"]); $made = [float[]]::new($in.Length)
        foreach ($start in 0, 32) { [Array]::Copy($in, 5120 * $start, $q.Flow, 0, 32 * 5120); $q.Tile(32); [Array]::Copy($q.Flow, 0, $made, 5120 * $start, 32 * 5120) }
        $minus = [double[]]::new($in.Length); for ($i = 0; $i -lt $in.Length; $i++) { $minus[$i] = -[double]$in[$i] }
        $off = $P::Off($P::Plus($went["$n-$block"], $minus), $P::Plus($P::Wide($made), $minus), 5120)
        [pscustomobject]@{ Layer = $n; Block = $block; What = 'what the layer adds, against qwen/Layers.ps1'; RelativeRms = $off[0].ToString('0.0e+0'); WorstOfRowPeak = $off[1].ToString('0.0e+0'); Decibels = [Math]::Round(-20 * [Math]::Log10($off[0]), 1) }
    }
}
Say 'checked against qwen/Layers.ps1'
# in the order of the text: a block's layers, then the next block's
@(foreach ($block in 0, 1) { $rows.Where({ $_.File -like "*/block$block/*" -and (!$given.Steps -or [IO.Path]::GetFileNameWithoutExtension($_.File) -in $given.Steps) }) }) | Export-Csv -LiteralPath ($given.Table ? $given.Table : "$($given.Out)/reference.csv") -UseQuotes AsNeeded
foreach ($one in $checks) { Write-Host "layer $($one.Layer), block $($one.Block): $($one.What): $($one.Decibels) dB apart, relative RMS $($one.RelativeRms), the worst number $($one.WorstOfRowPeak) of its row's largest" }; if ($checks.Where({ $_.Decibels -lt 80 })) { throw 'The reference and PowerML''s own layer are less than 80 dB apart.' }
$sizes | Sort-Object Name | ForEach-Object { Write-Host "$($_.Name.Replace('model.language_model.layers.', '')): $($_.Outputs) x $($_.Inputs), largest coefficient $($_.Most), N needs $([Math]::Ceiling($_.Bits)) bits" }
