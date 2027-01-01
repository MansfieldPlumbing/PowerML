#requires -Version 7.7
<#
.SYNOPSIS
Bonsai's full attention layer (layer 3) by the chip's kernels, all 64 rows, 24 heads and both blocks, against the layer reference. In QEMU, no phone.
.DESCRIPTION
Two passes over the two blocks that ../bonsai-layer-reference/New-LayerReference.ps1 made.

Given: each stretch between two ternary matrices gets the coded set's own N, and what it makes is held against the coded set. That is each kernel's own error.
Run: the layer from x to x2 on nothing but x. What one stretch makes goes into the next, and the values are held against the exact set.

The ternary products are the one part that is not the chip's code here: QEMU has no matrix unit. They are worked out on the PC in whole numbers from the codes that the kernels
made, and are exact. The step behind the matrix unit, PSC's FoldPlanes, makes the same numbers of three tiles of every matrix, to the bit, from the sums the matrix unit would
leave. Everything else is PSC's kernels (transfer/hexagon-kernels, HeadKernels and GateKernels). QEMU counts packets, not time.

-Keep writes the run's x1 and its cache of keys and values to a folder, for Test-AttentionCall.ps1 to compare with.

Tolerances were set before the first run: given, 0.3 % relative RMS, no number off by more than 1 % of its row's largest, codes within 1; run, 3 % and 10 %.
.EXAMPLE
./experiments/bonsai-attention/Test-Attention.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateSet('Given', 'Run')][string[]]$Pass = @('Given', 'Run'), [switch]$AttentionOnly, [string]$Keep, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $at = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Root = Split-Path (Split-Path $PSScriptRoot); Tool = Split-Path (Resolve-Path -LiteralPath $Psc).Path; Qemu = $Qemu; Threads = $Threads; Pass = $Pass; Half = [bool]$AttentionOnly; Keep = $Keep }; if ($Keep) { $at.Keep = (New-Item -ItemType Directory -Force -Path $Keep).FullName }
. "$($at.Root)/qwen/Qwen.ps1"; Import-Qwen
$plain = @(Get-ChildItem "$($at.Root)/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }
$P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
$work = "$($at.Root)/build/bonsai-attention"; $null = New-Item -ItemType Directory -Force $work; $source = "$PSScriptRoot/Attention.Arithmetic.ps1"; $dll = "$work/AttentionPlain-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"
if (!(Test-Path -LiteralPath $dll)) {
    $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName AttentionPlain } -args "$($at.Tool)/PSC.ps1", $source, $dll 2>&1
    if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile the arithmetic: $($said | Out-String)" }
}
$A = [Reflection.Assembly]::LoadFrom($dll).GetType('AttentionPlain', $true)
# PSC's own way to run a kernel in QEMU, from its kernel test: everything before its first check
$lines = [IO.File]::ReadAllLines("$($at.Tool)/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$($at.Tool)/transfer/hexagon-kernels'"))) -Qemu $at.Qemu -Runtime $work
$clock = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock.Elapsed.TotalSeconds, $text) }

