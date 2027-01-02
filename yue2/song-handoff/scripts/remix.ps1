<#
.SYNOPSIS
Sing a lyric on a score, and start the sound from a real recording as much or as little as you like.
.DESCRIPTION
    ./remix.ps1 dub -Lyrics dub.txt -Style 'Spanish, rap rock, ...' -Score dub.abc -Record song.wav -RecordTempo 140 -From 42.9 -Strength 1, 0.8, 0.6

-Strength is how far YuE2 may wander: 1 never hears the recording, near 0 stays the recording. Every strength uses the same codes and the same noise.
-Tempo is one setting for everything: the score, the length in codes, and the recording, which is slowed or sped up to match with its pitch kept.
-RecordTempo comes from yue2/song/Read-Stem.ps1, read from the drum stem. -From is where the score's first bar starts in the recording, in seconds.
-Steer names the recording in the file names, so two recordings can steer one take. The codes are kept in YUE2_WORK and used again.
Needs ffmpeg with rubberband. No part of the recording is laid into the result.
#>
param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Lyrics, [Parameter(Mandatory)][string]$Style, [Parameter(Mandatory)][string]$Score,
    [int]$Tempo = 0, [int]$Seed = 91, [double]$Push = 1, [int]$Steps = 8, [double[]]$Strength = @(1), [string]$Record, [double]$RecordTempo = 0, [double]$From = 0, [string]$Steer = 'mix')
. $PSScriptRoot/Tokenizer.ps1; . $PSScriptRoot/Yue2.ps1
$words = (Get-Content -Raw $Lyrics).Trim(); $abc = (Get-Content -Raw $Score) -replace "`r"
if ($Tempo) { $abc = $abc -replace 'Q:1/4=\d+', "Q:1/4=$Tempo" } else { $Tempo = [int][regex]::Match($abc, 'Q:1/4=(\d+)').Groups[1].Value }
$bars = 0; foreach ($part in ($abc -split "V: Vocal`n" | Select-Object -Skip 1)) { $bars += [regex]::Matches(($part -split "`n")[0], '\|').Count }
$count = [int][Math]::Round($bars * 4 * 60 * 25 / $Tempo); "$Name, $bars bars at $Tempo, $count codes"
$ask = { param($text) [int[]](@(151643) + (toks "Generate a chord-annotated ABC transcription, then generate music with codec tokens from the given conditions.`n[Tags]`n$Style`n[Lyrics]`n$text`n") + 151847) }
[int[]]$notes = toks $abc; [int[]]$end = $notes + 151848, 151851; [int[]]$none = @(); $prompt = [int[]]((& $ask "$words`n") + $end)
$net = [Yue2Writer]::new($WriterFile); $watch = [Diagnostics.Stopwatch]::StartNew(); $kept = "$Work/songs-$Name.txt"
if (Test-Path $kept) { $codes = Read-Codes $kept }
else {
    $codes = $net.SingP($prompt, [int[]]((& $ask '') + $end), $none, $count, $Push, $Seed, @(1), $none, 0, 0, $null, 0, $none, 0)
    $codes -join ' ' | Set-Content $kept; $prompt -join ' ' | Set-Content "$Work/prompt-$Name.txt"; "sung in $([int]$watch.Elapsed.TotalSeconds) s"
}
$sound = [Yue2Sound]::new($SoundFile); [float[]]$song = $null
if ($Record) {
    if (!$RecordTempo) { throw '-Record needs -RecordTempo' }
    $rate = $Tempo / $RecordTempo; $raw = "$Work/record-$Name-$Steer.f32"; $long = $count / 25
    $bend = $rate -eq 1 ? @() : @('-af', "rubberband=tempo=$($rate.ToString('R', [cultureinfo]::InvariantCulture))")
    & ffmpeg -v error -y -ss $From -t ($long * $rate + 0.5) -i $Record @bend -ar 48000 -ac 2 -f f32le $raw; if ($LASTEXITCODE) { throw 'ffmpeg could not read the recording' }
    $bytes = [IO.File]::ReadAllBytes($raw); $pcm = [float[]]::new($count * 3840); [Buffer]::BlockCopy($bytes, 0, $pcm, 0, [Math]::Min($bytes.Length, $pcm.Length * 4)); $song = $sound.Encode($pcm)
}
[int[]]$ids = $prompt + @($codes | ForEach-Object { $_ + 151853 }) + 151852; $noise = [Yue2Writer]::Noise($codes.Count * 64, 831001)
foreach ($s in $Strength) {
    $latents = $net.Paint($ids, $noise, $Steps, $song, $s); $pcm = $sound.Decode($latents); $bytes = [byte[]]::new($pcm.Length * 4); [Buffer]::BlockCopy($pcm, 0, $bytes, 0, $bytes.Length)
    $file = $s -eq 1 ? "$Work/$Name-100.f32" : "$Work/$Name-$Steer-$([int](100 * $s)).f32"; [IO.File]::WriteAllBytes($file, $bytes); & ffmpeg -v error -y -f f32le -ar 48000 -ac 2 -i $file -c:a pcm_f32le ($file -replace 'f32$', 'wav'); Remove-Item $file
    "strength $s, $([int]$watch.Elapsed.TotalSeconds) s"
}
