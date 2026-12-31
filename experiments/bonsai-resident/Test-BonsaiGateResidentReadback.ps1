#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ReplayArchive,[Parameter(Mandatory)][string]$TensorDirectory,
    [Parameter(Mandatory)][string]$MathAssembly,[Parameter(Mandatory)][string]$ReferenceAssembly,
    [Parameter(Mandatory)][string]$EmissionDirectory,[Parameter(Mandatory)][string]$DeviceDirectory,[string]$DiagnosticDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Bonsai.GateFixture.ps1')
$f=Read-BonsaiGateFixture -ReplayArchive $ReplayArchive -TensorDirectory $TensorDirectory
$assembly=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $MathAssembly).Path)
$math=$assembly.GetType('BonsaiGateProjectionMath',$true);$quantization=$assembly.GetType('BonsaiGateQuantization',$true)
$ref=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $ReferenceAssembly).Path).GetType('BonsaiGateIndependentReference',$true)
$oracle=Get-BonsaiGateOracleInputs $quantization $f.Input $f.Scale $f.Bias
$result=$math::Evaluate($f.Input,$f.Weight,$f.Scale,$f.Bias,$oracle.Coefficients,$oracle.Powers,$oracle.Codes,$oracle.Steps)
$ref::Verify($f.Input,$f.Words,$f.Scale,$f.Bias,$result.Raw,$result.Correction,$result.Centered,$result.Quartets,$result.Powers,$result.Quantized,$result.Reference)
$plan=Import-Clixml -LiteralPath (Join-Path $EmissionDirectory 'plan.clixml')
if($plan.TickHz -ne 19200000 -or $plan.TickRowBytes -ne 768 -or $plan.Head -ne 98304){throw 'Unexpected instrumentation layout.'}
foreach($pass in 'cold','warm'){
    $page=[IO.File]::ReadAllBytes((Join-Path $DeviceDirectory "page-$pass.bin"))
    if($page.Length -ne $plan.Small -or [BitConverter]::ToInt32($page,36) -ne 7 -or [BitConverter]::ToInt32($page,44) -ne 1){throw 'Native run did not complete.'}
    $checked=$page
    if($plan.DiagnosticReadback){
        $ref::VerifyUnpacked($f.Words,$page,[int]$plan.Head+[int]$plan.Layout.ReadbackWeights)
    }else{
        if(!$DiagnosticDirectory){throw 'A verified diagnostic run is required for output comparison.'}
        $checked=[IO.File]::ReadAllBytes((Join-Path $DiagnosticDirectory "page-$pass.bin"))
        $ref::VerifyUnpacked($f.Words,$checked,[int]$plan.Head+253952)
        for($i=0;$i -lt 8192;$i++){
            if($page[[int]$plan.Head+[int]$plan.Layout.ReadbackOutput+$i] -ne $checked[[int]$plan.Head+245760+$i]){throw 'Production output differs from diagnostic output.'}
        }
    }
    $stats=$ref::VerifyReadback($f.Input,$f.Scale,$result.Raw,$result.Correction,$result.Quartets,$result.Powers,$result.Quantized,$result.Reference,$checked,[int]$plan.Head)
    $total=[BitConverter]::ToInt64($page,8)-[BitConverter]::ToInt64($page,0)
    [long]$matrix=0;for($g=0;$g -lt 40;$g++){
        $at=[int]$plan.TickOffset+16+16*$g;$start=[BitConverter]::ToInt64($page,$at);$end=[BitConverter]::ToInt64($page,$at+8)
        if(!$start -or $end -lt $start){throw 'Incomplete HMX timing marks.'};$matrix+=$end-$start
    }
    $workers=foreach($t in 1..4){
        $at=[int]$plan.TickOffset+768*$t;$start=[BitConverter]::ToInt64($page,$at);$end=[BitConverter]::ToInt64($page,$at+8)
        $wait=[BitConverter]::ToUInt32($page,$at+764)
        if(!$start -or $end -lt $start -or $end-$start -lt $wait){throw 'Incomplete HVX timing marks.'}
        [pscustomobject]@{Thread=$t;ElapsedTicks=$end-$start;WaitTicks=$wait;NonWaitTicks=$end-$start-$wait}
    }
    [pscustomobject]@{Pass=$pass;DiagnosticReadback=[bool]$plan.DiagnosticReadback;Rows=64;Outputs=2048;
        GroupChecks=($plan.DiagnosticReadback ? 81920 : 0);QuartetChecks=($plan.DiagnosticReadback ? 20480 : 0);
        AppliedCorrectionChecks=($plan.DiagnosticReadback ? 20480 : 0);UnpackedBytes=($plan.DiagnosticReadback ? 327680 : 0);
        OutputMatchesDiagnostic=($plan.DiagnosticReadback ? $null : $true);IntegerTolerance=0;
        MaxNativeQuantizedError=$stats[0];RelativeFpRms=$stats[1];MaxFpError=$stats[2];
        TotalTicks=$total;HmxServiceTicks=$matrix;HmxServiceFraction=$matrix/[double]$total;VectorWorkerTicks=$workers;
        HardwareHmxUtilization='Not measured';ScheduledDmaTransfers=$plan.Scheduled.Copy;ScheduledDmaBytes=$plan.Scheduled.DmaBytes;
        ScheduledDmaDescriptors=$plan.Scheduled.DmaDescriptors;ScheduledWaits=$plan.Scheduled.Wait;ScheduledTells=$plan.Scheduled.Tell;
        MatrixCompletionBarriers=$plan.Scheduled.MatrixCompletionBarriers;HostInvocationsPerPass=1;
        ExplicitRegistrationsPerSession=5;ExplicitMaps=0;ImplicitFastRpcMaps='Unknown';HelperLifetime='Within one invocation';
        TickHz=19200000;PageSHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($page))}
}
