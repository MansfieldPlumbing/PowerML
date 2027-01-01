#requires -Version 7.4
# Reads what RingStream.Mlp.Host.ps1 wrote: time per number of groups for one weight load, the matrix unit's share of the call, and the sums against the GGUF file's.
param([Parameter(Mandatory)][string]$Answer, [Parameter(Mandatory)][string]$Mlp, [Parameter(Mandatory)][string]$Slice, [switch]$Dma)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
$dll = @(Get-ChildItem -LiteralPath $Mlp -Filter 'MlpSlicePlain-*.dll' | Sort-Object LastWriteTime)[-1].FullName
$plain = [Reflection.Assembly]::LoadFrom($dll).GetType('MlpSlicePlain', $true)
function Median($values) { $s = @($values | Sort-Object); ($s[[int][math]::Floor(($s.Count - 1) / 2)] + $s[[int][math]::Ceiling(($s.Count - 1) / 2)]) / 2.0 }
$text = [IO.File]::ReadAllText($Answer)
$tiles, $depth, $most = [int[]][IO.File]::ReadAllText("$Mlp/mlp-$Slice-run.txt").Split(' ')
[byte[]]$bytes = [IO.File]::ReadAllBytes("$Mlp/mlp-$Slice-sums.bin"); [int[]]$sums = [int[]]::new($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $sums, 0, $bytes.Length)
foreach ($groups in @(1, 2, 4, 6, 16, $most | Where-Object { $_ -le $most } | Sort-Object -Unique)) {
    $m = @([regex]::Matches($text, "(?m)^pass=$groups (\d+) rc=0 done=1 power=(-?\d+) ticks=(\d+) cycles=(\d+) call=(\d+) split=([0-9,]+)"))
    if (!$m.Count) { "groups $groups gave nothing"; continue }
    $warm = @($m | Where-Object { [int]$_.Groups[1].Value -gt 0 })
    $ticks = Median ($warm | ForEach-Object { [long]$_.Groups[3].Value }); $cycles = Median ($warm | ForEach-Object { [long]$_.Groups[4].Value }); $call = Median ($warm | ForEach-Object { [long]$_.Groups[5].Value })
    if ($Dma) {
        # the chip's own clock around each stretch: multiplying, waiting for weights, for a place for sums, for the first transfers, for the last sums; a lost transfer
        $split = @(foreach ($i in 0..5) { Median ($warm | ForEach-Object { [long]$_.Groups[6].Value.Split(',')[$i] }) })
        $ticks = $split[0]; $lost = ($warm | ForEach-Object { [int]$_.Groups[6].Value.Split(',')[5] } | Measure-Object -Maximum).Maximum
        $said = [string]::Format($culture, '; waited for weights {0:0.0} %, for a place for sums {1:0.0} %, for the first transfers {2:0.0} %, for the last sums {3:0.0} %, the rest (asking) {4:0.0} %; lost transfers {5}',
            (100.0 * $split[1] / $call), (100.0 * $split[2] / $call), (100.0 * $split[3] / $call), (100.0 * $split[4] / $call), (100.0 * ($call - $split[0] - $split[1] - $split[2] - $split[3] - $split[4]) / $call), $lost)
    } else { $said = '' }
    $checked = ''
    $s = [regex]::Match($text, "(?m)^sums=$groups (\S+)")
    if ($s.Success) {
        [byte[]]$got = [Convert]::FromBase64String($s.Groups[1].Value); [int]$wrong = 0
        for ([int]$g = 0; $g -lt $groups; $g++) {
            # group g's planes, tile after tile, set where Wrong looks; its expected rows are the file's turned by g
            [byte[]]$mine = [byte[]]::new($tiles * 16384); for ([int]$t = 0; $t -lt $tiles; $t++) { [Array]::Copy($got, ($t * $groups + $g) * 8192, $mine, $t * 16384, 8192) }
            [int[]]$expected = [int[]]::new($sums.Length); for ([int]$n = 0; $n -lt $tiles * 32; $n++) { for ([int]$r = 0; $r -lt 64; $r++) { $expected[64 * $n + $r] = $sums[64 * $n + (($r + $g) % 64)] } }
            $wrong += $plain::Wrong($mine, $expected, $tiles * 32)
        }
        $checked = "; wrong sums $wrong of $(2048 * $tiles * $groups)"
    }
    $macs = [double]$tiles * 32 * $depth * 32 * 64 * $groups
    [string]::Format($culture, '{0} groups of {1} for one weight load: matrix {2:0.000} ms of a {3:0.000} ms call ({4:0.0} %), {5:0.000} ms of call a group; {6:0.00} TMAC/s while multiplying, {7:0.00} over the call; core {8:0} MHz{9}{10}',
        $Slice, $groups, ($ticks / 19200.0), ($call / 19200.0), (100.0 * $ticks / $call), ($call / 19200.0 / $groups), ($macs / ($ticks / 19.2) / 1e6), ($macs / ($call / 19.2) / 1e6), ($cycles / ($(if ($Dma) { $call } else { $ticks }) / 19.2)), $said, $checked)
}
