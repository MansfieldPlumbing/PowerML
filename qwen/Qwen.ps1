#requires -Version 7.7
<#
.SYNOPSIS
Qwen3.5-4B, or Prism's Ternary Bonsai 2.5 27B, on a PC's processor: text in, text out. Typed PowerShell, compiled by PSC. Text only.
.DESCRIPTION
The arithmetic is in Layers.ps1, which PSC compiles once for each version of it and of PSC. This file fetches and reads the
weights, starts the threads and holds the conversation.

The weights are packed as they are read: 8 bits at most for a matrix, plain rounding, and one step size for each output: its largest
weight over the largest whole number. Nothing is fitted. Open-Qwen -Carry hands what rounding leaves over to the row's next weight;
that measured about twice as far from the original at 8, 6 and 4 bits, so it is off. -Bits gives a piece its own size, by the end of its name, for example
@{ 'mlp.down_proj' = 6; 'layers.3.mlp.down_proj' = 8 }. The longest name that fits wins. 16 takes the released weights as they
are, which is the answer key that the arithmetic is checked against, not a way to run the model.

Bonsai is the same two kinds of layer with other sizes, and its weights are already -1, 0 and 1. Convert-Bonsai turns the released
MLX file, 2 bits a weight, into a SafeTensors file in Prism's own PTQ1_0 packing, five weights to a byte, without changing a weight.
It checks that by rebuilding every released number from the new file. -Bits is not for it. Created using Bonsai by Prism ML.
.EXAMPLE
./qwen/Qwen.ps1 -Weights ../bonsai-27b -Model bonsai-2.5-27b -Fetch -Prompt 'Why is the sky blue?'
.EXAMPLE
./qwen/Qwen.ps1 -Weights ../qwen3.5-4b -Fetch -Prompt 'Why is the sky blue?'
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
    [ValidateSet('qwen3.5-4b', 'bonsai-2.5-27b')][string] $Model = 'qwen3.5-4b',   # what -Fetch gets; a folder that has a model says itself which one
    [switch] $Fetch,             # download what the folder lacks, 9.3 GB or 8.6 GB, and check it
    [switch] $Think,             # let it think before it answers
    [int] $Seed = -1,            # draw tokens with the settings from the model's makers, and repeat a run by its seed; without it, always the likeliest token
    [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount)
)
$ErrorActionPreference = 'Stop'
$script:QwenRoot = Split-Path $PSScriptRoot
# Both models under Apache 2.0, both with the same list of joins. Opens is the file that says which model a folder has.
$script:QwenModels = [ordered]@{
    'bonsai-2.5-27b' = @{
        Files = [ordered]@{
            'merges.txt' = 'https://huggingface.co/Qwen/Qwen3.5-4B/resolve/851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a/merges.txt', 'a9d356d7bdf1ef4949e3e748e95b8e10ad9d4e2e838eddc38a0a7b6b94d1db8d'
            'model.safetensors' = 'https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-mlx-2bit/resolve/aa432fd0e17612f6684e728d4d3c42b6656bcabb/model.safetensors', 'b7b1cbfa351fca7039d0c9d5ac20e5ba3d69ec03c8a0d236a16e0c7f45b7cdd1'
        }
        Opens = @('bonsai-2.5-27b-ptq1_0.safetensors')
        Made = '70ec54ff54d48341cfca211963d5ad0c1578e5ebca9a7b8c078ccfa92ccaaa32'   # what Convert-Bonsai makes
        Width = 5120; Inner = 17408; Layers = 64; Heads = 24; Tables = 48; Head = 'lm_head'; Gain = 0
        # Its own chat template puts this before a question when it is to think. The words are Prism's.
        Think = 'Reasoning effort is set to xhigh. Please think carefully through the task, validate key assumptions, consider plausible alternatives, and prioritize correctness, consistency, and clarity in the final answer.'
        # What Prism's model card says to draw tokens with, when thinking and when not: temperature, top-k, top-p, presence penalty.
        Draw = @{ Think = 1.0, 20, 0.95, 0.0; Plain = 0.7, 20, 0.80, 1.5 }
    }
    'qwen3.5-4b' = @{
        Files = [ordered]@{
            'merges.txt' = 'https://huggingface.co/Qwen/Qwen3.5-4B/resolve/851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a/merges.txt', 'a9d356d7bdf1ef4949e3e748e95b8e10ad9d4e2e838eddc38a0a7b6b94d1db8d'
            'model.safetensors-00001-of-00002.safetensors' = 'https://huggingface.co/Qwen/Qwen3.5-4B/resolve/851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a/model.safetensors-00001-of-00002.safetensors', '26a93f066e1916adb13453dae5a0c707c0fbc71299ed98779571a907b8e74c61'
            'model.safetensors-00002-of-00002.safetensors' = 'https://huggingface.co/Qwen/Qwen3.5-4B/resolve/851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a/model.safetensors-00002-of-00002.safetensors', 'cb544bd9bfae93dc59b0f22b292f5933573854a7f9b97835c67060d7d910e188'
        }
        Opens = @('model.safetensors-00001-of-00002.safetensors', 'model.safetensors-00002-of-00002.safetensors')
        # The model's own norms keep their gains as a difference from 1: Gain is what to add.
        Width = 2560; Inner = 9216; Layers = 32; Heads = 16; Tables = 32; Head = 'embed_tokens'; Gain = 1
    }
}
# The same model out of Prism's GGUF, which Convert-BonsaiGguf.ps1 makes. Only its file differs, and A stands there, -exp(A_log), instead of A_log.
$script:QwenModels['bonsai-2.5-27b-gguf'] = $script:QwenModels['bonsai-2.5-27b'].Clone()
$script:QwenModels['bonsai-2.5-27b-gguf'].Files = [ordered]@{
    'merges.txt' = $script:QwenModels['bonsai-2.5-27b'].Files['merges.txt']
    'Ternary-Bonsai-2.5-27B-PTQ1_0.gguf' = 'https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/28a7093cc25bc151cc2b284c5570f12ce343fdcf/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf', '929560ec9d37cf3cadd4b00cc87b51c570082a628dd830b4692dc0b2ed18dbbe'
}
$script:QwenModels['bonsai-2.5-27b-gguf'].Opens = @('bonsai-2.5-27b-ptq1_0-from-gguf.safetensors')
$script:QwenModels['bonsai-2.5-27b-gguf'].Made = 'a333d642a1eba08abf2fb3a611455d5b3665d8e9c642aafac4d83a0798029568'
$script:QwenSigns = '<|endoftext|>', '<|im_start|>', '<|im_end|>', '<|object_ref_start|>', '<|object_ref_end|>', '<|box_start|>', '<|box_end|>', '<|quad_start|>', '<|quad_end|>', '<|vision_start|>', '<|vision_end|>', '<|vision_pad|>', '<|image_pad|>', '<|video_pad|>', '<tool_call>', '</tool_call>', '<|fim_prefix|>', '<|fim_middle|>', '<|fim_suffix|>', '<|fim_pad|>', '<|repo_name|>', '<|file_sep|>', '<tool_response>', '</tool_response>', '<think>', '</think>'
# Tokens that no join makes. The other 247,843 follow from merges.txt.
$script:QwenUnmade = [int[]](104328, 105115, 106972, 107151, 107517, 108918, 109160, 111843, 113776, 115364, 116769, 123771, 124398, 124601, 128702, 129358, 130162, 130381, 134096, 136382, 136706, 137091, 137800, 138563, 140301, 141782, 142767, 143243, 145263, 146698, 146914, 147904, 147906, 152554, 153440, 155791, 156130, 157513, 158151, 159782, 162453, 162454, 162854, 163499, 164067, 164284, 164333, 164876, 165283, 166024, 166186, 166587, 167460, 167525, 168096, 168665, 170088, 170315, 172420, 172760, 173559, 174087, 175399, 176078, 176180, 176336, 177046, 177528, 177548, 178519, 179115, 179968, 180319, 180844, 181173, 181237, 181311, 181536, 181811, 181907, 182054, 182449, 182730, 182875, 183000, 183972, 184649, 184693, 184773, 184961, 185452, 186864, 187073, 187438, 188013, 188986, 191714, 192299, 192584, 192732, 192740, 193028, 193162, 195538, 195549, 196502, 196741, 198057, 198962, 199111, 200380, 200407, 200775, 202857, 204204, 204256, 204621, 204656, 204861, 204864, 206765, 207238, 207396, 208513, 208859, 208897, 209344, 209891, 210018, 210362, 210731, 211819, 212945, 214542, 214728, 214963, 215484, 216066, 216289, 216341, 216820, 216972, 217251, 217903, 218141, 220518, 220735, 221461, 221674, 221935, 223387, 223681, 223718, 223934, 223988, 223989, 224224, 224225, 224226, 224227, 225088, 225899, 226330, 226801, 226977, 228239, 228776, 228842, 228977, 229074, 229310, 229362, 229503, 229601, 229883, 230068, 230366, 231549, 232048, 232181, 232629, 234921, 236042, 236386, 237549, 238468, 239121, 240140, 240293, 241331, 241885, 242310, 242919, 242992, 243982, 245036, 245465, 245955, 246281, 246394, 246487)

