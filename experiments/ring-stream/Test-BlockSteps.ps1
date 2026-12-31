#requires -Version 7.7
<#
.SYNOPSIS
Runs the vector steps of the joined block's library in QEMU, on New-BlockFixture.ps1's files, and says whether they are right. No phone, no matrix unit, no DMA, no threads.
.DESCRIPTION
The steps are the ones that New-JoinedBlockLibrary.ps1 puts into the library, not copies: its functions are loaded up to where the job begins. The matrix unit's sums come from
JoinedPlain's stand-in. Tight and Close: gate's and up's folds of four tiles on all four threads against the expected words, and down's of three. All forms: the row stage of all
64 rows, then down, against the double-precision answer. The digest at the end is what the phone has to give. QEMU counts packets, not cycles.
.EXAMPLE
./experiments/ring-stream/Test-BlockSteps.ps1 -Which Tight -Joined build/ring-stream/fixture/tight -Base build/ring-stream/base -PscPath ../PSC/PSC.ps1 -Out build/ring-stream/steps
#>
param([Parameter(Mandatory)][ValidateSet('First', 'Tight', 'Close')][string]$Which, [Parameter(Mandatory)][string]$Joined, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath,
    [Parameter(Mandatory)][string]$Out, [string]$Qemu = 'qemu-hexagon')
