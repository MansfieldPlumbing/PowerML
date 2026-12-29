#requires -Version 7.7
<#
.SYNOPSIS
Qwen3.5-4B on a PC's processor: text in, text out. Typed PowerShell, compiled by PSC. Text only.
.DESCRIPTION
The arithmetic is in Layers.ps1, which PSC compiles once for each version of it and of PSC. This file fetches and reads the
weights, starts the threads and holds the conversation.

The weights are packed as they are read: 8 bits at most for a matrix, plain rounding, and one step size for each output: its largest
weight over the largest whole number. Nothing is fitted. Open-Qwen -Carry hands what rounding leaves over to the row's next weight;
that measured about twice as far from the original at 8, 6 and 4 bits, so it is off. -Bits gives a piece its own size, by the end of its name, for example
@{ 'mlp.down_proj' = 6; 'layers.3.mlp.down_proj' = 8 }. The longest name that fits wins. 16 takes the released weights as they
are, which is the answer key that the arithmetic is checked against, not a way to run the model.
.EXAMPLE
./qwen/Qwen.ps1 -Weights ../qwen3.5-4b -Fetch -Prompt 'Why is the sky blue?'
.EXAMPLE
./qwen/Qwen.ps1 -Weights ../qwen3.5-4b -Fetch -Sweep
.EXAMPLE
. ./qwen/Qwen.ps1
$qwen = Open-Qwen ../qwen3.5-4b
Write-Qwen $qwen 'The capital of France is' -Most 20 -Plain
#>
param(
    [string] $Weights,           # the folder with the released files
    [string] $Prompt,
    [int] $Most = 200,           # tokens to write at most
    [hashtable] $Bits = @{},
    [switch] $Fetch,             # download what the folder lacks, 9.3 GB, and check it
    [switch] $Think,             # let it think before it answers
    [switch] $Sweep,             # find how few bits each matrix can take: hours, resumes where it stopped, pushes its results
    [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount)
)
$ErrorActionPreference = 'Stop'
$script:QwenRoot = Split-Path $PSScriptRoot
$script:QwenSource = 'https://huggingface.co/Qwen/Qwen3.5-4B/resolve/851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a'   # Apache 2.0
$script:QwenFiles = [ordered]@{
    'merges.txt' = 'a9d356d7bdf1ef4949e3e748e95b8e10ad9d4e2e838eddc38a0a7b6b94d1db8d'
    'model.safetensors-00001-of-00002.safetensors' = '26a93f066e1916adb13453dae5a0c707c0fbc71299ed98779571a907b8e74c61'
    'model.safetensors-00002-of-00002.safetensors' = 'cb544bd9bfae93dc59b0f22b292f5933573854a7f9b97835c67060d7d910e188'
}
$script:QwenSigns = '<|endoftext|>', '<|im_start|>', '<|im_end|>', '<|object_ref_start|>', '<|object_ref_end|>', '<|box_start|>', '<|box_end|>', '<|quad_start|>', '<|quad_end|>', '<|vision_start|>', '<|vision_end|>', '<|vision_pad|>', '<|image_pad|>', '<|video_pad|>', '<tool_call>', '</tool_call>', '<|fim_prefix|>', '<|fim_middle|>', '<|fim_suffix|>', '<|fim_pad|>', '<|repo_name|>', '<|file_sep|>', '<tool_response>', '</tool_response>', '<think>', '</think>'
# Tokens that no join makes. The other 247,843 follow from merges.txt.
$script:QwenUnmade = [int[]](104328, 105115, 106972, 107151, 107517, 108918, 109160, 111843, 113776, 115364, 116769, 123771, 124398, 124601, 128702, 129358, 130162, 130381, 134096, 136382, 136706, 137091, 137800, 138563, 140301, 141782, 142767, 143243, 145263, 146698, 146914, 147904, 147906, 152554, 153440, 155791, 156130, 157513, 158151, 159782, 162453, 162454, 162854, 163499, 164067, 164284, 164333, 164876, 165283, 166024, 166186, 166587, 167460, 167525, 168096, 168665, 170088, 170315, 172420, 172760, 173559, 174087, 175399, 176078, 176180, 176336, 177046, 177528, 177548, 178519, 179115, 179968, 180319, 180844, 181173, 181237, 181311, 181536, 181811, 181907, 182054, 182449, 182730, 182875, 183000, 183972, 184649, 184693, 184773, 184961, 185452, 186864, 187073, 187438, 188013, 188986, 191714, 192299, 192584, 192732, 192740, 193028, 193162, 195538, 195549, 196502, 196741, 198057, 198962, 199111, 200380, 200407, 200775, 202857, 204204, 204256, 204621, 204656, 204861, 204864, 206765, 207238, 207396, 208513, 208859, 208897, 209344, 209891, 210018, 210362, 210731, 211819, 212945, 214542, 214728, 214963, 215484, 216066, 216289, 216341, 216820, 216972, 217251, 217903, 218141, 220518, 220735, 221461, 221674, 221935, 223387, 223681, 223718, 223934, 223988, 223989, 224224, 224225, 224226, 224227, 225088, 225899, 226330, 226801, 226977, 228239, 228776, 228842, 228977, 229074, 229310, 229362, 229503, 229601, 229883, 230068, 230366, 231549, 232048, 232181, 232629, 234921, 236042, 236386, 237549, 238468, 239121, 240140, 240293, 241331, 241885, 242310, 242919, 242992, 243982, 245036, 245465, 245955, 246281, 246394, 246487)