# One program for all kernels: a small loop that walks a table of calls, 32 bytes each: the kernel's address, then r0 to r5
$walk = [StepList]::new('walk'); $walk.Enter(); $walk.I('addi', 24, 0, 0); $walk.I('addi', 25, 1, 0); $walk.Label('next'); $walk.Load('load', 6, 24, 0); for ($n = 0; $n -lt 6; $n++) { $walk.Load('load', $n, 24, 4 + 4 * $n) }
$walk.I('addi', 24, 24, 32); $walk.Steps.Add(@{ Op = 'callr'; s = 6 }); $walk.I('addi', 25, 25, -1); $walk.Imm(4, 0); $walk.R3('gt', 0, 25, 4); $walk.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'walk_next' }); $walk.Leave()
$text = [Collections.Generic.List[byte]]::new(); $text.AddRange([byte[]](Get-Code $walk.Steps.ToArray() -Plain)); $entry = @{}
foreach ($name in 'Align', 'Queries', 'KeepKey', 'KeepValue', 'Look', 'GateRead', 'RowTimes', 'RowTurn', 'RowCodes', 'TileCodes', 'AddRow') { while ($text.Count % 128) { $text.AddRange([BitConverter]::GetBytes([uint32]0x7F00C000)) }; $entry[$name] = 0x101000 + $text.Count; $text.AddRange([byte[]](Get-Code ([HeadKernels]::$name('k')) -Groups 31)) }
while ($text.Count % 128) { $text.AddRange([BitConverter]::GetBytes([uint32]0x7F00C000)) }; $entry.SiluTimes = 0x101000 + $text.Count; $text.AddRange([byte[]](Get-Code ([GateKernels]::SiluTimes('k')) -Groups 31))
while ($text.Count % 128) { $text.AddRange([BitConverter]::GetBytes([uint32]0x7F00C000)) }; $entry.FoldPlanes = 0x101000 + $text.Count; $text.AddRange([byte[]](Get-Code ([FoldKernels]::FoldPlanes('k')) -Plain)); $text = $text.ToArray()
# A program's memory: parts of it by name, each at a multiple of 128
function New-Memory([Collections.IDictionary]$parts) { $m = @{ At = @{}; Calls = [Collections.Generic.List[int]]::new(); Count = 0 }; $end = 0; foreach ($part_ in $parts.GetEnumerator()) { $m.At[$part_.Key] = $end; $end += ($part_.Value + 127) -band -128 }; $m.Bytes = [byte[]]::new($end); $m }
$base = 0x1000000 + 128
function Add-Call($m, [string]$kernel, [int[]]$given) { $m.Calls.Add($entry[$kernel]); for ($n = 0; $n -lt 7; $n++) { $m.Calls.Add($n -lt $given.Length ? $given[$n] : 0) }; $m.Count++ }
function Set-Record($m, [int]$where, [object[]]$pairs) { foreach ($pair in $pairs) { [BitConverter]::GetBytes($pair[1]).CopyTo($m.Bytes, $where + $pair[0]) } }
function Invoke-Calls($m) { $table = [byte[]]::new(4 * $m.Calls.Count); [Buffer]::BlockCopy($m.Calls.ToArray(), 0, $table, 0, $table.Length); $run = Invoke-Kernel $null @($m.Bytes, $table) @(@(1, 0), $m.Count) $text; $m.Bytes = $run.Data[0]; $m.Packets = $run.Packets; $m.Calls.Clear() }

