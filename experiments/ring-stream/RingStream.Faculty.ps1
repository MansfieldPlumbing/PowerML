# PSC's compiled HexagonExecution faculty (StepList, Weave), which the kernel scripts of PSC's transfer/hexagon-kernels stand on since it left them. Dot-source this after the
# pinned base's Invoke-HexagonDevelopment.ps1, which sets $script:Psc, and before those scripts. It is built once for a PSC and a folder.
function Import-HexagonExecution([Parameter(Mandatory)][string]$Out) {
    if ('StepList' -as [type]) { return }
    $faculty = "$Out/HexagonExecution-$($script:Psc.SHA256.Substring(0, 8))"; $null = New-Item -ItemType Directory -Force -Path $faculty
    if (!(Test-Path -LiteralPath "$faculty/HexagonExecution.dll")) {
        foreach ($name in 'NativeEncoding', 'ElfEncoding', 'Hexagon') { Copy-Item -LiteralPath "$($script:Psc.Folder)/$name.dll" -Destination $faculty }
        $said = & ([Environment]::ProcessPath) -NoProfile -File $env:POWERML_PSC -Mode BuildFaculty -Faculty HexagonExecution -RuntimeDirectory $faculty
        if (!(Test-Path -LiteralPath "$faculty/HexagonExecution.dll")) { throw "PSC did not build HexagonExecution: $($said | Out-String)" }
    }
    $null = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath "$faculty/HexagonExecution.dll").Path)
}
