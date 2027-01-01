#requires -Version 7.4
# Reads what RingStream.Block.Host.ps1 wrote: medians of the warm calls of both orders, and down's output against the double-precision reference and the tolerance.
param([Parameter(Mandatory)][string]$Answer, [Parameter(Mandatory)][string]$Joined)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
function Median($values) { $s = @($values | Sort-Object); ($s[[int][math]::Floor(($s.Count - 1) / 2)] + $s[[int][math]::Ceiling(($s.Count - 1) / 2)]) / 2.0 }
$text = [IO.File]::ReadAllText($Answer)
foreach ($mode in 0, 1) {
    $all = @([regex]::Matches($text, "(?m)^block=$mode (\d+) rc=0 done=1 differ=(\d+) call=(\d+) cycles=(\d+) decode=\d+ split=([0-9,]+)"))
    if (!$all.Count) { "mode $mode gave nothing"; continue }
    $warm = @($all | Where-Object { [int]$_.Groups[1].Value -gt 0 })
    [long]$differ = ($all | ForEach-Object { [long]$_.Groups[2].Value } | Measure-Object -Sum).Sum
    $call = Median ($warm | ForEach-Object { [long]$_.Groups[3].Value }); $cycles = Median ($warm | ForEach-Object { [long]$_.Groups[4].Value })
    $split = @(foreach ($i in 0..9) { Median ($warm | ForEach-Object { [long]$_.Groups[5].Value.Split(',')[$i] }) })
    $lost = ($warm | ForEach-Object { [int]$_.Groups[5].Value.Split(',')[9] } | Measure-Object -Maximum).Maximum
    $share = { param($t) 100.0 * $t / $call }
    [string]::Format($culture, '{0}: call {1:0.000} ms; matrix {2:0.0} % ({3:0.000} ms); the first thread waited for weights {4:0.0} %, a free place {5:0.0} %, first transfers {6:0.0} %, the row stage {7:0.0} %, the last folds {8:0.0} %; one fold thread folding {9:0.000} ms, waiting {10:0.000} ms, its row stage {11:0.000} ms; core {12:0} MHz; timed out {13}; words differing from the first call {14} over {15} calls',
        @('depth first', 'layer first')[$mode], ($call / 19200.0), (& $share $split[0]), ($split[0] / 19200.0), (& $share $split[1]), (& $share $split[2]), (& $share $split[3]), (& $share $split[7]), (& $share $split[4]),
        ($split[5] / 19200.0), ($split[6] / 19200.0), ($split[8] / 19200.0), ($cycles / ($call / 19.2)), $lost, $differ, $all.Count)
}
$decode = @([regex]::Matches($text, '(?m)^block=4 (\d+) rc=0 done=1 .*? decode=(\d+)') | Where-Object { [int]$_.Groups[1].Value -gt 0 } | ForEach-Object { [long]$_.Groups[2].Value })
if ($decode.Count) {
    $checks = @([regex]::Matches($text, '(?m)^decodecheck=\d+ wrong=(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    $us = (Median $decode) / 19.2
    [string]::Format($culture, 'PTQ1_0 digit decode alone, not the whole unpacking: a thread does the bytes of 10 gate tiles (358,400) in {0:0.0} us, {1:0.00} us a tile; four at once, {2:0.00} us a tile; wrong digits {3} in {4} checks', $us, ($us / 10), ($us / 40), ($checks | Measure-Object -Sum).Sum, $checks.Count)
}
[regex]::Match($text, '(?m)^gateup .*$').Value
$m = [regex]::Match($text, '(?m)^results=(\S+)')
if (!$m.Success) { 'no results'; return }
[byte[]]$bytes = [Convert]::FromBase64String($m.Groups[1].Value)
[int[]]$n = [int[]]::new(160 * 2048); [Buffer]::BlockCopy($bytes, 0, $n, 0, 4 * $n.Length); [float[]]$steps = [float[]]::new(64); [Buffer]::BlockCopy($bytes, 4 * $n.Length, $steps, 0, 256)
[int[]]$least = [int[]]::new(5120); [Buffer]::BlockCopy([IO.File]::ReadAllBytes("$Joined/jb-least.bin"), 0, $least, 0, 20480)
[byte[]]$b = [IO.File]::ReadAllBytes("$Joined/jb-reference.bin"); [double[]]$reference = [double[]]::new($b.Length / 8); [Buffer]::BlockCopy($b, 0, $reference, 0, $b.Length)
$dll = @(Get-ChildItem -LiteralPath $Joined -Filter 'JoinedPlain-*.dll' | Sort-Object LastWriteTime)[-1].FullName
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('JoinedBlockPlain', $true)
[double[]]$error3 = [double[]]::new(3); $plain::Compare($n, $steps, $least, $reference, $error3)
$rms = [Math]::Sqrt($error3[0] / $error3[1])
[string]::Format($culture, 'down against double precision with the exact SiLU: relative RMS {0:0.00} % (allowed 3), largest element off by {1:0.00} % of its row''s largest (allowed 10): {2}', (100 * $rms), (100 * $error3[2]), $(if ($rms -le 0.03 -and $error3[2] -le 0.10) { 'PASS' } else { 'FAIL' }))
