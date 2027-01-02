#requires -Version 7.7
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.ScaleReference.ps1')
# Independent mutable activation states for the shared-weight demonstration.
$stream = [IO.File]::Create((Join-Path $OutputDirectory 'state-reference.bin'))
$writer = [IO.BinaryWriter]::new($stream)
try {
    foreach ($inputBlock in 0..2) {
        foreach ($batch in 0..63) {
            $sum1 = 0L; $sum2 = 0L
            for ($group=0; $group -lt 4; $group++) {
                for ($pair=0; $pair -lt 16; $pair++) {
                    for ($column=0; $column -lt 32; $column++) {
                        $outputChannel = 32*$group+$column
                        $even = Get-BankSwitchExpected -Bank 0 -Batch $batch -Row (2*$pair) -OutputChannel $outputChannel -InputBlock $inputBlock
                        $odd = Get-BankSwitchExpected -Bank 0 -Batch $batch -Row (2*$pair+1) -OutputChannel $outputChannel -InputBlock $inputBlock
                        $word = ([long]$even -shl 8) -bor ([long]$odd -shl 24)
                        $sum1 = ($sum1+$word) -band 0xFFFFFFFFL
                        $sum2 = ($sum2+$sum1) -band 0xFFFFFFFFL
                    }
                }
            }
            $writer.Write([uint32]$sum1); $writer.Write([uint32]$sum2)
        }
        $crouton = [byte[]]::new(2048)
        for ($row=0; $row -lt 32; $row++) {
            for ($column=0; $column -lt 32; $column++) {
                $at = 128*($row -shr 1) + 4*$column + 2*($row -band 1) + 1
                $crouton[$at] = [byte](Get-BankSwitchExpected -Bank 0 -Batch 0 -Row $row -OutputChannel $column -InputBlock $inputBlock)
            }
        }
        $writer.Write($crouton)
    }
} finally { $writer.Dispose(); $stream.Dispose() }
