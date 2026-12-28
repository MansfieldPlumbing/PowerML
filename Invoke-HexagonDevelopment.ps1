#requires -Version 7.4
<#
.SYNOPSIS
Hexagon V73 development: instruction records, encoding, assembly text and layout for emitted DSP code.

.DESCRIPTION
One owning file for Hexagon work in PowerML. The instructions, their encoding, packets and the library writer are PSC's
(src/hexagon/PowerML.Psc.ps1); this file has the kernel list and builds a library from a kernel's steps.

Commands: Instructions lists PSC's instructions; Kernels lists the kernel records; Emit manufactures a library from
-Parameters @{Kernel='Probe'; OutputDirectory='<directory>'}. Dot-sourcing retains the existing builder API.
VerifyEmission -Parameters @{BaselinePath='<baseline.csv>'; OutputDirectory='<new directory>'} checks every named
kernel in a fresh process against Recipe, Status and EmitterSHA256 baseline columns, and throws on a regression.
#>
[CmdletBinding()]
param(
    [ValidateSet('Instructions','Kernels','Emit','VerifyEmission','EmissionParameters')][string]$Command,
    [hashtable]$Parameters=@{}
)

# Relative to tools, as the paths of the kernel list below are.
$script:HexagonToolsRoot=Join-Path $PSScriptRoot 'tools'
. (Join-Path $PSScriptRoot 'src/hexagon/PowerML.Psc.ps1')
$script:Psc=Import-PowerMLPsc -Root $PSScriptRoot
$script:Hexagon=[HexagonCatalog]::V73()

function Get-InstructionSet {
    # Instruction-set descriptor used by job builders that lay out their own labels.
    param([string] $Isa)
    if ($Isa -and $Isa -ne 'HexagonV73') { throw "Unsupported ISA: $Isa" }
    $bytes = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::OrdinalIgnoreCase); foreach ($one in $script:Hexagon.All) { $bytes.Add($one.Name, $one.Bytes) }
    [pscustomobject]@{
        Id='HexagonV73'; Name='Hexagon V73'; StateBit=0
        # The bytes of each instruction, by name.
        Bytes=$bytes
    }
}

# Packets for straight-line code, by PSC's HexagonPackets: instructions share a packet where the registers, the memory order, the
# units and the slots allow it. Labels, branches and any other operation end a run and stay single.
# -Latency: a vector result that is read early waits for its producer (V73 itineraries, LLVM HexagonDepIICHVX.td).
# -Control: scalar loads, stores, compares and conditional branches join too.
function Group-HexagonPackets {
    param([Parameter(Mandatory)][object[]]$Steps,[ValidateRange(1,4)][int]$MaxInstructions=4,[switch]$Latency,[switch]$Control)
    # Group 2 is the vector operations that only the -RoundedKernels generator packs, so that every other build keeps its packets.
    [int]$groups=1; if($RoundedKernels){ $groups+=2 }; if($Control){ $groups+=4 }
    $options=[HexagonPacketOptions]::Create($MaxInstructions,$groups,$Latency)
    # Schedule search only: these override the gaps (2 and 1).
    if($env:KOKORO_GAP_EARLY){ $options.Early=$env:KOKORO_GAP_EARLY }; if($env:KOKORO_GAP_LATE){ $options.Late=$env:KOKORO_GAP_LATE }
    $plan=[HexagonPackets]::Plan($script:Hexagon,[HexagonStep]::FromTables($script:Hexagon,$Steps),$options); $out=[object[]]::new($Steps.Count)
    for([int]$at=0;$at -lt $out.Length;$at++){ $step=$Steps[$plan.Order[$at]]; if($plan.Join[$at]){ $step=$step.Clone(); $step.Pack=1 }; $out[$at]=$step }
    , $out
}

# Whether two steps say the same, whatever their labels and rings are.
function Test-HexagonSameStep([HexagonStep]$One,[HexagonStep]$Other) {
    [HexagonSeries]::Same($One,$Other) -and $One.i -eq $Other.i -and $One.CallTo -ceq $Other.CallTo
}

function ConvertTo-HexagonAssembly {
    # Assembly text of one step from its instruction in PSC's catalog, for independent assembly by the SDK toolchain.
    param([hashtable] $Step)
    $record = [HexagonCatalog]::Find($script:Hexagon, $Step.Op)
    switch ($record.Rule) {
        'Label' { return "$($Step.Name):" }
        'EndLoop' { return $record.Text }
        'GotCall' {
            # Delta (GOT slot - pc) is filled in after layout by the emitter for independent assembly.
            if ($null -eq $Step.Delta) { throw 'got-call assembly needs the resolved Delta' }
            return "{ r$($Step.d) = add(pc,##$($Step.Delta)) }`n{ r$($Step.d) = memw(r$($Step.d)+#0) }`n{ callr r$($Step.d) }"
        }
        'HmxPair' {
            $act = @{ 'act-hf'='activation.hf'; 'act-hf-single'='activation.hf'; 'act-ub'='activation.ub'; 'act-ub-cm'='activation.ub'; 'act-ub-single'='activation.ub' }[$Step.Act]
            $actSuffix = @{ 'act-hf'=''; 'act-hf-single'=':single'; 'act-ub'=''; 'act-ub-cm'=':cm'; 'act-ub-single'=':single' }[$Step.Act]
            $wt = @{ 'wt-hf'='weight.hf'; 'wt-b'='weight.b'; 'wt-n'='weight.n'; 'wt-b-deep'='weight.b' }[$Step.Wt]
            $wtSuffix = if ($Step.Wt -eq 'wt-b-deep') { ':deep' } else { '' }
            return "{`n`t$act = mxmem(r$($Step.s),r$($Step.t))$actSuffix`n`t$wt = mxmem(r$($Step.u),r$($Step.v))$wtSuffix`n}"
        }
        'HmxMultiply' {
            $actType = if ($record.Act -eq 'act-hf') { 'hf' } else { 'ub' }
            $actSuffix = if ($record.Act -eq 'act-ub-cm') { ':cm' } else { '' }
            $wtType = $record.Wt.Substring(3)
            return "{`n`tactivation.$actType = mxmem(r$($Step.s),r$($Step.t))$actSuffix`n`tweight.$wtType = mxmem(r$($Step.u),r$($Step.v))`n}"
        }
    }
    if (-not $record.Text) { throw "Unsupported operation: $($Step.Op)" }
    if ($record.EvenDestination -and $Step.d % 2) { throw 'Vector pair register must be even' }
    $vectorOffset = if ($Step.ContainsKey('Offset')) { [int]($Step.Offset / 128) } elseif ($Step.ContainsKey('i')) { [int]$Step.i } else { 0 }
    $vectorPost = if ($Step.ContainsKey('i')) { [int]$Step.i } else { 1 }
    $alignRegister = if ($Step.ContainsKey('x')) { $Step.x } elseif ($Step.ContainsKey('r')) { $Step.r } else { 0 }
    $text = [regex]::Replace($record.Text, '\{([A-Za-z]+)(1?)\}', {
        param($m)
        $name = $m.Groups[1].Value
        switch -CaseSensitive ($name) {
            'VectorOffset' { return [string]$vectorOffset }
            'VectorPost' { return [string]$vectorPost }
            'AlignRegister' { return [string]$alignRegister }
        }
        $value = $Step[$name]
        if ($m.Groups[2].Value) { return [string]($value + 1) }
        [string]$value
    })
    "{ $text }"
}

