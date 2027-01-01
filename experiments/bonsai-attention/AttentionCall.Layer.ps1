# A full attention layer's record for the one-call program, for any of the 16: its small tables, a line for each pass, and the tiles in batches; and an arena's head over several of them.
# Dot-source it after AttentionCall.Program.ps1, where PSC's GateKernels and the Safetensors reader (qwen/Qwen.ps1, Import-Qwen) are loaded. $P, $A and $C are BonsaiPlain (../bonsai-layer-reference),
# AttentionPlain and AttentionCallPlain. ../bonsai-weight-pack lays out the whole model in the same form and can take New-AttentionSmall for the tables.

# How many of a kept value's 16 bits stand behind the point, layer 3 first: the largest number that fits is 32,767 over 2 to that, and a larger one is kept as that. README.md, "The later layers' values".
$script:AttentionValueBits = [int[]]@(10, 9, 9, 9, 9, 9, 8, 8, 8, 8, 8, 8, 8, 7, 6, 6)
function Get-AttentionValueBits([int]$number) { $script:AttentionValueBits[$number -shr 2] }

# The matrices that $names say, with their powers of two; with -Weights the weights too, as -1, 0 and 1
function Get-AttentionMatrices($file, [int]$number, [string[]]$names, [type]$P, [int]$threads, [switch]$Weights) {
    $made = @{}; foreach ($name in $names) {
        $t = $file.Find("model.language_model.layers.$number.$name.weight"); $m = @{ Outputs = [int]$t.Dimensions[0]; Across = [int]$t.Dimensions[1]; Raw = $t.Bytes(0, $t.Length) }; $m.S = $P::Scales($m.Raw, $m.Outputs * $m.Across); $m.Least = [int[]]::new($m.Outputs); $null = $P::Least($m.S, $m.Across, $m.Least)
        # Attention: each output has its own power of two, and Align takes them to the largest. Feed forward: one for the whole matrix, the smallest, so that there is nothing to align; the steps still fit 16 bits.
        if ($name -like 'mlp.*') { $m.Unit = [int]($m.Least | Measure-Object -Minimum).Minimum; [Array]::Fill([int[]]$m.Least, [int]$m.Unit) } else { $m.Unit = ($m.Least | Measure-Object -Maximum).Maximum }
        if ($Weights) { $m.T = [sbyte[]]::new([long]$m.Outputs * 128 * $m.Across); 0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $m = $using:m; $of = $using:threads; ($using:P)::Codes($m.Raw, $m.Across, $m.T, [int][Math]::Floor($m.Outputs * $_ / $of), [int][Math]::Floor($m.Outputs * ($_ + 1) / $of)) } }
        $made[$name] = $m
    }
    $made
}

# The small tables, [AttentionCall]::Tiles bytes. $matrices: Get-AttentionMatrices', without the feed forward's when only the attention half is wanted, and the other way round
function New-AttentionSmall($file, [int]$number, [hashtable]$matrices, [type]$P, [type]$A, [int]$bits = (Get-AttentionValueBits $number)) {
    $given = [byte[]]::new([AttentionCall]::Tiles); $s = [AttentionCall]::Small(); $layer = "model.language_model.layers.$number"; $tops = @{}; $heads = $null -ne $matrices['self_attn.q_proj']
    foreach ($one in @('N1', 'input_layernorm', 5120, $true), @('N2', 'post_attention_layernorm', 5120, $true), @('E', '', 6144, $true), @('Inner', '', 17408, $true), @('Ask', 'self_attn.q_norm', 256, $false, 'AskGains'), @('Key', 'self_attn.k_norm', 256, $false, 'KeyGains')) {
        $key, $name, $width, $signs, $at = $one; if (!$heads -and $key -notin 'N2', 'Inner') { $tops[$key] = 1.0; continue }; $g = [double[]]::new($width); if ($name) { $g = [double[]]$P::Wide($file.Find("$layer.$name.weight").Floats(0, $width)) } else { [Array]::Fill($g, 1.0) }
        if ($signs) { $t = $file.Find("signs.$width").Bytes(0, $width); for ($i = 0; $i -lt $width; $i++) { if ($t[$i] -gt 127) { $g[$i] = -$g[$i] } } }
        $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; $A::PutHalves($g, 32767 / $top, $given, $s[$at ?? $key]); $tops[$key] = $top
    }
    # a key's or a query's number is never above 16 times the largest gain, and a score never above 256 times both: below 64 and 2,048 the program's fixed units hold whatever comes in
    if ($heads) { if (16 * [Math]::Max($tops.Ask, $tops.Key) -ge 64 -or 256 * $tops.Ask * $tops.Key -ge 2048) { throw "Layer ${number}: the gains of queries and keys are too large for the program's units." }
        foreach ($one in @('Keys', 'self_attn.k_proj'), @('Values', 'self_attn.v_proj'), @('Asks', 'self_attn.q_proj'), @('Joined', 'self_attn.o_proj')) { $m = $matrices[$one[1]]; [Buffer]::BlockCopy([int[]]$m.Least.ForEach({ $m.Unit - $_ }), 0, $given, $s[$one[0]], 4 * $m.Outputs) } }
    $unit = { param($name) $matrices[$name] ? $matrices[$name].Unit - 25 : 0 }
    $numbers = @{ AskUnit = [Math]::Pow(2, (& $unit 'self_attn.q_proj')); ValueUnit = [Math]::Pow(2, $bits + (& $unit 'self_attn.v_proj')); ReadUnit = [Math]::Pow(2, -15 - $bits); JoinedUnit = [Math]::Pow(2, (& $unit 'self_attn.o_proj') + 20); GateUnit = [Math]::Pow(2, (& $unit 'mlp.gate_proj')); InnerUnit = [Math]::Pow(2, (& $unit 'mlp.gate_proj') + (& $unit 'mlp.up_proj') + 30); DownUnit = [Math]::Pow(2, (& $unit 'mlp.down_proj') + 20) }
    foreach ($name in 'N1', 'N2', 'E', 'Inner') { $numbers[$name] = $tops[$name] * 32768 / 32767 / 32 }; foreach ($name in 'Ask', 'Key') { $numbers[$name] = 512 * $tops[$name] * 32768 / 32767 }
    $at = 0; foreach ($name in [AttentionCall]::Numbers) { [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float]$numbers[$name])).CopyTo($given, $at); $at += 4 }
    [GateKernels]::SiluTable().CopyTo($given, $s.Silu)
    # the matrix unit's output columns: low and high bytes of the sums, New-DownloopFixture.ps1's
    $n = 0; foreach ($e in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($given, $s.Columns + 256 * $n + 4 * $column) }; $n++ }
    , $given
}

