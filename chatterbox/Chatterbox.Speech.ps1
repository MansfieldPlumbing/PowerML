#requires -Version 7.7
<#
.SYNOPSIS
Chatterbox Turbo's two stages before the vocoder on a PC's processor: text to speech tokens, and speech tokens to the mel.
.DESCRIPTION
The arithmetic is in SpeechStages.ps1, which PSC compiles once for each version of it and of PSC. This file reads the weights,
with PSC's safetensors reader, and starts the threads. It is the plain form in 32-bit floating point that the phone's form is
checked against; it is not made to be quick.
.EXAMPLE
. ./chatterbox/Chatterbox.Speech.ps1
$tokens = Open-ChatterboxTokens $PWD ./t3_turbo_v1.safetensors
$said = Invoke-ChatterboxTokens $tokens $voice $text
$mel = Invoke-ChatterboxMel (Open-ChatterboxMel $PWD ./s3gen_meanflow.safetensors) $voice $said
#>
param()

# The arithmetic, compiled by PSC once for each version of it and of PSC, about a minute, and kept in build/. A package brings it compiled, and then PSC is not
# needed. Kernels.ps1 comes first, for the others are compiled on top of it; those are compiled side by side.
$script:ChatterboxParts = [ordered]@{
    Kernels = 'ChatterboxMath', 'ChatterboxMatrix', 'ChatterboxDraft', 'ChatterboxLoad'
    SpeechStages = 'ChatterboxTokens', 'ChatterboxLayer', 'ChatterboxBlock', 'ChatterboxMel', 'ChatterboxWords'
    VocoderStages = 'ChatterboxVocoder', 'ChatterboxTube'
    VoiceStages = 'ChatterboxEar', 'ChatterboxFourier', 'ChatterboxRecording', 'ChatterboxHearing', 'ChatterboxPrint', 'ChatterboxSpeaker'
}
function Import-ChatterboxStages([string] $Root) {
    if ('ChatterboxVocoder' -as [type]) { return }
    $names = @($script:ChatterboxParts.Keys); $files = @{}; foreach ($name in $names) { $files[$name] = "$Root/chatterbox/built/$name.dll" }
    if ($names.Where({ ![IO.File]::Exists($files[$_]) })) {
        . "$Root/src/hexagon/PowerML.Psc.ps1"; $psc = Get-PowerMLPsc $Root; $pwsh = (Get-Process -Id $PID).Path; $kernels = (Get-FileHash -LiteralPath "$Root/chatterbox/Kernels.ps1").Hash
        foreach ($name in $names) {
            $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes("$((Get-FileHash -LiteralPath "$Root/chatterbox/$name.ps1").Hash) $kernels $($psc.SHA256)"))).Substring(0, 16)
            $files[$name] = "$Root/build/chatterbox/$key/$name.dll"
        }
        $new = @($names.Where({ ![IO.File]::Exists($files[$_]) })); if ($new) { Write-Host "Compiling Chatterbox's arithmetic for this computer, $($new.Count) of $($names.Count) parts. This takes about two minutes and happens once." }
        $compile = { param($psc, $source, $dll, $under, [string[]] $classes)
            if ($under) { $null = [Reflection.Assembly]::LoadFrom($under) }
            & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $classes[0] -ClassNames $classes }
        # Long methods are marked to be compiled in full at once: they do most of their work the first time that they run.
        if ($new) { $mark = [Management.Automation.Language.Parser]::ParseFile("$Root/PowerML.ps1", [ref]$null, [ref]$null).Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Set-StudentKernelMarks' }, $true); . ([scriptblock]::Create($mark.Extent.Text)) }
        foreach ($round in @(, 'Kernels'), $names[1..3]) {
            # In a folder of its own first, so that a build that stops halfway leaves nothing half made behind.
            $jobs = foreach ($name in $round.Where({ $_ -in $new })) {
                $making = "$Root/build/chatterbox/$name.$PID"; $null = [IO.Directory]::CreateDirectory($making)
                $quoted = @($psc.Path, "$Root/chatterbox/$name.ps1", "$making/$name.dll", ($name -ceq 'Kernels' ? '' : $files.Kernels)).ForEach({ "'$($_.Replace("'", "''"))'" }) -join ' '
                $line = "`$ProgressPreference = 'SilentlyContinue'; & { $compile } $quoted '$($script:ChatterboxParts[$name] -join "','")'"
                @{ Name = $name; Making = $making; Process = Start-Process $pwsh -PassThru -NoNewWindow -RedirectStandardOutput "$making/said" -RedirectStandardError "$making/wrong" -ArgumentList '-NoProfile', '-OutputFormat', 'Text', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($line))) }
            }
            foreach ($job in $jobs) {
                $null = $job.Process.Handle; $job.Process.WaitForExit(); $made = "$($job.Making)/$($job.Name).dll"
                if (![IO.File]::Exists($made)) { throw "PSC could not compile $($job.Name): $(Get-Content -Raw "$($job.Making)/wrong") $(Get-Content -Raw "$($job.Making)/said")" }
                [IO.File]::WriteAllBytes($made, (Set-StudentKernelMarks ([IO.File]::ReadAllBytes($made))))
                try { Move-Item -LiteralPath $job.Making -Destination (Split-Path $files[$job.Name]) } catch { if (![IO.File]::Exists($files[$job.Name])) { throw } }
            }
        }
    }
    foreach ($name in $names) { $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $files[$name]).Path) }
}

