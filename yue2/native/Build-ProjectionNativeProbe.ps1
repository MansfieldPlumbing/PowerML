#requires -Version 7.4
param(
    [Parameter(Mandatory)][string]$Psc,
    [Parameter(Mandatory)][string]$RuntimeDirectory,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
$null = New-Item -ItemType Directory -Path $OutputDirectory -Force
$source = [IO.File]::ReadAllText("$PSScriptRoot/ProjectionLeaf.ps1")
# The probe returns completion status. The native profile lacks a float output bridge.
$probe = @'
function Start-Yue2LeafProbe {
    [OutputType([int])]
    param()
    [byte[]]$w = 0,60,153,153,153,153,153,153,153,153,153,153,153,153,153,153,153,153
    [float[]]$x = 1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    [float[]]$y = 0,0
    $done = Set-Yue2Q4ProjectionLeaf $w $x $y 1 32
    return $done
}
'@
$path = Join-Path $OutputDirectory 'ProjectionLeafProbe.ps1'
$exe = Join-Path $OutputDirectory 'projection-leaf-native.exe'
[IO.File]::WriteAllText($path, $source + "`n" + $probe)
& $Psc -Mode NativeCil -AssemblyPath $path -MethodNames Start-Yue2LeafProbe,Set-Yue2Q4ProjectionLeaf,Get-Yue2NativeBlockScale -EntryPoint Start-Yue2LeafProbe -OutputPath $exe -RuntimeDirectory $RuntimeDirectory
if (!$? -or !(Test-Path -LiteralPath $exe)) { throw 'Native compilation failed' }
& $exe
if ($LASTEXITCODE -ne 0) { throw "Native probe exited $LASTEXITCODE" }
Get-FileHash -LiteralPath $exe -Algorithm SHA256