$file = ([type]'Safetensors')::Open("$($at.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $layer = 'model.language_model.layers.3'
function Get-Gains([string]$name, [int]$width, [bool]$signs) {
    $g = [double[]]::new($width); if ($name) { $t = $file.Find("$layer.$name.weight"); $g = [double[]]$P::Wide($t.Floats(0, $width)) } else { [Array]::Fill($g, 1.0) }
    if ($signs) { $s = $file.Find("signs.$width").Bytes(0, $width); for ($i = 0; $i -lt $width; $i++) { if ($s[$i] -gt 127) { $g[$i] = -$g[$i] } } }
    $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; @{ Numbers = $g; Top = $top }
}
$gains = @{ n1 = (Get-Gains 'input_layernorm' 5120 $true); n2 = (Get-Gains 'post_attention_layernorm' 5120 $true); e = (Get-Gains '' 6144 $true); inner = (Get-Gains '' 17408 $true); asks = (Get-Gains 'self_attn.q_norm' 256 $false); keys = (Get-Gains 'self_attn.k_norm' 256 $false) }
# A matrix's powers of two always; its weights only when the run needs them
$matrices = @{}
function Get-Matrix([string]$name, [bool]$all) {
    $m = $matrices[$name]; $t = $null
    if (!$m) { $t = $file.Find("$layer.$name.weight"); $outputs = [int]$t.Dimensions[0]; $groups = [int]$t.Dimensions[1]; $m = @{ Outputs = $outputs; Groups = $groups; Inputs = 128 * $groups; Raw = $t.Bytes(0, $t.Length); Least = [int[]]::new($outputs) }; $m.S = $P::Scales($m.Raw, $outputs * $groups); $null = $P::Least($m.S, $groups, $m.Least); $m.Unit = ($m.Least | Measure-Object -Maximum).Maximum; $m.Shifts = [int[]]$m.Least.ForEach({ $m.Unit - $_ }); $matrices[$name] = $m }
    if ($all -and !$m.T) { $m.T = [sbyte[]]::new([long]$m.Outputs * $m.Inputs); 0..($at.Threads - 1) | ForEach-Object -ThrottleLimit $at.Threads -Parallel { $m = $using:m; $of = ($using:at).Threads; ($using:P)::Codes($m.Raw, $m.Groups, $m.T, [int][Math]::Floor($m.Outputs * $_ / $of), [int][Math]::Floor($m.Outputs * ($_ + 1) / $of)) } }
    $m
}
function Get-Whole([string]$name, [double[]]$codes) {
    $m = Get-Matrix $name $true; $y = [double[]]::new(64 * $m.Outputs); $z = $P::About($codes)
    0..($at.Threads - 1) | ForEach-Object -ThrottleLimit $at.Threads -Parallel { $m = $using:m; $of = ($using:at).Threads; ($using:P)::Ternary($m.T, $m.S, $m.Outputs, $m.Inputs, $using:z, $using:y, [int][Math]::Floor($m.Outputs * $_ / $of), [int][Math]::Floor($m.Outputs * ($_ + 1) / $of)) }
    $n = [byte[]]::new(4 * $y.Length); if ($P::Whole($y, $m.Least, $n) -ge 2147483648) { throw "$name does not fit 32 bits." }
    # the last step behind the matrix unit as the chip does it, for the first, the middle and the last tile: the same N
    $f = New-Memory ([ordered]@{ Planes = 3 * 4096 * $m.Groups; Steps = 3 * (64 * $m.Groups + 128); Seed = 3 * 128; N = 3 * 8192 }); $a_ = $f.At; $tiles = 0, ($m.Outputs -shr 6), (($m.Outputs -shr 5) - 1)
    for ($i = 0; $i -lt 3; $i++) {
        $planes = $a_.Planes + 4096 * $m.Groups * $i; $steps = $a_.Steps + (64 * $m.Groups + 128) * $i; $A::PutSteps($m.S, $m.Least, 32 * $tiles[$i], $m.Groups, $f.Bytes, $steps); $A::PutPlanes($m.T, $codes, 32 * $tiles[$i], $m.Groups, $f.Bytes, $steps, $planes, $a_.Seed + 128 * $i)
        Add-Call $f FoldPlanes @(($base + $planes), ($base + $steps), ($base + $a_.Seed + 128 * $i), ($base + $a_.N + 8192 * $i), $m.Groups, 4)
    }
    Invoke-Calls $f; for ($i = 0; $i -lt 3; $i++) { $wrong = $A::FoldsWrong($f.Bytes, $a_.N + 8192 * $i, $n, 32 * $tiles[$i], $m.Outputs); if ($wrong) { throw "$wrong of 2,048 numbers of $name, tile $($tiles[$i]), are not the exact sum's." } }; $script:folded += 3; , $n
}
function Read-Reference([string]$name) { $b = [IO.File]::ReadAllBytes("$($at.Values)/layer3/$name.f32"); $f = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $f, 0, $b.Length); , [double[]]$P::Wide($f) }