function Get-QwenFiles([string] $Folder, [string] $Model = 'qwen3.5-4b') {
    $null = New-Item -ItemType Directory -Force $Folder; $files = $script:QwenModels[$Model].Files
    foreach ($name in $files.Keys) {
        $path = Join-Path $Folder $name
        if (Test-Path -LiteralPath $path) { continue }
        Write-Host "Fetching $name"
        Invoke-WebRequest -Uri $files[$name][0] -OutFile "$path.part" -Resume
        $hash = (Get-FileHash -LiteralPath "$path.part").Hash
        if ($hash -ne $files[$name][1]) { throw "$name came with SHA-256 $hash, not $($files[$name][1]). Delete $path.part and try again." }
        Move-Item -LiteralPath "$path.part" -Destination $path
    }
    if ($Model -eq 'bonsai-2.5-27b' -and !(Test-Path -LiteralPath "$Folder/bonsai-2.5-27b-ptq1_0.safetensors")) { Convert-Bonsai $Folder }
}

# Bonsai's released MLX file as SafeTensors in the PTQ1_0 packing that QwenPack describes: one tensor of 28-byte blocks for each
# ternary matrix, the signs of its inputs once for each width, and the rest as it was. Only the language part: the vision tower stays behind.
# The new file must give back every released number of that part, or it does not get its name.
function Convert-Bonsai([string] $Folder, [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount)) {
    Import-Qwen; $Folder = (Resolve-Path -LiteralPath $Folder).Path; $from = "$Folder/model.safetensors"; $to = "$Folder/bonsai-2.5-27b-ptq1_0.safetensors"; $size = $script:QwenModels['bonsai-2.5-27b']
    $hash = (Get-FileHash -LiteralPath $from).Hash; if ($hash -ne $size.Files['model.safetensors'][1]) { throw "model.safetensors has SHA-256 $hash, which is not the released file's." }
    $clock = [Diagnostics.Stopwatch]::StartNew(); $source = ([type]'Safetensors')::Open($from); $part = 'language_model.model'; $made = 'model.language_model'
    try {
        $plan = [Collections.Generic.List[object]]::new(); $signs = [ordered]@{}; $taken = [Collections.Generic.HashSet[string]]::new()
        $find = { param($name) $t = $source.Find($name); if (!$t) { throw "The released file has no $name." }; $null = $taken.Add($name); $t }
        $same = { param($old, $new, $shape) $t = & $find $old; $plan.Add(@{ Name = $new; Type = 'F32'; Shape = $shape ?? $t.Dimensions; Bytes = $t.Length; From = $t.Start }) }
        $three = { param($old, $new)
            $w = & $find "$old.weight"; $s = & $find "$old.scales"; $b = & $find "$old.biases"; $g = & $find "$old.signs"; $rows = [int]$w.Dimensions[0]; $inputs = 16 * [int]$w.Dimensions[1]
            if ($rows % 32 -or $inputs % 1024) { throw "$old is $rows by $inputs." }
            $these = $g.Floats(0, $inputs); if (!$signs.Contains("$inputs")) { $signs["$inputs"] = $these } elseif (![Linq.Enumerable]::SequenceEqual([float[]]$signs["$inputs"], [float[]]$these)) { throw "$old has signs of its own." }
            $plan.Add(@{ Name = "$new.weight"; Type = 'U8'; Shape = @($rows, ($inputs / 128), 28); Bytes = 28L * $rows * $inputs / 128; Rows = $rows; Inputs = $inputs; Tensors = @($w, $s, $b) }) }
        & $three "$part.embed_tokens" "$made.embed_tokens"
        for ($n = 0; $n -lt $size.Layers; $n++) {
            $old = "$part.layers.$n"; $new = "$made.layers.$n"
            foreach ($name in 'mlp.gate_proj', 'mlp.up_proj', 'mlp.down_proj') { & $three "$old.$name" "$new.$name" }
            if ($n % 4 -ne 3) {
                foreach ($name in 'in_proj_qkv', 'in_proj_z', 'out_proj') { & $three "$old.linear_attn.$name" "$new.linear_attn.$name" }
                & $same "$old.linear_attn.conv1d.weight" "$new.linear_attn.conv1d.weight" ([long[]](10240, 1, 4))
                foreach ($name in 'in_proj_a.weight', 'in_proj_b.weight', 'norm.weight') { & $same "$old.linear_attn.$name" "$new.linear_attn.$name" }
            } else {
                foreach ($name in 'q_proj', 'k_proj', 'v_proj', 'o_proj') { & $three "$old.self_attn.$name" "$new.self_attn.$name" }
                foreach ($name in 'q_norm.weight', 'k_norm.weight') { & $same "$old.self_attn.$name" "$new.self_attn.$name" }
            }
            foreach ($name in 'input_layernorm.weight', 'post_attention_layernorm.weight') { & $same "$old.$name" "$new.$name" }
            if ($n % 4 -ne 3) { foreach ($name in 'A_log', 'dt_bias') { & $same "$old.linear_attn.$name" "$new.linear_attn.$name" } }
        }
        & $same "$part.norm.weight" "$made.norm.weight"
        & $three 'language_model.lm_head' 'lm_head'
        foreach ($width in $signs.Keys) { $plan.Add(@{ Name = "signs.$width"; Type = 'I8'; Shape = @([int]$width); Bytes = [long]$width; Signs = $signs[$width] }) }
        $left = @($source.Tensors.Where({ !$taken.Contains($_.Name) }).Name); if ($left.Where({ $_ -notlike 'vision_tower.*' })) { throw "Not taken over: $($left.Where({ $_ -notlike 'vision_tower.*' }) -join ', ')." }

        $head = [ordered]@{ __metadata__ = [ordered]@{
                format = 'ptq1_0'; model = 'Ternary Bonsai 2.5 27B, the language part'; notice = 'Created using Bonsai by Prism ML.'; license = 'Apache-2.0'
                source = $size.Files['model.safetensors'][0]; source_sha256 = $size.Files['model.safetensors'][1]
                weight = 'U8 tensors of three directions are packed ternary weights, not bytes: outputs, then 128 inputs, then a block of 28 bytes. Five weights a byte, as digits 0, 1, 2 for -1, 0, 1 of ceil(256 v / 243), the first the most significant: byte j below 16 has weights j + 16 t, byte 16 + j has 80 + j + 8 t, bytes 24 + j have four, 120 + j + 2 t, and a last digit of 0. Bytes 26 and 27 are the step as F16, and a weight is its digit less 1, times the step'
                signs = 'a matrix takes its inputs times signs, then each 1024 of them through a Walsh-Hadamard transform over 32; a row of embed_tokens is turned back: the transform, then the signs' } }
        $data = Write-QwenHead "$to.part" $plan $head; $at = $plan[-1].At + $plan[-1].Bytes
        $wrong = 0L; $numbers = 0L
        foreach ($check in $false, $true) {
            for ($i = 0; $i -lt $plan.Count; $i++) {
                $one = $plan[$i]; if ($one.Signs) { continue }
                $jobs = @(for ($n = 0; $n -lt ($one.Tensors ? $Threads : 1); $n++) {
                        $j = ([type]'QwenPack')::new(); $j.Released = $from; $j.Made = "$to.part"; $j.Me = $n; $j.Of = $Threads; $j.Check = $check; $j.ToBlocks = $data + $one.At
                        if ($one.Tensors) { $j.Outputs = $one.Rows; $j.Inputs = $one.Inputs; $j.FromCodes = $one.Tensors[0].Start; $j.FromScales = $one.Tensors[1].Start; $j.FromBiases = $one.Tensors[2].Start } else { $j.FromCodes = $one.From; $j.Bytes = $one.Bytes }
                        $j })
                Start-QwenThreads $jobs; if ($check) { foreach ($j in $jobs) { $wrong += $j.Wrong }; $numbers += $one.Tensors ? $one.Tensors[0].Count() * 16 + 2 * $one.Tensors[1].Count() : $one.Bytes / 4 }
            }
        }
        # The signs, and the file as a whole, by PSC's reader: it refuses a gap, an overlap or a byte too many.
        $new = ([type]'Safetensors')::Open("$to.part"); try { foreach ($width in $signs.Keys) { $t = $new.Find("signs.$width"); $b = $t.Bytes(0, [int]$width); for ($k = 0; $k -lt $b.Length; $k++) { if ([sbyte]($b[$k] -gt 127 ? $b[$k] - 256 : $b[$k]) -ne $signs[$width][$k]) { $wrong++ } } } } finally { $new.Close() }
        if ($wrong) { throw "$wrong numbers of the new file do not give back the released ones. It is at $to.part." }
        Move-Item -LiteralPath "$to.part" -Destination $to -Force
        $hash = (Get-FileHash -LiteralPath $to).Hash; [pscustomobject]@{ Path = $to; Bytes = $data + $at; SHA256 = $hash; AsRecorded = $hash -eq $size.Made; Tensors = $plan.Count; Compared = $numbers; Different = $wrong; LeftBehind = $left.Count; Seconds = [Math]::Round($clock.Elapsed.TotalSeconds) }
    } finally { $source.Close() }
}

