#requires -Version 7.4
<#
.SYNOPSIS
Makes a folder with everything that a phone run of the whole model needs, and stage.txt, which names each file with its place on the phone and its SHA-256. Says stage.txt's own SHA-256.
.DESCRIPTION
../ring-stream/Invoke-RingStream.ps1 -Bonsai takes the finished folder and that digest and builds nothing. In it: the host (New-BonsaiHost.ps1), Bonsai.Chip.Host.ps1, the three libraries (front, layers, end), prompts as token numbers, and rows 31, 63,
95 and 127 of x behind layers 3, 15, 31, 47 and 63 from the double-precision reference (reference/, half floats; ../bonsai-layer-reference/New-LayerReference.ps1 makes all rows). The weights aren't among them: the phone makes its files from its own checkpoint.
.EXAMPLE
./experiments/bonsai-host/New-BonsaiStage.ps1 -Psc ../PSC/PSC.ps1 -Out build/bonsai-stage
#>
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$Out, [string[]]$Prompts = @("$PSScriptRoot/bonsai-tokens-0.txt", "$PSScriptRoot/bonsai-tokens-1.txt"))
$ErrorActionPreference = 'Stop'; $Out = (New-Item -ItemType Directory -Force -Path $Out).FullName; $Psc = (Resolve-Path -LiteralPath $Psc).Path; if (Test-Path -LiteralPath "$Out/stage.txt") { [IO.File]::Delete("$Out/stage.txt") }
$names = [Collections.Generic.List[string]]::new(); foreach ($one in & "$PSScriptRoot/New-BonsaiHost.ps1" -Psc $Psc -Out $Out) { $names.Add([IO.Path]::GetFileName([string]$one)) }
# each in a process of its own: the assemblies that emit have types of the same names as the one that makes the files. The first compiles what the three stand on, the others then run side by side
$shell = (Get-Process -Id $PID).Path; $here = $PSScriptRoot; $first = & $shell -NoProfile -File "$here/../bonsai-ends/New-TokenCallLibrary.ps1" -Out $Out -PscPath $Psc 2>&1 | Out-String; if ($LASTEXITCODE -or $first -notmatch 'Library SHA256=') { throw $first }; $made = @($first.Trim()) + @(@("$here/../bonsai-layers/New-LayersLibrary.ps1", "$here/../bonsai-ends/New-EndCallLibrary.ps1 -Pause 255") | ForEach-Object -ThrottleLimit 2 -Parallel {
    $script, $more = $_.Split(' -'); $with = @('-NoProfile', '-File', $script, '-Out', $using:Out, '-PscPath', $using:Psc); foreach ($one in $more) { $with += "-$($one.Split(' ')[0])", $one.Split(' ')[1] }; $said = & $using:shell @with 2>&1 | Out-String; if ($LASTEXITCODE -or $said -notmatch 'Library SHA256=') { throw $said }; $said.Trim()
})
if (@($made).Count -ne 3) { throw 'A library is missing.' }; $made | ForEach-Object { Write-Host $_ }
for ($n = 0; $n -lt $Prompts.Count; $n++) { [IO.File]::Copy((Resolve-Path -LiteralPath $Prompts[$n]).Path, "$Out/bonsai-tokens-$n.txt", $true); $names.Add("bonsai-tokens-$n.txt") }
foreach ($one in @("$PSScriptRoot/Bonsai.Chip.Host.ps1") + [IO.Directory]::GetFiles("$PSScriptRoot/reference", 'x-*.f16')) { $name = [IO.Path]::GetFileName($one); [IO.File]::Copy($one, "$Out/$name", $true); $names.Add($name) }
$lines = @($names | Sort-Object | ForEach-Object { "$((Get-FileHash -LiteralPath "$Out/$_").Hash) kokoro/generator-tail/$_" }) + @('tokencall', 'layers', 'endcall' | ForEach-Object { "$((Get-FileHash -LiteralPath "$Out/libbg_${_}_skel.so").Hash) kokoro/dsp/libbg_${_}_skel.so" })
[IO.File]::WriteAllText("$Out/stage.txt", ($lines -join "`n") + "`n"); "stage SHA256=$((Get-FileHash -LiteralPath "$Out/stage.txt").Hash) Files=$($lines.Count) Folder=$Out"
