#requires -Version 7.7

<#
.SYNOPSIS
Packs Chatterbox into one zip that runs without PSC: the scripts, the arithmetic already compiled, and the notices. No weights and no voices.
.DESCRIPTION
The compiled parts are the ones that Chatterbox.ps1 would make on first use, from this checkout's sources and today's PSC. contents.txt in the zip lists every
file with its SHA-256, and says which commits it came from. The same commits give the same files.
.EXAMPLE
./chatterbox/New-ChatterboxRelease.ps1 -Out ../PowerML-Chatterbox-preview-1.zip
gh release create chatterbox-preview-1 ../PowerML-Chatterbox-preview-1.zip --prerelease --title 'Chatterbox on PowerML, preview 1' --notes-file docs/releases/chatterbox-preview-1.md
#>
param([Parameter(Mandatory)][string] $Out)
$ErrorActionPreference = 'Stop'; $root = Split-Path $PSScriptRoot; $Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
if ([IO.File]::Exists($Out)) { throw "$Out is there already. Choose another name." }; if ([IO.Directory]::Exists("$PSScriptRoot/built")) { throw "$PSScriptRoot/built would be packed as it is. Move it away, so that the parts are compiled from today's sources." }
. "$PSScriptRoot/Chatterbox.Speech.ps1"; Import-ChatterboxStages $root; . "$root/src/hexagon/PowerML.Psc.ps1"; $psc = Get-PowerMLPsc $root
$files = [ordered]@{}; foreach ($name in 'LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'src/runspace/Torch.Checkpoint.psm1', 'chatterbox/Chatterbox.ps1', 'chatterbox/Chatterbox.Speech.ps1', 'chatterbox/README.md') { $files[$name] = "$root/$name" }
foreach ($name in $script:ChatterboxParts.Keys) { $files["chatterbox/$name.ps1"] = "$PSScriptRoot/$name.ps1"; $files["chatterbox/built/$name.dll"] = ([type] $script:ChatterboxParts[$name][0]).Assembly.Location }
$lines = @("PowerML $(git -C $root rev-parse HEAD)$((git -C $root status --porcelain -- chatterbox src) ? ' with changes' : '')", "PSC $($psc.Commit) SHA-256 $($psc.SHA256)", '') + $files.Keys.ForEach({ "$((Get-FileHash -LiteralPath $files[$_]).Hash)  $_" })
$zip = [IO.Compression.ZipFile]::Open($Out, 'Create')
try {
    $add = { param($name, [byte[]] $bytes) $entry = $zip.CreateEntry("PowerML-Chatterbox/$name", 'Optimal'); $entry.LastWriteTime = [DateTimeOffset]::new(2026, 1, 1, 0, 0, 0, [TimeSpan]::Zero); $to = $entry.Open(); try { $to.Write($bytes) } finally { $to.Dispose() } }
    foreach ($name in $files.Keys) { & $add $name ([IO.File]::ReadAllBytes($files[$name])) }; & $add 'contents.txt' ([Text.Encoding]::UTF8.GetBytes(($lines -join "`r`n") + "`r`n"))
} finally { $zip.Dispose() }
Get-FileHash -LiteralPath $Out
