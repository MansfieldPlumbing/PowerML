#requires -Version 7.7
# The timing candidate against its acquisition, its refusals, and the shipping path it must not change.
param([Parameter(Mandatory)][string] $PackagePath)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../PowerML.ps1"
$package = [Reflection.Assembly]::LoadFrom((Resolve-Path $PackagePath).Path)
$kernel = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentProsody.dll')).GetType('StudentAcousticField', $true)
$timingKernel = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentTiming.dll')).GetType('StudentTiming', $true)
$model = Open-StudentHeart $package
$frontend = Open-StudentPronunciation $package
$manifest = Import-PowerShellDataFile "$PSScriptRoot/percepts/HeartTiming.psd1"
$tables = @{}
foreach ($entry in $manifest.Tables) {
    $bytes = Read-HeartResource $package $entry.Name
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $entry.SHA256) { throw "Unexpected $($entry.Name)" }
    $tables[$entry.Name] = Read-StudentTimingTable $bytes
    if ($tables[$entry.Name].Keys.Length + 2 -ne $entry.Numbers -or $tables[$entry.Name].Evidence -cne ($entry.EvidenceSHA256 ?? $manifest.Acquisition.EvidenceSHA256)) { throw "Unexpected contents of $($entry.Name)" }
}
$script:failed = 0
function Assert-Case([string] $Name, [bool] $Pass) { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Name" }
function Test-Same($Left, $Right) {
    $a = [byte[]]::new(4 * $Left.Length); $b = [byte[]]::new(4 * $Right.Length)
    [Buffer]::BlockCopy($Left, 0, $a, 0, $a.Length); [Buffer]::BlockCopy($Right, 0, $b, 0, $b.Length)
    [Linq.Enumerable]::SequenceEqual[byte]($a, $b)
}
function Get-Refusal([scriptblock] $Action) { try { $null = & $Action; '' } catch { $_.Exception.Message } }

$cases = (Get-Content "$PSScriptRoot/percepts/timing/fixtures.json" -Raw | ConvertFrom-Json).Cases
$differ = 0
foreach ($case in $cases) {
    $timing = Get-StudentTiming $timingKernel $tables["Timing$($case.Table)"] $case.Phones
    foreach ($field in 'Durations', 'SilentTicks', 'SilentFrom') { if (($timing.$field -join ' ') -cne $case.$field) { $differ++ } }
}
Assert-Case "$($cases.Count) acquired fixtures" ($cases.Count -gt 0 -and !$differ)

# With the shipping clock in its place, everything after the clock must be the shipping result.
$sentence = 'Could you pass me the salt, please?'
$shipping = ConvertTo-StudentHeartInput $kernel $model $frontend $sentence
$candidate = Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend $sentence
$original = ${function:Get-StudentTiming}
function Get-StudentTiming { [pscustomobject]@{ Durations = $shipping.Durations } }
$replayed = Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend $sentence
${function:Get-StudentTiming} = $original
$same = $true; foreach ($field in 'Durations', 'F0', 'N', 'Field', 'Style') { $same = $same -and (Test-Same $shipping.$field $replayed.$field) }
Assert-Case 'pitch, N, field and style are the shipping ones on the shipping clock' ($same -and $replayed.Status -ceq $shipping.Status)
Assert-Case 'the candidate sets another clock' (!(Test-Same $shipping.Durations $candidate.Durations))

$silent = Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend $sentence -Silence
$exact = Test-Same $silent.Durations $candidate.Durations; $at = 0
for ($i = 0; $i -lt $silent.Durations.Length; $i++) {
    $width = 2 * $silent.Durations[$i]; $low = 0; for ($j = 0; $j -lt $width; $j++) { if ($silent.N[$at + $j] -lt $tables.TimingComposition.QuietBelow) { $low++ } }
    if ($silent.Timing.SilentFrom[$i] -ge 0) { $exact = $exact -and $low -eq $silent.Timing.SilentTicks[$i] }
    elseif (!(Test-Same ([float[]]$silent.N[$at..($at + $width - 1)]) ([float[]]$candidate.N[$at..($at + $width - 1)]))) { $exact = $false }
    $at += $width
}
Assert-Case 'stated silence is exact where its place is settled, and N is untouched elsewhere' $exact

$curly = Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend '“Hello,” she said.'
$plain = Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend '"Hello," she said.'
Assert-Case 'curly quotes are read as straight ones, and reported' ((Test-Same $curly.Field $plain.Field) -and $curly.ReadAsStraight.Count -eq 2 -and !$plain.ReadAsStraight.Count)
Assert-Case 'an ellipsis character has no timing and is refused' ((Get-Refusal { Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend 'Well… maybe.' }) -clike 'FAIL_INSUFFICIENT_DATA*no acquired timing')
Assert-Case 'a symbol with thin pitch evidence is refused' ((Get-Refusal { Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend 'A casual treasure.' }) -clike 'FAIL_INSUFFICIENT_DATA*pitch, energy and field')
$thin = Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend 'A casual treasure.' -MinimumTexts 2
Assert-Case 'it is admitted only on request, and reported' ($thin.Status -ceq 'PROVISIONAL_THIN_SYMBOL' -and $thin.Weak.Count -eq 1)
Assert-Case 'a dash has no context and stays refused' ((Get-Refusal { Invoke-StudentTimingCandidate $kernel $timingKernel $model $tables.TimingComposition $frontend 'Wait—what?' -MinimumTexts 1 }) -clike 'FAIL_INSUFFICIENT_DATA*pitch, energy and field')
"$script:failed failed"
exit [int]($script:failed -gt 0)
