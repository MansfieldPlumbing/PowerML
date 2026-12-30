#requires -Version 7.4
<#
.SYNOPSIS
Render the repository README from its documentation template.
.EXAMPLE
./tools/Update-Readme.ps1 -Check
#>
[CmdletBinding()]
param([switch] $Check)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$template = Join-Path $root 'docs/README.template.md'
$readme = Join-Path $root 'README.md'
$body = [IO.File]::ReadAllText($template) -replace '\r\n|\r|\n', "`r`n"
$header = '<!-- Generated from docs/README.template.md by tools/Update-Readme.ps1. -->'
$bytes = [Text.UTF8Encoding]::new($false).GetBytes("$header`r`n`r`n$body")

if ($Check) {
    if (![IO.File]::Exists($readme) -or ![Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($readme), $bytes)) {
        throw 'README.md is out of date. Run ./tools/Update-Readme.ps1 and commit the result.'
    }
    'README.md matches its template.'
    return
}

[IO.File]::WriteAllBytes($readme, $bytes)
'Updated README.md.'