function New-HexagonProbeSteps {
    # FastRPC skel ABI (SDK 6.4.0.2 qaic): (uint64 handle, uint32 scalars, remote_arg *args) arrives in r1:r0, r2, r3;
    # remote_arg is 8 bytes on the DSP. Method 0 opens a stateless handle, method 1 closes, method 2 adds two int32s.
    $steps = [Collections.Generic.List[hashtable]]::new()
    foreach ($dispatch in @(@(0x00020001,'open'),@(0x01000010,'success'),@(0x02010100,'sum'))) {
        $steps.Add(@{Op='lo';x=4;i=([long]$dispatch[0] -band 65535)})
        $steps.Add(@{Op='hi';x=4;i=([long]$dispatch[0] -shr 16)})
        $steps.Add(@{Op='eq';d=0;s=2;t=4})
        $steps.Add(@{Op='jump-p';u=0;Label=$dispatch[1]})
    }
    $steps.Add(@{Op='imm';d=0;i=20}); $steps.Add(@{Op='return'}) # AEE_EUNSUPPORTED
    $steps.Add(@{Op='label';Name='open'})
    $steps.Add(@{Op='imm';d=4;i=0})
    $steps.Add(@{Op='eq';d=0;s=3;t=4}); $steps.Add(@{Op='jump-p';u=0;Label='bad'})
    $steps.Add(@{Op='imm';d=4;i=1}); $steps.Add(@{Op='store';s=3;t=4;Offset=16})
    $steps.Add(@{Op='imm';d=4;i=0}); $steps.Add(@{Op='store';s=3;t=4;Offset=20})
    $steps.Add(@{Op='label';Name='success'})
    $steps.Add(@{Op='imm';d=0;i=0}); $steps.Add(@{Op='return'})
    $steps.Add(@{Op='label';Name='bad'})
    $steps.Add(@{Op='imm';d=0;i=14}); $steps.Add(@{Op='return'}) # AEE_EBADPARM
    $steps.Add(@{Op='label';Name='sum'})
    $steps.Add(@{Op='imm';d=4;i=0})
    $steps.Add(@{Op='eq';d=0;s=3;t=4}); $steps.Add(@{Op='jump-p';u=0;Label='bad'})
    # Require at least 8 input and 4 output bytes before pointers are read.
    foreach ($check in @(@(4,8),@(12,4))) {
        $steps.Add(@{Op='load';d=4;s=3;Offset=$check[0]})
        $steps.Add(@{Op='imm';d=5;i=($check[1]-1)})
        $steps.Add(@{Op='gtu';d=0;s=4;t=5})
        # Branch over the immediate return only for a sufficient buffer length.
        $label = "length_$($check[0])"
        $steps.Add(@{Op='jump-p';u=0;Label=$label})
        $steps.Add(@{Op='imm';d=0;i=14}); $steps.Add(@{Op='return'})
        $steps.Add(@{Op='label';Name=$label})
    }
    $steps.Add(@{Op='load';d=4;s=3;Offset=0})
    $steps.Add(@{Op='load';d=5;s=3;Offset=8})
    $steps.Add(@{Op='imm';d=6;i=0})
    foreach ($r in 4,5) {
        $steps.Add(@{Op='eq';d=0;s=$r;t=6}); $steps.Add(@{Op='jump-p';u=0;Label='bad'})
    }
    $steps.Add(@{Op='load';d=6;s=4;Offset=0})
    $steps.Add(@{Op='load';d=7;s=4;Offset=4})
    $steps.Add(@{Op='add';d=6;s=6;t=7})
    $steps.Add(@{Op='store';s=5;t=6;Offset=0})
    $steps.Add(@{Op='imm';d=0;i=0}); $steps.Add(@{Op='return'})
    $steps.ToArray()
}