# A safetensors file: eight bytes of length, that much text with each tensor's type, shape and place, then the numbers. Matrices are only noted when
# asked for, and Complete-ChatterboxFile then reads them all, on every thread.
function Open-ChatterboxFile([string] $Path) {
    $Path = (Resolve-Path -LiteralPath $Path).Path; $stream = [IO.File]::OpenRead($Path)
    try {
        $reader = [IO.BinaryReader]::new($stream); $size = $reader.ReadInt64(); if ($size -lt 2 -or $size -gt 100MB -or $size -gt $stream.Length - 8) { throw "$Path is not a safetensors file." }
        $header = [Text.Encoding]::UTF8.GetString($reader.ReadBytes([int]$size))
    } finally { $stream.Dispose() }
    $tensors = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($m in [regex]::Matches($header, '"(?<name>[^"]+)"\s*:\s*\{\s*"dtype"\s*:\s*"(?<type>\w+)"\s*,\s*"shape"\s*:\s*\[(?<shape>[\d,\s]*)\]\s*,\s*"data_offsets"\s*:\s*\[\s*(?<from>\d+)\s*,\s*(?<to>\d+)\s*\]')) {
        $sizes = [long[]]@($m.Groups['shape'].Value.Split(',', [StringSplitOptions]'RemoveEmptyEntries, TrimEntries')); $count = 1L; foreach ($n in $sizes) { $count *= $n }
        $from = [long]$m.Groups['from'].Value; $tensors[$m.Groups['name'].Value] = [pscustomobject]@{ Type = $m.Groups['type'].Value; Dimensions = $sizes; Count = $count; Start = 8 + $size + $from; Length = [long]$m.Groups['to'].Value - $from }
    }
    [pscustomobject]@{ Path = $Path; Tensors = $tensors; Waiting = [Collections.Generic.List[object]]::new() }
}
function Find-ChatterboxTensor($File, [string] $Name, [string[]] $Type = 'F32') {
    $tensor = $null; if (!$File.Tensors.TryGetValue($Name, [ref]$tensor)) { throw "$($File.Path) has no $Name." }
    if ($tensor.Type -cnotin $Type) { throw "$Name holds $($tensor.Type), and this reads only $($Type -join ' or ')." }; $tensor
}
# One tensor's numbers, or some of its rows; a matrix with its offsets; or a norm's gains and offsets.
function Read-ChatterboxNumbers($File, [string] $Name, [int[]] $Rows) {
    $tensor = Find-ChatterboxTensor $File $Name; $stream = [IO.File]::OpenRead($File.Path); $load = [type] 'ChatterboxLoad'
    try {
        if ($null -eq $Rows) { return , $load::Read($stream, $tensor.Start, [int]$tensor.Count) }
        $wide = [int]($tensor.Count / $tensor.Dimensions[0]); $all = [float[]]::new($wide * $Rows.Length); $at = 0
        foreach ($row in $Rows) { [Array]::Copy($load::Read($stream, $tensor.Start + 4L * $wide * $row, $wide), 0, $all, $at, $wide); $at += $wide }; , $all
    } finally { $stream.Dispose() }
}
function Read-ChatterboxMatrix($File, [string] $Name, [switch] $Turned, [switch] $Draft) {
    # A weight may be kept as a size and a direction for each row.
    $gain = 0L; $weight = "$Name.weight"; if ($File.Tensors.ContainsKey("$Name.parametrizations.weight.original1")) { $weight = "$Name.parametrizations.weight.original1"; $gain = (Find-ChatterboxTensor $File "$Name.parametrizations.weight.original0").Start }
    $tensor = Find-ChatterboxTensor $File $weight; $made = [int]$tensor.Dimensions[$Turned ? 1 : 0]
    $m = ([type] 'ChatterboxMatrix')::Room($made, [int]($tensor.Count / $made)); if ($File.Tensors.ContainsKey("$Name.bias")) { [Array]::Copy((Read-ChatterboxNumbers $File "$Name.bias"), $m.Bias, $made) }
    $File.Waiting.Add(@{ Tensor = $tensor; Matrix = $m; Taps = $tensor.Dimensions.Count -eq 3 ? [int]$tensor.Dimensions[2] : 1; Turned = [bool]$Turned; Gain = $gain; Draft = [bool]$Draft }); $m
}
function Read-ChatterboxNorm($File, [string] $Name) { , [float[]]((Read-ChatterboxNumbers $File "$Name.weight") + (Read-ChatterboxNumbers $File "$Name.bias")) }
# Read the matrices that are waiting. Gives the drafts of those that asked for one, in the same order.
function Complete-ChatterboxFile($File) {
    $all = $File.Waiting.ToArray(); $File.Waiting.Clear(); if (!$all) { return }; $load = ([type] 'ChatterboxLoad')::new(); $load.Path = $File.Path
    $load.Place = [long[]]$all.ForEach({ $_.Tensor.Start }); $load.Count = [int[]]$all.ForEach({ $_.Tensor.Count }); $load.To = @($all.ForEach({ $_.Matrix })); $load.Taps = [int[]]$all.ForEach({ $_.Taps }); $load.Turned = [bool[]]$all.ForEach({ $_.Turned })
    $load.Gains = [long[]]$all.ForEach({ $_.Gain }); $load.Draft = [bool[]]$all.ForEach({ $_.Draft }); $load.Drafts = [Array]::CreateInstance([type] 'ChatterboxDraft', $all.Length)
    $null = [Threading.Tasks.Parallel]::For(0, $all.Length, [Action[int]][Delegate]::CreateDelegate([Action[int]], $load, 'Go')); $load.Drafts.Where({ $null -ne $_ })
}

