#requires -Version 7.7

<#
.SYNOPSIS
Chatterbox Turbo on a PC's processor: a recording and a line of text in, that voice saying it out.
.DESCRIPTION
Give -Recording, a wave file longer than 5 seconds of one person speaking, or -Voice, a voice file that an earlier run made. With
neither, Chatterbox's own sample voice speaks. 10 to 20 seconds without music or other voices are best. Its sample rate and channels
don't matter.

Use your own voice, or a voice whose owner has said yes. The original Chatterbox puts an inaudible watermark in its sound. This does not.

The first run fetches Turbo's released weights from Hugging Face, 3 GB, checks their SHA-256 and compiles the arithmetic for this
computer with PSC, about two minutes. Both stay, and so does the voice made from each recording: they are in the PowerML folder of your
local application data. Long text is said a few sentences at a time. The same recording, text and seed give the same sound.

The parts are in Chatterbox.Speech.ps1, for your own scripts.
.EXAMPLE
./chatterbox/Chatterbox.ps1 -Recording ./me.wav -Text 'The little bird flew home before the rain began.' -Out ./bird.wav
.EXAMPLE
./chatterbox/Chatterbox.ps1 -Recording ./me.wav -TextFile ./story.txt -Out ./story.wav -Seed 3
#>
[CmdletBinding()]
param(
    [string] $Recording,         # a wave file of the voice, longer than 5 seconds
    [string] $Voice,             # instead: a voice file (.safetensors), or Chatterbox's own conds.pt
    [Parameter(Position = 0)][string] $Text,   # what to say. Turbo knows [laugh], [chuckle], [sigh], [cough] and other tags
    [string] $TextFile,          # instead: a text file
    [string] $Out,               # the wave file to write: 24 kHz, one channel, 16 bits
    [int] $Seed = 17,            # another number is another take
    [string] $Weights            # the folder with Turbo's released files; what it lacks is fetched
)
$ErrorActionPreference = 'Stop'; $root = Split-Path $PSScriptRoot; . "$PSScriptRoot/Chatterbox.Speech.ps1"; $full = { param($path) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path) }
if (!$Text -and !$TextFile) { Get-Help $PSCommandPath -Detailed; return }
if ($Recording -and $Voice) { throw 'Give -Recording or -Voice, not both.' }
foreach ($path in @($Recording, $Voice, $TextFile).Where({ $_ })) { if (![IO.File]::Exists((& $full $path))) { throw "There is no file $path." } }
if ($Recording) { $file = [IO.File]::OpenRead((& $full $Recording)); $start = [byte[]]::new(12); try { $null = $file.Read($start, 0, 12) } finally { $file.Dispose() }
    if ([Text.Encoding]::ASCII.GetString($start) -cnotmatch '(?s)^RIFF.{4}WAVE$') { throw "$Recording is not a wave file. Open it in a sound recorder or editor and save it as one (.wav, PCM)." } }
