#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ReplayArchive,[Parameter(Mandatory)][string]$TensorDirectory,
    [Parameter(Mandatory)][string]$MathAssembly,[Parameter(Mandatory)][string]$ReferenceAssembly,
    [Parameter(Mandatory)][string]$EmissionDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Bonsai.GateFixture.ps1')
$f=Read-BonsaiGateFixture -ReplayArchive $ReplayArchive -TensorDirectory $TensorDirectory
$a=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $MathAssembly).Path)
$math=$a.GetType('BonsaiGateProjectionMath',$true); $pack=$a.GetType('BonsaiGateResidentPayload',$true)
$quantization=$a.GetType('BonsaiGateQuantization',$true)
$ref=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $ReferenceAssembly).Path).GetType('BonsaiGateIndependentReference',$true)
$oracle=Get-BonsaiGateOracleInputs $quantization $f.Input $f.Scale $f.Bias
$result=$math::Evaluate($f.Input,$f.Weight,$f.Scale,$f.Bias,$oracle.Coefficients,$oracle.Powers,$oracle.Codes,$oracle.Steps)
$ref::Verify($f.Input,$f.Words,$f.Scale,$f.Bias,$result.Raw,$result.Correction,$result.Centered,$result.Quartets,$result.Powers,$result.Quantized,$result.Reference)
$payload=$pack::Prepare($f.Input,$f.Weight,$f.Scale,$f.Bias)
$ref::VerifyPayload($f.Input,$f.Words,$f.Scale,$result.Powers,$payload)
$template=[IO.File]::ReadAllBytes((Join-Path $EmissionDirectory 'given-template.bin'))
if($template.Length -ne 131072+$payload.Length){throw 'Native template size mismatch.'}
[Buffer]::BlockCopy($payload,0,$template,131072,$payload.Length)
[IO.File]::WriteAllBytes((Join-Path $EmissionDirectory 'given.bin'),$template)
[pscustomobject]@{Rows=64;Outputs=2048;GroupOperands=81920;Quartets=20480;OperandVerification='exact';
    GivenBytes=$template.Length;SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($template));DeviceExecuted=$false}