# The text model's words, from GPT-2's list of joins (merges.txt beside the weights). Turbo's tags come after GPT-2's own tokens, in this order.
$script:ChatterboxTags = @('<|endoftext|>') + @('angry', 'fear', 'surprised', 'whispering', 'advertisement', 'dramatic', 'narration', 'crying', 'happy', 'sarcastic', 'clear throat', 'sigh', 'shush', 'cough', 'groan', 'sniff', 'gasp', 'chuckle', 'laugh').ForEach({ "[$_]" })
function Open-ChatterboxWords([string] $Root, [string] $Joins, [string[]] $Tags = $script:ChatterboxTags) {
    Import-ChatterboxStages $Root; ([type] 'ChatterboxWords')::Create([IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Joins).Path), @($Tags))
}
function ConvertTo-ChatterboxText($Words, [string] $Text) { , $Words.Tokens(([type] 'ChatterboxWords')::Tidy($Text)) }

# -Ahead is how many tokens the 8-bit copy of the model drafts before the full weights check them; 0 leaves the copy out. It changes the time, never what is said.
function Open-ChatterboxTokens([string] $Root, [string] $Weights, [int] $Threads = [Math]::Min(8, [Environment]::ProcessorCount), [int] $Ahead = 11) {
    Import-ChatterboxStages $Root; $file = Open-ChatterboxFile $Weights; $draft = @{ Draft = $Ahead -gt 0 }
    $m = ([type] 'ChatterboxTokens')::new(); $m.Threads = $Threads; $m.Ahead = $Ahead; $layers = 0..23
    $m.Query = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.attn.c_attn" -Turned @draft })); $m.Join = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.attn.c_proj" -Turned @draft }))
    $m.Widen = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.mlp.c_fc" -Turned @draft })); $m.Narrow = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.mlp.c_proj" -Turned @draft }))
    $one = [float[][]]::new(24); $two = [float[][]]::new(24); foreach ($l in $layers) { $one[$l] = Read-ChatterboxNorm $file "tfmr.h.$l.ln_1"; $two[$l] = Read-ChatterboxNorm $file "tfmr.h.$l.ln_2" }
    $m.NormOne = $one; $m.NormTwo = $two; $m.NormEnd = Read-ChatterboxNorm $file 'tfmr.ln_f'
    $m.Voice = Read-ChatterboxMatrix $file 'cond_enc.spkr_enc'; $m.Head = Read-ChatterboxMatrix $file 'speech_head' @draft
    $m.SpeechTable = Read-ChatterboxNumbers $file 'speech_emb.weight'; $m.Places = Read-ChatterboxNumbers $file 'tfmr.wpe.weight'
    $m.Temperature = 0.8; $m.Top = 1000; $m.Mass = 0.95; $m.Penalty = 1.2
    $drafts = @(Complete-ChatterboxFile $file); if ($drafts) { $m.QueryDraft = $drafts[0..23]; $m.JoinDraft = $drafts[24..47]; $m.WidenDraft = $drafts[48..71]; $m.NarrowDraft = $drafts[72..95]; $m.HeadDraft = $drafts[96] }
    [pscustomobject]@{ Model = $m; File = $file }
}

