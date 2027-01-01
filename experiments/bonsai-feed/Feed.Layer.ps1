# What the feed-forward half's program is given for any of the 64 layers: its small tables, its passes, and the tiles in batches, each weight once; and an arena's head over several layers.
# Dot-source it after Feed.Program.ps1, ../bonsai-attention/AttentionCall.Layer.ps1 and PSC's kernels. $P, $A and $C are BonsaiPlain, AttentionPlain and AttentionCallPlain, as there.
function New-FeedRecord($file, [int]$number, [type]$P, [type]$A, [type]$C, [int]$threads) {
    $given = [byte[]]::new((Get-FeedStream)); $s = [FeedCall]::Small(); $layer = "model.language_model.layers.$number"; $all = Get-AttentionMatrices $file $number @('mlp.gate_proj', 'mlp.up_proj', 'mlp.down_proj') $P $threads -Weights; $tops = @{}
    foreach ($one in @('Gains', "$layer.post_attention_layernorm.weight", 5120), @('Inner', '', 17408)) {
        $key, $name, $width = $one; $g = [double[]]::new($width); if ($name) { $g = [double[]]$P::Wide($file.Find($name).Floats(0, $width)) } else { [Array]::Fill($g, 1.0) }; $t = $file.Find("signs.$width").Bytes(0, $width); for ($i = 0; $i -lt $width; $i++) { if ($t[$i] -gt 127) { $g[$i] = -$g[$i] } }
        $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; $A::PutHalves($g, 32767 / $top, $given, $s[$key]); $tops[$key] = $top
    }
    $unit = { param($name) $all["mlp.$name"].Unit - 25 }; $numbers = @{ Gains = $tops.Gains * 32768 / 32767 / 32; Inner = $tops.Inner * 32768 / 32767 / 32; GateUnit = [Math]::Pow(2, (& $unit 'gate_proj')); InnerUnit = [Math]::Pow(2, (& $unit 'gate_proj') + (& $unit 'up_proj') + 30); DownUnit = [Math]::Pow(2, (& $unit 'down_proj') + 20) }
    $at = $s.Numbers; foreach ($name in [FeedCall]::Numbers) { [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float]$numbers[$name])).CopyTo($given, $at); $at += 4 }
    [GateKernels]::SiluTable().CopyTo($given, $s.Silu); [PairKernels]::Columns().CopyTo($given, $s.Columns); $table = [FeedCall]::Table(); [Buffer]::BlockCopy($table, 0, $given, [FeedCall]::Passes, 4 * $table.Length)
    $order = [FeedCall]::Order(); $to = [FeedCall]::Stream; $n = 0; $work = [Collections.Generic.List[object]]::new()
    for ($pass = 0; $pass -lt $table.Length; $pass += 8) {
        $sets = $table[$pass + 4] -band 255; $batch = 2; if ($table[$pass + 4] -shr 24) { $batch = $sets / 4; $sets = 8 }; $weights = $table[$pass + 2]; $rest = 64 * $sets + 128
        for ($b = 0; $b -lt $table[$pass] / 2; $b++) { for ($i = 0; $i -lt $batch; $i++) { $one = $order[$n++]; $work.Add(@("mlp.$($one[0])_proj", $one[1], $one[2], $one[3], ($to + 1024 * $sets * $i), ($to + $weights + $rest * $i))) }; $to += $table[$pass + 1] }
    }
    if ($n -ne $order.Length) { throw 'The passes and the order differ.' }
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $work = $using:work; $of = $using:threads; $given = $using:given; $all = $using:all; for ($i = $_; $i -lt $work.Count; $i += $of) { $one = $work[$i]; $m = $all[$one[0]]; ($using:C)::Tile($m.T, $m.S, $m.Least, $m.Across, $one[1], $one[2], $one[3], $given, $one[4], $one[5]) } }
    , $given
}
# The first 4,096 bytes of an arena that holds these layers one behind the other, as ../bonsai-weight-pack/BonsaiPack.ps1 writes them
function New-FeedArenaHead([int[]]$numbers, [int]$bytes) {
    $made = [byte[]]::new(4096); [Buffer]::BlockCopy([int[]]@([FeedCall]::Arena, 0, 1, $numbers.Length, (4096 + $numbers.Length * $bytes)), 0, $made, 0, 20)
    for ($i = 0; $i -lt $numbers.Length; $i++) { [Buffer]::BlockCopy([int[]]@($numbers[$i], [int]($numbers[$i] % 4 -eq 3), (4096 + $i * $bytes), $bytes, [FeedCall]::Passes, [FeedCall]::Stream, [FeedCall]::Tiles, [FeedCall]::SmallBytes), 0, $made, 128 + 32 * $i, 32) }; , $made
}
