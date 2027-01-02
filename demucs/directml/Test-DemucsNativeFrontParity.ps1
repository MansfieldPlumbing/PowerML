#requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WeightsPath,
    [Parameter(Mandatory)][string]$DirectMLPath,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [int]$Device = 1
)

$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Choose a new output directory.' }
$weightHash = (Get-FileHash -LiteralPath $WeightsPath -Algorithm SHA256).Hash
$dmlHash = (Get-FileHash -LiteralPath $DirectMLPath -Algorithm SHA256).Hash
if ($weightHash -ne 'D2A1745F0744721F6B8CA5BF469B67C651EA5ED1B52998CAB033B2158609D411') { throw 'Unexpected weight digest.' }
if ($dmlHash -ne '9C9E6D822561C6C41B90E6994B3E8857CF1D66DBFB1E0C4C799C7C89B4E92DA1') { throw 'Unexpected DirectML digest.' }
Import-Module (Join-Path $PSScriptRoot 'DemucsNativeFront.psm1') -Force
$null = Get-DemucsNativeFrontSource
$null = [Runtime.InteropServices.NativeLibrary]::Load((Resolve-Path -LiteralPath $DirectMLPath).Path)
. (Join-Path $PSScriptRoot 'Demucs.ps1')

function New-EncoderProjectionPipeline {
    param([object]$Gpu, [string]$ShaderText, [bool]$Trace)
    if ($Trace) { $ShaderText = "#define TRACE_PROJECTION`n" + $ShaderText }
    $arena = $Gpu.Arena; $binder = $Gpu.Binder
    $bytes = [Text.Encoding]::UTF8.GetBytes($ShaderText)
    $src = $arena.Alloc($bytes.Length)
    [Runtime.InteropServices.Marshal]::Copy($bytes, 0, $src, $bytes.Length)
    $target = [Runtime.InteropServices.Marshal]::StringToHGlobalAnsi('cs_5_1')
    $root = [IntPtr]::Zero; $states = @{}
    try {
        foreach ($entry in 'EncoderSpectral','EncoderWave') {
            $name = [Runtime.InteropServices.Marshal]::StringToHGlobalAnsi($entry)
            $out = $arena.Alloc(8); $err = $arena.Alloc(8)
            try {
                $hr = [int]$binder.CallExport('d3dcompiler_47.dll', 'D3DCompile', [int],
                    [Type[]]@([IntPtr],[ulong],[IntPtr],[IntPtr],[IntPtr],[IntPtr],[IntPtr],[uint],[uint],[IntPtr],[IntPtr]),
                    [object[]]@($src,[ulong]$bytes.Length,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero,$name,$target,[uint]0x8000,[uint]0,$out,$err))
                $errorBlob = [NativeArena]::RP($err, 0)
                if ($errorBlob -ne [IntPtr]::Zero) {
                    try {
                        $p = [IntPtr]$binder.CallCom($errorBlob, 3, [IntPtr], [Type[]]@(), [object[]]@())
                        $n = [int][ulong]$binder.CallCom($errorBlob, 4, [ulong], [Type[]]@(), [object[]]@())
                        [Console]::Error.WriteLine([Runtime.InteropServices.Marshal]::PtrToStringAnsi($p, $n))
                    } finally { $null = $binder.ReleaseCom($errorBlob) }
                }
                [NativeArena]::CheckHr($hr, "D3DCompile $entry")
                $blob = [NativeArena]::RP($out, 0)
                try {
                    $p = [IntPtr]$binder.CallCom($blob, 3, [IntPtr], [Type[]]@(), [object[]]@())
                    $n = [ulong]$binder.CallCom($blob, 4, [ulong], [Type[]]@(), [object[]]@())
                    if ($root -eq [IntPtr]::Zero) {
                        $rootOut = $arena.Alloc(8); $iid = $arena.Guid('c54a6b66-72df-4ee8-8be5-a946a1429214')
                        $hr = [int]$binder.CallCom($Gpu.D3DDevice, 16, [int], [Type[]]@([uint],[IntPtr],[ulong],[IntPtr],[IntPtr]), [object[]]@([uint]0,$p,$n,$iid,$rootOut))
                        [NativeArena]::CheckHr($hr, 'CreateRootSignature')
                        $root = [NativeArena]::RP($rootOut, 0)
                    }
                    $desc = $arena.Alloc(56)
                    [NativeArena]::WP($desc, 0, $root); [NativeArena]::WP($desc, 8, $p); [NativeArena]::W64($desc, 16, $n)
                    $stateOut = $arena.Alloc(8); $iid = $arena.Guid('765a30f3-f624-4c6f-a828-ace948622445')
                    $hr = [int]$binder.CallCom($Gpu.D3DDevice, 11, [int], [Type[]]@([IntPtr],[IntPtr],[IntPtr]), [object[]]@($desc,$iid,$stateOut))
                    [NativeArena]::CheckHr($hr, "CreateComputePipelineState $entry")
                    $states[$entry] = [NativeArena]::RP($stateOut, 0)
                } finally { $null = $binder.ReleaseCom($blob) }
            } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($name) }
        }
        return @{ Root = $root; States = $states }
    } catch {
        foreach ($state in $states.Values) { $null = $binder.ReleaseCom($state) }
        if ($root -ne [IntPtr]::Zero) { $null = $binder.ReleaseCom($root) }
        throw
    } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($target) }
}