# A new SafeTensors file with room for the plan's tensors, one behind the other, and with the signs, which the plan holds itself.
# Gives each tensor its place, At, and returns the byte where the tensors begin.
function Write-QwenHead([string] $Path, [Collections.Generic.List[object]] $Plan, [Collections.IDictionary] $Head) {
    $at = 0L; foreach ($one in $Plan) { $one.At = $at; $at += $one.Bytes; $Head[$one.Name] = [ordered]@{ dtype = $one.Type; shape = @($one.Shape); data_offsets = @($one.At, $at) } }
    $quote = { param($s) '"' + ([string]$s).Replace('\', '\\').Replace('"', '\"') + '"' }
    $json = '{' + (@(foreach ($name in $Head.Keys) { $one = $Head[$name]; "$(& $quote $name):{" + $(if ($name -eq '__metadata__') { @(foreach ($key in $one.Keys) { "$(& $quote $key):$(& $quote $one[$key])" }) -join ',' } else { "$(& $quote 'dtype'):$(& $quote $one.dtype),$(& $quote 'shape'):[$($one.shape -join ',')],$(& $quote 'data_offsets'):[$($one.data_offsets -join ',')]" }) + '}' }) -join ',') + '}'
    $json = $json.PadRight(([int][Math]::Ceiling(($json.Length + 8) / 4096) * 4096) - 8); $data = $json.Length + 8
    $f = [IO.File]::Create($Path); try { $f.SetLength($data + $at); $f.Write([BitConverter]::GetBytes([long]$json.Length)); $f.Write([Text.Encoding]::ASCII.GetBytes($json)); foreach ($one in $Plan.Where({ $_.Signs })) { $f.Position = $data + $one.At; $f.Write([byte[]]$one.Signs.ForEach({ [int]$_ -band 255 })) } } finally { $f.Dispose() }
    $data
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
        $said = & $pwsh -NoProfile -Command { param($psc, $source, $dll) & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName QwenThread -ClassNames QwenMatrix, QwenMath, QwenTernary, QwenLayer, QwenPick, QwenModel, QwenPack, QwenThread, QwenWords } -args $psc.Path, $source, "$layers.$PID" 2>&1
        if (!(Test-Path -LiteralPath "$layers.$PID")) { throw "PSC could not compile the layers: $($said | Out-String)" }
        Move-Item -LiteralPath "$layers.$PID" -Destination $layers -Force
    }
    foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') { $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath "$readers/$name.dll").Path) }
    $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $layers).Path)
}

