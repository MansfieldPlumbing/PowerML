#requires -Version 7.7
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.Mapper.ps1')
. (Join-Path $PSScriptRoot 'BankSwitch.ScaleReference.ps1')
. (Join-Path $PSScriptRoot 'BankSwitch.WindowData.ps1')
foreach ($bank in 0..3) {
    $reference = New-BankSwitchScaleReference -Bank $bank
    $scratch = [byte[]]::new(1048576)
    foreach ($chunk in 0,1,6486,65537,1048576) {
        Set-BankSwitchWindowChunk -Scratch $scratch -Template $reference.Template -Bank $bank -Chunk $chunk
        $expected = New-BankSwitchScaleChunk -Reference $reference -ChunkIndex $chunk
        if (![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($scratch,$expected)) {
            throw "Window data mismatch bank=$bank chunk=$chunk."
        }
    }
    "PASS writer and reference bank=$bank"
}
# Exercise both host transfer legs, including a final partial staging segment.
$sourceData = [byte[]](0..30)
$copiedData = [byte[]]::new($sourceData.Length)
$stageData = [byte[]]::new(7)
$sourceMemory = [Runtime.InteropServices.Marshal]::AllocHGlobal($sourceData.Length)
$targetMemory = [Runtime.InteropServices.Marshal]::AllocHGlobal($sourceData.Length)
try {
    [Runtime.InteropServices.Marshal]::Copy($sourceData,0,$sourceMemory,$sourceData.Length)
    Copy-BankSwitchWindow -sourcePointer $sourceMemory -destinationPointer $targetMemory -copyLength $sourceData.Length -stagingBytes $stageData
    [Runtime.InteropServices.Marshal]::Copy($targetMemory,$copiedData,0,$copiedData.Length)
    if (![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($sourceData,$copiedData)) { throw 'Host staging copy mismatch.' }
    'PASS host staging copy with partial segment'
} finally {
    [Runtime.InteropServices.Marshal]::FreeHGlobal($targetMemory)
    [Runtime.InteropServices.Marshal]::FreeHGlobal($sourceMemory)
}
'Evidence=host only; HMX=False; device=False'
