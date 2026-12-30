#requires -Version 7.7
<#
Test-only reference for indexed 1 MiB weight chunks and the HMX output digest.
Each 1024-byte half encodes its absolute index in column 0, rows 0..31.
Other positions use the original 1 MiB template. Bank IDs are 0..3 and
indices are below 2^31, which also keeps the bank identities distinct.
The digest includes every little-endian 32-bit word, in address order.
Expected low bytes are zero for the observed HMX output representation.
#>
. (Join-Path $PSScriptRoot 'BankSwitch.Reference.ps1')

function New-BankSwitchScaleReference {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateRange(0,3)][int] $Bank)
    [byte[]] $template = [byte[]]::new(1048576)
    Set-BankSwitchWeights -Destination $template -Bank $Bank -ByteOffset 0
    [long[]] $sum1 = [long[]]::new(64)
    [long[]] $sum2 = [long[]]::new(64)
    for ([int] $batch = 0; $batch -lt 64; $batch++) {
        [long] $h1 = 0
        [long] $h2 = 0
        for ([int] $group = 0; $group -lt 4; $group++) {
            for ([int] $pair = 0; $pair -lt 16; $pair++) {
                for ([int] $column = 0; $column -lt 32; $column++) {
                    [int] $o = $group * 32 + $column
                    [int] $even = Get-BankSwitchExpected $Bank $batch (2 * $pair) $o
                    [int] $odd = Get-BankSwitchExpected $Bank $batch (2 * $pair + 1) $o
                    [long] $word = ([long]$even -shl 8) -bor ([long]$odd -shl 24)
                    $h1 = ($h1 + $word) -band 0xFFFFFFFFL
                    $h2 = ($h2 + $h1) -band 0xFFFFFFFFL
                }
            }
        }
        $sum1[$batch] = $h1
        $sum2[$batch] = $h2
    }
    [pscustomobject]@{ Bank=$Bank; Template=$template; Sum1=$sum1; Sum2=$sum2 }
}

function New-BankSwitchScaleChunk {
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)][object] $Reference,
          [Parameter(Mandatory)][ValidateRange(0,2097151)][int] $ChunkIndex)
    [byte[]] $chunk = $Reference.Template.Clone()
    # The chunk number occupies index bits 10..30. Only column zero changes.
    for ([int] $bit = 0; $bit -lt 21; $bit++) {
        if ((($ChunkIndex -shr $bit) -band 1) -eq 0) { continue }
        [int] $row = $bit + 10
        [byte] $value = 1 + ((3 * $Reference.Bank + 4 + 2 * $row + ($row -shr 2)) % 7)
        [int] $withinHalf = 128 * ($row -shr 2) + ($row -band 3)
        for ([int] $half = 0; $half -lt 1024; $half++) {
            $chunk[$half * 1024 + $withinHalf] = $value
        }
    }
    return ,$chunk
}

function Get-BankSwitchScaleDigest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object] $Reference,
          [Parameter(Mandatory)][ValidateRange(0,134217727)][long] $Batch)
    [int] $chunk = $Batch -shr 6
    [int] $local = $Batch -band 63
    [long] $h1 = $Reference.Sum1[$local]
    [long] $h2 = $Reference.Sum2[$local]
    # Each changed output byte adds to exactly one word. Its contribution to
    # h2 is delta times the number of words from that word through the end.
    for ([int] $bit = 0; $bit -lt 21; $bit++) {
        if ((($chunk -shr $bit) -band 1) -eq 0) { continue }
        [int] $row = $bit + 10
        [int] $base = (3 * $Reference.Bank + 2 * $row + ($row -shr 2)) % 7
        [int] $deltaByte = 4 * (((($base + 4) % 7) + 1) - (1 + $base))
        for ([int] $group = 0; $group -lt 4; $group++) {
            # Only column zero of each 32-output group is patched.
            [int] $byteAt = $group * 2048 + ($row -shr 1) * 128 + ($row -band 1) * 2 + 1
            [int] $wordIndex = $byteAt -shr 2
            [long] $delta = [long]$deltaByte -shl (8 + 16 * ($row -band 1))
            $h1 += $delta
            $h2 += $delta * (2048 - $wordIndex)
        }
    }
    [pscustomobject]@{ Sum1=[uint32]($h1 -band 0xFFFFFFFFL); Sum2=[uint32]($h2 -band 0xFFFFFFFFL) }
}

function Get-BankSwitchOutputDigest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]] $Output, [ValidateRange(0,2147483647)][int] $Offset = 64)
    if (![BitConverter]::IsLittleEndian -or $Offset -gt $Output.Length - 8192) { throw 'Invalid output digest range or byte order.' }
    [long] $h1 = 0
    [long] $h2 = 0
    for ([int] $at = $Offset; $at -lt $Offset + 8192; $at += 4) {
        [long] $word = [long][BitConverter]::ToUInt32($Output, $at)
        $h1 = ($h1 + $word) -band 0xFFFFFFFFL
        $h2 = ($h2 + $h1) -band 0xFFFFFFFFL
    }
    [pscustomobject]@{ Sum1=[uint32]$h1; Sum2=[uint32]$h2 }
}
