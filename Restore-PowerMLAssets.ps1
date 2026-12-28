#requires -Version 7.7
<#
.SYNOPSIS
Puts back the resources Kokoro needs from the assets folder, from the parts kept in this repository.
.DESCRIPTION
GitHub takes no file over 100 MB, so each resource that Build-PowerML.ps1 packs, every voice pack and everything the phone
needs is kept under assets/ in parts of at most 45 MiB: its path in the assets folder, then .1, .2 and so on. Joining them
gives the same bytes, checked against the digest in PowerML.psd1. A resource already in place with the right digest is left
alone. -Store writes the parts from an assets folder instead; run it only where the real files are.
#>
param([string] $Assets, [switch] $Store)
$ErrorActionPreference = 'Stop'
$kokoro = & "$PSScriptRoot/PowerML.ps1" -Mode Api -Assets $Assets; $all = $kokoro.Manifest.Resources
$kept = [IO.Path]::Combine($PSScriptRoot, 'assets'); $size = 45MB
$names = @($all.Keys | Where-Object { $all[$_].In -ceq 'Assets' -and ($all[$_].Pack -or $_ -ceq 'Package' -or $_ -clike 'Pack:*' -or $_ -clike 'Android*' -or $_ -ceq 'Adb') } | Sort-Object -CaseSensitive)
foreach ($name in $names) {
    $about = $all[$name]; $file = $kokoro.Where($name); $parts = [IO.Path]::Combine($kept, $about.File)
    if ($Store) {
        if ($kokoro.Check($name) -cne 'Here') { throw "$name is $($kokoro.Check($name))." }
        $bytes = [IO.File]::ReadAllBytes($file); $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($parts))
        for ($at = 0; $at * $size -lt $bytes.Length; $at++) {
            $count = [Math]::Min($size, $bytes.Length - $at * $size)
            $chunk = [byte[]]::new($count); [Array]::Copy($bytes, [long]$at * $size, $chunk, 0, $count); [IO.File]::WriteAllBytes("$parts.$($at + 1)", $chunk)
        }
        if ([IO.File]::Exists("$parts.$($at + 1)")) { throw "$parts.$($at + 1) is left from an older copy." }
        [pscustomobject]@{ Resource = $name; Parts = $at; Bytes = $bytes.Length }; continue
    }
    if ($kokoro.Check($name) -ceq 'Here') { [pscustomobject]@{ Resource = $name; State = 'Here' }; continue }
    if (![IO.File]::Exists("$parts.1")) { throw "This repository keeps no parts for $name ($($about.File))." }
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file)); $joined = [IO.File]::Create("$file.new")
    try { for ($at = 1; [IO.File]::Exists("$parts.$at"); $at++) { $joined.Write([IO.File]::ReadAllBytes("$parts.$at")) } } finally { $joined.Dispose() }
    if ((Get-FileHash -LiteralPath "$file.new").Hash -cne $about.SHA256) { [IO.File]::Delete("$file.new"); throw "The parts of $name do not join to its digest." }
    [IO.File]::Move("$file.new", $file, $true); [pscustomobject]@{ Resource = $name; State = 'Restored' }
}
