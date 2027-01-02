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
.PARAMETER Zip
Makes the download for a release here: a zip file with the command, all three widths, the page about it and the licences. The same sources
always give the same file.
.EXAMPLE
./Build-Demucs.ps1 -OutDir ./bin
.EXAMPLE
./Build-Demucs.ps1 -Zip ../build/Split-Song.zip
#>
#requires -Version 7.5
[CmdletBinding()]
param([ValidateSet(512, 256, 128)][int] $Wide = 256, [string] $OutDir, [string] $Zip)
$ErrorActionPreference = 'Stop'
if ($Zip) {
    $made = & $PSCommandPath -OutDir (Join-Path (Split-Path $PSScriptRoot) 'build/demucs/bin'); $Zip = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Zip)
    $files = [ordered]@{}; foreach ($name in 'Split-Song.ps1', 'Split-Song.cmd', 'README.md') { $files[$name] = "$PSScriptRoot/$name" }
    foreach ($name in 'LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md') { $files[$name] = Join-Path (Split-Path $PSScriptRoot) $name }; foreach ($dll in $made) { $files["bin/$($dll.Name)"] = $dll.FullName }
    $null = [IO.Directory]::CreateDirectory((Split-Path $Zip)); $out = [IO.Compression.ZipArchive]::new([IO.File]::Create($Zip), 'Create')
    try {
        foreach ($name in $files.Keys) {
            $bytes = [IO.File]::ReadAllBytes($files[$name]); if ($name -notlike '*.dll') { $bytes = [Text.UTF8Encoding]::new($false).GetBytes([Text.Encoding]::UTF8.GetString($bytes).Replace("`r`n", "`n").Replace("`n", "`r`n")) }
            $entry = $out.CreateEntry("Split-Song/$name"); $entry.LastWriteTime = [DateTimeOffset]::new(2026, 1, 1, 0, 0, 0, [TimeSpan]::Zero); $to = $entry.Open(); $to.Write($bytes, 0, $bytes.Length); $to.Dispose()
        }
    } finally { $out.Dispose() }
    return Get-FileHash -LiteralPath $Zip
}
$v = $PSVersionTable.PSVersion
if ($v.Major -eq 7 -and $v.Minor -lt 7) { throw 'This copy has no compiled parts, and making them takes PowerShell 7.7 or later. The download on the release page has them.' }
$root = Split-Path $PSScriptRoot; . "$root/src/hexagon/PowerML.Psc.ps1"
$psc = Get-PowerMLPsc $root; $source = Get-Content -LiteralPath "$PSScriptRoot/Demucs.ps1" -Raw
$compute = Get-PowerMLD3D12Compute -Root $root -Psc $psc
$build = "$root/build/demucs/$((Get-FileHash -LiteralPath "$PSScriptRoot/Demucs.ps1").Hash.Substring(0, 16))-$($psc.SHA256.Substring(0, 16))"; $null = [IO.Directory]::CreateDirectory($build)
$pwsh = (Get-Process -Id $PID).Path; $classes = [regex]::Matches($source, '(?m)^class (\w+)').ForEach({ $_.Groups[1].Value }) -join ','
if (-not $OutDir) { Write-Host 'Compiling Demucs with PSC, once. This takes about a minute.' }
$jobs = foreach ($bits in $(if ($OutDir) { 512, 256, 128 } else { $Wide })) {
    $dll = "$build/Demucs$bits.dll"; if (Test-Path -LiteralPath $dll) { continue }
    # The source is written for 512 bits. The other widths differ in the type's name alone.
    $folder = "$build/$PID-$bits"; $null = [IO.Directory]::CreateDirectory($folder); [IO.File]::WriteAllText("$folder/Demucs.ps1", $source.Replace('Vector512', "Vector$bits"))
    $say = "`$null=[Reflection.Assembly]::LoadFrom('$($compute.Replace("'", "''"))'); & '$($psc.Path.Replace("'", "''"))' -Mode Compile -SourcePath '$("$folder/Demucs.ps1".Replace("'", "''"))' -OutputPath '$("$folder/Demucs.dll".Replace("'", "''"))' -ContractReferences '$($compute.Replace("'", "''"))' -Deterministic -ClassName DemucsSong -ClassNames $classes"
    $run = Start-Process $pwsh -PassThru -NoNewWindow -RedirectStandardOutput "$folder/out.txt" -RedirectStandardError "$folder/err.txt" -ArgumentList '-NoProfile', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($say)))
    $null = $run.Handle; @{ Run = $run; Folder = $folder; Dll = $dll }
}
foreach ($job in $jobs) {
    $job.Run.WaitForExit()
    if (-not (Test-Path -LiteralPath "$($job.Folder)/Demucs.dll")) { throw "PSC could not compile Demucs.ps1. What it said is in $($job.Folder)" }
    Move-Item -LiteralPath "$($job.Folder)/Demucs.dll" -Destination $job.Dll -Force; Remove-Item -LiteralPath $job.Folder -Recurse
}
Copy-Item -LiteralPath $compute -Destination "$build/D3D12Compute.dll" -Force
if (-not $OutDir) { return "$build/Demucs$Wide.dll" }
$to = (New-Item -ItemType Directory -Force -Path $OutDir).FullName
foreach ($bits in 512, 256, 128) { Copy-Item -LiteralPath "$build/Demucs$bits.dll" -Destination $to; Get-Item -LiteralPath "$to/Demucs$bits.dll" }
Copy-Item -LiteralPath "$build/D3D12Compute.dll" -Destination $to
Get-Item -LiteralPath "$to/D3D12Compute.dll"
