<#
.SYNOPSIS
Splits 7.8 seconds of a song into six stems on a phone's Hexagon chip over USB, compares them with this PC's stems, and times it.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\demucs\Test-DemucsPhone.ps1 song.mp3
.DESCRIPTION
For a OnePlus 11 (SM8550), or another phone with that chip. It needs USB debugging and the Kokoro app on the phone: the test borrows that app for a
minute and puts its files back afterwards. Nothing is installed or played, and no phone identifier is written down.

First the PC listens to the song, as it is and at other speeds, to learn how loud each layer of the model gets. From that and the author's weights it
works out every step for the phone, builds the program, copies about 140 MB over and runs it three times. The answer, with a verdict on the first line, is
in phone-result.txt in the output folder, beside the phone's stems as WAV files.
.PARAMETER Song
Any song that Split-Song.ps1 can read.
.PARAMETER Start
Where the 7.8 seconds start, in seconds. Default: the middle of the song.
.PARAMETER OutDir
Where the result goes. Default: "<song> phone" beside the song.
.PARAMETER Passages
How many pieces of the song the PC listens to at its own speed; six other speeds get a third as many each. More take longer and make the steps safer.
.PARAMETER Alone
Runs everything in turn on one thread of the phone, to tell a wrong step from threads that don't wait for each other.
.PARAMETER BuildOnly
Builds everything, but leaves the phone alone. Returns what was built.
.PARAMETER Weights
The author's 5c90dfd2.safetensors, if you already have it. Otherwise it is downloaded once, after you have seen its terms.
.PARAMETER AcceptWeightsTerms
Says that you have read the weights' terms, so that the first run doesn't stop to ask.
#>
#requires -Version 7.7
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string] $Song,
    [double] $Start = -1,
    [string] $OutDir,
    [ValidateRange(1, 200)][int] $Passages = 12,
    [ValidateRange(1, 256)][int] $Threads = [Environment]::ProcessorCount,
    [switch] $Alone,
    [switch] $BuildOnly,
    [string] $Weights,
    [switch] $AcceptWeightsTerms,
    [ValidateSet('SM8550')][string] $Soc = 'SM8550'
)
$ErrorActionPreference = 'Stop'; $root = Split-Path $PSScriptRoot; $names = 'drums', 'bass', 'other', 'vocals', 'guitar', 'piano'; $size = 343980
$path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Song); if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Song not found: $path" }
$to = if ($OutDir) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir) } else { Join-Path (Split-Path $path) "$([IO.Path]::GetFileNameWithoutExtension($path)) phone" }
. "$PSScriptRoot/Split-Song.ps1" -Weights $Weights -AcceptWeightsTerms:$AcceptWeightsTerms -Threads $Threads; Set-StrictMode -Off      # its functions for songs and weights
$weightPath = Get-Weights
. "$PSScriptRoot/hexagon/DemucsPhoneJob.ps1"      # compiles the model with the plan, and loads PSC's kernels

$null = [IO.Directory]::CreateDirectory($to); $raw = Join-Path $to 'song.part'; $clock = [Diagnostics.Stopwatch]::StartNew()
try { Write-Host "Reading $(Split-Path $path -Leaf)"; Read-Song $path $raw; $x = [PhoneSound]::Apart([IO.File]::ReadAllBytes($raw)) } finally { if (Test-Path -LiteralPath $raw) { Remove-Item -LiteralPath $raw } }
$n = $x.Length / 2; [PhoneEars]::Level($x); $latest = [Math]::Max(0, $n - $size); $at = if ($Start -ge 0) { [int][Math]::Min($latest, $Start * 44100) } else { $latest -shr 1 }

