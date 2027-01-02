#requires -Version 7.7
<# Host-only checks of indexed weight identity and independent digest arithmetic. #>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.ScaleReference.ps1')

function Assert-ScaleReference([string] $Name, [bool] $Condition) {
    if (!$Condition) { throw "FAIL $Name" }
    "PASS $Name"
}

function Get-DenseScaleOutput([byte[]] $inputBytes, [int] $batchNumber) {
    [byte[]] $output = [byte[]]::new(8256)
    [int] $start = $batchNumber * 16384
    for ([int] $row = 0; $row -lt 32; $row++) {
        for ([int] $o = 0; $o -lt 128; $o++) {
            [int] $sum = 0
            for ([int] $block = 0; $block -lt 4; $block++) {
                [int] $panel = ($o -shr 6) * 4 + $block
                [int] $at = $start + $panel * 2048 + (($o -shr 5) -band 1) * 1024 +
                    128 * ($row -shr 2) + 4 * ($o -band 31) + ($row -band 3)
                $sum += $inputBytes[$at]
            }
            [int] $outAt = 64 + ($o -shr 5) * 2048 + ($row -shr 1) * 128 + ($o -band 31) * 4 + ($row -band 1) * 2 + 1
            $output[$outAt] = [byte]$sum
        }
    }
    return ,$output
}

foreach ($bank in 0,1,2,3) {
    $reference = New-BankSwitchScaleReference $bank
    foreach ($chunkIndex in 0,1,6486,65537,1048576) {
        [byte[]] $chunk = New-BankSwitchScaleChunk $reference $chunkIndex
        # Column zero encodes the half's full index, with bank identity in row 31.
        for ([int] $half = 0; $half -lt 1024; $half++) {
            [long] $decoded = 0
            for ([int] $row = 0; $row -lt 31; $row++) {
                [int] $at = $half * 1024 + 128 * ($row -shr 2) + ($row -band 3)
                [int] $base = (3 * $bank + 2 * $row + ($row -shr 2)) % 7
                [int] $actualByte = $chunk[$at] - 1
                if ($actualByte -eq (($base + 4) % 7)) { $decoded = $decoded -bor (1L -shl $row) }
                elseif ($actualByte -ne $base) { throw "Invalid encoded weight bank=$bank chunk=$chunkIndex half=$half row=$row" }
            }
            [int] $last = $half * 1024 + 128 * (31 -shr 2) + (31 -band 3)
            [int] $lastValue = 1 + ((3 * $bank + 62 + (31 -shr 2)) % 7)
            if ($chunk[$last] -ne $lastValue -or $decoded -ne ([long]$chunkIndex * 1024 + $half)) {
                throw "Index or bank mismatch bank=$bank chunk=$chunkIndex half=$half"
            }
        }
        Assert-ScaleReference "unique identities bank=$bank chunk=$chunkIndex" $true
        foreach ($batch in 0,1,63) {
            [byte[]] $output = Get-DenseScaleOutput $chunk $batch
            $actual = Get-BankSwitchOutputDigest $output
            $expected = Get-BankSwitchScaleDigest $reference ([long]$chunkIndex * 64 + $batch)
            Assert-ScaleReference "dense digest bank=$bank chunk=$chunkIndex batch=$batch" (
                $actual.Sum1 -eq $expected.Sum1 -and $actual.Sum2 -eq $expected.Sum2)
            if ($batch -eq 0) {
                $output[65] = $output[65] -bxor 1
                $corrupt = Get-BankSwitchOutputDigest $output
                Assert-ScaleReference "single output corruption bank=$bank chunk=$chunkIndex" ($corrupt.Sum1 -ne $expected.Sum1)
                $output[64] = 1
                $lowCorrupt = Get-BankSwitchOutputDigest $output
                Assert-ScaleReference "unused-byte corruption bank=$bank chunk=$chunkIndex" ($lowCorrupt.Sum1 -ne $corrupt.Sum1)
                # A changed weight in the first selected input block changes the digest.
                $chunk[0] = $chunk[0] + 1
                [byte[]] $changed = Get-DenseScaleOutput $chunk 0
                $weightDigest = Get-BankSwitchOutputDigest $changed
                Assert-ScaleReference "weight corruption bank=$bank chunk=$chunkIndex" ($weightDigest.Sum1 -ne $expected.Sum1)
                $chunk[0] = $chunk[0] - 1
            }
        }
    }
}
'Evidence=host scalar layout and digest only; HMX=False; device=False'
