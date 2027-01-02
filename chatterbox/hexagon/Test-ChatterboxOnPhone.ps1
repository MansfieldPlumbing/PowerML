#requires -Version 7.7

<#
.SYNOPSIS
Any sentence in any voice, with Chatterbox's last stage on the phone's Hexagon chip: compared with the PC's own, timed, and written as sound.

.DESCRIPTION
The PC does Chatterbox's first two stages, from the text to the mel, and the source's spectra. The phone does the vocoder, up to the numbers of the last transform, which is the PC's
again. A passage is 5.12 seconds. Longer speech goes in passages that overlap by 32 frames, and the rows near their ends are left out, so that no seam is left.

The first run for a voice says six sentences on the PC, to find how large the numbers get, and builds the job, a few minutes. Any other sentence in that voice then takes the same job.

It uses the repository's own phone runner, tools/Invoke-GeneratorTailProbe.ps1, which borrows the Kokoro app for a minute and puts its files back afterwards. Nothing plays, nothing is
installed, and no phone identifier is written down. -BuildOnly stops before the phone.

PASS: every passage comes to its end on one thread and on six, both give the same numbers, and the sound is within 40 dB of the PC's. Anything else is a STOP: don't run it again, and
keep phone-result.txt.

.EXAMPLE
./chatterbox/hexagon/Test-ChatterboxOnPhone.ps1 -Recording ../me.wav -Text 'The little bird flew home before the rain began.'
#>
param([string] $Recording, [string] $Voice, [string] $Text = 'The little bird flew home before the rain began.', [string] $Out = "$PSScriptRoot/../../build/chatterbox/phone", [string] $Weights,
    [int] $Seed = 17, [ValidateSet('SM8550')][string] $Soc = 'SM8550', [switch] $BuildOnly, [switch] $Emulate)
$ErrorActionPreference = 'Stop'; $root = (Resolve-Path "$PSScriptRoot/../..").Path; $clock = [Diagnostics.Stopwatch]::StartNew(); $frames = 256; $margin = 16
. "$root/chatterbox/Chatterbox.Speech.ps1"; $full = { param($path) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path) }; $Out = & $full $Out; $null = [IO.Directory]::CreateDirectory($Out)
$local = Get-ChatterboxFolder; $Weights = $Weights ? (& $full $Weights) : "$local/chatterbox-turbo"; Get-ChatterboxWeights $Weights; Import-ChatterboxStages $root
$Voice = $Recording ? (Get-ChatterboxVoiceFile $root $Weights (& $full $Recording)) : $Voice ? (& $full $Voice) : "$Weights/conds.pt"

