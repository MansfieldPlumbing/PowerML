<#
.SYNOPSIS
Has PSC compile Demucs.ps1 and says where the result is. Split-Song.ps1 calls this when it finds nothing compiled.
.DESCRIPTION
Takes about a minute for one width, once: what it makes stays in build/demucs until Demucs.ps1 or PSC changes. PSC is taken from beside this
repository, or downloaded from its own.
.PARAMETER Wide
How many bits the processor works on at once.
.PARAMETER OutDir
Makes all three widths in this folder instead, under the names that a release's bin folder has.
.EXAMPLE
./Build-Demucs.ps1 -OutDir ./bin
#>
#requires -Version 7.5
[CmdletBinding()]
param([ValidateSet(512, 256, 128)][int] $Wide = 256, [string] $OutDir)
$ErrorActionPreference = 'Stop'
$v = $PSVersionTable.PSVersion
if ($v.Major -eq 7 -and $v.Minor -lt 7) { throw 'This copy has no compiled parts, and making them takes PowerShell 7.7 or later. The download on the release page has them.' }
$root = Split-Path $PSScriptRoot; . "$root/src/hexagon/PowerML.Psc.ps1"
$psc = Get-PowerMLPsc $root; $source = Get-Content -LiteralPath "$PSScriptRoot/Demucs.ps1" -Raw
$build = "$root/build/demucs/$((Get-FileHash -LiteralPath "$PSScriptRoot/Demucs.ps1").Hash.Substring(0, 16))-$($psc.SHA256.Substring(0, 16))"; $null = [IO.Directory]::CreateDirectory($build)
$pwsh = (Get-Process -Id $PID).Path; $classes = [regex]::Matches($source, '(?m)^class (\w+)').ForEach({ $_.Groups[1].Value }) -join ','
if (-not $OutDir) { Write-Host 'Compiling Demucs with PSC, once. This takes about a minute.' }
$jobs = foreach ($bits in $(if ($OutDir) { 512, 256, 128 } else { $Wide })) {
    $dll = "$build/Demucs$bits.dll"; if (Test-Path -LiteralPath $dll) { continue }
    # The source is written for 512 bits. The other widths differ in the type's name alone.
    $folder = "$build/$PID-$bits"; $null = [IO.Directory]::CreateDirectory($folder); [IO.File]::WriteAllText("$folder/Demucs.ps1", $source.Replace('Vector512', "Vector$bits"))
    $say = "& '$($psc.Path.Replace("'", "''"))' -Mode Compile -SourcePath '$("$folder/Demucs.ps1".Replace("'", "''"))' -OutputPath '$("$folder/Demucs.dll".Replace("'", "''"))' -Deterministic -ClassName DemucsSong -ClassNames $classes"
    $run = Start-Process $pwsh -PassThru -NoNewWindow -RedirectStandardOutput "$folder/out.txt" -RedirectStandardError "$folder/err.txt" -ArgumentList '-NoProfile', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($say)))
    $null = $run.Handle; @{ Run = $run; Folder = $folder; Dll = $dll }
}
foreach ($job in $jobs) {
    $job.Run.WaitForExit()
    if (-not (Test-Path -LiteralPath "$($job.Folder)/Demucs.dll")) { throw "PSC could not compile Demucs.ps1. What it said is in $($job.Folder)" }
    Move-Item -LiteralPath "$($job.Folder)/Demucs.dll" -Destination $job.Dll -Force; Remove-Item -LiteralPath $job.Folder -Recurse
}
if (-not $OutDir) { return "$build/Demucs$Wide.dll" }
$to = (New-Item -ItemType Directory -Force -Path $OutDir).FullName
foreach ($bits in 512, 256, 128) { Copy-Item -LiteralPath "$build/Demucs$bits.dll" -Destination $to; Get-Item -LiteralPath "$to/Demucs$bits.dll" }
