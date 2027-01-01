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
    [string]$Faculties, [ValidateRange(0, 1)][int]$Block = 0)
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
# the codes, 64 rows of 5,120, into the matrix unit's order of activations: a block of 32 inputs holds 64 rows, each byte the code plus 128
$codes = [IO.File]::ReadAllBytes("$from/n1-turned.i8"); if ($codes.Length -ne 327680) { throw 'n1-turned.i8 is not 64 rows of 5,120.' }
$acts = [byte[]]::new(327680)
for ($row = 0; $row -lt 64; $row++) { for ($k = 0; $k -lt 5120; $k += 32) { $at = 5120 * $row + $k; $to = 2048 * ($k -shr 5) + 32 * $row; for ($i = 0; $i -lt 32; $i++) { $acts[$to + $i] = [byte]($codes[$at + $i] -bxor 128) } } }
$steps = [double[]]::new(64); $bytes = [IO.File]::ReadAllBytes("$from/n1-turned-steps.f64"); [Buffer]::BlockCopy($bytes, 0, $steps, 0, 512); $x = [float[]]::new(327680)
$matrices = @(@{ Tag = 'qkv'; Name = 'in_proj_qkv'; Reference = 'mixed.i32'; Outputs = 10240 }, @{ Tag = 'z'; Name = 'in_proj_z'; Reference = 'side.i32'; Outputs = 6144 })
foreach ($m in $matrices) {
    $t = $file.Find("model.language_model.layers.0.linear_attn.$($m.Name).weight"); if (!$t -or [int]$t.Dimensions[0] -ne $m.Outputs -or [int]$t.Dimensions[1] -ne 40) { throw "$($m.Name) is missing or not $($m.Outputs) by 5,120." }
    $reference = [IO.File]::ReadAllBytes("$from/$($m.Reference)"); if ($reference.Length -ne 256 * $m.Outputs) { throw "$($m.Reference) has another size." }
    $words = [int[]]::new(64 * $m.Outputs); [Buffer]::BlockCopy($reference, 0, $words, 0, $reference.Length)
    for ($part = 0; $part -lt $m.Outputs / 2048; $part++) {
        $raw = $t.Bytes([long]$part * 2048 * 1120, 2048 * 1120); $two = $plain::Two($raw); $scales = $plain::Steps($raw); $least = [int[]]::new(2048); $largest = [long[]]::new(1)
        $tables = $plain::Tables($two, 1280, $scales, 2048, 40, $least, 1, $largest)
        $sums = [int[]]::new(64 * 2048); $plain::Expected($raw, $scales, 2048, 40, $acts, $x, $steps, $least, $sums, [double[]]::new(3), [double[]]::new(64 * 2048))
        # the reference is row after row; the chip's results are a tile of 32 outputs after another, its 64 rows together
        $want = [int[]]::new(64 * 2048); $wrong = 0
        for ($n = 0; $n -lt 2048; $n++) { for ($row = 0; $row -lt 64; $row++) { $w = $words[$row * $m.Outputs + 2048 * $part + $n]; $at = 2048 * ($n -shr 5) + 32 * $row + ($n % 32); $want[$at] = $w; if ($sums[$at] -ne $w) { $wrong++ } } }
        if ($wrong) { throw "$($m.Tag)$part`: the PC's integer model differs from the reference in $wrong of 131072 words." }
        $expected = [byte[]]::new(524288); [Buffer]::BlockCopy($want, 0, $expected, 0, 524288)
        $all = [ordered]@{ 'jn-weights.bin' = $repack::Repack($two, 1280, 2048, 160); 'jn-tables.bin' = $tables; 'jn-acts.bin' = $acts; 'jn-expected.bin' = $expected }
        $to = "$Out/$($m.Tag)$part"; $null = New-Item -ItemType Directory -Force -Path $to; [IO.File]::WriteAllText("$to/jn-run.txt", '64 1')
        foreach ($name in $all.Keys) { [IO.File]::WriteAllBytes("$to/$name", $all[$name]) }
        "$($m.Tag)$part`: PC model equals the reference in 131072 of 131072 words; largest coefficient $($largest[0]); expected SHA-256 $([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected)))"
    }
}
$file.Close()