# How loud each layer gets. A song at another speed plays its notes on other lines, so that the steps also suit songs that were never heard.
$bytes = [IO.File]::ReadAllBytes($weightPath); $ears = [PhoneEars]::Create([DemucsModel]::Open($bytes, $Threads)); $speeds = @(1, 1), @(4, 5), @(8, 9), @(9, 8), @(5, 4), @(3, 2), @(2, 3); $heard = 0
foreach ($speed in $speeds) {
    $own = $speed[0] -eq $speed[1]; $y = if ($own) { $x } else { [PhoneEars]::Resampled($x, $speed[0], $speed[1]) }; $room = [Math]::Max(0, $y.Length / 2 - $size)
    $many = [Math]::Min([Math]::Max(1, [int][Math]::Ceiling($room / $size)), $(if ($own) { $Passages } else { [Math]::Max(1, [int]($Passages / 3)) }))
    for ($i = 0; $i -lt $many; $i++) { $null = $ears.Listen([PhoneEars]::Piece($y, [int]($room * ($many -eq 1 ? 0.5 : $i / ($many - 1))))); $heard++; Write-Progress 'Listening to the song' "$heard pieces" }
}
Write-Progress 'Listening to the song' -Completed; Write-Host ('Listened to {0} pieces in {1:n0} s' -f $heard, $clock.Elapsed.TotalSeconds)

# The plan and the program
$piece = [PhoneEars]::Piece($x, $at); $want = $ears.Model.Split($piece); $clock.Restart(); $made = New-DemucsPhoneProgram $bytes $ears $piece; $program = $made.Program; $gain = $made.Gain
$job = New-DemucsPhoneJob -Program $program -Weights $made.Packed -Threads $(if ($Alone) { 1 } else { 6 })
Write-Host ('Worked out {0:n0} steps and built the program in {1:n0} s; it should take the phone about {2:n0} ms' -f $program.Steps.Count, $clock.Elapsed.TotalSeconds, ($program.Clocks / 1.48e6))
if ($BuildOnly) { return [pscustomobject]@{ Job = $job; Program = $program; Packed = $made.Packed; Want = $want; Gain = $gain; Piece = $piece } }

