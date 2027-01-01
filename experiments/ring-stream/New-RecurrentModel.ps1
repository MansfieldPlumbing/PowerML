#requires -Version 7.7
<#
.SYNOPSIS
The recurrent half of layer 0 on the PC in the chip's arithmetic, from x to x1 (norm1 to the residual add), against the layer reference. No phone.
.DESCRIPTION
Experiment only. New-ChainModel.ps1's chain up to x1, with every conversion between two stages the chip's own (Recurrent.Arithmetic.ps1) in place of the PC's
rounding, and the matrices' N exact in whole numbers from the 2-bit weights. Block 1 runs on block 0's tables and three kept rows. Fixed units: the residual
stream and out_proj's result 2^-20, the projections of q, k, v 2^-24, of z 2^-23, the taps' result 2^-24.
What counts as right: x1 within 3 % relative RMS of double precision with no element off by more than 10 % of its row's largest; the 48 tables within 3 %
relative RMS (their rows outside the 10 % mark printed, not passed).
.EXAMPLE
./experiments/ring-stream/New-RecurrentModel.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/recurrent
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties,
    # a folder that gets what New-MlphalfLibrary.ps1 -Projections runs on (block 0), in <Fixture>/projections
    [string]$Fixture)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
. (Join-Path (Split-Path $psc) 'transfer/hexagon-kernels/Folds.ps1')
$joined = "$Out/Recurrent.joined.ps1"; [IO.File]::WriteAllText($joined, (('Recall', 'Chain', 'MlpHalf', 'Recurrent' | ForEach-Object { [IO.File]::ReadAllText("$PSScriptRoot/$_.Arithmetic.ps1") }) -join "`n"))
function Get-Type([string]$source, [string[]]$names) {
    $dll = "$Out/$($names[0])-$((Get-FileHash $source).Hash.Substring(0, 12)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $said = & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $names[0] -ClassNames $names 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC did not compile $source`: $($said | Out-String)" } }
    $made = [Reflection.Assembly]::LoadFrom($dll); foreach ($one in $names) { $made.GetType($one, $true) }
}
$Recall, $C, $Half, $Glue = Get-Type $joined RecallPlain, ChainPlain, MlpHalfPlain, RecurrentPlain
$Row = Get-Type "$PSScriptRoot/Row.Arithmetic.ps1" RowPlain; $Ssm = Get-Type "$PSScriptRoot/Ssm.Arithmetic.ps1" SsmPlain; $Conv = Get-Type "$PSScriptRoot/Conv.Arithmetic.ps1" ConvPlain
$Turn = Get-Type "$PSScriptRoot/Turn.Arithmetic.ps1" TurnPlain; $P = Get-Type "$PSScriptRoot/../bonsai-layer-reference/Layer.Arithmetic.ps1" BonsaiPlain
$J, $null = Get-Type "$PSScriptRoot/Joined.Arithmetic.ps1" JoinedPlain, JoinedBlockPlain
$file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path); $layer = 'model.language_model.layers.0'
function Get-Tensor([string]$name) { $file.Find($name) ?? $(throw "The weights have no $name.") }
function Get-Weight([string]$name, [int]$count) { , [float[]](Get-Tensor $name).Floats(0, $count) }
function Get-Signs([int]$width) { , [int[]](Get-Tensor "signs.$width").Bytes(0, $width).ForEach({ $_ -gt 127 ? -1 : 0 }) }
$threads = [Math]::Min(16, [Environment]::ProcessorCount); $matrices = @{}
# a matrix's exact N on 64 rows of codes, its columns' least E and the least of those
function Invoke-Matrix([string]$name, [byte[]]$codes) {
    if (!$matrices.ContainsKey($name)) {
        $t = Get-Tensor "$layer.$name.weight"; $raw = $t.Bytes(0, $t.Length)
        $matrices[$name] = @{ Outputs = [int]$t.Dimensions[0]; Groups = [int]$t.Dimensions[1]; Two = $J::Two($raw); Scales = $J::Steps($raw); Least = [int[]]::new([int]$t.Dimensions[0]) }
    }
    $m = $matrices[$name]; $m.N = [int[]]::new(64 * $m.Outputs)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Half = $using:Half; $m = $using:m; $codes = $using:codes; $n = $using:threads; $Half::Matrix($m.Two, $m.Scales, $m.Outputs, $m.Groups, $codes, $m.N, $m.Least, [int][Math]::Floor($m.Outputs * $_ / $n), [int][Math]::Floor($m.Outputs * ($_ + 1) / $n)) }
    $m.Base = [Linq.Enumerable]::Min([int[]]$m.Least); $m
}
function Convert-N($m, [float[]]$f, [int[]]$top, [int[]]$peak, [int]$power) {
    $made = [int[]]::new($m.N.Length); $most = [long[]]::new(2); $Glue::Fixed($m.N, $m.Least, $m.Base, $f, $top, $peak, $power, $made, $most)
    if ($most[1] -gt $largestN[0]) { $largestN[0] = $most[1] }; Write-Host "  converted: least E spread $([Linq.Enumerable]::Max([int[]]$m.Least) - $m.Base), largest |N| before the multiply $($most[0]), largest result $($most[1])"
    , $made
}
$signs6144 = Get-Signs 6144
$plus = [int[]](Get-Signs 5120).ForEach({ $_ -lt 0 ? -1 : 1 })
$gains1 = Get-Weight "$layer.input_layernorm.weight" 5120; $rows1 = $Row::Tables($gains1, $plus)
$dense = [float[]]::new(491520); [Array]::Copy((Get-Weight "$layer.linear_attn.in_proj_a.weight" 245760), 0, $dense, 0, 245760); [Array]::Copy((Get-Weight "$layer.linear_attn.in_proj_b.weight" 245760), 0, $dense, 245760, 245760)
$denseG = [int[]]::new(96); $denseTables = $Ssm::Tables($dense, $denseG)
$silu = ([type]'GateKernels')::SiluTable(); $convTables = $Conv::Tables((Get-Weight "$layer.linear_attn.conv1d.weight" 40960), $silu)
$speed = [float[]](Get-Weight "$layer.linear_attn.A" 48).ForEach({ -$_ }); $shift = Get-Weight "$layer.linear_attn.dt_bias" 48
$gains = [int[]](Get-Weight "$layer.linear_attn.norm.weight" 128).ForEach({ [Math]::Min(32767, [Math]::Round([double]$_ * 32768)) })
$series = [float[]]::new(8); $term = 1.0; for ($k = 0; $k -lt 8; $k++) { $series[$k] = $term; $term *= [Math]::Log(2.0) / ($k + 1) }
function Get-Floats([string]$path) { $b = [IO.File]::ReadAllBytes($path); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
$state = [int[]]::new(786432); $kept = [float[]]::new(30720); $bad = $false
$largestN = [long[]]::new(1)
foreach ($block in 0, 1) {
    $referenceRoot = (Resolve-Path -LiteralPath $Values).Path; $exact = "$referenceRoot/layer0/block$block/exact"
    # ---- x in 2^-20, its floats, the first norm's row step: codes of 128 rows' worth, E and P, 1 / RMS
    $x = $C::Whole([double[]]$P::Wide((Get-Floats "$exact/x.f32")), 1048576.0); $xf = $C::Floats($x, [Math]::Pow(2, -20))
    $codes = [byte[]]::new(327680); $found = [int[]]::new(128); $Row::Codes($xf, $rows1, 64, $codes, $found)
    $f = $C::Scales($xf); $top = [int[]]::new(64); $peak = [int[]]::new(64); for ($r = 0; $r -lt 64; $r++) { $top[$r] = $found[2 * $r]; $peak[$r] = $found[2 * $r + 1] }
    # ---- the projections, each N to its fixed unit by its row's factor
    $qkv = Invoke-Matrix 'linear_attn.in_proj_qkv' $codes; $mixed = Convert-N $qkv $f $top $peak ($qkv.Base - 1)
    $z = Invoke-Matrix 'linear_attn.in_proj_z' $codes; $side = Convert-N $z $f $top $peak ($z.Base - 2)
    if ($Fixture -and $block -eq 0) {
        # what New-MlphalfLibrary.ps1 -Projections runs on: parameters (K of qkv and z, each column's E less the base), column tables, the row step's tables, the
        # fold tables and the weights, 320 tiles of qkv and then 192 of z
        $all = [byte[]]::new(22646784); $Repack = Get-Type "$PSScriptRoot/MlpSlice.Arithmetic.ps1" MlpSlicePlain
        $words = [int[]]@(($qkv.Base - 153), ($z.Base - 154)); [Buffer]::BlockCopy($words, 0, $all, 0, 8)
        $first = 0; $slice = 0
        foreach ($one in $qkv, $z) {
            $by = [int[]]::new($one.Outputs); for ($i = 0; $i -lt $one.Outputs; $i++) { $by[$i] = $one.Least[$i] - $one.Base }; [Buffer]::BlockCopy($by, 0, $all, 4096 + 8192 * $slice, 4 * $one.Outputs)
            0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Glue = $using:Glue; $m = $using:one; $n = $using:threads; $Glue::Tables($m.Two, $m.Scales, $using:all, 296192, $using:first, [int][Math]::Floor($m.Outputs * $_ / $n), [int][Math]::Floor($m.Outputs * ($_ + 1) / $n)) }
            foreach ($line in 0, 63) { $wrong = $Glue::Differ($one.Two, $all, 296192, $first, $codes, $one.N, $one.Outputs, $line); if ($wrong) { throw "The fold tables and the weights give another N in $wrong columns of row $line." } }
            $tiled = $Repack::Repack($one.Two, 1280, $one.Outputs, 160); [Buffer]::BlockCopy($tiled, 0, $all, 1675264 + 40960 * $first, $tiled.Length)
            $first += $one.Outputs / 32; $slice += $one.Outputs / 2048
        }
        $pass = 0; foreach ($e in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($all, 210176 + 256 * $pass + 4 * $column) }; $pass++ }
        [Array]::Copy($rows1, 0, $all, 214272, 61440)
        $in = [byte[]]::new(2621440); [Buffer]::BlockCopy($x, 0, $in, 0, 1310720)
        $expected = [byte[]]::new(4194304); for ($r = 0; $r -lt 64; $r++) { [Buffer]::BlockCopy($mixed, 40960 * $r, $expected, 65536 * $r, 40960); [Buffer]::BlockCopy($side, 24576 * $r, $expected, 65536 * $r + 40960, 24576) }
        $to = "$Fixture/projections"; $null = New-Item -ItemType Directory -Force -Path $to
        [IO.File]::WriteAllBytes("$to/check-in.bin", $in); [IO.File]::WriteAllBytes("$to/check-tables.bin", $all); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected)
        # the model's exact N, qkv's then z's, for Test-Projections.ps1
        $words = [byte[]]::new(4194304); [Buffer]::BlockCopy($qkv.N, 0, $words, 0, 2621440); [Buffer]::BlockCopy($z.N, 0, $words, 2621440, 1572864); [IO.File]::WriteAllBytes("$to/n.bin", $words)
        $words = [byte[]]::new(768); [Buffer]::BlockCopy($f, 0, $words, 0, 256); [Buffer]::BlockCopy($found, 0, $words, 256, 512); [IO.File]::WriteAllBytes("$to/row.bin", $words)
        [IO.File]::WriteAllText("$to/check-run.txt", "mlphalf $($in.Length) $($all.Length) 7229824 3035520")
        "projections: expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
    }
    # ---- the normed rows for the two dense matrices (two single-precision multiplies a number), their sums, fade and rate
    $normed = [float[]]::new(327680); $C::Norm($xf, $gains1, $found, $normed, [double[]]::new(64))
    $sums = [int[]]::new(6208); $Ssm::Sums($normed, $denseTables, $sums)
    $fade = [float[]]::new(3072); $rate = [float[]]::new(3072)
    for ($r = 0; $r -lt 64; $r++) { for ($n = 0; $n -lt 48; $n++) {
        $fade[48 * $r + $n] = [float]($sums[96 * $r + $n] * [Math]::Pow(2, $sums[6144 + $r] + $denseG[$n] - 144)); $rate[48 * $r + $n] = [float]($sums[96 * $r + 48 + $n] * [Math]::Pow(2, $sums[6144 + $r] + $denseG[48 + $n] - 144)) } }
    # ---- the taps over the three kept rows and these, their result brought to 2^-24 by one shift, the recurrence
    $all = [float[]]::new(686080); [Array]::Copy($kept, 0, $all, 0, 30720); $mf = $C::Floats($mixed, [Math]::Pow(2, -24)); [Array]::Copy($mf, 0, $all, 30720, 655360); [Array]::Copy($mf, 61 * 10240, $kept, 0, 30720)
    $taps = [int[]]::new(655360); $bent = [int[]]::new(655360); $convExponent = $Conv::Run($all, $convTables, $taps, $bent)
    $places = [BitConverter]::ToInt32($convTables, 164288) + $convExponent - 154 + 24; $bentFixed = $Glue::Shifted($bent, $places)
    $e = [int[]]::new(393216); $Recall::Run($bentFixed, $fade, $rate, $speed, $shift, $gains, $series, $state, $side, $silu, $e)
    # ---- the result's codes, out_proj, its N to 2^-20 (no 1 / RMS here: the row's factor is its turn's E and P), and the residual add
    $codes = [byte[]]::new(393216); $Turn::Codes($e, $signs6144, 64, 6144, $codes, $found)
    $one = [float[]]::new(64); [Array]::Fill($one, [float]1.0); for ($r = 0; $r -lt 64; $r++) { $top[$r] = 152 - $found[2 * $r]; $peak[$r] = $found[2 * $r + 1] }
    $o = Invoke-Matrix 'linear_attn.out_proj' $codes; $back = Convert-N $o $one $top $peak ($o.Base - 28)
    $x1 = $Glue::Added($x, $back)
    if ($Fixture -and $block -eq 0) {
        # what New-MlphalfLibrary.ps1 -OutProj runs on: parameters (K, each row's places a and largest sum P, each column's E less the base), column tables, the codes
        # as the chip lays activations (32 inputs' 64 rows in 2,048 bytes), the half tiles' fold tables and the weights
        $all = [byte[]]::new(9089024); $Repack = Get-Type "$PSScriptRoot/MlpSlice.Arithmetic.ps1" MlpSlicePlain
        [BitConverter]::GetBytes([int]($o.Base - 28)).CopyTo($all, 0); [Buffer]::BlockCopy($found, 0, $all, 1280, 512)
        $by = [int[]]::new(5120); for ($i = 0; $i -lt 5120; $i++) { $by[$i] = $o.Least[$i] - $o.Base }; [Buffer]::BlockCopy($by, 0, $all, 4096, 20480)
        $pass = 0; foreach ($e_ in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e_ -shl 10)).CopyTo($all, 210176 + 256 * $pass + 4 * $column) }; $pass++ }
        for ($line = 0; $line -lt 64; $line++) { for ($i = 0; $i -lt 6144; $i += 32) { [Array]::Copy($codes, 6144 * $line + $i, $all, 831488 + 2048 * ($i -shr 5) + 32 * $line, 32) } }
        0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $Glue = $using:Glue; $w = $using:o; $n = $using:threads; $Glue::HalfTables($w.Two, $w.Scales, $using:all, 296192, [int][Math]::Floor(5120 * $_ / $n), [int][Math]::Floor(5120 * ($_ + 1) / $n)) }
        foreach ($line in 0, 63) { $wrong = $Glue::HalfDiffer($o.Two, $all, 296192, $codes, $o.N, $line); if ($wrong) { throw "The half tiles' tables and the weights give another N in $wrong columns of row $line." } }
        $tiled = $Repack::Repack($o.Two, 1536, 5120, 192); [Buffer]::BlockCopy($tiled, 0, $all, 1224704, $tiled.Length)
        $to = "$Fixture/outproj"; $null = New-Item -ItemType Directory -Force -Path $to
        [IO.File]::WriteAllBytes("$to/check-in.bin", [byte[]]::new(2621440)); [IO.File]::WriteAllBytes("$to/check-tables.bin", $all)
        $expected = [byte[]]::new(1310720); [Buffer]::BlockCopy($back, 0, $expected, 0, 1310720); [IO.File]::WriteAllBytes("$to/check-expected.bin", $expected)
        $words = [byte[]]::new(1310720); [Buffer]::BlockCopy($o.N, 0, $words, 0, 1310720); [IO.File]::WriteAllBytes("$to/n.bin", $words)
        [IO.File]::WriteAllText("$to/check-run.txt", "mlphalf 2621440 $($all.Length) 4346240 3035520")
        "outproj: expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
    }
    "block $block`: least E: qkv $($qkv.Base), z $($z.Base), out $($o.Base); largest converted number so far $($largestN[0]) ($(($largestN[0] / 2147483647.0).ToString('0.000', $culture)) of int32); the taps' result shifted by $places"
    foreach ($one_ in @(@('x1', $C::Doubles($x1, [Math]::Pow(2, -20)), 5120), @('state', $C::Doubles($state, [Math]::Pow(2, -24)), 128))) {
        $name, $got, $width = $one_; $off = $C::Off($got, (Get-Floats "$exact/$name.f32"), $width)
        [string]::Format($culture, 'block {0} {1}: relative RMS {2:0.000000}, worst {3:0.000000} of a row''s largest, {4} rows outside the 10% mark', $block, $name, $off[0], $off[1], $off[2])
        if ($off[0] -gt 0.03 -or ($name -ne 'state' -and $off[2] -gt 0)) { $bad = $true }
    }
    $words = [byte[]]::new(1310720); [Buffer]::BlockCopy($back, 0, $words, 0, 1310720); "block $block`: out_proj's result (what the MLP half's join adds), SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($words)))"
}
$file.Close()
if ($bad) { throw 'The recurrent half is outside the tolerance.' }
'the recurrent half is within the tolerance on both blocks'