function Get-QwenFiles([string] $Folder) {
    $null = New-Item -ItemType Directory -Force $Folder
    foreach ($name in $script:QwenFiles.Keys) {
        $path = Join-Path $Folder $name
        if (Test-Path -LiteralPath $path) { continue }
        Write-Host "Fetching $name"
        Invoke-WebRequest -Uri "$script:QwenSource/$name" -OutFile "$path.part" -Resume
        $hash = (Get-FileHash -LiteralPath "$path.part").Hash
        if ($hash -ne $script:QwenFiles[$name]) { throw "$name came with SHA-256 $hash, not $($script:QwenFiles[$name]). Delete $path.part and try again." }
        Move-Item -LiteralPath "$path.part" -Destination $path
    }
}

# The compiled layers and PSC's safetensors reader.
function Import-Qwen {
    if ('QwenThread' -as [type]) { return }
    . "$script:QwenRoot/src/hexagon/PowerML.Psc.ps1"; $psc = Get-PowerMLPsc $script:QwenRoot; $pwsh = (Get-Process -Id $PID).Path; $source = "$PSScriptRoot/Layers.ps1"
    $readers = "$script:QwenRoot/build/qwen/readers-$($psc.SHA256.Substring(0, 16))"; $layers = "$script:QwenRoot/build/qwen/$((Get-FileHash -LiteralPath $source).Hash.Substring(0, 16))-$($psc.SHA256.Substring(0, 16)).dll"
    if (!(Test-Path -LiteralPath "$readers/Safetensors.dll")) {
        # In a folder of its own first, so that a build that stops halfway leaves nothing half made behind.
        $making = "$readers.$PID"; $null = New-Item -ItemType Directory -Force $making
        foreach ($round in @('HandleTable', 'Sha256'), @('ScriptType', 'ByteSource'), @('Json', 'Tensor'), @('Safetensors')) {
            $jobs = foreach ($name in $round) { Start-Process $pwsh -PassThru -NoNewWindow -RedirectStandardOutput "$making/$name.log" -RedirectStandardError "$making/$name.err" -ArgumentList '-NoProfile', '-File', "`"$($psc.Path)`"", '-Mode', 'BuildFaculty', '-Faculty', $name, '-RuntimeDirectory', "`"$making`"" }
            foreach ($job in $jobs) { $null = $job.Handle; $job.WaitForExit() }
            foreach ($name in $round) { if (!(Test-Path -LiteralPath "$making/$name.dll")) { throw "PSC could not build ${name}: $(Get-Content -Raw "$making/$name.err")" } }
        }
        try { Move-Item -LiteralPath $making -Destination $readers } catch { if (!(Test-Path -LiteralPath "$readers/Safetensors.dll")) { throw } }
    }
    if (!(Test-Path -LiteralPath $layers)) {
        $said = & $pwsh -NoProfile -Command { param($psc, $source, $dll) & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName QwenThread -ClassNames QwenMatrix, QwenMath, QwenLayer, QwenModel, QwenThread, QwenWords } -args $psc.Path, $source, "$layers.$PID" 2>&1
        if (!(Test-Path -LiteralPath "$layers.$PID")) { throw "PSC could not compile the layers: $($said | Out-String)" }
        Move-Item -LiteralPath "$layers.$PID" -Destination $layers -Force
    }
    foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') { $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath "$readers/$name.dll").Path) }
    $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $layers).Path)
}

