#requires -Version 7.7

<#
.SYNOPSIS
The parts of Chatterbox Turbo on a PC's processor: a voice from a recording, text to speech tokens, tokens to the mel, the mel to sound.
.DESCRIPTION
The arithmetic is in Kernels.ps1, VoiceStages.ps1, SpeechStages.ps1 and VocoderStages.ps1, which PSC compiles. This file fetches and reads
the weights, starts the threads and hands the numbers from one stage to the next. Chatterbox.ps1 is the command that uses it all.
.EXAMPLE
. ./chatterbox/Chatterbox.Speech.ps1
$voice = Read-ChatterboxVoice $PWD ./somebody.safetensors; $words = Open-ChatterboxWords $PWD "$weights/merges.txt"
$said = Invoke-ChatterboxTokens (Open-ChatterboxTokens $PWD "$weights/t3_turbo_v1.safetensors") $voice (ConvertTo-ChatterboxText $words 'Hello there.')
$mel = Invoke-ChatterboxMel (Open-ChatterboxMel $PWD "$weights/s3gen_meanflow.safetensors") $voice $said
$sound = Invoke-ChatterboxVocoder (Open-ChatterboxVocoder $PWD "$weights/s3gen_meanflow.safetensors") $mel
#>

# The arithmetic, compiled by PSC once for each version of it and of PSC, about a minute, and kept in build/. A package brings it compiled, and then PSC is not
# needed. Kernels.ps1 comes first, for the others are compiled on top of it; those are compiled side by side.
$script:ChatterboxParts = [ordered]@{
    Kernels = 'ChatterboxMath', 'ChatterboxMatrix', 'ChatterboxDraft', 'ChatterboxGate', 'ChatterboxLoad'
    SpeechStages = 'ChatterboxTokens', 'ChatterboxLayer', 'ChatterboxBlock', 'ChatterboxMel', 'ChatterboxWords'
    VocoderStages = 'ChatterboxVocoder', 'ChatterboxTube'
    VoiceStages = 'ChatterboxEar', 'ChatterboxFourier', 'ChatterboxRecording', 'ChatterboxHearing', 'ChatterboxPrint', 'ChatterboxSpeaker'
}
# Long methods are marked to be compiled in full at once, for they do most of their work the first time that they run, and the exponential to be
# compiled into the loops that call it. A method's row in the assembly's table starts with four bytes of address and two of these flags.
function Set-ChatterboxMarks([byte[]] $Image) {
    $file = [Reflection.PortableExecutable.PEReader]::new([IO.MemoryStream]::new([byte[]]$Image.Clone(), $false))
    try {
        $reader = [Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($file); $table = [Reflection.Metadata.Ecma335.TableIndex]::MethodDef; $of = [Reflection.Metadata.Ecma335.MetadataReaderExtensions]
        $row = $file.PEHeaders.MetadataStartOffset + $of::GetTableMetadataOffset($reader, $table); $size = $of::GetTableRowSize($reader, $table)
        foreach ($method in $reader.MethodDefinitions) {
            $one = $reader.GetMethodDefinition($method); $flag = $reader.GetString($one.Name) -ceq 'Power' ? 1 : $one.RelativeVirtualAddress -and [Reflection.Metadata.PEReaderExtensions]::GetMethodBody($file, $one.RelativeVirtualAddress).Size -ge 256 ? 2 : 0
            $Image[$row + 5] = $Image[$row + 5] -bor $flag; $row += $size
        }
    } finally { $file.Dispose() }; , $Image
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
                [IO.File]::WriteAllBytes($made, (Set-ChatterboxMarks ([IO.File]::ReadAllBytes($made))))
                try { Move-Item -LiteralPath $job.Making -Destination (Split-Path $files[$job.Name]) } catch { if (![IO.File]::Exists($files[$job.Name])) { throw } }
            }
        }
    }
    foreach ($name in $names) { $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $files[$name]).Path) }
}

