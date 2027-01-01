#requires -Version 7.7
<#
.SYNOPSIS
Takes Ternary Bonsai 2.5 27B out of Prism's own PTQ1_0 GGUF into a SafeTensors file, byte for byte, with nothing quantized again.
.DESCRIPTION
Every weight byte of the new file is a byte of Prism's file. Three things look different, and none changes a value. The GGUF groups the 48 value
heads of a linear layer by key head and says so in prism.hadamard.gdn_v_grouped; here their rows stand in the released model's order again.
The Hadamard signs, which the GGUF has among its entries, are tensors. And the state's fade stays A, -exp(A_log), as the GGUF has it, where
the file that Convert-Bonsai makes from the MLX release has A_log.

The new file is read back and compared with the GGUF before it gets its name. -Against then compares it, tensor by tensor, with the file
from the MLX release, and -Table writes that comparison with every tensor's SHA-256.

GGUF is only read here, to convert it. Qwen.ps1 runs the SafeTensors file. Created using Bonsai by Prism ML.
.EXAMPLE
./qwen/Convert-BonsaiGguf.ps1 -Weights ../bonsai-gguf -Fetch
.EXAMPLE
./qwen/Convert-BonsaiGguf.ps1 -Weights ../bonsai-gguf -Against ../bonsai-27b/bonsai-2.5-27b-ptq1_0.safetensors -Table tensors.csv
#>
param(
    [Parameter(Mandatory)][string] $Weights,   # the folder with Prism's GGUF, and where the new file goes
    [switch] $Fetch,                           # download what the folder lacks, 6 GB, and check it
    [string] $Against,                         # the file that Convert-Bonsai made
    [string] $Table,                           # where to write the tensors' hashes, as CSV
    [int] $Threads = [Math]::Min(8, [Environment]::ProcessorCount)
)
$asked = @{ Folder = $Weights; Fetch = $Fetch; Threads = $Threads }   # Qwen.ps1 has parameters of the same names, which take their place here
. "$PSScriptRoot/Qwen.ps1"

# PSC's GGUF reader, beside its other readers. Only this conversion loads it.
function Import-BonsaiGguf {
    if ('Gguf' -as [type]) { return }
    Import-Qwen; . "$script:QwenRoot/src/hexagon/PowerML.Psc.ps1"; $psc = Get-PowerMLPsc $script:QwenRoot; $readers = Split-Path ([type]'Safetensors').Assembly.Location
    if (!(Test-Path -LiteralPath "$readers/Gguf.dll")) {
        $said = & (Get-Process -Id $PID).Path -NoProfile -File $psc.Path -Mode BuildFaculty -Faculty Gguf -RuntimeDirectory $readers 2>&1
        if (!(Test-Path -LiteralPath "$readers/Gguf.dll")) { throw "PSC could not build Gguf: $($said | Out-String)" }
    }
    $null = [Reflection.Assembly]::LoadFrom("$readers/Gguf.dll")
}

