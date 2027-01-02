#requires -Version 7.4
<#
.SYNOPSIS
Compiles PowerML.PhoneWrapper.ps1 with PSC into PhoneWrapper.dll and gives its path. Callers load the assembly; nobody runs the source as a script.
.DESCRIPTION
The pattern is experiments/bonsai-resident/New-BonsaiGateNativeAssembly.ps1. The assembly is kept in a folder of -OutputDirectory named by the SHA-256 of the source and of PSC.ps1, so that only what changed compiles again.
-FacultyDirectory has NativeEncoding, ElfEncoding, Hexagon and HexagonExecution of the same PSC.ps1 (experiments/ring-stream/Use-BuiltFaculties.ps1, or -Mode BuildFaculty). They are loaded from there.
.EXAMPLE
$file = ./src/hexagon/New-PhoneWrapperAssembly.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory $faculties -OutputDirectory ./build/phone-wrapper
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Psc,[Parameter(Mandatory)][string]$FacultyDirectory,[Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
$Psc=(Resolve-Path -LiteralPath $Psc).Path
foreach($name in 'NativeEncoding','ElfEncoding','Hexagon','HexagonExecution'){[void][Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath (Join-Path $FacultyDirectory "$name.dll")).Path)}
$source=Join-Path $PSScriptRoot 'PowerML.PhoneWrapper.ps1'
$text=(Get-FileHash -LiteralPath $source).Hash+(Get-FileHash -LiteralPath $Psc).Hash
$key=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($text))).Substring(0,16)
$folder=Join-Path ([IO.Directory]::CreateDirectory($OutputDirectory).FullName) $key
$assembly=Join-Path $folder 'PhoneWrapper.dll'
if(Test-Path -LiteralPath $assembly){return $assembly}
# In a folder of its own first: a build that stops halfway, or two at once, leave nothing half made behind.
$making="$folder.$PID";[void][IO.Directory]::CreateDirectory($making)
& $Psc -Mode Compile -SourcePath $source -ClassName PhoneWrapper -ClassNames @('PhoneWrapper','PhoneLibrary') -Deterministic -OutputPath (Join-Path $making 'PhoneWrapper.dll') | Out-Null
if(!(Test-Path -LiteralPath (Join-Path $making 'PhoneWrapper.dll'))){throw 'PSC did not emit the phone wrapper.'}
try{[IO.Directory]::Move($making,$folder)}catch [IO.IOException]{if(!(Test-Path -LiteralPath $assembly)){throw};Remove-Item -LiteralPath $making -Recurse}
$assembly
