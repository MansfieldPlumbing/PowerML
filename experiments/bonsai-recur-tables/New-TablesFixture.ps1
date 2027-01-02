#requires -Version 7.7
<#
.SYNOPSIS
What the tables' call is given for one of Bonsai 2.5 27B's recurrent layers and 64, 128 or 192 rows: x, the filter's three rows from before, and the small tables and weights, which stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (Tables.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1 reads them. The rows are the reference's two blocks by turns
(../bonsai-layer-reference), from the text's beginning. -Timed asks for no digests, so that the call's ticks are the work's own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-recur-tables/New-TablesFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 2
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 62)][int]$Layer = 0, [ValidateRange(1, 3)][int]$RowGroups = 1, [ValidateRange(0, 8)][int]$Ahead = 0, [switch]$Timed, [switch]$Everything, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $from = (Resolve-Path -LiteralPath $Values).Path; $with = (Resolve-Path -LiteralPath $Weights).Path; $number = $Layer; $count = $RowGroups
if (!$Out) { $Out = "$root/build/bonsai-recur-tables/layer$number-$count$($Ahead ? "-ahead$Ahead" : '')$($Timed ? '-timed' : '')" }; $null = New-Item -ItemType Directory -Force $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $there = "$PSScriptRoot/../bonsai-attention"; . "$root/qwen/Qwen.ps1"; Import-Qwen
$plain = @(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }; $P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
$types = foreach ($name in "$there/Attention", "$there/AttentionCall", "$PSScriptRoot/Tables") {
    $source = "$name.Arithmetic.ps1"; $class = "$(Split-Path -Leaf $name)Plain"; $dll = "$root/build/bonsai-attention/$class-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"; $null = New-Item -ItemType Directory -Force (Split-Path $dll)
    if (!(Test-Path -LiteralPath $dll)) { $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll, $class) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $class } -args $psc_, $source, $dll, $class 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile ${source}: $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType($class, $true)
}
$A, $C, $T = $types
# PSC's kernels, as its own kernel test loads them: everything before its first check
$lines = [IO.File]::ReadAllLines("$(Split-Path $psc_)/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$(Split-Path $psc_)/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime "$root/build/bonsai-attention"; . "$PSScriptRoot/Tables.Program.ps1"; . "$there/AttentionCall.Layer.ps1"; . "$PSScriptRoot/Tables.Layer.ps1"
# the record is the same for any number of rows
$file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $record = New-TablesRecord $file $number $P $A $C $T $Threads; $file.Close()
$x = [TablesCall]::XBytes; $in = [byte[]]::new($count * $x + 128 + [TablesCall]::KeptBytes)
for ($g = 0; $g -lt $count; $g++) { $b = [IO.File]::ReadAllBytes("$from/layer$number/block$($g -band 1)/exact/x.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); $null = $A::PutNumbers([double[]]$P::Wide($v), 1048576, $in, $g * $x) }
foreach ($pair in @(4, ($Timed ? 0 : $Everything ? 2 : 1)), @(8, $number), @(12, $Ahead), @(16, -24)) { [BitConverter]::GetBytes([int]$pair[1]).CopyTo($in, $count * $x + $pair[0]) }
$output = (Get-TablesOutput) + [TablesCall]::Blocks * [TablesCall]::BlockBytes * $count
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $record); [IO.File]::WriteAllText("$Out/check-run.txt", "tables$(@('one', 'two', 'three')[$count - 1]) $($in.Length) $($record.Length) $output")
# what the phone has to give: 128 bytes for every block of finished rows, 16 of them eight times; the eighteenth is the three rows for the next block
$lines = @(Get-Item "$PSScriptRoot/Tables.Expected.csv" -ErrorAction Ignore | Import-Csv | Where-Object { $_.Layer -eq $number -and $_.Groups -eq $count }); if ($Timed) { $lines = @() }
if ($lines -or $Timed) { $expected = [byte[]]::new(512 * [TablesCall]::Digests); foreach ($one in $lines) { $d = [Convert]::FromHexString($one.Digest); foreach ($n in 0..7) { $d.CopyTo($expected, 128 * [int]$one.Block + 16 * $n) } }; [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected) }
"${Out}: $([TablesCall]::Tiles) tiles for $(64 * $count) rows; input SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($in))), given $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($record)))"
