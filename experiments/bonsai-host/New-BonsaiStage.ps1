#requires -Version 7.4
<#
.SYNOPSIS
Everything that a phone run of the whole model needs, as a table for the phone's runner: path under the app's files, file on this computer. ../ring-stream/Invoke-RingStream.ps1 -Bonsai calls it.
.DESCRIPTION
The host (New-BonsaiHost.ps1), the three libraries (front, layers, end), prompts as token numbers, and four rows of x behind layers 3, 15, 31, 47 and 63 from the double-precision reference (reference/, half floats; ../bonsai-layer-reference/New-LayerReference.ps1 makes all rows).
The weights aren't among them: the phone makes its files from its own checkpoint. The layers' library is built for an output with room for one layer, because the host lets all layers of a stretch write to one place.
#>
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$Out, [string[]]$Prompts = @("$PSScriptRoot/bonsai-tokens-0.txt", "$PSScriptRoot/bonsai-tokens-1.txt"))
$ErrorActionPreference = 'Stop'; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName; $stage = @{}; $beside = { param([string]$path) $stage["kokoro/generator-tail/$([IO.Path]::GetFileName($path))"] = $path }
foreach ($one in & "$PSScriptRoot/New-BonsaiHost.ps1" -Psc $Psc -Out "$Out/host") { & $beside ([string]$one) }
# each in a process of its own: the assemblies that emit have types of the same names as the one that makes the files. The first compiles what the three stand on, the others then run side by side
$shell = (Get-Process -Id $PID).Path; $here = $PSScriptRoot; $first = & $shell -NoProfile -File "$here/../bonsai-ends/New-TokenCallLibrary.ps1" -Out $Out -PscPath $Psc 2>&1 | Out-String; if ($LASTEXITCODE -or $first -notmatch 'Library SHA256=') { throw $first }; $made = @($first.Trim()) + @(@("$here/../bonsai-layers/New-LayersLibrary.ps1 -Many 1", "$here/../bonsai-ends/New-EndCallLibrary.ps1 -Pause 255") | ForEach-Object -ThrottleLimit 2 -Parallel {
    $script, $more = $_.Split(' -'); $with = @('-NoProfile', '-File', $script, '-Out', $using:Out, '-PscPath', $using:Psc); foreach ($one in $more) { $with += "-$($one.Split(' ')[0])", $one.Split(' ')[1] }; $said = & $using:shell @with 2>&1 | Out-String; if ($LASTEXITCODE -or $said -notmatch 'Library SHA256=') { throw $said }; $said.Trim()
})
if (@($made).Count -ne 3) { throw 'A library is missing.' }; $made | ForEach-Object { Write-Host $_ }
foreach ($one in 'tokencall', 'layers', 'endcall') { $stage["kokoro/dsp/libbg_${one}_skel.so"] = "$Out/libbg_${one}_skel.so" }
for ($n = 0; $n -lt $Prompts.Count; $n++) { [IO.File]::Copy((Resolve-Path -LiteralPath $Prompts[$n]).Path, "$Out/bonsai-tokens-$n.txt", $true); & $beside "$Out/bonsai-tokens-$n.txt" }
foreach ($one in [IO.Directory]::GetFiles("$PSScriptRoot/reference", 'x-*.f16')) { & $beside $one }
$stage
