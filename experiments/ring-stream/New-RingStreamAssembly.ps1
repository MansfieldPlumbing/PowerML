#requires -Version 7.4
<#
.SYNOPSIS
Compiles RingStream.Library.ps1 with PSC and writes the ring stream's library with the result. No builder runs as a script, and no phone is needed.
.DESCRIPTION
Gives the files that Invoke-RingStream.ps1 expects in build/ring-stream/library: libkokoro_generator_tail_skel.so, the runner's layout, and the small files it stages beside a job. New-PhoneWrapperAssembly.ps1 says what -FacultyDirectory is.
The assembly is kept in a folder named by the SHA-256 of its source, of the wrapper's source and of PSC.ps1.
.EXAMPLE
./experiments/ring-stream/New-RingStreamAssembly.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory $faculties -OutputDirectory ./build/ring-stream/library
#>
param([Parameter(Mandatory)][string]$Psc,[Parameter(Mandatory)][string]$FacultyDirectory,[Parameter(Mandatory)][string]$OutputDirectory,[string]$AssemblyDirectory="$PSScriptRoot/../../build/phone-wrapper")
$ErrorActionPreference='Stop';$Psc=(Resolve-Path -LiteralPath $Psc).Path
$wrapper=& "$PSScriptRoot/../../src/hexagon/New-PhoneWrapperAssembly.ps1" -Psc $Psc -FacultyDirectory $FacultyDirectory -OutputDirectory $AssemblyDirectory
[void][Reflection.Assembly]::LoadFrom($wrapper)
$source="$PSScriptRoot/RingStream.Library.ps1";$text=(Get-FileHash -LiteralPath $source).Hash+(Split-Path (Split-Path $wrapper) -Leaf)
$folder=Join-Path (Split-Path (Split-Path $wrapper)) ('ring-'+[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($text))).Substring(0,16))
$file=Join-Path $folder 'RingStreamLibrary.dll'
if(!(Test-Path -LiteralPath $file)){
    $making="$folder.$PID";[void][IO.Directory]::CreateDirectory($making)
    & $Psc -Mode Compile -SourcePath $source -ClassName RingStreamLibrary -ClassNames @('RingStreamLibrary') -Deterministic -OutputPath (Join-Path $making 'RingStreamLibrary.dll') | Out-Null
    if(!(Test-Path -LiteralPath (Join-Path $making 'RingStreamLibrary.dll'))){throw 'PSC did not emit the ring stream builder.'}
    try{[IO.Directory]::Move($making,$folder)}catch [IO.IOException]{if(!(Test-Path -LiteralPath $file)){throw};Remove-Item -LiteralPath $making -Recurse}
}
$clock=[Diagnostics.Stopwatch]::StartNew()
[byte[]]$library=[Reflection.Assembly]::LoadFrom($file).GetType('RingStreamLibrary',$true)::Build([HexagonCatalog]::V73());$seconds=$clock.Elapsed.TotalSeconds
$out=[IO.Directory]::CreateDirectory($OutputDirectory).FullName;$path=Join-Path $out 'libkokoro_generator_tail_skel.so';[IO.File]::WriteAllBytes($path,$library)
# What the runner reads and stages beside a job; this job reads none of the three files
[pscustomobject][ordered]@{Tiles=1;InputBytes=26624;WeightBytes=4096;ParameterBytes=4096;OutputBytes=65536L;VtcmBytes=8388608L;PcmOffset=0;Samples=32768;ResidentPayloads=$true}|Export-Clixml -LiteralPath (Join-Path $out 'runner-layout.clixml')
[IO.File]::WriteAllBytes((Join-Path $out 'tables.bin'),[byte[]]::new(4096));[IO.File]::WriteAllBytes((Join-Path $out 'weights.bin'),[byte[]]::new(4096));[IO.File]::WriteAllBytes((Join-Path $out 'activations.bin'),[byte[]]::new(26624))
[string]::Format([Globalization.CultureInfo]::InvariantCulture,'Library SHA256={0} Bytes={1} PscSHA256={2} Seconds={3:0.00}',(Get-FileHash -LiteralPath $path).Hash,$library.Length,(Get-FileHash -LiteralPath $Psc).Hash,$seconds)
