#requires -Version 7.4
<#
.SYNOPSIS
Compiles the one-call programs of Bonsai's halves with PSC into BonsaiPrograms.dll, loads it and what it stands on, and gives its path. Nobody runs the sources as scripts.
.DESCRIPTION
In it: StepProgram (what the steps are written with), the programs, and ProgramLibrary, which makes a phone library of a program. It stands on PSC's Hexagon faculties, on PSC's kernels (transfer/hexagon-kernels/New-KernelAssembly.ps1) and on
the phone wrapper (src/hexagon/New-PhoneWrapperAssembly.ps1). Each assembly is kept by the SHA-256 of its sources, its references and PSC.ps1, so only what changed compiles again: about 30 s each on a 4-core Linux machine, and then a
library takes 0.3 s.
-Source: more files of typed classes that stand on these, for a program of another folder; a base class has to be compiled together with what stands on it. They come behind the ones here.
-FacultyDirectory: NativeEncoding, ElfEncoding, Hexagon and HexagonExecution as this PSC.ps1 built them. ../ring-stream/Use-BuiltFaculties.ps1 makes them once for a PSC.ps1 and keeps them where this looks for them.
.EXAMPLE
$file = ./experiments/bonsai-attention/New-ProgramAssembly.ps1 -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Psc, [string[]]$Source = @(), [string]$Name = 'BonsaiPrograms', [string]$FacultyDirectory, [string]$OutputDirectory = "$PSScriptRoot/../../build/bonsai-programs")
$ErrorActionPreference = 'Stop'; $Psc = (Resolve-Path -LiteralPath $Psc).Path
if (!$FacultyDirectory) { $FacultyDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "PowerML/faculties/$((Get-FileHash -LiteralPath $Psc).Hash)" }
if (!(Test-Path -LiteralPath (Join-Path $FacultyDirectory 'HexagonExecution.dll'))) { throw "This PSC.ps1 has no built faculties yet. Run experiments/ring-stream/Use-BuiltFaculties.ps1 -Psc $Psc once." }
$null = New-Item -ItemType Directory -Force -Path $OutputDirectory; $OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path; $kernels = Join-Path (Split-Path $Psc) 'transfer/hexagon-kernels'
$known = @('NativeEncoding', 'ElfEncoding', 'Hexagon', 'HexagonExecution' | ForEach-Object { Join-Path $FacultyDirectory "$_.dll" })
$known += & "$kernels/New-KernelAssembly.ps1" -Psc $Psc -FacultyDirectory $FacultyDirectory -OutputDirectory $OutputDirectory
$known += & "$PSScriptRoot/../../src/hexagon/New-PhoneWrapperAssembly.ps1" -Psc $Psc -FacultyDirectory $FacultyDirectory -OutputDirectory $OutputDirectory
$made = & "$kernels/New-TypedAssembly.ps1" -Psc $Psc -Name $Name -Source (@('StepProgram', 'AttentionCall.Program', '../bonsai-feed/LineProgram', '../bonsai-feed/FeedCall', '../bonsai-feed/Line.Program', 'ProgramLibrary' | ForEach-Object { "$PSScriptRoot/$_.ps1" }) + $Source) -Reference $known -OutputDirectory $OutputDirectory
foreach ($one in $known + $made) { [void][Reflection.Assembly]::LoadFrom($one) }; $made
