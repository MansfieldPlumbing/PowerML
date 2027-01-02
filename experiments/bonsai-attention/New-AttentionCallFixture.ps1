#requires -Version 7.7
<#
.SYNOPSIS
What the one-call attention layer is given for one of Bonsai 2.5 27B's 16 full attention layers and one block of 64 rows: x and the positions' angles, and the small tables, weights and cache that stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (AttentionCall.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1
reads them. The weights are the ones of the checkpoint, in the order in which the program uses them, each once; the cache behind them has room for -Positions positions.
-ValueBits keeps this layer's values with another number of bits behind the point than it has of its own: 12 is what Test-Attention.ps1's separate kernels use.
-Beside lays other attention layers in front, each with its own weights and room for its own cache: the same call then has to find its layer among them by the number in its input.
Block 1 finds block 0's keys and values there, made here from the reference's numbers and not by the chip's kernels, so that a phone run needs nothing else. -Past gives a
longer text, the two blocks by turns. -Line is for AttentionLine.Program.ps1, the attention half for 128 rows, both blocks one behind the other. -Timed asks for no digests, so that the call's ticks are the layer's own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Block 0
.EXAMPLE
./experiments/bonsai-attention/New-AttentionCallFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 63 -Beside 7 -Block 1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int]$Layer = 3, [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int[]]$Beside, [ValidateRange(0, 1)][int]$Block = 0, [ValidateRange(0, 32704)][int]$Past = 64 * $Block, [switch]$Half, [switch]$Feed, [switch]$Line, [ValidateRange(0, 8)][int]$Ahead, [switch]$Timed, [ValidateRange(0, 12)][int]$ValueBits, [ValidateRange(128, 32768)][int]$Positions = 512, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $from = (Resolve-Path -LiteralPath $Values).Path; $with = (Resolve-Path -LiteralPath $Weights).Path
$rows_ = $Line ? 128 : 64; $number = $Layer; $front = @($Beside | Where-Object { $_ -ne $null }); if (!$Out) { $Out = "$root/build/bonsai-attention/call-$($number -eq 3 ? '' : "layer$number-")$($front ? "beside$($front -join '-')-" : '')$($Line ? 'line' : $Feed ? 'feed' : $Half ? 'half' : 'whole')-$Block$($Past -eq 64 * $Block ? '' : "-$Past")$($ValueBits ? "-bits$ValueBits" : '')$($Timed ? '-timed' : '')" }; if ($Past % $rows_ -or $Past + $rows_ -gt $Positions) { throw "A block starts at a multiple of $rows_ and ends within -Positions." }; $null = New-Item -ItemType Directory -Force $Out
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
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$(Split-Path $psc_)/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime "$root/build/bonsai-attention"; . "$PSScriptRoot/AttentionCall.Program.ps1"; . "$PSScriptRoot/AttentionLine.Program.ps1"
. "$PSScriptRoot/AttentionCall.Layer.ps1"
# an arena with the layers one behind the other, this call's last, and then their caches in the same order
$bits = @{}; foreach ($one in $front + $number) { $bits[$one] = $ValueBits -and $one -eq $number ? $ValueBits : (Get-AttentionValueBits $one) }; $part_ = $Feed ? 'feed' : $Half ? 'half' : 'whole'; $order = [AttentionCall]::Passes($part_); $tiles_ = ($order | ForEach-Object { $_[2] } | Measure-Object -Sum).Sum; $numbers = [int[]]@($front + $number); $recordBytes = Get-AttentionCallStream $part_; if ($Line) { $part_ = 'line'; $tiles_ = [AttentionLine]::Jobs; $recordBytes = [AttentionLine]::RecordBytes() }; $chunks = [int][Math]::Ceiling($Positions / 128); $cacheBytes = 4 * $chunks * [AttentionCall]::ChunkBytes
$cacheAt = 4096 + $numbers.Length * $recordBytes + $front.Count * $cacheBytes; $all = [byte[]]::new($cacheAt + $cacheBytes); (New-AttentionArenaHead $numbers $recordBytes $tiles_ -Line:$Line).CopyTo($all, 0)
$file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); for ($i = 0; $i -lt $numbers.Length; $i++) { ($Line ? (New-AttentionLineRecord $file $numbers[$i] $P $A $C $Threads $bits[$numbers[$i]]) : (New-AttentionRecord $file $numbers[$i] $part_ $P $A $C $Threads $bits[$numbers[$i]])).CopyTo($all, 4096 + $i * $recordBytes) }
$keyGains = $file.Find("model.language_model.layers.$number.self_attn.k_norm.weight").Floats(0, 256); $file.Close(); $read_ = 0; $codeBytes = 0; foreach ($one in $order) { $read_ += $one[2] * (1088 * $one[4] + 128); $codeBytes += $one[2] * 1024 * $one[4] }; if ($Line) { $read_ = $recordBytes - [AttentionLine]::Stream; $codeBytes = 1024 * (448 * 40 + 320 * 24) }
# ---- the cache: what the blocks before left, from the reference's numbers; there are two blocks, so a longer past has them by turns, each at its own positions
if ($Past) {
    $room = 128 * $chunks; $keptKeys = [double[]]::new(4 * $room * 256); $keptValues = [double[]]::new(4 * $room * 256); $gains = [double[]]$P::Wide($keyGains)
    $read = { param($path) $b = [IO.File]::ReadAllBytes("$from/layer$number/$path.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , [double[]]$P::Wide($v) }
    for ($at = 0; $at -lt $Past; $at += 64) { $which = "block$(($at -shr 6) -band 1)/exact"; $keys = & $read "$which/keys"; $values_ = & $read "$which/values"; foreach ($head in 0..3) { $P::Keep($head, $keys, $gains, $at, $room, $keptKeys); $P::KeepValues($head, $values_, $at, $room, $keptValues) } }
    $C::Cache($keptKeys, $keptValues, $room, $Past, [Math]::Pow(2, $bits[$number]), $all, $cacheAt)
}
# ---- the input: x in parts of 2^-20, how many positions there are, whether the digests are wanted, which layer, where its cache is and its room, 64 positions' angles
$x_ = [AttentionCall]::XBytes * $rows_ / 64; $in = [byte[]]::new($x_ + 128 + 256 * $rows_); $blocks_ = $Line ? @(0, 1) : @($Block)
for ($i = 0; $i -lt $blocks_.Count; $i++) { $b = [IO.File]::ReadAllBytes("$from/layer$number/block$($blocks_[$i])/exact/$($Feed ? 'x1' : 'x').f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); $null = $A::PutNumbers([double[]]$P::Wide($v), 1048576, $in, $i * [AttentionCall]::XBytes) }
foreach ($pair in @(0, $Past), @(4, ($Timed ? 0 : 1)), @(8, $number), @(12, ($cacheAt / 4096)), @(16, $chunks), @(20, $Ahead)) { [BitConverter]::GetBytes([int]$pair[1]).CopyTo($in, $x_ + $pair[0]) }
for ($r = 0; $r -lt $rows_; $r++) { $angles = [int16[]]::new(128); for ($i = 0; $i -lt 32; $i++) { $turn = [Math]::Pow(1e7, -$i / 32.0) * ($Past + $r); $angles[2 * $i] = $angles[2 * $i + 1] = [int16][Math]::Round(32767 * [Math]::Cos($turn)); $angles[65 + 2 * $i] = [int16][Math]::Round(32767 * [Math]::Sin($turn)); $angles[64 + 2 * $i] = -$angles[65 + 2 * $i] }; [Buffer]::BlockCopy($angles, 0, $in, $x_ + 128 + 256 * $r, 256) }
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $all); [IO.File]::WriteAllText("$Out/check-run.txt", "$(@{ whole = 'attncall'; half = 'attnhalf'; feed = 'attnfeed'; line = 'attnline' }[$part_]) $($in.Length) $($all.Length) $($Line ? (Get-AttentionLineOutput) : (Get-AttentionCallOutput))")
# what the phone has to give: 128 bytes for every step and hand, 16 of them eight times
$lines = @(Get-Item "$PSScriptRoot/AttentionCall.Expected.csv" -ErrorAction Ignore | Import-Csv | Where-Object { $_.Program -eq $part_ -and $_.Layer -eq $number -and $_.Block -eq $Block -and $_.Past -eq $Past })
if ($Timed) { $lines = @() }; if ($lines -or $Timed) { $expected = [byte[]]::new(512 * ($Line ? [AttentionLine]::Digests : [AttentionCall]::Digests)); foreach ($one in $lines) { $d = [Convert]::FromHexString($one.Digest); foreach ($n in 0..7) { $d.CopyTo($expected, 512 * [int]$one.Step + 128 * [int]$one.Hand + 16 * $n) } }; [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected) }
"${Out}: $tiles_ tiles, $read_ bytes of weights and their tables read once, $codeBytes of them the 2-bit weights; input SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($in))), given $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($all)))"
