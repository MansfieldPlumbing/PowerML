#requires -Version 7.7
<#
.SYNOPSIS
What the tables' call is given for one of Bonsai 2.5 27B's recurrent layers and 64, 128 or 192 rows: x, the filter's three rows from before, and the small tables and weights, which stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (Tables.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1 reads them. The rows are the reference's two blocks by turns
(../bonsai-layer-reference), from the text's beginning. -Timed asks for no digests, so that the call's ticks are the work's own: it is then held against zeros, which says nothing about the answer.
-Recurrence: for the call that goes on through the recurrence (Recurrence.Steps.ps1); behind the kept rows then stand the 48 tables, empty here, 32,768 bytes each. check-expected.bin is then the exact answer, and the host says how far off the phone's is.
-Half: the recurrence's folder with out_proj's record behind it, for the call that does both (Half.Program.ps1); check-expected.bin is the exact x1.
-OutProj: the same for the matrix behind the recurrence, out_proj (Out.Program.ps1): x, and the reference's numbers of the heads in the order in which the recurrence makes them, 1,024 columns of all rows after another.
.EXAMPLE
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 2
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 62)][int]$Layer = 0, [ValidateRange(1, 3)][int]$RowGroups = 1, [ValidateRange(0, 8)][int]$Ahead = 0, [switch]$Timed, [switch]$Everything, [switch]$Recurrence, [switch]$OutProj, [switch]$Half, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $from = (Resolve-Path -LiteralPath $Values).Path; $with = (Resolve-Path -LiteralPath $Weights).Path; $number = $Layer; $count = $RowGroups
if ($Half) { $Recurrence = $true }; if (!$Out) { $Out = "$root/build/bonsai-recur-tables/$($Half ? 'half-' : $OutProj ? 'out-' : $Recurrence ? 'recur-' : '')layer$number-$count$($Ahead ? "-ahead$Ahead" : '')$($Timed ? '-timed' : '')" }; $null = New-Item -ItemType Directory -Force $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $there = "$PSScriptRoot/../bonsai-attention"; . "$root/qwen/Qwen.ps1"; Import-Qwen
$plain = @(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }; $P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
$types = foreach ($name in "$there/Attention", "$there/AttentionCall", "$PSScriptRoot/Tables") {
    $source = "$name.Arithmetic.ps1"; $class = "$(Split-Path -Leaf $name)Plain"; $dll = "$root/build/bonsai-attention/$class-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"; $null = New-Item -ItemType Directory -Force (Split-Path $dll)
    if (!(Test-Path -LiteralPath $dll)) { $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll, $class) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $class } -args $psc_, $source, $dll, $class 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile ${source}: $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType($class, $true)
}
$A, $C, $T = $types
# PSC's kernels, as its own kernel test loads them: everything before its first check
$lines = [IO.File]::ReadAllLines("$(Split-Path $psc_)/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$(Split-Path $psc_)/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime "$root/build/bonsai-attention"; . "$PSScriptRoot/Tables.Program.ps1"; . "$PSScriptRoot/Out.Program.ps1"; . "$PSScriptRoot/Half.Program.ps1"; . "$PSScriptRoot/Recurrence.Steps.ps1"; . "$there/AttentionCall.Layer.ps1"; . "$PSScriptRoot/Tables.Layer.ps1"
# the record is the same for any number of rows
$file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $record = $OutProj ? (New-OutRecord $file $number $P $C $Threads) : (New-TablesRecord $file $number $P $A $C $T $Threads); $halfRecord = $Half ? (New-OutRecord $file $number $P $C $Threads) : $null; $turn = $OutProj -or $Recurrence ? $file.Find('signs.6144').Bytes(0, 6144) : $null; $file.Close()
$x = [TablesCall]::XBytes; $e = [OutCall]::EBytes; $in = [byte[]]::new($OutProj ? $count * ($x + $e) + 128 : $count * $x + 128 + [TablesCall]::KeptBytes + ($Recurrence ? [RecurCall]::TableBytes : 0)); $words = $OutProj ? $count * ($x + $e) : $count * $x
$read = { param($name, $g) $b = [IO.File]::ReadAllBytes("$from/layer$number/block$($g -band 1)/exact/$name.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , [double[]]$P::Wide($v) }
for ($g = 0; $g -lt $count; $g++) { $null = $A::PutNumbers((& $read 'x' $g), 1048576, $in, $g * $x) }
foreach ($pair in @(4, ($Timed ? 0 : $Everything ? 2 : 1)), @(8, $number), @(12, $Ahead), @(16, -24)) { [BitConverter]::GetBytes([int]$pair[1]).CopyTo($in, $words + $pair[0]) }
if ($OutProj) {
    # the largest of them has 28 bits
    $heads = [Collections.Generic.List[double[]]]::new(); foreach ($g in 0..($count - 1)) { $heads.Add((& $read 'e' $g)) }; $top = 0.0; foreach ($one in $heads) { foreach ($v in $one) { $top = [Math]::Max($top, [Math]::Abs($v)) } }; $places = 27 - [Math]::ILogB($top); [BitConverter]::GetBytes([BitConverter]::SingleToInt32Bits([float][Math]::ScaleB(1, -$places))).CopyTo($in, $words + 16)
    for ($g = 0; $g -lt $count; $g++) { for ($p_ = 0; $p_ -lt 6; $p_++) { $some = [double[]]::new(65536); for ($r = 0; $r -lt 64; $r++) { for ($c_ = 0; $c_ -lt 1024; $c_++) { $v = $heads[$g][6144 * $r + 1024 * $p_ + $c_]; $some[1024 * $r + $c_] = $turn[1024 * $p_ + $c_] -gt 127 ? -$v : $v } }; $null = $A::PutNumbers($some, [Math]::ScaleB(1, $places), $in, $count * $x + 262144 * ($count * $p_ + $g)) } }
}
$output = $OutProj ? (Get-OutOutput $count) : (Get-TablesOutput) + ($Recurrence ? 6 * [RecurCall]::HeadBytes * $count + [RecurCall]::TableBytes : [TablesCall]::Blocks * [TablesCall]::BlockBytes * $count); $called = "$($OutProj ? 'out' : $Recurrence ? 'recur' : 'tables')$(@('one', 'two', 'three')[$count - 1])"
$from_ = $Recurrence ? " $(Get-TablesOutput)" : ''
if ($Half) {
    # both records in one, out_proj's where Half.Program.ps1 looks for it; what is compared is x1
    $second = Get-HalfSecond $count; $output = $second + (Get-OutOutput $count); $from_ = " $($second + 8192)"; $called = "half$(@('one', 'two')[$count - 1])"
    $both = [byte[]]::new((Get-HalfGiven) + $halfRecord.Length); [Array]::Copy($record, $both, $record.Length); [Array]::Copy($halfRecord, 0, $both, (Get-HalfGiven), $halfRecord.Length); $record = $both
}
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $record); [IO.File]::WriteAllText("$Out/check-run.txt", "$called $($in.Length) $($record.Length) $output$from_")
# what the phone has to give: 128 bytes for every block of finished rows, 16 of them eight times; the eighteenth is the three rows for the next block. With -OutProj four for the codes, four for x
$lines = @(Get-Item "$PSScriptRoot/$($OutProj ? 'Out' : 'Tables').Expected.csv" -ErrorAction Ignore | Import-Csv | Where-Object { $_.Layer -eq $number -and $_.Groups -eq $count }); if ($Timed) { $lines = @() }
if ($Half) {
    $expected = [byte[]]::new($count * $x); for ($g = 0; $g -lt $count; $g++) { $null = $A::PutNumbers((& $read 'x1' $g), 1048576, $expected, $g * $x) }; [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
} elseif ($Recurrence) {
    # floats: the host says how far they are from exact arithmetic
    $expected = [byte[]]::new($output - (Get-TablesOutput)); for ($g = 0; $g -lt $count; $g++) { $T::PutHeads((& $read 'e' $g), $turn, $expected, 0, $g, $count) }; $T::PutTables((& $read 'state' ($count - 1)), $expected, 6 * $count * [RecurCall]::HeadBytes); [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
} elseif ($lines -or $Timed) { $expected = [byte[]]::new(512 * ($OutProj ? [OutCall]::Digests : [TablesCall]::Digests)); foreach ($one in $lines) { $d = [Convert]::FromHexString($one.Digest); foreach ($n in 0..7) { $d.CopyTo($expected, 128 * [int]$one.Block + 16 * $n) } }; [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected) }
"${Out}: $($OutProj ? [OutCall]::Jobs : [TablesCall]::Tiles) tiles for $(64 * $count) rows; input SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($in))), given $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($record)))"
