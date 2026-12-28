#requires -Version 7.7
# The baseline voice against the shipping arithmetic it replaces, and the shipping path it must not change.
param([Parameter(Mandatory)][string] $PackagePath)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../PowerML.ps1"
$package = [Reflection.Assembly]::LoadFrom((Resolve-Path $PackagePath).Path)
$kernel = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentProsody.dll')).GetType('StudentAcousticField', $true)
$timingKernel = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentTiming.dll')).GetType('StudentTiming', $true)
$splitKernel = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentFieldSplit.dll')).GetType('StudentFieldSplit', $true)
$model = Open-StudentHeart $package
$shipping = Open-StudentPronunciation $package
$frontend = Open-StudentReadings $shipping (Read-StudentReadings ([Text.Encoding]::UTF8.GetString((Read-HeartResource $package 'HeartReadings.tsv'))))
$table = Read-StudentTimingTable (Read-HeartResource $package 'TimingContext')
$watch = [Diagnostics.Stopwatch]::StartNew(); $split = Open-StudentFieldSplit $splitKernel $model; $open = $watch.Elapsed.TotalMilliseconds
$script:failed = 0
function Assert-Case([string] $Name, [bool] $Pass) { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Name" }
function Get-Gap($Left, $Right) { if ($Left.Length -ne $Right.Length) { return [double]::PositiveInfinity }; $most = 0.0; for ($i = 0; $i -lt $Left.Length; $i++) { $most = [Math]::Max($most, [Math]::Abs([double]$Left[$i] - $Right[$i])) }; $most }

$field = 0.0; $steady = $true; $jitter = 0.0; $milliseconds = 0.0; $seconds = 0.0
foreach ($sentence in 'Yes, I think so.', 'The photographer left the door open.', 'She said, "Put the onions in first and let them cook until they''re soft."', 'The storm knocked out the power last night, so we lit candles and told stories until the lights came back on.') {
    $plain = Invoke-StudentTimingCandidate $kernel $timingKernel $model $table $frontend $sentence
    $new = Invoke-StudentTimingCandidate $kernel $timingKernel $model $table $frontend $sentence -Split $split
    # The shipping field step on the new pitch is the reference for the new field.
    $direct = & { $smooth = $splitKernel::Smooth($plain.F0); function Get-Reference { $phones = [string]$frontend.Pronounce.Invoke($sentence).KokoroPhones; $tokens = [int[]](@(0) + @($phones.ToCharArray() | ForEach-Object { $frontend.Vocab[[string]$_] }) + @(0)); $n = $tokens.Length
            $rows = [int[]]::new(23 * $n); $factors = [float[]]::new(23 * $n); $null = $kernel::Resolve($tokens, $model.Index.Keys, $model.Index.Bindings, $model.Index.Fixed, $model.Duration.Support, $rows, [int[]]::new(23 * $n), [int[]]::new(8 + 85 * $n), [double[]]::new(23 * $n), $factors, [int[]]::new($n))
            , $kernel::Predict($tokens, $plain.Durations, $kernel::Encode($rows, $factors, $model.Coefficients), $smooth, $plain.N, $model.Mean, $model.Scale, $model.Bias, $model.Indices, $model.Weights) }; , (Get-Reference) }
    $field = [Math]::Max($field, (Get-Gap $direct $new.Field))
    $steady = $steady -and (Get-Gap $plain.Durations $new.Durations) -eq 0 -and (Get-Gap $plain.N $new.N) -eq 0
    $jitter = [Math]::Max($jitter, (Get-Gap $plain.F0 $new.F0))
    foreach ($i in 1..30) { $null = Invoke-StudentTimingCandidate $kernel $timingKernel $model $table $frontend $sentence -Split $split }
    $watch.Restart(); foreach ($i in 1..20) { $null = Invoke-StudentTimingCandidate $kernel $timingKernel $model $table $frontend $sentence -Split $split }; $milliseconds += $watch.Elapsed.TotalMilliseconds / 20; $seconds += $new.F0.Length / 80
}
Assert-Case "the field is the shipping sum ($('{0:e1}' -f $field))" ($field -lt 1e-4)
Assert-Case 'durations and N are those of the timing candidate' $steady
Assert-Case "pitch is steadied, by $('{0:n0}' -f $jitter) Hz at most" ($jitter -gt 0)
$flat = [float[]](100, 100, 0, 0, 200, 200); Assert-Case 'a level run keeps its pitch, and an unvoiced gap is not crossed' ((Get-Gap $flat $splitKernel::Smooth($flat)) -lt 1e-4)
"opening $('{0:n0}' -f $open) ms, front end $('{0:n2}' -f ($milliseconds / $seconds)) ms for a second of speech"
"$script:failed failed"
exit [int]($script:failed -gt 0)
