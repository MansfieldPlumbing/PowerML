#requires -Version 7.4

function Get-DemucsNativeFrontSource {
    [CmdletBinding()]
    param([string]$Source = (Join-Path $PSScriptRoot 'Demucs.ps1'))

    $expected = '3032842D1B168183F3571941F250C1E1BDC2841D358C79A8AE4C4031B9BE0505'
    $text = [IO.File]::ReadAllText($Source)
    $normalized = $text.Replace("`r`n", "`n")
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($normalized)))
    if ($digest -ne $expected) {
        throw 'The reference Demucs source changed. Review the encoder before updating the pinned digest.'
    }
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $needle = '    static [uint[]] SizeOf([string] $name) {'
    if (-not $text.Contains($needle)) { throw 'SizeOf was not found.' }
    $text = $text.Replace($needle, $needle + $nl + '        if ($name -eq ''pre_f0'') { return @(1,48,512,336) }' + $nl + '        if ($name -eq ''pre_t0'') { return @(1,48,1,85995) }')

    foreach ($branch in @(@('pre_f0', '$true'), @('pre_t0', '$false'))) {
        $name, $freq = $branch
        $encoder = '[DemucsModel]::Encoder($g, $x, $name, $chan[$i], ' + $freq + ')'
        $old = '$y = ' + $encoder
        if ([regex]::Matches($text, [regex]::Escape($old)).Count -ne 1) { throw "Expected one $name encoder call." }
        $new = 'if ($i -eq 0 -and $reads[0] -eq ''' + $name + ''') { $y = [DemucsModel]::Gate($g, $g.Convolve([DemucsModel]::Residual($g, $x, $name), "$name.rewrite", 96, @(1,1), @(1,1), @(1,1), @(0,0,0,0), $false)) } else { ' + $old + ' }'
        $text = $text.Replace($old, $new)
    }
    return $text
}

Export-ModuleMember -Function Get-DemucsNativeFrontSource
