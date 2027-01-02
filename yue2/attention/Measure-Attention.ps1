#requires -Version 7.4
param([Parameter(Mandatory)][string]$AssemblyPath, [ValidateRange(1,100)][int]$Repeats = 10)
$ErrorActionPreference = 'Stop'
$kernel = [Reflection.Assembly]::LoadFrom((Resolve-Path $AssemblyPath).Path).GetType('Yue2Attention', $true)
# Small bounded CPU measurement. Time only calls to the compiled kernels.
[int]$n=8; [int]$p=12; [int]$h=4; [int]$g=2; [int]$d=8
[int]$bq=3; [int]$bk=7
$rng = [Random]::new(1927)
$q=[float[]]::new($h*$n*$d); $k=[float[]]::new($g*$p*$d); $v=[float[]]::new($k.Length)
$lk=[float[]]::new($g*$n*$d); $lv=[float[]]::new($lk.Length)
foreach ($buf in @($q,$k,$v,$lk,$lv)) {
    for ($i=0; $i -lt $buf.Length; $i++) { $buf[$i] = [float](2*$rng.NextDouble()-1) }
}
$control=[float[]]::new($q.Length); $tile=[float[]]::new($q.Length)
$scores=[float[]]::new($h*$n*($p+$n)); $ts=[float[]]::new($bq*$bk)
$m=[float[]]::new($bq); $l=[float[]]::new($bq); $acc=[float[]]::new($bq*$d)
[float]$scale = 1/[Math]::Sqrt($d)
for ($i=0; $i -lt 3; $i++) {
    $kernel::Materialized($q,$k,$v,$lk,$lv,$control,$scores,$n,$p,$h,$g,$d,$scale)
    $kernel::Tiled($q,$k,$v,$lk,$lv,$tile,$ts,$m,$l,$acc,$n,$p,$h,$g,$d,$scale,$bq,$bk)
}
$cTimes=[double[]]::new($Repeats); $tTimes=[double[]]::new($Repeats)
for ($i=0; $i -lt $Repeats; $i++) {
    $start=[Diagnostics.Stopwatch]::GetTimestamp()
    $kernel::Materialized($q,$k,$v,$lk,$lv,$control,$scores,$n,$p,$h,$g,$d,$scale)
    $cTimes[$i]=[Diagnostics.Stopwatch]::GetElapsedTime($start).TotalMilliseconds
    $start=[Diagnostics.Stopwatch]::GetTimestamp()
    $kernel::Tiled($q,$k,$v,$lk,$lv,$tile,$ts,$m,$l,$acc,$n,$p,$h,$g,$d,$scale,$bq,$bk)
    $tTimes[$i]=[Diagnostics.Stopwatch]::GetElapsedTime($start).TotalMilliseconds
}
[double]$err=0
for ($i=0; $i -lt $tile.Length; $i++) { $err=[Math]::Max($err,[Math]::Abs([double]$tile[$i]-$control[$i])) }
if ($err -gt 1e-4) { throw "Benchmark parity failed: $err" }
[Array]::Sort($cTimes); [Array]::Sort($tTimes)
function Get-Median([double[]]$values) {
    $mid=[int][Math]::Floor($values.Length/2)
    if (($values.Length % 2) -eq 1) { return $values[$mid] }
    return ($values[$mid-1]+$values[$mid])/2
}
[pscustomobject]@{
    Device=$env:COMPUTERNAME; Processor=$env:PROCESSOR_IDENTIFIER; PowerShell=$PSVersionTable.PSVersion.ToString()
    AssemblySha256=(Get-FileHash -LiteralPath $AssemblyPath -Algorithm SHA256).Hash
    Shape="N=$n P=$p Hq=$h Hkv=$g D=$d Bq=$bq Bk=$bk"; Warmups=3; Repeats=$Repeats
    Boundary='single compiled kernel call, preallocated buffers; includes PowerShell static invocation; excludes input, validation, allocation and projections'
    MaterializedMedianMs=(Get-Median $cTimes); TiledMedianMs=(Get-Median $tTimes)
    MaterializedScratchBytes=4L*$scores.Length; TiledScratchBytes=4L*($ts.Length+$m.Length+$l.Length+$acc.Length)
    MaxAbs=$err
} | ConvertTo-Json
