#requires -Version 7.7
<#
.SYNOPSIS
A voice for Chatterbox Turbo from a recording, on a PC's processor.
.DESCRIPTION
With -Recording it writes the voice file that Invoke-ChatterboxSpeech.ps1 takes; without, it only defines the functions. The
arithmetic is in VoiceStages.ps1, which PSC compiles once for each version of it. Any recording of one speaker that is longer
than 5 seconds works the same way; 10 to 20 seconds without music or other voices are best. The text model hears the first 15
seconds, the mel stage the first 10, and the speaker's 256 numbers come from all of it. It must be a wave file; its sample rate
and channels don't matter. -Weights is the folder with Turbo's ve.safetensors and s3gen_meanflow.safetensors. Use a voice only
with its owner's consent.
.EXAMPLE
./chatterbox/Chatterbox.Voice.ps1 -Weights ../chatterbox-turbo -Recording ../recording.wav -Out ../somebody.safetensors
./chatterbox/Invoke-ChatterboxSpeech.ps1 -Weights ../chatterbox-turbo -Voice ../somebody.safetensors -Text 'Hello there.' -Out ../hello.wav
#>
param([string] $Weights, [string] $Recording, [string] $Out)
. "$PSScriptRoot/Chatterbox.Speech.ps1"

function Import-ChatterboxVoiceStages([string] $Root) {
    Import-ChatterboxStages $Root; if ('ChatterboxEar' -as [type]) { return }
    . "$Root/src/hexagon/PowerML.Psc.ps1"; $under = ([type] 'ChatterboxMath').Assembly.Location; $source = "$Root/chatterbox/VoiceStages.ps1"; $psc = Get-PowerMLPsc $Root
    $folder = "$(Split-Path $under)/voice-$((Get-FileHash -LiteralPath $source).Hash.Substring(0, 16))"
    if (![IO.File]::Exists("$folder/VoiceStages.dll")) {
        $making = "$folder.$PID"; $null = [IO.Directory]::CreateDirectory($making)
        $said = & (Get-Process -Id $PID).Path -NoProfile -Command { param($psc, $source, $dll, $under) $null = [Reflection.Assembly]::LoadFrom($under); & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName ChatterboxEar -ClassNames ChatterboxFourier, ChatterboxRecording, ChatterboxEar, ChatterboxHearing, ChatterboxPrint, ChatterboxSpeaker } -args $psc.Path, $source, "$making/VoiceStages.dll", $under 2>&1
        if (![IO.File]::Exists("$making/VoiceStages.dll")) { throw "PSC could not compile the voice's stages: $($said | Out-String)" }
        try { Move-Item -LiteralPath $making -Destination $folder } catch { if (![IO.File]::Exists("$folder/VoiceStages.dll")) { throw } }
    }
    $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath "$folder/VoiceStages.dll").Path)
}