function Convert-BonsaiGguf([string] $Folder, [int] $Threads) {
    Import-BonsaiGguf; $Folder = (Resolve-Path -LiteralPath $Folder).Path; $size = $script:QwenModels['bonsai-2.5-27b-gguf']; $name = @($size.Files.Keys)[1]; $from = "$Folder/$name"; $to = "$Folder/$($size.Opens[0])"
    $hash = (Get-FileHash -LiteralPath $from).Hash; if ($hash -ne $size.Files[$name][1]) { throw "$name has SHA-256 $hash, which is not the released file's." }
    $clock = [Diagnostics.Stopwatch]::StartNew(); $source = ([type]'Gguf')::Open($from)
    try {
        $said = { param($name) $source.Entry("prism.hadamard.$name") ?? $(throw "The GGUF has no prism.hadamard.$name.") }
        if ((& $said 'version').Number() -ne 1 -or (& $said 'block_size').Number() -ne 1024 -or (& $said 'transform').Text() -ne 'normalized-sylvester-walsh-hadamard' -or !(& $said 'gdn_v_grouped').Number()) { throw 'The GGUF describes another transform or order than this knows.' }
        $plan = [Collections.Generic.List[object]]::new(); $taken = [Collections.Generic.HashSet[string]]::new()
        # Heads: the row where the 48 value heads of a linear layer begin, for a tensor that has them.
        $take = { param($old, $new, $shape, $heads = -1)
            $t = $source.Find($old); if (!$t) { throw "The GGUF has no $old." }; $null = $taken.Add($old)
            if ($t.Element.Name -eq 'F32') { $plan.Add(@{ Name = $new; Old = $old; Type = 'F32'; Shape = $shape ?? $t.Dimensions; Bytes = $t.Length; From = $t.Start; Heads = $heads }); return }
            # PTQ1_0 has number 143, which PSC's reader does not know, so the length is worked out here and held against where the next tensor begins.
            $rows = $t.Dimensions[0]; $inputs = $t.Dimensions[1]; if ($t.Element.Name -ne 'type 143' -or $rows % 32 -or $inputs % 1024) { throw "$old is $($t.Element.Name), $rows by $inputs." }
            $plan.Add(@{ Name = "$new.weight"; Old = $old; Type = 'U8'; Shape = @($rows, ($inputs / 128), 28); Bytes = 28L * $rows * $inputs / 128; From = $t.Start; Heads = $heads }) }
        $made = 'model.language_model'; & $take 'token_embd.weight' "$made.embed_tokens"
        for ($n = 0; $n -lt $size.Layers; $n++) {
            $old = "blk.$n"; $new = "$made.layers.$n"
            foreach ($one in 'gate', 'up', 'down') { & $take "$old.ffn_$one.weight" "$new.mlp.${one}_proj" }
            if ($n % 4 -ne 3) {
                $new += '.linear_attn'
                & $take "$old.attn_qkv.weight" "$new.in_proj_qkv" $null 4096; & $take "$old.attn_gate.weight" "$new.in_proj_z" $null 0; & $take "$old.ssm_out.weight" "$new.out_proj"
                & $take "$old.ssm_conv1d.weight" "$new.conv1d.weight" ([long[]](10240, 1, 4)) 4096
                & $take "$old.ssm_alpha.weight" "$new.in_proj_a.weight" $null 0; & $take "$old.ssm_beta.weight" "$new.in_proj_b.weight" $null 0; & $take "$old.ssm_norm.weight" "$new.norm.weight"
                & $take "$old.ssm_a" "$new.A" $null 0; & $take "$old.ssm_dt.bias" "$new.dt_bias" $null 0
            } else {
                $new += '.self_attn'
                foreach ($one in 'q', 'k', 'v') { & $take "$old.attn_$one.weight" "$new.${one}_proj" }; & $take "$old.attn_output.weight" "$new.o_proj"
                foreach ($one in 'q', 'k') { & $take "$old.attn_${one}_norm.weight" "$new.${one}_norm.weight" }
            }
            & $take "$old.attn_norm.weight" "$made.layers.$n.input_layernorm.weight"; & $take "$old.post_attention_norm.weight" "$made.layers.$n.post_attention_layernorm.weight"
        }
        & $take 'output_norm.weight' "$made.norm.weight"; & $take 'output.weight' 'lm_head'
        $left = @($source.Tensors.Where({ !$taken.Contains($_.Name) }).Name); if ($left) { throw "Not taken over: $($left -join ', ')." }
        # Each tensor ends where the next begins, but for the filling to 32 bytes.
        $sorted = @($plan | Sort-Object { $_.From }); for ($i = 0; $i -lt $sorted.Count; $i++) { $gap = ($i + 1 -lt $sorted.Count ? $sorted[$i + 1].From : $source.Source.Length) - $sorted[$i].From - $sorted[$i].Bytes; if ($gap -lt 0 -or $gap -gt 31) { throw "$($sorted[$i].Old) is not $($sorted[$i].Bytes) bytes long." } }
        $values = (& $said 'sign_values').Numbers(); $at = 0
        foreach ($width in (& $said 'sign_widths').Numbers()) { $these = $values[$at..($at + $width - 1)]; if ($these.Where({ $_ -ne 1 -and $_ -ne -1 })) { throw "A sign of $width is neither 1 nor -1." }; $plan.Add(@{ Name = "signs.$width"; Old = 'prism.hadamard.sign_values'; Type = 'I8'; Shape = @($width); Bytes = $width; Signs = $these }); $at += $width }
        if ($at -ne $values.Length) { throw 'The GGUF has signs of no width.' }

        $head = [ordered]@{ __metadata__ = [ordered]@{
                format = 'ptq1_0'; model = 'Ternary Bonsai 2.5 27B, the language part'; notice = 'Created using Bonsai by Prism ML.'; license = 'Apache-2.0'
                source = $size.Files[$name][0]; source_sha256 = $size.Files[$name][1]
                weight = 'the bytes of the source, not packed again. U8 tensors of three directions are ternary weights: outputs, then 128 inputs, then a block of 28 bytes, 26 with five weights each and the step as F16'
                order = 'the 48 value heads of the linear layers are in the order of the released model, in the rows of in_proj_qkv and conv1d from 4096 on and in in_proj_z, in_proj_a, in_proj_b, A and dt_bias. Head h was head (h mod 3) * 16 + floor(h / 3) in the source'
                fade = 'linear_attn.A is as in the source: -exp(A_log) of the released model' } }
        $data = Write-QwenHead "$to.part" $plan $head
        # What goes where: a tensor in one piece, or what stands before its value heads and then a head at a time.
        $pieces = foreach ($one in $plan) {
            if ($one.Signs) { continue }
            if ($one.Heads -lt 0) { , @($one.From, $one.At, $one.Bytes); continue }
            $before = $one.Heads * $one.Bytes / $one.Shape[0]; $each = ($one.Bytes - $before) / 48; if ($before) { , @($one.From, $one.At, $before) }
            for ($h = 0; $h -lt 48; $h++) { , @(($one.From + $before + (16 * ($h % 3) + [Math]::Floor($h / 3)) * $each), ($one.At + $before + $h * $each), $each) }
        }
        $wrong = 0L; $compared = 0L
        foreach ($check in $false, $true) {
            for ($i = 0; $i -lt $pieces.Count; $i += $Threads) {
                $jobs = @(foreach ($piece in $pieces[$i..([Math]::Min($i + $Threads, $pieces.Count) - 1)]) { $j = ([type]'QwenPack')::new(); $j.Released = $from; $j.Made = "$to.part"; $j.Of = 1; $j.Check = $check; $j.FromCodes = $piece[0]; $j.ToBlocks = $data + $piece[1]; $j.Bytes = $piece[2]; $j })
                Start-QwenThreads $jobs; if ($check) { foreach ($j in $jobs) { $wrong += $j.Wrong; $compared += $j.Bytes } }
            }
        }
        $new = ([type]'Safetensors')::Open("$to.part"); try { foreach ($one in $plan.Where({ $_.Signs })) { $b = $new.Find($one.Name).Bytes(0, $one.Bytes); for ($k = 0; $k -lt $b.Length; $k++) { $compared++; if ($b[$k] -ne ($one.Signs[$k] -band 255)) { $wrong++ } } } } finally { $new.Close() }
        if ($wrong) { throw "$wrong bytes of the new file differ from the GGUF's. It is at $to.part." }
        Move-Item -LiteralPath "$to.part" -Destination $to -Force
        $hash = (Get-FileHash -LiteralPath $to).Hash; [pscustomobject]@{ Path = $to; Bytes = (Get-Item -LiteralPath $to).Length; SHA256 = $hash; AsRecorded = $hash -eq $size.Made; Tensors = $plan.Count; BytesCompared = $compared; Different = $wrong; Seconds = [Math]::Round($clock.Elapsed.TotalSeconds) }
    } finally { $source.Close() }
}

