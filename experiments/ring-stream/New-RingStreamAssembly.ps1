#requires -Version 7.4
<#
.SYNOPSIS
Compiles RingStream.Library.ps1 with PSC and writes the ring stream's library with the result. No builder runs as a script, and no phone is needed.
.DESCRIPTION
Gives the files that Invoke-RingStream.ps1 expects in build/ring-stream/library: libkokoro_generator_tail_skel.so, the runner's layout, and the small files it stages beside a job. -FacultyDirectory has NativeEncoding, ElfEncoding, Hexagon and HexagonExecution of the same PSC.ps1 (Use-BuiltFaculties.ps1). The wrapper comes from that PSC checkout.
Both assemblies are kept by the SHA-256 of their sources and of PSC.ps1.
.EXAMPLE
./experiments/ring-stream/New-RingStreamAssembly.ps1 -Psc ../PSC/PSC.ps1 -FacultyDirectory $faculties -OutputDirectory ./build/ring-stream/library
#>
param([Parameter(Mandatory)][string]$Psc,[Parameter(Mandatory)][string]$FacultyDirectory,[Parameter(Mandatory)][string]$OutputDirectory,[string]$AssemblyDirectory="$PSScriptRoot/../../build/phone-wrapper")
$ErrorActionPreference='Stop';$Psc=(Resolve-Path -LiteralPath $Psc).Path;$kernels=Join-Path (Split-Path $Psc) 'transfer/hexagon-kernels'
$faculties=foreach($name in 'NativeEncoding','ElfEncoding','Hexagon','HexagonExecution'){(Resolve-Path -LiteralPath (Join-Path $FacultyDirectory "$name.dll")).Path}
$wrapper=& "$kernels/New-TypedAssembly.ps1" -Psc $Psc -Name PhoneWrapper -Source "$kernels/PhoneWrapper.ps1" -Reference $faculties -OutputDirectory $AssemblyDirectory
foreach($one in @($faculties)+$wrapper){[void][Reflection.Assembly]::LoadFrom($one)}
$source="$PSScriptRoot/RingStream.Library.ps1";$text=(Get-FileHash -LiteralPath $source).Hash+(Split-Path $wrapper -Leaf)
$folder=Join-Path (Split-Path $wrapper) ('ring-'+[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($text))).Substring(0,16))
$file=Join-Path $folder 'RingStreamLibrary.dll'
if(!(Test-Path -LiteralPath $file)){
    # The functions become static methods of a type with the source file's name, hence the copy.
    $making="$folder.$PID";[void][IO.Directory]::CreateDirectory($making);$copy=Join-Path $making 'RingStreamLibrary.ps1';Copy-Item -LiteralPath $source -Destination $copy
    & $Psc -Mode Compile -SourcePath $copy -ClassName RingStreamCalls -Deterministic -OutputPath (Join-Path $making 'RingStreamLibrary.dll') | Out-Null
    if(!(Test-Path -LiteralPath (Join-Path $making 'RingStreamLibrary.dll'))){throw 'PSC did not emit the ring stream builder.'}
    try{[IO.Directory]::Move($making,$folder)}catch [IO.IOException]{if(!(Test-Path -LiteralPath $file)){throw};Remove-Item -LiteralPath $making -Recurse}
}
$clock=[Diagnostics.Stopwatch]::StartNew()
[byte[]]$library=[Reflection.Assembly]::LoadFrom($file).GetType('RingStreamLibrary',$true)::'New-RingStreamLibrary'([HexagonCatalog]::V73())[0].Bytes;$seconds=$clock.Elapsed.TotalSeconds
$out=[IO.Directory]::CreateDirectory($OutputDirectory).FullName;$path=Join-Path $out 'libkokoro_generator_tail_skel.so';[IO.File]::WriteAllBytes($path,$library)
# What the runner reads and stages beside a job; this job reads none of the three files
[pscustomobject][ordered]@{Tiles=1;InputBytes=26624;WeightBytes=4096;ParameterBytes=4096;OutputBytes=65536L;VtcmBytes=8388608L;PcmOffset=0;Samples=32768;ResidentPayloads=$true}|Export-Clixml -LiteralPath (Join-Path $out 'runner-layout.clixml')
[IO.File]::WriteAllBytes((Join-Path $out 'tables.bin'),[byte[]]::new(4096));[IO.File]::WriteAllBytes((Join-Path $out 'weights.bin'),[byte[]]::new(4096));[IO.File]::WriteAllBytes((Join-Path $out 'activations.bin'),[byte[]]::new(26624))
[string]::Format([Globalization.CultureInfo]::InvariantCulture,'Library SHA256={0} Bytes={1} PscSHA256={2} Seconds={3:0.00}',(Get-FileHash -LiteralPath $path).Hash,$library.Length,(Get-FileHash -LiteralPath $Psc).Hash,$seconds)