$bad = 0; $folded = 0; $limits = @{ Given = @(0.003, 0.01); Run = @(0.03, 0.10) }; $table = [Collections.Generic.List[object]]::new()
function Test-Step($c, [string]$name, [double[]]$got, [int]$width) {
    $set = $c.Pass -eq 'Given' ? 'coded' : 'exact'; $off = $P::Off((Read-Reference "block$($c.Block)/$set/$name"), $got, $width); $ok = $off[0] -le $limits[$c.Pass][0] -and $off[1] -le $limits[$c.Pass][1]; if (!$ok) { $script:bad++ }
    $table.Add([pscustomobject]@{ Pass = $c.Pass; Block = $c.Block; Step = $name; RelativeRms = '{0:0.000} %' -f (100 * $off[0]); Worst = '{0:0.000} %' -f (100 * $off[1]); Codes = ''; OK = $ok })
}
function Test-Codes($c, [string]$name, [double[]]$got, [int]$width) {
    $right = $A::Signed([IO.File]::ReadAllBytes("$($at.Values)/layer3/block$($c.Block)/coded/$name-turned.i8"), 0, 64 * $width); $apart = $A::Apart($right, $got)
    # only codes made from the coded set's own numbers have to be its codes
    $ok = $c.Pass -ne 'Given' -or $apart[1] -le 1; if (!$ok) { $script:bad++ }; $table.Add([pscustomobject]@{ Pass = $c.Pass; Block = $c.Block; Step = "$name codes"; RelativeRms = ''; Worst = ''; Codes = "$($apart[0]) of $($got.Length) off, by $($apart[1]) at most"; OK = $ok })
}
# Parts of memory and calls for 64 rows from whole numbers to the matrix unit's tiles
function Get-CodeParts([int]$width) { [ordered]@{ Gains = 2 * $width; Times = 64 * 384; Turned = 4 * 64 * $width; CodeRecord = 64 * 256; Steps = 256; Codes = 64 * $width; Tiles = 64 * $width } }
function Add-Codes($m, [string]$name, [int]$width, [int]$from, [int]$apart, [double[]]$units, [bool]$normed) {
    $a_ = $m.At; $g = $gains[$name]; $A::PutHalves($g.Numbers, 32767 / $g.Top, $m.Bytes, $a_.Gains)
    for ($r = 0; $r -lt 64; $r++) {
        $times = $a_.Times + 384 * $r; $record = $a_.CodeRecord + 256 * $r; $row = $base + $a_.Turned + 4 * $width * $r
        Set-Record $m $times @(@(0, [int]($width / 64)), @(4, [float]$units[$r]), @(8, [float]1e-6), @(12, [float](1 / $width)), @(16, [float]($g.Top * 32768 / 32767 / 32)), @(20, [int]$normed))
        Set-Record $m $record @(@(0, [int]($width / 128)), @(4, [int]($base + $times + 24)), @(8, [int]($base + $a_.Steps + 4 * $r)))
        Add-Call $m RowTimes @(($base + $from + $apart * $r), ($base + $a_.Gains), ($base + $times), $row); Add-Call $m RowTurn @($row, ($width / 1024)); Add-Call $m RowCodes @($row, ($base + $a_.Codes + $width * $r), ($base + $record))
        if ($r % 4 -eq 3) { Add-Call $m TileCodes @(($base + $a_.Codes + $width * ($r - 3)), ($base + $a_.Tiles + 32 * ($r - 3)), ($width / 128), $width) }
    }
}
function Get-Codes($m, [int]$width) { $codes = $A::Signed($m.Bytes, $m.At.Codes, 64 * $width); if ($A::TilesWrong($m.Bytes, $m.At.Tiles, $codes, $width)) { throw 'Codes are in the wrong place of their tiles.' }; $s = [float[]]::new(64); [Buffer]::BlockCopy($m.Bytes, $m.At.Steps, $s, 0, 256); @{ Codes = $codes; Steps = [double[]]$s } }
# N of a matrix and what 1 in it is worth in each row once all outputs are at the largest power of two
function Get-Sums($c, [string]$name, [string]$matrix, $made) {
    $m = Get-Matrix $matrix ($c.Pass -eq 'Run')
    if ($c.Pass -eq 'Given') { $n = [IO.File]::ReadAllBytes("$($at.Values)/layer3/block$($c.Block)/coded/$name.i32"); $s = [double[]]::new(64); $from = @{ asks = 'n1'; keys = 'n1'; values = 'n1'; joined = 'e'; gate = 'n2'; up = 'n2'; down = 'inner' }[$name]; [Buffer]::BlockCopy([IO.File]::ReadAllBytes("$($at.Values)/layer3/block$($c.Block)/coded/$from-turned-steps.f64"), 0, $s, 0, 512) }
    else { $n = Get-Whole $matrix $made.Codes; $s = $made.Steps }
    @{ N = $n; Units = [double[]]$s.ForEach({ $_ * [Math]::Pow(2, $m.Unit - 25) }); Shifts = $m.Shifts; Outputs = $m.Outputs }
}
function Add-Sums($m, [string]$name, $sums) { $sums.N.CopyTo($m.Bytes, $m.At[$name]); [Buffer]::BlockCopy($sums.Shifts, 0, $m.Bytes, $m.At["$name-shifts"], 4 * $sums.Outputs); Add-Call $m Align @(($base + $m.At[$name]), ($base + $m.At["$name-shifts"]), ($sums.Outputs / 32), 64) }