# Kernel records retain the existing builder arguments and artifact contracts.
$script:Kernels=@(
    @{ Names=@('KokoroAdaInStatistics'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.AdaInStatistics.ps1')
    $steps=@(New-KokoroAdaInStatisticsSteps -Channels $IntegerChannels)
    $symbol='kokoro_adain_statistics'; $soname='libkokoro_adain_statistics.so'
} }
    @{ Names=@('KokoroAdaInIntegerCoefficients'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.AdaInInteger.ps1')
    $steps=@(New-KokoroAdaInIntegerCoefficientsSteps -Channels $IntegerChannels)
    $symbol='kokoro_adain_integer_coefficients'; $soname='libkokoro_adain_integer_coefficients.so'
} }
    @{ Names=@('KokoroAdaInIntegerAffine'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.AdaInInteger.ps1')
    $steps=@(New-KokoroAdaInIntegerAffineSteps -Channels $IntegerChannels)
    $symbol='kokoro_adain_integer_affine'; $soname='libkokoro_adain_integer_affine.so'
} }
    @{ Names=@('KokoroAdaInSnakeTurns'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.AdaInSnakeTurns.ps1')
    $steps=@(New-KokoroAdaInSnakeTurnsSteps)
    $symbol='kokoro_adain_snake_turns'; $soname='libkokoro_adain_snake_turns.so'
} }
    @{ Names=@('KokoroSnakeInteger'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.SnakeInteger.ps1')
    $steps=@(New-KokoroSnakeIntegerSteps -Channels $IntegerChannels)
    $symbol='kokoro_snake_integer'; $soname='libkokoro_snake_integer.so'
} }
    @{ Names=@('KokoroResidualInteger'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.ResidualInteger.ps1')
    $steps=@(New-KokoroResidualIntegerSteps -Channels $IntegerChannels)
    $symbol='kokoro_residual_integer'; $soname='libkokoro_residual_integer.so'
} }
    @{ Names=@('KokoroHmxConv'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.HmxConv.ps1')
    $steps=@(New-KokoroHmxConvSteps -InputChannels $ConvChannels -OutputChannels $ConvChannels -Kernel $ConvKernel -Dilation $ConvDilation -OutputPlanes:$ConvOutputPlanes)
    $symbol='kokoro_hmx_conv'; $soname='libkokoro_hmx_conv.so'
} }
    @{ Names=@('KokoroGeneratorStage16TailRun'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Tail
    $steps=@($run.Steps)
    # The tail harness (src/runspace/KokoroGeneratorTailProbe.ps1) loads this name and plays the PCM.
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroResBlock16Run'); Build={
    # One or more 16-bit resblocks without the tail, under the generic tail harness (completion word 1 for one block).
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
        $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Kernels $Stage16Kernels -Channels $Stage16Channels -GenericHarness -StopAfterStage $Stage16StopAfter -DumpPoint $Stage16DumpPoint -RuntimeFrames:$GeneratorRuntimeFrames
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroGeneratorFrontStageTailRun'); Build={
    # The 128-channel front, the 16-bit stage and the tail in one job (tail harness plays the PCM).
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Front -Tail
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroGeneratorWholeSource16Run'); Build={
    # The whole generator with the harmonic source: decoder output, f0 and z to PCM (tail harness plays the PCM) under the generic tail harness (completion word 1).
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $pmu=if($ResidentPmuEvents){@{PmuEvents=$ResidentPmuEvents}}else{@{}}
    $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Whole -Source -AdaInMode $GeneratorMoments @pmu -SeededNoise:$SourceSeededNoise
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    # The existing generator consumes the decoder tensor through the typed layout.
} }
    @{ Names=@('KokoroDecoderGenerator16Run'); Build={
    # The decoder then the whole generator with the harmonic source: asr, F0_curve, N_curve, f0 and z to PCM, one DSP job.
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $pmu=if($ResidentPmuEvents){@{PmuEvents=$ResidentPmuEvents}}else{@{}}
    $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Whole -Source -Decoder -AdaInMode $GeneratorMoments -DecoderMoments $DecoderMoments @pmu -ExportFrontTensors:$GeneratorExportFrontTensors
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    # Layout and link state remain part of the typed artifact.
} }
    @{ Names=@('KokoroHarmonicSource16Run'); Build={
    # The harmonic source and STFT (f0 -> har planes, signal copy) under the generic tail harness (completion word 1).
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.HarmonicSource16Run.ps1')
    $run=New-KokoroHarmonicSource16RunSteps -Frames $ResBlockFrames -SeededNoise:$SourceSeededNoise
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    # Layout and link state are returned with the emitted artifact, without JSON interchange.
} }
    @{ Names=@('KokoroHarmonicStft16Run'); Build={
    # The harmonic-source STFT (merged source -> har planes) under the generic tail harness (completion word 1).
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.HarmonicStft16Run.ps1')
    $run=New-KokoroHarmonicStft16RunSteps -Frames $ResBlockFrames
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroGeneratorWhole16Run'); Build={
    # The whole generator in one job: decoder output and har to PCM (tail harness plays the PCM).
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Whole
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroGeneratorFront10x16Run'); Build={
    # The 256-channel front and resblocks.0-2 with their mean, under the generic tail harness.
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -Channels 256 -Front -GenericHarness
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroDecoder16Run'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.DecoderRun16.ps1')
    $run=New-KokoroDecoder16RunSteps -Frames $DecoderFrames -StopAfterBlock $DecoderStopAfterBlock -DumpPoint $DecoderDumpPoint -RuntimeFrames:$DecoderRuntimeFrames -Moments $DecoderMoments -Delayed:$DecoderDelayed -Spans:$DecoderSpans -Stream:$DecoderStream
    $steps=@($run.Steps)
    # The phone harness (tools/Invoke-GeneratorTailProbe.ps1) runs every generator job under the tail skel's name.
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    # Decoder layouts travel with the typed emission artifact.
} }
    @{ Names=@('KokoroGeneratorTail16Run'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.GeneratorTail16Run.ps1')
    $run=New-KokoroGeneratorTail16RunSteps -Frames $ResBlockFrames -DumpLogits:$TailDumpLogits
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroGenerator60x16Run'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.Generator60x16Run.ps1')
    $pmu=if($ResidentPmuEvents){@{PmuEvents=$ResidentPmuEvents}}else{@{}}
    # A schedule or AdaIN mode other than the defaults runs under the phone harness (tools/Invoke-GeneratorTailProbe.ps1):
    # its completion word and the tail skel's name. The defaults emit exactly as before.
    $phoneHarness=$GeneratorSchedule -ne 'Layer' -or $GeneratorMoments -ne 'Accumulate'
    $harness=if($phoneHarness){@{AdaInMode=$GeneratorMoments;Schedule=$GeneratorSchedule;GenericHarness=$true}}else{@{}}
            if($GeneratorWeightPlanes -ne 2){ $harness.WeightPlanes=$GeneratorWeightPlanes }
            if($GeneratorControllerContact){ $harness.ControllerContact=$true }
            if($GeneratorVectorPackets){ $harness.VectorPackets=$true }
            if($GeneratorHostCoefficients){ $harness.HostCoefficients=$true }
            if($GeneratorResidentSourceChannels){ $harness.ResidentSourceChannels=$GeneratorResidentSourceChannels }
            if($GeneratorAsyncWeights){ $harness.AsyncWeights=$true }
            if($GeneratorWorkspaceWindows){ $harness.WorkspaceWindows=$true }
            if($GeneratorPowerVotes){ $harness.PowerVotes=$GeneratorPowerVotes }
            if($GeneratorPowerContext -ne 'PerVote'){ $harness.PowerContext=$GeneratorPowerContext }
            if($Stage16Channels -ne 128){ $harness.Channels=$Stage16Channels }
            if($GeneratorFront){ $harness.Front=$true }
            if($GeneratorWhole){ $harness.Whole=$true }
            if($GeneratorSource){ $harness.Source=$true }
            if($GeneratorStopAfterSpanStage){ $harness.StopAfterSpanStage=$GeneratorStopAfterSpanStage }
            if($GeneratorPoolWait){ $harness.PoolWait=$GeneratorPoolWait }
            if($GeneratorSuppliedSource){ $harness.SuppliedSource=$true }
            if($GeneratorSuppliedSource -or $GeneratorSource){ $harness.SpanTiles=$GeneratorSpanTiles }
            if($GeneratorSource -and $GeneratorSourceChunkTiles -ne 128){ $harness.SourceChunkTiles=$GeneratorSourceChunkTiles }
            if($GeneratorSource -and $SourceSeededNoise){ $harness.SeededNoise=$true }
            if($GeneratorExportFrontTensors){ $harness.ExportFrontTensors=$true }
            if($GeneratorSuppliedSectionInputs.Count){ $harness.SuppliedSectionInputs=$GeneratorSuppliedSectionInputs }
        $run=New-KokoroGenerator60x16RunSteps -Frames $ResBlockFrames -HvxThreads $ResidentHvxThreads -BatchTiles $ResidentBatchTiles -StopAfterStage $Stage16StopAfter -DumpPoint $Stage16DumpPoint -Kernels $Stage16Kernels -RuntimeFrames:$GeneratorRuntimeFrames @pmu @harness
    $steps=@($run.Steps)
    $symbol='kokoro_resblock_run_skel_handle_invoke'; $soname='libkokoro_resblock_run_skel.so'
    if($phoneHarness){ $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so' }
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json -Depth 6))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroResBlockRun'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\PowerML.ResBlockRun.ps1')
    $run=New-PowerMLResBlockRunSteps -Frames $ResBlockFrames -Kernel $ResBlockKernel
    $steps=@($run.Steps)
    $symbol='kokoro_resblock_run_skel_handle_invoke'; $soname='libkokoro_resblock_run_skel.so'
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($run.Layout | ConvertTo-Json))) -AllowOverwrite:$Force
} }
    @{ Names=@('KokoroHmxConvPlanes'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.HmxConvPlanes.ps1')
    # Plane stride for the simulator harness: 3 output tiles of ConvChannels/32 blocks.
    $steps=@(New-KokoroHmxConvPlanesSteps -InputChannels $ConvChannels -OutputChannels $ConvChannels -Kernel $ConvKernel -Dilation $ConvDilation -WeightPlanes $ConvWeightPlanes -PlaneStride (3*($ConvChannels/32)*2048))
    $symbol='kokoro_hmx_conv_planes'; $soname='libkokoro_hmx_conv_planes.so'
} }
    @{ Names=@('KokoroHmxConvPlanesLoop'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\kernels\Kokoro.HmxConvPlanes.ps1')
    # Plane stride for the simulator harness: 3 output tiles of ConvOutputChannels/32 blocks.
    $steps=@(New-KokoroHmxConvPlanesLoopSteps -InputChannels $ConvInputChannels -OutputChannels $ConvOutputChannels -Kernel $ConvKernel -Dilation $ConvDilation -WeightPlanes $ConvWeightPlanes -PlaneStride (3*($ConvOutputChannels/32)*2048))
    $symbol='kokoro_hmx_conv_planes_loop'; $soname='libkokoro_hmx_conv_planes_loop.so'
} }
    @{ Names=@('KokoroPlaneCombine'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.PlaneCombine.ps1')
    $steps=@(New-KokoroPlaneCombineSteps -Mode $CombineMode -Channels $ConvChannels -Groups $CombineGroups -PlaneStride (3*($ConvChannels/32)*2048))
    $symbol='kokoro_plane_combine'; $soname='libkokoro_plane_combine.so'
} }
    @{ Names=@('KokoroPlaneCombineLoop'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.PlaneCombine.ps1')
    $steps=@(New-KokoroPlaneCombineLoopSteps -Mode $CombineMode -Channels $ConvOutputChannels -PlaneStride (3*($ConvOutputChannels/32)*2048) -OutputTileSkip $CombineOutputTileSkip)
    $symbol='kokoro_plane_combine_loop'; $soname='libkokoro_plane_combine_loop.so'
} }
    @{ Names=@('KokoroAdaInMoments16Loop'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.AdaInMoments16.ps1')
    $steps=@(New-KokoroAdaInMoments16LoopSteps -Channels $ConvInputChannels)
    $symbol='kokoro_adain_moments16_loop'; $soname='libkokoro_adain_moments16_loop.so'
} }
    @{ Names=@('KokoroAdaInMoments16'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.AdaInMoments16.ps1')
    $steps=@(New-KokoroAdaInMoments16Steps -Channels $ConvChannels)
    $symbol='kokoro_adain_moments16'; $soname='libkokoro_adain_moments16.so'
} }
    @{ Names=@('KokoroAdaInAffineCoefficientsLoop'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.AdaInTurnsCoefficients.ps1')
    $steps=@(New-KokoroAdaInAffineCoefficientsLoopSteps -Channels $ConvInputChannels)
    $symbol='kokoro_adain_affine_coefficients_loop'; $soname='libkokoro_adain_affine_coefficients_loop.so'
} }
    @{ Names=@('KokoroDecoderPass'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.Decoder16.ps1')
    $steps=@(switch($DecoderPass){
        'PadRows16' { New-KokoroPadRows16Steps -Frames $DecoderFrames -Channels $ConvInputChannels -Halfword $DecoderHalfword }
        'LowWindow16' { New-KokoroLowWindow16Steps }
        'FrameDouble16' { New-KokoroFrameDouble16Steps -Channels $ConvInputChannels }
        'Pool2' { New-KokoroPool2Steps -Channels $ConvInputChannels }
        'StrideConv16' { New-KokoroStrideConv16Steps -Frames $DecoderFrames -Channels $ConvInputChannels -Channel $DecoderChannel }
        'ScaleConvert16' { New-KokoroScaleConvert16Steps -Channels $ConvInputChannels } })
    $symbol='kokoro_decoder_pass'; $soname='libkokoro_decoder_pass.so'
} }
    @{ Names=@('KokoroAdaInLeaky16'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.AdaInLeaky16.ps1')
    $steps=@(New-KokoroAdaInLeaky16Steps -Channels $ConvInputChannels -Output $LeakyOutput -Identity:$LeakyIdentity)
    $symbol='kokoro_adain_leaky16'; $soname='libkokoro_adain_leaky16.so'
} }
    @{ Names=@('KokoroAdaInTurnsCoefficients'); Build={
    . (Join-Path $script:HexagonToolsRoot '..' 'src' 'kernels' 'Kokoro.AdaInTurnsCoefficients.ps1')
    $steps=@(New-KokoroAdaInTurnsCoefficientsSteps -Channels $ConvChannels)
    $symbol='kokoro_adain_turns_coefficients'; $soname='libkokoro_adain_turns_coefficients.so'
} }
    @{ Names=@('KokoroHmxConvRun'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.HmxConvRun.ps1')
    $run=New-KokoroHmxConvRunSteps -Channels $ConvChannels -Kernel $ConvKernel -Dilation $ConvDilation -Tiles $ConvTiles
    $steps=@($run.Steps)
    $symbol='kokoro_hmx_conv_run_skel_handle_invoke'; $soname='libkokoro_hmx_conv_run_skel.so'
} }
    # The same conv under the phone runner (tools/Invoke-GeneratorTailProbe.ps1): its library name, its done word and the
    # VTCM base in telemetry, and runner-layout.json. Iterations, Shift and VtcmRequest move the conv relative to VTCM pages.
    @{ Names=@('KokoroHmxPagesRun'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\jobs\Kokoro.HmxConvRun.ps1')
    $run=New-KokoroHmxConvRunSteps -Channels $ConvChannels -Kernel $ConvKernel -Dilation $ConvDilation -Tiles $ConvTiles -RunnerTelemetry -Iterations $HmxIterations -Shift $HmxShift -VtcmRequest $HmxVtcmRequest
    $steps=@($run.Steps)
    $symbol='kokoro_generator_tail_skel_handle_invoke'; $soname='libkokoro_generator_tail_skel.so'
    $runner=[ordered]@{ Tiles=$run.Layout.Tiles; InputBytes=$run.Layout.ActBytes; OutputBytes=64+$run.Layout.OutputBytes; Samples=1; PcmOffset=64; Conv=$run.Layout }
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-layout.json') ([Text.Encoding]::UTF8.GetBytes(($runner | ConvertTo-Json -Depth 4))) -AllowOverwrite:$Force
} }
    @{ Names=@('Definition'); Build={
    if($null -eq $Definition -or $null -eq $Definition.Steps){throw 'Definition requires a kernel record with Steps.'}
    $steps=@($Definition.Steps)
    $symbol=$Definition.Symbol; $soname=$Definition.Soname
} }
    @{ Names=@('KokoroDmaCopy'); Build={
    . (Join-Path $script:HexagonToolsRoot '..\src\hexagon\PowerML.DmaCopy.ps1')
    $steps=@(New-PowerMLDmaCopySteps)
    $symbol='kokoro_dma_copy'; $soname='libkokoro_dma_copy.so'
} }
    @{ Names=@('Probe'); Build={
    $steps=@(New-HexagonProbeSteps)
    $symbol='kqnn_emit_skel_handle_invoke'; $soname='libkqnn_emit_skel.so'
} }
)
$script:KernelByName=@{}
foreach($record in $script:Kernels){
    foreach($name in $record.Names){
        if($script:KernelByName.ContainsKey($name)){throw "Duplicate kernel record: $name"}
        $script:KernelByName[$name]=$record
    }
}
function Invoke-HexagonEmission {
[CmdletBinding()]
param(
    [string] $OutputDirectory = (Join-Path $script:HexagonToolsRoot '..\build\hexagon-emission\emitted'),
    [string] $Kernel='Probe',
    # Definition: a kernel record with Steps, Symbol and Soname, built outside this script; no per-kernel branch needed here.
    [object] $Definition,
    # KokoroAlbertLinear16Run / KokoroAlbertLayerNorm16Run / KokoroAlbertGelu16Run / KokoroAlbertAttention16Run / KokoroAlbertEmbed16Run / KokoroAlbert16Run (src/jobs/Kokoro.Albert16Run.ps1); LayerNorm and GELU channels = AlbertInputChannels.
    [ValidateRange(32, 2048)][int] $AlbertInputChannels = 768,
    [ValidateRange(64, 2048)][int] $AlbertOutputChannels = 768,
    [ValidateRange(1, 512)][int] $AlbertTokens = 16,
    # KokoroAlbert16Run diagnosis: end after this operator (src/jobs/Kokoro.Albert16Run.ps1 -StopAfter).
    [string] $AlbertStopAfter = '',
    # KokoroAlbert16Run: key and value read the conv-input windows query wrote from the same stream (one conversion per repeat).
    [switch] $AlbertSharedWindows,
    [ValidateRange(2, 1048576)][int] $ResBlockFrames = 7801,
    [ValidateSet(3,7,11)][int] $ResBlockKernel = 3,
    [ValidateSet(128,256)][int] $IntegerChannels = 128,
    [ValidateRange(1, 64)][int] $ConvTiles = 8,
    [ValidateSet(128, 256)][int] $ConvChannels = 128,
    [ValidateSet(1, 3, 7, 11)][int] $ConvKernel = 3,
    # KokoroHmxPagesRun (src/jobs/Kokoro.HmxConvRun.ps1 -Iterations, -Shift, -VtcmRequest): conv tiles run (0: all),
    # regions placed above the granted VTCM base, and the VTCM bytes requested (0: what the layout needs).
    [ValidateRange(0, 64)][int] $HmxIterations = 0,
    [ValidateRange(0, 4194304)][long] $HmxShift = 0,
    [ValidateRange(0, 8388608)][long] $HmxVtcmRequest = 0,
    # KokoroHmxConvPlanesLoop: decoder shapes.
    [ValidateRange(32, 2048)][int] $ConvInputChannels = 1120,
    [ValidateRange(64, 2048)][int] $ConvOutputChannels = 1024,
    [ValidateSet('Windows','Tensor')][string] $LeakyOutput = 'Windows',
    [switch] $LeakyIdentity,
    # KokoroDecoderPass: one pass of src/kernels/Kokoro.Decoder16.ps1.
    [ValidateSet('PadRows16','LowWindow16','FrameDouble16','Pool2','StrideConv16','ScaleConvert16')][string] $DecoderPass = 'PadRows16',
    [ValidateRange(1, 1048576)][int] $DecoderFrames = 65,
    [ValidateSet(0, 0x8000)][int] $DecoderHalfword = 0x8000,
    [ValidateRange(0, 2047)][int] $DecoderChannel = 1088,
    [ValidateRange(0, 1048576)][long] $CombineOutputTileSkip = 0,
    [ValidateRange(-1, 4)][int] $DecoderStopAfterBlock = -1,
    [ValidateSet('Block','Shortcut','Conv1','Windows1','Pool','Coeff')][string] $DecoderDumpPoint = 'Block',
    # KokoroDecoder16Run: read the frame count at run time (DecoderFrames is the capacity).
    [switch] $DecoderRuntimeFrames,
    # KokoroDecoder16Run: delayed tensors (each convolution reads only rows at or before the row it writes; x at 20 ticks).
    [switch] $DecoderDelayed,
    # KokoroDecoder16Run with DecoderDelayed: one 32-frame span at a time through every layer (VTCM constant in length).
    [switch] $DecoderSpans,
    # KokoroDecoder16Run with DecoderDelayed and DecoderSpans: one 96-frame step of a stream, state in and out.
    [switch] $DecoderStream,
    # Residual generator stages: ResBlockFrames is capacity; live frames follow the input tensor.
    [switch] $GeneratorRuntimeFrames,
    # KokoroDecoder16Run AdaIN statistics: Accumulate, Export (records and coefficients after the output), Supplied (records
    # from the input) or Corrected (coefficient deltas from the input added to the accumulated coefficients).
    [ValidateSet('Accumulate','Export','Supplied','SuppliedExport','Corrected','Direct','Constants')][string] $DecoderMoments = 'Accumulate',
    [ValidateSet('Accumulate','Export','Constants')][string] $GeneratorMoments = 'Accumulate',
    # KokoroGenerator60x16Run: Layer (each stage over every tile, the reference), Backward (depth-first, backward
    # convolutions, resident weights) or Chunked (backward, streamed weights); see -Schedule in
    # src/jobs/Kokoro.Generator60x16Run.ps1.
    [ValidateSet('Layer','Backward','Chunked')][string] $GeneratorSchedule = 'Layer',
    # KokoroGenerator60x16Run: the section's front (ups and the source add) first; with GeneratorWhole both sections, ups.1
    # chained from the 256-channel mean, and the tail. GeneratorSuppliedSource reads each source insertion point's stream
    # from the input instead of computing noise_convs and noise_res.
    [switch] $GeneratorFront,
    [switch] $GeneratorWhole,
    [switch] $GeneratorSuppliedSource,
    # KokoroGenerator60x16Run with GeneratorWhole: the harmonic source, its STFT and both source branches on the DSP (-Source).
    [switch] $GeneratorSource,
    # KokoroGenerator60x16Run spans, diagnosis: end after this stage of the first span (-StopAfterSpanStage).
    [string] $GeneratorStopAfterSpanStage = '',
    # KokoroGenerator60x16Run: how HVX workers wait (-PoolWait Futex or Spin; default by schedule).
    [ValidateSet('','Futex','Spin')][string] $GeneratorPoolWait = '',
    # KokoroGenerator60x16Run depth-first with the source on the DSP: har tiles per source chunk (-SourceChunkTiles).
    [ValidateRange(16,4096)][int] $GeneratorSourceChunkTiles = 128,
    # KokoroGenerator60x16Run spans: 256-channel tiles per span (-SpanTiles).
    [ValidateRange(10,1280)][int] $GeneratorSpanTiles = 20,
    # KokoroGenerator60x16Run, KokoroDecoderGenerator16Run layer fronts: also export each add's upsampled input U (-ExportFrontTensors).
    [switch] $GeneratorExportFrontTensors,
    # KokoroGenerator60x16Run spans: sections whose supplied stream is the add's result (-SuppliedSectionInputs).
    [int[]] $GeneratorSuppliedSectionInputs = @(),
    # KokoroGenerator60x16Run backward schedule: 1 keeps one resident int8 weight plane per stage (the high bytes).
    [ValidateSet(1, 2)][int] $GeneratorWeightPlanes = 2,
    # KokoroGenerator60x16Run backward schedule: per-tile AdaIN from the controller contact (K = K_base + P_K * v, M likewise).
    [switch] $GeneratorControllerContact,
    # KokoroGenerator60x16Run: group the fill's vector instructions into packets.
    [switch] $GeneratorVectorPackets,
    # KokoroGenerator60x16Run Constants mode: K/M/S supplied finished (src/jobs/Kokoro.Generator60x16Run.ps1 -HostCoefficients).
    [switch] $GeneratorHostCoefficients,
    # KokoroGenerator60x16Run depth-first with computed sources: noise_res sections of these channel counts run resident
    # (src/jobs/Kokoro.Generator60x16Run.ps1 -ResidentSourceChannels).
    [int[]] $GeneratorResidentSourceChannels=@(),
    # KokoroGenerator60x16Run: chunked sections queue the next stage's weights behind the current stage's convolutions
    # (src/jobs/Kokoro.Generator60x16Run.ps1 -AsyncWeights).
    [switch] $GeneratorAsyncWeights,
    # KokoroGenerator60x16Run spans: the workspace tensors between span stages live in windows rebased to each span
    # (src/jobs/Kokoro.Generator60x16Run.ps1 -WorkspaceWindows).
    [switch] $GeneratorWorkspaceWindows,
    # KokoroGenerator60x16Run power lifecycle: records in call order and their context (src/jobs/Kokoro.HmxConvRun.ps1
    # -PowerVotes, -PowerContext); unset emits the default lifecycle.
    [string[]] $GeneratorPowerVotes,
    [ValidateSet('PerVote', 'Shared')][string] $GeneratorPowerContext = 'PerVote',
    # KokoroHarmonicSource16Run: generate the source noise on the DSP from a seed (input holds seed and scale) instead of
    # reading captured draws.
    [switch] $SourceSeededNoise,
    [ValidateSet(1, 3, 5)][int] $ConvDilation = 1,
    [ValidateSet(1,3)][int] $TemplateBranches = 1,
    [switch] $TemplateAddResidual,
    [switch] $TemplateStoreResidual,
    [switch] $TemplateUpsample,
    [switch] $TemplateConnectedMain,
    [switch] $TemplateProfile,
    [ValidateSet('Lock','Smoothstep')][string] $TemplateShape = 'Lock',
    [ValidateSet(0,128,256,512)][int] $TemplateInputChannels = 0,
    [ValidateRange(16,64)][int] $TemplateBlockFrames = 16,
    [ValidateRange(0,63)][int] $TemplateInitialFrameOffset = 0,
    [switch] $ConvOutputPlanes,
    [ValidateSet(1,2)][int] $ConvWeightPlanes = 1,
    [ValidateSet('Conv','Residual','Scale')][string] $CombineMode = 'Conv',
    [ValidateSet(2,3)][int] $CombineGroups = 2,
    [ValidateRange(0,3)][int] $ResidentCostProbePasses = 0,
    [switch] $ResidentCostProbeTurnsBody,
    [ValidateCount(8,8)][ValidateRange(0,1023)][int[]] $ResidentPmuEvents,
    [ValidateRange(1,4)][int] $ResidentHvxThreads = 4,
    [ValidateRange(1,64)][int] $ResidentBatchTiles = 22,
    [switch] $ResidentCompactOutput,
    [ValidateRange(-1,17)][int] $Stage16StopAfter = -1,
    [switch] $TailDumpLogits,
    [ValidateCount(1,3)][int[]] $Stage16Kernels = @(3,7,11),
    [ValidateSet(128,256)][int] $Stage16Channels = 128,
    [ValidateSet('Stage','Windows','Planes')][string] $Stage16DumpPoint = 'Stage',
    [ValidateRange(2, 2048)][int] $AdaInFrames = 64,
    [ValidateRange(1, 128)][int] $AdaInChannels = 128,
    [switch] $AdaInVectorConvolution,
    [ValidateRange(1, 512)][int] $LinearRows = 3,
    [ValidateRange(1, 4096)][int] $LinearInputChannels = 768,
    [ValidateRange(1, 4096)][int] $LinearOutputChannels = 512,
    [switch] $LinearVectorOutputTiles,
    [switch] $RegionBody,
    [string] $WeightManifest = (Join-Path $script:HexagonToolsRoot '..\build\emit\r0\r0_static.json'),
    [switch] $ProfileBreakdown,
    [switch] $BypassAdaInCoefficients,
    [switch] $BypassStatisticsAndCoefficients,
    [switch] $BypassHmxCompute,
    [switch] $ResidentPayloads,
    [switch] $ReferenceAssembly,
    [switch] $Force
)
if(-not $script:KernelByName.ContainsKey($Kernel)){throw "Unknown Hexagon kernel: $Kernel"}
$ErrorActionPreference = 'Stop'
$emissionClock = [Diagnostics.Stopwatch]::StartNew()
if ($RegionBody -and $Kernel -notin @('KokoroAlbertAttention3','KokoroAlbertAttentionOutput3')) {
    throw 'Region-body encoding is supported only for the ALBERT attention regions.'
}
$outputFullPath = [IO.Path]::GetFullPath($OutputDirectory)
$OutputDirectory = $outputFullPath
function Write-NewOrIdenticalFile {
    param([string] $Path, [byte[]] $Bytes, [switch] $AllowOverwrite)
    if ([IO.File]::Exists($Path)) {
        if (-not $AllowOverwrite -and [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Path))) -ne
            [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes))) { throw "Output exists with different bytes: $Path. Choose a new output directory." }
        [IO.File]::WriteAllBytes($Path,$Bytes)
    } else { [IO.File]::WriteAllBytes($Path,$Bytes) }
}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$setupSeconds = $emissionClock.Elapsed.TotalSeconds
$kernelRecord=$script:KernelByName[$Kernel]
. $kernelRecord.Build
if ($ResidentPayloads) {
    if (($Kernel -cne 'KokoroDecoderGenerator16Run' -and -not ($Kernel -ceq 'KokoroGeneratorTemplate1Run' -and $TemplateConnectedMain)) -or $ResidentPmuEvents) { throw 'Resident payload adapter requires the combined job or connected generator main without PMU telemetry.' }
    . (Join-Path $script:HexagonToolsRoot '../src/jobs/PowerML.ResidentPayload.ps1')
    $steps=@(Add-PowerMLResidentPayloadEntry -Steps $steps -Layout $run.Layout)
    $run.Layout | Add-Member -NotePropertyName ResidentPayloads -NotePropertyValue $true -Force
}
if ($RegionBody) {
    # Close external control flow solely for independent encoding verification.
    # This has no RPC admission/open entry and must never be deployed as a worker.
    $steps+=@(@{Op='imm';d=0;i=0},@{Op='return'},@{Op='label';Name='encoding_domain'},@{Op='imm';d=0;i=33},@{Op='return'})
    $symbol+='_encoding_only'; $soname=$soname.Replace('_skel.so','_region_encoding_only.so')
}
$stepSeconds = $emissionClock.Elapsed.TotalSeconds - $setupSeconds
$stageClock = [Diagnostics.Stopwatch]::StartNew()
$typedSteps = $steps[0] -is [HexagonStep] ? [HexagonStep[]]$steps : [HexagonStep]::FromTables($script:Hexagon,$steps)
$conversionSeconds = $stageClock.Elapsed.TotalSeconds
$stageClock.Restart()
$library=[HexagonLibrary]::Create($script:Hexagon,[HexagonTarget]::V73(),$soname,$symbol,$typedSteps)
$librarySeconds = $stageClock.Elapsed.TotalSeconds
if($Kernel -notin 'KokoroHarmonicSource16Run','KokoroDecoder16Run','KokoroGeneratorWholeSource16Run','KokoroDecoderGenerator16Run' -and $Kernel -in 'KokoroAlbertLinear16Run','KokoroAlbertLayerNorm16Run','KokoroAlbertGelu16Run','KokoroAlbertAttention16Run','KokoroAlbertEmbed16Run','KokoroAlbert16Run','KokoroDecoder16Run','KokoroDecoderGenerator16Run','KokoroResBlockRun','KokoroGenerator60xRun','KokoroGenerator60xResidentRun','KokoroGenerator60x16Run','KokoroGeneratorTailRun','KokoroGeneratorTail16Run','KokoroGeneratorStage16TailRun','KokoroResBlock16Run','KokoroGeneratorFrontStageTailRun','KokoroGeneratorFront10x16Run','KokoroGeneratorWhole16Run','KokoroHarmonicStft16Run','KokoroHarmonicSource16Run','KokoroGeneratorWholeSource16Run') {
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'runner-link.json') ([Text.Encoding]::UTF8.GetBytes((@{Entry=$library.Entry;Got=$library.GotSlots} | ConvertTo-Json -Depth 4))) -AllowOverwrite:$Force
}
$path=Join-Path $OutputDirectory $soname
Write-NewOrIdenticalFile $path $library.Bytes -AllowOverwrite:$Force
$stageClock.Restart()
if ($ReferenceAssembly) {
    # GOT calls use the places from the library's own layout.
    $pcAt=[long]$library.Entry
    for ($stepIndex=0; $stepIndex -lt $steps.Count; $stepIndex++) {
        $step=$steps[$stepIndex]
        if($step.Op -eq 'got-call') { $step.Delta=[long]$library.GotSlots[$step.Import]-$pcAt }
        $pcAt=$library.Entry+$library.Layout.At[$stepIndex+1]
    }
    $asm=@('.text','.p2align 2',".global $symbol",".type $symbol,@function","${symbol}:")
    # Steps marked Pack join the next step's packet.
    $packet=[Collections.Generic.List[string]]::new()
    $packetSuffix=''
    foreach($step in $steps){
        $text=ConvertTo-HexagonAssembly $step
        if(-not ($step.ContainsKey('Pack') -and $step.Pack) -and -not $packet.Count){ $asm+=$text; continue }
        $packet.Add($text.Substring(2,$text.Length-4))
        if($step.Pack -eq 2){ $packetSuffix=':endloop0' }
        if(-not ($step.ContainsKey('Pack') -and $step.Pack)){ $asm+="{`n`t$($packet -join "`n`t")`n}$packetSuffix"; $packet.Clear(); $packetSuffix='' }
    }
    Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'probe-reference.s') ([Text.Encoding]::UTF8.GetBytes(($asm -join "`n")+"`n")) -AllowOverwrite:$Force
}
$referenceSeconds = $stageClock.Elapsed.TotalSeconds
$stageClock.Restart()
$codeStart=[int]$library.Entry
$codeLength=[int]$library.CodeBytes
$code=[byte[]]::new($codeLength); [Array]::Copy($library.Bytes,$codeStart,$code,0,$codeLength)
Write-NewOrIdenticalFile (Join-Path $OutputDirectory 'emitted-code.bin') $code -AllowOverwrite:$Force
$artifactHash=(Get-FileHash $path).Hash
$emissionResult=[pscustomobject]@{PSTypeName='Kokoro.Hexagon.Emission';Kernel=$Kernel;Path=$path;Directory=$OutputDirectory;
    PscCommit=$script:Psc.Commit;PscSHA256=$script:Psc.SHA256;
    Bytes=$library.Bytes.Length;CodeBytes=$codeLength;SHA256=$artifactHash;LibrarySHA256=$artifactHash;
    Imports=$library.Layout.Imports.Count;Relocations=0;RegionBodyEncodingOnly=[bool]$RegionBody;
    Timings=[pscustomobject]@{SetupSeconds=$setupSeconds;StepsSeconds=$stepSeconds;ConversionSeconds=$conversionSeconds;
        LibrarySeconds=$librarySeconds;
        ReferenceSeconds=$referenceSeconds;CodeSeconds=$stageClock.Elapsed.TotalSeconds;TotalSeconds=$emissionClock.Elapsed.TotalSeconds}}