function Open-ChatterboxMel([string] $Root, [string] $Weights, [int] $Threads = [Math]::Min(8, [Environment]::ProcessorCount)) {
    Import-ChatterboxStages $Root; $file = Open-ChatterboxFile $Weights
    $slow = { param($name) $l = ([type] 'ChatterboxLayer')::new()
        foreach ($pair in @('Q', 'self_attn.linear_q'), @('K', 'self_attn.linear_k'), @('V', 'self_attn.linear_v'), @('Place', 'self_attn.linear_pos'), @('Join', 'self_attn.linear_out'), @('Widen', 'feed_forward.w_1'), @('Narrow', 'feed_forward.w_2')) { $l.($pair[0]) = Read-ChatterboxMatrix $file "$name.$($pair[1])" }
        $l.BiasU = Read-ChatterboxNumbers $file "$name.self_attn.pos_bias_u"; $l.BiasV = Read-ChatterboxNumbers $file "$name.self_attn.pos_bias_v"; $l.NormOne = Read-ChatterboxNorm $file "$name.norm_mha"; $l.NormTwo = Read-ChatterboxNorm $file "$name.norm_ff"; $l }
    $quick = { param($name) $l = ([type] 'ChatterboxLayer')::new()
        foreach ($pair in @('Q', 'attn1.to_q'), @('K', 'attn1.to_k'), @('V', 'attn1.to_v'), @('Join', 'attn1.to_out.0'), @('Widen', 'ff.net.0.proj'), @('Narrow', 'ff.net.2')) { $l.($pair[0]) = Read-ChatterboxMatrix $file "$name.$($pair[1])" }
        $l.NormOne = Read-ChatterboxNorm $file "$name.norm1"; $l.NormTwo = Read-ChatterboxNorm $file "$name.norm3"; $l }
    $m = ([type] 'ChatterboxMel')::new(); $m.Threads = $Threads; $at = 'flow.encoder'
    $m.TokenTable = Read-ChatterboxNumbers $file 'flow.input_embedding.weight'; $m.Speaker = Read-ChatterboxMatrix $file 'flow.spk_embed_affine_layer'; $m.ToMel = Read-ChatterboxMatrix $file 'flow.encoder_proj'
    $m.EnterOne = Read-ChatterboxMatrix $file "$at.embed.out.0"; $m.EnterOneNorm = Read-ChatterboxNorm $file "$at.embed.out.1"; $m.EnterTwo = Read-ChatterboxMatrix $file "$at.up_embed.out.0"; $m.EnterTwoNorm = Read-ChatterboxNorm $file "$at.up_embed.out.1"
    $m.AheadOne = Read-ChatterboxMatrix $file "$at.pre_lookahead_layer.conv1"; $m.AheadTwo = Read-ChatterboxMatrix $file "$at.pre_lookahead_layer.conv2"; $m.Double = Read-ChatterboxMatrix $file "$at.up_layer.conv"; $m.EncoderNorm = Read-ChatterboxNorm $file "$at.after_norm"
    $m.Slow = @(foreach ($n in 0..5) { & $slow "$at.encoders.$n" }); $m.Fast = @(foreach ($n in 0..3) { & $slow "$at.up_encoders.$n" })
    $at = 'flow.decoder.estimator'; $m.TimeOne = Read-ChatterboxMatrix $file "$at.time_mlp.linear_1"; $m.TimeTwo = Read-ChatterboxMatrix $file "$at.time_mlp.linear_2"; $m.TimeMix = Read-ChatterboxMatrix $file "$at.time_embed_mixer"
    $m.Blocks = @(foreach ($name in @('down_blocks.0') + (0..11).ForEach({ "mid_blocks.$_" }) + 'up_blocks.0') { $b = ([type] 'ChatterboxBlock')::new(); $of = "$at.$name.0"
        $b.One = Read-ChatterboxMatrix $file "$of.block1.block.0"; $b.NormOne = Read-ChatterboxNorm $file "$of.block1.block.2"; $b.Two = Read-ChatterboxMatrix $file "$of.block2.block.0"; $b.NormTwo = Read-ChatterboxNorm $file "$of.block2.block.2"
        $b.Time = Read-ChatterboxMatrix $file "$of.mlp.1"; $b.Past = Read-ChatterboxMatrix $file "$of.res_conv"; $b.Layers = @(foreach ($n in 0..3) { & $quick "$at.$name.1.$n" }); $b })
    $m.DownEnd = Read-ChatterboxMatrix $file "$at.down_blocks.0.2"; $m.UpEnd = Read-ChatterboxMatrix $file "$at.up_blocks.0.2"
    $m.Final = Read-ChatterboxMatrix $file "$at.final_block.block.0"; $m.FinalNorm = Read-ChatterboxNorm $file "$at.final_block.block.2"; $m.Out = Read-ChatterboxMatrix $file "$at.final_proj"; $null = Complete-ChatterboxFile $file; $m
}

