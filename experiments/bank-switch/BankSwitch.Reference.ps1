#requires -Version 7.7
<#
Test-only data and reference arithmetic for the 128-channel pointwise HMX probe.
The native kernel uses Kokoro.HmxConv.ps1 with K=1, one 32-row output tile,
raw u8 activations and signed i8 weights, zero bias and scale 0x6000.
These functions generate/check host data. They do not execute HMX.
#>

function Set-BankSwitchWeights {
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]] $Destination,
          [Parameter(Mandatory)][ValidateRange(0,255)][int] $Bank,
          [Parameter(Mandatory)][long] $ByteOffset)
    if ($ByteOffset -lt 0 -or ($ByteOffset % 2048) -ne 0 -or ($Destination.Length % 2048) -ne 0 -or
        $ByteOffset -gt [long]::MaxValue - $Destination.Length -or
        (($ByteOffset + $Destination.Length) / 1024) -gt 4294967296L) {
        throw 'Weight range must be aligned to 2048 bytes and fit the 32-bit tile index.'
    }
    for ([int] $panel = 0; $panel -lt $Destination.Length / 2048; $panel++) {
        for ([int] $half = 0; $half -lt 2; $half++) {
            [long] $tile = (($ByteOffset / 2048) + $panel) * 2 + $half
            for ([int] $row = 0; $row -lt 32; $row++) {
                for ([int] $column = 0; $column -lt 32; $column++) {
                    [int] $at = $panel * 2048 + $half * 1024 + 128 * ($row -shr 2) + 4 * $column + ($row -band 3)
                    [int] $bit = ($tile -shr (($row + 3 * $column) -band 31)) -band 1
                    $Destination[$at] = [byte](1 + ((3 * $Bank + 4 * $bit + 2 * $row + 3 * $column + ($row -shr 2)) % 7))
                }
            }
        }
    }
}

function New-BankSwitchActivation {
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([ValidateRange(-1,3)][int] $InputBlock = -1)
    # The first 8192 bytes are the leading halo. The real tile contains one
    # nonzero per input block and row. -1 activates all four blocks.
    [byte[]] $activation = [byte[]]::new(24576)
    for ([int] $channel = 0; $channel -lt 128; $channel++) {
        if ($InputBlock -ge 0 -and ($channel -shr 5) -ne $InputBlock) { continue }
        [int] $row = $channel -band 31
        [int] $at = 8192 + ($channel -shr 5) * 2048 + ($row -shr 1) * 128 + ($channel -band 31) * 4 + ($row -band 1) * 2 + 1
        $activation[$at] = 1
    }
    return ,$activation
}

function Get-BankSwitchExpected {
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][ValidateRange(0,255)][int] $Bank,
          [Parameter(Mandatory)][long] $Batch,
          [Parameter(Mandatory)][ValidateRange(0,31)][int] $Row,
          [Parameter(Mandatory)][ValidateRange(0,127)][int] $OutputChannel,
          [ValidateRange(-1,3)][int] $InputBlock = -1)
    if ($Batch -lt 0 -or $Batch -ge 268435456L) { throw 'Batch is outside the 32-bit tile range.' }
    # One nonzero activation per 32-channel input block. Select weights by
    # logical coordinates, independently of the packed byte array and its writer.
    [int] $base = (3 * $Bank + 2 * $Row + 3 * ($OutputChannel -band 31) + ($Row -shr 2)) % 7
    [int] $bitPosition = ($Row + 3 * ($OutputChannel -band 31)) -band 31
    [int] $total = 0
    for ([int] $block = 0; $block -lt 4; $block++) {
        if ($InputBlock -ge 0 -and $block -ne $InputBlock) { continue }
        [long] $tile = $Batch * 16 + 2 * (($OutputChannel -shr 6) * 4 + $block) + (($OutputChannel -shr 5) -band 1)
        [int] $value = 1 + $base
        if ((($tile -shr $bitPosition) -band 1) -ne 0) { $value = 1 + (($base + 4) % 7) }
        $total += $value
    }
    return $total
}

function Test-BankSwitchOutput {
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][byte[]] $Output,
          [Parameter(Mandatory)][ValidateRange(0,255)][int] $Bank,
          [Parameter(Mandatory)][long] $Batch,
          [ValidateRange(-1,3)][int] $InputBlock = -1)
    if ($Output.Length -lt 8256) { throw 'Output must contain the 64-byte header and four croutons.' }
    [int] $wrong = 0
    for ([int] $row = 0; $row -lt 32; $row++) {
        for ([int] $outputChannel = 0; $outputChannel -lt 128; $outputChannel++) {
            [int] $at = 64 + ($outputChannel -shr 5) * 2048 + ($row -shr 1) * 128 + ($outputChannel -band 31) * 4 + ($row -band 1) * 2 + 1
            if ($Output[$at] -ne (Get-BankSwitchExpected $Bank $Batch $row $outputChannel $InputBlock)) { $wrong++ }
        }
    }
    return $wrong
}