if (($Kernel -ceq 'KokoroGenerator60x16Run' -and ($GeneratorSchedule -ne 'Layer' -or $GeneratorMoments -ne 'Accumulate')) -or
    $Kernel -cin 'KokoroGeneratorTemplate1Run','KokoroHarmonicSource16Run','KokoroDecoder16Run','KokoroGeneratorWholeSource16Run','KokoroDecoderGenerator16Run') {
    $emissionResult | Add-Member -NotePropertyMembers @{
        Layout=$run.Layout;Steps=$steps;Link=[pscustomobject]@{Entry=$library.Entry;Got=$library.GotSlots}
        Buffers=[pscustomobject]@{Library=$library.Bytes;Code=$code}
    }
}
$emissionResult
}


function Get-HexagonEmissionParameters {
    # The compatibility entrypoint binds the owning function's parameters without copying their declarations.
    $dictionary=[Management.Automation.RuntimeDefinedParameterDictionary]::new()
    $metadata=(Get-Command Invoke-HexagonEmission).Parameters
    foreach($name in $metadata.Keys){
        if([Management.Automation.PSCmdlet]::CommonParameters.Contains($name)){continue}
        $attributes=[Collections.ObjectModel.Collection[Attribute]]::new()
        foreach($attribute in $metadata[$name].Attributes){$attributes.Add($attribute)}
        if($name -ceq 'Kernel'){
            $attributes.Add([Management.Automation.ValidateSetAttribute]::new([string[]]@($script:KernelByName.Keys)))
        }
        $dictionary.Add($name,[Management.Automation.RuntimeDefinedParameter]::new($name,$metadata[$name].ParameterType,$attributes))
    }
    $dictionary
}

