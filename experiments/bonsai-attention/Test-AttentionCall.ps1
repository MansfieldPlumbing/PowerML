#requires -Version 7.7
<#
.SYNOPSIS
Bonsai's full attention layers as one program: run whole in QEMU and held against the layer reference. No phone.
.DESCRIPTION
-Layer says which of the 16 (3, 7, ... 63; layer 3 as given). The program is the same for all: what belongs to a layer is in what it is given.
The program is AttentionCall.Program.ps1's, the same steps that New-AttentionCallLibrary.ps1 puts into the phone's library, apart from what QEMU does not have: the matrix unit (a vector
routine gives the same sums from the same weights and codes), the DMA (a thread of its own walks the same descriptors and copies), fast memory (plain memory, full of noise before the run), and
QuRT's threads and locks (Linux threads). QEMU says nothing about time.

Cases, each a whole run: half: x to x1 in both blocks, block 1 on the cache that block 0's run left. feed: the feed forward half alone, from the reference's x1 to x2, both blocks. whole: x to x2, likewise. phone: what the phone gets, with caches from the reference: both blocks, halves and the long one of layer 3, block 1 of any other. long: 320 positions before the block, so that older keys and values are streamed; the exact answer is worked out here.
chain: five blocks in a row, each on nothing but the cache that the program itself left, so 320 positions over three chunks; the blocks after the second take the two inputs by turns, and every
answer is held against the exact layer on exact keys and values for the same five. run: -Layer's two or more layers in one call with the runner, against one call each; with late also while the copying thread pauses. among: the layer lies behind another one, both with caches, and has to give the bytes that it gives alone. late: the copying thread pauses between
marking a copy done and looking for the next, which a descriptor used again too soon does not survive. stall: the copies stop early, and every thread has to leave.
Limits are Test-Attention.ps1's for a run: 3 % relative RMS, no number off by more than 10 % of its row's largest.
line: the half to x1 as a line for 128 rows (AttentionLine.Program.ps1), three calls on what the program itself left; linephone, linelate and linestall: the same for it as phone, late and stall. linetouch: the phone's own steps around the unit, with loads and stores in place of its words.
-Deep, for the line's cases: the unit takes two tiles a pass, 64 outputs; the same digests.
-Keep is the folder that Test-Attention.ps1 -Keep wrote: then layer 3 keeps its values as they do (12 bits behind the point), and x1 and the cache have to be the separate kernels' bytes. -Write puts the phone cases' digests into AttentionCall.Expected.csv;
without it they have to be the ones that are there. Each case takes one to two minutes or less for a layer, chain five.
.EXAMPLE
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Case half, whole
.EXAMPLE
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer (0..15).ForEach({ 4 * $_ + 3 }) -Case chain
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateSet('half', 'whole', 'feed', 'phone', 'long', 'chain', 'among', 'late', 'stall', 'line', 'linephone', 'linelate', 'linestall', 'linetouch', 'run')][string[]]$Case = @('half', 'whole', 'phone', 'long', 'late', 'stall'), [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int[]]$Layer = 3, [string]$Keep, [switch]$Deep, [switch]$Write, [string]$Results, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $script:deep_ = [bool]$Deep; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $given_ = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Psc = $psc_ }; $tool = Split-Path $psc_; $qemu_ = $Qemu; $cases = $Case; $keep_ = $Keep ? (Resolve-Path -LiteralPath $Keep).Path : ''; $write_ = [bool]$Write; $layers = $Layer; $now = $layers[0]; $results_ = $Results; $threads_ = $Threads
$work = "$root/build/bonsai-attention"; $null = New-Item -ItemType Directory -Force $work; $clock = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock.Elapsed.TotalSeconds, $text) }
$lines = [IO.File]::ReadAllLines("$tool/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$tool/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime $work
. "$PSScriptRoot/AttentionCall.Program.ps1"; . "$PSScriptRoot/AttentionLine.Program.ps1"; . "$PSScriptRoot/AttentionCall.Layer.ps1"; . "$PSScriptRoot/AttentionCall.Emulator.ps1"
function New-Fixture([int]$block, [int]$past, [bool]$half, [int[]]$beside, [int]$bits, [switch]$feed) { $more = @{ ValueBits = $bits }; if ($beside) { $more.Beside = $beside }; $said = & "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ @more -Layer $now -Block $block -Past $past -Half:$half -Feed:$feed; Say $said; ($said -split ': \d+ tiles')[0] }
function Read-Numbers([string]$path) { $b = [IO.File]::ReadAllBytes("$($given_.Values)/layer$now/$path.f32"); $f = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $f, 0, $b.Length); , [double[]]$P::Wide($f) }
$bad = 0; $table = [Collections.Generic.List[object]]::new(); $ones = [double[]]::new(64); [Array]::Fill([double[]]$ones, [double][Math]::Pow(2, -20))
function Test-Run([string]$what, [int]$block, $run, [double[]]$want, [string]$from = 'x') {
    if ($run.Done -ne 1) { throw "$what, block ${block}: the program gave up, wait $($run.Quit)." }
    $got = $A::Numbers($run.X, 0, 64, 5120, 20480, $ones); $off = $P::Off($want, $got, 5120); $minus = Read-Numbers "block$block/exact/$from"; for ($i = 0; $i -lt $minus.Length; $i++) { $minus[$i] = -$minus[$i] }; $adds = $P::Off($P::Plus($want, $minus), $P::Plus($got, $minus), 5120)
    $ok = $off[0] -le 0.03 -and $off[1] -le 0.10; if (!$ok) { $script:bad++ }; if ($run.Layer -ne $now) { throw "The program ran layer $($run.Layer), not $now." }
    $table.Add([pscustomobject]@{ Layer = $now; Case = $what; Block = $block; RelativeRms = '{0:0.000} %' -f (100 * $off[0]); Worst = '{0:0.000} %' -f (100 * $off[1]); WhatTheLayerAdds = '{0:0.00} %' -f (100 * $adds[0]); OK = $ok }); Say "layer $now, $what, block ${block}: one call, $($run.Seconds.ToString('0')) s in QEMU"
}
function Test-Same([string]$what, [byte[]]$one, [byte[]]$other) { if (![Linq.Enumerable]::SequenceEqual($one, $other)) { $script:bad++; Say "NOT THE SAME: $what" } else { Say "the same bytes: $what" } }
# A cache of one chunk a head, as Test-Attention.ps1 keeps it: all keys, then all values
function Get-Chunk([byte[]]$cache, [int]$part) { $made = [byte[]]::new(262144); $room = $cache.Length / 4; for ($h = 0; $h -lt 4; $h++) { [Array]::Copy($cache, $room * $h + 65536 * $part, $made, 65536 * $h, 65536) }; , $made }
$null = New-Fixture 0 0 $true      # compiles the arithmetic where that is still to do
$P = [Reflection.Assembly]::LoadFrom(@(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1].FullName).GetType('BonsaiPlain', $true)
$A, $C = foreach ($name in 'Attention', 'AttentionCall') { [Reflection.Assembly]::LoadFrom("$work/${name}Plain-$((Get-FileHash "$PSScriptRoot/$name.Arithmetic.ps1").Hash.Substring(0, 16)).dll").GetType("${name}Plain", $true) }
# the first thread's progress words must not share 64 bytes with a descriptor or with another thread's: New-AttentionCallSteps checks its own map
foreach ($now in $layers) { foreach ($one in $cases.Where({ $_ -in 'half', 'whole' })) {
    $half = $one -eq 'half'; $name = $half ? 'x1' : 'x2'; $bits = $keep_ -and $now -eq 3 ? 12 : 0; $first = New-Fixture 0 0 $half $null $bits; $second = New-Fixture 1 64 $half $null $bits
    $run = Invoke-AttentionCall $first $qemu_ -Which ($half ? 'half' : 'whole'); Test-Run $one 0 $run (Read-Numbers "block0/exact/$name"); $held = $run.Cache
    if ($keep_ -and $half -and $now -eq 3) { Test-Same 'x1 of block 0, and the separate kernels''' $run.X ([IO.File]::ReadAllBytes("$keep_/x1-0.bin")) }
    $run = Invoke-AttentionCall $second $qemu_ -Which ($half ? 'half' : 'whole') -Cache $held -Noise 88675123; Test-Run $one 1 $run (Read-Numbers "block1/exact/$name")
    if ($keep_ -and $now -eq 3) { if ($half) { Test-Same 'x1 of block 1, and the separate kernels''' $run.X ([IO.File]::ReadAllBytes("$keep_/x1-1.bin")) }; Test-Same 'the keys kept after both blocks, and the separate kernels''' (Get-Chunk $run.Cache 0) ([IO.File]::ReadAllBytes("$keep_/keys-1.bin")); Test-Same 'the values' (Get-Chunk $run.Cache 1) ([IO.File]::ReadAllBytes("$keep_/values-1.bin")) }
} }
if ($cases -contains 'run') {
    # -Layer's layers, in that order, all in one call with the runner, against one call each of the plain program: the same x2 at the end and the same caches. The first layer has its values, the others only weights.
    if ($layers.Count -lt 2) { throw 'The case run wants two or more layers in -Layer.' }
    foreach ($one in @(0, 0), @(1, 64)) {
        $block, $past = $one; $rest = [int[]]@($layers[1..($layers.Count - 1)]); $now = $layers[0]; $at = New-Fixture $block $past $false $rest 0
        $in = [IO.File]::ReadAllBytes("$at/check-in.bin"); $given = [IO.File]::ReadAllBytes("$at/check-tables.bin"); $record = Get-AttentionCallStream 'whole'; $room = 4 * 4 * [AttentionCall]::ChunkBytes; $x = [AttentionCall]::XBytes
        $pages = [int[]]::new($layers.Count); $pages[0] = [BitConverter]::ToInt32($in, $x + 12); for ($i = 1; $i -lt $layers.Count; $i++) { $pages[$i] = (4096 + $layers.Count * $record + ($i - 1) * $room) / 4096 }
        $wanted = [byte[]]$given.Clone(); $each = [byte[]]$in.Clone(); $separate = 0.0
        for ($i = 0; $i -lt $layers.Count; $i++) {
            [BitConverter]::GetBytes([int]$layers[$i]).CopyTo($each, $x + 8); [BitConverter]::GetBytes($pages[$i]).CopyTo($each, $x + 12); [IO.File]::WriteAllBytes("$at/check-in.bin", $each)
            $run = Invoke-AttentionCall $at $qemu_ -Everything -Noise (123456789 + $i); if ($run.Done -ne 1) { throw "Layer $($layers[$i]) alone: the program gave up, wait $($run.Quit)." }
            [Array]::Copy($run.Cache, 4096 * $pages[$i], $wanted, 4096 * $pages[$i], $room); [Array]::Copy($run.X, 0, $each, 0, $x); $separate += $run.Seconds
        }
        [BitConverter]::GetBytes($layers.Count).CopyTo($in, $x + 32); for ($i = 1; $i -lt $layers.Count; $i++) { [BitConverter]::GetBytes([int]$layers[$i]).CopyTo($in, $x + 28 + 8 * $i); [BitConverter]::GetBytes($pages[$i]).CopyTo($in, $x + 32 + 8 * $i) }
        [IO.File]::WriteAllBytes("$at/check-in.bin", $in); $together = Invoke-AttentionCall $at $qemu_ -Everything -Runner -Noise 987654321; if ($together.Done -ne 1) { throw "The runner gave up, wait $($together.Quit)." }
        Say "layers $($layers -join ', '), block ${block}: $($layers.Count) calls $($separate.ToString('0')) s in QEMU, one call $($together.Seconds.ToString('0')) s"
        Test-Same "x2 after layers $($layers -join ', '), block ${block}: one call and one each" $together.X $run.X
        Test-Same 'the caches, and all else that was given' $together.Cache $wanted
        if ($cases -contains 'late') {
            $late = Invoke-AttentionCall $at $qemu_ -Everything -Runner -Late -Noise 362436069; if ($late.Done -ne 1) { throw "The runner with a copying thread that pauses gave up, wait $($late.Quit)." }
            Test-Same "x2 of one call with a copying thread that pauses, block $block" $late.X $together.X; Test-Same 'its caches' $late.Cache $together.Cache
        }
    }
}
if ($cases -contains 'feed') { foreach ($now in $layers) { foreach ($block in 0, 1) { Test-Run 'feed' $block (Invoke-AttentionCall (New-Fixture $block 0 $false -feed) $qemu_ -Which feed) (Read-Numbers "block$block/exact/x2") 'x1' } } }
if ($cases.Where({ $_ -in 'phone', 'linephone' })) {
    $csv = "$PSScriptRoot/AttentionCall.Expected.csv"; $made = [Collections.Generic.List[object]]::new(); $there = @(if (Test-Path -LiteralPath $csv) { Import-Csv $csv })
    if ($cases -contains 'phone') { foreach ($now in $layers) { foreach ($one in $now -eq 3 ? (@('half', 0, 0), @('half', 1, 64), @('whole', 0, 0), @('whole', 1, 64), @('whole', 0, 320), @('feed', 0, 0), @('feed', 1, 64)) : (, @('whole', 1, 64))) {
            $program, $block, $past = $one; $half = $program -eq 'half'; $run = Invoke-AttentionCall (New-Fixture $block $past $half -feed:($program -eq 'feed')) $qemu_ -Which $program -Noise (362436069 + $block)
            if ($past -eq 64 * $block) { Test-Run "phone, $program" $block $run (Read-Numbers "block$block/exact/$($half ? 'x1' : 'x2')") ($program -eq 'feed' ? 'x1' : 'x') } elseif ($run.Done -ne 1) { throw 'The program gave up.' }
            for ($n = 0; $n -lt 4 * [AttentionCall]::Digests; $n++) { $d = [byte[]]$run.Digests[(128 * $n)..(128 * $n + 127)]; if ([Linq.Enumerable]::Any($d, [Func[byte, bool]] { param($b) $b -ne 0 })) { $made.Add([pscustomobject][ordered]@{ Program = $program; Layer = $now; Block = $block; Past = $past; Step = $n -shr 2; Hand = $n -band 3; Digest = [Convert]::ToHexString($d, 0, 16) }) } }
        } } }
    # the half as a line for the phone: on nothing, and on a cache of two chunks from the reference
    if ($cases -contains 'linephone') { foreach ($now in $layers) { foreach ($past in 0, 256) {
            $said = & "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ -Layer $now -Past $past -Line; Say $said; $run = Invoke-AttentionLine ($said -split ': \d+ tiles')[0] $qemu_ -Noise (362436069 + $past); if ($run.Done -ne 1 -or $run.Layer -ne $now) { throw "The line gave up, wait $($run.Quit)." }
            if (!$past) { $both = $run.X; foreach ($block in 0, 1) { $run.X = [byte[]]$both[(1310720 * $block)..(1310720 * $block + 1310719)]; Test-Run 'phone, line' $block $run (Read-Numbers "block$block/exact/x1") } }
            for ($n = 0; $n -lt 4 * [AttentionLine]::Digests; $n++) { $d = [byte[]]$run.Digests[(128 * $n)..(128 * $n + 127)]; if ([Linq.Enumerable]::Any($d, [Func[byte, bool]] { param($b) $b -ne 0 })) { $made.Add([pscustomobject][ordered]@{ Program = 'line'; Layer = $now; Block = 0; Past = $past; Step = $n -shr 2; Hand = $n -band 3; Digest = [Convert]::ToHexString($d, 0, 16) }) } }
        } } }
    $of_ = { [int]$_.Layer -in $layers -and ($cases -contains ($_.Program -eq 'line' ? 'linephone' : 'phone')) }; $rest = $there.Where({ !(& $of_) }); $there = $there.Where($of_)
    if ($write_) { @($rest) + $made | Sort-Object -Stable { [int]$_.Layer } | Export-Csv -LiteralPath $csv -UseQuotes AsNeeded; Say "$($made.Count) digests written" }
    else { $was = ($there | ForEach-Object { $_.psobject.Properties.Value -join ' ' }) -join "`n"; $is = ($made | ForEach-Object { $_.psobject.Properties.Value -join ' ' }) -join "`n"; if ($was -cne $is) { $bad++; Say 'NOT THE SAME: the digests and AttentionCall.Expected.csv' } else { Say "the same: $($made.Count) digests and AttentionCall.Expected.csv" } }
}
if ($cases.Where({ $_ -in 'long', 'chain', 'line' })) {
    # the exact layer on a past of any length: the reference's own steps, in double precision
    . "$root/qwen/Qwen.ps1"; Import-Qwen; $file = ([type]'Safetensors')::Open("$($given_.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])")
    function Get-Exact([string]$matrix, [double[]]$z) {
        $t = $file.Find("model.language_model.layers.$now.$matrix.weight"); $m = @{ Outputs = [int]$t.Dimensions[0]; Across = [int]$t.Dimensions[1]; Raw = $t.Bytes(0, $t.Length) }; $m.S = $P::Scales($m.Raw, $m.Outputs * $m.Across); $m.T = [sbyte[]]::new([long]$m.Outputs * 128 * $m.Across); $m.Z = $P::About($z); $m.Y = [double[]]::new(64 * $m.Outputs)
        0..($threads_ - 1) | ForEach-Object -ThrottleLimit $threads_ -Parallel { $m = $using:m; $of = $using:threads_; $a = [int][Math]::Floor($m.Outputs * $_ / $of); $b = [int][Math]::Floor($m.Outputs * ($_ + 1) / $of); ($using:P)::Codes($m.Raw, $m.Across, $m.T, $a, $b); ($using:P)::Ternary($m.T, $m.S, $m.Outputs, 128 * $m.Across, $m.Z, $m.Y, $a, $b) }; , $m.Y
    }
    function Get-Gains([string]$name, [int]$width) { , [double[]]$P::Wide($file.Find("model.language_model.layers.$now.$name.weight").Floats(0, $width)) }
    $signs = @{}; foreach ($width in 5120, 6144, 17408) { $signs[$width] = [double[]]($file.Find("signs.$width").Bytes(0, $width).ForEach({ $_ -gt 127 ? -1 : 1 })) }
    # the keys and values before this block come in, and its own are added to them
    function Get-Layer([int]$block, [int]$past, [double[]]$keys, [double[]]$values_, [switch]$half) {
        $room = $keys.Length / 1024; $x = Read-Numbers "block$block/exact/x"; $z = $P::Spin($P::Norm($x, (Get-Gains 'input_layernorm' 5120), 1.0 / 5120), $signs[5120]); 
        $new = Get-Exact 'self_attn.k_proj' $z; $newValues = Get-Exact 'self_attn.v_proj' $z; $asks = Get-Exact 'self_attn.q_proj' $z; $gains = Get-Gains 'self_attn.k_norm' 256; foreach ($h in 0..3) { $P::Keep($h, $new, $gains, $past, $room, $keys); $P::KeepValues($h, $newValues, $past, $room, $values_) }
        $turned = [double[]]::new(393216); $shares = [double[]]::new(1536 * $room); $read = [double[]]::new(393216); $e = [double[]]::new(393216); $gains = Get-Gains 'self_attn.q_norm' 256; foreach ($h in 0..23) { $P::Look($h, $asks, $gains, $keys, $values_, $past, $room, $turned, $shares, $read, $e) }
        $x1 = $P::Plus($x, (Get-Exact 'self_attn.o_proj' $P::Spin($e, $signs[6144]))); if ($half) { return , $x1 }; $z = $P::Spin($P::Norm($x1, (Get-Gains 'post_attention_layernorm' 5120), 1.0 / 5120), $signs[5120])
        , $P::Plus($x1, (Get-Exact 'mlp.down_proj' $P::Spin($P::Gate((Get-Exact 'mlp.gate_proj' $z), (Get-Exact 'mlp.up_proj' $z)), $signs[17408])))
    }
    foreach ($now in $layers) { if ($cases -contains 'long') { foreach ($one in @(1, 64), @(0, 320)) {
        $at = New-Fixture $one[0] $one[1] $false; $tables = [IO.File]::ReadAllBytes("$at/check-tables.bin"); $room = 512; $cache = [byte[]]$tables[($tables.Length - 4096 * $room)..($tables.Length - 1)]; $keys = [double[]]::new(1024 * $room); $values_ = [double[]]::new(1024 * $room); $C::Kept($cache, 0, $room, $one[1], [Math]::Pow(2, (Get-AttentionValueBits $now)), $keys, $values_); $want = Get-Layer $one[0] $one[1] $keys $values_
        # the layer worked out here is the reference's where there is one
        if ($one[1] -eq 64) { $off = $P::Off((Read-Numbers 'block1/exact/x2'), $want, 5120); Say "the exact layer as worked out here is $((100 * $off[0]).ToString('0.0000')) % from the reference, whose cache is not rounded"; if ($off[0] -gt 0.001) { throw 'The layer as worked out here is not the reference''s.' } }
        else { Test-Run "long, $($one[1]) before" $one[0] (Invoke-AttentionCall $at $qemu_) $want }
    } }
    # the half as a line, 128 rows a call, each on what the program itself left: 0, 128 and 256 positions before
    if ($cases -contains 'line') {
        $room = 512; $keys = [double[]]::new(1024 * $room); $values_ = [double[]]::new(1024 * $room); $held = [byte[]]::new(4096 * $room); $C::Noise($held, 0, $held.Length, 521288629)
        foreach ($n in 0..2) {
            $want = foreach ($block in 0, 1) { , (Get-Layer $block (128 * $n + 64 * $block) $keys $values_ -half) }; $said = & "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ -Layer $now -Past (128 * $n) -Line; Say $said
            $run = Invoke-AttentionLine ($said -split ': \d+ tiles')[0] $qemu_ -Cache $held -Noise (1013904223 + $n); $held = $run.Cache; $both = $run.X; foreach ($block in 0, 1) { $run.X = [byte[]]$both[(1310720 * $block)..(1310720 * $block + 1310719)]; Test-Run "line, $(128 * $n + 64 * $block) before" $block $run $want[$block] }
        }
        $gotKeys = [double[]]::new(1024 * $room); $gotValues = [double[]]::new(1024 * $room); $C::Kept($held, 0, $room, 384, [Math]::Pow(2, (Get-AttentionValueBits $now)), $gotKeys, $gotValues)
        foreach ($one in @('keys', $keys, $gotKeys), @('values', $values_, $gotValues)) { $off = $P::Off($one[1], $one[2], 256); $ok = $off[0] -le 0.03 -and $off[1] -le 0.10; if (!$ok) { $bad++ }; $table.Add([pscustomobject]@{ Layer = $now; Case = "line, kept $($one[0])"; Block = ''; RelativeRms = '{0:0.000} %' -f (100 * $off[0]); Worst = '{0:0.000} %' -f (100 * $off[1]); WhatTheLayerAdds = ''; OK = $ok }) }
    }
    if ($cases -contains 'chain') {
        $room = 512; $keys = [double[]]::new(1024 * $room); $values_ = [double[]]::new(1024 * $room); $held = [byte[]]::new(4096 * $room); $C::Noise($held, 0, $held.Length, 521288629)
        foreach ($n in 0..4) {
            $block = $n -band 1; $want = Get-Layer $block (64 * $n) $keys $values_; $run = Invoke-AttentionCall (New-Fixture $block (64 * $n) $false) $qemu_ -Cache $held -Noise (1013904223 + $n); Test-Run "chain, $(64 * $n) before" $block $run $want; $held = $run.Cache
            if ($n -lt 2) { $off = $P::Off((Read-Numbers "block$n/exact/x2"), $want, 5120); if ($off[0] -gt 0.00001) { throw "The layer as worked out here is $($off[0]) from the reference's." } }
        }
        # what the program keeps, after all five, against the exact keys and values
        $gotKeys = [double[]]::new(1024 * $room); $gotValues = [double[]]::new(1024 * $room); $C::Kept($held, 0, $room, 320, [Math]::Pow(2, (Get-AttentionValueBits $now)), $gotKeys, $gotValues)
        foreach ($one in @('keys', $keys, $gotKeys), @('values', $values_, $gotValues)) { $off = $P::Off($one[1], $one[2], 256); $ok = $off[0] -le 0.03 -and $off[1] -le 0.10; if (!$ok) { $bad++ }; $table.Add([pscustomobject]@{ Layer = $now; Case = "chain, kept $($one[0])"; Block = ''; RelativeRms = '{0:0.000} %' -f (100 * $off[0]); Worst = '{0:0.000} %' -f (100 * $off[1]); WhatTheLayerAdds = ''; OK = $ok }) }
    } }
    $file.Close()
}
if ($cases -contains 'among') { foreach ($now in $layers) {
    # behind another layer and its cache, which must come back as they were
    $other = $now -eq 7 ? 63 : 7; $alone = Invoke-AttentionCall (New-Fixture 1 64 $false) $qemu_; $at = New-Fixture 1 64 $false $other; $tables = [IO.File]::ReadAllBytes("$at/check-tables.bin"); $size = 4 * 4 * [AttentionCall]::ChunkBytes
    $C::Noise($tables, $tables.Length - 2 * $size, $size, 521288629); [IO.File]::WriteAllBytes("$at/check-tables.bin", $tables); $run = Invoke-AttentionCall $at $qemu_ -Everything
    if ($alone.Layer -ne $now -or $run.Layer -ne $now) { throw 'The program ran another layer.' }; Test-Same "x2 of layer $now alone, and behind layer $other" $alone.X $run.X; Test-Same 'its digests' $alone.Digests $run.Digests; Test-Same 'its cache' $alone.Cache ([byte[]][ArraySegment[byte]]::new($run.Cache, $tables.Length - $size, $size))
    $mine = $tables.Length - $size; Test-Same 'all else that was given, before and after' ([byte[]][ArraySegment[byte]]::new($tables, 0, $mine)) ([byte[]][ArraySegment[byte]]::new($run.Cache, 0, $mine))
} }
if ($cases -contains 'late') {
    $at = New-Fixture 1 64 $true; $prompt = Invoke-AttentionCall $at $qemu_ -Which half; $late = Invoke-AttentionCall $at $qemu_ -Which half -Late -Seconds 120
    Test-Same 'x1 with a copying thread that pauses, and with one that doesn''t' $prompt.X $late.X; Test-Same 'the digests' $prompt.Digests $late.Digests; Test-Same 'the cache' $prompt.Cache $late.Cache
}
if ($cases -contains 'linelate') {
    $at = (& "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ -Layer $now -Past 256 -Line) -split ': \d+ tiles'; $prompt = Invoke-AttentionLine $at[0] $qemu_; $late = Invoke-AttentionLine $at[0] $qemu_ -Late; Test-Same 'the line''s x1 with a copying thread that pauses, and with one that doesn''t' $prompt.X $late.X; Test-Same 'the digests' $prompt.Digests $late.Digests; Test-Same 'the cache' $prompt.Cache $late.Cache
}
if ($cases -contains 'linetouch') { $at = (& "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ -Layer $now -Line) -split ': \d+ tiles'; $run = Invoke-AttentionLine $at[0] $qemu_ -Touch; if ($run.Done -ne 1) { $bad++; Say "The phone's own steps for the unit didn't come to the end, wait $($run.Quit)." } else { Say 'line, touch: the phone''s own steps for the unit, with loads and stores in place of its words, came to the end' } }
if ($cases -contains 'linestall') { $at = (& "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ -Layer $now -Line) -split ': \d+ tiles'; $run = Invoke-AttentionLine $at[0] $qemu_ -Stall; if ($run.Done -ne 2 -or !$run.Quit) { $bad++; Say 'The copies stopped and the line did not say so.' } else { Say "line, stall: the copies stopped, wait $($run.Quit) gave up, all threads left, done says 2" } }
if ($cases -contains 'stall') { $run = Invoke-AttentionCall (New-Fixture 0 0 $true) $qemu_ -Which half -Stall; if ($run.Done -ne 2 -or !$run.Quit) { $bad++; Say 'The copies stopped and the program did not say so.' } else { Say "stall: the copies stopped, wait $($run.Quit) gave up, all threads left, done says 2" } }
if ($results_) { $table | Export-Csv -LiteralPath $results_ -UseQuotes AsNeeded }; $table | Format-Table -AutoSize | Out-String -Width 160 | Write-Host
if ($bad) { throw "$bad checks failed." }; Write-Host 'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
