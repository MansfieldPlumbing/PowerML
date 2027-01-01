#requires -Version 7.7
<#
.SYNOPSIS
The MLP half of layer 0 in the chip's whole-number arithmetic against the layer reference, on blocks 0 and 1. No phone, no kernel.
.DESCRIPTION
Experiment only. Input: the reference's x1 in 2^-20. Output: x2, judged against exact/x2.f32 by both limits: 3 % relative RMS and no element off by more than 10 % of its
row's largest. The one code gain is from block 0. MlpHalf.Arithmetic.ps1 says every conversion.
.EXAMPLE
./experiments/ring-stream/New-MlpHalfModel.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/mlphalf
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out,
    [string]$Faculties, [ValidateRange(1, 8)][int]$DownShift = 1,
    # write the -Check folders of New-InnerLibrary.ps1 (inner, inner-cut) and New-MlphalfLibrary.ps1 (mlphalf, mlphalf-cut, mlphalf-block1) under here. Also: New-InnerLibrary.ps1's -Check files, block 0; the second has codes 8 times as large, so that many are cut
    [string]$Fixture)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
. (Join-Path (Split-Path $psc) 'transfer/hexagon-kernels/Folds.ps1')
function Get-Type([string]$source, [string[]]$names) {
    $dll = "$Out/$($names[0])-$((Get-FileHash $source).Hash.Substring(0, 12)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $said = & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $names[0] -ClassNames $names 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC did not compile $source`: $($said | Out-String)" } }
    $made = [Reflection.Assembly]::LoadFrom($dll); foreach ($one in $names) { $made.GetType($one, $true) }
}
$joined = "$Out/MlpHalf.joined.ps1"; [IO.File]::WriteAllText($joined, (('Recall', 'Chain', 'MlpHalf' | ForEach-Object { [IO.File]::ReadAllText("$PSScriptRoot/$_.Arithmetic.ps1") }) -join "`n"))
$Recall, $C, $Half = Get-Type $joined RecallPlain, ChainPlain, MlpHalfPlain
$Row = Get-Type "$PSScriptRoot/Row.Arithmetic.ps1" RowPlain; $J, $null = Get-Type "$PSScriptRoot/Joined.Arithmetic.ps1" JoinedPlain, JoinedBlockPlain
$file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path); $layer = 'model.language_model.layers.0'
function Get-Tensor([string]$name) { $file.Find($name) ?? $(throw "The weights have no $name.") }
$threads = [Environment]::ProcessorCount
$matrices = foreach ($name in 'gate', 'up', 'down') {
    $t = Get-Tensor "$layer.mlp.${name}_proj.weight"; $raw = $t.Bytes(0, $t.Length)
    @{ Outputs = [int]$t.Dimensions[0]; Groups = [int]$t.Dimensions[1]; Two = $J::Two($raw); Scales = $J::Steps($raw); Least = [int[]]::new([int]$t.Dimensions[0]) }
}
$gate, $up, $down = $matrices
[int[]]$signs = (Get-Tensor 'signs.17408').Bytes(0, 17408).ForEach({ $_ -gt 127 ? -1 : 0 })
$gains = [float[]](Get-Tensor "$layer.post_attention_layernorm.weight").Floats(0, 5120)
$rows2 = $Row::Tables($gains, [int[]](Get-Tensor 'signs.5120').Bytes(0, 5120).ForEach({ $_ -gt 127 ? -1 : 1 })); $silu = ([type]'GateKernels')::SiluTable()
function Get-Floats([string]$path) { $b = [IO.File]::ReadAllBytes($path); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
$gain = 0; $places = 0; $bad = $false
foreach ($block in 0, 1) {
    $exact = "$((Resolve-Path -LiteralPath $Values).Path)/layer0/block$block/exact"
    $reference = Get-Floats "$exact/x1.f32"; $x1 = [int[]]::new(327680); for ($i = 0; $i -lt 327680; $i++) { $x1[$i] = [int][Math]::Round([double]$reference[$i] * 1048576.0) }
    $floats = $C::Floats($x1, [Math]::Pow(2, -20)); $codes = [byte[]]::new(327680); $found = [int[]]::new(128); $Row::Codes($floats, $rows2, 64, $codes, $found); $f = $C::Scales($floats)
    foreach ($m in $gate, $up) {
        $m.N = [int[]]::new(1114112)
        0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Half = $using:Half; $m = $using:m; $codes = $using:codes; $n = $using:threads; $Half::Matrix($m.Two, $m.Scales, $m.Outputs, $m.Groups, $codes, $m.N, $m.Least, [int][Math]::Floor($m.Outputs * $_ / $n), [int][Math]::Floor($m.Outputs * ($_ + 1) / $n)) }
    }
    $baseGate = [Linq.Enumerable]::Min([int[]]$gate.Least); $baseUp = [Linq.Enumerable]::Min([int[]]$up.Least)
    $h = [int[]]::new(1114112); $most = [long[]]::new(2); $Half::Gates($gate.N, $up.N, $gate.Least, $up.Least, $baseGate, $baseUp, $f, $found, $signs, $silu, $h, $most)
    $top = [long[]]::new(1); $Half::Transform($h, $top)
    if ($block -eq 0) {
        $places = 1; while ([Math]::Floor(127.0 * [Math]::Pow(2, 15 + $places) / $top[0]) -lt 16384) { $places++ }
        $gain = [int][Math]::Floor(127.0 * [Math]::Pow(2, 15 + $places) / $top[0])
        "one code gain for all rows and pieces: $gain, then $places places (largest transformed h of block 0: $($top[0])); least E: gate $baseGate, up $baseUp"
    }
    $cut = [long[]]::new(1); $inner = [byte[]]::new(1114112); $Half::Codes($h, $gain, $places, $inner, $cut)
    if ($Fixture -and $block -eq 0) {
        $in = [byte[]]::new(8912896); $pack = [int[]]::new(2228224)
        foreach ($k in 0..16) { foreach ($t in 0..63) { $m = $t -lt 32 ? $gate : $up; for ($r = 0; $r -lt 64; $r++) { [Array]::Copy($m.N, 17408 * $r + 1024 * $k + 32 * ($t % 32), $pack, 2048 * (64 * $k + $t) + 32 * $r, 32) } } }
        [Buffer]::BlockCopy($pack, 0, $in, 0, $in.Length)
        $tables = [byte[]]::new(210176)
        $words = [int[]]::new(32); $words[0] = $baseGate - 154; $words[1] = $baseUp - 151; [Buffer]::BlockCopy($f, 0, $tables, 128, 256); [Buffer]::BlockCopy($found, 0, $tables, 384, 512); [Array]::Copy($silu, 0, $tables, 896, 384)
        foreach ($one in @(@($gate, $baseGate, 1280), @($up, $baseUp, 70912))) { $x = [int[]]::new(17408); for ($i = 0; $i -lt 17408; $i++) { $a = $one[0].Least[$i] - $one[1]; if ($a -gt 15) { throw 'A column is too far above the base.' }; $x[$i] = 1 -shl $a }; [Buffer]::BlockCopy($x, 0, $tables, $one[2], 69632) }
        [Buffer]::BlockCopy($signs, 0, $tables, 140544, 69632)
        foreach ($case in @(@('inner', $places), @('inner-cut', ($places - 3)))) {
            $name, $by = $case; $words[2] = $gain -shl 16; $words[3] = $by; [Buffer]::BlockCopy($words, 0, $tables, 0, 128)
            $n = [long[]]::new(1); $got = [byte[]]::new(1114112); $Half::Codes($h, $gain, $by, $got, $n)
            $expected = [byte[]]::new(1114240); $lanes = [int[]]::new(32)
            for ($r = 0; $r -lt 64; $r++) { for ($column = 0; $column -lt 17408; $column += 32) { [Array]::Copy($got, 17408 * $r + $column, $expected, 2048 * ($column -shr 5) + 32 * $r, 32) } }
            $Half::Lanes($h, $gain, $by, $lanes); [Buffer]::BlockCopy($lanes, 0, $expected, 1114112, 128)
            $to = "$Fixture/$name"; $null = New-Item -ItemType Directory -Force -Path $to
            [IO.File]::WriteAllBytes("$to/check-in.bin", $in); [IO.File]::WriteAllBytes("$to/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected)
            [IO.File]::WriteAllText("$to/check-run.txt", "inner $($in.Length) $($tables.Length) $(4096 + 1114240 + 32768)")
            "$name`: $($n[0]) codes cut; expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
        }
    }
    $x2 = [int[]]::new(327680); $counts = [int[]]::new(5120); $sums = [long[]]::new(5120)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Half = $using:Half; $m = $using:down; $n = $using:threads; $Half::Down2($m.Two, $m.Scales, $using:inner, $using:DownShift, $using:gain, $using:places, $using:x1, $using:x2, $using:counts, $using:sums, [int][Math]::Floor(5120 * $_ / $n), [int][Math]::Floor(5120 * ($_ + 1) / $n)) }
    $saturated = [Linq.Enumerable]::Sum([int[]]$counts); $largest = [Linq.Enumerable]::Max([long[]]$sums)
    [string]::Format($culture, 'block {0}: {1} codes cut, {2} saturated additions; of int32: gate N {3:0.0000}, up N {4:0.0000}, transform {5:0.0000}, down sum {6:0.0000}', $block, $cut[0], $saturated, ($most[0] / 2147483647.0), ($most[1] / 2147483647.0), ($top[0] / 2147483647.0), ($largest / 2147483647.0))
    if ($Fixture) {
        if ($block -eq 0) {
            # buffer 2 of the whole half: the inner stage's parameters, column tables, the row step's tables, down's shifts, the fold tables, the weights piece by piece
            $all = [byte[]]::new(71808256)
            [Array]::Copy($silu, 0, $all, 896, 384)
            foreach ($one in @(@($gate, $baseGate, 1280), @($up, $baseUp, 70912))) { $x = [int[]]::new(17408); for ($i = 0; $i -lt 17408; $i++) { $a = $one[0].Least[$i] - $one[1]; if ($a -gt 15) { throw 'A column is too far above the base.' }; $x[$i] = 1 -shl $a }; [Buffer]::BlockCopy($x, 0, $all, $one[2], 69632) }
            [Buffer]::BlockCopy($signs, 0, $all, 140544, 69632)
            $p = 0; foreach ($e in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($all, 210176 + 256 * $p + 4 * $column) }; $p++ }
            [Array]::Copy($rows2, 0, $all, 214272, 61440)
            $side = 0; foreach ($m in $gate, $up) {
                0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Half = $using:Half; $m = $using:m; $n = $using:threads; $Half::Tables($m.Two, $m.Scales, $using:side, $using:all, 296192, [int][Math]::Floor(17408 * $_ / $n), [int][Math]::Floor(17408 * ($_ + 1) / $n)) }
                $side++
            }
            0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Half = $using:Half; $m = $using:down; $n = $using:threads; $Half::DownTables($m.Two, $m.Scales, $using:all, 3220736, $m.Least, [int][Math]::Floor(5120 * $_ / $n), [int][Math]::Floor(5120 * ($_ + 1) / $n)) }
            $repack = (Get-Type "$PSScriptRoot/MlpSlice.Arithmetic.ps1" MlpSlicePlain)
            $tiled = foreach ($m in $gate, $up) { , $repack::Repack($m.Two, 32 * $m.Groups, 17408, 4 * $m.Groups) }
            $tiledDown = $repack::Repack($down.Two, 4352, 5120, 544)
            for ($k = 0; $k -lt 17; $k++) {
                $at = 4961536 + 3932160 * $k
                [Buffer]::BlockCopy($tiled[0], 1310720 * $k, $all, $at, 1310720); [Buffer]::BlockCopy($tiled[1], 1310720 * $k, $all, $at + 1310720, 1310720)
                for ($tile = 0; $tile -lt 160; $tile++) { [Buffer]::BlockCopy($tiledDown, 139264 * $tile + 8192 * $k, $all, $at + 2621440 + 8192 * $tile, 8192) }
            }
        }
        $cases = $block -eq 0 ? @(@('mlphalf', $places), @('mlphalf-cut', ($places - 3))) : @(, @('mlphalf-block1', $places))
        foreach ($case in $cases) {
            $name, $by = $case
            $codesBy = [byte[]]::new(1114112); $n = [long[]]::new(1); $Half::Codes($h, $gain, $by, $codesBy, $n)
            $x2By = [int[]]::new(327680); $countsBy = [int[]]::new(5120); $sumsBy = [long[]]::new(5120)
            0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Half = $using:Half; $m = $using:down; $w = $using:threads; $Half::Down2($m.Two, $m.Scales, $using:codesBy, $using:DownShift, $using:gain, $using:by, $using:x1, $using:x2By, $using:countsBy, $using:sumsBy, [int][Math]::Floor(5120 * $_ / $w), [int][Math]::Floor(5120 * ($_ + 1) / $w)) }
            $words = [int[]]::new(6); $words[0] = $baseGate - 154; $words[1] = $baseUp - 151; $words[2] = $gain -shl 16; $words[3] = $by; $words[4] = $DownShift
            $words[5] = [int][Math]::Min(32767, [Math]::Floor(536870912.0 / $gain + 0.5)) -shl 16; [Buffer]::BlockCopy($words, 0, $all, 0, 24)
            $right = [int[]]::new(5120); for ($i = 0; $i -lt 5120; $i++) { $right[$i] = 27 - $down.Least[$i] - $DownShift - $by }; [Buffer]::BlockCopy($right, 0, $all, 275712, 20480)
            $expected = [byte[]]::new(1310976); [Buffer]::BlockCopy($x2By, 0, $expected, 0, 1310720)
            $lanes = [int[]]::new(64); $cutLanes = [int[]]::new(32); $Half::Lanes($h, $gain, $by, $cutLanes); [Array]::Copy($cutLanes, $lanes, 32)
            for ($i = 0; $i -lt 5120; $i++) { $lanes[32 + $i % 32] += $countsBy[$i] }
            [Buffer]::BlockCopy($lanes, 0, $expected, 1310720, 256)
            $to = "$Fixture/$name"; $null = New-Item -ItemType Directory -Force -Path $to
            $checkIn = [byte[]]::new(2621440); [Buffer]::BlockCopy($x1, 0, $checkIn, 0, 1310720)
            [IO.File]::WriteAllBytes("$to/check-in.bin", $checkIn); [IO.File]::WriteAllBytes("$to/check-tables.bin", $all); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected)
            [IO.File]::WriteAllText("$to/check-run.txt", "mlphalf $($checkIn.Length) $($all.Length) 3035520")
            "$name`: $($n[0]) codes cut, $([Linq.Enumerable]::Sum($countsBy)) saturated additions; expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
        }
    }
    $off = $C::Off($C::Doubles($x2, [Math]::Pow(2, -20)), (Get-Floats "$exact/x2.f32"), 5120)
    [string]::Format($culture, 'block {0}: x2 relative RMS {1:0.000000}, worst over its row''s largest {2:0.000000}, rows over a tenth {3}', $block, $off[0], $off[1], $off[2])
    if ($off[0] -gt 0.03 -or $off[2] -gt 0) { $bad = $true }
}
$file.Close()
if ($bad) { throw 'The MLP half is NOT within the tolerance.' }
'the MLP half is within the tolerance on both blocks'
