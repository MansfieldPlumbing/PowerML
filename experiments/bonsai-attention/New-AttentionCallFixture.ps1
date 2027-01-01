#requires -Version 7.7
<#
.SYNOPSIS
What the one-call attention layer (layer 3 of Bonsai 2.5 27B) is given for one block of 64 rows: x and the positions' angles, and the small tables, weights and cache that stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (AttentionCall.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1
reads them. The weights are the ones of the checkpoint, in the order in which the program uses them, each once; the cache behind them has room for -Positions positions.
Block 1 finds block 0's keys and values there, made here from the reference's numbers and not by the chip's kernels, so that a phone run needs nothing else. -Past gives a
longer text, the two blocks by turns. -Timed asks for no digests, so that the call's ticks are the layer's own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Block 0
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 1)][int]$Block = 0, [ValidateRange(0, 32704)][int]$Past = 64 * $Block, [switch]$Half, [switch]$Timed, [ValidateRange(128, 32768)][int]$Positions = 512, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $from = (Resolve-Path -LiteralPath $Values).Path; $with = (Resolve-Path -LiteralPath $Weights).Path
if (!$Out) { $Out = "$root/build/bonsai-attention/call-$($Half ? 'half' : 'whole')-$Block$($Past -eq 64 * $Block ? '' : "-$Past")$($Timed ? '-timed' : '')" }; if ($Past % 64 -or $Past + 64 -gt $Positions) { throw 'A block starts at a multiple of 64 and ends within -Positions.' }; $null = New-Item -ItemType Directory -Force $Out
. "$root/qwen/Qwen.ps1"; Import-Qwen
$plain = @(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }; $P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
$types = foreach ($name in 'Attention', 'AttentionCall') {
    $source = "$PSScriptRoot/$name.Arithmetic.ps1"; $dll = "$root/build/bonsai-attention/${name}Plain-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"; $null = New-Item -ItemType Directory -Force (Split-Path $dll)
    if (!(Test-Path -LiteralPath $dll)) { $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll, $class) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $class } -args $psc_, $source, $dll, "${name}Plain" 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile $name.Arithmetic.ps1: $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType("${name}Plain", $true)
}
$A, $C = $types
# PSC's kernels, as its own kernel test loads them: everything before its first check
$lines = [IO.File]::ReadAllLines("$(Split-Path $psc_)/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$(Split-Path $psc_)/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime "$root/build/bonsai-attention"; . "$PSScriptRoot/AttentionCall.Program.ps1"
$s = [AttentionCall]::Small(); $order = [AttentionCall]::Order([bool]$Half); $cacheAt = Get-AttentionCallStream -Half:$Half; $chunks = [int][Math]::Ceiling($Positions / 128)
$given = [byte[]]::new($cacheAt + 4 * $chunks * [AttentionCall]::ChunkBytes)
$file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $layer = 'model.language_model.layers.3'
# ---- the small tables
function Add-Gains([string]$name, [int]$width, [bool]$signs, [int]$at) {
    $g = [double[]]::new($width); if ($name) { $g = [double[]]$P::Wide($file.Find("$layer.$name.weight").Floats(0, $width)) } else { [Array]::Fill($g, 1.0) }
    if ($signs) { $t = $file.Find("signs.$width").Bytes(0, $width); for ($i = 0; $i -lt $width; $i++) { if ($t[$i] -gt 127) { $g[$i] = -$g[$i] } } }
    $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; $A::PutHalves($g, 32767 / $top, $given, $at); $top
}
$tops = @{ N1 = (Add-Gains 'input_layernorm' 5120 $true $s.N1); N2 = (Add-Gains 'post_attention_layernorm' 5120 $true $s.N2); E = (Add-Gains '' 6144 $true $s.E); Inner = (Add-Gains '' 17408 $true $s.Inner); Ask = (Add-Gains 'self_attn.q_norm' 256 $false $s.AskGains); Key = (Add-Gains 'self_attn.k_norm' 256 $false $s.KeyGains) }
$keyGains = $file.Find("$layer.self_attn.k_norm.weight").Floats(0, 256); $matrices = @{}; foreach ($name in @($order | ForEach-Object { $_[0] } | Select-Object -Unique)) {
    $t = $file.Find("$layer.$name.weight"); $m = @{ Outputs = [int]$t.Dimensions[0]; Across = [int]$t.Dimensions[1]; Raw = $t.Bytes(0, $t.Length) }; $m.S = $P::Scales($m.Raw, $m.Outputs * $m.Across); $m.Least = [int[]]::new($m.Outputs); $null = $P::Least($m.S, $m.Across, $m.Least)
    # Attention: each output has its own power of two, and Align takes them to the largest. Feed forward: one for the whole matrix, the smallest, so that there is nothing to align; the steps still fit 16 bits.
    if ($name -like 'mlp.*') { $m.Unit = [int]($m.Least | Measure-Object -Minimum).Minimum; [Array]::Fill([int[]]$m.Least, [int]$m.Unit) } else { $m.Unit = ($m.Least | Measure-Object -Maximum).Maximum }
    $m.T = [sbyte[]]::new([long]$m.Outputs * 128 * $m.Across); 0..($Threads - 1) | ForEach-Object -ThrottleLimit $Threads -Parallel { $m = $using:m; $of = $using:Threads; ($using:P)::Codes($m.Raw, $m.Across, $m.T, [int][Math]::Floor($m.Outputs * $_ / $of), [int][Math]::Floor($m.Outputs * ($_ + 1) / $of)) }; $matrices[$name] = $m
}
foreach ($one in @('Keys', 'self_attn.k_proj'), @('Values', 'self_attn.v_proj'), @('Asks', 'self_attn.q_proj'), @('Joined', 'self_attn.o_proj')) { $m = $matrices[$one[1]]; [Buffer]::BlockCopy([int[]]$m.Least.ForEach({ $m.Unit - $_ }), 0, $given, $s[$one[0]], 4 * $m.Outputs) }
$unit = { param($name) $matrices[$name] ? $matrices[$name].Unit - 25 : 0 }
$numbers = @{ Chunks = $chunks; AskUnit = [Math]::Pow(2, (& $unit 'self_attn.q_proj')); ValueUnit = 4096 * [Math]::Pow(2, (& $unit 'self_attn.v_proj')); JoinedUnit = [Math]::Pow(2, (& $unit 'self_attn.o_proj') + 20); GateUnit = [Math]::Pow(2, (& $unit 'mlp.gate_proj')); InnerUnit = [Math]::Pow(2, (& $unit 'mlp.gate_proj') + (& $unit 'mlp.up_proj') + 30); DownUnit = [Math]::Pow(2, (& $unit 'mlp.down_proj') + 20) }
foreach ($name in 'N1', 'N2', 'E', 'Inner') { $numbers[$name] = $tops[$name] * 32768 / 32767 / 32 }; foreach ($name in 'Ask', 'Key') { $numbers[$name] = 512 * $tops[$name] * 32768 / 32767 }
$at = 0; foreach ($name in [AttentionCall]::Numbers) { [BitConverter]::GetBytes($name -eq 'Chunks' ? [int]$numbers[$name] : [BitConverter]::SingleToInt32Bits([float]$numbers[$name])).CopyTo($given, $at); $at += 4 }
[GateKernels]::SiluTable().CopyTo($given, $s.Silu)
# the matrix unit's output columns: low and high bytes of the sums, New-DownloopFixture.ps1's
$p_ = 0; foreach ($e in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($given, $s.Columns + 256 * $p_ + 4 * $column) }; $p_++ }
# ---- the tiles' lines and the tiles
$to = [AttentionCall]::Stream; $n = 0; $work = [Collections.Generic.List[object]]::new()
foreach ($one in $order) { $bytes = 1088 * $one[3] + 128; $line = [int[]]@($to, $bytes, $one[3], $one[4], $one[5], $one[6], $one[7], 0); [Buffer]::BlockCopy($line, 0, $given, [AttentionCall]::Tiles + 32 * $n++, 32); $work.Add(@($one[0], $one[1], $one[2], $one[3], $to)); $to += $bytes }
0..($Threads - 1) | ForEach-Object -ThrottleLimit $Threads -Parallel { $work = $using:work; $of = $using:Threads; $given = $using:given; $all = $using:matrices; for ($i = $_; $i -lt $work.Count; $i += $of) { $one = $work[$i]; $m = $all[$one[0]]; ($using:C)::Tile($m.T, $m.S, $m.Least, $m.Across, $one[1], $one[2], $one[3], $given, $one[4]) } }
$file.Close()
# ---- the cache: what the blocks before left, from the reference's numbers; there are two blocks, so a longer past has them by turns, each at its own positions
if ($Past) {
    $room = 128 * $chunks; $keptKeys = [double[]]::new(4 * $room * 256); $keptValues = [double[]]::new(4 * $room * 256); $gains = [double[]]$P::Wide($keyGains)
    $read = { param($path) $b = [IO.File]::ReadAllBytes("$from/layer3/$path.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , [double[]]$P::Wide($v) }
    for ($at = 0; $at -lt $Past; $at += 64) { $which = "block$(($at -shr 6) -band 1)/exact"; $keys = & $read "$which/keys"; $values_ = & $read "$which/values"; foreach ($head in 0..3) { $P::Keep($head, $keys, $gains, $at, $room, $keptKeys); $P::KeepValues($head, $values_, $at, $room, $keptValues) } }
    $C::Cache($keptKeys, $keptValues, $room, $Past, $given, $cacheAt)
}
# ---- the input: x in parts of 2^-20, how many positions there are, whether the digests are wanted, 64 positions' angles
$b = [IO.File]::ReadAllBytes("$from/layer3/block$Block/exact/x.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); $in = [byte[]]::new([AttentionCall]::XBytes + 128 + 16384); $null = $A::PutNumbers([double[]]$P::Wide($v), 1048576, $in, 0)
[BitConverter]::GetBytes($Past).CopyTo($in, [AttentionCall]::XBytes); [BitConverter]::GetBytes($Timed ? 0 : 1).CopyTo($in, [AttentionCall]::XBytes + 4)
for ($r = 0; $r -lt 64; $r++) { $angles = [int16[]]::new(128); for ($i = 0; $i -lt 32; $i++) { $turn = [Math]::Pow(1e7, -$i / 32.0) * ($Past + $r); $angles[2 * $i] = $angles[2 * $i + 1] = [int16][Math]::Round(32767 * [Math]::Cos($turn)); $angles[65 + 2 * $i] = [int16][Math]::Round(32767 * [Math]::Sin($turn)); $angles[64 + 2 * $i] = -$angles[65 + 2 * $i] }; [Buffer]::BlockCopy($angles, 0, $in, [AttentionCall]::XBytes + 128 + 256 * $r, 256) }
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $given); [IO.File]::WriteAllText("$Out/check-run.txt", "$($Half ? 'attnhalf' : 'attncall') $($in.Length) $($given.Length) $(Get-AttentionCallStacks 7)")
# what the phone has to give: 128 bytes for every step and hand, 16 of them eight times
$lines = @(Get-Item "$PSScriptRoot/AttentionCall.Expected.csv" -ErrorAction Ignore | Import-Csv | Where-Object { $_.Program -eq ($Half ? 'half' : 'whole') -and $_.Block -eq $Block -and $_.Past -eq $Past })
if ($Timed) { $lines = @() }; if ($lines -or $Timed) { $expected = [byte[]]::new(512 * [AttentionCall]::Digests); foreach ($line in $lines) { $d = [Convert]::FromHexString($line.Digest); foreach ($n in 0..7) { $d.CopyTo($expected, 512 * [int]$line.Step + 128 * [int]$line.Hand + 16 * $n) } }; [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected) }
$codeBytes = 0; foreach ($one in $order) { $codeBytes += 1024 * $one[3] }
"${Out}: $($order.Count) tiles, $($to - [AttentionCall]::Stream) bytes of weights and their tables read once, $codeBytes of them the 2-bit weights; input SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($in))), given $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($given)))"
