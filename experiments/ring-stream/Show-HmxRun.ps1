#requires -Version 7.4
# Reads what RingStream.Hmx.Host.ps1 wrote: time and clock per case, and whether the sums are the ones plain arithmetic gives.
param([Parameter(Mandatory)][string]$Answer, [Parameter(Mandatory)][string]$Plain, [int]$Tiles = 96)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
$null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $Plain).Path)
function Median($values) { $s = @($values | Sort-Object); ($s[[int][math]::Floor(($s.Count - 1) / 2)] + $s[[int][math]::Ceiling(($s.Count - 1) / 2)]) / 2.0 }
$text = [IO.File]::ReadAllText($Answer)
# the host's random numbers, made again
$random = [Random]::new(1); [byte[]]$weights = [byte[]]::new($Tiles * 40960); $random.NextBytes($weights); [byte[]]$acts = [byte[]]::new(655360); $random.NextBytes($acts)
foreach ($case in @('r1', 1, 1), @('r32', 32, 1), @('r64', 64, 1), @('r128', 128, 2), @('r2x64', 128, 2)) {
    $tag, $rows, $groups = $case
    $m = @([regex]::Matches($text, "(?m)^pass=$tag (\d+) rc=0 done=1 stage=\d+ power=(-?\d+) repeats=(\d+) groups=\d+ ticks=(\d+) cycles=(\d+) call=(\d+)"))
    if (!$m.Count) { "case $tag gave nothing"; continue }
    $warm = @($m | Where-Object { [int]$_.Groups[1].Value -gt 0 }); $repeats = [int]$warm[0].Groups[3].Value
    $ticks = Median ($warm | ForEach-Object { [long]$_.Groups[4].Value }); $cycles = Median ($warm | ForEach-Object { [long]$_.Groups[5].Value }); $call = Median ($warm | ForEach-Object { [long]$_.Groups[6].Value })
    [byte[]]$mine = $acts.Clone()
    for ([int]$g = 0; $g -lt 2; $g++) { [int]$used = [Math]::Max(0, [Math]::Min(64, $rows - 64 * $g)); for ([int]$b = 0; $b -lt 160; $b++) { [Array]::Clear($mine, $g * 327680 + 2048 * $b + 32 * $used, 32 * (64 - $used)) } }
    $wrong = 0; $checked = 0
    foreach ($t in 0, ($Tiles / 2 - 1), ($Tiles - 1)) {
        $s = [regex]::Match($text, "(?m)^sums=$tag $t (\S+)"); [byte[]]$got = [Convert]::FromBase64String($s.Groups[1].Value)
        for ([int]$g = 0; $g -lt $groups; $g++) { $wrong += [HmxRunPlain]::Wrong($mine, $g * 327680, $weights, $t * 40960, $got, $g * 8192); $checked += 2048 }
    }
    $us = $ticks / 19.2 / $repeats; $macs = 1.0 * $Tiles * 5120 * 32 * 64 * $groups
    [string]::Format($culture, 'rows {0,-5} {1}: {2:0.0} us a pass over {10} tiles, {3:0.000} us a row; {4:0.00} TMAC/s of rows asked for ({5:0.00} of rows computed); core {6:0} MHz; repeats busy {7:0.0} % of the call; wrong sums {8} of {9}',
        $rows, $tag, $us, ($us / $rows), (1.0 * $Tiles * 5120 * 32 * $rows / $us / 1e6), ($macs / $us / 1e6), ($cycles / ($ticks / 19.2)), (100.0 * $ticks / $call), $wrong, $checked, $Tiles)
}