# The whole record, Get-AttentionCallStream's bytes
function New-AttentionRecord($file, [int]$number, [string]$part, [type]$P, [type]$A, [type]$C, [int]$threads, [int]$bits = (Get-AttentionValueBits $number)) {
    $order = [AttentionCall]::Passes($part); $given = [byte[]]::new((Get-AttentionCallStream $part)); $matrices = Get-AttentionMatrices $file $number @($order | ForEach-Object { $_[0] } | Select-Object -Unique) $P $threads -Weights
    (New-AttentionSmall $file $number $matrices $P $A $bits).CopyTo($given, 0); $to = [AttentionCall]::Stream; $n = 0; $work = [Collections.Generic.List[object]]::new()
    # a pass's line, 4 bytes each: jobs, a batch's bytes, its weights' bytes, a job's bytes of steps and seeds, where the codes and N are, N's bytes from row to row, and sets a tile, tiles a job, the stage and which table of row numbers in 8 bits each
    foreach ($one in $order) {
        $name, $first, $count, $from, $sets, $codes, $n_, $apart, $stage, $into = $one; $each = [AttentionCall]::Together($one); $batch = 2 * $each; $weights = 1024 * $sets * $batch; $rest = 64 * $sets + 128
        [Buffer]::BlockCopy([int[]]@(($count / $each), ($weights + $batch * $rest), $weights, ($each * $rest), $codes, $n_, $apart, ($sets + ($each -shl 8) + ($stage -shl 16) + (([int]$into) -shl 24))), 0, $given, [AttentionCall]::Tiles + 32 * $n++, 32)
        for ($i = 0; $i -lt $count; $i++) { $in = $i % $batch; $work.Add(@($name, ($first + 32 * $i), $from, $sets, ($to + 1024 * $sets * $in), ($to + $weights + $rest * $in))); if ($in -eq $batch - 1) { $to += $weights + $batch * $rest } }
    }
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $work = $using:work; $of = $using:threads; $given = $using:given; $all = $using:matrices; for ($i = $_; $i -lt $work.Count; $i += $of) { $one = $work[$i]; $m = $all[$one[0]]; ($using:C)::Tile($m.T, $m.S, $m.Least, $m.Across, $one[1], $one[2], $one[3], $given, $one[4], $one[5]) } }
    , $given
}

# The first 4,096 bytes of an arena that holds these attention layers one behind the other, each $bytes long and with $tiles tiles, as ../bonsai-weight-pack/BonsaiPack.ps1 writes them
function New-AttentionArenaHead([int[]]$numbers, [int]$bytes, [int]$tiles) {
    $made = [byte[]]::new(4096); [Buffer]::BlockCopy([int[]]@([AttentionCall]::Arena, 0, 1, $numbers.Length, (4096 + $numbers.Length * $bytes)), 0, $made, 0, 20)
    for ($i = 0; $i -lt $numbers.Length; $i++) { [Buffer]::BlockCopy([int[]]@($numbers[$i], [AttentionCall]::Kind, (4096 + $i * $bytes), $bytes, [AttentionCall]::Tiles, [AttentionCall]::Stream, $tiles, [AttentionCall]::Tiles), 0, $made, 128 + 32 * $i, 32) }; , $made
}