# ---- the phone
$folder = Join-Path $script:PhoneBuild "job-$PID"; $null = [IO.Directory]::CreateDirectory($folder); $lines = [Collections.Generic.List[string]]::new(); $verdict = 'STOP: the phone gave no answer.'
try {
    $library = "$folder/libkokoro_generator_tail_skel.so"; [IO.File]::WriteAllBytes($library, $job.Library); [IO.File]::WriteAllBytes("$folder/weights.bin", $job.Weights); foreach ($name in 'activations', 'tables') { [IO.File]::WriteAllBytes("$folder/$name.bin", [byte[]]::new(4096)) }
    Import-Module "$root/tools/PowerML.Evaluator.psm1" -Force
    $artifact = [pscustomobject]@{ Directory = [IO.Path]::GetFullPath($folder); Path = [IO.Path]::GetFullPath($library); Bytes = $job.Library.Length; LibrarySHA256 = (Get-FileHash -LiteralPath $library).Hash; Layout = $job.Layout }
    $said = @(& "$root/tools/Invoke-GeneratorTailProbe.ps1" -EmissionDirectory $folder -FixtureDirectory $folder -EmissionArtifact $artifact -Soc $Soc -Adb (Get-PowerMLAdbClient) -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds 300) -join "`n"
    $found = [regex]::Match($said, '(?m)^PcmPath=(.+?)\s*$')
    if (-not $found.Success) { $lines.Add('What the runner said:'); $lines.Add($said) }
    else {
        $got = [IO.File]::ReadAllBytes($found.Groups[1].Value); $head = [int]$job.Head
        if ($got.Length -lt $head + $program.AnswerBytes) { $verdict = "STOP: the phone sent $($got.Length) bytes, not $($head + $program.AnswerBytes)." }
        elseif ([BitConverter]::ToInt32($got, 44) -eq 2) { $verdict = 'STOP: a thread waited a second for another, and the job gave up.'; $lines.Add($job.Runner.Explain($got, $job.Weights)) }
        elseif ([BitConverter]::ToInt32($got, 44) -ne 1) { $verdict = "STOP: the job did not run to its end (stage $([BitConverter]::ToInt32($got, 36)), $([BitConverter]::ToInt32($got, 24)) bytes of fast memory). At stage 2 the phone had no fast memory in pages of 4 MB to give." }
        else {
            $stems = [PhoneSound]::Stems($got, $head, 2 * $program.AnswerStep / $gain); $far = [PhoneSound]::Compare($stems, $want)
            # Ticks of 19.2 MHz. A row for each thread of each turn: when it came to each layer, when all were done, and at the end of the row how long it waited
            $layers = $program.Names.Count; $tick = { param($turn, $thread, $k) [BitConverter]::ToInt64($got, $job.Ticks + $job.Row * ($turn * $job.Threads + $thread) + 8 * $k) / 19200.0 }
            $first = { param($turn, $k) (0..($job.Threads - 1) | ForEach-Object { & $tick $turn $_ $k } | Measure-Object -Minimum).Minimum }
            $turns = @(foreach ($t in 0..($job.Turns - 1)) { $when = @(0..$layers | ForEach-Object { & $first $t $_ }); , [double[]]@(0..($layers - 1) | ForEach-Object { $when[$_ + 1] - $when[$_] }) })
            $sums = @($turns | ForEach-Object { [Linq.Enumerable]::Sum([double[]]$_) }); $best = ($sums | Measure-Object -Minimum).Minimum; $worst = ($far[6..11] | Measure-Object -Minimum).Minimum
            $verdict = if ($worst -ge 35) { 'PASS' } else { 'STOP: a stem is further from the PC''s than it should be' }
            $verdict += ': {0:0} ms for 5.85 seconds of new music, {1:0.0} times as fast as it plays; the worst stem is {2:0.0} dB under the song away from the PC''s.' -f $best, (5850 / $best), $worst
            $lines.Add('How far each stem is from the PC''s, in dB under itself and under the whole song:'); foreach ($s in 0..5) { $lines.Add(('{0,-8}{1,8:0.0}{2,8:0.0}' -f $names[$s], $far[$s], $far[6 + $s])) }
            $lines.Add(''); $lines.Add(('{0,-10}{1}' -f 'ms a layer', ((1..$job.Turns | ForEach-Object { '{0,9}' -f "turn $_" }) -join '')))
            for ($l = 0; $l -lt $layers; $l++) { $lines.Add(('{0,-10}{1}' -f $program.Names[$l], (($turns | ForEach-Object { '{0,9:0.00}' -f $_[$l] }) -join ''))) }
            $lines.Add(('{0,-10}{1}' -f 'all', (($sums | ForEach-Object { '{0,9:0.0}' -f $_ }) -join '')))
            if ($job.Threads -gt 1) { $lines.Add('ms spent waiting: ' + ((0..5 | ForEach-Object { '{0} {1:0.0}' -f @('matrix', 'vector 1', 'vector 2', 'vector 3', 'vector 4', 'copies')[$_], ([BitConverter]::ToUInt32($got, $job.Ticks + $job.Row * (($job.Turns - 1) * $job.Threads + $_) + $job.Row - 4) / 19200.0) }) -join ', ')) }
            foreach ($s in 0..5) { [PhoneSound]::Save("$to/$($names[$s]).wav", $stems, $s, 0.25) }
            $lines.Add([regex]::Matches($said, '(?m)^(Run=\d InvokeRc.*|ResidentPayloads=.*|Passed=.*|StartupRestored=.*)$').Value -join "`n")
        }
    }
} catch { $verdict = "STOP: $($_.Exception.Message)" } finally { Remove-Item -LiteralPath $folder -Recurse }
$lines.Insert(0, $verdict); $lines.Insert(1, "Phone chip $Soc; $heard pieces heard; PSC $($script:Psc.SHA256.Substring(0, 16)); $(if ($Alone) { 'one thread' } else { 'six threads' })."); $lines.Insert(2, '')
[IO.File]::WriteAllLines("$to/phone-result.txt", $lines); $lines; "Written to $to/phone-result.txt"
if (-not $verdict.StartsWith('PASS')) { exit 1 }