# Every tensor of two of these files, by SHA-256. A against A_log is by value: how many units in the last place minus e to the A_log, rounded to F32, is off A at most.
function Compare-Bonsai([string] $One, [string] $Other) {
    Import-Qwen; $a = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $One).Path)
    try {
        $b = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Other).Path)
        try {
            if ($a.Tensors.Count -ne $b.Tensors.Count) { throw "$($a.Tensors.Count) tensors against $($b.Tensors.Count)." }
            foreach ($t in $a.Tensors) {
                $mine = $t.Bytes(0, $t.Length); $u = $b.Find($t.Name) ?? $b.Find($t.Name + '_log'); if (!$u) { throw "$Other has no $($t.Name)." }
                $theirs = $u.Bytes(0, $u.Length); $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($mine)); $same = $hash -eq [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($theirs)); $off = $null
                if ($u.Name -ne $t.Name) { $off = 0; $x = $t.Floats(0, $t.Count()); $y = $u.Floats(0, $u.Count()); for ($i = 0; $i -lt $x.Length; $i++) { $off = [Math]::Max($off, [Math]::Abs([BitConverter]::SingleToInt32Bits([float]-[Math]::Exp($y[$i])) - [BitConverter]::SingleToInt32Bits($x[$i]))) } }
                [pscustomobject]@{ Tensor = $t.Name; Type = $t.Element.Name; Shape = $t.Dimensions -join 'x'; Bytes = $t.Length; SHA256 = $hash; Same = $same; Other = $u.Name; FadeOffBy = $off }
            }
        } finally { $b.Close() }
    } finally { $a.Close() }
}

if ($asked.Fetch) { Get-QwenFiles $asked.Folder 'bonsai-2.5-27b-gguf' }
$new = Convert-BonsaiGguf $asked.Folder $asked.Threads; $new
if ($Against) {
    $rows = @(Compare-Bonsai $new.Path $Against); if ($Table) { $rows | Export-Csv -LiteralPath $Table }
    $rows | Group-Object Type, Same | Select-Object Name, Count, @{ n = 'Bytes'; e = { ($_.Group | Measure-Object Bytes -Sum).Sum } }, @{ n = 'FadeOffBy'; e = { ($_.Group | Measure-Object FadeOffBy -Maximum).Maximum } }
}
