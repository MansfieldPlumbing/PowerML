#requires -Version 7.7
<#
.SYNOPSIS
This repository's voice says a sentence, and Chatterbox's vocoder says it again from the mel alone.
.DESCRIPTION
The first way to hear Chatterbox's real weights on this generator. The vocoder does not change the words or the voice,
so what comes out should sound like what went in. -Weights is Chatterbox's s3gen.safetensors or s3gen_meanflow.safetensors:
only the vocoder's tensors are read. Writes <Out>-before.wav and <Out>-chatterbox.wav. The sound carries no watermark:
Chatterbox itself adds Resemble AI's Perth watermark after this step.
.EXAMPLE
./chatterbox/Invoke-ChatterboxVocoder.ps1 -Weights ../s3gen_meanflow.safetensors -Text 'The little bird flew home.' -Out ../bird
#>
param([Parameter(Mandatory)][string[]] $Weights, [Parameter(Mandatory)][string] $Out, [string] $Text = 'The little bird flew home before the rain began.', [string] $Voice = 'Heart', [string] $Assets)
$ErrorActionPreference = 'Stop'; . "$PSScriptRoot/Chatterbox.Generator.ps1"
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
$system = & "$PSScriptRoot/../Kokoroku.ps1" -Mode Api -Assets $Assets; $said = $system.Voices[$Voice].Speak($Text)
$generator = Open-ChatterboxGenerator $system $Weights; $whole = $said.Audio.Length - $said.Audio.Length % 480; $sound = [float[]]::new($whole); [Array]::Copy($said.Audio, $sound, $whole)
$clock = [Diagnostics.Stopwatch]::StartNew(); $mel = ConvertTo-ChatterboxMel $generator $sound; $heard = Invoke-ChatterboxGenerator $generator $mel; $clock.Stop()
& $generator { param($path, $a, $b) Write-OfflineWave "$path-before.wav" $a; Write-OfflineWave "$path-chatterbox.wav" $b } $Out $sound $heard
[pscustomobject]@{ Before = "$Out-before.wav"; Chatterbox = "$Out-chatterbox.wav"; Seconds = $whole / 24000.0; TimesRealTime = [Math]::Round($whole / 24.0 / $clock.Elapsed.TotalMilliseconds, 2) }