# ---- On the PC: text to the mel, and the vocoder, whose source and sound are kept
$words = Open-ChatterboxWords $root "$Weights/merges.txt"; $writer = Open-ChatterboxTokens $root "$Weights/t3_turbo_v1.safetensors"; $painter = Open-ChatterboxMel $root "$Weights/s3gen_meanflow.safetensors"; $singer = Open-ChatterboxVocoder $root "$Weights/s3gen_meanflow.safetensors"
$say = { param($who, $line, $seed) $said = Invoke-ChatterboxTokens $writer $who (ConvertTo-ChatterboxText $words $line) -Seed $seed; , (Invoke-ChatterboxMel $painter $who $said -Seed $seed) }
$person = Read-ChatterboxVoice $root $Voice; $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes((@($Voice, "$PSScriptRoot/Chatterbox.Program.ps1", "$PSScriptRoot/New-VocoderJob.ps1").ForEach({ (Get-FileHash -LiteralPath $_).Hash }) -join ' ')))).Substring(0, 16)
$job = "$Out/job-$key"
if (![IO.File]::Exists("$job/slots.clixml")) {
    'Saying six sentences on the PC, and building the job. This happens once for each voice.'; $singer.Measure = $true; $n = 0; $sample = Read-ChatterboxVoice $root "$Weights/conds.pt"
    foreach ($line in 'Please call me back at four thirty on Thursday; I will have the final numbers by then.', 'No! Absolutely not. [laugh] Who told you that?', 'She sells sea shells, and the shells she sells are surely sea shells.') { foreach ($who in $person, $sample) { $n++; $null = Invoke-ChatterboxVocoder $singer (& $say $who $line $n) -Seed $n } }
    $singer.Measure = $false; & "$PSScriptRoot/New-VocoderJob.ps1" -Weights "$Weights/s3gen_meanflow.safetensors" -Largest (Get-ChatterboxTops $singer) -Frames $frames -Out "$job.$PID" -Emulate:$Emulate; Move-Item -LiteralPath "$job.$PID" -Destination $job
}
. "$PSScriptRoot/Chatterbox.Program.ps1"; $about = Import-Clixml -LiteralPath "$job/slots.clixml"
$mel = & $say $person $Text $Seed; $real = $mel.Length / 80
# A short one is made as long as a passage, with its last frame again and again.
if ($real -lt $frames) { $long = [float[]]::new(80 * $frames); [Array]::Copy($mel, $long, $mel.Length); for ($r = $real; $r -lt $frames; $r++) { [Array]::Copy($mel, 80 * ($real - 1), $long, 80 * $r, 80) }; $mel = $long }
$all = $mel.Length / 80; $want = [float[]](Invoke-ChatterboxVocoder $singer $mel -Seed $Seed).Clone(); $spectrum = [float[]]::new(18 * (120 * $all + 1)); [Array]::Copy($singer.Waves, 18 * 32, $spectrum, 0, $spectrum.Length)
$starts = @(for ($at = 0; ; $at += $frames - 2 * $margin) { if ($at + $frames -ge $all) { $all - $frames; break }; $at })
$lines = [Collections.Generic.List[string]]::new(); $lines.Add("Chatterbox's vocoder on $Soc. $([Math]::Round($real / 50, 2)) s of speech in $($starts.Count) passages of 5.12 s. Commit $(git -C $root rev-parse --short HEAD), job $key.")
$passages = foreach ($at in $starts) {
    $folder = "$Out/passage-$at"; $null = [IO.Directory]::CreateDirectory($folder); $part = [float[]]::new(80 * $frames); [Array]::Copy($mel, 80 * $at, $part, 0, $part.Length); $source = [float[]]::new(18 * (120 * $frames + 1)); [Array]::Copy($spectrum, 18 * 120 * $at, $source, 0, $source.Length)
    foreach ($place in $Emulate ? ('', 'emulate/') : '') { $bytes = [IO.File]::ReadAllBytes("$job/${place}weights.bin"); [ChatterboxProgram]::Fill($bytes, $about.Slots, $part, $source); $null = [IO.Directory]::CreateDirectory("$folder/$place"); [IO.File]::WriteAllBytes("$folder/${place}weights.bin", $bytes) }
    foreach ($name in 'activations.bin', 'tables.bin') { [IO.File]::Copy("$job/$name", "$folder/$name", $true) }; @{ At = $at; Folder = $folder }
}
"Ready after $([Math]::Round($clock.Elapsed.TotalSeconds)) s: $($starts.Count) passages in $Out"

# ---- The answers of all passages, one after another, to sound: tiles of 32 rows by 32 channels, less 32,768, times the steps
$logs = [float[]]::new(32 * (120 * $all + 65)); $step = [double[]]$about.Step
$join = { param([byte[]] $got, [int] $head, $passage)
    $numbers = [uint16[]]::new(1024 * (($about.Rows + 31) -shr 5)); [Buffer]::BlockCopy($got, $head, $numbers, 0, 2 * $numbers.Length); $last = $passage.At + $frames -eq $all
    for ($r = ($passage.At ? 120 * $margin : 0); $r -lt $about.Rows - ($last ? 0 : 120 * $margin); $r++) { $from = 1024 * ($r -shr 5) + 64 * (($r -band 31) -shr 1) + ($r -band 1); $to = 32 * (32 + 120 * $passage.At + $r); for ($k = 0; $k -lt 18; $k++) { $logs[$to + $k] = ($numbers[$from + 2 * $k] - 32768) * $step[$k] } }
    , $numbers }
