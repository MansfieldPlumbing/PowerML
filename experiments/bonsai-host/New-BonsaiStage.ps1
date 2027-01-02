#requires -Version 7.4
<#
.SYNOPSIS
Everything that a phone run of the whole model needs, as a table for the phone's runner: path under the app's files, file on this computer. ../ring-stream/Invoke-RingStream.ps1 -Bonsai calls it.
.DESCRIPTION
The host (New-BonsaiHost.ps1), the three libraries (front, layers, end), prompts as token numbers, and x behind some layers from the double-precision reference, where -Values has it (../bonsai-layer-reference/New-LayerReference.ps1: layer<n>/block0 and block1).
The weights aren't among them: the phone makes its files from its own checkpoint. The layers' library is built for an output with room for one layer, because the host lets all layers of a stretch write to one place.
#>
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$Out, [string[]]$Prompts = @("$PSScriptRoot/bonsai-tokens-0.txt", "$PSScriptRoot/bonsai-tokens-1.txt"), [string]$Values)
$ErrorActionPreference = 'Stop'; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName; $stage = @{}; $beside = { param([string]$path) $stage["kokoro/generator-tail/$([IO.Path]::GetFileName($path))"] = $path }
foreach ($one in & "$PSScriptRoot/New-BonsaiHost.ps1" -Psc $Psc -Out "$Out/host") { & $beside ([string]$one) }
# each in a process of its own: the assemblies that emit have types of the same names as the one that makes the files
$shell = (Get-Process -Id $PID).Path; $here = $PSScriptRoot; $made = @("$here/../bonsai-ends/New-TokenCallLibrary.ps1", "$here/../bonsai-layers/New-LayersLibrary.ps1 -Many 1", "$here/../bonsai-ends/New-EndCallLibrary.ps1 -Pause 255") | ForEach-Object -ThrottleLimit 3 -Parallel {
    $script, $more = $_.Split(' -'); $with = @('-NoProfile', '-File', $script, '-Out', $using:Out, '-PscPath', $using:Psc); foreach ($one in $more) { $with += "-$($one.Split(' ')[0])", $one.Split(' ')[1] }; $said = & $using:shell @with 2>&1 | Out-String; if ($LASTEXITCODE -or $said -notmatch 'Library SHA256=') { throw $said }; $said.Trim()
}
if (@($made).Count -ne 3) { throw 'A library is missing.' }; $made | ForEach-Object { Write-Host $_ }
foreach ($one in 'tokencall', 'layers', 'endcall') { $stage["kokoro/dsp/libbg_${one}_skel.so"] = "$Out/libbg_${one}_skel.so" }
for ($n = 0; $n -lt $Prompts.Count; $n++) { [IO.File]::Copy((Resolve-Path -LiteralPath $Prompts[$n]).Path, "$Out/bonsai-tokens-$n.txt", $true); & $beside "$Out/bonsai-tokens-$n.txt" }
if ($Values) {
    foreach ($n in 3, 7, 15, 31, 47, 63) {
        $halves = @(0, 1 | ForEach-Object { "$Values/layer$n/block$_/exact/x2.f32" }); if ($halves.Where({ !(Test-Path -LiteralPath $_) })) { continue }
        $file = [IO.File]::Create("$Out/x-$n.f32"); try { foreach ($half in $halves) { $bytes = [IO.File]::ReadAllBytes($half); if ($bytes.Length -ne 1310720) { throw "$half isn't x for 64 rows." }; $file.Write($bytes, 0, $bytes.Length) } } finally { $file.Dispose() }; & $beside "$Out/x-$n.f32"
    }
}
$stage
