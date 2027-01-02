#requires -Version 7.7
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.ScaleReference.ps1')
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$stream = [IO.File]::Create((Join-Path $OutputDirectory 'reference.bin'))
$writer = [IO.BinaryWriter]::new($stream)
try {
    foreach ($bank in 0..3) {
        $reference = New-BankSwitchScaleReference -Bank $bank
        foreach ($batch in 0..63) {
            $writer.Write([uint32]$reference.Sum1[$batch]); $writer.Write([uint32]$reference.Sum2[$batch])
        }
    }
    # Full first output crouton for each bank. The low byte of each halfword
    # is predicted to be zero by the scalar reference.
    foreach ($bank in 0..3) {
        $crouton = [byte[]]::new(2048)
        for ($row=0; $row -lt 32; $row++) {
            for ($column=0; $column -lt 32; $column++) {
                $at = 128*($row -shr 1) + 4*$column + 2*($row -band 1) + 1
                $crouton[$at] = [byte](Get-BankSwitchExpected -Bank $bank -Batch 0 -Row $row -OutputChannel $column)
            }
        }
        $writer.Write($crouton)
    }
} finally { $writer.Dispose(); $stream.Dispose() }