$finish = { $singer.Threads = 1; $singer.Gate = ([type] 'ChatterboxGate')::Create(1); $singer.Speak(0, $logs); $match = ([type] 'ChatterboxMath')::Match($singer.Sound, $want); $count = 480 * $real
    Save-ChatterboxSound "$Out/phone.wav" ([float[]]$singer.Sound[0..($count - 1)]); Save-ChatterboxSound "$Out/pc.wav" ([float[]]$want[0..($count - 1)]); [Math]::Round($match, 1) }
if ($BuildOnly) { if (!$Emulate) { return }
    # The answers of pull request 19's QEMU runner, if they are there
    foreach ($passage in $passages) { $path = "$($passage.Folder)/emulate/expected.bin"; if (![IO.File]::Exists($path)) { "$path is not there yet."; return }; $null = & $join ([IO.File]::ReadAllBytes($path)) 0 $passage }; "Simulated: $(& $finish) dB from the PC's sound"; return
}

# ---- On the phone
Import-Module "$root/tools/PowerML.Evaluator.psm1" -Force; $adb = Get-PowerMLAdbClient; $stop = $null
foreach ($passage in $passages) {
    $before = $null
    foreach ($kind in 'one', 'six') {
        $lines.Add(''); $lines.Add("== Passage at $([Math]::Round($passage.At / 50, 2)) s, $($kind -eq 'one' ? 'everything in turn on one thread' : 'six threads side by side')")
        try {
            $said = @(& "$root/tools/Invoke-GeneratorTailProbe.ps1" -EmissionDirectory "$job/$kind" -FixtureDirectory $passage.Folder -Soc $Soc -Adb $adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm -TimeoutSeconds 300) -join "`n"
            $found = [regex]::Match($said, '(?m)^PcmPath=(.+?)\s*$'); if (!$found.Success) { $lines.Add($said); throw 'the phone gave no answer' }
            $got = [IO.File]::ReadAllBytes($found.Groups[1].Value); $m = Get-Content -Raw "$job/$kind/layout.txt" | ConvertFrom-StringData; $threads = [int]$m.Threads; $turns = [int]$m.Turns; $layers = $m.Layers.Split(', ')
            if ([BitConverter]::ToInt32($got, 44) -eq 2) { . "$root/src/jobs/PowerML.StepJob.ps1"; throw (Get-PowerMLStepStall $root "$job/$kind/runner.txt" $got ([IO.File]::ReadAllBytes("$($passage.Folder)/weights.bin"))) }
            if ([BitConverter]::ToInt32($got, 44) -ne 1) { throw 'the job did not reach its end' }
            # Ticks of 19.2 MHz: a row for each thread of each turn. A turn is from the first thread's start to the last one's end.
            $tick = { param($turn, $k) (0..($threads - 1)).ForEach({ [BitConverter]::ToInt64($got, [int]$m.Ticks + [int]$m.Row * ($turn * $threads + $_) + 8 * $k) / 19200.0 }) | Measure-Object -Minimum -Maximum }
            $times = @((0..($turns - 1)).ForEach({ (& $tick $_ $layers.Count).Maximum - (& $tick $_ 0).Minimum })); $lines.Add("ms a turn: $($times.ForEach({ $_.ToString('0.0') }) -join ', '). Best $([Math]::Round(5120 / ($times | Measure-Object -Minimum).Minimum)) times as fast as it plays.")
            $lines.Add(([regex]::Matches($said, '(?m)^(Run=\d InvokeRc.*|ResidentPayloads=.*|Passed=.*|StartupRestored=.*)$').Value -join "`n"))
            $numbers = & $join $got ([int]$m.Head + [int]$m.At) $passage; if ($before -and ![Linq.Enumerable]::SequenceEqual[uint16]($before, $numbers)) { throw 'six threads gave other numbers than one' }; $before = $numbers
        } catch { $stop = "STOP: $_"; $lines.Add($stop); break }
    }
    if ($stop) { break }
}
if (!$stop) { $match = & $finish; $lines.Add(''); $lines.Add("$($match -ge 40 ? 'PASS' : 'STOP'): the phone's sound is $match dB from the PC's. The last transform ran on the PC. phone.wav and pc.wav are beside this file.") }
[IO.File]::WriteAllLines("$Out/phone-result.txt", $lines); $lines; "Written to $Out/phone-result.txt"