# Threads that read or pack a file. If one fails its reason is what you see.
function Start-QwenThreads([object[]] $Threads) {
    $tasks = [Threading.Tasks.Task[]]@(foreach ($one in $Threads) { [Threading.Tasks.Task]::Factory.StartNew([Action][Delegate]::CreateDelegate([Action], $one, 'Go'), [Threading.Tasks.TaskCreationOptions]::LongRunning) })
    foreach ($t in $tasks) { $t.GetAwaiter().GetResult() }
}

function Get-QwenBits([string] $Name, [hashtable] $Bits) {
    $fit = $Bits.Keys.Where({ $_ -ne '' -and $Name.EndsWith($_, [StringComparison]::Ordinal) }) | Sort-Object Length -Descending | Select-Object -First 1
    $size = if ($fit) { $Bits[$fit] } elseif ($Bits.ContainsKey('')) { $Bits[''] } else { 8 }
    if ($size -ne 16 -and ($size -lt 2 -or $size -gt 8)) { throw "${Name}: $size bits is not a size this takes (2 to 8, or 16 for the answer key)." }; $size
}

# The model, packed. -Only reads just those layers, for checks. An empty name in -Bits is every matrix without a size of its own.
function Open-Qwen([string] $Folder, [hashtable] $Bits = @{}, [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount), [int] $Room = 4096, [int[]] $Only, [switch] $Carry) {
    Import-Qwen; $Folder = (Resolve-Path -LiteralPath $Folder).Path
    $kind = $script:QwenModels.Keys.Where({ !$script:QwenModels[$_].Opens.Where({ !(Test-Path -LiteralPath "$Folder/$_") }) }, 'First')[0]; if (!$kind) { throw "$Folder has no model that this knows." }; $size = $script:QwenModels[$kind]
    $files = foreach ($name in $size.Opens) { @{ Path = "$Folder/$name"; Model = ([type]'Safetensors')::Open("$Folder/$name") } }
    try {
        $find = { param($name) foreach ($f in $files) { if ($t = $f.Model.Find("model.language_model.$name.weight") ?? $f.Model.Find("model.language_model.$name") ?? $f.Model.Find("$name.weight") ?? $f.Model.Find($name)) { return @{ Path = $f.Path; Tensor = $t } } }; throw "The weights have no $name." }
        $numbers = { param($name) $t = (& $find $name).Tensor; , [float[]]$t.Floats(0, $t.Count()) }
        $gains = { param($name) $g = & $numbers $name; if ($size.Gain) { for ($i = 0; $i -lt $g.Length; $i++) { $g[$i] += $size.Gain } }; , $g }
        $signs = @{}
        $matrix = { param($name)
            $f = & $find $name; $t = $f.Tensor
            if ($t.Dimensions.Length -eq 3) {
                $inputs = 128 * [int]$t.Dimensions[1]; if (!$signs.ContainsKey($inputs)) { $signs[$inputs] = [float[]]((& $find "signs.$inputs").Tensor.Bytes(0, $inputs).ForEach({ $_ -gt 127 ? -1 : 1 })) }
                $m = ([type]'QwenMatrix')::Three([int]$t.Dimensions[0], $inputs, $signs[$inputs])
            } else {
                # Released 16-bit numbers that a file holds as 32-bit ones lose nothing as 16 bits.
                $wide = $t.Element.Bits -eq 32; $m = ([type]'QwenMatrix')::Create([int]$t.Dimensions[0], [int]$t.Dimensions[1], ($wide ? 16 : (Get-QwenBits $name $Bits)), [bool]$Carry)
                if ($wide) { $m.Keep($t.Floats(0, $t.Count())); return $m }
            }
            Start-QwenThreads @(for ($n = 0; $n -lt $Threads; $n++) { $one = ([type]'QwenThread')::new(); $one.Me = $n; $one.Of = $Threads; $one.Path = $f.Path; $one.Start = $t.Start; $one.Matrix = $m; $one }); $m }
        $q = ([type]'QwenModel')::new(); $q.Threads = $Threads; $q.Width = $size.Width; $q.Inner = $size.Inner; $q.Heads = $size.Heads; $q.Asks = 16; $q.Tables = $size.Tables; $q.KeyHeads = 4; $q.HeadWidth = 256; $q.Turned = 64; $q.Gated = $true; $q.Least = 1e-6
        $q.Speeds = [double[]]@(0..31).ForEach({ [Math]::Pow(1e7, -2 * $_ / 64) })
        $all = [Array]::CreateInstance([type]'QwenLayer', $size.Layers)
        foreach ($n in $Only.Count ? $Only : 0..($size.Layers - 1)) {
            $l = ([type]'QwenLayer')::new(); $l.Linear = $n % 4 -ne 3; $at = "layers.$n"
            $l.NormOne = & $gains "$at.input_layernorm"; $l.NormTwo = & $gains "$at.post_attention_layernorm"
            $l.Gate = & $matrix "$at.mlp.gate_proj"; $l.Up = & $matrix "$at.mlp.up_proj"; $l.Down = & $matrix "$at.mlp.down_proj"
            if ($l.Linear) {
                $at += '.linear_attn'; $l.Mixed = & $matrix "$at.in_proj_qkv"; $l.Side = & $matrix "$at.in_proj_z"; $l.Fade = & $matrix "$at.in_proj_a"; $l.Rate = & $matrix "$at.in_proj_b"; $l.Join = & $matrix "$at.out_proj"
                $l.Taps = ([type]'QwenMath')::TapRows((& $numbers "$at.conv1d"))
                $l.FadeSpeed = if ($kind -eq 'bonsai-2.5-27b-gguf') { [float[]](& $numbers "$at.A").ForEach({ -$_ }) } else { [float[]](& $numbers "$at.A_log").ForEach({ [Math]::Exp($_) }) }; $l.FadeShift = & $numbers "$at.dt_bias"; $l.NormOut = & $numbers "$at.norm"
            } else {
                $at += '.self_attn'; $l.Query = & $matrix "$at.q_proj"; $l.Keys = & $matrix "$at.k_proj"; $l.Values = & $matrix "$at.v_proj"; $l.Join = & $matrix "$at.o_proj"; $l.NormQuery = & $gains "$at.q_norm"; $l.NormKey = & $gains "$at.k_norm"
            }
            $all[$n] = $l
        }
        $q.Layers = $all
        if (!$Only.Count) { $q.NormEnd = & $gains 'norm'; $q.Head = & $matrix $size.Head; if ($size.Head -ne 'embed_tokens') { $q.Words = & $matrix 'embed_tokens' } }
        $q.Ready($Room)
        [pscustomobject]@{ Name = $kind; Model = $q; Words = ([type]'QwenWords')::Create([IO.File]::ReadAllLines("$Folder/merges.txt"), $script:QwenUnmade, $script:QwenSigns); Folder = $Folder; Bits = $Bits }
    } finally { foreach ($f in $files) { $f.Model.Close() } }
}

