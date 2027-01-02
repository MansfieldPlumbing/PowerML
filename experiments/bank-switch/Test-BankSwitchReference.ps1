#requires -Version 7.7
<#
Host-only verification of the synthetic HMX panel layout and scalar oracle.
The simulated output below is calculated from packed weights, not by HMX.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.Reference.ps1')

function Assert-BankReference([string] $Name, [bool] $Condition) {
    if (!$Condition) { throw "FAIL $Name" }
    "PASS $Name"
}

# These constants are small hand-derived cases. For bank 0, row 0, column 0,
# the four even tiles give 1 each and the four odd tiles give 5 each.
Assert-BankReference 'first output half' ((Get-BankSwitchExpected 0 0 0 0) -eq 4)
Assert-BankReference 'second output half' ((Get-BankSwitchExpected 0 0 0 32) -eq 20)
Assert-BankReference 'second group first half' ((Get-BankSwitchExpected 0 0 0 64) -eq 4)
Assert-BankReference 'second group second half' ((Get-BankSwitchExpected 0 0 0 96) -eq 20)
Assert-BankReference 'bank one first half' ((Get-BankSwitchExpected 1 0 0 0) -eq 16)
Assert-BankReference 'bank one second half' ((Get-BankSwitchExpected 1 0 0 32) -eq 4)
Assert-BankReference 'row-dependent tile bit' ((Get-BankSwitchExpected 0 0 1 0) -eq 20)
Assert-BankReference 'last output and row' ((Get-BankSwitchExpected 0 0 31 127) -eq 8)

function Test-BankReferenceBatch([int] $bank, [long] $batch, [int] $block) {
        [byte[]] $weights = [byte[]]::new(16384)
        Set-BankSwitchWeights -Destination $weights -Bank $bank -ByteOffset ($batch * 16384L)
        [byte[]] $activation = New-BankSwitchActivation -InputBlock $block
        [byte[]] $output = [byte[]]::new(8256)
        # Dense dot product over the 128 input channels. Read the canonical
        # packed location for each logical weight, as in Kokoro's packer.
        for ([int] $row = 0; $row -lt 32; $row++) {
            for ([int] $o = 0; $o -lt 128; $o++) {
                [int] $sum = 0
                for ([int] $ic = 0; $ic -lt 128; $ic++) {
                    [int] $xAt = 8192 + ($ic -shr 5) * 2048 + ($row -shr 1) * 128 + ($ic -band 31) * 4 + ($row -band 1) * 2 + 1
                    [int] $x = $activation[$xAt]
                    [int] $at = ((($o -shr 6) * 4 + ($ic -shr 5)) * 2048) + 1024 * (($o -shr 5) -band 1) +
                        128 * (($ic -band 31) -shr 2) + 4 * ($o -band 31) + ($ic -band 3)
                    $sum += $x * [int]$weights[$at]
                }
                [int] $outAt = 64 + ($o -shr 5) * 2048 + ($row -shr 1) * 128 + ($o -band 31) * 4 + ($row -band 1) * 2 + 1
                $output[$outAt] = [byte]$sum
            }
        }
        Assert-BankReference "dense bank=$bank batch=$batch block=$block" ((Test-BankSwitchOutput $output $bank $batch $block) -eq 0)
        # Corrupt one output in the second half of the last group.
        [int] $last = 64 + 3 * 2048 + 15 * 128 + 31 * 4 + 3
        $output[$last] = 0
        Assert-BankReference "output corruption bank=$bank batch=$batch block=$block" ((Test-BankSwitchOutput $output $bank $batch $block) -eq 1)
}

foreach ($bank in 0,1,3) {
    foreach ($batch in 0L,1L,262144L) { Test-BankReferenceBatch $bank $batch -1 }
}
foreach ($block in 0,1,2,3) { Test-BankReferenceBatch 2 1L $block }
'Evidence=host scalar reference only; HMX=False; device mapping=False'
