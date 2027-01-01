#requires -Version 7.4
# Reads what RingStream.Joined.Host.ps1 wrote: medians of the warm calls for both modes.
param([Parameter(Mandatory)][string]$Answer, [int]$Tiles = 64)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
function Median($values) { $s = @($values | Sort-Object); ($s[[int][math]::Floor(($s.Count - 1) / 2)] + $s[[int][math]::Ceiling(($s.Count - 1) / 2)]) / 2.0 }
$text = [IO.File]::ReadAllText($Answer)
foreach ($mode in 0, 1) {
    $all = @([regex]::Matches($text, "(?m)^joined=$mode (\d+) rc=0 done=1 wrong=(\d+) call=(\d+) cycles=(\d+) split=([0-9,]+)"))
    if (!$all.Count) { "mode $mode gave nothing"; continue }
    $warm = @($all | Where-Object { [int]$_.Groups[1].Value -gt 0 })
    [long]$wrong = ($all | ForEach-Object { [long]$_.Groups[2].Value } | Measure-Object -Sum).Sum
    $call = Median ($warm | ForEach-Object { [long]$_.Groups[3].Value }); $cycles = Median ($warm | ForEach-Object { [long]$_.Groups[4].Value })
    $split = @(foreach ($i in 0..7) { Median ($warm | ForEach-Object { [long]$_.Groups[5].Value.Split(',')[$i] }) })
    $lost = ($warm | ForEach-Object { [int]$_.Groups[5].Value.Split(',')[7] } | Measure-Object -Maximum).Maximum
    $share = { param($t) 100.0 * $t / $call }
    [string]::Format($culture, '{0}: call {1:0.000} ms; matrix {2:0.0} %; waited for weights {3:0.0} %, for a free place for planes {4:0.0} %, for the first transfers {5:0.0} %, at the end for the fold {6:0.0} %; fold thread at work {7:0.000} ms ({8:0.0} %), waiting {9:0.000} ms; core {10:0} MHz; timed out {11}; wrong words {12} of {13} over {14} calls',
        @('fold beside the matrix unit (depth first)', 'all matrix work, then the fold (layer first)')[$mode], ($call / 19200.0), (& $share $split[0]), (& $share $split[1]), (& $share $split[2]), (& $share $split[3]), (& $share $split[4]),
        ($split[5] / 19200.0), (& $share $split[5]), ($split[6] / 19200.0), ($cycles / ($call / 19.2)), $lost, $wrong, (2048 * $Tiles * $all.Count), $all.Count)
}