function Start-ChatterboxThreads($Stage) {
    $Stage.Ready(); $one = [Action[object]][Delegate]::CreateDelegate([Action[object]], $Stage, 'Enter')
    # Threads of their own: they wait for each other, so all must run at once.
    $tasks = [Threading.Tasks.Task[]]@(for ($n = 0; $n -lt $Stage.Threads; $n++) { [Threading.Tasks.Task]::Factory.StartNew($one, [object]$n, [Threading.CancellationToken]::None, [Threading.Tasks.TaskCreationOptions]::LongRunning, [Threading.Tasks.TaskScheduler]::Default) })
    # A thread that fails would leave the others waiting for it: let them go, and say what it was.
    $left = [Collections.Generic.List[Threading.Tasks.Task]]::new($tasks)
    while ($left.Count) { $done = $left[[Threading.Tasks.Task]::WaitAny($left.ToArray())]; if ($done.IsFaulted) { try { $Stage.Gate.RemoveParticipants([Math]::Max(1, $Stage.Gate.ParticipantsRemaining)) } catch { }; throw $done.Exception.GetBaseException() }; $null = $left.Remove($done) }
}

# Speech tokens for text tokens, in a voice: Speaker (256 numbers) and Prompt (its own tokens). The same seed says the same.
function Invoke-ChatterboxTokens($Stage, $Voice, [int[]] $Text, [int] $Most = 1000, [int] $Seed = 17, [int[]] $Forced) {
    $m = $Stage.Model; $m.Speaker = $Voice.Speaker; $m.Prompt = $Voice.Prompt; $m.Text = $Text; $m.TextRows = Read-ChatterboxNumbers $Stage.File 'text_emb.weight' $Text
    $m.Forced = $Forced ? $Forced : $null; $m.Seed = $Seed; $m.Limit = $Most; Start-ChatterboxThreads $m; , [int[]]$m.Said[0..($m.Count - 1)]
}