function Invoke-EncoderProjection {
    param([object]$Gpu, [hashtable]$Pipeline, [string]$Entry, [IntPtr[]]$Buffers, [uint]$Groups)
    $binder = $Gpu.Binder; $list = $Gpu.CommandList
    $Gpu.ResetCommandList()
    $null = $binder.CallCom($list, 25, [void], [Type[]]@([IntPtr]), [object[]]@($Pipeline.States[$Entry]))
    $null = $binder.CallCom($list, 29, [void], [Type[]]@([IntPtr]), [object[]]@($Pipeline.Root))
    for ($i = 0; $i -lt 5; $i++) {
        $address = [ulong]$binder.CallCom($Buffers[$i], 11, [ulong], [Type[]]@(), [object[]]@())
        $null = $binder.CallCom($list, 41, [void], [Type[]]@([uint],[ulong]), [object[]]@([uint]$i,$address))
    }
    $null = $binder.CallCom($list, 14, [void], [Type[]]@([uint],[uint],[uint]), [object[]]@($Groups,[uint]1,[uint]1))
    $Gpu.UavBarrier($Buffers[1]); $Gpu.UavBarrier($Buffers[4]); $Gpu.ExecuteAndWait()
}

function Compare-EncoderTensor {
    param([float[]]$Reference, [float[]]$Actual, [uint[]]$Shape)
    [long]$perChannel = [long]$Shape[2] * $Shape[3]
    [long]$count = [long]$Shape[0] * $Shape[1] * $perChannel
    if ($Shape[0] -ne 1 -or $Shape[1] -ne 48 -or $Reference.Length -ne $count -or $Actual.Length -ne $count) { throw 'Tensor shape or byte count mismatch.' }
    [double]$errorPower = 0; [double]$referencePower = 0; [double]$actualPower = 0; [double]$dot = 0; [double]$maximum = 0
    $channels = [double[]]::new(48)
    for ($channel = 0; $channel -lt 48; $channel++) {
        [double]$channelMax = 0
        for ($i = $channel * $perChannel; $i -lt ($channel + 1) * $perChannel; $i++) {
            [double]$r = $Reference[$i]; [double]$a = $Actual[$i]; [double]$d = $a - $r
            if (-not [double]::IsFinite($r) -or -not [double]::IsFinite($a)) { throw "Nonfinite value at index $i." }
            $abs = [Math]::Abs($d); if ($abs -gt $channelMax) { $channelMax = $abs }
            $errorPower += $d * $d; $referencePower += $r * $r; $actualPower += $a * $a; $dot += $r * $a
        }
        $channels[$channel] = $channelMax
        if ($channelMax -gt $maximum) { $maximum = $channelMax }
    }
    $relative = if ($referencePower -eq 0) { if ($errorPower -eq 0) { 0.0 } else { [double]::PositiveInfinity } } else { [Math]::Sqrt($errorPower / $referencePower) }
    $cosine = if ($referencePower -eq 0 -or $actualPower -eq 0) { if ($errorPower -eq 0) { 1.0 } else { 0.0 } } else { $dot / [Math]::Sqrt($referencePower * $actualPower) }
    return @{ MaxAbs = $maximum; RelativeL2 = $relative; Cosine = $cosine; ChannelMax = $channels }
}

function New-EncoderFixture {
    param([string]$Fixture, [uint[]]$Shape)
    [int]$count = [int]($Shape[1] * $Shape[2] * $Shape[3])
    $values = [float[]]::new($count)
    if ($Fixture -eq 'Impulse') { $values[[int](($Shape[2] / 2) * $Shape[3] + ($Shape[3] / 2))] = 1 }
    else {
        $random = [Random]::new(831001)
        for ($i = 0; $i -lt $count; $i++) { $values[$i] = [float]($random.NextDouble() - 0.5) }
    }
    return ,$values
}

