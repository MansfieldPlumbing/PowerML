#requires -Version 7.4
. "$PSScriptRoot/Attention.ps1"

function Invoke-Yue2Attention {
    [OutputType([pscustomobject])]
    param(
        [float[]]$Query, [float[]]$KeptKey, [float[]]$KeptValue,
        [float[]]$LocalKey, [float[]]$LocalValue,
        [int]$Frames, [int]$Kept, [int]$QueryHeads, [int]$KeyHeads, [int]$Width,
        [ValidateSet('Materialized','Tiled')][string]$Schedule = 'Tiled',
        [int]$QueryTile = 16, [int]$KeyTile = 64, [type]$Kernel = [Yue2Attention]
    )
    if ($Frames -le 0 -or $Kept -lt 0 -or $QueryHeads -le 0 -or $KeyHeads -le 0 -or
        $Width -le 0 -or ($QueryHeads % $KeyHeads) -ne 0 -or $QueryTile -le 0 -or $KeyTile -le 0) {
        throw 'Invalid attention dimensions or tile sizes'
    }
    [long]$qCount = [long]$QueryHeads * $Frames * $Width
    [long]$keptCount = [long]$KeyHeads * $Kept * $Width
    [long]$localCount = [long]$KeyHeads * $Frames * $Width
    [long]$total = [long]$Kept + $Frames
    if ($qCount -gt [int]::MaxValue -or $keptCount -gt [int]::MaxValue -or
        $localCount -gt [int]::MaxValue -or $total -gt [int]::MaxValue -or
        $Query.Length -ne $qCount -or $KeptKey.Length -ne $keptCount -or $KeptValue.Length -ne $keptCount -or
        $LocalKey.Length -ne $localCount -or $LocalValue.Length -ne $localCount) { throw 'Attention buffer size mismatch' }
    foreach ($buffer in @($Query,$KeptKey,$KeptValue,$LocalKey,$LocalValue)) {
        foreach ($value in $buffer) {
            if (![float]::IsFinite($value)) { throw 'Attention inputs must be finite' }
        }
    }
    [float]$scale = [float](1.0 / [Math]::Sqrt($Width))
    $output = [float[]]::new([int]$qCount)
    if ($Schedule -eq 'Materialized') {
        [long]$scoreCount = [long]$QueryHeads * $Frames * $total
        if ($scoreCount -gt [int]::MaxValue) { throw 'Score buffer is too large' }
        $scores = [float[]]::new([int]$scoreCount)
        $Kernel::Materialized($Query,$KeptKey,$KeptValue,$LocalKey,$LocalValue,$output,$scores,$Frames,$Kept,$QueryHeads,$KeyHeads,$Width,$scale)
        [long]$scratchBytes = 4 * $scoreCount
    } else {
        [int]$bq = [Math]::Min($QueryTile,$Frames)
        [int]$bk = [Math]::Min([long]$KeyTile,$total)
        [long]$scoreCount = [long]$bq * $bk
        [long]$accCount = [long]$bq * $Width
        if ($scoreCount -gt [int]::MaxValue -or $accCount -gt [int]::MaxValue) { throw 'Tile buffer is too large' }
        $scores = [float[]]::new([int]$scoreCount)
        $m = [float[]]::new($bq)
        $l = [float[]]::new($bq)
        $acc = [float[]]::new([int]$accCount)
        $Kernel::Tiled($Query,$KeptKey,$KeptValue,$LocalKey,$LocalValue,$output,$scores,$m,$l,$acc,$Frames,$Kept,$QueryHeads,$KeyHeads,$Width,$scale,$bq,$bk)
        [long]$scratchBytes = 4 * ($scoreCount + $accCount + 2 * [long]$bq)
    }
    foreach ($value in $output) {
        if (![float]::IsFinite($value)) { throw 'Attention arithmetic exceeded finite F32 range' }
    }
    [pscustomobject]@{ Output = $output; ScratchBytes = $scratchBytes; OutputBytes = 4 * $qCount }
}