# -Speaker is ve.safetensors, -Weights the file that the mel stage and the vocoder are in too.
function Open-ChatterboxVoiceMaker([string] $Root, [string] $Speaker, [string] $Weights) {
    Import-ChatterboxVoiceStages $Root; $matrix = [type] 'ChatterboxMatrix'
    $file = ([type] 'Safetensors')::Open((Resolve-Path -LiteralPath $Speaker).Path)
    try {
        $s = ([type] 'ChatterboxSpeaker')::new()
        $s.Layers = @(foreach ($l in 0..2) {
            $in = Read-ChatterboxNumbers $file "lstm.weight_ih_l$l"; $back = Read-ChatterboxNumbers $file "lstm.weight_hh_l$l"; $wide = $in.Length / 1024; $both = [float[]]::new(1024 * ($wide + 256))
            for ($o = 0; $o -lt 1024; $o++) { [Array]::Copy($in, $o * $wide, $both, $o * ($wide + 256), $wide); [Array]::Copy($back, $o * 256, $both, $o * ($wide + 256) + $wide, 256) }
            $one = Read-ChatterboxNumbers $file "lstm.bias_ih_l$l"; $two = Read-ChatterboxNumbers $file "lstm.bias_hh_l$l"; for ($o = 0; $o -lt 1024; $o++) { $one[$o] += $two[$o] }
            $matrix::Create($both, $one, 1024, 1, $false) })
        $s.Out = Read-ChatterboxMatrix $file 'proj'
    } finally { $file.Close() }
    $file = ([type] 'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
    # A norm whose mean and spread are fixed is a gain and an offset for each channel.
    $level = { param($name) $mean = Read-ChatterboxNumbers $file "$name.running_mean"; $spread = Read-ChatterboxNumbers $file "$name.running_var"; $n = $mean.Length; $made = [float[]]::new(2 * $n)
        $gain = $offset = $null; if ($file.Find("$name.weight")) { $gain = Read-ChatterboxNumbers $file "$name.weight"; $offset = Read-ChatterboxNumbers $file "$name.bias" }
        for ($i = 0; $i -lt $n; $i++) { $g = ($gain ? $gain[$i] : 1.0) / [Math]::Sqrt([double]$spread[$i] + 1e-5); $made[$i] = $g; $made[$n + $i] = ($offset ? $offset[$i] : 0.0) - $mean[$i] * $g }; , $made }
    # Three bands by three frames, as three frames by three bands.
    $plane = { param($name) $w = Read-ChatterboxNumbers $file "$name.weight"; $t = [float[]]::new($w.Length); for ($i = 0; $i -lt $w.Length; $i += 9) { for ($k = 0; $k -lt 9; $k++) { $t[$i + 3 * ($k % 3) + [Math]::Floor($k / 3)] = $w[$i + $k] } }; $matrix::Create($t, [float[]]::new(0), 32, 9, $false) }
    try {
        $e = ([type] 'ChatterboxEar')::new(); $at = 'tokenizer.encoder'; $layers = 0..5; $one = [float[][]]::new(6); $two = [float[][]]::new(6); $near = [float[][]]::new(6)
        $e.EnterOne = Read-ChatterboxMatrix $file "$at.conv1"; $e.EnterTwo = Read-ChatterboxMatrix $file "$at.conv2"
        foreach ($pair in @('Query', 'attn.query'), @('Key', 'attn.key'), @('Value', 'attn.value'), @('Join', 'attn.out'), @('Widen', 'mlp.0'), @('Narrow', 'mlp.2')) { $e.($pair[0]) = @($layers.ForEach({ Read-ChatterboxMatrix $file "$at.blocks.$_.$($pair[1])" })) }
        foreach ($l in $layers) {
            $one[$l] = Read-ChatterboxNorm $file "$at.blocks.$l.attn_ln"; $two[$l] = Read-ChatterboxNorm $file "$at.blocks.$l.mlp_ln"
            $w = Read-ChatterboxNumbers $file "$at.blocks.$l.attn.fsmn_block.weight"; $t = [float[]]::new($w.Length); for ($c = 0; $c -lt 1280; $c++) { for ($k = 0; $k -lt 31; $k++) { $t[1280 * $k + $c] = $w[31 * $c + $k] } }; $near[$l] = $t
        }
        $e.NormOne = $one; $e.NormTwo = $two; $e.Memory = $near; $e.Down = Read-ChatterboxMatrix $file 'tokenizer.quantizer._codebook.project_down'; $e.Filters = Read-ChatterboxNumbers $file 'tokenizer._mel_filters'
        $p = ([type] 'ChatterboxPrint')::new(); $at = 'speaker_encoder.head'
        $names = @('') + (1, 2).ForEach({ $l = $_; (0, 1).ForEach({ $b = $_; (1, 2).ForEach({ "layer$l.$b.$_" }) }) }) + 'out'
        $p.Plane = @(foreach ($n in $names) { & $plane ($n -eq '' ? "$at.conv1" : $n -eq 'out' ? "$at.conv2" : "$at.$($n.Substring(0, 9))conv$($n[-1])") })
        $norms = [float[][]]::new(10); for ($i = 0; $i -lt 10; $i++) { $n = $names[$i]; $norms[$i] = & $level ($n -eq '' ? "$at.bn1" : $n -eq 'out' ? "$at.bn2" : "$at.$($n.Substring(0, 9))bn$($n[-1])") }; $p.PlaneNorm = $norms
        $p.Past = @((1, 2).ForEach({ $matrix::Create((Read-ChatterboxNumbers $file "$at.layer$_.0.shortcut.0.weight"), [float[]]::new(0), 32, 1, $false) }))
        $past = [float[][]]::new(2); $past[0] = & $level "$at.layer1.0.shortcut.1"; $past[1] = & $level "$at.layer2.0.shortcut.1"; $p.PastNorm = $past
        $at = 'speaker_encoder.xvector'; $p.Enter = Read-ChatterboxMatrix $file "$at.tdnn.linear"; $p.EnterNorm = & $level "$at.tdnn.nonlinear.batchnorm"
        $p.Layers = @(foreach ($pair in @(1, 12), @(2, 24), @(3, 16)) { foreach ($n in 1..$pair[1]) { $of = "$at.block$($pair[0]).tdnnd$n"; $h = ([type] 'ChatterboxHearing')::new()
            $h.NormOne = & $level "$of.nonlinear1.batchnorm"; $h.Narrow = Read-ChatterboxMatrix $file "$of.linear1"; $h.NormTwo = & $level "$of.nonlinear2.batchnorm"
            $h.Local = Read-ChatterboxMatrix $file "$of.cam_layer.linear_local"; $h.AskOne = Read-ChatterboxMatrix $file "$of.cam_layer.linear1"; $h.AskTwo = Read-ChatterboxMatrix $file "$of.cam_layer.linear2"; $h } })
        $half = [float[][]]::new(3); foreach ($n in 1..3) { $half[$n - 1] = & $level "$at.transit$n.nonlinear.batchnorm" }; $p.HalfNorm = $half; $p.Half = @((1..3).ForEach({ Read-ChatterboxMatrix $file "$at.transit$_.linear" }))
        $p.LastNorm = & $level "$at.out_nonlinear.batchnorm"; $p.Out = Read-ChatterboxMatrix $file "$at.dense.linear"; $p.OutNorm = & $level "$at.dense.nonlinear.batchnorm"
        [pscustomobject]@{ Speaker = $s; Ear = $e; Print = $p }
    } finally { $file.Close() }
}

function Invoke-ChatterboxShares($Stage, [int] $Count) { $null = [Threading.Tasks.Parallel]::For(0, $Count, [Action[int]][Delegate]::CreateDelegate([Action[int]], $Stage, 'Share')) }
function Invoke-ChatterboxEar($Ear, [float[]] $Sound) {
    $Ear.Ready(([type] 'ChatterboxRecording')::EarMel($Sound, $Ear.Filters)); do { Invoke-ChatterboxShares $Ear $Ear.Shares() } while ($Ear.Next()); , $Ear.Tokens
}

# The voice of a recording. -Keep, for checks, leaves the steps between in .Steps.
function New-ChatterboxVoice($Maker, [string] $Recording, [switch] $Keep) {
    $sound = [type] 'ChatterboxRecording'; $rate = [int[]]::new(1); $steps = [ordered]@{}; $ear = $Maker.Ear; $ear.Keep = $Maker.Print.Keep = [bool]$Keep
    $x = $sound::Resample($sound::Read([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Recording).Path), $rate), $rate[0], 24000)
    if ($x.Length -le 5 * 24000) { throw 'The recording must be longer than 5 seconds.' }
    if ($Keep) { $steps.loaded24 = $x }
    # As loud as Chatterbox makes it: -27 LUFS.
    $gain = [Math]::Pow(10, (-27 - $sound::Loudness($x, 24000)) / 20); if ([double]::IsFinite($gain) -and $gain -gt 0) { $x = [float[]]$x.Clone(); for ($i = 0; $i -lt $x.Length; $i++) { $x[$i] = $x[$i] * $gain } }
    $low = $sound::Resample($x, 24000, 16000)
    # The mel stage's half: the first 10 seconds.
    $first = $x.Length -gt 240000 ? [float[]]$x[0..239999] : $x; $short = $sound::Shorten($first); $mel = $sound::VoiceMel($first)
    $own = Invoke-ChatterboxEar $ear $short; if ($Keep) { $steps['gen.token'] = $ear.Kept; $steps['gen.token.down'] = $ear.Eight; $steps['gen.token.audio16'] = $short; $steps['gen.token.mel'] = $sound::EarMel($short, $ear.Filters) }
    # Two frames of the mel for each token, so a rest of a frame or a token goes.
    $own = [int[]]$own[0..([Math]::Min($own.Length, [Math]::Floor($mel.Length / 160)) - 1)]
    $heard = $sound::PrintMel($short); $Maker.Print.Run($heard)
    # The text model's half: the first 15 seconds, and the speaker from all of it.
    $prompt = Invoke-ChatterboxEar $ear ($low.Length -gt 240000 ? [float[]]$low[0..239999] : $low); if ($prompt.Length -gt 375) { $prompt = [int[]]$prompt[0..374] }
    if ($Keep) { $steps['t3.token'] = $ear.Kept; $steps['t3.token.down'] = $ear.Eight }
    $ends = $sound::Trim($low); $part = [float[]]::new($ends[1] - $ends[0]); [Array]::Copy($low, $ends[0], $part, 0, $part.Length)
    $who = $Maker.Speaker; $who.Ready($sound::SpeakerMel($part)); Invoke-ChatterboxShares $who $who.Pieces; $who.End()
    if ($Keep) { $steps.audio24 = $first; $steps.audio16 = $low; $steps['speaker.trim'] = $ends; $steps['speaker.partials'] = $who.Heard; $steps['speaker.mel'] = $sound::SpeakerMel($part); $steps['speaker.partial_embeds'] = $who.Each; $steps['gen.print'] = $Maker.Print.Kept }
    [pscustomobject]@{ Speaker = $who.Answer; Prompt = $prompt; PromptTokens = $own; PromptMel = $mel; Print = $Maker.Print.Answer; Steps = $steps }
}

