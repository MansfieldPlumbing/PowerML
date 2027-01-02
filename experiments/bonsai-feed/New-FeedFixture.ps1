#requires -Version 7.7
<#
.SYNOPSIS
What the feed-forward half's call is given for one of Bonsai 2.5 27B's 64 layers and 64, 128 or 192 rows: x1, and the small tables and weights, which stay mapped.
.DESCRIPTION
Writes check-in.bin, check-tables.bin and check-run.txt, and check-expected.bin from the committed digests (Feed.Expected.csv), as ../ring-stream/RingStream.Check.Host.ps1 reads them. The rows are the
reference's two blocks by turns (../bonsai-layer-reference). -Places and -Ring only choose the library (New-FeedLibrary.ps1) whose name goes into check-run.txt. -Timed asks for no digests, so that the call's ticks are the
half's own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-feed/New-FeedFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -Layer 3 -RowGroups 2
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(0, 63)][int]$Layer = 3, [ValidateRange(1, 4)][int]$RowGroups = 1, [ValidateSet(128, 1024, 5120)][int]$Interval = 128, [switch]$Line, [switch]$Deep, [ValidateRange(0, 8)][int]$Ahead = 0, [switch]$Timed, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $from = (Resolve-Path -LiteralPath $Values).Path; $with = (Resolve-Path -LiteralPath $Weights).Path; $number = $Layer; $count = $RowGroups; $interval_ = $Interval; $deep_ = [bool]$Deep; $line_ = $deep_ -or $Line
if (!$Out) { $Out = "$root/build/bonsai-feed/layer$number-$count$($interval_ -ne 128 ? "-sums$interval_" : '')$($deep_ ? '-deep' : $line_ ? '-line' : '')$($Ahead ? "-ahead$Ahead" : '')$($Timed ? '-timed' : '')" }; $null = New-Item -ItemType Directory -Force $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $there = "$PSScriptRoot/../bonsai-attention"; . "$root/qwen/Qwen.ps1"; Import-Qwen
$plain = @(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }; $P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
$types = foreach ($name in 'Attention', 'AttentionCall') {
    $source = "$there/$name.Arithmetic.ps1"; $dll = "$root/build/bonsai-attention/${name}Plain-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"; $null = New-Item -ItemType Directory -Force (Split-Path $dll)
    if (!(Test-Path -LiteralPath $dll)) { $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll, $class) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $class } -args $psc_, $source, $dll, "${name}Plain" 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile $name.Arithmetic.ps1: $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType("${name}Plain", $true)
}
$A, $C = $types
# PSC's kernels, as its own kernel test loads them: everything before its first check
$lines = [IO.File]::ReadAllLines("$(Split-Path $psc_)/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$(Split-Path $psc_)/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime "$root/build/bonsai-attention"; . "$PSScriptRoot/Feed.Program.ps1"; . "$PSScriptRoot/Line.Program.ps1"; . "$there/AttentionCall.Layer.ps1"; . "$PSScriptRoot/Feed.Layer.ps1"
# the record is the same for any number of rows
$file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $record = $line_ ? (New-LineRecord $file $number $P $A $C $Threads) : (New-FeedRecord $file $number $P $A $C $Threads $interval_); $file.Close(); $all = [byte[]]::new(4096 + $record.Length); (New-FeedArenaHead @($number) $record.Length -Line:$line_).CopyTo($all, 0); $record.CopyTo($all, 4096)
$x = [FeedCall]::XBytes; $in = [byte[]]::new($count * $x + 128)
for ($g = 0; $g -lt $count; $g++) { $b = [IO.File]::ReadAllBytes("$from/layer$number/block$($g -band 1)/exact/x1.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); $null = $A::PutNumbers([double[]]$P::Wide($v), 1048576, $in, $g * $x) }
[BitConverter]::GetBytes($Timed ? 0 : 1).CopyTo($in, $count * $x + 4); [BitConverter]::GetBytes($number).CopyTo($in, $count * $x + 8); [BitConverter]::GetBytes($Ahead).CopyTo($in, $count * $x + 12)
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in); [IO.File]::WriteAllBytes("$Out/check-tables.bin", $all); [IO.File]::WriteAllText("$Out/check-run.txt", "$($deep_ ? 'deepline' : $line_ ? 'line' : 'feed')$(@('one', 'two', 'three', 'four')[$count - 1]) $($in.Length) $($all.Length) $($line_ ? (Get-LineOutput $count) : (Get-FeedOutput $count))")
# what the phone has to give: 128 bytes for every step and hand, 16 of them eight times
$lines = @(Get-Item "$PSScriptRoot/$($line_ ? 'Line' : 'Feed').Expected.csv" -ErrorAction Ignore | Import-Csv | Where-Object { $interval_ -eq 128 -and $_.Layer -eq $number -and $_.Groups -eq $count }); if ($Timed) { $lines = @() }
if ($lines -or $Timed) { $expected = [byte[]]::new(512 * ($line_ ? [LineCall]::Digests : [FeedCall]::Digests)); foreach ($one in $lines) { $d = [Convert]::FromHexString($one.Digest); foreach ($n in 0..7) { $d.CopyTo($expected, 512 * [int]$one.Step + 128 * [int]$one.Hand + 16 * $n) } }; [IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected) }
"${Out}: $([FeedCall]::Tiles) tiles for $(64 * $count) rows; input SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($in))), given $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($all)))"