# One thread for each core, 8 at most. The two halves of a core share its arithmetic, and all threads wait for the slowest.
function Get-ChatterboxThreads {
    if (!$script:ChatterboxThreads) {
        $cores = if ($IsWindows) { (Get-CimInstance Win32_Processor -Property NumberOfCores -ErrorAction Ignore | Measure-Object NumberOfCores -Sum).Sum }
        else { @(Get-ChildItem /sys/devices/system/cpu/cpu[0-9]*/topology/thread_siblings_list -ErrorAction Ignore | Get-Content | Sort-Object -Unique).Count }
        $script:ChatterboxThreads = [int][Math]::Clamp($cores ? $cores : [Environment]::ProcessorCount, 1, [Math]::Min(8, [Environment]::ProcessorCount))
    }
    $script:ChatterboxThreads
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
function Open-ChatterboxTokens([string] $Root, [string] $Weights, [int] $Threads = (Get-ChatterboxThreads), [int] $Ahead = 11) {
    Import-ChatterboxStages $Root; $file = Open-ChatterboxFile $Weights; $draft = @{ Draft = $Ahead -gt 0 }
    $m = ([type] 'ChatterboxTokens')::new(); $m.Threads = $Threads; $m.Ahead = $Ahead; $m.Doubt = 0.0005; $layers = 0..23
    $m.Query = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.attn.c_attn" -Turned @draft })); $m.Join = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.attn.c_proj" -Turned @draft }))
    $m.Widen = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.mlp.c_fc" -Turned @draft })); $m.Narrow = @($layers.ForEach({ Read-ChatterboxMatrix $file "tfmr.h.$_.mlp.c_proj" -Turned @draft }))
    $one = [float[][]]::new(24); $two = [float[][]]::new(24); foreach ($l in $layers) { $one[$l] = Read-ChatterboxNorm $file "tfmr.h.$l.ln_1"; $two[$l] = Read-ChatterboxNorm $file "tfmr.h.$l.ln_2" }
    $m.NormOne = $one; $m.NormTwo = $two; $m.NormEnd = Read-ChatterboxNorm $file 'tfmr.ln_f'
    $m.Voice = Read-ChatterboxMatrix $file 'cond_enc.spkr_enc'; $m.Head = Read-ChatterboxMatrix $file 'speech_head' @draft
    $m.SpeechTable = Read-ChatterboxNumbers $file 'speech_emb.weight'; $m.Places = Read-ChatterboxNumbers $file 'tfmr.wpe.weight'
    $m.Temperature = 0.8; $m.Top = 1000; $m.Mass = 0.95; $m.Penalty = 1.2
    $drafts = @(Complete-ChatterboxFile $file); if (!$drafts) { $drafts = [Array]::CreateInstance([type] 'ChatterboxDraft', 97) }
    $m.QueryDraft = $drafts[0..23]; $m.JoinDraft = $drafts[24..47]; $m.WidenDraft = $drafts[48..71]; $m.NarrowDraft = $drafts[72..95]; $m.HeadDraft = $drafts[96]
    [pscustomobject]@{ Model = $m; File = $file }
}

function Open-ChatterboxMel([string] $Root, [string] $Weights, [int] $Threads = (Get-ChatterboxThreads)) {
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
    try { [Threading.Tasks.Task]::WaitAll($tasks) } catch { throw $tasks.Where({ $_.IsFaulted }, 'First')[0].Exception.GetBaseException() }
}