$shader = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'EncoderFront.hlsl'))
$shaderHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($shader.Replace("`r`n", "`n"))))
$null = New-Item -ItemType Directory -Path $OutputDirectory
$gpu = [D3D12Context]::new($Device); $plain = $null; $trace = $null; $compiled = $null
$results = [Collections.Generic.List[object]]::new(); $channelRows = [Collections.Generic.List[object]]::new(); $nodeRows = [Collections.Generic.List[object]]::new()
$resources = [Collections.Generic.List[IntPtr]]::new(); $allPass = $true
try {
    if ($gpu.AdapterInfo.Name -notmatch 'V340L') { throw "Expected V340L, got $($gpu.AdapterInfo.Name)." }
    $weightsTable = Get-DemucsData (Import-DemucsWeights $WeightsPath)
    $plain = New-EncoderProjectionPipeline $gpu $shader $false
    $trace = New-EncoderProjectionPipeline $gpu $shader $true
    foreach ($branch in 'Spectral','Wave') {
        $isSpectral = $branch -eq 'Spectral'
        $prefix = if ($isSpectral) { 'encoder.0' } else { 'tencoder.0' }
        $inputName = if ($isSpectral) { 'f0' } else { 't0' }
        $inputShape = if ($isSpectral) { [uint[]]@(1,4,2048,336) } else { [uint[]]@(1,2,1,343980) }
        $shape = if ($isSpectral) { [uint[]]@(1,48,512,336) } else { [uint[]]@(1,48,1,85995) }
        $entry = 'Encoder' + $branch; [uint]$groups = if ($isSpectral) { 32256 } else { 16125 }
        $graph = [DemucsGraph]::new($gpu, $weightsTable)
        $inputRef = $graph.Input($inputName, $inputShape, 1)
        $graph.Label = "$prefix.conv"
        $conv = if ($isSpectral) { $graph.Convolve($inputRef, "$prefix.conv", 48, @(8,1), @(4,1), @(1,1), @(2,0,2,0), $false) }
                else { $graph.Convolve($inputRef, "$prefix.conv", 48, @(1,8), @(1,4), @(1,1), @(0,2,0,2), $false) }
        $graph.Label = "$prefix.gelu"; $activation = $graph.Gelu($conv)
        if (($conv.Spec.Sizes -join ',') -ne ($shape -join ',') -or ($activation.Spec.Sizes -join ',') -ne ($shape -join ',')) { throw 'DirectML shape differs from expected NCHW.' }
        foreach ($node in $graph.Nodes) {
            $edges = @($node.Inputs | ForEach-Object { if ($_.ProducerNodeIndex -ge 0) { "node:$($_.ProducerNodeIndex):$($_.ProducerOutputIndex)" } else { "input:$($_.GraphInputIndex)" } })
            $nodeRows.Add([pscustomobject]@{ Branch=$branch; Node=$node.Index; OpType=$node.OpType; Label=$node.Label; Inputs=$edges -join '|'; OutputShape=$node.Outputs[0].Sizes -join ',' })
        }
        $graph.Outputs.Add($conv); $graph.Outputs.Add($activation)
        $compiled = $graph.Compile($weightsTable)
        $weight = $gpu.UploadResident($weightsTable["$prefix.conv.weight"]); $resources.Add($weight)
        $bias = $gpu.UploadResident($weightsTable["$prefix.conv.bias"]); $resources.Add($bias)
        [ulong]$outBytes = [ulong]4 * $shape[1] * $shape[2] * $shape[3]
        $nativeOut = $gpu.CreateDefaultVramBuffer($outBytes); $resources.Add($nativeOut)
        $nativeConv = $gpu.CreateDefaultVramBuffer($outBytes); $resources.Add($nativeConv)
        foreach ($fixture in 'Impulse','SeededNoise') {
            $signal = New-EncoderFixture $fixture $inputShape; $inputBytes = ConvertTo-Bytes $signal
            $inputGpu = $gpu.UploadResident($inputBytes); $resources.Add($inputGpu)
            $inputs = New-Inputs @{ $inputName = $inputBytes }
            $compiled.Run($inputs)
            $refConv = ConvertTo-Floats ($compiled.ReadOutput(0)); $refGelu = ConvertTo-Floats ($compiled.ReadOutput(1))
            $compiled.Run($inputs)
            $repeatConv = ConvertTo-Floats ($compiled.ReadOutput(0)); $repeatGelu = ConvertTo-Floats ($compiled.ReadOutput(1))
            $buffers = [IntPtr[]]@($inputGpu,$nativeOut,$weight,$bias,$nativeConv)
            Invoke-EncoderProjection $gpu $trace $entry $buffers $groups
            $gotConv = ConvertTo-Floats ($gpu.DownloadFromVram($nativeConv, [ulong]0, $outBytes))
            $gotGelu = ConvertTo-Floats ($gpu.DownloadFromVram($nativeOut, [ulong]0, $outBytes))
            Invoke-EncoderProjection $gpu $plain $entry $buffers $groups
            $plainGelu = ConvertTo-Floats ($gpu.DownloadFromVram($nativeOut, [ulong]0, $outBytes))
            $repeatMetrics = @{
                Conv = Compare-EncoderTensor $refConv $repeatConv $shape
                Gelu = Compare-EncoderTensor $refGelu $repeatGelu $shape
            }
            $comparisons = @(
                @{ Name='ReferenceRepeatConv'; Ref=$refConv; Got=$repeatConv; Floor=$repeatMetrics.Conv }
                @{ Name='ReferenceRepeatGelu'; Ref=$refGelu; Got=$repeatGelu; Floor=$repeatMetrics.Gelu }
                @{ Name='NativeConv'; Ref=$refConv; Got=$gotConv; Floor=$repeatMetrics.Conv }
                @{ Name='NativeGelu'; Ref=$refGelu; Got=$gotGelu; Floor=$repeatMetrics.Gelu }
                @{ Name='TraceEffect'; Ref=$plainGelu; Got=$gotGelu; Floor=$repeatMetrics.Gelu }
            )
            $first = 'None'
            foreach ($item in $comparisons) {
                $metric = Compare-EncoderTensor $item.Ref $item.Got $shape
                $stable = $item.Floor.MaxAbs -le 1e-5 -and $item.Floor.RelativeL2 -le 1e-6
                $pass = $stable -and $metric.MaxAbs -le [Math]::Max(1e-4, 10 * $item.Floor.MaxAbs) -and $metric.RelativeL2 -le [Math]::Max(1e-5, 10 * $item.Floor.RelativeL2)
                if (-not $pass) { $allPass = $false }
                if ($first -eq 'None' -and -not $pass -and $item.Name -in 'NativeConv','NativeGelu') { $first = $item.Name }
                $results.Add([pscustomobject]@{ Device=$gpu.AdapterInfo.Name; Branch=$branch; Fixture=$fixture; Seed=831001; Comparison=$item.Name; Layout='NCHW'; Shape=$shape -join ','; MaxAbs=$metric.MaxAbs; RelativeL2=$metric.RelativeL2; Cosine=$metric.Cosine; RepeatMaxAbs=$item.Floor.MaxAbs; RepeatRelativeL2=$item.Floor.RelativeL2; Pass=$pass })
                for ($c = 0; $c -lt 48; $c++) { $channelRows.Add([pscustomobject]@{ Branch=$branch; Fixture=$fixture; Comparison=$item.Name; Channel=$c; MaxAbs=$metric.ChannelMax[$c] }) }
            }
            Write-Output "$branch $fixture first divergent comparison=$first"
        }
        $compiled.Dispose(); $compiled = $null
    }
    $results | Export-Csv (Join-Path $OutputDirectory 'metrics.csv') -NoTypeInformation
    $channelRows | Export-Csv (Join-Path $OutputDirectory 'channels.csv') -NoTypeInformation
    $nodeRows | Export-Csv (Join-Path $OutputDirectory 'nodes.csv') -NoTypeInformation
    @("Device=$($gpu.AdapterInfo.Name)","AdapterIndex=$Device",'Layout=NCHW','Transposes=0','Seed=831001',"WeightsSHA256=$weightHash","DirectMLSHA256=$dmlHash","ShaderNormalizedSHA256=$shaderHash",'MaxAbsLimit=max(1e-4,10*reference repeat)','RelativeL2Limit=max(1e-5,10*reference repeat)','Repeat stability limits max abs 1e-5 and relative L2 1e-6',"AllPass=$allPass") | Set-Content (Join-Path $OutputDirectory 'summary.txt')
    if (-not $allPass) { throw 'Projection parity or repeat stability failed. Inspect the receipts.' }
} finally {
    if ($compiled) { $compiled.Dispose() }
    foreach ($buffer in $resources) { $null = $gpu.Binder.ReleaseCom($buffer) }
    foreach ($pipeline in @($plain, $trace)) {
        if ($null -ne $pipeline) {
            foreach ($state in $pipeline.States.Values) { $null = $gpu.Binder.ReleaseCom($state) }
            $null = $gpu.Binder.ReleaseCom($pipeline.Root)
        }
    }
    $gpu.Dispose()
}