# Threads of their own, because they wait for each other. If one fails the others are let go, and its reason is what you see.
function Start-QwenThreads([object[]] $Threads, $Gate) {
    $tasks = [Threading.Tasks.Task[]]@(foreach ($one in $Threads) { [Threading.Tasks.Task]::Factory.StartNew([Action][Delegate]::CreateDelegate([Action], $one, 'Go'), [Threading.CancellationToken]::None, [Threading.Tasks.TaskCreationOptions]::LongRunning, [Threading.Tasks.TaskScheduler]::Default) })
    while ($left = $tasks.Where({ !$_.IsCompleted })) { $null = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]$left); if ($tasks.Where({ $_.IsFaulted })) { break } }
    $bad = $tasks.Where({ $_.IsFaulted }, 'First'); if ($bad) { if ($Gate) { $Gate.Dispose() }; throw $bad[0].Exception.GetBaseException() }
}

function Get-QwenBits([string] $Name, [hashtable] $Bits) {
    $fit = $Bits.Keys.Where({ $_ -ne '' -and $Name.EndsWith($_, [StringComparison]::Ordinal) }) | Sort-Object Length -Descending | Select-Object -First 1
    $size = if ($fit) { $Bits[$fit] } elseif ($Bits.ContainsKey('')) { $Bits[''] } else { 8 }
    if ($size -ne 16 -and ($size -lt 2 -or $size -gt 8)) { throw "${Name}: $size bits is not a size this takes (2 to 8, or 16 for the answer key)." }; $size
}

