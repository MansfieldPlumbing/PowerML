#requires -Version 7.4
param([string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Invoke-Attention.ps1"
$kernel = [Yue2Attention]
if ($AssemblyPath) { $kernel = [Reflection.Assembly]::LoadFrom((Resolve-Path $AssemblyPath).Path).GetType('Yue2Attention', $true) }

# Independent double-precision oracle, using a direct two-pass softmax.
function Get-AttentionOracle {
    param([float[]]$Q,[float[]]$K,[float[]]$V,[float[]]$LK,[float[]]$LV,
          [int]$N,[int]$H,[int]$G,[int]$D,[int]$P)
    $result = [double[]]::new($H*$N*$D)
    for ($headIndex=0; $headIndex -lt $H; $headIndex++) {
        $ghead = [int][Math]::Floor($headIndex / ($H/$G))
        for ($i=0; $i -lt $N; $i++) {
            $logits = [double[]]::new($P+$N)
            for ($j=0; $j -lt $P+$N; $j++) {
                [double]$componentot = 0
                for ($component=0; $component -lt $D; $component++) {
                    $key = $j -lt $P ? $K[(($ghead*$P+$j)*$D)+$component] : $LK[(($ghead*$N+$j-$P)*$D)+$component]
                    $componentot += [double]$Q[(($headIndex*$N+$i)*$D)+$component] * [double]$key
                }
                $logits[$j] = $componentot / [Math]::Sqrt($D)
            }
            $max = ($logits | Measure-Object -Maximum).Maximum
            [double]$componenten = 0
            for ($j=0; $j -lt $P+$N; $j++) { $logits[$j] = [Math]::Exp($logits[$j]-$max); $componenten += $logits[$j] }
            for ($j=0; $j -lt $P+$N; $j++) {
                for ($component=0; $component -lt $D; $component++) {
                    $val = $j -lt $P ? $V[(($ghead*$P+$j)*$D)+$component] : $LV[(($ghead*$N+$j-$P)*$D)+$component]
                    $result[(($headIndex*$N+$i)*$D)+$component] += $logits[$j] / $componenten * [double]$val
                }
            }
        }
    }
    return ,$result
}

function Compare-AttentionValues {
    param([float[]]$Actual,[double[]]$Expected)
    if ($Actual.Length -ne $Expected.Length) { throw 'Attention result length mismatch' }
    [double]$max = 0; [double]$ab = 0; [double]$aa = 0; [double]$bb = 0
    for ($i=0; $i -lt $Actual.Length; $i++) {
        $a = [double]$Actual[$i]; $b = $Expected[$i]
        if (![double]::IsFinite($a) -or ![double]::IsFinite($b)) { throw 'Nonfinite attention result' }
        $max = [Math]::Max($max,[Math]::Abs($a-$b))
        $ab += $a*$b; $aa += $a*$a; $bb += $b*$b
    }
    $cos = ($aa -eq 0 -and $bb -eq 0) ? 1.0 : (($aa -eq 0 -or $bb -eq 0) ? 0.0 : $ab/[Math]::Sqrt($aa*$bb))
    if ($max -gt 1e-4 -or $cos -lt 0.99999) { throw "Attention mismatch max=$max cosine=$cos" }
    [pscustomobject]@{ MaxAbs = $max; Cosine = $cos }
}

$cases = @(
    @{ N=5; P=7; H=4; G=2; D=3; BQ=2; BK=5; Extreme=$false },
    @{ N=3; P=0; H=3; G=1; D=4; BQ=8; BK=2; Extreme=$false },
    @{ N=7; P=2; H=4; G=2; D=5; BQ=3; BK=4; Extreme=$true },
    @{ N=1; P=1; H=2; G=2; D=1; BQ=1; BK=1; Extreme=$false }
)
foreach ($case in $cases) {
    $rng = [Random]::new(1927)
    $q = [float[]]::new($case.H*$case.N*$case.D)
    $k = [float[]]::new($case.G*$case.P*$case.D)
    $v = [float[]]::new($k.Length)
    $lk = [float[]]::new($case.G*$case.N*$case.D)
    $lv = [float[]]::new($lk.Length)
    foreach ($buf in @($q,$k,$v,$lk,$lv)) {
        for ($i=0; $i -lt $buf.Length; $i++) { $buf[$i] = [float](2*$rng.NextDouble()-1) }
    }
    if ($case.Extreme) {
        for ($i=0; $i -lt $q.Length; $i++) { $q[$i] *= 35 }
        for ($i=0; $i -lt $k.Length; $i++) { $k[$i] *= 35 }
        for ($i=0; $i -lt $lk.Length; $i++) { $lk[$i] *= 35 }
    }
    $argsForCall = @{ Query=$q; KeptKey=$k; KeptValue=$v; LocalKey=$lk; LocalValue=$lv
        Frames=$case.N; Kept=$case.P; QueryHeads=$case.H; KeyHeads=$case.G; Width=$case.D
        QueryTile=$case.BQ; KeyTile=$case.BK; Kernel=$kernel }
    $control = Invoke-Yue2Attention @argsForCall -Schedule Materialized
    $tiled = Invoke-Yue2Attention @argsForCall -Schedule Tiled
    $oracle = Get-AttentionOracle $q $k $v $lk $lv $case.N $case.H $case.G $case.D $case.P
    $c = Compare-AttentionValues $control.Output $oracle
    $t = Compare-AttentionValues $tiled.Output $oracle
    $ct = Compare-AttentionValues $tiled.Output ([double[]]$control.Output)
    [pscustomobject]@{ Shape="$($case.N)/$($case.P)/$($case.H)/$($case.G)/$($case.D)"
        ControlMax=$c.MaxAbs.ToString('E3'); TiledMax=$t.MaxAbs.ToString('E3'); ScheduleMax=$ct.MaxAbs.ToString('E3')
        Cosine=$ct.Cosine; ControlScratch=$control.ScratchBytes; TiledScratch=$tiled.ScratchBytes }
}
try {
    $argsForCall.KeyHeads = 3
    $null = Invoke-Yue2Attention @argsForCall
    throw 'Invalid grouping accepted'
} catch {
    if ($_.Exception.Message -notlike '*Invalid attention dimensions*') { throw }
}
'PASS attention schedules against independent oracle'





# The maximum arrives in the last key tile. A large negative first score
# must not overflow or prevent a later tile from repairing the accumulator.
$spike = @{ Query=[float[]]@(1); KeptKey=[float[]]@(-100,0); KeptValue=[float[]]@(7,9)
    LocalKey=[float[]]@(100); LocalValue=[float[]]@(3); Frames=1; Kept=2
    QueryHeads=1; KeyHeads=1; Width=1; QueryTile=1; KeyTile=1; Kernel=$kernel }
foreach ($schedule in 'Materialized','Tiled') {
    $answer = Invoke-Yue2Attention @spike -Schedule $schedule
    if ($answer.Output[0] -ne 3) { throw "Late maximum failed for $schedule" }
}
try {
    $spike.Query[0] = [float]::NaN
    $null = Invoke-Yue2Attention @spike
    throw 'Nonfinite input accepted'
} catch {
    if ($_.Exception.Message -notlike '*inputs must be finite*') { throw }
}
'PASS late maximum and nonfinite input checks'
