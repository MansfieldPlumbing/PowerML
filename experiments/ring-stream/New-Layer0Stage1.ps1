#requires -Version 7.7
<#
.SYNOPSIS
Layer 0, stage 1, matrix part: in_proj_qkv and in_proj_z on the codes of the layer reference, as files for the joined block's first stage. No phone.
.DESCRIPTION
Experiment only. NOT RUN on a phone. The kernel is New-JoinedLibrary.ps1's, unchanged; only the numbers are new. 10,240 outputs of in_proj_qkv and 6,144 of in_proj_z,
5,120 inputs, 64 rows, in eight folders of 2,048 outputs each, every one a -Joined folder for Invoke-RingStream.ps1.

The activations are the reference's codes of the turned, normed input (coded/n1-turned.i8). jn-expected.bin holds the reference's own N (coded/mixed.i32 and side.i32).
Before it is written, the chip's intended arithmetic is done here, exact integers from the PTQ1_0 weight bytes with the exponent of each output that the chip's tables
use, and every one of the words has to equal the reference's. Not covered: the norm, signs, transform and quantization that make the codes, and ssm_alpha and ssm_beta.
.EXAMPLE
./experiments/ring-stream/New-Layer0Stage1.ps1 -Weights ../bonsai-gguf/bonsai-2.5-27b-ptq1_0-from-gguf.safetensors -Values ../values -PscPath ../PSC/PSC.ps1 -Faculties build/ring-stream/fixture/faculty -Out build/ring-stream/stage1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$PscPath, [Parameter(Mandatory)][string]$Out,
    # where PSC's compiled faculties are, or are to be built; New-BlockFixture.ps1's faculty folder serves
    [string]$Faculties, [ValidateRange(0, 1)][int]$Block = 0,
    # 1: in_proj_qkv and in_proj_z. 4: out_proj (6,144 inputs). 5: gate_proj and up_proj at their full 17,408 outputs. Each on the reference's codes of its own input.
    [ValidateSet(1, 4, 5)][int]$Stage = 1,
    # with -Stage 5: down_proj alone, at its full 17,408 inputs (depth 544), on the reference's codes of h
    [switch]$Down)