# The voice file: a safetensors file with five tensors, each row after row. Read-ChatterboxVoice opens it.
function Save-ChatterboxVoice($Voice, [string] $Path) {
    $tensors = @('t3.speaker_emb', '1,256', [float[]]$Voice.Speaker), @('t3.cond_prompt_speech_tokens', "1,$($Voice.Prompt.Length)", [long[]]$Voice.Prompt), @('gen.prompt_token', "1,$($Voice.PromptTokens.Length)", [long[]]$Voice.PromptTokens), @('gen.prompt_feat', "1,$($Voice.PromptMel.Length / 80),80", [float[]]$Voice.PromptMel), @('gen.embedding', '1,192', [float[]]$Voice.Print)
    $at = 0; $about = foreach ($one in $tensors) { $size = [Buffer]::ByteLength($one[2]); "`"$($one[0])`":{`"dtype`":`"$($one[2] -is [float[]] ? 'F32' : 'I64')`",`"shape`":[$($one[1])],`"data_offsets`":[$at,$($at + $size)]}"; $at += $size }
    $head = "{$($about -join ',')}"; $head = $head.PadRight(8 * [Math]::Ceiling($head.Length / 8)); $file = [IO.File]::Create($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    try { $file.Write([BitConverter]::GetBytes([long]$head.Length)); $file.Write([Text.Encoding]::ASCII.GetBytes($head)); foreach ($one in $tensors) { $bytes = [byte[]]::new([Buffer]::ByteLength($one[2])); [Buffer]::BlockCopy($one[2], 0, $bytes, 0, $bytes.Length); $file.Write($bytes) } } finally { $file.Dispose() }
}

if ($Recording) {
    $ErrorActionPreference = 'Stop'; if (!$Weights -or !$Out) { throw 'Name -Weights and -Out too.' }; if ([IO.Path]::GetExtension($Out) -ne '.safetensors') { throw 'A voice file ends in .safetensors.' }
    $made = New-ChatterboxVoice (Open-ChatterboxVoiceMaker (Resolve-Path "$PSScriptRoot/..").Path "$Weights/ve.safetensors" "$Weights/s3gen_meanflow.safetensors") $Recording; Save-ChatterboxVoice $made $Out
    [pscustomobject]@{ Voice = $Out; PromptTokens = $made.Prompt.Length; MelTokens = $made.PromptTokens.Length }
}