# The model, packed. -Only reads just those layers, for checks. An empty name in -Bits is every matrix without a size of its own.
function Open-Qwen([string] $Folder, [hashtable] $Bits = @{}, [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount), [int] $Room = 4096, [int[]] $Only, [switch] $Carry) {
    Import-Qwen; $Folder = (Resolve-Path -LiteralPath $Folder).Path
    $files = foreach ($name in $script:QwenFiles.Keys.Where({ $_ -like '*.safetensors' })) { @{ Path = "$Folder/$name"; Model = ([type]'Safetensors')::Open("$Folder/$name") } }
    try {
        $find = { param($name) foreach ($f in $files) { if ($t = $f.Model.Find("model.language_model.$name.weight") ?? $f.Model.Find("model.language_model.$name")) { return @{ Path = $f.Path; Tensor = $t } } }; throw "The weights have no $name." }
        $numbers = { param($name) $t = (& $find $name).Tensor; , [float[]]$t.Floats(0, $t.Count()) }
        # The model's own norms keep their gains as a difference from 1.
        $gains = { param($name) $g = & $numbers $name; for ($i = 0; $i -lt $g.Length; $i++) { $g[$i] += 1 }; , $g }
        $matrix = { param($name)
            $f = & $find $name; $t = $f.Tensor; $m = ([type]'QwenMatrix')::Create([int]$t.Dimensions[0], [int]$t.Dimensions[1], (Get-QwenBits $name $Bits), [bool]$Carry)
            Start-QwenThreads @(for ($n = 0; $n -lt $Threads; $n++) { $one = ([type]'QwenThread')::new(); $one.Me = $n; $one.Of = $Threads; $one.Path = $f.Path; $one.Start = $t.Start; $one.Matrix = $m; $one }); $m }
        $q = ([type]'QwenModel')::new(); $q.Threads = $Threads; $q.Width = 2560; $q.Inner = 9216; $q.Heads = 16; $q.KeyHeads = 4; $q.HeadWidth = 256; $q.Turned = 64; $q.Gated = $true; $q.Least = 1e-6
        $q.Speeds = [double[]]@(0..31).ForEach({ [Math]::Pow(1e7, -2 * $_ / 64) })
        $all = [Array]::CreateInstance([type]'QwenLayer', 32)
        foreach ($n in $Only.Count ? $Only : 0..31) {
            $l = ([type]'QwenLayer')::new(); $l.Linear = $n % 4 -ne 3; $at = "layers.$n"
            $l.NormOne = & $gains "$at.input_layernorm"; $l.NormTwo = & $gains "$at.post_attention_layernorm"
            $l.Gate = & $matrix "$at.mlp.gate_proj"; $l.Up = & $matrix "$at.mlp.up_proj"; $l.Down = & $matrix "$at.mlp.down_proj"
            if ($l.Linear) {
                $at += '.linear_attn'; $l.Mixed = & $matrix "$at.in_proj_qkv"; $l.Side = & $matrix "$at.in_proj_z"; $l.Fade = & $matrix "$at.in_proj_a"; $l.Rate = & $matrix "$at.in_proj_b"; $l.Join = & $matrix "$at.out_proj"
                $l.Taps = ([type]'QwenMath')::TapRows((& $numbers "$at.conv1d"))
                $l.FadeSpeed = [float[]](& $numbers "$at.A_log").ForEach({ [Math]::Exp($_) }); $l.FadeShift = & $numbers "$at.dt_bias"; $l.NormOut = & $numbers "$at.norm"
            } else {
                $at += '.self_attn'; $l.Query = & $matrix "$at.q_proj"; $l.Keys = & $matrix "$at.k_proj"; $l.Values = & $matrix "$at.v_proj"; $l.Join = & $matrix "$at.o_proj"; $l.NormQuery = & $gains "$at.q_norm"; $l.NormKey = & $gains "$at.k_norm"
            }
            $all[$n] = $l
        }
        $q.Layers = $all
        if (!$Only.Count) { $q.NormEnd = & $gains 'norm'; $q.Head = & $matrix 'embed_tokens' }
        $q.Ready($Room)
        [pscustomobject]@{ Model = $q; Words = ([type]'QwenWords')::Create([IO.File]::ReadAllLines("$Folder/merges.txt"), $script:QwenUnmade, $script:QwenSigns); Folder = $Folder; Bits = $Bits }
    } finally { foreach ($f in $files) { $f.Model.Close() } }
}

