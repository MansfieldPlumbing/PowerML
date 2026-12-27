#requires -Version 7.7
<#
Type a line, get it said in a voice. This goes at the top of a package that holds app (Kokoroku.ps1, chatterbox and src as here, the
compiled parts in app/chatterbox/built), assets and voices, so nothing there needs PSC.ps1.
  ./Say.ps1 -Voice Kara
-Weights is the folder with Chatterbox Turbo's t3_turbo_v1.safetensors, s3gen_meanflow.safetensors and merges.txt.
-Voice is a name from the voices folder, or the path of a voice file. Each line becomes a WAV in the said folder.
#>
param([string] $Voice = 'Kara', [string] $Weights = 'C:\models\chatterbox-turbo', [string] $Text, [int] $Seed = 17, [switch] $Quiet)
$ErrorActionPreference = 'Stop'; $app = "$PSScriptRoot/app"; . "$app/chatterbox/Chatterbox.Speech.ps1"; . "$app/chatterbox/Chatterbox.Generator.ps1"
foreach ($file in 't3_turbo_v1.safetensors', 's3gen_meanflow.safetensors', 'merges.txt') { if (!(Test-Path -LiteralPath "$Weights/$file")) { throw "$Weights has no $file. Give its folder with -Weights." } }
$file = if (Test-Path -LiteralPath $Voice) { $Voice } else { "$PSScriptRoot/voices/$Voice.safetensors" }
Write-Host 'Opening the model, about half a minute...'
$person = Read-ChatterboxVoice $app $file; $system = & "$app/Kokoroku.ps1" -Mode Api -Assets "$PSScriptRoot/assets"; $words = Open-ChatterboxWords $app "$Weights/merges.txt"
$writer = Open-ChatterboxTokens $app "$Weights/t3_turbo_v1.safetensors"; $painter = Open-ChatterboxMel $app "$Weights/s3gen_meanflow.safetensors"; $singer = Open-ChatterboxGenerator $system "$Weights/s3gen_meanflow.safetensors"
$folder = [IO.Directory]::CreateDirectory("$PSScriptRoot/said").FullName; $once = [bool]$Text
while ($true) {
    $line = if ($once) { $Text } else { Read-Host "`n$([IO.Path]::GetFileNameWithoutExtension($file)) says (empty to stop)" }; if (!"$line".Trim()) { break }
    $clock = [Diagnostics.Stopwatch]::StartNew(); $sound = [Collections.Generic.List[float]]::new()
    foreach ($part in Split-ChatterboxText $line) {
        $tokens = Invoke-ChatterboxTokens $writer $person (ConvertTo-ChatterboxText $words $part) -Seed $Seed; $Seed++
        $heard = Invoke-ChatterboxGenerator $singer (ConvertTo-ChatterboxBands (Invoke-ChatterboxMel $painter $person $tokens -Seed $Seed))
        for ($i = 0; $i -lt 960; $i++) { $heard[$i] *= $i -lt 480 ? 0 : (1 - [Math]::Cos([Math]::PI * ($i - 480) / 479)) / 2 }
        $sound.AddRange([float[]]$heard)
    }
    # 16-bit, brought up to a good level.
    $most = 0.0001; foreach ($v in $sound) { $most = [Math]::Max($most, [Math]::Abs($v)) }
    $out = "$folder/$([IO.Path]::GetFileNameWithoutExtension($file))-$([DateTime]::Now.ToString('HHmmss')).wav"; $to = [IO.BinaryWriter]::new([IO.File]::Create($out)); $size = 2 * $sound.Count
    try { $to.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $to.Write([int](36 + $size)); $to.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $to.Write(16); $to.Write([int16]1); $to.Write([int16]1); $to.Write(24000); $to.Write(48000); $to.Write([int16]2); $to.Write([int16]16); $to.Write([Text.Encoding]::ASCII.GetBytes('data')); $to.Write([int]$size); foreach ($v in $sound) { $to.Write([int16][Math]::Round($v / $most * 29000)) } } finally { $to.Dispose() }
    Write-Host "$out  $([Math]::Round($sound.Count / 24000, 1)) s of speech in $([Math]::Round($clock.Elapsed.TotalSeconds)) s"
    if ($IsWindows -and !$Quiet) { [Media.SoundPlayer]::new($out).PlaySync() }
    if ($once) { break }
}