# The mel, frames by 80 bands, for speech tokens in a voice: PromptTokens, PromptMel (frames by 80) and Print (192 numbers).
# Three tokens of silence go behind, as Chatterbox does it, and what is not speech is left out.
function Invoke-ChatterboxMel($Stage, $Voice, [int[]] $Tokens, [int] $Seed = 17, [float[]] $Noise) {
    $Stage.PromptTokens = $Voice.PromptTokens; $Stage.PromptMel = $Voice.PromptMel; $Stage.Voice = $Voice.Print
    $Stage.Tokens = [int[]](@($Tokens.Where({ $_ -lt 6561 })) + 4299, 4299, 4299); $count = 160 * ($Stage.PromptTokens.Length + $Stage.Tokens.Length)
    if (!$Noise) { $random = [Random]::new($Seed); $Noise = [float[]]::new($count); for ($i = 0; $i -lt $count; $i++) { $Noise[$i] = [Math]::Sqrt(-2 * [Math]::Log(1 - $random.NextDouble())) * [Math]::Cos(2 * [Math]::PI * $random.NextDouble()) } }
    $Stage.Noise = $Noise; Start-ChatterboxThreads $Stage; , $Stage.Mel
}

# The vocoder: a mel, frames by 80 bands, to sound at 24,000 samples a second.
function Open-ChatterboxVocoder([string] $Root, [string] $Weights, [int] $Threads = [Math]::Min(8, [Environment]::ProcessorCount)) {
    Import-ChatterboxStages $Root; $file = Open-ChatterboxFile $Weights; $at = 'mel2wav'; $v = ([type] 'ChatterboxVocoder')::new(); $v.Threads = $Threads
    $tube = { param($name) $t = ([type] 'ChatterboxTube')::new(); $t.Taps = [int](Find-ChatterboxTensor $file "$name.convs1.0.parametrizations.weight.original1").Dimensions[2]
        foreach ($pair in @('One', '1'), @('Two', '2')) {
            $t.($pair[0]) = @((0..2).ForEach({ Read-ChatterboxMatrix $file "$name.convs$($pair[1]).$_" })); $rates = [float[][]]::new(3); $turns = [float[][]]::new(3)
            foreach ($s in 0..2) { $rates[$s] = Read-ChatterboxNumbers $file "$name.activations$($pair[1]).$s.alpha"; $turns[$s] = [float[]]$rates[$s].ForEach({ 1 / $_ }) }; $t."Rate$($pair[0])" = $rates; $t."Turn$($pair[0])" = $turns
        }; $t }
    $v.Pitch = @((0, 2, 4, 6, 8).ForEach({ Read-ChatterboxMatrix $file "$at.f0_predictor.condnet.$_" })); $v.PitchEnd = Read-ChatterboxNorm $file "$at.f0_predictor.classifier"; $v.Mix = Read-ChatterboxNorm $file "$at.m_source.l_linear"
    $v.Front = Read-ChatterboxMatrix $file "$at.conv_pre"; $v.Leave = Read-ChatterboxMatrix $file "$at.conv_post"; $v.Down = @((0..2).ForEach({ Read-ChatterboxMatrix $file "$at.source_downs.$_" }))
    $v.DownTubes = @((0..2).ForEach({ & $tube "$at.source_resblocks.$_" })); $v.Tubes = @((0..8).ForEach({ & $tube "$at.resblocks.$_" })); $null = Complete-ChatterboxFile $file
    $v.Taps = 16, 11, 7; $up = [Array]::CreateInstance([Array]::CreateInstance([type] 'ChatterboxMatrix', 0).GetType(), 3)
    foreach ($s in 0..2) {
        $of = "$at.ups.$s"; $sizes = (Find-ChatterboxTensor $file "$of.parametrizations.weight.original1").Dimensions; $weight = Read-ChatterboxNumbers $file "$of.parametrizations.weight.original1"
        ([type] 'ChatterboxLoad')::Size($weight, [int]$sizes[0], (Read-ChatterboxNumbers $file "$of.parametrizations.weight.original0"), 0)
        $up[$s] = ([type] 'ChatterboxVocoder')::Rise($weight, (Read-ChatterboxNumbers $file "$of.bias"), [int]$sizes[0], [int]$sizes[1], [int]$sizes[2], (8, 5, 3)[$s])
    }
    $v.Up = $up; $v
}
function Invoke-ChatterboxVocoder($Stage, [float[]] $Mel, [int] $Seed = 17, [float[]] $Pitch, [float[]] $Uniform, [float[]] $Normal) {
    $Stage.Mel = $Mel; $Stage.Hertz = $Pitch ? $Pitch : $null; if ($Normal) { $Stage.Start = $Uniform; $Stage.Noise = $Normal } else { $Stage.Roll($Seed, 6 * $Mel.Length) }
    Start-ChatterboxThreads $Stage; , $Stage.Sound
}

