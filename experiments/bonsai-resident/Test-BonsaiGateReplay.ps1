#requires -Version 7.4
# Replay the 64 independent, already-rotated rows. No model or fixture data is added to Git.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $ReplayArchive,
    [Parameter(Mandatory)][string] $TensorDirectory,
    [Parameter(Mandatory)][string] $CompiledAssembly,
    [Parameter(Mandatory)][string] $ReferenceAssembly
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Bonsai.GateFixture.ps1')
function Read-CheckedGateTensor([string]$Name,[long]$Length,[string]$Hash) {
    $path=Join-Path $TensorDirectory $Name
    if (([IO.FileInfo]::new($path)).Length -ne $Length -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $Hash) {
        throw 'Pinned gate tensor does not match.'
    }
    ,([IO.File]::ReadAllBytes($path))
}
if ((Get-FileHash -LiteralPath $ReplayArchive -Algorithm SHA256).Hash -cne '2E06DD67C5FFD99D74B0158D04ABB07F35F70D478CA7AB4CEE644C9876B4E020') {
    throw 'Replay archive does not match the recovered fixture.'
}
$zip=[IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $ReplayArchive).Path)
try {
    $entry=$zip.GetEntry('gate-input-64x5120.f32')
    if ($null -eq $entry -or $entry.Length -ne 1310720) { throw 'Invalid gate replay entry.' }
    $stream=$entry.Open(); $memory=[IO.MemoryStream]::new()
    try { $stream.CopyTo($memory); $bytes=$memory.ToArray() } finally { $stream.Dispose(); $memory.Dispose() }
} finally { $zip.Dispose() }
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne '287D9A8E8EC8769E2704AC2D849A0FC4AFCCEFBB0275AA63438C97F7CA055BAD') { throw 'Gate input hash mismatch.' }
$gateInput=[float[]]::new(64*5120); [Buffer]::BlockCopy($bytes,0,$gateInput,0,$bytes.Length)
$allWeights=Read-CheckedGateTensor '002.bin' 22282240 'F605CB17EC623C8DA01B32048B5814BBFB3B956DD2B27F902953E87BCA704F84'
$allScales=Read-CheckedGateTensor '031.bin' 1392640 '689E723FE94C789C3EA8266AFBFFB9FCF9FC4085A58140AA144ECC3E199729C8'
$allBiases=Read-CheckedGateTensor '019.bin' 1392640 '8672764E5AA47F714E9CC7EBA790EF7E60EB203FF5CC49C074C679D0FC920613'
$weights=[byte[]]::new(40960); [Buffer]::BlockCopy($allWeights,0,$weights,0,$weights.Length)
$scales=[uint16[]]::new(1280); [Buffer]::BlockCopy($allScales,0,$scales,0,2560)
$biases=[uint16[]]::new(1280); [Buffer]::BlockCopy($allBiases,0,$biases,0,2560)
$assembly=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $CompiledAssembly).Path)
$math=$assembly.GetType('BonsaiGateProjectionMath',$true)
$quantization=$assembly.GetType('BonsaiGateQuantization',$true)
$zeroCodes=[sbyte[]]::new(5120); [Array]::Fill[sbyte]($zeroCodes,127)
if($quantization::Quantize([float[]]::new(5120),0,$zeroCodes,0) -ne 0 -or ($zeroCodes -contains [sbyte]127) -or ($zeroCodes | Where-Object {$_ -ne 0} | Select-Object -First 1)){throw 'Zero activation row was not cleared.'}
$oracle=Get-BonsaiGateOracleInputs $quantization $gateInput $scales $biases
$result=$math::Evaluate($gateInput,$weights,$scales,$biases,$oracle.Coefficients,$oracle.Powers,$oracle.Codes,$oracle.Steps)
if ($result.Raw.Length -ne 81920 -or $result.Correction.Length -ne 81920 -or $result.Centered.Length -ne 81920 -or
    $result.Quartets.Length -ne 20480 -or $result.Quantized.Length -ne 2048 -or $result.Reference.Length -ne 2048) { throw 'Incomplete gate result.' }
$words=[uint32[]]::new(10240); [Buffer]::BlockCopy($weights,0,$words,0,$weights.Length)
$reference=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $ReferenceAssembly).Path).GetType('BonsaiGateIndependentReference',$true)
$reference::Verify($gateInput,$words,$scales,$biases,$result.Raw,$result.Correction,$result.Centered,$result.Quartets,$result.Powers,$result.Quantized,$result.Reference)
$power=0.0; $errorSum=0.0; $maxError=0.0
for ($i=0; $i -lt 2048; $i++) {
    $reference=[double]$result.Reference[$i]; $delta=$result.Quantized[$i]-$reference
    $power+=$reference*$reference; $errorSum+=$delta*$delta; $maxError=[Math]::Max($maxError,[Math]::Abs($delta))
}
[pscustomobject]@{ Rows=64; Outputs=2048; Groups=81920; Quartets=20480; IntegerGroupChecks='exact';
    Quantization='symmetric 8-bit per row, ties to even, peak/127'; RelativeRms=[Math]::Sqrt($errorSum/$power); MaxAbsoluteError=$maxError;
    FixtureSHA256='287D9A8E8EC8769E2704AC2D849A0FC4AFCCEFBB0275AA63438C97F7CA055BAD'; DeviceExecuted=$false }
