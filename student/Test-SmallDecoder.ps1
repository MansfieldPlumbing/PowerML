#requires -Version 7.7
<#
.SYNOPSIS
The small decoder as an option: it leaves timing, pitch and N alone, the shipping path unchanged, and lands as near the original decoder as it did when it was made.
.DESCRIPTION
EvidencePath holds sentences the decoder was not worked out from: tokens, durations, pitch, N and the original decoder's field for each.
#>
param([Parameter(Mandatory)][string] $PackagePath, [Parameter(Mandatory)][string] $KernelDirectory, [Parameter(Mandatory)][string] $DecoderPath, [string] $EvidencePath, [double] $MostOff = 0.55)
$ErrorActionPreference = 'Stop'; . "$PSScriptRoot/../PowerML.ps1"
$package = [Reflection.Assembly]::LoadFrom((Resolve-Path $PackagePath).Path); $load = { param($n) [Reflection.Assembly]::Load((Read-HeartResource $package "$n.dll")) }
$kernel = (& $load StudentProsody).GetType('StudentAcousticField', $true); $clock = (& $load StudentTiming).GetType('StudentTiming', $true); $splitKernel = (& $load StudentFieldSplit).GetType('StudentFieldSplit', $true)
$make = { param($n) [Reflection.Assembly]::LoadFrom((Resolve-Path "$KernelDirectory/$n.dll").Path).GetType($n, $true) }
$watch = [Diagnostics.Stopwatch]::StartNew(); $decoder = Open-StudentSmallDecoder (& $make StudentSmallDecoder) (& $make StudentTextOperation) ([IO.File]::ReadAllBytes((Resolve-Path $DecoderPath).Path)); "opening $([int]$watch.Elapsed.TotalMilliseconds) ms, $('{0:n1}' -f ((Get-Item $DecoderPath).Length / 1MB)) MB"
$script:failed = 0; function Assert-Case([string] $Name, [bool] $Pass) { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Name" }
function Get-Gap($Left, $Right) { if ($Left.Length -ne $Right.Length) { return [double]::PositiveInfinity }; $most = 0.0; for ($i = 0; $i -lt $Left.Length; $i++) { $most = [Math]::Max($most, [Math]::Abs([double]$Left[$i] - $Right[$i])) }; $most }
# Code runs slowly until .NET has compiled it twice, so both paths run for six seconds before any clock is read.
function Measure-Best([scriptblock] $Act) { $best = 1e9; foreach ($i in 1..25) { $w = [Diagnostics.Stopwatch]::StartNew(); $null = & $Act; $best = [Math]::Min($best, $w.Elapsed.TotalMilliseconds) }; $best }

$model = Open-StudentHeart $package; $split = Open-StudentFieldSplit $splitKernel $model; $table = Read-StudentTimingTable (Read-HeartResource $package 'TimingContext')
$frontend = Open-StudentReadings (Open-StudentPronunciation $package) (Read-StudentReadings ([Text.Encoding]::UTF8.GetString((Read-HeartResource $package 'HeartReadings.tsv'))))
$w = [Diagnostics.Stopwatch]::StartNew(); while ($w.Elapsed.TotalSeconds -lt 6) { $null = Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend 'The photographer left the door open.' -Split $split; $null = Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend 'The photographer left the door open.' -Split $split -Decoder $decoder }
$gap = 0.0; $again = 0.0; $seconds = 0.0; $with = 0.0; $without = 0.0
foreach ($s in 'Yes, I think so.', 'The photographer left the door open.', 'The storm knocked out the power last night, so we lit candles and told stories until the lights came back on.', 'Yes, I think so.') {
    $base = Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend $s -Split $split; $new = Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend $s -Split $split -Decoder $decoder
    $gap = [Math]::Max($gap, (Get-Gap $base.Durations $new.Durations) + (Get-Gap $base.F0 $new.F0) + (Get-Gap $base.N $new.N)); $fresh = Open-StudentSmallDecoder $decoder.Kernel $decoder.Text.Kernel ([IO.File]::ReadAllBytes((Resolve-Path $DecoderPath).Path))
    $again = [Math]::Max($again, (Get-Gap $new.Field (Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend $s -Split $split -Decoder $fresh).Field)); $seconds += $base.F0.Length / 80
    $without += Measure-Best { Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend $s -Split $split }; $with += Measure-Best { Invoke-StudentTimingCandidate $kernel $clock $model $table $frontend $s -Split $split -Decoder $decoder }
}
Assert-Case 'timing, pitch and N are the baseline voice''s own' ($gap -eq 0)
Assert-Case 'kept buffers do not change a sentence' ($again -eq 0)
"whole front end: baseline {0:n2} ms, with the small decoder {1:n2} ms, for a second of speech" -f ($without / $seconds), ($with / $seconds)
if ($EvidencePath) { $lost = 0.0; $all = 0.0; $text = 0.0; $run = 0.0; $seconds = 0.0
    foreach ($g in [IO.Directory]::GetFiles((Resolve-Path $EvidencePath).Path, '*.goal') | Sort-Object) { $p = $g.Substring(0, $g.Length - 5); $q = [IO.File]::ReadAllLines("$p.txt"); $read = { param($n) $b = [IO.File]::ReadAllBytes($n); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , $v }
        $tokens = [int[]]$q[2].Split(' '); $d = [int[]]$q[3].Split(' '); $f0 = & $read "$p.f0"; $n = & $read "$p.n"; $goal = & $read $g; $y = Invoke-StudentSmallDecoder $decoder $tokens $d $f0 $n; $seconds += $f0.Length / 80
        for ($c = 0; $c -lt 512; $c++) { $m = 0.0; $from = $c * $f0.Length; for ($t = 0; $t -lt $f0.Length; $t++) { $m += $goal[$from + $t] }; $m /= $f0.Length; for ($t = 0; $t -lt $f0.Length; $t++) { $e = [double]$goal[$from + $t] - $y[$from + $t]; $lost += $e * $e; $e = $goal[$from + $t] - $m; $all += $e * $e } }
        $text += Measure-Best { Get-StudentTextNumbers $decoder.Text $tokens }; $run += Measure-Best { Invoke-StudentSmallDecoder $decoder $tokens $d $f0 $n } }
    $off = [Math]::Sqrt($lost / $all); "on kept-apart sentences: {0:p1} off the original decoder's field; text encoder {1:n2} ms, text encoder and decoder {2:n2} ms, for a second of speech" -f $off, ($text / $seconds), ($run / $seconds); Assert-Case "no further than $MostOff" ($off -le $MostOff) }
"$script:failed failed"; if ($script:failed) { exit 1 }
