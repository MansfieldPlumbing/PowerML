#requires -Version 7.7
<#
.SYNOPSIS
Layer 0 chained on the PC in the chip's arithmetic: every stage reads what the stage before it made, with units fixed ahead. No phone.
.DESCRIPTION
Experiment only. Blocks 0 and 1 of the layer reference, block 1 with block 0's tables and three kept rows. The stage models are the ones the chip was held against
(Row, Ssm, Conv, Recall, Turn); the matrices are exact whole-number sums of their input codes; Chain.Arithmetic.ps1 says what stands between them.
What counts as right (provisional, the project lead's choice, after the first run): against double precision (exact/), the layer's output (x2) within 3 % relative RMS with
no element off by more than 10 % of its row's largest; the 48 tables within 3 % relative RMS, as the README reads, and their rows outside the 10 % mark printed, not passed. down's fold has to stay in int32 on these blocks; NOT PROVEN for all inputs.
The MLP's one code step is the largest transformed h of block 0 over 127. No chip kernel computes this chain yet; the conversions between units are the PC's rounding.
.EXAMPLE
./experiments/ring-stream/New-ChainModel.ps1 -Weights <weights .safetensors> -Values <values folder> -PscPath <PSC.ps1> -Out build/ring-stream/chain
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out, [string]$Faculties,
    # down_proj's slice sums are shifted right by this, with rounding, before they are added: this layer's setting (0 would be the exact sum)
    [ValidateRange(0, 8)][int]$DownShift = 1)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors', 'NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
