#requires -Version 7.7
param(
    [Parameter(Mandatory)][string]$Gguf,
    [Parameter(Mandatory)][string]$Ggml,
    [switch]$Hadamard
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/WriterProjection.ps1"
. "$PSScriptRoot/LowBitProjection.ps1"

function Get-Yue2LogitSummary {
    param([float[]]$Values)
    if ($Values.Length -ne 32769) { throw 'Unexpected semantic slice' }
    [double]$maximum = [double]::NegativeInfinity
    $top = [int[]]::new(5)
    [Array]::Fill($top, -1)
    for ($i=0; $i -lt $Values.Length; $i++) {
        if (![float]::IsFinite($Values[$i])) { throw 'Nonfinite logit' }
        if ($Values[$i] -gt $maximum) { $maximum = $Values[$i] }
        for ($j=0; $j -lt 5; $j++) {
            if ($top[$j] -lt 0 -or $Values[$i] -gt $Values[$top[$j]]) {
                for ($k=4; $k -gt $j; $k--) { $top[$k] = $top[$k-1] }
                $top[$j] = $i
                break
            }
        }
    }
    [double]$sum = 0
    foreach ($v in $Values) { $sum += [Math]::Exp([double]$v - $maximum) }
    return @{ LogZ=$maximum + [Math]::Log($sum); Top=$top; Maximum=$maximum }
}

function Compare-Yue2Logits {
    param([float[]]$Reference, [hashtable]$ReferenceSummary, [float[]]$Candidate, [hashtable]$CandidateSummary)
    [double]$kl = 0
    [double]$maxDifference = 0
    for ($i=0; $i -lt $Reference.Length; $i++) {
        [double]$a = $Reference[$i]
        [double]$b = $Candidate[$i]
        $kl += [Math]::Exp($a - $ReferenceSummary.LogZ) * (($a - $ReferenceSummary.LogZ) - ($b - $CandidateSummary.LogZ))
        $maxDifference = [Math]::Max($maxDifference, [Math]::Abs($a - $b))
    }
    if (![double]::IsFinite($kl) -or $kl -lt -1e-9) { throw "Invalid KL $kl" }
    $overlap = 0
    foreach ($id in $ReferenceSummary.Top) { if ($id -in $CandidateSummary.Top) { $overlap++ } }
    return @{ KL=[Math]::Max([double]0, $kl); MaxAbsDifference=$maxDifference; Top1Disagrees=($ReferenceSummary.Top[0] -ne $CandidateSummary.Top[0]); Top5Overlap=$overlap }
}

# A nonintegral KL catches accidental selection of the integer Math.Max overload.
$testA = [float[]]::new(32769)
$testB = [float[]]::new(32769)
for ($i=0; $i -lt $testB.Length; $i+=2) { $testB[$i] = 1 }
$summaryA = Get-Yue2LogitSummary $testA
$summaryB = Get-Yue2LogitSummary $testB
$testMetric = Compare-Yue2Logits $testA $summaryA $testB $summaryB
$identityMetric = Compare-Yue2Logits $testA $summaryA $testA $summaryA
if ($testMetric.KL -le 0.01 -or $testMetric.KL -ge 1 -or $identityMetric.KL -ne 0) { throw 'KL sanity check failed' }

$expectedModel = '192D179B8FD7D67EBEC2259208C985728AF879099D61FE551B76098FDE39D34B'
$expectedMatrix = '039194DE0B57FEAE9CC17202F90276E0B39DD858D8835C1FC484A2594493153F'
$modelHash = (Get-FileHash -LiteralPath $Gguf -Algorithm SHA256).Hash
if ($modelHash -ne $expectedModel) { throw 'Checkpoint differs from the verified local source' }
$reader = [Yue2Gguf]::new($Gguf)
$name = 'model.layers.14.self_attn.o_proj.weight'
$tensor = $reader.Tensors[$name]
if ($tensor.Type -ne 2 -or ($tensor.Dims -join ',') -ne '2048,2048') { throw 'Unexpected projection shape' }
$raw = $reader.Read($tensor.At, 2359296)
$matrixHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw))
if ($matrixHash -ne $expectedMatrix) { throw 'Projection digest mismatch' }

# Two disjoint synthetic sequences. No tokenizer, lyrics, or generated content is used.
$sequences = if ($Hadamard) {
    foreach ($base in @(152000,152128,152256,152384)) {
        ,([int[]]@(for ($i=0; $i -lt 8; $i++) { $base + (($i*17) % 127) }))
    }
} else { ,([int[]]@(151853,151857,151861)); ,([int[]]@(151854,151858,151862)) }
$embedding = $reader.Tensors['model.embed_tokens.weight']
if ($embedding.Type -ne 1) { throw 'Expected F16 embeddings' }
foreach ($sequence in $sequences) {
    foreach ($id in $sequence) {
        $row = $reader.Read(($embedding.At + 4096L * $id), 4096)
        $nonzero = $false
        for ($i=0; $i -lt 2048; $i++) {
            $v = [float][BitConverter]::Int16BitsToHalf([BitConverter]::ToInt16($row, 2*$i))
            if (![float]::IsFinite($v)) { throw 'Nonfinite fixture embedding' }
            if ($v -ne 0) { $nonzero = $true }
        }
        if (!$nonzero) { throw "Zero fixture embedding $id" }
    }
}
$fixture = ($sequences | ForEach-Object { $_ -join ',' }) -join '|'
$fixtureHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($fixture)))
$weights = ConvertFrom-Yue2Q4Rows $raw 2048 2048
$overrides = @{ F32=$weights }
$algebra = $null
$group = $Hadamard ? 128 : 32
if ($Hadamard) {
    . "$PSScriptRoot/Hadamard.ps1"
    $rotated = [float[]]$weights.Clone()
    Set-Yue2Hadamard128 $rotated
    $algebra = Test-Yue2HadamardProjection $weights $rotated
    $overrides.RotatedF32 = $rotated
}
foreach ($mode in @('Binary','Ternary','Uniform4')) {
    $packed = ConvertTo-Yue2LowBitRows $weights 2048 $group $mode FP16 -TernaryTiesToSign:$Hadamard
    $overrides[$mode] = Expand-Yue2LowBitRows $packed
}
if ($Hadamard) {
    foreach ($mode in @('Ternary','Uniform4')) {
        $packed = ConvertTo-Yue2LowBitRows $rotated 2048 128 $mode FP16 -TernaryTiesToSign
        $overrides["Rotated$mode"] = Expand-Yue2LowBitRows $packed
    }
}

