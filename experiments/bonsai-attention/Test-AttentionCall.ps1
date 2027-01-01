#requires -Version 7.7
<#
.SYNOPSIS
Bonsai's full attention layer (layer 3) as one program: run whole in QEMU and held against the layer reference. No phone.
.DESCRIPTION
The program is AttentionCall.Program.ps1's, the same steps that New-AttentionCallLibrary.ps1 puts into the phone's library, apart from what QEMU does not have: the matrix unit (a vector
routine gives the same sums from the same weights and codes), the DMA (a thread of its own walks the same descriptors and copies), fast memory (plain memory, full of noise before the run), and
QuRT's threads and locks (Linux threads). QEMU says nothing about time.

Cases, each a whole run: half: x to x1 in both blocks, block 1 on the cache that block 0's run left. whole: x to x2, likewise. phone: the two blocks as the phone gets them, block 1's cache from
the reference, and the long one. long: 320 positions before the block, so that older keys and values are streamed; the exact answer is worked out here. late: the copying thread pauses between
marking a copy done and looking for the next, which a descriptor used again too soon does not survive. stall: the copies stop early, and every thread has to leave.
Limits are Test-Attention.ps1's for a run: 3 % relative RMS, no number off by more than 10 % of its row's largest.
-Keep is the folder that Test-Attention.ps1 -Keep wrote: then x1 and the cache have to be the separate kernels' bytes. -Write puts the phone cases' digests into AttentionCall.Expected.csv;
without it they have to be the ones that are there. Each of half, whole, phone and long takes one to two minutes or less.
.EXAMPLE
./experiments/bonsai-attention/Test-AttentionCall.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Case half, whole
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateSet('half', 'whole', 'phone', 'long', 'late', 'stall')][string[]]$Case = @('half', 'whole', 'phone', 'long', 'late', 'stall'), [string]$Keep, [switch]$Write, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $given_ = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Psc = $psc_ }; $tool = Split-Path $psc_; $qemu_ = $Qemu; $cases = $Case; $keep_ = $Keep ? (Resolve-Path -LiteralPath $Keep).Path : ''; $write_ = [bool]$Write; $threads_ = $Threads
$work = "$root/build/bonsai-attention"; $null = New-Item -ItemType Directory -Force $work; $clock = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock.Elapsed.TotalSeconds, $text) }
$lines = [IO.File]::ReadAllLines("$tool/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$tool/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime $work
. "$PSScriptRoot/AttentionCall.Program.ps1"; . "$PSScriptRoot/AttentionCall.Emulator.ps1"
function New-Fixture([int]$block, [int]$past, [bool]$half) { $said = & "$PSScriptRoot/New-AttentionCallFixture.ps1" @given_ -Block $block -Past $past -Half:$half; Say $said; ($said -split ': \d+ tiles')[0] }
function Read-Numbers([string]$path) { $b = [IO.File]::ReadAllBytes("$($given_.Values)/layer3/$path.f32"); $f = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $f, 0, $b.Length); , [double[]]$P::Wide($f) }
$bad = 0; $table = [Collections.Generic.List[object]]::new(); $ones = [double[]]::new(64); [Array]::Fill([double[]]$ones, [double][Math]::Pow(2, -20))
function Test-Run([string]$what, [int]$block, $run, [double[]]$want) {
    if ($run.Done -ne 1) { throw "$what, block ${block}: the program gave up, wait $($run.Quit)." }
    $got = $A::Numbers($run.X, 0, 64, 5120, 20480, $ones); $off = $P::Off($want, $got, 5120); $minus = Read-Numbers "block$block/exact/x"; for ($i = 0; $i -lt $minus.Length; $i++) { $minus[$i] = -$minus[$i] }; $adds = $P::Off($P::Plus($want, $minus), $P::Plus($got, $minus), 5120)
    $ok = $off[0] -le 0.03 -and $off[1] -le 0.10; if (!$ok) { $script:bad++ }
    $table.Add([pscustomobject]@{ Case = $what; Block = $block; RelativeRms = '{0:0.000} %' -f (100 * $off[0]); Worst = '{0:0.000} %' -f (100 * $off[1]); WhatTheLayerAdds = '{0:0.00} %' -f (100 * $adds[0]); OK = $ok }); Say "$what, block ${block}: one call, $($run.Seconds.ToString('0')) s in QEMU"
}
function Test-Same([string]$what, [byte[]]$one, [byte[]]$other) { if (![Linq.Enumerable]::SequenceEqual($one, $other)) { $script:bad++; Say "NOT THE SAME: $what" } else { Say "the same bytes: $what" } }
# A cache of one chunk a head, as Test-Attention.ps1 keeps it: all keys, then all values
function Get-Chunk([byte[]]$cache, [int]$part) { $made = [byte[]]::new(262144); $room = $cache.Length / 4; for ($h = 0; $h -lt 4; $h++) { [Array]::Copy($cache, $room * $h + 65536 * $part, $made, 65536 * $h, 65536) }; , $made }
$null = New-Fixture 0 0 $true      # compiles the arithmetic where that is still to do
$P = [Reflection.Assembly]::LoadFrom(@(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1].FullName).GetType('BonsaiPlain', $true)
$A, $C = foreach ($name in 'Attention', 'AttentionCall') { [Reflection.Assembly]::LoadFrom("$work/${name}Plain-$((Get-FileHash "$PSScriptRoot/$name.Arithmetic.ps1").Hash.Substring(0, 16)).dll").GetType("${name}Plain", $true) }
# the first thread's progress words must not share 64 bytes with a descriptor or with another thread's: New-AttentionCallSteps checks its own map
foreach ($one in $cases.Where({ $_ -in 'half', 'whole' })) {
    $half = $one -eq 'half'; $name = $half ? 'x1' : 'x2'; $first = New-Fixture 0 0 $half; $second = New-Fixture 1 64 $half
    $run = Invoke-AttentionCall $first $qemu_ -Half:$half; Test-Run $one 0 $run (Read-Numbers "block0/exact/$name"); $held = $run.Cache
    if ($keep_ -and $half) { Test-Same 'x1 of block 0, and the separate kernels''' $run.X ([IO.File]::ReadAllBytes("$keep_/x1-0.bin")) }
    $run = Invoke-AttentionCall $second $qemu_ -Half:$half -Cache $held -Noise 88675123; Test-Run $one 1 $run (Read-Numbers "block1/exact/$name")
    if ($keep_) { if ($half) { Test-Same 'x1 of block 1, and the separate kernels''' $run.X ([IO.File]::ReadAllBytes("$keep_/x1-1.bin")) }; Test-Same 'the keys kept after both blocks, and the separate kernels''' (Get-Chunk $run.Cache 0) ([IO.File]::ReadAllBytes("$keep_/keys-1.bin")); Test-Same 'the values' (Get-Chunk $run.Cache 1) ([IO.File]::ReadAllBytes("$keep_/values-1.bin")) }
}
if ($cases -contains 'phone') {
    $csv = "$PSScriptRoot/AttentionCall.Expected.csv"; $made = [Collections.Generic.List[object]]::new(); $there = @(if (Test-Path -LiteralPath $csv) { Import-Csv $csv })
    foreach ($one in @('half', 0, 0), @('half', 1, 64), @('whole', 0, 0), @('whole', 1, 64), @('whole', 0, 320)) {
            $program, $block, $past = $one; $half = $program -eq 'half'; $run = Invoke-AttentionCall (New-Fixture $block $past $half) $qemu_ -Half:$half -Noise (362436069 + $block)
            if ($past -eq 64 * $block) { Test-Run "phone, $program" $block $run (Read-Numbers "block$block/exact/$($half ? 'x1' : 'x2')") } elseif ($run.Done -ne 1) { throw 'The program gave up.' }
            for ($n = 0; $n -lt 4 * [AttentionCall]::Digests; $n++) { $d = [byte[]]$run.Digests[(128 * $n)..(128 * $n + 127)]; if ([Linq.Enumerable]::Any($d, [Func[byte, bool]] { param($b) $b -ne 0 })) { $made.Add([pscustomobject][ordered]@{ Program = $program; Block = $block; Past = $past; Step = $n -shr 2; Hand = $n -band 3; Digest = [Convert]::ToHexString($d, 0, 16) }) } }
        }
    if ($write_) { $made | Export-Csv -LiteralPath $csv -UseQuotes AsNeeded; Say "$($made.Count) digests written" }
    else { $was = ($there | ForEach-Object { $_.psobject.Properties.Value -join ' ' }) -join "`n"; $is = ($made | ForEach-Object { $_.psobject.Properties.Value -join ' ' }) -join "`n"; if ($was -cne $is) { $bad++; Say 'NOT THE SAME: the digests and AttentionCall.Expected.csv' } else { Say "the same: $($made.Count) digests and AttentionCall.Expected.csv" } }
}
if ($cases -contains 'long') {
    # the exact layer on a past of any length: the reference's own steps, in double precision
    . "$root/qwen/Qwen.ps1"; Import-Qwen; $file = ([type]'Safetensors')::Open("$($given_.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $layer = 'model.language_model.layers.3'
    function Get-Exact([string]$matrix, [double[]]$z) {
        $t = $file.Find("$layer.$matrix.weight"); $m = @{ Outputs = [int]$t.Dimensions[0]; Across = [int]$t.Dimensions[1]; Raw = $t.Bytes(0, $t.Length) }; $m.S = $P::Scales($m.Raw, $m.Outputs * $m.Across); $m.T = [sbyte[]]::new([long]$m.Outputs * 128 * $m.Across); $m.Z = $P::About($z); $m.Y = [double[]]::new(64 * $m.Outputs)
        0..($threads_ - 1) | ForEach-Object -ThrottleLimit $threads_ -Parallel { $m = $using:m; $of = $using:threads_; $a = [int][Math]::Floor($m.Outputs * $_ / $of); $b = [int][Math]::Floor($m.Outputs * ($_ + 1) / $of); ($using:P)::Codes($m.Raw, $m.Across, $m.T, $a, $b); ($using:P)::Ternary($m.T, $m.S, $m.Outputs, 128 * $m.Across, $m.Z, $m.Y, $a, $b) }; , $m.Y
    }
    function Get-Gains([string]$name, [int]$width) { , [double[]]$P::Wide($file.Find("$layer.$name.weight").Floats(0, $width)) }
    $signs = @{}; foreach ($width in 5120, 6144, 17408) { $signs[$width] = [double[]]($file.Find("signs.$width").Bytes(0, $width).ForEach({ $_ -gt 127 ? -1 : 1 })) }
    function Get-Layer([int]$block, [int]$past, [byte[]]$cache) {
        $room = $cache.Length / 4096; $x = Read-Numbers "block$block/exact/x"; $z = $P::Spin($P::Norm($x, (Get-Gains 'input_layernorm' 5120), 1.0 / 5120), $signs[5120]); $keys = [double[]]::new(1024 * $room); $values_ = [double[]]::new(1024 * $room); $C::Kept($cache, 0, $room, $past, $keys, $values_)
        $new = Get-Exact 'self_attn.k_proj' $z; $newValues = Get-Exact 'self_attn.v_proj' $z; $asks = Get-Exact 'self_attn.q_proj' $z; $gains = Get-Gains 'self_attn.k_norm' 256; foreach ($h in 0..3) { $P::Keep($h, $new, $gains, $past, $room, $keys); $P::KeepValues($h, $newValues, $past, $room, $values_) }
        $turned = [double[]]::new(393216); $shares = [double[]]::new(1536 * $room); $read = [double[]]::new(393216); $e = [double[]]::new(393216); $gains = Get-Gains 'self_attn.q_norm' 256; foreach ($h in 0..23) { $P::Look($h, $asks, $gains, $keys, $values_, $past, $room, $turned, $shares, $read, $e) }
        $x1 = $P::Plus($x, (Get-Exact 'self_attn.o_proj' $P::Spin($e, $signs[6144]))); $z = $P::Spin($P::Norm($x1, (Get-Gains 'post_attention_layernorm' 5120), 1.0 / 5120), $signs[5120])
        , $P::Plus($x1, (Get-Exact 'mlp.down_proj' $P::Spin($P::Gate((Get-Exact 'mlp.gate_proj' $z), (Get-Exact 'mlp.up_proj' $z)), $signs[17408])))
    }
    foreach ($one in @(1, 64), @(0, 320)) {
        $at = New-Fixture $one[0] $one[1] $false; $tables = [IO.File]::ReadAllBytes("$at/check-tables.bin"); $cache = [byte[]]$tables[(Get-AttentionCallStream)..($tables.Length - 1)]; $want = Get-Layer $one[0] $one[1] $cache
        # the layer worked out here is the reference's where there is one
        if ($one[1] -eq 64) { $off = $P::Off((Read-Numbers 'block1/exact/x2'), $want, 5120); Say "the exact layer as worked out here is $((100 * $off[0]).ToString('0.0000')) % from the reference, whose cache is not rounded"; if ($off[0] -gt 0.001) { throw 'The layer as worked out here is not the reference''s.' } }
        else { Test-Run "long, $($one[1]) before" $one[0] (Invoke-AttentionCall $at $qemu_) $want }
    }
    $file.Close()
}
if ($cases -contains 'late') {
    $at = New-Fixture 1 64 $true; $prompt = Invoke-AttentionCall $at $qemu_ -Half; $late = Invoke-AttentionCall $at $qemu_ -Half -Late -Seconds 120
    Test-Same 'x1 with a copying thread that pauses, and with one that doesn''t' $prompt.X $late.X; Test-Same 'the digests' $prompt.Digests $late.Digests; Test-Same 'the cache' $prompt.Cache $late.Cache
}
if ($cases -contains 'stall') { $run = Invoke-AttentionCall (New-Fixture 0 0 $true) $qemu_ -Half -Stall; if ($run.Done -ne 2 -or !$run.Quit) { $bad++; Say 'The copies stopped and the program did not say so.' } else { Say "stall: the copies stopped, wait $($run.Quit) gave up, all threads left, done says 2" } }
$table | Format-Table -AutoSize | Out-String -Width 160 | Write-Host
if ($bad) { throw "$bad checks failed." }; Write-Host 'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
