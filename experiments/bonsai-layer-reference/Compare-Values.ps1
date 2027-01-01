#requires -Version 7.7
<#
.SYNOPSIS
Holds one step's numbers, as a phone or another program wrote them, against the reference of that step.
.DESCRIPTION
Whole numbers (.i32: N, .i8: codes) have to be the coded set's to the last one. Floats are held against the exact set: relative RMS at most 3 %, and no number off by more
than 10 % of its row's largest. -Step is a name as in reference.csv without the set, such as layer0/block0/gate.f32. The file has the same shape and type, little-endian.
.EXAMPLE
./experiments/bonsai-layer-reference/Compare-Values.ps1 -Values build/bonsai-layer-reference/values -Step layer0/block0/gate.i32 -Got phone/gate.i32
#>
param([Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][string]$Got)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
$whole = $Step -match '\.(i8|i32)$'; if (!$whole -and $Step -notmatch '\.f32$') { throw 'The step is an .i8, .i32 or .f32 of reference.csv.' }
$name = "$(Split-Path $Step)/$($whole ? 'coded' : 'exact')/$(Split-Path -Leaf $Step)".Replace('\', '/')
$row = @(Import-Csv -LiteralPath "$PSScriptRoot/reference.csv" | Where-Object File -CEQ $name); if ($row.Count -ne 1) { throw "reference.csv has no $name." }
$right = [IO.File]::ReadAllBytes("$Values/$name"); $made = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Got).Path)
if ((Get-FileHash -LiteralPath "$Values/$name").Hash -cne $row[0].SHA256) { throw "$name is not the file that reference.csv names: make the values again." }
if ($made.Length -ne $right.Length) { throw "$($made.Length) bytes, and $name has $($right.Length) ($($row[0].Shape))." }
if ($whole) {
    if ([Linq.Enumerable]::SequenceEqual([byte[]]$made, [byte[]]$right)) { "PASS ${name}: every number the same"; return }
    $size = $Step.EndsWith('.i8') ? 1 : 4; $wide = [int]$row[0].Shape.Split(' ')[-1]; $wrong = 0; $first = -1
    for ($i = 0; $i -lt $right.Length; $i += $size) { for ($b = 0; $b -lt $size; $b++) { if ($right[$i + $b] -ne $made[$i + $b]) { $wrong++; if ($first -lt 0) { $first = $i / $size }; break } } }
    throw "${name}: $wrong of $($right.Length / $size) numbers wrong, the first in row $([Math]::Floor($first / $wide)), column $($first % $wide)."
}
$plain = @(Get-ChildItem "$PSScriptRoot/../../build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }
$P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
function Get-Floats([byte[]]$b) { $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $P::Wide($x) }
$off = $P::Off((Get-Floats $right), (Get-Floats $made), [int]$row[0].Shape.Split(' ')[-1]); $good = $off[0] -le 0.03 -and $off[1] -le 0.1
$said = [string]::Format($culture, '{0}: relative RMS {1:0.000} % (allowed 3), the worst number off by {2:0.00} % of its row''s largest (allowed 10)', $name, (100 * $off[0]), (100 * $off[1]))
if (!$good) { throw $said }; "PASS $said"