if ($TextFile) { $Text = [IO.File]::ReadAllText((& $full $TextFile)) }; if (!"$Text".Trim()) { throw 'There is nothing to say.' }
$Out = & $full ($Out ? $Out : './chatterbox.wav'); if ([IO.Path]::GetExtension($Out) -ne '.wav') { throw 'The sound is a wave file, so -Out must end in .wav.' }
if ([IO.File]::Exists($Out)) { throw "$Out is there already. Choose another name with -Out." }; if (![IO.Directory]::Exists([IO.Path]::GetDirectoryName($Out))) { throw "There is no folder $([IO.Path]::GetDirectoryName($Out))." }
$local = Join-Path ([Environment]::GetFolderPath('LocalApplicationData', 'Create')) 'PowerML'; $Weights = $Weights ? (& $full $Weights) : (Join-Path $local 'chatterbox-turbo')
$clock = [Diagnostics.Stopwatch]::StartNew(); Get-ChatterboxWeights $Weights; Import-ChatterboxStages $root; $spent = [ordered]@{ Ready = $clock.Elapsed.TotalSeconds; Voice = 0.0; Open = 0.0; Text = 0.0; Mel = 0.0; Sound = 0.0 }
if ($Recording) {
    # A voice is kept under the hash of its recording and of the code that made it.
    $clock.Restart(); $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes("$((Get-FileHash -LiteralPath (& $full $Recording)).Hash) $((Get-FileHash -LiteralPath "$PSScriptRoot/VoiceStages.ps1").Hash)"))).Substring(0, 16)
    $Voice = Join-Path $local "chatterbox-voices/$([IO.Path]::GetFileNameWithoutExtension($Recording))-$key.safetensors"
    if (![IO.File]::Exists($Voice)) {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Voice)); $made = New-ChatterboxVoice (Open-ChatterboxVoiceMaker $root "$Weights/ve.safetensors" "$Weights/s3gen_meanflow.safetensors") (& $full $Recording)
        Save-ChatterboxVoice $made "$Voice.$PID"; [IO.File]::Move("$Voice.$PID", $Voice, $true); $made = $null
    }
    $spent.Voice = $clock.Elapsed.TotalSeconds
} else { $Voice = $Voice ? (& $full $Voice) : (Join-Path $Weights 'conds.pt') }
$clock.Restart(); $person = Read-ChatterboxVoice $root $Voice; $words = Open-ChatterboxWords $root "$Weights/merges.txt"
$writer = Open-ChatterboxTokens $root "$Weights/t3_turbo_v1.safetensors"; $painter = Open-ChatterboxMel $root "$Weights/s3gen_meanflow.safetensors"; $singer = Open-ChatterboxVocoder $root "$Weights/s3gen_meanflow.safetensors"; $spent.Open = $clock.Elapsed.TotalSeconds
$sound = [Collections.Generic.List[float]]::new(); $parts = @(Split-ChatterboxText $Text)
for ($n = 0; $n -lt $parts.Count; $n++) {
    if ($parts.Count -gt 1) { Write-Progress -Activity 'Speaking' -Status "$($n + 1) of $($parts.Count)" -PercentComplete (100 * $n / $parts.Count) }
    $clock.Restart(); $said = Invoke-ChatterboxTokens $writer $person (ConvertTo-ChatterboxText $words $parts[$n]) -Seed ($Seed + $n); $spent.Text += $clock.Elapsed.TotalSeconds
    if (!$writer.Model.Stopped) { Write-Warning "The voice did not come to an end by itself after: $($parts[$n])" }
    $clock.Restart(); $mel = Invoke-ChatterboxMel $painter $person $said -Seed ($Seed + $n); $spent.Mel += $clock.Elapsed.TotalSeconds
    $clock.Restart(); $heard = Invoke-ChatterboxVocoder $singer $mel -Seed ($Seed + $n); $spent.Sound += $clock.Elapsed.TotalSeconds
    # Chatterbox's own start: 20 ms of silence, then 20 ms of rising sound.
    for ($i = 0; $i -lt 960; $i++) { $heard[$i] *= $i -lt 480 ? 0 : (1 - [Math]::Cos([Math]::PI * ($i - 480) / 479)) / 2 }
    $sound.AddRange([float[]]$heard)
}
Write-Progress -Activity 'Speaking' -Completed; Save-ChatterboxSound $Out $sound.ToArray()
$took = $spent.Text + $spent.Mel + $spent.Sound; $round = [ordered]@{ Sound = $Out; Seconds = [Math]::Round($sound.Count / 24000, 2); TookSeconds = [Math]::Round($took, 2); TimesRealTime = [Math]::Round($sound.Count / 24000 / $took, 2); Voice = $Voice }
foreach ($name in $spent.Keys) { $round["${name}Seconds"] = [Math]::Round($spent[$name], 2) }; [pscustomobject]$round