$ErrorActionPreference = 'Stop'; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
if (!$Faculties) { $Faculties = "$Out/faculty" }; $null = New-Item -ItemType Directory -Force -Path $Faculties; $Faculties = (Resolve-Path -LiteralPath $Faculties).Path
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') {
    if (!(Test-Path -LiteralPath "$Faculties/$name.dll")) { $null = & ([Environment]::ProcessPath) -NoProfile -File $psc -Mode BuildFaculty -Faculty $name -RuntimeDirectory $Faculties }
    $null = [Reflection.Assembly]::LoadFrom("$Faculties/$name.dll")
}
$types = foreach ($class in @(@('MlpSlicePlain', 'MlpSlice.Arithmetic.ps1'), @('JoinedPlain,JoinedBlockPlain', 'Joined.Arithmetic.ps1'))) {
    $names = $class[0].Split(','); $dll = "$Out/$($names[0])-$((Get-FileHash "$PSScriptRoot/$($class[1])").Hash.Substring(0, 8)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/$($class[1])" -OutputPath $dll -Deterministic -ClassName $names[0] -ClassNames $names }
    $made = [Reflection.Assembly]::LoadFrom($dll); foreach ($one in $names) { $made.GetType($one, $true) }
}
$repack, $plain, $null = $types
$from = (Resolve-Path -LiteralPath "$Values/layer0/block$Block/coded").Path; $file = ([type]'Safetensors')::Open((Resolve-Path -LiteralPath $Weights).Path)
# each matrix: its input's codes, its reference N, its outputs and groups of 128 inputs
$gates = 'linear_attn'
$matrices = switch ($Stage) {
    1 { @{ Tag = 'qkv'; Name = "$gates.in_proj_qkv"; Codes = 'n1-turned'; Reference = 'mixed.i32'; Outputs = 10240; Groups = 40 }, @{ Tag = 'z'; Name = "$gates.in_proj_z"; Codes = 'n1-turned'; Reference = 'side.i32'; Outputs = 6144; Groups = 40 } }
    4 { @{ Tag = 'out'; Name = "$gates.out_proj"; Codes = 'e-turned'; Reference = 'joined.i32'; Outputs = 5120; Groups = 48 } }
    5 { @{ Tag = 'gate'; Name = 'mlp.gate_proj'; Codes = 'n2-turned'; Reference = 'gate.i32'; Outputs = 17408; Groups = 40 }, @{ Tag = 'up'; Name = 'mlp.up_proj'; Codes = 'n2-turned'; Reference = 'up.i32'; Outputs = 17408; Groups = 40 } }
}
if ($Down) { if ($Stage -ne 5) { throw '-Down goes with -Stage 5.' }; $matrices = @{ Tag = 'down'; Name = 'mlp.down_proj'; Codes = 'inner-turned'; Reference = 'down.i32'; Outputs = 5120; Groups = 136 } }
foreach ($m in $matrices) {
    [int]$groups = $m.Groups; [int]$width = 128 * $groups; [int]$depth = 4 * $groups
    # the codes, 64 rows, into the matrix unit's order of activations: a block of 32 inputs holds 64 rows, each byte the code plus 128
    $codes = [IO.File]::ReadAllBytes("$from/$($m.Codes).i8"); if ($codes.Length -ne 64 * $width) { throw "$($m.Codes).i8 is not 64 rows of $width." }
    $acts = [byte[]]::new(64 * $width)
    for ($row = 0; $row -lt 64; $row++) { for ($k = 0; $k -lt $width; $k += 32) { $at = $width * $row + $k; $to = 2048 * ($k -shr 5) + 32 * $row; for ($i = 0; $i -lt 32; $i++) { $acts[$to + $i] = [byte]($codes[$at + $i] -bxor 128) } } }
    $steps = [double[]]::new(64); $bytes = [IO.File]::ReadAllBytes("$from/$($m.Codes)-steps.f64"); [Buffer]::BlockCopy($bytes, 0, $steps, 0, 512); $x = [float[]]::new(64 * $width)
    $t = $file.Find("model.language_model.layers.0.$($m.Name).weight"); if (!$t -or [int]$t.Dimensions[0] -ne $m.Outputs -or [int]$t.Dimensions[1] -ne $groups) { throw "$($m.Name) is missing or not $($m.Outputs) by $width." }
    $reference = [IO.File]::ReadAllBytes("$from/$($m.Reference)"); if ($reference.Length -ne 256 * $m.Outputs) { throw "$($m.Reference) has another size." }
    $words = [int[]]::new(64 * $m.Outputs); [Buffer]::BlockCopy($reference, 0, $words, 0, $reference.Length)
    for ($part = 0; 2048 * $part -lt $m.Outputs; $part++) {
        [int]$outputs = [Math]::Min(2048, $m.Outputs - 2048 * $part); [int]$tiles = $outputs / 32
        $raw = $t.Bytes([long]$part * 2048 * 28 * $groups, $outputs * 28 * $groups); $two = $plain::Two($raw); $scales = $plain::Steps($raw); $least = [int[]]::new($outputs); $largest = [long[]]::new(1)
        # one multiply pair where every coefficient fits int16, else two
        $pairs = 1; try { $tables = $plain::Tables($two, 32 * $groups, $scales, $outputs, $groups, $least, 1, $largest) } catch { if ("$_" -notmatch 'does not fit int16') { throw }; $pairs = 2; $tables = $plain::Tables($two, 32 * $groups, $scales, $outputs, $groups, $least, 2, $largest) }
        $sums = [int[]]::new(64 * $outputs); $plain::Expected($raw, $scales, $outputs, $groups, $acts, $x, $steps, $least, $sums, [double[]]::new(3), [double[]]::new(64 * $outputs))
        # the reference is row after row; the chip's results are a tile of 32 outputs after another, its 64 rows together
        $want = [int[]]::new(64 * $outputs); $wrong = 0
        for ($n = 0; $n -lt $outputs; $n++) { for ($row = 0; $row -lt 64; $row++) { $w = $words[$row * $m.Outputs + 2048 * $part + $n]; $at = 2048 * ($n -shr 5) + 32 * $row + ($n % 32); $want[$at] = $w; if ($sums[$at] -ne $w) { $wrong++ } } }
        if ($wrong) { throw "$($m.Tag)$part`: the PC's integer model differs from the reference in $wrong of $($sums.Length) words." }
        $expected = [byte[]]::new(4 * $want.Length); [Buffer]::BlockCopy($want, 0, $expected, 0, $expected.Length)
        $all = [ordered]@{ 'jn-weights.bin' = $repack::Repack($two, 32 * $groups, $outputs, $depth); 'jn-tables.bin' = $tables; 'jn-acts.bin' = $acts; 'jn-expected.bin' = $expected }
        $to = "$Out/$($m.Tag)$part"; $null = New-Item -ItemType Directory -Force -Path $to; [IO.File]::WriteAllText("$to/jn-run.txt", $(if ($depth -eq 160) { "$tiles $pairs" } else { "$tiles $pairs $depth" }))
        foreach ($name in $all.Keys) { [IO.File]::WriteAllBytes("$to/$name", $all[$name]) }
        "$($m.Tag)$part`: PC model equals the reference in $($sums.Length) of $($sums.Length) words; tiles $tiles depth $depth pairs $pairs; largest coefficient $($largest[0]); expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
    }
}
$file.Close()