. (Join-Path (Split-Path $psc) 'transfer/hexagon-kernels/Folds.ps1')
$joined = "$Out/Chain.joined.ps1"; [IO.File]::WriteAllText($joined, [IO.File]::ReadAllText("$PSScriptRoot/Recall.Arithmetic.ps1") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot/Chain.Arithmetic.ps1"))
function Get-Type([string]$source, [string[]]$names) {
    $dll = "$Out/$($names[0])-$((Get-FileHash $source).Hash.Substring(0, 12)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $said = & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $names[0] -ClassNames $names 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC did not compile $source`: $($said | Out-String)" } }
    $made = [Reflection.Assembly]::LoadFrom($dll); foreach ($one in $names) { $made.GetType($one, $true) }
}
$Row = Get-Type "$PSScriptRoot/Row.Arithmetic.ps1" RowPlain; $Ssm = Get-Type "$PSScriptRoot/Ssm.Arithmetic.ps1" SsmPlain; $Conv = Get-Type "$PSScriptRoot/Conv.Arithmetic.ps1" ConvPlain
$Turn = Get-Type "$PSScriptRoot/Turn.Arithmetic.ps1" TurnPlain; $P = Get-Type "$PSScriptRoot/../bonsai-layer-reference/Layer.Arithmetic.ps1" BonsaiPlain
$Recall, $C = Get-Type $joined RecallPlain, ChainPlain
$file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path); $layer = 'model.language_model.layers.0'
function Get-Tensor([string]$name) { $file.Find($name) ?? $(throw "The weights have no $name.") }
function Get-Weight([string]$name, [int]$count) { , [float[]](Get-Tensor $name).Floats(0, $count) }
function Get-Signs([int]$width) { , [int[]](Get-Tensor "signs.$width").Bytes(0, $width).ForEach({ $_ -gt 127 ? -1 : 0 }) }
$threads = [Math]::Min(16, [Environment]::ProcessorCount); $matrices = @{}
function Invoke-Matrix([string]$name, [double[]]$codes) {
    if (!$matrices.ContainsKey($name)) {
        $t = Get-Tensor "$layer.$name.weight"; $outputs = [int]$t.Dimensions[0]; $groups = [int]$t.Dimensions[1]; $raw = $t.Bytes(0, $t.Length)
        $m = @{ Outputs = $outputs; Inputs = 128 * $groups; T = [sbyte[]]::new([long]$outputs * 128 * $groups); S = $P::Scales($raw, $outputs * $groups); Least = [int[]]::new($outputs) }
        $P::Codes($raw, $groups, $m.T, 0, $outputs); $null = $P::Least($m.S, $groups, $m.Least); $matrices[$name] = $m
    }
    $m = $matrices[$name]; $z = $P::About($codes); $y = [double[]]::new(64 * $m.Outputs)
    0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $P = $using:P; $m = $using:m; $z = $using:z; $y = $using:y; $n = $using:threads; $P::Ternary($m.T, $m.S, $m.Outputs, $m.Inputs, $z, $y, [int][Math]::Floor($m.Outputs * $_ / $n), [int][Math]::Floor($m.Outputs * ($_ + 1) / $n)) }
    , $y
}
$signs5120 = Get-Signs 5120; $signs6144 = Get-Signs 6144; $signsInner = Get-Signs 17408
$plus = [int[]]$signs5120.ForEach({ $_ -lt 0 ? -1 : 1 })
$gains1 = Get-Weight "$layer.input_layernorm.weight" 5120; $gains2 = Get-Weight "$layer.post_attention_layernorm.weight" 5120
$rows1 = $Row::Tables($gains1, $plus); $rows2 = $Row::Tables($gains2, $plus)
$dense = [float[]]::new(491520); [Array]::Copy((Get-Weight "$layer.linear_attn.in_proj_a.weight" 245760), 0, $dense, 0, 245760); [Array]::Copy((Get-Weight "$layer.linear_attn.in_proj_b.weight" 245760), 0, $dense, 245760, 245760)
$denseG = [int[]]::new(96); $denseTables = $Ssm::Tables($dense, $denseG)
$silu = ([type]'GateKernels')::SiluTable(); $convTables = $Conv::Tables((Get-Weight "$layer.linear_attn.conv1d.weight" 40960), $silu)
$speed = [float[]](Get-Weight "$layer.linear_attn.A" 48).ForEach({ -$_ }); $shift = Get-Weight "$layer.linear_attn.dt_bias" 48
$gains = [int[]](Get-Weight "$layer.linear_attn.norm.weight" 128).ForEach({ [Math]::Min(32767, [Math]::Round([double]$_ * 32768)) })
$series = [float[]]::new(8); $term = 1.0; for ($k = 0; $k -lt 8; $k++) { $series[$k] = $term; $term *= [Math]::Log(2.0) / ($k + 1) }
function Get-Floats([string]$path) { $b = [IO.File]::ReadAllBytes($path); $x = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }
$state = [int[]]::new(786432); $kept = [float[]]::new(30720); $mlpGain = 0L; $bad = $false
foreach ($block in 0, 1) {
    $exact = "$((Resolve-Path -LiteralPath $Values).Path)/layer0/block$block/exact"
    # ---- the residual stream, then the first norm's row step and the four matrices that read it
    $x = $C::Whole([double[]]$P::Wide((Get-Floats "$exact/x.f32")), 1048576.0); $xf = $C::Floats($x, [Math]::Pow(2, -20))
    $codes = [byte[]]::new(327680); $found = [int[]]::new(128); $Row::Codes($xf, $rows1, 64, $codes, $found)
    $normed = [float[]]::new(327680); $steps = [double[]]::new(64); $C::Norm($xf, $gains1, $found, $normed, $steps); $z = $C::Codes($codes)
    $mixed = $P::Stepped((Invoke-Matrix 'linear_attn.in_proj_qkv' $z), $steps); $side = $P::Stepped((Invoke-Matrix 'linear_attn.in_proj_z' $z), $steps)
    $sums = [int[]]::new(6208); $Ssm::Sums($normed, $denseTables, $sums)
    $fade = [float[]]::new(3072); $rate = [float[]]::new(3072)
    for ($r = 0; $r -lt 64; $r++) { for ($n = 0; $n -lt 48; $n++) {
        $fade[48 * $r + $n] = [float]($sums[96 * $r + $n] * [Math]::Pow(2, $sums[6144 + $r] + $denseG[$n] - 144)); $rate[48 * $r + $n] = [float]($sums[96 * $r + 48 + $n] * [Math]::Pow(2, $sums[6144 + $r] + $denseG[48 + $n] - 144)) } }
    # ---- taps and SiLU over the three kept rows and these, the recurrence, and its result's codes
    $all = [float[]]::new(686080); [Array]::Copy($kept, 0, $all, 0, 30720); $mixedFixed = $C::Whole($mixed, 16777216.0); $mf = $C::Floats($mixedFixed, [Math]::Pow(2, -24)); [Array]::Copy($mf, 0, $all, 30720, 655360); [Array]::Copy($mf, 61 * 10240, $kept, 0, 30720)
    $taps = [int[]]::new(655360); $bent = [int[]]::new(655360); $convExponent = $Conv::Run($all, $convTables, $taps, $bent)
    $bentFixed = $C::Whole($C::Doubles($bent, [Math]::Pow(2, [BitConverter]::ToInt32($convTables, 164288) + $convExponent - 154)), 16777216.0)
    $e = [int[]]::new(393216); $Recall::Run($bentFixed, $fade, $rate, $speed, $shift, $gains, $series, $state, $C::Whole($side, 8388608.0), $silu, $e)
    $codes = [byte[]]::new(393216); $Turn::Codes($e, $signs6144, 64, 6144, $codes, $found)
    for ($r = 0; $r -lt 64; $r++) { $steps[$r] = $found[2 * $r + 1] * [Math]::Pow(2, -18 - $found[2 * $r]) / (127 * 32) }
    $back = $P::Stepped((Invoke-Matrix 'linear_attn.out_proj' $C::Codes($codes)), $steps)
    $x1 = $C::Whole($P::Plus($C::Doubles($x, [Math]::Pow(2, -20)), $back), 1048576.0); $x1f = $C::Floats($x1, [Math]::Pow(2, -20))
    # ---- the second norm, gate and up, h, its codes with the one step, down
    $codes = [byte[]]::new(327680); $Row::Codes($x1f, $rows2, 64, $codes, $found); $C::Norm($x1f, $gains2, $found, $normed, $steps); $z = $C::Codes($codes)
    $gate = $C::Whole($P::Stepped((Invoke-Matrix 'mlp.gate_proj' $z), $steps), 8388608.0); $up = $C::Whole($P::Stepped((Invoke-Matrix 'mlp.up_proj' $z), $steps), 67108864.0)
    $h = $C::Inner($gate, $up, $signsInner, $silu)
    $largest = $C::Largest($h)
    if ($block -eq 0) { $mlpGain = [long][Math]::Floor(127.0 * 4294967296.0 / $largest); "MLP: one gain for all rows and pieces, $mlpGain (largest transformed h of block 0 is $largest)" }
    $cut = [long[]]::new(1); $codes = $C::Fixed($h, $mlpGain, $cut)
    # a code of 1 is 2^32 / gain units of the transform, a unit 2^-18 / 32
    $step = [double[]]::new(64); [Array]::Fill($step, [Math]::Pow(2, 32) / $mlpGain * [Math]::Pow(2, -23))
    # down in 17 slices of 1,024 inner channels: each slice's exact int32 sum, shifted, added saturating
    if (!$matrices.ContainsKey('mlp.down_proj')) { $null = Invoke-Matrix 'mlp.down_proj' $codes }
    $m = $matrices['mlp.down_proj']; $ts = [sbyte[]]::new(5242880); $ss = [double[]]::new(40960); $part = [double[]]::new(65536); $sum = [int[]]::new(327680); $counts = [long[]]::new(3)
    for ($slice = 0; $slice -lt 17; $slice++) {
        $C::Slice($m.T, $m.S, $codes, $slice, $ts, $ss, $part); $z = $P::About($part); $y = [double[]]::new(327680)
        0..($threads - 1) | ForEach-Object -ThrottleLimit $threads -Parallel { $P = $using:P; $ts = $using:ts; $ss = $using:ss; $z = $using:z; $y = $using:y; $n = $using:threads; $P::Ternary($ts, $ss, 5120, 1024, $z, $y, [int][Math]::Floor(5120 * $_ / $n), [int][Math]::Floor(5120 * ($_ + 1) / $n)) }
        $C::Accumulate($y, $m.Least, $DownShift, $sum, $counts)
    }
    $x2 = $C::Whole($P::Plus($C::Doubles($x1, [Math]::Pow(2, -20)), $C::Unshifted($sum, $m.Least, $DownShift, $step[0])), 1048576.0)
    [string]::Format($culture, 'block {0}: {1} of {2} MLP codes cut; down, shifted by {3}: {4} saturated additions, largest slice |N| {5:0.0000} and largest sum {6:0.0000} of int32', $block, $cut[0], $h.Length, $DownShift, $counts[0], ($counts[1] / 2147483647.0), ($counts[2] / 2147483647.0))
    foreach ($one in @(@('x2', $C::Doubles($x2, [Math]::Pow(2, -20)), 5120), @('state', $C::Doubles($state, [Math]::Pow(2, -24)), 128))) {
        $name, $got, $width = $one; $off = $C::Off($got, (Get-Floats "$exact/$name.f32"), $width)
        $share = 100.0 * $off[2] / ($got.Length / $width)
        [string]::Format($culture, 'block {0} {1}: relative RMS {2:0.000000}, worst {3:0.000000} of a row''s largest, {4} rows ({5:0.00} %) outside the 10% mark{6}', $block, $name, $off[0], $off[1], $off[2], $share, $(if ($name -eq 'state') { ', not passed' } else { '' }))
        # the output by both limits; the tables by relative RMS only (provisional, the project lead's choice), their rows outside 10 % printed and not passed
        if ($off[0] -gt 0.03 -or ($name -ne 'state' -and $off[2] -gt 0)) { $bad = $true }
    }
    # for information: x1, the same numbers of the reference's own 8-bit set (what the codes alone cost), and the chain against that set
    $coded = Get-Floats "$((Resolve-Path -LiteralPath $Values).Path)/layer0/block$block/coded/state.f32"; $truth = Get-Floats "$exact/state.f32"
    foreach ($one in @(@('x1 against double precision', $C::Doubles($x1, [Math]::Pow(2, -20)), (Get-Floats "$exact/x1.f32"), 5120), @('state of the reference''s coded set against double precision', [double[]]$P::Wide($coded), $truth, 128), @('state against the coded set', $C::Doubles($state, [Math]::Pow(2, -24)), $coded, 128))) {
        $off = $C::Off($one[1], $one[2], $one[3]); [string]::Format($culture, 'block {0}, for information, {1}: relative RMS {2:0.000000}, worst {3:0.000000} of a row''s largest, {4} rows over 0.1', $block, $one[0], $off[0], $off[1], $off[2])
    }
}
$file.Close()
if ($bad) { throw 'The chain is outside the tolerance.' }
'the chain is within the tolerance on both blocks'