$previousGgml = $env:YUE2_GGML
try {
    $env:YUE2_GGML = (Resolve-Path -LiteralPath $Ggml).Path
    . "$PSScriptRoot/../song-handoff/scripts/Yue2.ps1"
    [Yue2Net]::PoolBytes = 512MB
    $writer = [Yue2Writer]::new((Resolve-Path -LiteralPath $Gguf).Path)
    $writer.Threads = 1
    $arms = @('Q4','F32','Binary','Ternary','Uniform4')
    $comparisons = @(@('Q4','F32'), @('F32','Binary'), @('F32','Ternary'), @('F32','Uniform4'), @('Q4','Binary'), @('Q4','Ternary'), @('Q4','Uniform4'))
    $graphCheck = $null
    if ($Hadamard) {
        $arms += @('RotatedF32','RotatedTernary','RotatedUniform4')
        $comparisons += @(@('F32','RotatedF32'), @('RotatedF32','RotatedTernary'), @('RotatedF32','RotatedUniform4'), @('F32','RotatedTernary'), @('F32','RotatedUniform4'))
        $v = [float[]]::new(2048)
        for ($i=0; $i -lt $v.Length; $i++) { $v[$i] = [float](($i % 17 - 8) / 8.0) }
        $expected = [float[]]$v.Clone()
        Set-Yue2Hadamard128 $expected
        $ctx = $writer.Begin()
        try {
            $graph = [Yue2Net]::Lib::ggml_new_graph_custom($ctx, 4096, 0)
            $out = $writer.RotateProjectionInput($ctx, $writer.In($ctx, $v, 2048))
            [Yue2Net]::Lib::ggml_build_forward_expand($graph, $out)
            $writer.Compute($ctx, $graph)
            $actual = $writer.Read($out)
            [double]$errorMax = 0
            for ($i=0; $i -lt $v.Length; $i++) { $errorMax = [Math]::Max($errorMax, [Math]::Abs([double]$actual[$i]-$expected[$i])) }
            if ($errorMax -gt 2e-6) { throw "ggml Hadamard input differs by $errorMax" }
            $graphCheck = @{ MaxAbsError=$errorMax; Tolerance=2e-6 }
        } finally { [Yue2Net]::Lib::ggml_free($ctx) }
    }
    $results = [Collections.Generic.List[object]]::new()
    for ($s=0; $s -lt $sequences.Count; $s++) {
        $length = $sequences[$s].Length
        $hold = $writer.Keep([Yue2Writer]::CacheBytes($length) * $arms.Count)
        try {
            $caches = @{}
            foreach ($arm in $arms) { $caches[$arm] = $writer.Cache($hold, $length, 0, $length, 0) }
            for ($t=0; $t -lt $length; $t++) {
                $logits = @{}
                $summaries = @{}
                foreach ($arm in $arms) {
                    $writer.RotateProjection14 = $arm.StartsWith('Rotated')
                    $writer.ProjectionOverride14 = $arm -eq 'Q4' ? $null : $overrides[$arm]
                    $ctx = $writer.Begin()
                    try {
                        $graph = [Yue2Net]::Lib::ggml_new_graph_custom($ctx, 4096, 0)
                        $out = $writer.Token($ctx, $graph, $caches[$arm], $null, 0, [IntPtr]::Zero, $t, $sequences[$s][$t])
                        [Yue2Net]::Lib::ggml_build_forward_expand($graph, $out)
                        $writer.Compute($ctx, $graph)
                        $logits[$arm] = $writer.Read($out)
                    } finally { [Yue2Net]::Lib::ggml_free($ctx) }
                    $summaries[$arm] = Get-Yue2LogitSummary $logits[$arm]
                }
                foreach ($pair in $comparisons) {
                    $a, $b = $pair
                    $metric = Compare-Yue2Logits $logits[$a] $summaries[$a] $logits[$b] $summaries[$b]
                    $results.Add([pscustomobject]@{ Sequence=$s; Position=$t; Reference=$a; Candidate=$b; KL=$metric.KL; MaxAbsDifference=$metric.MaxAbsDifference; Top1Disagrees=$metric.Top1Disagrees; Top5Overlap=$metric.Top5Overlap })
                }
            }
        } finally { [Yue2Net]::Lib::ggml_free($hold) }
    }
    [pscustomobject]@{ ModelSHA256=$modelHash; MatrixSHA256=$matrixHash; FixtureSHA256=$fixtureHash; Fixture=$fixture; SemanticFirstRow=151852; SemanticRows=32769; Group=$group; Scale='FP16'; Hadamard=[bool]$Hadamard; Algebra=$algebra; GraphCheck=$graphCheck; Threads=1; PowerShell=$PSVersionTable.PSVersion.ToString(); Execution='Interpreted PowerShell and existing CPU ggml'; Results=$results }
} finally { $env:YUE2_GGML = $previousGgml }
