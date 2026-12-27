#requires -Version 7.7
<#
.SYNOPSIS
Checks the text model and the mel stage against numbers that Chatterbox's own code made from the same weights.
.DESCRIPTION
-Reference is a folder with t3.safetensors and s3gen.safetensors, or -Tokens and -Mel name them, and the numbers as .f32 and .i32
files. The text model says the reference's tokens one at a time, the way it speaks, and its scores and chances are compared at every
step. The mel stage starts from the reference's noise. Reports the match in decibels: how far the difference is below the numbers.
#>
param([Parameter(Mandatory)][string] $Reference, [string] $Tokens = "$Reference/t3.safetensors", [string] $Mel = "$Reference/s3gen.safetensors", [ValidateSet('Both', 'Tokens', 'Mel')][string] $Stage = 'Both', [int] $Threads = [Math]::Min(8, [Environment]::ProcessorCount), [double] $Least = 90)
$ErrorActionPreference = 'Stop'; $root = (Resolve-Path "$PSScriptRoot/..").Path; . "$PSScriptRoot/Chatterbox.Speech.ps1"
$Reference = (Resolve-Path -LiteralPath $Reference).Path
function Read-Numbers([string] $name, [type] $type = [float]) { $bytes = [IO.File]::ReadAllBytes("$Reference/$name"); $values = [Array]::CreateInstance($type, $bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $values, 0, $bytes.Length); , $values }
Import-ChatterboxStages $root
$failed = 0
function Test-Match([string] $what, [float[]] $a, [string] $name) { $said = [Math]::Round(([type] 'ChatterboxMath')::Match($a, (Read-Numbers $name)), 1); $right = $said -ge $Least; if (!$right) { $script:failed++ }; "$($right ? 'PASS' : 'FAIL') ${what}: $said dB" }
if ($Stage -ne 'Mel') {
    $model = Open-ChatterboxTokens $root $Tokens $Threads
    $model.Speaker = Read-Numbers speaker.f32; $model.Prompt = Read-Numbers prompt.i32 ([int]); $model.Text = Read-Numbers text.i32 ([int]); $model.Forced = Read-Numbers tokens.i32 ([int]); $model.Draws = [float[]]::new(0)
    $clock = [Diagnostics.Stopwatch]::StartNew(); Start-ChatterboxThreads $model Tokens; $clock.Stop()
    Test-Match 'Text model, what it reads first' $model.Hidden[0..(1024 * ($model.Prompt.Length + $model.Text.Length + 2) - 1)] hidden-first.f32
    Test-Match 'Text model, scores at every step' $model.AllLogits logits.f32
    Test-Match 'Text model, chances at every step' $model.AllChances chances.f32
    "$($model.Forced.Length) tokens in $([Math]::Round($clock.Elapsed.TotalSeconds, 2)) s"
    $model = $null; [GC]::Collect()
}
if ($Stage -ne 'Tokens') {
    $model = Open-ChatterboxMel $root $Mel $Threads; $model.Keep = $true; $frames = 0
    $voice = @{ PromptTokens = Read-Numbers flow_prompt.i32 ([int]); PromptMel = Read-Numbers flow_feat.f32; Print = Read-Numbers flow_voice.f32 }; $said = Read-Numbers flow_tokens.i32 ([int])
    $clock = [Diagnostics.Stopwatch]::StartNew(); $made = Invoke-ChatterboxMel $model $voice $said[0..($said.Length - 4)] -Noise (Read-Numbers noise.f32); $clock.Stop()
    Test-Match 'Mel stage, encoder' $model.Encoded encoder.f32
    Test-Match 'Mel stage, first layer of the decoder' $model.FirstBlock block.f32
    Test-Match 'Mel stage, first step' $model.FirstStep step1.f32
    Test-Match 'Mel' $made mel-rows.f32
    "$($made.Length / 4000) s of speech in $([Math]::Round($clock.Elapsed.TotalSeconds, 2)) s"
}
if ($failed) { throw "FAIL_CHATTERBOX_SPEECH $failed of the checks." }