# One tile, up to 32 rows that are already in the model's Flow.
function Step-Qwen($Model, [int] $Rows) {
    $Model.Rows = $Rows; Start-QwenThreads @(for ($n = 0; $n -lt $Model.Threads; $n++) { $one = ([type]'QwenThread')::new(); $one.Me = $n; $one.Model = $Model; $one }) $Model.Gate
}
# Reads tokens. The logits after the last one are in the model's Logits.
function Read-Qwen($Model, [int[]] $Tokens) {
    if ($Model.Past + $Tokens.Length -gt $Model.Room) { throw "No room for $($Tokens.Length) more tokens: open the model with a larger -Room." }
    for ($i = 0; $i -lt $Tokens.Length; $i += 32) { $rows = [Math]::Min(32, $Tokens.Length - $i); for ($r = 0; $r -lt $rows; $r++) { $Model.Head.Row($Tokens[$i + $r], $Model.Flow, $r * $Model.Width) }; Step-Qwen $Model $rows }
}
# Writes on from a text, always the likeliest token. -Plain leaves out the chat's frame. Returns the text and its tokens.
function Write-Qwen($Qwen, [string] $Prompt, [int] $Most = 200, [switch] $Plain, [switch] $Think, [switch] $Show) {
    $m = $Qwen.Model; $m.Fresh()
    $text = $Plain ? $Prompt : "<|im_start|>user`n$Prompt<|im_end|>`n<|im_start|>assistant`n<think>`n$($Think ? '' : "`n</think>`n`n")"
    $tokens = $Qwen.Words.Tokens($text); $clock = [Diagnostics.Stopwatch]::StartNew(); Read-Qwen $m $tokens; $read = $clock.Elapsed.TotalSeconds; $clock.Restart()
    $said = [Collections.Generic.List[int]]::new(); $utf8 = [Text.Encoding]::UTF8.GetDecoder(); $out = [Text.StringBuilder]::new(); $chars = [char[]]::new(1024)
    while ($said.Count -lt $Most) {
        $next = $m.Likeliest(0); if ($next -in 248044, 248046) { break }
        $said.Add($next); $raw = $Qwen.Words.Raw($next); $n = $utf8.GetChars($raw, 0, $raw.Length, $chars, 0); $piece = [string]::new($chars, 0, $n); $null = $out.Append($piece); if ($Show) { Write-Host -NoNewline $piece }
        if ($said.Count -lt $Most) { Read-Qwen $m @($next) }
    }
    if ($Show) { Write-Host '' }
    [pscustomobject]@{ Text = $out.ToString(); Tokens = $said.ToArray(); Read = $tokens.Length; ReadSeconds = $read; WriteSeconds = $clock.Elapsed.TotalSeconds }
}

# One layer against the original: -In and -Out are its rows before and after, 32-bit floats, from the published code on the same weights.
# Says how far the part that the layer adds is from the original's, in decibels, for each -Every rows.
function Compare-QwenLayer([string] $Folder, [int] $Layer, [string] $In, [string] $Out, [hashtable] $Bits = @{ '' = 16 }, [int] $Every = 1024) {
    $floats = { param($path) $b = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $path).Path); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
    $x = & $floats $In; $want = & $floats $Out; $rows = $x.Length / 2560; $q = Open-Qwen $Folder $Bits -Only $Layer -Room $rows; $m = $q.Model; $m.Since = $Layer; $m.Until = $Layer + 1; $math = [type]'QwenMath'
    for ($i = 0; $i -lt $rows; $i += 32) { $n = [Math]::Min(32, $rows - $i); [Array]::Copy($x, 2560 * $i, $m.Flow, 0, 2560 * $n); Step-Qwen $m $n; for ($r = 0; $r -lt $n; $r++) { $math::Join(-1, $x, 2560 * ($i + $r), $m.Flow, 2560 * $r, 2560); $math::Join(-1, $x, 2560 * ($i + $r), $want, 2560 * ($i + $r), 2560) }; [Array]::Copy($m.Flow, 0, $x, 2560 * $i, 2560 * $n) }
    for ($i = 0; $i -lt $rows; $i += $Every) { [pscustomobject]@{ Layer = $Layer; Kind = $m.Layers[$Layer].Linear ? 'linear' : 'full'; From = $i; Decibels = [Math]::Round($math::Match($x, $want, 2560 * $i, 2560 * [Math]::Min($Every, $rows - $i)), 1) } }
}

# How far a packed model's next choice is from the original's: reads the tokens in -Tokens (32-bit whole numbers) and compares each
# place's chances with the original's logits in -Logits (32-bit floats, a row for each token). Drift is KL divergence in nats, the mean over -Rows places.
function Measure-Qwen($Qwen, [string] $Tokens, [string] $Logits, [int] $Rows = 1024) {
    $m = $Qwen.Model; $m.Fresh(); $m.Score = $true; $wide = $m.Head.Outputs; $b = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Tokens).Path); $ids = [int[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $ids, 0, $b.Length)
    $Rows = [Math]::Min($Rows, $ids.Length); $sum = 0.0; $same = 0; $drifts = [Collections.Generic.List[double]]::new(); $s = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Logits).Path); $raw = [byte[]]::new(4 * $wide * 32); $key = [float[]]::new($wide * 32)
    try {
        for ($i = 0; $i -lt $Rows; $i += 32) {
            $n = [Math]::Min(32, $Rows - $i); $s.ReadExactly($raw, 0, 4 * $wide * $n); [Buffer]::BlockCopy($raw, 0, $key, 0, 4 * $wide * $n); $m.Answers = $key; Read-Qwen $m $ids[$i..($i + $n - 1)]
            for ($r = 0; $r -lt $n; $r++) { $drifts.Add($m.Drifts[2 * $r]); $sum += $m.Drifts[2 * $r]; $same += $m.Drifts[2 * $r + 1] }
        }
    } finally { $s.Dispose(); $m.Score = $false; $m.Answers = $null }
    $drifts.Sort(); [pscustomobject]@{ Rows = $Rows; Drift = $sum / $Rows; Median = $drifts[[int]($Rows / 2)]; Worst = $drifts[-1]; SameChoice = $same / $Rows }
}

# The talk that the sweep listens to: the original answers each of these in turn, in one conversation.
$script:QwenTalk = 'Why is the sky blue? Answer in two sentences.', 'Write a verse of four lines about a plumber who builds computers at night.', 'Now a chorus with a shorter line and a harder rhyme.',
    'Describe a picture for that song in one sentence, for a painter: subject, light, colors, lens.', 'Write a PowerShell function that returns the five largest files in a folder.', 'What does it do when the folder is empty?',
    'A pipe is 3/4 inch and the run is 48 feet. How many 10 foot lengths do I buy, and how much is left over?', 'Plan this edit in three short steps: take the ladder out of the photo and keep the wall as it is.', 'Give the chords of a slow blues in A, bar by bar.', 'Say goodbye in Spanish and in Japanese.'

# How few bits each matrix can take. One matrix at a time goes to fewer bits, the rest stay at 8, and the whole model is run and compared with the
# original's chances for each next token. Nothing is fitted and no size is aimed for: it writes down what each size costs.
# The answer key is this engine on the released 16-bit weights, which matches the published code (docs/results/qwen3.5-4b-first-text-20261228.md).
function Start-QwenSweep([string] $Folder, [string[]] $Name = '*', [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount), [double] $Enough = 0.05, [int] $Words = 64, [switch] $NoPush) {
    Import-Qwen; $work = "$script:QwenRoot/build/qwen/sweep-$Words"; $null = New-Item -ItemType Directory -Force $work; $csv = "$script:QwenRoot/docs/results/qwen3.5-4b-sweep.csv"; $wide = 248320
    if (!(Test-Path -LiteralPath "$work/done")) {
        Write-Host 'The original answers, on its 16-bit weights'
        $q = Open-Qwen $Folder @{ '' = 16 } $Threads -Room 2048; $m = $q.Model; $ids = [Collections.Generic.List[int]]::new(); $s = [IO.File]::Create("$work/key.bin"); $raw = [byte[]]::new(4 * $wide * 32)
        try {
            $m.Score = $true
            $hear = { param([int[]] $more) for ($i = 0; $i -lt $more.Length; $i += 32) { $some = $more[$i..([Math]::Min($i + 31, $more.Length - 1))]; Read-Qwen $m $some; [Buffer]::BlockCopy($m.Logits, 0, $raw, 0, 4 * $wide * $some.Length); $s.Write($raw, 0, 4 * $wide * $some.Length) }; $ids.AddRange($more); $m.Likeliest($more.Length - 1 -band 31) }
            foreach ($ask in $script:QwenTalk) {
                $next = & $hear $q.Words.Tokens("<|im_start|>user`n$ask<|im_end|>`n<|im_start|>assistant`n<think>`n`n</think>`n`n")
                for ($n = 0; $n -lt $Words -and $next -ne 248046; $n++) { $next = & $hear @($next) }
                $null = & $hear $q.Words.Tokens("<|im_end|>`n"); Write-Host "  $ask"
            }
        } finally { $s.Dispose() }
        [IO.File]::WriteAllText("$work/ids.txt", ($ids -join ' ')); $q.Model = $null; $m = $null; $q = $null; [GC]::Collect(); $null = New-Item "$work/done"
    }
    $ids = [int[]]([IO.File]::ReadAllText("$work/ids.txt") -split ' '); $rows = $ids.Length; $tiles = [Math]::Ceiling($rows / 32)
    $key = @(for ($i = 0; $i -lt $tiles; $i++) { $f = [float[]]::new($wide * [Math]::Min(32, $rows - 32 * $i)); , $f }); $s = [IO.File]::OpenRead("$work/key.bin"); $raw = [byte[]]::new(4 * $wide * 32); try { foreach ($f in $key) { $s.ReadExactly($raw, 0, 4 * $f.Length); [Buffer]::BlockCopy($raw, 0, $f, 0, 4 * $f.Length) } } finally { $s.Dispose() }
    Write-Host "$rows tokens to compare. Packing the model at 8 bits"
    $q = Open-Qwen $Folder @{} $Threads -Room ($rows + 16); $m = $q.Model
    # What goes into each layer, tile by tile, so that a change in layer 20 doesn't run layers 0 to 19 again.
    $into = [object[]]::new(33); $into[0] = @(for ($i = 0; $i -lt $rows; $i += 32) { $n = [Math]::Min(32, $rows - $i); $x = [float[]]::new(2560 * 32); for ($r = 0; $r -lt $n; $r++) { $m.Head.Row($ids[$i + $r], $x, 2560 * $r) }; , $x })
    for ($l = 0; $l -lt 31; $l++) { $m.Since = $l; $m.Until = $l + 1; $m.Past = 0; $into[$l + 1] = @(for ($i = 0; $i -lt $tiles; $i++) { [Array]::Copy($into[$l][$i], $m.Flow, 81920); Step-Qwen $m ([Math]::Min(32, $rows - 32 * $i)); , [float[]]$m.Flow.Clone() }) }
    $run = { param([int] $from, $inputs) $m.Fresh(); $m.Since = $from; $m.Until = 32; $m.Score = $true; $sum = 0.0; $same = 0
        for ($i = 0; $i -lt $tiles; $i++) { $n = [Math]::Min(32, $rows - 32 * $i); [Array]::Copy($inputs[$i], $m.Flow, 81920); $m.Answers = $key[$i]; Step-Qwen $m $n; for ($r = 0; $r -lt $n; $r++) { $sum += $m.Drifts[2 * $r]; $same += $m.Drifts[2 * $r + 1] } }; $m.Answers = $null
        @{ Drift = $sum / $rows; Same = $same / $rows } }
    $base = & $run 0 $into[0]; Write-Host ('All at 8 bits: drift {0:n5}, same choice {1:p1}' -f $base.Drift, $base.Same)
    if (!(Test-Path -LiteralPath $csv)) { [IO.File]::WriteAllText($csv, "Piece,Weights,Bits,Rule,Drift,Added,SameChoice`n") }
    $had = Import-Csv -LiteralPath $csv; if (!$had.Where({ $_.Piece -eq 'all' })) { [IO.File]::AppendAllText($csv, [string]::Format([cultureinfo]::InvariantCulture, "all,4204789760,8,step,{0:g6},0,{1:g4}`n", $base.Drift, $base.Same)) }
    $pieces = @(foreach ($l in 0..31) { $kind = $l % 4 -eq 3 ? [ordered]@{ 'self_attn.q_proj' = 'Query'; 'self_attn.k_proj' = 'Keys'; 'self_attn.v_proj' = 'Values'; 'self_attn.o_proj' = 'Join' } : [ordered]@{ 'linear_attn.in_proj_qkv' = 'Mixed'; 'linear_attn.in_proj_z' = 'Side'; 'linear_attn.out_proj' = 'Join' }
            foreach ($k in $kind.Keys) { @{ Name = "layers.$l.$k"; Layer = $l; Part = $kind[$k] } }; @{ Name = "layers.$l.mlp.gate_proj"; Layer = $l; Part = 'Gate' }; @{ Name = "layers.$l.mlp.up_proj"; Layer = $l; Part = 'Up' }; @{ Name = "layers.$l.mlp.down_proj"; Layer = $l; Part = 'Down' } }; @{ Name = 'embed_tokens'; Layer = -1 })
    $pieces = @($pieces.Where({ $piece = $_.Name; $Name.Where({ $piece -like $_ }) })); $clock = [Diagnostics.Stopwatch]::StartNew(); $did = 0
    foreach ($p in $pieces) {
        $holder = $p.Layer -lt 0 ? $m : $m.Layers[$p.Layer]; $part = $p.Part ?? 'Head'; $was = $holder.$part
        # The sizes that the phone's matrix unit reads. Each has one fixed rule (QwenMatrix.Take), so the drift measures it and never chooses a step.
        foreach ($size in @(4, 'step'), @(2, 'halves', 'thirds'), @(1, 'signs')) {
            $best = [double]::PositiveInfinity
            foreach ($rule in $size[1..($size.Length - 1)]) {
                $old = $had.Where({ $_.Piece -eq $p.Name -and [int]$_.Bits -eq $size[0] -and $_.Rule -eq $rule }, 'First'); if ($old) { $best = [Math]::Min($best, [double]$old[0].Added); continue }
                $holder.$part = Read-QwenMatrix $Folder $p.Name $size[0] ($rule -eq 'thirds') $Threads
                if ($p.Layer -lt 0) { $x = @(for ($i = 0; $i -lt $rows; $i += 32) { $y = [float[]]::new(81920); for ($r = 0; $r -lt [Math]::Min(32, $rows - $i); $r++) { $m.Head.Row($ids[$i + $r], $y, 2560 * $r) }; , $y }); $got = & $run 0 $x } else { $got = & $run $p.Layer $into[$p.Layer] }
                $holder.$part = $was; $added = $got.Drift - $base.Drift; $best = [Math]::Min($best, $added); $did++
                [IO.File]::AppendAllText($csv, [string]::Format([cultureinfo]::InvariantCulture, "{0},{1},{2},{3},{4:g6},{5:g6},{6:g4}`n", $p.Name, [long]$was.Inputs * $was.Outputs, $size[0], $rule, $got.Drift, $added, $got.Same))
                Write-Host ('{0,4}/{1}  {2,-36} {3} bits, {4,-6}: adds {5:n5}   {6:n0} s a try' -f ($pieces.IndexOf($p) + 1), $pieces.Count, $p.Name, $size[0], $rule, $added, ($clock.Elapsed.TotalSeconds / $did))
            }
            if ($best -gt $Enough) { break }
        }
        if (!$NoPush -and ($p.Part -eq 'Down' -or $p.Layer -lt 0)) { Send-QwenSweep $csv $p.Name }
    }
    Write-Host "Done. Results in $csv"
}
function Read-QwenMatrix([string] $Folder, [string] $Name, [int] $size, [bool] $thirds, [int] $Threads) {
    foreach ($file in $script:QwenFiles.Keys.Where({ $_ -like '*.safetensors' })) {
        $path = (Resolve-Path -LiteralPath "$Folder/$file").Path; $f = ([type]'Safetensors')::Open($path)
        try { $t = $f.Find("model.language_model.$Name.weight"); if (!$t) { continue }; $m = ([type]'QwenMatrix')::Create([int]$t.Dimensions[0], [int]$t.Dimensions[1], $size, $false); $m.Thirds = $thirds
            Start-QwenThreads @(for ($n = 0; $n -lt $Threads; $n++) { $one = ([type]'QwenThread')::new(); $one.Me = $n; $one.Of = $Threads; $one.Path = $path; $one.Start = $t.Start; $one.Matrix = $m; $one }); return $m } finally { $f.Close() }
    }
    throw "The weights have no $Name."
}
# Commits the results so far on a branch of their own and pushes it. Without a connection it goes on and says so.
function Send-QwenSweep([string] $csv, [string] $Upto) {
    $said = @(git -C $script:QwenRoot add -- $csv 2>&1); $said += git -C $script:QwenRoot commit -m "Qwen3.5-4B sweep: up to $Upto" -- $csv 2>&1; $said += git -C $script:QwenRoot push origin HEAD:refs/heads/qwen3.5-sweep-results 2>&1
    if ($LASTEXITCODE) { Write-Warning "Not pushed yet: $("$said" -replace '\s+', ' ')" }; $global:LASTEXITCODE = 0
}

if ($Weights) {
    Import-Qwen   # first, so that a compiler that fails does it before the download
    if ($Fetch) { Get-QwenFiles $Weights }
    if ($Sweep) { Start-QwenSweep $Weights -Threads $Threads; return }
    $open = Open-Qwen $Weights $Bits $Threads
    if ($Prompt) { Write-Qwen $open $Prompt $Most -Think:$Think -Show } else { $open }
}
