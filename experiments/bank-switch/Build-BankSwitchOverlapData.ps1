#requires -Version 7.7
# Generate deterministic input and a scalar, independently calculated full-output oracle.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BankSwitch.Reference.ps1')
[void][IO.Directory]::CreateDirectory($OutputDirectory)
foreach ($bank in 0,1) {
    # A 1 MiB weight template contains 64 distinct 16 KiB panels. The device
    # repeats this template in its independently allocated 256 MiB window.
    $weights = [byte[]]::new(1048576)
    Set-BankSwitchWeights -Destination $weights -Bank $bank -ByteOffset 0
    [IO.File]::WriteAllBytes((Join-Path $OutputDirectory "overlap-weights-$bank.bin"),$weights)
    $expected = [byte[]]::new(524288)
    for ($batch=0; $batch -lt 64; $batch++) {
        for ($row=0; $row -lt 32; $row++) {
            for ($channel=0; $channel -lt 128; $channel++) {
                $at = 8192*$batch + ($channel -shr 5)*2048 + ($row -shr 1)*128 + ($channel -band 31)*4 + ($row -band 1)*2 + 1
                $expected[$at] = [byte](Get-BankSwitchExpected -Bank $bank -Batch $batch -Row $row -OutputChannel $channel)
            }
        }
    }
    [IO.File]::WriteAllBytes((Join-Path $OutputDirectory "overlap-expected-$bank.bin"),$expected)
}