$unitX = [Math]::Pow(2, -20); $fine = [double[]]::new(64); [Array]::Fill($fine, $unitX); $silu = [GateKernels]::SiluTable()
function Invoke-Block($c, $held) {
    $said = "$($c.Pass), block $($c.Block)"
    # x to the first norm's codes
    $m = New-Memory (@{ X = 4 * 64 * 5120 } + (Get-CodeParts 5120)); $x = Read-Reference "block$($c.Block)/exact/x"; $most = $A::PutNumbers($x, 1 / $unitX, $m.Bytes, $m.At.X); $xBytes = [byte[]]::new(4 * 64 * 5120); [Array]::Copy($m.Bytes, $m.At.X, $xBytes, 0, $xBytes.Length)
    Add-Codes $m n1 5120 $m.At.X 20480 $fine $true; Invoke-Calls $m; $n1 = Get-Codes $m 5120; Test-Codes $c n1 $n1.Codes 5120; Say "${said}: first norm to codes, $($m.Packets) packets; x up to 2^$([Math]::Log2($most).ToString('0.0'))"
    # queries, keys and values to the heads' codes
    $asks = Get-Sums $c asks 'self_attn.q_proj' $n1; $keys = Get-Sums $c keys 'self_attn.k_proj' $n1; $values = Get-Sums $c values 'self_attn.v_proj' $n1
    $m = New-Memory ([ordered]@{ asks = 4 * 64 * 12288; 'asks-shifts' = 4 * 12288; keys = 4096 * 64; 'keys-shifts' = 4096; values = 4096 * 64; 'values-shifts' = 4096; AskGains = 512; KeyGains = 512; Angles = 64 * 256; AskRecord = 384; KeyRecord = 384; KeepRecord = 64 * 128; ValueRecord = 64 * 128
            Asked = 512 * 24 * 64; NewKeys = 2048 * 64; KeptKeys = 4 * 65536; KeptValues = 4 * 65536; LookRecord = 640 * 24 * 64; States = 1152 * 24 * 64; GateRecord = 640 * 64; E = 4 * 64 * 6144 } + (Get-CodeParts 6144)); $a_ = $m.At; $past = 64 * $c.Block
    if ($past) { [Array]::Copy($held.Keys, 0, $m.Bytes, $a_.KeptKeys, 262144); [Array]::Copy($held.Values, 0, $m.Bytes, $a_.KeptValues, 262144) }
    $A::PutHalves($gains.asks.Numbers, 32767 / $gains.asks.Top, $m.Bytes, $a_.AskGains); $A::PutHalves($gains['keys'].Numbers, 32767 / $gains['keys'].Top, $m.Bytes, $a_.KeyGains)
    Set-Record $m $a_.AskRecord @(@(0, 24), @(4, 2048), @(8, 512), @(12, [float](512 * $gains.asks.Top * 32768 / 32767))); Set-Record $m $a_.KeyRecord @(@(0, 4), @(4, 1024), @(8, 512), @(12, [float](512 * $gains['keys'].Top * 32768 / 32767)))
    Add-Sums $m asks $asks; Add-Sums $m keys $keys; Add-Sums $m values $values
    for ($r = 0; $r -lt 64; $r++) {
        $angles = [int16[]]::new(128); for ($i = 0; $i -lt 32; $i++) { $turn = [Math]::Pow(1e7, -$i / 32.0) * ($past + $r); $angles[2 * $i] = $angles[2 * $i + 1] = [int16][Math]::Round(32767 * [Math]::Cos($turn)); $angles[65 + 2 * $i] = [int16][Math]::Round(32767 * [Math]::Sin($turn)); $angles[64 + 2 * $i] = -$angles[65 + 2 * $i] }; [Buffer]::BlockCopy($angles, 0, $m.Bytes, $a_.Angles + 256 * $r, 256)
        Set-Record $m ($a_.KeepRecord + 128 * $r) @(@(0, 4), @(4, 65536), @(8, [int]($past + $r))); Set-Record $m ($a_.ValueRecord + 128 * $r) @(@(0, 4), @(4, 65536), @(8, [int]($past + $r)), @(12, [float]($values.Units[$r] * 4096))); if ($values.Units[$r] * 4096 -ge 1) { throw 'The values'' unit is too large for KeepValue.' }
        $angle = $base + $a_.Angles + 256 * $r; Add-Call $m Queries @(($base + $a_['keys'] + 4096 * $r), ($base + $a_.NewKeys + 2048 * $r), ($base + $a_.KeyRecord), ($base + $a_.KeyGains), $angle)
        Add-Call $m KeepKey @(($base + $a_.NewKeys + 2048 * $r), ($base + $a_.KeptKeys), ($base + $a_.KeepRecord + 128 * $r)); Add-Call $m KeepValue @(($base + $a_['values'] + 4096 * $r), ($base + $a_.KeptValues), ($base + $a_.ValueRecord + 128 * $r))
        Add-Call $m Queries @(($base + $a_.asks + 49152 * $r), ($base + $a_.Asked + 12288 * $r), ($base + $a_.AskRecord), ($base + $a_.AskGains), $angle)
    }
    for ($r = 0; $r -lt 64; $r++) {
        for ($h = 0; $h -lt 24; $h++) {
            $n = 24 * $r + $h; $kept = 65536 * [int][Math]::Floor($h / 6); Set-Record $m ($a_.LookRecord + 640 * $n) @(@(0, [int]($past + $r + 1)), @(4, 23637)); Set-Record $m ($a_.States + 1152 * $n) @(, @(0, [int]-1073741824))
            Add-Call $m Look @(($base + $a_.KeptKeys + $kept), ($base + $a_.KeptValues + $kept), ($base + $a_.LookRecord + 640 * $n), ($base + $a_.Asked + 512 * $n), ($base + $a_.States + 1152 * $n))
        }
        $record = $a_.GateRecord + 640 * $r; Set-Record $m $record @(@(0, 24), @(4, [float]$asks.Units[$r]), @(8, 1152), @(12, 2048)); $silu.CopyTo($m.Bytes, $record + 256)
        Add-Call $m GateRead @(($base + $a_.States + 1152 * 24 * $r + 128), ($base + $a_.asks + 49152 * $r + 1024), ($base + $record), ($base + $a_.E + 24576 * $r))
    }
    $unitE = [Math]::Pow(2, -27); $units = [double[]]::new(1536); [Array]::Fill($units, $unitE); Add-Codes $m e 6144 $a_.E 24576 $units $false; Invoke-Calls $m; $a_ = $m.At
    Test-Step $c turned $A::Halves($m.Bytes, $a_.Asked, 1536, 256, 512, 1 / 512) 256; Test-Step $c kept-keys $A::Keys($m.Bytes, $a_.KeptKeys, 64 + $past, 1 / 512) 256
    $mine = $A::Halves($m.Bytes, $a_.LookRecord + 256, 1536, 128, 640, 1 / 32768); $shares = [double[]]::new($mine.Length); for ($n = 0; $n -lt 1536; $n++) { [Array]::Copy($mine, 128 * $n, $shares, 128 * (64 * ($n % 24) + [int][Math]::Floor($n / 24)), 128) }; Test-Step $c shares $shares 128
    Test-Step $c read $A::Numbers($m.Bytes, $a_.States + 128, 1536, 256, 1152, $units) 6144; Test-Step $c e $A::Numbers($m.Bytes, $a_.E, 64, 6144, 24576, $units) 6144; $e = Get-Codes $m 6144; Test-Codes $c e $e.Codes 6144
    $held.Keys = [byte[]]::new(262144); $held.Values = [byte[]]::new(262144); [Array]::Copy($m.Bytes, $a_.KeptKeys, $held.Keys, 0, 262144); [Array]::Copy($m.Bytes, $a_.KeptValues, $held.Values, 0, 262144); Say "${said}: queries, keys, values, $($past + 64) positions, gate, codes: $($m.Packets) packets"
    # back to the model's width, and the second norm's codes
    $joined = Get-Sums $c joined 'self_attn.o_proj' $e; $m = New-Memory ([ordered]@{ X = 4 * 64 * 5120; joined = 4 * 64 * 5120; 'joined-shifts' = 20480; AddRecord = 64 * 256 } + (Get-CodeParts 5120)); $xBytes.CopyTo($m.Bytes, $m.At.X); Add-Sums $m joined $joined
    for ($r = 0; $r -lt 64; $r++) { Set-Record $m ($m.At.AddRecord + 256 * $r) @(@(0, 80), @(4, [float]($joined.Units[$r] / $unitX))); Add-Call $m AddRow @(($base + $m.At.X + 20480 * $r), ($base + $m.At.joined + 20480 * $r), ($base + $m.At.AddRecord + 256 * $r)) }
    Add-Codes $m n2 5120 $m.At.X 20480 $fine $true; Invoke-Calls $m; Test-Step $c joined $A::Numbers($m.Bytes, $m.At.joined, 64, 5120, 20480, $joined.Units) 5120; $x1 = $A::Numbers($m.Bytes, $m.At.X, 64, 5120, 20480, $fine); Test-Step $c x1 $x1 5120
    $n2 = Get-Codes $m 5120; Test-Codes $c n2 $n2.Codes 5120; [Array]::Copy($m.Bytes, $m.At.X, $xBytes, 0, $xBytes.Length); if ($at.Keep -and $c.Pass -eq 'Run') { [IO.File]::WriteAllBytes("$($at.Keep)/x1-$($c.Block).bin", $xBytes); [IO.File]::WriteAllBytes("$($at.Keep)/keys-$($c.Block).bin", $held.Keys); [IO.File]::WriteAllBytes("$($at.Keep)/values-$($c.Block).bin", $held.Values) }; Say "${said}: back to the model's width, second norm, codes: $($m.Packets) packets"
    if ($at.Half) { return }
    # the feed forward: SiLU of gate times up, codes, and back
    $gate = Get-Sums $c gate 'mlp.gate_proj' $n2; $up = Get-Sums $c up 'mlp.up_proj' $n2; foreach ($one in $gate, $up) { if ($A::Most($one.N) -ge 536870912) { throw 'The fold''s numbers have more than 30 bits: SiluTimes needs them shifted.' } }
    $m = New-Memory ([ordered]@{ gate = 4 * 64 * 17408; 'gate-shifts' = 4 * 17408; up = 4 * 64 * 17408; 'up-shifts' = 4 * 17408; SiluRecord = 64 * 640; Inner = 4 * 64 * 17408 } + (Get-CodeParts 17408)); $a_ = $m.At; Add-Sums $m gate $gate; Add-Sums $m up $up; $units = [double[]]::new(64)
    for ($r = 0; $r -lt 64; $r++) { $record = $a_.SiluRecord + 640 * $r; Set-Record $m $record @(@(0, 136), @(4, [float]$gate.Units[$r])); $silu.CopyTo($m.Bytes, $record + 256); $units[$r] = $gate.Units[$r] * $up.Units[$r] * 1073741824; Add-Call $m SiluTimes @(($base + $a_.gate + 69632 * $r), ($base + $a_.up + 69632 * $r), ($base + $record), ($base + $a_.Inner + 69632 * $r)) }
    Add-Codes $m inner 17408 $a_.Inner 69632 $units $false; Invoke-Calls $m; Test-Step $c inner $A::Numbers($m.Bytes, $a_.Inner, 64, 17408, 69632, $units) 17408; $inner = Get-Codes $m 17408; Test-Codes $c inner $inner.Codes 17408; Say "${said}: SiLU, times, codes: $($m.Packets) packets"
    $down = Get-Sums $c down 'mlp.down_proj' $inner; $m = New-Memory ([ordered]@{ X = 4 * 64 * 5120; down = 4 * 64 * 5120; 'down-shifts' = 20480; AddRecord = 64 * 256 }); $xBytes.CopyTo($m.Bytes, $m.At.X); Add-Sums $m down $down
    for ($r = 0; $r -lt 64; $r++) { Set-Record $m ($m.At.AddRecord + 256 * $r) @(@(0, 80), @(4, [float]($down.Units[$r] / $unitX))); Add-Call $m AddRow @(($base + $m.At.X + 20480 * $r), ($base + $m.At.down + 20480 * $r), ($base + $m.At.AddRecord + 256 * $r)) }
    Invoke-Calls $m; Test-Step $c down $A::Numbers($m.Bytes, $m.At.down, 64, 5120, 20480, $down.Units) 5120; $x2 = $A::Numbers($m.Bytes, $m.At.X, 64, 5120, 20480, $fine); Test-Step $c x2 $x2 5120
    # what the layer adds, apart from what came in
    $minus = [double[]]::new($x.Length); for ($i = 0; $i -lt $x.Length; $i++) { $minus[$i] = -$x[$i] }; $off = $P::Off($P::Plus((Read-Reference "block$($c.Block)/exact/x2"), $minus), $P::Plus($x2, $minus), 5120); Say "${said}: done; what the layer adds is $((100 * $off[0]).ToString('0.00')) % relative RMS from the exact set"
}
if ($at.Pass -contains 'Run') {
    # the stand-in for the matrix unit, on the coded set's own codes
    $codes = $A::Signed([IO.File]::ReadAllBytes("$($at.Values)/layer3/block0/coded/n1-turned.i8"), 0, 64 * 5120); if (![Linq.Enumerable]::SequenceEqual([byte[]](Get-Whole 'self_attn.k_proj' $codes), [IO.File]::ReadAllBytes("$($at.Values)/layer3/block0/coded/keys.i32"))) { throw 'The products on the PC are not the reference''s.' }; Say 'the PC''s products of the coded set''s codes are its N, to the bit'
}
foreach ($pass_ in $at.Pass) { $held = @{}; foreach ($block_ in 0, 1) { Invoke-Block @{ Pass = $pass_; Block = $block_ } $held } }
$file.Close(); $table | Format-Table -AutoSize | Out-String -Width 160 | Write-Host
if ($bad) { throw "$bad steps are outside their tolerance." }; Write-Host "All $($table.Count) steps are inside their tolerance$(if ($folded) { "; $folded folded tiles of 64 rows are exact" })."