$ErrorActionPreference = 'Stop'; $files = (Resolve-Path -LiteralPath $Joined).Path; $kernelTest = Join-Path (Split-Path (Resolve-Path -LiteralPath $PscPath).Path) 'transfer/hexagon-kernels/Test-Kernels.ps1'
$text = [IO.File]::ReadAllText("$PSScriptRoot/New-JoinedBlockLibrary.ps1").Replace("`r`n", "`n"); $end = $text.IndexOf('$script:emitted = 0'); if ($end -lt 0) { throw 'The library script has changed.' }
. ([scriptblock]::Create($text.Substring(0, $end))) -Out $Out -Base $Base -PscPath $PscPath -Which $Which
# PSC's own way to run steps in QEMU, from its kernel test: from its types to the function before the tiles
$library = ([type]'HexagonStep').Assembly; $folder = (Resolve-Path -LiteralPath $Out).Path; $lines = [IO.File]::ReadAllLines($kernelTest)
$first = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('[type]$step=') }); $last = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($first -lt 0 -or $last -lt $first) { throw 'PSC''s kernel test has changed.' }
. "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $folder
. ([scriptblock]::Create("function Write-Digest([string]`$Name, [byte[]]`$Bytes) { }`n" + ($lines[$first..($last - 1)] -join "`n")))
function Get-Part([string]$name) { , [IO.File]::ReadAllBytes("$files/$name") }
function Get-Words([byte[]]$b) { $x = [int[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
$whole = [Reflection.Assembly]::LoadFrom(@(Get-ChildItem "$files/JoinedPlain-*.dll")[0].FullName); $block = $whole.GetType('JoinedBlockPlain', $true); $plain = $whole.GetType('JoinedPlain', $true)
$repack = [Reflection.Assembly]::LoadFrom(@(Get-ChildItem "$(Split-Path $files)/MlpSlicePlain-*.dll")[0].FullName).GetType('MlpSlicePlain', $true)
$memory = [IO.MemoryStream]::new(); $memory.Write([byte[]]::new(4096), 0, 4096); foreach ($name in 'jn-weights.bin', 'jn-tables.bin', 'jb-weights.bin', 'jb-tables.bin', 'jb-rows.bin') { $part = Get-Part $name; $memory.Write($part, 0, $part.Length) }
$given = $memory.ToArray(); if ($given.Length -ne $GivenBytes) { throw 'The files do not have the sizes that the library expects.' }
# where the matrix unit's order has the weight of input i and output o: asked from Repack, a bit of the number at a time
$of = [int[]]::new(1024); $seen = [int[]]::new(1024); $even = [byte[]]::new(256); [Array]::Fill($even, [byte]0x55); $before = $repack::Repack($even, 8, 32, 1)
for ($bit = 0; $bit -lt 10; $bit++) {
    $rows = [byte[]]$even.Clone(); for ($n = 0; $n -lt 1024; $n++) { if ($n -band (1 -shl $bit)) { $at = 8 * ($n -band 31) + ($n -shr 7); $rows[$at] = [byte]($rows[$at] + (1 -shl (2 * (($n -shr 5) -band 3)))) } }
    $after = $repack::Repack($rows, 8, 32, 1); for ($q = 0; $q -lt 1024; $q++) { if ((($after[$q -shr 2] -bxor $before[$q -shr 2]) -shr (2 * ($q -band 3))) -band 3) { $seen[$q] = $seen[$q] -bor (1 -shl $bit) } }
}
for ($q = 0; $q -lt 1024; $q++) { $of[$seen[$q]] = $q }
$vtcm = [byte[]]::new(3145728); $record = [byte[]]::new($PlanesOut + 4096); $numbers = [byte[]]::new(512); $acts = Get-Part 'jn-acts.bin'
if ($Which -ne 'First') { foreach ($pass in $one, $two) { [Array]::Copy($given, $pass.Tables, $vtcm, $pass.TightAt, $pass.TightBytes) } }
function Add-FoldEnd($pass) { }       # the clocks and the way to the next tile
# steps of thread $w with the registers they expect: r17 fast memory, r18 record, r21 given, r16 the thread's numbers, r19 w, r23 the tile
function Invoke-Thread([hashtable[]]$steps, [int]$w, [int]$tile) {
    [BitConverter]::GetBytes([int](4 * $w)).CopyTo($numbers, 28); $all = [Collections.Generic.List[hashtable]]::new(); $all.Add(@{ Op = 'allocframe'; Bytes = 48 }); foreach ($n in 0..5) { $all.Add(@{ Op = 'store-d'; s = 29; t = (16 + 2 * $n); Offset = (8 * $n) }) }
    $n = 0; foreach ($r in 17, 18, 21, 16, 19, 23) { $all.Add(@{ Op = 'addi'; d = $r; s = $n; i = 0 }); $n++ }
    $all.AddRange($steps); foreach ($n in 0..5) { $all.Add(@{ Op = 'load-d'; d = (16 + 2 * $n); s = 29; Offset = (8 * $n) }) }; $all.Add(@{ Op = 'dealloc-return' })
    $run = Invoke-Kernel $null @($script:vtcm, $script:record, $given, $numbers) @(@(0, 0), @(1, 0), @(2, 0), @(3, 0), $w, $tile) (Get-Code $all.ToArray() -Plain); $script:vtcm = $run.Data[0]; $script:record = $run.Data[1]; $run.Packets
}
$failed = 0; $expected = Get-Words (Get-Part 'jn-expected.bin'); $words = [int[]]::new(131072)
if ($Which -ne 'First') {
    $wrong = 0; $sum = 0
    foreach ($tile in 0, 31, 32, 63) {
        $plain::Planes($given, $one.Weights + $one.WeightBytes * $tile, $of, $acts, 0, 40, $vtcm, $PlanesAt)
        foreach ($w in 0..3) { $j.Clear(); & $place 9 17 $PlanesAt; Add-TightFold $one; $sum += Invoke-Thread $j.ToArray() $w $tile }
        [Buffer]::BlockCopy($vtcm, $NAt, $words, 0, 524288)
        for ($r = 0; $r -lt 64; $r++) { for ($o = 0; $o -lt 32; $o++) { $at = $Which -eq 'Close' ? 65536 * ($tile -shr 5) + 1024 * $r + 32 * ($tile -band 31) + $o : 2048 * $tile + 32 * $r + $o; if ($words[$at] -ne $expected[$at]) { $wrong++ } } }
    }
    "$Which, folds of gate and up, tiles 0, 31, 32 and 63: $wrong of 8192 words wrong, $($sum / 16) packets a thread and tile"; $failed += $wrong
}
[Buffer]::BlockCopy($expected, 0, $vtcm, $NAt, 524288); $sum = 0; foreach ($w in 0..3) { $j.Clear(); Add-RowStage; $sum += Invoke-Thread $j.ToArray() $w 0 }
"$Which, the row stage: $($sum / 64) packets a row of 1,024"
$steps = [float[]]::new(64); [Buffer]::BlockCopy($record, $StepsOut, $steps, 0, 256); $n2 = [int[]]::new(327680); $wrong = 0
$foldTables = $Which -eq 'First' ? (Get-Part '../tight/jb-tables.bin') : (Get-Part 'jb-tables.bin')
foreach ($tile in 0..159) {
    $planes = [byte[]]::new(32768); $plain::Planes($given, $two.Weights + $two.WeightBytes * $tile, $of, $vtcm, $DownActAt, 8, $planes, 0); $plain::Fold($planes, $foldTables, 640 * $tile, 8, $n2, 2048 * $tile)
    if ($Which -ne 'First' -and $tile -in 0, 77, 159) {
        [Array]::Copy($planes, 0, $vtcm, $DownPlanesAt, 32768); foreach ($w in 0..3) { $j.Clear(); & $place 9 17 $DownPlanesAt; Add-TightFold $two; $null = Invoke-Thread $j.ToArray() $w $tile }
        for ($i = 0; $i -lt 2048; $i++) { if ([BitConverter]::ToInt32($record, 4096 + 8192 * $tile + 4 * $i) -ne $n2[2048 * $tile + $i]) { $wrong++ } }
    }
}
if ($Which -ne 'First') { "$Which, folds of down, tiles 0, 77 and 159: $wrong of 6144 words wrong"; $failed += $wrong }
$answer = [byte[]]::new(1310976); [Buffer]::BlockCopy($n2, 0, $answer, 0, 1310720); [Buffer]::BlockCopy($steps, 0, $answer, 1310720, 256)
$raw = Get-Part 'jb-reference.bin'; $reference = [double[]]::new($raw.Length / 8); [Buffer]::BlockCopy($raw, 0, $reference, 0, $raw.Length); $off = [double[]]::new(3); $block::Compare($n2, $steps, (Get-Words (Get-Part 'jb-least.bin')), $reference, $off); $rms = [Math]::Sqrt($off[0] / $off[1])
[string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}, down against double precision: relative RMS {1:0.000} % (allowed 3), the worst number off by {2:0.00} % of its row''s largest (allowed 10)', $Which, (100 * $rms), (100 * $off[2]))
"$Which, results SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($answer)))"
if ($failed -or $rms -gt 0.03 -or $off[2] -gt 0.1) { throw 'The steps are not right.' }
