#requires -Version 7.7
# Host-only synthetic window data and staging copy checks.
function Set-BankSwitchWindowChunk {
    param([Parameter(Mandatory)][byte[]]$Scratch, [Parameter(Mandatory)][byte[]]$Template,
          [Parameter(Mandatory)][ValidateRange(0,3)][int]$Bank, [Parameter(Mandatory)][int]$Chunk)
    if ($Chunk -lt 0 -or $Chunk -gt 2097151) { throw 'Chunk index outside encoding range.' }
    [Buffer]::BlockCopy($Template,0,$Scratch,0,1048576)
    # Column zero encodes the upper bits of each half's index. All remaining
    # bytes retain the independently generated, bank-specific template.
    for ($bit=0; $bit -lt 21; $bit++) {
        if ((($Chunk -shr $bit) -band 1) -eq 0) { continue }
        $row = $bit + 10
        $value = [byte](1 + ((3*$Bank + 4 + 2*$row + ($row -shr 2)) % 7))
        $offset = 128*($row -shr 2) + ($row -band 3)
        for ($half=0; $half -lt 1024; $half++) { $Scratch[1024*$half+$offset] = $value }
    }
}

function Copy-BankSwitchWindow {
    param([Parameter(Mandatory)][IntPtr]$sourcePointer, [Parameter(Mandatory)][IntPtr]$destinationPointer,
          [Parameter(Mandatory)][int]$copyLength, [Parameter(Mandatory)][byte[]]$stagingBytes)
    if ($sourcePointer -eq [IntPtr]::Zero -or $destinationPointer -eq [IntPtr]::Zero -or
        $copyLength -le 0 -or $stagingBytes.Length -eq 0) { throw 'Invalid copy window.' }
    for ($position=0; $position -lt $copyLength; $position+=$partLength) {
        $partLength = [math]::Min($stagingBytes.Length,$copyLength-$position)
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($sourcePointer,$position),$stagingBytes,0,$partLength)
        [Runtime.InteropServices.Marshal]::Copy($stagingBytes,0,[IntPtr]::Add($destinationPointer,$position),$partLength)
    }
    [Threading.Thread]::MemoryBarrier()
}
