#requires -Version 7.4
# Reads what RingStream.Gate.Host.ps1 wrote: times per variant, whether the output is the verified run's, the split of one block by routine from the marks, and the clocks.
param([Parameter(Mandatory)][string]$Answer, [Parameter(Mandatory)][string]$Variants, [Parameter(Mandatory)][string]$Reference)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
function F([string]$format, [object[]]$values) { [string]::Format($culture, $format, $values) }
function Median($values) { $s = @($values | Sort-Object); if (!$s.Count) { return [double]::NaN }; ($s[[int][math]::Floor(($s.Count - 1) / 2)] + $s[[int][math]::Ceiling(($s.Count - 1) / 2)]) / 2.0 }
$text = [IO.File]::ReadAllText($Answer); $info = @{}
foreach ($line in [IO.File]::ReadAllLines($Variants)) { $o = @{}; foreach ($pair in $line.Split(' ')) { $two = $pair.Split('=', 2); if ($two.Length -eq 2) { $o[$two[0]] = $two[1] } }; $o.marks = $line.Substring($line.IndexOf(' marks=') + 7); $info[$line.Split(' ')[0]] = $o }
$passes = @([regex]::Matches($text, '(?m)^pass=(\S+) (\d+) rc=(-?\d+) stage=(-?\d+) done=(-?\d+) ms=([0-9.]+) ticks=(-?\d+) power=(-?\d+) core=(\d+) hmx=(\d+) clockrc=(-?\d+),(-?\d+) out=([0-9A-F]+)'))
# the verified output: the 8,192 bytes after the head of the earlier device run's page
$ref = [IO.File]::ReadAllBytes($Reference); [int]$head0 = $info['t1'].head
$truth = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$ref[$head0..($head0 + 8191)]))
$dsp = @{}
foreach ($tag in $info.Keys | Sort-Object) {
    $mine = @($passes | Where-Object { $_.Groups[1].Value -ceq $tag }); if (!$mine.Count) { "variant $tag gave nothing"; continue }
    $warm = @($mine | Where-Object { [int]$_.Groups[2].Value -gt 0 }); $good = @($mine | Where-Object { $_.Groups[3].Value -eq '0' -and $_.Groups[4].Value -eq '7' -and $_.Groups[5].Value -eq '1' -and $_.Groups[13].Value -ceq $truth }).Count
    $ms = Median ($warm | ForEach-Object { [double]::Parse($_.Groups[6].Value, $culture) }); $chip = Median ($warm | ForEach-Object { [long]$_.Groups[7].Value / 19200.0 }); $dsp[$tag] = $chip
    F 'variant {0}: host {1:0.000} ms, chip {2:0.000} ms (warm medians of {3}; cold chip {4:0.000}); core {5} Hz, hmx {6} Hz (rc {7},{8}; power rc {9}); calls {10}, DMA {11} bytes; output the verified one in {12} of {13}' @($tag, $ms, $chip, $warm.Count, ([long]$mine[0].Groups[7].Value / 19200.0), $warm[-1].Groups[9].Value, $warm[-1].Groups[10].Value, $warm[-1].Groups[11].Value, $warm[-1].Groups[12].Value, $warm[-1].Groups[8].Value, $info[$tag].calls, $info[$tag].bytes, $good, $mine.Count)
}
foreach ($power in 't', 'm', 'w', 'p', 'q') {
    $most = if ($power -in 'w', 'q') { 4 } else { 8 }
    if ($dsp.ContainsKey("${power}1") -and $dsp.ContainsKey("${power}$most")) {
        $each = ($dsp["${power}$most"] - $dsp["${power}1"]) / ($most - 1); F 'fit {0}: a block {1:0.000} ms, fixed per call {2:0.000} ms; at 4 blocks predicted {3:0.000}' @($power, $each, ($dsp["${power}1"] - $each), ($dsp["${power}1"] + 3 * $each))
    }
}
$names = 'mark', 'wait', 'tell', 'dma copy', 'hmx', 'twins', 'add', 'rescale', 'unpack'
foreach ($tag in $info.Keys | Where-Object { $_ -like '*m' } | Sort-Object) {
    $m = [regex]::Match($text, "(?m)^page=$tag (\S+)"); if (!$m.Success) { continue }
    $page = [Convert]::FromBase64String($m.Groups[1].Value); [int]$ticks = $info[$tag].ticks; [int]$row = $info[$tag].row
    $origin = [BitConverter]::ToInt64($page, 0)
    $calls = @(foreach ($mark in $info[$tag].marks.Split(';')) {
            $t, $k, $r = [int[]]$mark.Split(' '); $at = $ticks + $row * $t + 16 + 16 * $k
            [pscustomobject]@{ Thread = $t; Routine = $names[$r]; Start = ([BitConverter]::ToInt64($page, $at) - $origin); End = ([BitConverter]::ToInt64($page, $at + 8) - $origin) }
        })
    [long]$total = [BitConverter]::ToInt64($page, 8) - $origin
    # HMX busy share first, then what else ran while it was not: every stretch between two marks' edges
    $edges = @(@(0L; $total; $calls.Start; $calls.End) | Sort-Object -Unique); $ticksIn = @{ hmx = 0L; 'vector work only' = 0L; 'DMA only' = 0L; 'vector work and DMA' = 0L; 'neither (handoff, waits, setup)' = 0L }
    for ($i = 0; $i + 1 -lt $edges.Count; $i++) {
        $from = $edges[$i]; $now = @($calls | Where-Object { $_.Start -le $from -and $_.End -gt $from } | ForEach-Object Routine)
        $vector = @($now | Where-Object { $_ -in 'twins', 'add', 'rescale', 'unpack' }).Count; $dma = $now -contains 'dma copy'
        $key = if ($now -contains 'hmx') { 'hmx' } elseif ($vector -and $dma) { 'vector work and DMA' } elseif ($vector) { 'vector work only' } elseif ($dma) { 'DMA only' } else { 'neither (handoff, waits, setup)' }
        $ticksIn[$key] += $edges[$i + 1] - $from
    }
    F '{0}: HMX busy {1:0.0} % of the call. While it was not: vector work only {2:0.0} %, vector work and DMA {3:0.0} %, DMA only {4:0.0} %, neither {5:0.0} %' @($tag, (100.0 * $ticksIn.hmx / $total), (100.0 * $ticksIn['vector work only'] / $total), (100.0 * $ticksIn['vector work and DMA'] / $total), (100.0 * $ticksIn['DMA only'] / $total), (100.0 * $ticksIn['neither (handoff, waits, setup)'] / $total))
    F '{0}: from the marks, in one call of {1} ticks ({2:0.000} ms):' @($tag, ([BitConverter]::ToInt64($page, 8) - $origin), (([BitConverter]::ToInt64($page, 8) - $origin) / 19200.0))
    foreach ($group in $calls | Group-Object Routine) {
        $sum = ($group.Group | ForEach-Object { $_.End - $_.Start } | Measure-Object -Sum -Maximum)
        # the time at least one call of the routine was running
        $covered = 0L; $until = 0L; foreach ($c in $group.Group | Sort-Object Start) { if ($c.End -gt $until) { $covered += $c.End - [math]::Max($c.Start, $until); $until = $c.End } }
        F '  {0}: {1} calls on threads {2}, {3:0.000} ms summed, {4:0.000} ms with one running, longest {5:0.000} ms' @($group.Name, $group.Count, (($group.Group.Thread | Sort-Object -Unique) -join ','), ($sum.Sum / 19200.0), ($covered / 19200.0), ($sum.Maximum / 19200.0))
    }
    foreach ($t in 0..([int]$info[$tag].threads - 1)) {
        $at = $ticks + $row * $t; $start = [BitConverter]::ToInt64($page, $at); $end = [BitConverter]::ToInt64($page, $at + 8); $wait = [BitConverter]::ToUInt32($page, $at + $row - 4)
        $busy = ($calls | Where-Object Thread -eq $t | ForEach-Object { $_.End - $_.Start } | Measure-Object -Sum).Sum
        F '  thread {0}: alive {1:0.000} ms, recorded waiting {2:0.000} ms, inside marked calls {3:0.000} ms' @($t, (($end - $start) / 19200.0), ($wait / 19200.0), ($busy / 19200.0))
    }
    '  in order of start (ms from the call''s start, thread, routine, ms long):'
    foreach ($c in $calls | Sort-Object Start) { F '    {0:0.000} t{1} {2} {3:0.000}' @(($c.Start / 19200.0), $c.Thread, $c.Routine, (($c.End - $c.Start) / 19200.0)) }
}
# a variant whose output is not the verified one: how far it is from it, value by value (the pages are of the last warm call)
function Get-Out([string]$tag) { $m = [regex]::Match($text, "(?m)^page=$tag (\S+)"); if ($m.Success) { $page = [Convert]::FromBase64String($m.Groups[1].Value); , [byte[]]$page[([int]$info[$tag].head)..([int]$info[$tag].head + 8191)] } }
function Compare-Out([string]$name, [byte[]]$got, [byte[]]$want) {
    [int]$differ = 0; [long]$ulps = 0; [double]$most = 0; [double]$relative = 0
    for ([int]$i = 0; $i -lt 8192; $i += 4) {
        [int]$a = [BitConverter]::ToInt32($got, $i); [int]$b = [BitConverter]::ToInt32($want, $i); if ($a -eq $b) { continue }; $differ++
        # floats in order as integers: the negative ones run downward from zero
        [long]$oa = if ($a -lt 0) { [long][int]::MinValue - $a } else { $a }; [long]$ob = if ($b -lt 0) { [long][int]::MinValue - $b } else { $b }; $ulps = [math]::Max($ulps, [math]::Abs($oa - $ob))
        [double]$x = [BitConverter]::ToSingle($got, $i); [double]$y = [BitConverter]::ToSingle($want, $i); $most = [math]::Max($most, [math]::Abs($x - $y)); if ($y) { $relative = [math]::Max($relative, [math]::Abs($x - $y) / [math]::Abs($y)) }
    }
    F '{0}: {1} of 2048 values differ; at most {2} float steps apart, {3:G3} absolute, {4:G3} relative' @($name, $differ, $ulps, $most, $relative)
}
$verified = [byte[]]$ref[$head0..($head0 + 8191)]
foreach ($tag in $info.Keys | Where-Object { $_ -notlike 'c*' } | Sort-Object) { $got = Get-Out $tag; if ($got) { Compare-Out "$tag against the verified output" $got $verified } }
if ($info.ContainsKey('cs1') -and $info.ContainsKey('cv1')) { $a = Get-Out 'cv1'; $b = Get-Out 'cs1'; if ($a -and $b) { Compare-Out 'the vector conversion against the scalar one' $a $b } }