function Test-HexagonEmissionEquivalence {
    # Fresh processes isolate each encoder load. A new directory prevents stale libraries from passing the gate.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$OutputDirectory,
        # Emission processes running at once; each kernel still gets its own process.
        [ValidateRange(1,256)][int]$Throttle=[Environment]::ProcessorCount
    )
    $baseline=@(Import-Csv -LiteralPath $BaselinePath)
    $expectedNames=@($script:KernelByName.Keys | Where-Object {$_ -cne 'Definition'})
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($row in $baseline){
        if(-not $seen.Add($row.Recipe) -or $row.Recipe -cnotin $expectedNames){
            throw "Duplicate or unknown baseline kernel: $($row.Recipe)"
        }
        if($row.Status -cnotin 'Emits','Fails' -or
            ($row.Status -ceq 'Emits' -and $row.EmitterSHA256 -cnotmatch '^[0-9A-F]{64}$') -or
            ($row.Status -ceq 'Fails' -and $row.EmitterSHA256)){
            throw "Invalid emission baseline: $($row.Recipe)"
        }
    }
    if($seen.Count -ne $expectedNames.Count){throw 'Emission baseline must cover every named kernel except Definition.'}
    $output=[IO.Path]::GetFullPath($OutputDirectory)
    if(Test-Path -LiteralPath $output){throw 'Emission equivalence requires a new output directory.'}
    [void][IO.Directory]::CreateDirectory($output)
    $results=[Collections.Generic.List[object]]::new()
    $pwsh=Join-Path $PSHOME $(if($IsWindows){'pwsh.exe'}else{'pwsh'})
    # Start up to $Throttle emission processes; each finished one is recorded as it exits, then the results are
    # written in baseline order. The first runs alone: it fills the lowered-encoder cache the others load, which
    # concurrent first writers would race to save.
    $exitCodes=@{}; $seconds=@{}; $running=[Collections.Generic.List[object]]::new(); $next=0
    while($next -lt $baseline.Count -or $running.Count){
        while($next -lt $baseline.Count -and $running.Count -lt $(if($exitCodes.Count){$Throttle}else{1})){
            $row=$baseline[$next]; $next++
            $start=[Diagnostics.ProcessStartInfo]::new()
            $start.FileName=$pwsh
            $start.UseShellExecute=$false
            $start.CreateNoWindow=$true
            $start.RedirectStandardOutput=$true
            $start.RedirectStandardError=$true
            foreach($argument in @('-NoProfile','-File',(Join-Path $script:HexagonToolsRoot 'Emit-HexagonProbe.ps1'),
                '-Kernel',$row.Recipe,'-OutputDirectory',(Join-Path $output $row.Recipe),'-Force')){
                $start.ArgumentList.Add($argument)
            }
            $process=[Diagnostics.Process]::new(); $process.StartInfo=$start
            if(-not $process.Start()){$process.Dispose(); throw "Cannot start emission for $($row.Recipe)"}
            $running.Add([pscustomobject]@{Recipe=$row.Recipe;Process=$process;Stdout=$process.StandardOutput.ReadToEndAsync();Stderr=$process.StandardError.ReadToEndAsync();Exit=$process.WaitForExitAsync();Clock=[Diagnostics.Stopwatch]::StartNew()})
        }
        $finished=[Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($running.Exit))
        $done=$running[$finished]; $running.RemoveAt($finished)
        try{
            $exitCodes[$done.Recipe]=$done.Process.ExitCode; $seconds[$done.Recipe]=[math]::Round($done.Clock.Elapsed.TotalSeconds,1)
            [IO.File]::WriteAllText((Join-Path $output ($done.Recipe+'.stdout.txt')),$done.Stdout.GetAwaiter().GetResult())
            [IO.File]::WriteAllText((Join-Path $output ($done.Recipe+'.stderr.txt')),$done.Stderr.GetAwaiter().GetResult())
        }
        finally{$done.Process.Dispose()}
        Write-Progress -Activity 'Hexagon emission equivalence' -Status "$($exitCodes.Count)/$($baseline.Count): $($done.Recipe)" -PercentComplete (100*$exitCodes.Count/$baseline.Count)
    }
    foreach($row in $baseline){
        $directory=Join-Path $output $row.Recipe
        $exitCode=$exitCodes[$row.Recipe]
        $libraries=@(Get-ChildItem -LiteralPath $directory -Filter *.so -File -ErrorAction SilentlyContinue)
        $hash=if($libraries.Count -eq 1){(Get-FileHash -LiteralPath $libraries[0].FullName).Hash}else{''}
        $status=if($exitCode -ne 0 -or $libraries.Count -ne 1){'Fails'}
            elseif($hash -ceq $row.EmitterSHA256){'Identical'}else{'Differs'}
        $passed=if($row.Status -ceq 'Emits'){$status -ceq 'Identical'}else{$status -ceq 'Fails' -and -not $libraries.Count}
        $result=[pscustomobject]@{Recipe=$row.Recipe;Baseline=$row.Status;Now=$status;Passed=$passed;SHA256=$hash;ExitCode=$exitCode;Seconds=$seconds[$row.Recipe]}
        $results.Add($result)
        $result | Export-Csv -LiteralPath (Join-Path $output 'emitter-compare.csv') -Append
    }
    Write-Progress -Activity 'Hexagon emission equivalence' -Completed
    $failures=@($results | Where-Object {-not $_.Passed})
    if($failures.Count){throw ('Emission equivalence failed: '+($failures.Recipe -join ', '))}
    $results
}

if ($MyInvocation.InvocationName -eq '.') { return }

switch ($Command) {
    'Instructions' {
        $script:Hexagon.All | ForEach-Object { [pscustomobject]@{ Op = $_.Name; Rule = $_.Rule; Bytes = $_.Bytes; Asm = $_.Text; Source = $_.Source } }
    }
    'Kernels' {
        foreach($name in @($script:KernelByName.Keys | Sort-Object)) {
            [pscustomobject]@{Name=$name;Variants=@($script:KernelByName[$name].Names)}
        }
    }
    'Emit' { Invoke-HexagonEmission @Parameters }
    'EmissionParameters' { Get-HexagonEmissionParameters }
    'VerifyEmission' { Test-HexagonEmissionEquivalence @Parameters }
    default { "Hexagon V73 instructions: $($script:Hexagon.All.Count). Commands: Instructions Kernels Emit VerifyEmission" }
}
