#requires -Version 7.7
<#
.SYNOPSIS
down_proj in 17 slices with a shifted, saturating sum: the files for New-DownloopLibrary.ps1's -Check runs, and the PC model held against the reference. No phone.
.DESCRIPTION
Experiment only. NOT RUN on a phone. Layer 0, one block, on the reference's codes of h (coded/inner-turned.i8). Every column's 17 exact slice sums have to add up to
the reference's N (coded/down.i32) in all 327,680 words, or nothing is written. What the chip has to give is the sum after the shift, to the bit, and for each of the
32 output lanes the number of additions that saturated.

Three folders for Invoke-RingStream.ps1 -Check: downloop (sums start at 0, as in use), downloop-high and downloop-low (sums start 1,000,000 below the largest and
above the smallest int32, so that additions saturate; a test only).
.EXAMPLE
./experiments/ring-stream/New-DownloopFixture.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out,
    [string]$Faculties, [ValidateRange(0, 1)][int]$Block = 0, [ValidateRange(1, 8)][int]$Shift = 1)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
$types = foreach ($one in @(@('MlpSlicePlain', 'MlpSlice.Arithmetic.ps1', 'MlpSlicePlain'), @('JoinedPlain', 'Joined.Arithmetic.ps1', 'JoinedPlain,JoinedBlockPlain'), @('DownloopPlain', 'Downloop.Arithmetic.ps1', 'DownloopPlain'))) {
    $dll = "$Out/$($one[0])-$((Get-FileHash "$PSScriptRoot/$($one[1])").Hash.Substring(0, 12)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $said = & $psc -Mode Compile -SourcePath "$PSScriptRoot/$($one[1])" -OutputPath $dll -Deterministic -ClassName $one[0] -ClassNames $one[2].Split(',') 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC did not compile $($one[1]): $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType($one[0], $true)
}
$repack, $plain, $loop = $types
$from = (Resolve-Path -LiteralPath "$Values/layer0/block$Block/coded").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
$t = $file.Find('model.language_model.layers.0.mlp.down_proj.weight'); if (!$t -or [int]$t.Dimensions[0] -ne 5120 -or [int]$t.Dimensions[1] -ne 136) { throw 'down_proj is missing or not 5,120 by 17,408.' }
$raw = $t.Bytes(0, 5120 * 28 * 136); $two = $plain::Two($raw); $scales = $plain::Steps($raw); $file.Close()
$codes = [IO.File]::ReadAllBytes("$from/inner-turned.i8"); if ($codes.Length -ne 1114112) { throw 'inner-turned.i8 is not 64 rows of 17,408.' }
$bytes = [IO.File]::ReadAllBytes("$from/down.i32"); if ($bytes.Length -ne 1310720) { throw 'down.i32 has another size.' }
$reference = [int[]]::new(327680); [Buffer]::BlockCopy($bytes, 0, $reference, 0, 1310720)
$names = 'downloop', 'downloop-high', 'downloop-low'; [int[]]$starts = 0, 2146483647, -2146483648
$starts[2] = -2147483648 + 1000000
$tables = [byte[]]::new(2720 * 640); $sums = [int[]]::new(983040); $counts = [int[]]::new(32 * 3 * 5120); $bad = [int[]]::new(5120); $most = [long[]]::new(5120)
$threads = [Environment]::ProcessorCount
0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel {
    $L = $using:loop; $n = $using:threads
    $L::Columns($using:two, $using:scales, $using:codes, $using:Shift, $using:starts, $using:tables, $using:sums, $using:counts, $using:reference, $using:bad, $using:most, [int][Math]::Floor(5120 * $_ / $n), [int][Math]::Floor(5120 * ($_ + 1) / $n))
}
$wrong = 0; foreach ($v in $bad) { $wrong += $v }; if ($wrong) { throw "The 17 slices do not add up to the reference in $wrong of 327,680 words." }
$largest = 0L; foreach ($v in $most) { if ($v -gt $largest) { $largest = $v } }
"PC model: the 17 slice sums add up to the reference's N in 327,680 of 327,680 words; largest |N| of a slice $largest"
# the weights: tile after tile of slice 0, then of slice 1, ...
$tiled = $repack::Repack($two, 4352, 5120, 544); $weightsBySlice = [byte[]]::new($tiled.Length)
for ($s = 0; $s -lt 17; $s++) { for ($tile = 0; $tile -lt 160; $tile++) { [Buffer]::BlockCopy($tiled, 139264 * $tile + 8192 * $s, $weightsBySlice, 8192 * (160 * $s + $tile), 8192) } }
# the activations: a block of 32 inputs holds 64 rows, each byte the code plus 128
$acts = [byte[]]::new(1114112)
for ($row = 0; $row -lt 64; $row++) { for ($k = 0; $k -lt 17408; $k += 32) { $at = 17408 * $row + $k; $to = 2048 * ($k -shr 5) + 32 * $row; for ($i = 0; $i -lt 32; $i++) { $acts[$to + $i] = [byte]($codes[$at + $i] -bxor 128) } } }
$columns = [byte[]]::new(4096); $p = 0; foreach ($e in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($columns, 256 * $p + 4 * $column) }; $p++ }
for ($a = 0; $a -lt 3; $a++) {
    $to = "$Out/$($names[$a])"; $null = New-Item -ItemType Directory -Force -Path $to
    $params = [byte[]]::new(128); [BitConverter]::GetBytes([int]$Shift).CopyTo($params, 0); [BitConverter]::GetBytes([int]$starts[$a]).CopyTo($params, 4)
    $all = [IO.MemoryStream]::new(); foreach ($part in $columns, $params, $tables, $weightsBySlice) { $all.Write($part, 0, $part.Length) }
    $expected = [byte[]]::new(1310720 + 128); [Buffer]::BlockCopy($sums, 1310720 * $a, $expected, 0, 1310720)
    $lanes = [int[]]::new(32); $saturated = 0; for ($n = 0; $n -lt 5120; $n++) { for ($o = 0; $o -lt 32; $o++) { $v = $counts[32 * (5120 * $a + $n) + $o]; $lanes[$o] += $v; $saturated += $v } }
    [Buffer]::BlockCopy($lanes, 0, $expected, 1310720, 128)
    [IO.File]::WriteAllBytes("$to/check-in.bin", $acts); [IO.File]::WriteAllBytes("$to/check-tables.bin", $all.ToArray()); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected)
    [IO.File]::WriteAllText("$to/check-run.txt", "downloop $($acts.Length) $($all.Length) $(4096 + 1310720 + 128 + 32768)")
    "$($names[$a]): start $($starts[$a]), shift $Shift, $saturated saturated additions; tables and weights $($all.Length) bytes; expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
}