# Whole numbers, kept as I32 or I64.
function Read-ChatterboxWhole($File, [string] $Name) {
    $tensor = Find-ChatterboxTensor $File $Name 'I64', 'I32'; $bytes = [byte[]]::new($tensor.Length); $stream = [IO.File]::OpenRead($File.Path); try { $stream.Position = $tensor.Start; $stream.ReadExactly($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    if ($tensor.Type -ceq 'I64') { $wide = [long[]]::new($tensor.Count); [Buffer]::BlockCopy($bytes, 0, $wide, 0, $bytes.Length); return , [int[]]$wide }
    $whole = [int[]]::new($tensor.Count); [Buffer]::BlockCopy($bytes, 0, $whole, 0, $bytes.Length); , $whole
}

# A voice: Chatterbox's own conds.pt, or a safetensors file with the same five tensors. Invoke-ChatterboxSpeech.ps1 lists them.
function Read-ChatterboxVoice([string] $Root, [string] $Path) {
    Import-ChatterboxStages $Root; $Path = (Resolve-Path -LiteralPath $Path).Path; $names = 't3.speaker_emb', 't3.cond_prompt_speech_tokens', 'gen.prompt_token', 'gen.prompt_feat', 'gen.embedding'; $all = @{}
    if ([IO.Path]::GetExtension($Path) -eq '.safetensors') {
        $file = Open-ChatterboxFile $Path; foreach ($name in $names) { $all[$name] = if ($name.Contains('token')) { Read-ChatterboxWhole $file $name } else { Read-ChatterboxNumbers $file $name } }
    }
    else {
        $torch = & ([scriptblock]::Create([IO.File]::ReadAllText("$Root/src/runspace/Torch.Checkpoint.psm1"))); $file = & $torch.Read $Path
        foreach ($name in $names) {
            $tensor = $file.Tensors[$name]; if (!$tensor) { throw "The voice has no $name." }; $bytes = & $torch.Bytes $file $name
            $all[$name] = switch -CaseSensitive ($tensor.DType) {
                'float32' { $v = [float[]]::new($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $v, 0, $bytes.Length); , $v }
                'int64' { $v = [long[]]::new($bytes.Length / 8); [Buffer]::BlockCopy($bytes, 0, $v, 0, $bytes.Length); , [float[]]$v }
                default { throw "$name holds $($tensor.DType), which this does not read." }
            }
            # Torch may keep a turned tensor as it was before turning; its strides say how to walk it. conds.pt has the mel that way.
            [long[]] $sizes = $tensor.Shape; [long[]] $steps = $tensor.Stride; $next = 1; $plain = $true
            for ($d = $sizes.Length - 1; $d -ge 0; $d--) { if ($sizes[$d] -gt 1 -and $steps[$d] -ne $next) { $plain = $false }; $next *= $sizes[$d] }
            if (!$plain) {
                if ($sizes.Length -ne 3 -or $sizes[0] -ne 1) { throw "$name is turned in a way this does not read." }
                $from = $all[$name]; $to = [float[]]::new($from.Length); $at = 0
                for ($r = 0; $r -lt $sizes[1]; $r++) { for ($c = 0; $c -lt $sizes[2]; $c++) { $to[$at++] = $from[$r * $steps[1] + $c * $steps[2]] } }
                $all[$name] = $to
            }
        }
    }
    $voice = @{ Speaker = $all['t3.speaker_emb']; Prompt = [int[]]$all['t3.cond_prompt_speech_tokens']; PromptTokens = [int[]]$all['gen.prompt_token']; PromptMel = $all['gen.prompt_feat']; Print = $all['gen.embedding'] }
    if ($voice.Speaker.Length -ne 256 -or $voice.Print.Length -ne 192 -or $voice.PromptMel.Length -ne 160 * $voice.PromptTokens.Length) { throw "This is not a voice: $($voice.Speaker.Length) and $($voice.Print.Length) numbers for the speaker, $($voice.PromptMel.Length / 80) frames for $($voice.PromptTokens.Length) tokens." }
    foreach ($token in $voice.Prompt + $voice.PromptTokens) { if ($token -lt 0 -or $token -gt 6560) { throw "The voice has a speech token of $token." } }
    $voice
}

# Text in parts of whole sentences, up to so many letters each: the text model says at most 40 seconds at once. A longer sentence is parted at a comma or a space.
function Split-ChatterboxText([string] $Text, [int] $Letters = 300) {
    $parts = [Collections.Generic.List[string]]::new(); $rest = $Text.Trim()
    while ($rest.Length -gt $Letters) {
        $cut = $rest.LastIndexOfAny([char[]]".!?`n", $Letters - 1); while ($cut -gt 0 -and $cut + 1 -lt $rest.Length -and ![char]::IsWhiteSpace($rest[$cut + 1]) -and $rest[$cut] -ne "`n") { $cut = $rest.LastIndexOfAny([char[]]".!?`n", $cut - 1) }
        if ($cut -le 0) { $cut = $rest.LastIndexOfAny([char[]]',;:', $Letters - 1) }; if ($cut -le 0) { $cut = $rest.LastIndexOf(' ', $Letters - 1) }; if ($cut -le 0) { $cut = $Letters - 1 }
        $parts.Add($rest.Substring(0, $cut + 1).Trim()); $rest = $rest.Substring($cut + 1).Trim()
    }
    if ($rest) { $parts.Add($rest) }; $parts.Where({ $_ })
}