# Writes on from a text, always the likeliest token. -Plain leaves out the chat's frame. Returns the text and its tokens.
function Write-Qwen($Qwen, [string] $Prompt, [int] $Most = 200, [switch] $Plain, [switch] $Think, [switch] $Show, [int] $Seed = -1) {
    $m = $Qwen.Model; $m.Fresh(); $pick = $null
    if ($Seed -ge 0) { $how = $script:QwenModels[$Qwen.Name].Draw; if (!$how) { throw "There are no settings here for drawing $($Qwen.Name)'s tokens. Leave -Seed out." }; $how = $how[$($Think ? 'Think' : 'Plain')]; $pick = ([type]'QwenPick')::Create($how[0], $how[1], $how[2], $how[3], $Seed) }
    $say = $script:QwenModels[$Qwen.Name].Think; $say = $Think -and $say ? "<|im_start|>system`n$say<|im_end|>`n" : ''
    $tokens = $Qwen.Words.Tokens($Plain ? $Prompt : "$say<|im_start|>user`n$Prompt<|im_end|>`n<|im_start|>assistant`n<think>`n$($Think ? '' : "`n</think>`n`n")")
    $said = $m.Write($Qwen.Words, $tokens, $Most, [int[]](248044, 248046), $Show, $pick); if ($Show) { Write-Host '' }
    [pscustomobject]@{ Text = $Qwen.Words.Text($said); Tokens = $said; Read = $tokens.Length; ReadSeconds = $m.ReadSeconds; WriteSeconds = $m.WriteSeconds }
}

# One layer against the original: -In and -Out are its rows before and after, 32-bit floats, from the published code on the same weights.
# Says how far the part that the layer adds is from the original's, in decibels, for each -Every rows.
function Compare-QwenLayer([string] $Folder, [int] $Layer, [string] $In, [string] $Out, [hashtable] $Bits = @{ '' = 16 }, [int] $Every = 1024) {
    $floats = { param($path) $b = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $path).Path); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
    $x = & $floats $In; $want = & $floats $Out; $q = Open-Qwen $Folder $Bits -Only $Layer; $m = $q.Model; $wide = $m.Width; $rows = $x.Length / $wide; if ($rows -gt $m.Room) { $m.Ready($rows) }; $m.Since = $Layer; $m.Until = $Layer + 1; $math = [type]'QwenMath'
    for ($i = 0; $i -lt $rows; $i += 32) { $n = [Math]::Min(32, $rows - $i); [Array]::Copy($x, $wide * $i, $m.Flow, 0, $wide * $n); $m.Tile($n); for ($r = 0; $r -lt $n; $r++) { $math::Join(-1, $x, $wide * ($i + $r), $m.Flow, $wide * $r, $wide); $math::Join(-1, $x, $wide * ($i + $r), $want, $wide * ($i + $r), $wide) }; [Array]::Copy($m.Flow, 0, $x, $wide * $i, $wide * $n) }
    for ($i = 0; $i -lt $rows; $i += $Every) { [pscustomobject]@{ Layer = $Layer; Kind = $m.Layers[$Layer].Linear ? 'linear' : 'full'; From = $i; Decibels = [Math]::Round($math::Match($x, $want, $wide * $i, $wide * [Math]::Min($Every, $rows - $i)), 1) } }
}

# How far a packed model's next choice is from the original's: reads the tokens in -Tokens (32-bit whole numbers) and compares each
# place's chances with the original's logits in -Logits (32-bit floats, a row for each token). Drift is KL divergence in nats, the mean over -Rows places.
function Measure-Qwen($Qwen, [string] $Tokens, [string] $Logits, [int] $Rows = 1024) {
    $m = $Qwen.Model; $m.Fresh(); $m.Score = $true; $math = [type]'QwenMath'; $wide = $m.Head.Outputs; $b = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Tokens).Path); $ids = [int[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $ids, 0, $b.Length)
    $Rows = [Math]::Min($Rows, $ids.Length); $sum = 0.0; $same = 0; $drifts = [Collections.Generic.List[double]]::new(); $s = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Logits).Path); $raw = [byte[]]::new(4 * $wide * 32); $key = [float[]]::new($wide * 32)
    try {
        for ($i = 0; $i -lt $Rows; $i += 32) {
            $n = [Math]::Min(32, $Rows - $i); $m.Read($ids[$i..($i + $n - 1)]); $s.ReadExactly($raw, 0, 4 * $wide * $n); [Buffer]::BlockCopy($raw, 0, $key, 0, 4 * $wide * $n)
            for ($r = 0; $r -lt $n; $r++) { $d = $math::Drift($m.Logits, $r * $m.Head.Wide, $key, $r * $wide, $wide); $drifts.Add($d[0]); $sum += $d[0]; $same += $d[1] }
        }
    } finally { $s.Dispose(); $m.Score = $false }
    $drifts.Sort(); [pscustomobject]@{ Rows = $Rows; Drift = $sum / $Rows; Median = $drifts[[int]($Rows / 2)]; Worst = $drifts[-1]; SameChoice = $same / $Rows }
}

if ($Weights) {
    if ($Fetch) { Get-QwenFiles $Weights $Model }
    $open = Open-Qwen $Weights $Bits $Threads
    if ($Prompt) { Write-Qwen $open $Prompt $Most -Think:$Think -Show -Seed $Seed } else { $open }
}
