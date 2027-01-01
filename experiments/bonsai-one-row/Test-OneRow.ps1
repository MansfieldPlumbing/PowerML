#requires -Version 7.7
<#
.SYNOPSIS
One row at a time on Bonsai's real weights: the vector unit alone, and the fold behind the matrix unit, both against the layer reference. In QEMU, no phone.
.DESCRIPTION
Takes the codes and N of layers 0 and 3 that ../bonsai-layer-reference/New-LayerReference.ps1 made, and of every ternary matrix three tiles of 32 outputs: the first, the
middle and the last. PSC's RowTile gives N of the first four rows one row at a time, from the weights in the matrix unit's own order; FoldFour gives the same four rows from
the sums that the matrix unit would leave, worked out here in plain whole numbers. Every N has to be the reference's to the bit. QEMU counts packets, not time.
.EXAMPLE
./experiments/bonsai-one-row/Test-OneRow.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon')
$ErrorActionPreference = 'Stop'; $at = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Root = Split-Path (Split-Path $PSScriptRoot); Tool = Split-Path (Resolve-Path -LiteralPath $Psc).Path; Qemu = $Qemu }
. "$($at.Root)/qwen/Qwen.ps1"; Import-Qwen
$plain = @(Get-ChildItem "$($at.Root)/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }
$P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true)
$file = ([type]'Safetensors')::Open("$($at.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])")

# The plain arithmetic, compiled by PSC
$work = "$($at.Root)/build/bonsai-one-row"; $null = New-Item -ItemType Directory -Force $work; $source = "$PSScriptRoot/OneRow.Arithmetic.ps1"; $dll = "$work/OneRowPlain-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"
if (!(Test-Path -LiteralPath $dll)) {
    $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName OneRowPlain } -args "$($at.Tool)/PSC.ps1", $source, $dll 2>&1
    if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile the arithmetic: $($said | Out-String)" }
}
$plainRow = [Reflection.Assembly]::LoadFrom($dll).GetType('OneRowPlain', $true)
function Get-Tile($tensor, [int]$first, [byte[]]$codes, [int]$inputs) {
    $groups = $inputs / 128; $row = [int]($tensor.Length / $tensor.Dimensions[0]); $raw = $tensor.Bytes([long]$row * $first, 32 * $row)
    $t = [sbyte[]]::new(32 * $inputs); $P::Codes($raw, $groups, $t, 0, 32); $s = $P::Scales($raw, 32 * $groups); $least = [int[]]::new(32); $null = $P::Least($s, $groups, $least)
    $steps = $plainRow::Steps($s, $least, $groups); $seed = [int[]]::new(32); @{ Weights = $plainRow::Packed($t, $inputs); Steps = $steps; Planes = $plainRow::Planes($t, $codes, $inputs, $steps, $seed); Seed = $seed }
}
# PSC's own way to run a kernel in QEMU, from its kernel test: everything before its first check
$lines = [IO.File]::ReadAllLines("$($at.Tool)/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$($at.Tool)/transfer/hexagon-kernels'"))) -Qemu $at.Qemu -Runtime "$($at.Root)/build/bonsai-one-row"
function Get-Raw([Array]$x) { $b = [byte[]]::new([Buffer]::ByteLength($x)); [Buffer]::BlockCopy($x, 0, $b, 0, $b.Length); , $b }
$code = @{ Sums = (Get-Code ([OneRowKernels]::RowSums('k'))); Tile = (Get-Code ([OneRowKernels]::RowTile('k')) -Plain); Four = (Get-Code ([OneRowKernels]::FoldFour('k')) -Plain) }
$bad = 0
foreach ($one in @(
        @(0, 'n1', 'linear_attn.in_proj_qkv', 'mixed'), @(0, 'n1', 'linear_attn.in_proj_z', 'side'), @(0, 'e', 'linear_attn.out_proj', 'joined'), @(0, 'n2', 'mlp.gate_proj', 'gate'), @(0, 'n2', 'mlp.up_proj', 'up'), @(0, 'inner', 'mlp.down_proj', 'down'),
        @(3, 'n1', 'self_attn.q_proj', 'asks'), @(3, 'n1', 'self_attn.k_proj', 'keys'), @(3, 'n1', 'self_attn.v_proj', 'values'), @(3, 'e', 'self_attn.o_proj', 'joined'), @(3, 'n2', 'mlp.gate_proj', 'gate'), @(3, 'n2', 'mlp.up_proj', 'up'), @(3, 'inner', 'mlp.down_proj', 'down'))) {
    $layer, $from, $matrix, $name = $one; $tensor = $file.Find("model.language_model.layers.$layer.$matrix.weight"); $outputs = [int]$tensor.Dimensions[0]; $inputs = 128 * [int]$tensor.Dimensions[1]; $groups = $inputs / 128
    $codes = [IO.File]::ReadAllBytes("$($at.Values)/layer$layer/block0/coded/$from-turned.i8"); $right = [IO.File]::ReadAllBytes("$($at.Values)/layer$layer/block0/coded/$name.i32")
    $rows = foreach ($r in 0..3) { $part_ = [byte[]]::new($inputs); [Array]::Copy($codes, $r * $inputs, $part_, 0, $inputs); , $part_ }; $sums = foreach ($r in 0..3) { , (Invoke-Kernel $null @([byte[]]$rows[$r], [byte[]]::new(64 * $groups)) @(@(0, 0), @(1, 0), ($groups / 2)) $code.Sums).Data[1] }
    $wrong = @(0, 0); $packets_ = @(0, 0)
    foreach ($tile in 0, ($outputs -shr 6), (($outputs -shr 5) - 1)) {
        $x = Get-Tile $tensor (32 * $tile) $codes $inputs; $want = [int[]]::new(128); foreach ($r in 0..3) { [Buffer]::BlockCopy($right, 4 * ($r * $outputs + 32 * $tile), $want, 128 * $r, 128) }
        foreach ($r in 0..3) {
            $run = Invoke-Kernel $null @($x.Weights, [byte[]]$rows[$r], [byte[]]$sums[$r], (Get-Raw $x.Steps), [byte[]]::new(128)) @(@(0, 0), @(1, 0), @(2, 0), @(3, 0), ($groups / 2), @(4, 0)) $code.Tile; $packets_[0] = $run.Packets
            for ($o = 0; $o -lt 32; $o++) { if ([BitConverter]::ToInt32($run.Data[4], 4 * $o) -ne $want[32 * $r + $o]) { $wrong[0]++ } }
        }
        $run = Invoke-Kernel $null @($x.Planes, (Get-Raw $x.Steps), (Get-Raw $x.Seed), [byte[]]::new(512)) @(@(0, 0), @(1, 0), @(2, 0), @(3, 0), $groups) $code.Four; $packets_[1] = $run.Packets
        for ($i = 0; $i -lt 128; $i++) { if ([BitConverter]::ToInt32($run.Data[3], 4 * $i) -ne $want[$i]) { $wrong[1]++ } }
    }
    "layer $layer $matrix, $outputs by ${inputs}: one row by vectors alone $($wrong[0]) of 384 wrong, $($packets_[0]) packets a tile; the fold of four rows $($wrong[1]) of 384 wrong, $($packets_[1]) packets a tile"; $bad += $wrong[0] + $wrong[1]
}
$file.Close(); if ($bad) { throw "$bad numbers are wrong." }
