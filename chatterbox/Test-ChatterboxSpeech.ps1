#requires -Version 7.7

<#
.SYNOPSIS
Checks the text model, the mel stage and the vocoder against numbers made once from the same weights, and the drafts against no drafts.
.DESCRIPTION
-Weights is the folder with Chatterbox Turbo's released files. -Reference is a folder with the numbers as .f32 and .i32 files, one after
another. The text model says the reference's tokens, and its scores and chances are compared at every step. The mel stage starts from the
reference's noise, and the vocoder from its mel. A match is in decibels: how far the difference is below the numbers.

Then the text model says a few lines twice, with the drafts and without. Every token must be the same. This needs no -Reference.
#>
param([Parameter(Mandatory)][string] $Weights, [string] $Reference, [string] $Voice = "$Weights/conds.pt", [int] $Threads = 0, [double] $Least = 90, [int] $Lines = 4)
$ErrorActionPreference = 'Stop'; $root = Split-Path $PSScriptRoot; . "$PSScriptRoot/Chatterbox.Speech.ps1"; Import-ChatterboxStages $root; if (!$Threads) { $Threads = Get-ChatterboxThreads }; $failed = 0; $clock = [Diagnostics.Stopwatch]::StartNew()
function Read-Numbers([string] $name, [type] $type = [float]) { $bytes = [IO.File]::ReadAllBytes("$Reference/$name"); $values = [Array]::CreateInstance($type, $bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $values, 0, $bytes.Length); , $values }
function Test-Match([string] $what, [float[]] $a, [string] $name, [double] $from = $Least) { $said = [Math]::Round(([type] 'ChatterboxMath')::Match($a, (Read-Numbers $name)), 1); $right = $said -ge $from; if (!$right) { $script:failed++ }; "$($right ? 'PASS' : 'FAIL') ${what}: $said dB" }

$writer = Open-ChatterboxTokens $root "$Weights/t3_turbo_v1.safetensors" $Threads; $model = $writer.Model
if ($Reference) {
    $forced = Read-Numbers tokens.i32 ([int]); $clock.Restart(); $null = Invoke-ChatterboxTokens $writer @{ Speaker = Read-Numbers speaker.f32; Prompt = Read-Numbers prompt.i32 ([int]) } (Read-Numbers text.i32 ([int])) -Forced $forced; $time = $clock.Elapsed.TotalSeconds
    Test-Match 'Text model, what it reads first' $model.Hidden hidden-first.f32
    Test-Match 'Text model, scores at every step' $model.AllLogits logits.f32
    Test-Match 'Text model, chances at every step' $model.AllChances chances.f32
    "     $($forced.Length) tokens in $([Math]::Round($time, 2)) s"
}
$person = Read-ChatterboxVoice $root $Voice; $words = Open-ChatterboxWords $root "$Weights/merges.txt"; $seed = 0
foreach ($line in @('The little bird flew home before the rain began.', 'No.', 'Oh, that is hilarious! [chuckle] Um anyway, we do have a new model in store.', 'When he had finished, the captain folded the letter twice, slid it into his coat, and said nothing for a long while.')[0..($Lines - 1)]) {
    $seed++; $text = ConvertTo-ChatterboxText $words $line; $ahead = $model.Ahead; $clock.Restart(); $with = Invoke-ChatterboxTokens $writer $person $text -Seed $seed; $quick = $clock.Elapsed.TotalSeconds
    $model.Ahead = 0; $clock.Restart(); $without = Invoke-ChatterboxTokens $writer $person $text -Seed $seed; $slow = $clock.Elapsed.TotalSeconds; $model.Ahead = $ahead
    $right = [Linq.Enumerable]::SequenceEqual[int]($with, $without); if (!$right) { $failed++ }; "$($right ? 'PASS' : 'FAIL') The same $($without.Length) tokens with drafts, in $([Math]::Round($quick, 2)) s, as without, in $([Math]::Round($slow, 2)) s"
}
$writer = $model = $null; [GC]::Collect()
if ($Reference) {
    $painter = Open-ChatterboxMel $root "$Weights/s3gen_meanflow.safetensors" $Threads; $painter.Keep = $true
    $who = @{ PromptTokens = Read-Numbers flow_prompt.i32 ([int]); PromptMel = Read-Numbers flow_feat.f32; Print = Read-Numbers flow_voice.f32 }; $said = Read-Numbers flow_tokens.i32 ([int])
    $clock.Restart(); $made = Invoke-ChatterboxMel $painter $who $said[0..($said.Length - 4)] -Noise (Read-Numbers noise.f32); $time = $clock.Elapsed.TotalSeconds
    Test-Match 'Mel stage, encoder' $painter.Encoded encoder.f32
    Test-Match 'Mel stage, first layer of the decoder' $painter.FirstBlock block.f32
    Test-Match 'Mel stage, first step' $painter.FirstStep step1.f32
    Test-Match 'Mel' $made mel-rows.f32
    "     $($made.Length / 4000) s of speech in $([Math]::Round($time, 2)) s"; $painter = $null
    $singer = Open-ChatterboxVocoder $root "$Weights/s3gen_meanflow.safetensors" $Threads; $clock.Restart(); $sound = Invoke-ChatterboxVocoder $singer (Read-Numbers mel-rows.f32); $time = $clock.Elapsed.TotalSeconds
    Test-Match 'Vocoder' $sound sound.f32
    "     $($sound.Length / 24000) s of speech in $([Math]::Round($time, 2)) s"
}
if ($failed) { throw "FAIL_CHATTERBOX_SPEECH $failed of the checks." }
