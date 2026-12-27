#requires -Version 7.7
<#
.SYNOPSIS
Chatterbox Turbo says any text in a voice: text to speech tokens, to the mel, to 24 kHz sound.
.DESCRIPTION
-Weights is a folder with Chatterbox Turbo's t3_turbo_v1.safetensors, s3gen_meanflow.safetensors and merges.txt. -Voice is a voice
file: Chatterbox's own conds.pt, or a safetensors file with these tensors (any floating point or whole number type):
  t3.speaker_emb                 1, 256        the voice encoder's print of the reference recording, of length 1
  t3.cond_prompt_speech_tokens   1, up to 375  its speech tokens, the first 15 seconds at 25 a second
  gen.prompt_token               1, up to 250  the same for the mel stage, the first 10 seconds
  gen.prompt_feat                1, N, 80      the mel of those 10 seconds: natural logarithm, 50 frames a second, N = 2 x the tokens
  gen.embedding                  1, 192        the speaker print of the mel stage
Long text is said a few sentences at a time. The sound carries no watermark. Use a voice only with its owner's consent.
.EXAMPLE
./chatterbox/Invoke-ChatterboxSpeech.ps1 -Weights ../chatterbox-turbo -Voice ../chatterbox-turbo/conds.pt -Text 'Hello there. [laugh]' -Out ../hello.wav
#>
param([Parameter(Mandatory)][string] $Weights, [Parameter(Mandatory)][string] $Voice, [Parameter(Mandatory)][string] $Text, [Parameter(Mandatory)][string] $Out, [int] $Seed = 17, [int] $Letters = 300, [string] $Assets)
$ErrorActionPreference = 'Stop'; $root = (Resolve-Path "$PSScriptRoot/..").Path; . "$PSScriptRoot/Chatterbox.Speech.ps1"; . "$PSScriptRoot/Chatterbox.Generator.ps1"
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out); if (Test-Path -LiteralPath $Out) { throw "$Out is there already; choose another name." }; $clock = [Diagnostics.Stopwatch]::StartNew()
$system = & "$root/Kokoroku.ps1" -Mode Api -Assets $Assets; $words = Open-ChatterboxWords $root "$Weights/merges.txt"; $person = Read-ChatterboxVoice $root $Voice
$writer = Open-ChatterboxTokens $root "$Weights/t3_turbo_v1.safetensors"; $painter = Open-ChatterboxMel $root "$Weights/s3gen_meanflow.safetensors"; $singer = Open-ChatterboxGenerator $system "$Weights/s3gen_meanflow.safetensors"
$opened = $clock.Elapsed.TotalSeconds; $sound = [Collections.Generic.List[float]]::new(); $spent = [double[]]::new(3); $count = 0
foreach ($part in Split-ChatterboxText $Text $Letters) {
    $clock.Restart(); $tokens = Invoke-ChatterboxTokens $writer $person (ConvertTo-ChatterboxText $words $part) -Seed ($Seed + $count); $spent[0] += $clock.Elapsed.TotalSeconds
    $clock.Restart(); $mel = Invoke-ChatterboxMel $painter $person $tokens -Seed ($Seed + $count); $spent[1] += $clock.Elapsed.TotalSeconds
    $clock.Restart(); $heard = Invoke-ChatterboxGenerator $singer (ConvertTo-ChatterboxBands $mel); $spent[2] += $clock.Elapsed.TotalSeconds
    # Chatterbox's own start: 20 ms of silence, then 20 ms of rising sound.
    for ($i = 0; $i -lt 960; $i++) { $heard[$i] *= $i -lt 480 ? 0 : (1 - [Math]::Cos([Math]::PI * ($i - 480) / 479)) / 2 }
    $sound.AddRange([float[]]$heard); $count++
}
& $singer { param($path, $values) Write-OfflineWave $path $values } $Out $sound.ToArray()
[pscustomobject]@{ Sound = $Out; Seconds = [Math]::Round($sound.Count / 24000, 2); Parts = $count; Open = [Math]::Round($opened, 1); Tokens = [Math]::Round($spent[0], 1); Mel = [Math]::Round($spent[1], 1); Vocoder = [Math]::Round($spent[2], 1) }
