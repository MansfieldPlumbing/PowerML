# What the tables' program is given for a recurrent layer. Dot-source it after Tables.Program.ps1, ../bonsai-attention/AttentionCall.Layer.ps1 and PSC's kernels. $P, $A, $C and $T are BonsaiPlain, AttentionPlain, AttentionCallPlain and TablesPlain.
function New-TablesRecord($file, [int]$number, [type]$P, [type]$A, [type]$C, [type]$T, [int]$threads) {
    if ($number % 4 -eq 3) { throw "Layer $number has full attention." }
    $given = [byte[]]::new([TablesCall]::Given()); $layer = "model.language_model.layers.$number"; $numbers = { param($name) $of = $file.Find("$layer.$name.weight") ?? $file.Find("$layer.$name"); , [double[]]$P::Wide($of.Floats(0, $of.Count())) }
    $word = { param([int]$at, $value) [BitConverter]::GetBytes($value -is [int] ? $value : [BitConverter]::SingleToInt32Bits([float]$value)).CopyTo($given, [TablesCall]::Numbers + $at) }; $bits = { param([double[]]$tops) [int][Math]::Floor([Math]::Log2(65535 / [Linq.Enumerable]::Max($tops))) }
    # the norm's gains with the signs in them, tables
    $signs = $file.Find('signs.5120').Bytes(0, 5120); $g = & $numbers 'input_layernorm'; for ($i = 0; $i -lt 5120; $i++) { if ($signs[$i] -gt 127) { $g[$i] = -$g[$i] } }; $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; $A::PutHalves($g, 32767 / $top, $given, [TablesCall]::Gains); & $word 0 ($top * 32768 / 32767 / 32)
    [GateKernels]::SiluTable().CopyTo($given, [TablesCall]::Silu); [UnpackKernels]::Table().CopyTo($given, [TablesCall]::Masks); foreach ($n in 0..2) { for ($i = 0; $i -lt 32; $i++) { [BitConverter]::GetBytes([uint32]((20 - 8 * $n) -shl 10)).CopyTo($given, [TablesCall]::Columns + 256 * $n + 4 * $i) } }
    # the recurrence: Fades' numbers for 48 keeps and 48 rates, and for each column of a head what 1 of its side numbers is worth, with its gain and out_proj's sign in it
    $to = [TablesCall]::Recur; [RecurrenceKernels]::Constants().CopyTo($given, $to); $speed = & $numbers 'linear_attn.A'; $shift = & $numbers 'linear_attn.dt_bias'; $gain = & $numbers 'linear_attn.norm'; $turn = $file.Find('signs.6144').Bytes(0, 6144)
    for ($i = 0; $i -lt 48; $i++) { if ($speed[$i] -ge 0) { throw 'A table would grow.' }; [BitConverter]::GetBytes([int][Math]::Round([Math]::ScaleB($shift[$i], 24))).CopyTo($given, $to + [RecurCall]::Layer + 4 * $i); [BitConverter]::GetBytes([float][Math]::ScaleB(-$speed[$i] / [Math]::Log(2), 24)).CopyTo($given, $to + [RecurCall]::Layer + 384 + 4 * $i); [BitConverter]::GetBytes([int]-1).CopyTo($given, $to + [RecurCall]::Layer + 768 + 4 * $i) }
    for ($i = 0; $i -lt 6144; $i++) { $v = [Math]::ScaleB($gain[$i -band 127], -13); [BitConverter]::GetBytes([float]($turn[$i] -gt 127 ? -$v : $v)).CopyTo($given, $to + [RecurCall]::Gains + 4 * $i) }
    for ($i = 0; $i -lt 32; $i++) { [BitConverter]::GetBytes([int]0x3C00).CopyTo($given, [RecurCall]::Output + 4 * $i) }
    # fade and rate, turned as the rows are, so that they take the same codes
    $dense = [double[]]$P::Spin([double[]]((& $numbers 'linear_attn.in_proj_a') + (& $numbers 'linear_attn.in_proj_b')), [double[]]$signs.ForEach({ $_ -gt 127 ? -1 : 1 })); $tops = [double[]]::new(96); for ($n = 0; $n -lt 96; $n++) { $tops[$n] = [Linq.Enumerable]::Max([double[]]$dense[(5120 * $n)..(5120 * $n + 5119)].ForEach({ [Math]::Abs($_) })) }
    $b = & $bits $tops; & $word 12 ([Math]::ScaleB(1, 12 - $b) / 127); foreach ($t_ in 0..2) { $at = [TablesCall]::Dense + $t_ * ([TablesCall]::TileBytes + [TablesCall]::Coefs); $T::Dense($dense, 96, 32 * $t_, [Math]::ScaleB(1, $b), $given, $at, $at + [TablesCall]::TileBytes) }
    # the filter's weights: 16 bits under one power of two
    $taps = & $numbers 'linear_attn.conv1d'; $most = [Linq.Enumerable]::Max([double[]]$taps.ForEach({ [Math]::Abs($_) })); $exponent = [Math]::ILogB($most * 32768 / 32767) + 1; & $word 16 ([int]$exponent); foreach ($at in 20, 24, 28) { & $word $at ([int]-24) }; & $word 124 ([int][TablesCall]::Magic)
    $all = Get-AttentionMatrices $file $number @('linear_attn.in_proj_qkv', 'linear_attn.in_proj_z') $P $threads -Weights; $n = 4
    foreach ($name in 'linear_attn.in_proj_qkv', 'linear_attn.in_proj_z') { $m = $all[$name]; $m.Top = [double[]]::new($m.Outputs); $null = $C::Tops($m.S, $m.Across, $m.Top); $b = & $bits $m.Top; $m.Words = [int[]]$m.Top.ForEach({ [Math]::Round([Math]::ScaleB($_, $b)) }); $m.Ones = [double[]]::new($m.Outputs); [Array]::Fill($m.Ones, 1.0); & $word $n ([Math]::ScaleB(1, 12 - $b) / 127); $n += 4 }
    # the tiles in the order in which they run
    $work = foreach ($i in 3..([TablesCall]::Tiles - 1)) {
        $m = $i + 29; $head = ($m -shr 5) - 1; $eighth = ($m -band 31) -shr 2; $part = $m -band 3; $at = [TablesCall]::Stream + ($i - 3) * [TablesCall]::PairBytes / 2
        $tile = switch ($eighth) { 0 { 4 * $head } 1 { 64 + 4 * $head } { $_ -in 2, 3, 4 } { 128 + 4 * (3 * $head + $_ - 2) } default { 4 * (3 * $head + $_ - 5) } }; , @(($eighth -gt 4 ? 'linear_attn.in_proj_z' : 'linear_attn.in_proj_qkv'), (32 * ($tile + $part)), $at)
    }
    $scales_ = [TablesCall]::Codes; $coefs_ = [TablesCall]::Codes + [TablesCall]::Scales; $work = @($work)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel {
        $work = $using:work; $of = $using:threads; $given = $using:given; $all = $using:all; $T = $using:T; $C = $using:C; $scales = $using:scales_; $coefs = $using:coefs_; $none = [byte[]]::new(0)
        for ($i = $_; $i -lt $work.Count; $i += $of) { $name, $first, $at = $work[$i]; $m = $all[$name]; $C::ByteTile($m.T, $m.S, $m.Top, $m.Words, $m.Ones, $m.Across, $first, 0, 40, 40, $given, $at, $at + $scales, $at + $coefs, $false, $none); $T::Less($given, $at, $at + $scales, $at + $coefs); if ($name -like '*qkv') { $T::Taps($using:taps, $first, 15 - $using:exponent, $given, $at + $coefs + 256) } }
    }
    , $given
}
# What the program of out_proj is given (Out.Program.ps1). Outputs, units and offsets are as ../bonsai-feed/Feed.Layer.ps1 has them for down, whose sums of 1,024 inputs these are like
function New-OutRecord($file, [int]$number, [type]$P, [type]$C, [int]$threads) {
    if ($number % 4 -eq 3) { throw "Layer $number has full attention." }
    $given = [byte[]]::new([OutCall]::Given()); [ShortKernels]::Table().CopyTo($given, [OutCall]::Short)
    # the codes' order is the PSC's that builds the program, for this record only
    $C::Order = [int[]]@(0..127 | ForEach-Object { [ShortKernels]::Column($_) }); $name = 'linear_attn.out_proj'; $m = (Get-AttentionMatrices $file $number @($name) $P $threads -Weights)[$name]; if ($m.Outputs -ne 5120 -or $m.Across -ne 48) { throw "$name has another shape." }
    $m.Top = [double[]]::new($m.Outputs); $null = $C::Tops($m.S, $m.Across, $m.Top); $far = 45; $long = [double[]]::new($m.Outputs)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $m = $using:m; ($using:C)::Lengths($m.T, $m.S, $m.Top, $m.Across, 8, [int]($m.Outputs * $_ / $using:threads), [int]($m.Outputs * ($_ + 1) / $using:threads), $using:long) }
    $worth = 16383 / ($far * 32 * [Linq.Enumerable]::Max([double[]]$long)); $m.Words = [int[]]::new($m.Outputs); $m.Scales = [double[]]::new($m.Outputs)
    for ($n = 0; $n -lt $m.Outputs; $n++) { $m.Words[$n] = [HalfKernels]::Word($m.Top[$n] * $worth, $far * 32 * $long[$n] / $m.Top[$n], $true); $m.Scales[$n] = [HalfKernels]::Scale($m.Words[$n]) }
    [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float](1048576 / (127 * $worth)))).CopyTo($given, [OutCall]::Numbers); [BitConverter]::GetBytes([OutCall]::Magic).CopyTo($given, [OutCall]::Numbers + 124); [UnpackKernels]::Table().CopyTo($given, [OutCall]::Masks)
    $sizes = [OutCall]::Jobs, [OutCall]::Stream, [OutCall]::JobBytes, [OutCall]::Codes, ([OutCall]::Codes + [OutCall]::Scales)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel {
        $m = $using:m; $given = $using:given; $C = $using:C; $none = [byte[]]::new(0); $jobs, $stream, $bytes, $parts, $tables = $using:sizes
        for ($i = $_; $i -lt $jobs; $i += $using:threads) { $at = $stream + $i * $bytes; $C::ByteTile($m.T, $m.S, $m.Top, $m.Words, $m.Scales, $m.Across, 32 * ($i % 160), ($i -lt 160 ? 0 : 24), 24, 8, $given, $at, $at + $parts, $at + $tables, $true, $none) }
    }
    $C::Order = $null
    , $given
}
