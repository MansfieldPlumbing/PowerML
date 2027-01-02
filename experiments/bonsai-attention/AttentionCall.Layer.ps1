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
    # the matrix unit's output columns: bytes 0 and 1 of a tile's sums, and for numbers by numbers byte 2 too
    [PairKernels]::Columns().CopyTo($given, $s.Columns)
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
function New-AttentionArenaHead([int[]]$numbers, [int]$bytes, [int]$tiles, [switch]$Line) {
    $made = [byte[]]::new(4096); [Buffer]::BlockCopy([int[]]@([AttentionCall]::Arena, 0, 1, $numbers.Length, (4096 + $numbers.Length * $bytes)), 0, $made, 0, 20)
    for ($i = 0; $i -lt $numbers.Length; $i++) { [Buffer]::BlockCopy([int[]]@($numbers[$i], [AttentionCall]::Kind, (4096 + $i * $bytes), $bytes, ($Line ? 0 : [AttentionCall]::Tiles), ($Line ? [AttentionLine]::Stream : [AttentionCall]::Stream), $tiles, ($Line ? [AttentionLine]::Stream : [AttentionCall]::Tiles)), 0, $made, 128 + 32 * $i, 32) }; , $made
}

# The record for AttentionLine.Program.ps1, [AttentionLine]::RecordBytes(): small tables, and the jobs in the order in which they run, each its 2-bit weights, its sets' scales as bytes, and the unit's output tables
function New-AttentionLineRecord($file, [int]$number, [type]$P, [type]$A, [type]$C, [int]$threads, [int]$bits = (Get-AttentionValueBits $number)) {
    $given = [byte[]]::new([AttentionLine]::RecordBytes()); $s = [AttentionLine]::Small(); $layer = "model.language_model.layers.$number"; $tops = @{}; $all = Get-AttentionMatrices $file $number @('self_attn.k_proj', 'self_attn.v_proj', 'self_attn.q_proj', 'self_attn.o_proj') $P $threads -Weights
    foreach ($one in @('Gains', 'input_layernorm', 5120), @('AskGains', 'self_attn.q_norm', 256), @('KeyGains', 'self_attn.k_norm', 256)) {
        $key, $name, $width = $one; $g = [double[]]$P::Wide($file.Find("$layer.$name.weight").Floats(0, $width)); $sizes = $g.ForEach({ [Math]::Abs($_) }); $top = ($sizes | Measure-Object -Maximum).Maximum; $tops[$key] = $top; $tops.Share = $tops.Share ?? (100 * ($sizes | Measure-Object -Average).Average / $top)
        if ($width -ne 256) { $t = $file.Find("signs.$width").Bytes(0, $width); for ($i = 0; $i -lt $width; $i++) { if ($t[$i] -gt 127) { $g[$i] = -$g[$i] } } }; $A::PutHalves($g, 32767 / $top, $given, $s[$key])
    }
    if (16 * [Math]::Max($tops.AskGains, $tops.KeyGains) -ge 64 -or 256 * $tops.AskGains * $tops.KeyGains -ge 2048) { throw "Layer ${number}: the gains of queries and keys are too large for the program's units." }
    # A sum times its output's largest step is what 16 bits have to hold, as in ../bonsai-feed/Feed.Layer.ps1: so many times the length of the longest weights, for codes with a root mean square of 1, and what is larger stays at the end of the
    # range. Queries and keys go over their root mean square, so each head of 256 outputs has a unit of its own, and so have the gates. Over the reference's 128 rows the 16 layers' sums used up to 12.2 of k's 20 and 9.9 of v's 20, 8 of q's 16 and
    # 4.8 of the gates' 12. For o as for the feed-forward half's last matrix.
    foreach ($name in @($all.Keys)) {
        $m = $all[$name]; $m.Top = [double[]]::new($m.Outputs); $null = $C::Tops($m.S, $m.Across, $m.Top); $last = $name -like '*.o_proj'; $sets = $last ? 8 : 40; $long = [double[]]::new($m.Outputs)
        0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $m = $using:m; ($using:C)::Lengths($m.T, $m.S, $m.Top, $m.Across, $using:sets, [int]($m.Outputs * $_ / $using:threads), [int]($m.Outputs * ($_ + 1) / $using:threads), $using:long) }
        $m.Words = [int[]]::new($m.Outputs); $m.Scales = [double[]]::new($m.Outputs); $of = $name -match 'k_proj|q_proj' ? 256 : $m.Outputs; $m.One = [double[]]::new($m.Outputs / $of)
        for ($h = 0; $h -lt $m.One.Length; $h++) {
            $far = $last ? 45 : $name -like '*.q_proj' ? ($h -band 1 ? 12 : 16) : 20; $longest = [Linq.Enumerable]::Max([double[]]$long[($h * $of)..($h * $of + $of - 1)]); $worth = 16383 / ($far * [Math]::Sqrt(128 * $sets) * $longest); $m.One[$h] = 1 / (127 * $worth)
            for ($n = $h * $of; $n -lt ($h + 1) * $of; $n++) { $m.Words[$n] = [HalfKernels]::Word($m.Top[$n] * $worth, $far * [Math]::Sqrt(128 * $sets) * $long[$n] / $m.Top[$n], $last); $m.Scales[$n] = [HalfKernels]::Scale($m.Words[$n]) }
        }
    }
    # a query's or a key's number is worth 1 / 512
    $numbers = @{ Gains = $tops.Gains * 32768 / 32767 / 32; Share = $tops.Share; Ask = 1024 * $tops.AskGains * 32768 / 32767; Key = 1024 * $tops.KeyGains * 32768 / 32767; ValueUnit = $all['self_attn.v_proj'].One[0] * [Math]::Pow(2, $bits); ReadUnit = [Math]::Pow(2, -15 - $bits); JoinedUnit = $all['self_attn.o_proj'].One[0] * 1048576 }
    $at = $s.Numbers; foreach ($name in [AttentionLine]::Names) { [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float]$numbers[$name])).CopyTo($given, $at); $at += 4 }
    foreach ($group in 0..3) { foreach ($head in 0..5) { [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float](1024 * $all['self_attn.q_proj'].One[2 * (6 * $group + $head) + 1]))).CopyTo($given, $s.Gates + 32 * $group + 4 * $head) } }
    [UnpackKernels]::Table().CopyTo($given, $s.Masks); [TightKernels]::Table($false, $true).CopyTo($given, $s.Signed); [PairKernels]::Columns().CopyTo($given, $s.Columns); [ShortKernels]::Table().CopyTo($given, $s.Shorts); [AttendKernels]::GateTable().CopyTo($given, $s.Sigmoid)
    # the signs of o's inputs go into the gates' answers; o's inputs, and x's, stand in the order in which the 16-bit transform leaves them
    $t = $file.Find('signs.6144').Bytes(0, 6144); $signs = [int[]]::new(6144); for ($i = 0; $i -lt 6144; $i++) { $signs[$i] = $t[$i] -gt 127 ? -2147385343 : 2147450879 }; [Buffer]::BlockCopy($signs, 0, $given, $s.Signs, 24576)
    $work = [Collections.Generic.List[object]]::new(); $at = [AttentionLine]::Stream
    foreach ($one in @('self_attn.k_proj', 32), @('self_attn.v_proj', 32), @('self_attn.q_proj', 384)) { for ($i = 0; $i -lt $one[1]; $i++) { $work.Add(@($one[0], (32 * $i), 0, 40, 40, $at, ($at + 40960), ($at + 42240))); $at += [AttentionLine]::LongJob } }
    foreach ($half in 0, 1) { for ($i = 0; $i -lt 160; $i++) { $work.Add(@('self_attn.o_proj', (32 * $i), (24 * $half), 24, 8, $at, ($at + 24576), ($at + 25344))); $at += [AttentionLine]::PieceJob } }
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $work = $using:work; $of = $using:threads; $given = $using:given; $all = $using:all; for ($i = $_; $i -lt $work.Count; $i += $of) { $one = $work[$i]; $m = $all[$one[0]]; ($using:C)::ByteTile($m.T, $m.S, $m.Top, $m.Words, $m.Scales, $m.Across, $one[1], $one[2], $one[3], $one[4], $given, $one[5], $one[6], $one[7], $true, [byte[]]::new(0)) } }
    , $given
}