# Speech tokens for text tokens, in a voice: Speaker (256 numbers) and Prompt (its own tokens). The same seed says the same.
function Invoke-ChatterboxTokens($Stage, $Voice, [int[]] $Text, [int] $Most = 1000, [int] $Seed = 17, [int[]] $Forced) {
    $m = $Stage.Model; $m.Speaker = $Voice.Speaker; $m.Prompt = $Voice.Prompt; $m.Text = $Text; $m.TextRows = Read-ChatterboxNumbers $Stage.File 'text_emb.weight' $Text
    $m.Forced = $Forced ? $Forced : $null; $m.Limit = $Most
    $random = [Random]::new($Seed); $draws = [float[]]::new($Most + $m.Ahead + 1); for ($i = 0; $i -lt $draws.Length; $i++) { $draws[$i] = $random.NextSingle() }; $m.Draws = $draws; Start-ChatterboxThreads $m; , [int[]]$m.Said[0..($m.Count - 1)]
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
function Open-ChatterboxVocoder([string] $Root, [string] $Weights, [int] $Threads = (Get-ChatterboxThreads)) {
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

# The largest value of each channel of each tensor over all that a vocoder with Measure said, by the names that the phone's program has for them.
function Get-ChatterboxTops($Stage) {
    $names = @('mel', 'h', 'pre') + (0..2).ForEach({ $s = $_; $tube = { param($name) foreach ($j in 0..2) { foreach ($one in 's1', 'c1', 's2', 'c2', 'x') { "$name.$j.$one" } } }
        @("down$s") + (& $tube "noise_res.$s") + "up$s", "in$s" + (0..2).ForEach({ & $tube "resblocks.$(3 * $s + $_)" }) + "two$s", "out$s" }) + 'post'
    $all = @{}; for ($n = 0; $n -lt $names.Count; $n++) {
        $wide = switch -Regex ($names[$n]) { '^mel$' { 80 } '^(h|post)$' { 18 } '^pre$' { 512 } '^resblocks\.(\d)' { 256 -shr [Math]::Floor([int]$Matches[1] / 3) } '^\w*?(\d)|^noise_res\.(\d)' { 256 -shr [int]($Matches[1] ? $Matches[1] : $Matches[2]) } }
        $top = [float[]]::new($wide); for ($t = 0; $t -lt $Stage.Threads; $t++) { $one = $Stage.Tops[$n * $Stage.Threads + $t]; for ($c = 0; $c -lt $wide; $c++) { $top[$c] = [Math]::Max($top[$c], $one[$c]) } }; $all[$names[$n]] = $top
    }; $all
}

# Whole numbers, kept as I32 or I64.
function Read-ChatterboxWhole($File, [string] $Name) {
    $tensor = Find-ChatterboxTensor $File $Name 'I64', 'I32'; $bytes = [byte[]]::new($tensor.Length); $stream = [IO.File]::OpenRead($File.Path); try { $stream.Position = $tensor.Start; $stream.ReadExactly($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    if ($tensor.Type -ceq 'I64') { $wide = [long[]]::new($tensor.Count); [Buffer]::BlockCopy($bytes, 0, $wide, 0, $bytes.Length); return , [int[]]$wide }
    $whole = [int[]]::new($tensor.Count); [Buffer]::BlockCopy($bytes, 0, $whole, 0, $bytes.Length); , $whole
}

# A voice: Chatterbox's own conds.pt, or a safetensors file with the same five tensors. README.md lists them.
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

# -Speaker is ve.safetensors, -Weights the file that the mel stage and the vocoder are in too.
function Open-ChatterboxVoiceMaker([string] $Root, [string] $Speaker, [string] $Weights) {
    Import-ChatterboxStages $Root; $matrix = [type] 'ChatterboxMatrix'
    $file = Open-ChatterboxFile $Speaker
    $s = ([type] 'ChatterboxSpeaker')::new()
    $s.Layers = @(foreach ($l in 0..2) {
        $in = Read-ChatterboxNumbers $file "lstm.weight_ih_l$l"; $back = Read-ChatterboxNumbers $file "lstm.weight_hh_l$l"; $wide = $in.Length / 1024; $both = [float[]]::new(1024 * ($wide + 256))
        for ($o = 0; $o -lt 1024; $o++) { [Array]::Copy($in, $o * $wide, $both, $o * ($wide + 256), $wide); [Array]::Copy($back, $o * 256, $both, $o * ($wide + 256) + $wide, 256) }
        $one = Read-ChatterboxNumbers $file "lstm.bias_ih_l$l"; $two = Read-ChatterboxNumbers $file "lstm.bias_hh_l$l"; for ($o = 0; $o -lt 1024; $o++) { $one[$o] += $two[$o] }
        $matrix::Create($both, $one, 1024, 1, $false) })
    $s.Out = Read-ChatterboxMatrix $file 'proj'; $null = Complete-ChatterboxFile $file
    $file = Open-ChatterboxFile $Weights
    # A norm whose mean and spread are fixed is a gain and an offset for each channel.
    $level = { param($name) $mean = Read-ChatterboxNumbers $file "$name.running_mean"; $spread = Read-ChatterboxNumbers $file "$name.running_var"; $n = $mean.Length; $made = [float[]]::new(2 * $n)
    $gain = $offset = $null; if ($file.Tensors.ContainsKey("$name.weight")) { $gain = Read-ChatterboxNumbers $file "$name.weight"; $offset = Read-ChatterboxNumbers $file "$name.bias" }
    for ($i = 0; $i -lt $n; $i++) { $g = ($gain ? $gain[$i] : 1.0) / [Math]::Sqrt([double]$spread[$i] + 1e-5); $made[$i] = $g; $made[$n + $i] = ($offset ? $offset[$i] : 0.0) - $mean[$i] * $g }; , $made }
    # Three bands by three frames, as three frames by three bands.
    $plane = { param($name) $w = Read-ChatterboxNumbers $file "$name.weight"; $t = [float[]]::new($w.Length); for ($i = 0; $i -lt $w.Length; $i += 9) { for ($k = 0; $k -lt 9; $k++) { $t[$i + 3 * ($k % 3) + [Math]::Floor($k / 3)] = $w[$i + $k] } }; $matrix::Create($t, [float[]]::new(0), 32, 9, $false) }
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
    $null = Complete-ChatterboxFile $file; [pscustomobject]@{ Speaker = $s; Ear = $e; Print = $p }
}

function Invoke-ChatterboxShares($Stage, [int] $Count) { $null = [Threading.Tasks.Parallel]::For(0, $Count, [Action[int]][Delegate]::CreateDelegate([Action[int]], $Stage, 'Share')) }
function Invoke-ChatterboxEar($Ear, [float[]] $Sound) {
    $Ear.Ready(([type] 'ChatterboxRecording')::EarMel($Sound, $Ear.Filters)); do { Invoke-ChatterboxShares $Ear $Ear.Shares() } while ($Ear.Next()); , $Ear.Tokens
}

# The voice of a recording. -Keep, for checks, leaves the steps between in .Steps.
function New-ChatterboxVoice($Maker, [string] $Recording, [switch] $Keep) {
    $sound = [type] 'ChatterboxRecording'; $rate = [int[]]::new(1); $steps = [ordered]@{}; $ear = $Maker.Ear; $ear.Keep = $Maker.Print.Keep = [bool]$Keep
    $x = $sound::Read([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Recording).Path), $rate)
    $x = $sound::Resample($x, $rate[0], 24000)
    if ($x.Length -le 5 * 24000) { throw "The recording must be longer than 5 seconds. This one is $([Math]::Round($x.Length / 24000, 1))." }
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

# Turbo's released files, by the version they were at on December 28, 2026. The weights are MIT on their page.
$script:ChatterboxSource = 'https://huggingface.co/ResembleAI/chatterbox-turbo/resolve/749d1c1a46eb10492095d68fbcf55691ccf137cd'
$script:ChatterboxFiles = [ordered]@{
    'merges.txt' = 456318, '1ce1664773c50f3e0cc8842619a93edc4624525b728b188a9e0be33b7726adc5'
    'conds.pt' = 169454, 'b1852099306fd6a7814eb9d0bd10186caba7249596cc23868f78a0eefbfa5033'
    've.safetensors' = 5695784, 'f0921cab452fa278bc25cd23ffd59d36f816d7dc5181dd1bef9751a7fb61f63c'
    's3gen_meanflow.safetensors' = 1064875036, 'd65cb687a2ed581ee6cc297e919ffefa63386944f42364ae13b78a594945514f'
    't3_turbo_v1.safetensors' = 1915480052, 'fcf1f8c1d651bb7e3acd69ee5be269b4ac10c02980b7708213d598bc9f7cdf87'
}
function Get-ChatterboxWeights([string] $Folder) {
    $null = [IO.Directory]::CreateDirectory($Folder); $said = $false
    foreach ($name in $script:ChatterboxFiles.Keys) {
        $size, $hash = $script:ChatterboxFiles[$name]; $path = Join-Path $Folder $name; $file = [IO.FileInfo]::new($path); if ($file.Exists -and $file.Length -eq $size) { continue }
        if ($file.Exists) { throw "$path is $($file.Length) bytes, not $size. Move it away and run this again." }
        if (!$said) { Write-Host "Fetching Chatterbox Turbo's weights into $Folder. This happens once: 3 GB in all."; $said = $true }
        Write-Host "  $name, $([Math]::Ceiling($size / 1e6)) MB"; Invoke-WebRequest -Uri "$script:ChatterboxSource/$name" -OutFile "$path.part" -Resume
        $came = (Get-FileHash -LiteralPath "$path.part").Hash; if ($came -ne $hash) { throw "$name came with SHA-256 $came, not $hash. Delete $path.part and run this again." }
        Move-Item -LiteralPath "$path.part" -Destination $path
    }
}

# Where the weights and the voices stay.
function Get-ChatterboxFolder { Join-Path ([Environment]::GetFolderPath('LocalApplicationData', 'Create')) 'PowerML' }
# The voice file of a recording, made if it isn't there yet. It is kept under the hash of the recording and of the code that made it.
function Get-ChatterboxVoiceFile([string] $Root, [string] $Weights, [string] $Recording) {
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes("$((Get-FileHash -LiteralPath $Recording).Hash) $((Get-FileHash -LiteralPath "$Root/chatterbox/VoiceStages.ps1").Hash)"))).Substring(0, 16)
    $path = Join-Path (Get-ChatterboxFolder) "chatterbox-voices/$([IO.Path]::GetFileNameWithoutExtension($Recording))-$key.safetensors"
    if (![IO.File]::Exists($path)) {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)); $made = New-ChatterboxVoice (Open-ChatterboxVoiceMaker $Root "$Weights/ve.safetensors" "$Weights/s3gen_meanflow.safetensors") $Recording
        Save-ChatterboxVoice $made "$path.$PID"; [IO.File]::Move("$path.$PID", $path, $true)
    }
    $path
}

# 24,000 samples a second, one channel, 16 bits.
function Save-ChatterboxSound([string] $Path, [float[]] $Sound) {
    $whole = [int16[]]::new($Sound.Length); for ($i = 0; $i -lt $whole.Length; $i++) { $whole[$i] = [Math]::Round(32767 * [Math]::Clamp($Sound[$i], -1, 1)) }
    $bytes = [byte[]]::new(2 * $whole.Length); [Buffer]::BlockCopy($whole, 0, $bytes, 0, $bytes.Length); $to = [IO.BinaryWriter]::new([IO.File]::Create($Path))
    try { $to.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $to.Write([int](36 + $bytes.Length)); $to.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $to.Write(16); $to.Write([int16]1); $to.Write([int16]1); $to.Write(24000); $to.Write(48000); $to.Write([int16]2); $to.Write([int16]16); $to.Write([Text.Encoding]::ASCII.GetBytes('data')); $to.Write($bytes.Length); $to.Write($bytes) } finally { $to.Dispose() }
}
