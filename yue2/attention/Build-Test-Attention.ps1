#requires -Version 7.4
param([Parameter(Mandatory)][string]$Psc, [Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
$null=New-Item -ItemType Directory -Path $OutputDirectory -Force
$assembly=Join-Path (Resolve-Path $OutputDirectory).Path 'Yue2Attention.dll'
& $Psc -Mode Compile -SourcePath "$PSScriptRoot/Attention.ps1" -ClassName Yue2Attention -OutputPath $assembly
if (!$? -or !(Test-Path -LiteralPath $assembly -PathType Leaf)) { throw 'PSC compilation failed' }
& "$PSScriptRoot/Test-Attention.ps1"
& "$PSScriptRoot/Test-Attention.ps1" -AssemblyPath $assembly
Get-FileHash -LiteralPath $assembly -Algorithm SHA256
