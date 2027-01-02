# What the feed-forward half's program is given for any of the 64 layers: its small tables, its passes, and the tiles in batches, each weight once; and an arena's head over several layers.
# Dot-source it after Feed.Program.ps1, ../bonsai-attention/AttentionCall.Layer.ps1 and PSC's kernels. $P, $A and $C are BonsaiPlain, AttentionPlain and AttentionCallPlain, as there.
# the gains of both norms with the signs in them, 16 bits each, and the largest of each
function New-FeedGains($file, [string]$layer, [byte[]]$given, [hashtable]$s, [type]$P, [type]$A) {
    $tops = @{}
    foreach ($one in @('Gains', "$layer.post_attention_layernorm.weight", 5120), @('Inner', '', 17408)) {
        $key, $name, $width = $one; $g = [double[]]::new($width); if ($name) { $g = [double[]]$P::Wide($file.Find($name).Floats(0, $width)) } else { [Array]::Fill($g, 1.0) }; $t = $file.Find("signs.$width").Bytes(0, $width); for ($i = 0; $i -lt $width; $i++) { if ($t[$i] -gt 127) { $g[$i] = -$g[$i] } }
        $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; $A::PutHalves($g, 32767 / $top, $given, $s[$key]); $tops[$key] = $top; if ($name) { $tops.Share = 100 * ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Average).Average / $top }
    }
    $tops
}
# the layer's floats: what 1 is worth in the sums of gate, up and down goes in
function Set-FeedNumbers([byte[]]$given, [hashtable]$s, [hashtable]$tops, [double]$gate, [double]$up, [double]$down, [switch]$Halves) {
    $numbers = @{ Gains = $tops.Gains * 32768 / 32767 / 32; Inner = $tops.Inner * 32768 / 32767 / 32; GateUnit = $gate * ($Halves ? 1024 : 1); InnerUnit = $gate * $up * ($Halves ? 1 : 1073741824); DownUnit = $down * 1048576; Share = $tops.Share }
    $at = $s.Numbers; foreach ($name in [FeedCall]::Numbers) { [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float]$numbers[$name])).CopyTo($given, $at); $at += 4 }
}
function New-FeedRecord($file, [int]$number, [type]$P, [type]$A, [type]$C, [int]$threads, [int]$Interval = 128) {
    $given = [byte[]]::new((Get-FeedStream $Interval)); $s = [FeedCall]::Small(); $layer = "model.language_model.layers.$number"; $all = Get-AttentionMatrices $file $number @('mlp.gate_proj', 'mlp.up_proj', 'mlp.down_proj') $P $threads -Weights
    $tops = New-FeedGains $file $layer $given $s $P $A
    if ($Interval -ne 128) {
        # one step an output for so many inputs, and down one for 1,024. They go in as 16 bits, and the sums come out in units that are larger for it.
        foreach ($name in 'gate_proj', 'up_proj', 'down_proj') {
            $m = $all["mlp.$name"]; $m.Sets = ($name -eq 'down_proj' ? 1024 : $Interval) / 128; $shared = [double[]]::new($m.S.Length)
            0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $m = $using:m; $of = $using:threads; $null = ($using:C)::Shared($m.T, $m.S, $m.Across, $m.Sets, [int][Math]::Floor($m.Outputs * $_ / $of), [int][Math]::Floor($m.Outputs * ($_ + 1) / $of), $using:shared) }
            $m.S = $shared; $bits = [int][Math]::Floor([Math]::Log2(65535 / [Linq.Enumerable]::Max($shared))); $m.Worth = [Math]::ScaleB(1.0, $bits); $m.Unit = 33 - $bits
        }
    }
    $unit = { param($name) [Math]::Pow(2, $all["mlp.$name"].Unit - 25) }; Set-FeedNumbers $given $s $tops (& $unit 'gate_proj') (& $unit 'up_proj') (& $unit 'down_proj')
    [GateKernels]::SiluTable().CopyTo($given, $s.Silu); [PairKernels]::Columns().CopyTo($given, $s.Columns); $table = [FeedCall]::Table($Interval); $form = [FeedCall]::Form($Interval); $many = $form.Tiles * $form.Batch; [Buffer]::BlockCopy($table, 0, $given, [FeedCall]::Passes, 4 * $table.Length)
    $order = [FeedCall]::Order(); $to = [FeedCall]::Stream; $n = 0; $work = [Collections.Generic.List[object]]::new()
    for ($pass = 0; $pass -lt $table.Length; $pass += 8) {
        $sets = $table[$pass + 4] -band 255; $batch = $many; $rest = $form.GateSteps; if ($table[$pass + 4] -shr 24) { $batch = $many * $sets / 8; $sets = 8; $rest = $form.PieceSteps }; $weights = $table[$pass + 2]
        for ($b = 0; $b -lt $table[$pass] / $form.Batch; $b++) { for ($i = 0; $i -lt $batch; $i++) { $one = $order[$n++]; $work.Add(@("mlp.$($one[0])_proj", $one[1], $one[2], $one[3], ($to + 1024 * $sets * $i), ($to + $weights + $rest * $i))) }; $to += $table[$pass + 1] }
    }
    if ($n -ne $order.Length) { throw 'The passes and the order differ.' }
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $work = $using:work; $of = $using:threads; $given = $using:given; $all = $using:all; for ($i = $_; $i -lt $work.Count; $i += $of) { $one = $work[$i]; $m = $all[$one[0]]; if ($m.Worth) { ($using:C)::LongTile($m.T, $m.S, $m.Worth, $m.Across, $one[1], $one[2], $one[3], $m.Sets, $given, $one[4], $one[5]) } else { ($using:C)::Tile($m.T, $m.S, $m.Least, $m.Across, $one[1], $one[2], $one[3], $given, $one[4], $one[5]) } } }
    , $given
}
# The same for Line.Program.ps1: tiles in the order in which they run, each with its 2-bit weights, its sets' scales as bytes, and its coefficients
function New-LineRecord($file, [int]$number, [type]$P, [type]$A, [type]$C, [int]$threads) {
    $given = [byte[]]::new((Get-LineStream)); $s = [FeedCall]::Small(); $layer = "model.language_model.layers.$number"; $all = Get-AttentionMatrices $file $number @('mlp.gate_proj', 'mlp.up_proj', 'mlp.down_proj') $P $threads -Weights; $tops = New-FeedGains $file $layer $given $s $P $A
    foreach ($name in @($all.Keys)) {
        # A sum times its output's largest step is what 16 bits have to hold, and it isn't larger than the length of the codes times the length of the weights. What is larger than $far allows stays at the end of the range.
        # Codes have a root mean square of about 28. Down has sums that are nearly as large as both lengths allow, so there it's 45, and an output with shorter weights gets numbers that are 2, 4, ... times as fine: the hands add
        # them with a shift for each output. Gate's and up's outputs share one unit for SiLU and the product; over four texts their sums used up to 10.4 of these 16, and up of layer 42 14.9. Half of the range is for the rest of a scale, 1/2 to 1, which the
        # hands multiply by.
        $m = $all[$name]; $m.Top = [double[]]::new($m.Outputs); $null = $C::Tops($m.S, $m.Across, $m.Top); $sets, $far = $name -eq 'mlp.down_proj' ? @(8, 45) : @(40, ($number -eq 42 -and $name -eq 'mlp.up_proj' ? 24 : 16)); $long = [double[]]::new($m.Outputs)
        0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $m = $using:m; ($using:C)::Lengths($m.T, $m.S, $m.Top, $m.Across, $using:sets, [int]($m.Outputs * $_ / $using:threads), [int]($m.Outputs * ($_ + 1) / $using:threads), $using:long) }
        $longest = [Linq.Enumerable]::Max([double[]]$long); $m.Worth = 16383 / ($far * [Math]::Sqrt(128 * $sets) * $longest); $m.One = 1 / (127 * $m.Worth); $m.Words = [int[]]::new($m.Outputs); $m.Scales = [double[]]::new($m.Outputs)
        for ($n = 0; $n -lt $m.Outputs; $n++) { $m.Words[$n] = [HalfKernels]::Word($m.Top[$n] * $m.Worth, $far * [Math]::Sqrt(128 * $sets) * $long[$n] / $m.Top[$n], ($sets -eq 8)); $m.Scales[$n] = [HalfKernels]::Scale($m.Words[$n]) }
    }
    Set-FeedNumbers $given $s $tops $all['mlp.gate_proj'].One $all['mlp.up_proj'].One $all['mlp.down_proj'].One -Halves; [HalfKernels]::SiluTable().CopyTo($given, $s.Silu); [ShortKernels]::Table().CopyTo($given, $s.Columns); [UnpackKernels]::Table().CopyTo($given, [LineCall]::Masks); [TightKernels]::Table($false, $true).CopyTo($given, [LineCall]::Signed)
    $jobs = [LineCall]::Jobs_(); [Buffer]::BlockCopy($jobs, 0, $given, [LineCall]::JobsAt, 4 * $jobs.Length); $n = 0; foreach ($one in [LineCall]::Batches_()) { [Buffer]::BlockCopy($one, 0, $given, [LineCall]::BatchesAt + 16 * $n++, 16) }
    $order = [FeedCall]::Order(); $at = [LineCall]::Stream; $i = 0; $work = [Collections.Generic.List[object]]::new()
    foreach ($job in $jobs) { $pieces = $job -shr 24; $one = $order[$i]; $sets = $pieces ? 8 * $pieces : 40; $i += $pieces ? $pieces : 1; $work.Add(@("mlp.$($one[0])_proj", $one[1], $one[2], $sets, ($pieces ? 8 : 40), $at, ($at + 1024 * $sets), ($at + 1056 * $sets))); $at += [LineCall]::JobBytes($pieces) }
    if ($i -ne $order.Length) { throw 'The jobs and the order differ.' }
    # the signs of down's inputs go into up's weights, and down's inputs stand in the order in which the 16-bit transform leaves them
    $all['mlp.up_proj'].Signs = $file.Find('signs.17408').Bytes(0, 17408); $all['mlp.gate_proj'].Signs = $all['mlp.down_proj'].Signs = [byte[]]::new(0)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $work = $using:work; $of = $using:threads; $given = $using:given; $all = $using:all; for ($i = $_; $i -lt $work.Count; $i += $of) { $one = $work[$i]; $m = $all[$one[0]]; ($using:C)::ByteTile($m.T, $m.S, $m.Top, $m.Words, $m.Scales, $m.Across, $one[1], $one[2], $one[3], $one[4], $given, $one[5], $one[6], $one[7], $true, [byte[]]$m.Signs) } }
    , $given
}
# The first 4,096 bytes of an arena that holds these layers one behind the other, as ../bonsai-weight-pack/BonsaiPack.ps1 writes them
function New-FeedArenaHead([int[]]$numbers, [int]$bytes, [switch]$Line) {
    $made = [byte[]]::new(4096); [Buffer]::BlockCopy([int[]]@([FeedCall]::Arena, 0, 1, $numbers.Length, (4096 + $numbers.Length * $bytes)), 0, $made, 0, 20)
    for ($i = 0; $i -lt $numbers.Length; $i++) { [Buffer]::BlockCopy([int[]]@($numbers[$i], [int]($numbers[$i] % 4 -eq 3), (4096 + $i * $bytes), $bytes, ($Line ? [LineCall]::JobsAt : [FeedCall]::Passes), ($Line ? [LineCall]::Stream : [FeedCall]::Stream), [FeedCall]::Tiles, [FeedCall]::SmallBytes), 0, $made, 128 + 32 * $i, 32) }; , $made
}
