#requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Checkout,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [switch]$ResidentPayloads,
    [switch]$ProfileTiming,
    [switch]$ValidPcmSpans,
    [switch]$DocumentStream,
    # The default is the rounded generator with every option below on. -FullPrecision is the reference; naming any of the
    # options builds only those. New-KokoroGenerator60x16RunSteps describes them. All but the first need -RoundedKernels.
    [switch]$FullPrecision,
    [switch]$RoundedKernels,
    [switch]$Brigade,
    [switch]$OnePass,
    # Also needs folded tables. New-ManagedGeneratorAssembly.ps1 and Invoke-GeneratorTailProbe.ps1 fold the fixture's own from
    # the folded-tables.json written here.
    [switch]$FoldGroups,
    # Needs -OnePass.
    [switch]$TallBlocks,
    # Uses PSC's scheduler (src/hexagon/PowerML.Psc.ps1).
    [switch]$ContinuousFill,
    # Use it with -SpinLimitMs.
    [switch]$MatrixThread,
    # Give up a lockstep wait after this long, instead of never (0). The default build has 1000.
    [ValidateRange(0,60000)][int]$SpinLimitMs = 0
)
$ErrorActionPreference = 'Stop'
if ($DocumentStream -and (!$ResidentPayloads -or !$ValidPcmSpans)) { throw 'Document stream requires resident payloads and valid PCM spans.' }
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Choose a new emission directory.' }
$destination = (New-Item -ItemType Directory -Path $OutputDirectory).FullName
. (Join-Path $Checkout 'Invoke-HexagonDevelopment.ps1')
. (Join-Path $Checkout 'src/jobs/Kokoro.Generator60x16Run.ps1')
$options = @{
    Frames = 56521
    BatchTiles = 4
    HvxThreads = 4
    AdaInMode = 'Constants'
    Tail = $true
    Front = $true
    Whole = $true
    Source = $true
    Schedule = 'Backward'
    SpanTiles = 120
    SeededNoise = $true
    WeightPlanes = 1
    ResidentSourceChannels = @(128,256)
    AsyncWeights = $true
    HostCoefficients = $true
    VectorPackets = $true
    PowerVotes = @('HvxPower','CoreMax','HmxPower')
}
if ($FullPrecision) { $options.FullPrecision = $true }
if ($Brigade) { $options.Brigade = $true }
if ($OnePass) { $options.OnePass = $true }
if ($FoldGroups) { $options.FoldGroups = $true }
if ($TallBlocks) { $options.TallBlocks = $true }
if ($ContinuousFill) { $options.ContinuousFill = $true }
if ($RoundedKernels) { $options.RoundedKernels = $true }
if ($MatrixThread) { $options.MatrixThread = $true }
if ($PSBoundParameters.ContainsKey('SpinLimitMs')) { $options.SpinLimitMs = $SpinLimitMs }
if ($ValidPcmSpans) { $options.ValidPcmSpans = $true }
if ($DocumentStream) { $options.DocumentStream = $true }
if ($ProfileTiming) { $options.PmuEvents = @(0,0,0,0,0,0,0,0) }
$job = New-KokoroGenerator60x16RunSteps @options
$steps = $job.Steps
if ($ResidentPayloads) {
    . (Join-Path $Checkout 'src/jobs/PowerML.ResidentPayload.ps1')
    $steps = Add-PowerMLResidentPayloadEntry -Steps $steps -Layout $job.Layout -DocumentStream:$DocumentStream
}
$definition = @{
    Steps = $steps
    Symbol = 'kokoro_generator_tail_skel_handle_invoke'
    Soname = 'libkokoro_generator_tail_skel.so'
}
$null = Invoke-HexagonEmission -Kernel Definition -Definition $definition -OutputDirectory $destination
$layout = [pscustomobject]$job.Layout | Select-Object PcmOffset,Tiles,OutputBytes,Samples,InputBytes,@{Name='Speech';Expression={'True'}},@{Name='Runs';Expression={9}}
if ($ResidentPayloads) { $layout | Add-Member -NotePropertyName ResidentPayloads -NotePropertyValue $true }
if ($ValidPcmSpans) { $layout | Add-Member -NotePropertyName ValidPcmOffset -NotePropertyValue $job.Layout.ValidPcmOffset }
if ($DocumentStream) {
    $layout | Add-Member -NotePropertyName DocumentStream -NotePropertyValue $true
    foreach ($key in 'StreamSlotBytes','StreamTablesOffset','StreamPcmOffset') {
        $layout | Add-Member -NotePropertyName $key -NotePropertyValue $job.Layout[$key]
    }
}
$layout | ConvertTo-Json | Set-Content (Join-Path $destination 'runner-layout.json')
if ($job.Layout.FoldedTables) { $job.Layout.FoldedTables | ConvertTo-Json | Set-Content (Join-Path $destination 'folded-tables.json') }
if ($ProfileTiming) {
    $job.Layout.PmuProfile | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $destination 'profile-layout.json')
}
Get-FileHash (Join-Path $destination $definition.Soname)
