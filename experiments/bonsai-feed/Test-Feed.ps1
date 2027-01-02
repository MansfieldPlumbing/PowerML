#requires -Version 7.7
<#
.SYNOPSIS
Runs the feed-forward half's one call in QEMU for any of Bonsai 2.5 27B's layers and 64, 128 or 192 rows, and holds x2 against exact arithmetic. No phone.
.DESCRIPTION
The matrix unit, the copies and the threads are stand-ins (../bonsai-attention/README.md, "What stands in"). Limits as for the whole layer, set before its first run: 3 % relative RMS, no number off by more than 10 % of its row's
largest. Each 64 rows must come out the same whatever stands beside them. -Write puts the digests into Feed.Expected.csv, otherwise they are held against it. -Late and -Stall: copies that come late, or stop after 100. -Touch, for -Line: the steps that the phone's library has around the matrix unit, with loads and stores in place of its words; they have to come to the end. -Deep, for -Line: the unit takes two tiles a pass, 64 outputs; the same digests.
.EXAMPLE
./experiments/bonsai-feed/Test-Feed.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 1, 2
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(0, 63)][int[]]$Layer = 3, [ValidateRange(1, 4)][int[]]$RowGroups = 1, [int]$Places = 0, [int]$Ring = 8, [ValidateSet(128, 1024, 5120)][int]$Interval = 128, [switch]$Line, [int]$Tiles = 8, [switch]$Write, [switch]$Late, [switch]$Stall, [switch]$Touch, [switch]$Deep)
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $given_ = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Psc = $psc_ }; $tool = Split-Path $psc_
$qemu_ = $Qemu; $layers_ = $Layer; $counts_ = $RowGroups; $places_ = $Places; $ring_ = $Ring; $interval_ = $Interval; $line_ = [bool]$Line; $tiles_ = $Tiles; $write_ = [bool]$Write; $late_ = [bool]$Late; $stall_ = [bool]$Stall; $touch_ = [bool]$Touch; $deep_ = [bool]$Deep; $work = "$root/build/bonsai-attention"; $null = New-Item -ItemType Directory -Force $work
$clock_ = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock_.Elapsed.TotalSeconds, $text) }
$lines = [IO.File]::ReadAllLines("$tool/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$tool/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime $work; . "$PSScriptRoot/Feed.Program.ps1"; . "$PSScriptRoot/Line.Program.ps1"; . "$PSScriptRoot/../bonsai-attention/AttentionCall.Emulator.ps1"; . "$PSScriptRoot/../bonsai-attention/AttentionCall.Layer.ps1"; . "$root/qwen/Qwen.ps1"; Import-Qwen
$csv = "$PSScriptRoot/$($line_ ? 'Line' : 'Feed').Expected.csv"; $there = @(if (Test-Path -LiteralPath $csv) { Import-Csv $csv }); $made = [Collections.Generic.List[object]]::new(); $table = [Collections.Generic.List[object]]::new(); $bad = 0; $ones = [double[]]::new(64); [Array]::Fill([double[]]$ones, [double][Math]::Pow(2, -20)); $x = [FeedCall]::XBytes
# x2 in double precision with the steps that long sums have, or as odd parts of 127 of each output's largest: 8-bit codes as the chip makes them are left out of it, so what differs is both the codes and the chip
function Get-SharedAnswer([int]$number, [double[]]$x1) {
    $file = ([type]'Safetensors')::Open("$($given_.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $layer = "model.language_model.layers.$number"; $sign = { param($n) [double[]]($file.Find("signs.$n").Bytes(0, $n).ForEach({ $_ -gt 127 ? -1.0 : 1.0 })) }
    $all = Get-AttentionMatrices $file $number @('mlp.gate_proj', 'mlp.up_proj', 'mlp.down_proj') $P 16 -Weights; $n = [double[]]$P::Wide($file.Find("$layer.post_attention_layernorm.weight").Floats(0, 5120))
    $times = { param($name, $z) $m = $all["mlp.$name"]; $shared = [double[]]::new($m.S.Length); $sets = ($name -eq 'down_proj' ? 1024 : $interval_) / 128; $y = [double[]]::new(64 * $m.Outputs)
        0..15 | ForEach-Object -ThrottleLimit 16 -Parallel { $m = $using:m; $a = [int]($m.Outputs * $_ / 16); $b = [int]($m.Outputs * ($_ + 1) / 16); $null = $using:line_ ? ($using:C)::Parts($m.S, $m.Across, $a, $b, $using:shared) : ($using:C)::Shared($m.T, $m.S, $m.Across, $using:sets, $a, $b, $using:shared); ($using:P)::Ternary($m.T, $using:shared, $m.Outputs, 128 * $m.Across, $using:z, $using:y, $a, $b) }; , $y }
    $z = $P::About($P::Spin($P::Norm($x1, $n, 1 / 5120), (& $sign 5120))); $gate = & $times 'gate_proj' $z; $up = & $times 'up_proj' $z; $inner = $P::About($P::Spin($P::Gate($gate, $up), (& $sign 17408))); $down = & $times 'down_proj' $inner; $file.Close(); , [double[]]$P::Plus($x1, $down)
}
foreach ($now in $layers_) { $alone = @{}; $wants = @{}; foreach ($count in $counts_) {
        $said = & "$PSScriptRoot/New-FeedFixture.ps1" @given_ -Layer $now -RowGroups $count -Interval $interval_ -Line:$line_; Say $said; $folder_ = ($said -split ': \d+ tiles')[0]
        $P = [Reflection.Assembly]::LoadFrom(@(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1].FullName).GetType('BonsaiPlain', $true)
        $A, $C = foreach ($name in 'Attention', 'AttentionCall') { [Reflection.Assembly]::LoadFrom("$work/${name}Plain-$((Get-FileHash "$PSScriptRoot/../bonsai-attention/$name.Arithmetic.ps1").Hash.Substring(0, 16)).dll").GetType("${name}Plain", $true) }
        $steps = $line_ ? (New-LineSteps -Emulate -Groups $count -Places ($places_ ? $places_ : 4) -Bytes $tiles_ -Ring ([Math]::Min(4, $ring_)) -Late:$late_ -Stall:$stall_ -Touch:$touch_ -Deep:$deep_) : (New-FeedSteps -Emulate -Groups $count -Places ($places_ ? $places_ : $count -gt 2 ? 2 : 4) -Ring $ring_ -Interval $interval_ -Late:$late_ -Stall:$stall_); $in = [IO.File]::ReadAllBytes("$folder_/check-in.bin"); $tables = [IO.File]::ReadAllBytes("$folder_/check-tables.bin")
        $first = $line_ ? (Get-LineStacks $count 0) : (Get-FeedStacks $count 0); $all = Invoke-CallSteps $steps $in $tables $folder_ $qemu_ $first $tables.Length 300 (88675123 + $count); $done = [BitConverter]::ToInt32($all, 44); $quit = [BitConverter]::ToInt32($all, 176)
        if ($stall_) { if ($done -eq 2) { Say "layer $now, $(64 * $count) rows: the copies stopped, wait $quit gave up, all threads left; it says $(@(0..9).ForEach({ [BitConverter]::ToInt32($all, 1024 + 4 * $_) }) -join ' ')" } else { $bad++; Say "the copies stopped, and done says $done" }; continue }
        if ($done -ne 1 -or [BitConverter]::ToInt32($all, 180) -ne $now) { throw "Layer ${now}: done says $done, wait $quit." }; Say "layer $now, $(64 * $count) rows: one call, $($script:ranSeconds.ToString('0')) s in QEMU, $($steps.VtcmUsed) bytes of fast memory"
        if ($touch_) { Say 'the phone''s own steps for the unit, with loads and stores in place of its words, came to the end'; continue }
        for ($g = 0; $g -lt $count; $g++) {
            $block = $g -band 1; $bytes = [byte[]]::new($x); [Buffer]::BlockCopy($all, $first - ($count - $g) * $x, $bytes, 0, $x); $want = foreach ($name in 'x2', 'x1') { $b = [IO.File]::ReadAllBytes("$($given_.Values)/layer$now/block$block/exact/$name.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , [double[]]$P::Wide($v) }; if ($interval_ -ne 128) { if (!$wants[$block]) { $wants[$block] = Get-SharedAnswer $now $want[1] }; $want = @($wants[$block], $want[1]) }
            if ($line_) { if (!$wants[$block]) { $wants[$block] = Get-SharedAnswer $now $want[1] } }
            $got = $A::Numbers($bytes, 0, 64, 5120, 20480, $ones); $off = $P::Off($want[0], $got, 5120); $minus = [double[]]::new($got.Length); for ($i = 0; $i -lt $minus.Length; $i++) { $minus[$i] = -$want[1][$i] }; $adds = $P::Off($P::Plus($want[0], $minus), $P::Plus($got, $minus), 5120); $ok = $off[0] -le 0.03 -and $off[1] -le 0.10
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 16); if ($alone[$block] -and $alone[$block] -cne $hash) { $ok = $false }; $alone[$block] = $hash; if (!$ok) { $bad++ }
            $table.Add([pscustomobject]@{ Layer = $now; Rows = 64 * $count; Group = $g; Block = $block; RelativeRms = '{0:0.000} %' -f (100 * $off[0]); Worst = '{0:0.000} %' -f (100 * $off[1]); WhatItAdds = '{0:0.00} %' -f (100 * $adds[0]); Parts = $line_ ? ('{0:0.00} %' -f (100 * $P::Off($P::Plus($want[0], $minus), $P::Plus($wants[$block], $minus), 5120)[0])) : ''; X2 = $hash; OK = $ok })
        }
        for ($n = 0; $n -lt 4 * ($line_ ? [LineCall]::Digests : [FeedCall]::Digests); $n++) { $d = [byte[]]$all[(4096 + 128 * $n)..(4223 + 128 * $n)]; if ([Linq.Enumerable]::Any($d, [Func[byte, bool]] { param($b) $b -ne 0 })) { $made.Add([pscustomobject][ordered]@{ Layer = $now; Groups = $count; Step = $n -shr 2; Hand = $n -band 3; Digest = [Convert]::ToHexString($d, 0, 16) }) } }
    } }
$table | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
if ($made.Count) {
    $mine = { param($one) [int]$one.Layer -in $layers_ -and [int]$one.Groups -in $counts_ }; $text = { param($list) ($list | Sort-Object -Stable { [int]$_.Layer }, { [int]$_.Groups } | ForEach-Object { $_.psobject.Properties.Value -join ' ' }) -join "`n" }
    if ($interval_ -ne 128) { if ($write_) { throw 'Only the model as it is has digests in Feed.Expected.csv.' } }
    elseif ($write_) { @($there.Where({ !(& $mine $_) })) + $made | Sort-Object -Stable { [int]$_.Layer }, { [int]$_.Groups } | Export-Csv -LiteralPath $csv -UseQuotes AsNeeded; Say "$($made.Count) digests written" }
    elseif ((& $text $there.Where({ & $mine $_ })) -cne (& $text $made)) { $bad++; Say 'NOT THE SAME: the digests and Feed.Expected.csv' } else { Say "the same: $($made.Count) digests and Feed.Expected.csv" }
}
if ($bad) { throw "$bad checks failed." }; 'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
