#requires -Version 7.4
. "$PSScriptRoot/ProjectionLeaf.ps1"

function Invoke-Yue2Q4Projection {
    [OutputType([float[]])]
    param([byte[]]$weights, [float[]]$inputVector, [int]$rows)
    [int]$width = $inputVector.Length
    if ($width -le 0 -or ($width % 32) -ne 0 -or $rows -le 0) { throw 'Invalid Q4_0 projection shape' }
    [long]$expected = [long]$rows * ($width / 32) * 18
    if ($weights.Length -ne $expected) { throw 'Q4_0 projection byte count does not match shape' }
    for ([int]$at=0; $at -lt $weights.Length; $at+=18) {
        [int]$bits = [int]$weights[$at] -bor ([int]$weights[$at+1] -shl 8)
        if (($bits -band 31744) -eq 31744) { throw 'Nonfinite Q4_0 scale' }
    }
    $output = [float[]]::new($rows)
    $done = Set-Yue2Q4ProjectionLeaf $weights $inputVector $output $rows $width
    return ,$output
}
