#requires -Version 7.7
<#
.SYNOPSIS
Checks voices made from recordings against an answer key that Chatterbox's own code left once. No Python runs here.
.DESCRIPTION
-Clips is a folder of recordings, -Reference one with <clip>.safetensors for each: the fields of Chatterbox's voice under voice.*
and what came out of every stage. The fields must match: every token, and the numbers to -Least decibels. -Stages also shows the
stages between, which say where a fault begins. Each voice is saved and read back before it is compared. -Weights is the folder with Turbo's weights. -Out keeps the voice files.
#>
param([Parameter(Mandatory)][string] $Clips, [Parameter(Mandatory)][string] $Reference, [Parameter(Mandatory)][string] $Weights, [string] $Filter = '*.wav', [string] $Out, [double] $Least = 60, [switch] $Stages)
$ErrorActionPreference = 'Stop'; $root = (Resolve-Path "$PSScriptRoot/..").Path; . "$PSScriptRoot/Chatterbox.Voice.ps1" -Weights $Weights -Out $Out   # its own parameters would empty these two
$clock = [Diagnostics.Stopwatch]::StartNew(); $maker = Open-ChatterboxVoiceMaker $root "$Weights/ve.safetensors" "$Weights/s3gen_meanflow.safetensors"; "Opened in $([Math]::Round($clock.Elapsed.TotalSeconds, 1)) s"
$match = { param($a, $b) if ($a.Length -ne $b.Length) { return "$($a.Length) numbers for $($b.Length)" }; [Math]::Round(([type] 'ChatterboxMath')::Match($a, $b), 1) }
$whole = { param($name) $t = $key.Find($name); $b = [byte[]][IO.File]::ReadAllBytes($keyPath)[$t.Start..($t.Start + $t.Length - 1)]; $v = [long[]]::new($b.Length / 8); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , [int[]]$v }
$turned = { param($name) $t = $key.Find($name); $x = Read-ChatterboxNumbers $key $name; $c = [int]$t.Dimensions[1]; $n = [int]$t.Dimensions[2]; $y = [float[]]::new($x.Length); for ($i = 0; $i -lt $c; $i++) { for ($j = 0; $j -lt $n; $j++) { $y[$j * $c + $i] = $x[$i * $n + $j] } }; , $y }
$failed = 0
foreach ($clip in Get-ChildItem -LiteralPath $Clips -Filter $Filter | Sort-Object Name) {
    $keyPath = (Resolve-Path -LiteralPath "$Reference/$($clip.BaseName).safetensors").Path; $key = ([type] 'Safetensors')::Open($keyPath)
    try {
        $clock.Restart(); $voice = New-ChatterboxVoice $maker $clip.FullName -Keep:$Stages; $time = [Math]::Round($clock.Elapsed.TotalSeconds, 1)
        $file = $Out ? "$Out/$($clip.BaseName).safetensors" : [IO.Path]::Combine([IO.Path]::GetTempPath(), "$([guid]::NewGuid()).safetensors"); Save-ChatterboxVoice $voice $file; $again = Read-ChatterboxVoice $root $file; if (!$Out) { [IO.File]::Delete($file) }
        $row = [ordered]@{ Clip = $clip.BaseName; Seconds = $time }; $right = $true
        foreach ($one in @('speaker_emb', 't3.speaker_emb', 'Speaker'), @('prompt_feat', 'gen.prompt_feat', 'PromptMel'), @('embedding', 'gen.embedding', 'Print')) { $said = & $match $again.($one[2]) (Read-ChatterboxNumbers $key "voice.$($one[1])"); $row[$one[0]] = "$said dB"; if ($said -is [string] -or $said -lt $Least) { $right = $false } }
        foreach ($one in @('cond_prompt_speech_tokens', 't3.cond_prompt_speech_tokens', 'Prompt'), @('prompt_token', 'gen.prompt_token', 'PromptTokens')) { $a = $again.($one[2]); $b = & $whole "voice.$($one[1])"; $same = 0; for ($i = 0; $i -lt [Math]::Min($a.Length, $b.Length); $i++) { if ($a[$i] -eq $b[$i]) { $same++ } }; $row[$one[0]] = "$same of $($b.Length)"; if ($same -ne $b.Length -or $a.Length -ne $b.Length) { $right = $false } }
        if (!$right) { $failed++ }; $row.Result = $right ? 'PASS' : 'FAIL'; [pscustomobject]$row | Format-List | Out-String | ForEach-Object Trim; ''
        if ($Stages) {
            $s = $voice.Steps
            foreach ($name in 'loaded24', 'audio24', 'audio16', 'gen.token.audio16', 'speaker.mel') { "  ${name}: $(& $match $s[$name] (Read-ChatterboxNumbers $key $name)) dB" }
            # Chatterbox takes many pieces in two goes, and the key has the second.
            $b = Read-ChatterboxNumbers $key 'speaker.partial_embeds'; $a = $s['speaker.partial_embeds']; "  speaker.partial_embeds: $(& $match $a[($a.Length - $b.Length)..($a.Length - 1)] $b) dB"
            "  speaker.trim: $($s['speaker.trim'] -join '-') for $((& $whole 'speaker.trim') -join '-')"
            "  gen.token.mel: $(& $match $s['gen.token.mel'] (& $turned 'gen.token.mel')) dB"
            foreach ($half in 'gen', 't3') { "  $half.token.block0-5: $((0..5).ForEach({ & $match $s["$half.token"][$_] (Read-ChatterboxNumbers $key "$half.token.block$_") }) -join ', ') dB" }
            $n = 0; "  gen.print: $('head', 'tdnn', 'transit1', 'transit2', 'transit3', 'stats' | ForEach-Object { "$_ $(& $match $s['gen.print'][$n] ($_ -eq 'stats' ? (Read-ChatterboxNumbers $key 'gen.print.stats') : (& $turned "gen.print.$_")))"; $n++ } | Join-String -Separator ', ') dB"; ''
        }
    } finally { $key.Close() }
}
if ($failed) { throw "FAIL_CHATTERBOX_VOICE $failed of the clips." }
