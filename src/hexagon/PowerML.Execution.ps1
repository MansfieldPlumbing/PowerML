#requires -Version 7.4
# PSC's compiled HexagonExecution faculty: StepList, Weave, ProgramPlan, StepRunner and TernaryKernels. The kernel scripts of PSC's transfer/hexagon-kernels stand on it, so
# dot-source this and call it before you dot-source them.
# It is built once for each PSC.ps1 and kept beside the other faculties in build/psc.
function Import-PowerMLExecution {
    param([Parameter(Mandatory)][string]$Root)
    if('StepRunner' -as [type]){ return }
    if(-not (Get-Variable -Name Psc -Scope Script -ErrorAction Ignore) -or -not $script:Psc.Folder){ . "$Root/src/hexagon/PowerML.Psc.ps1"; $script:Psc=Import-PowerMLPsc -Root $Root }
    $file="$($script:Psc.Folder)/HexagonExecution.dll"
    if(-not (Test-Path -LiteralPath $file)){
        # In a folder of its own first, as the others: a build that stops halfway, or two at once, leave nothing half made behind.
        $making="$($script:Psc.Folder).execution.$PID"; $null=New-Item -ItemType Directory -Force -Path $making
        foreach($name in 'NativeEncoding','ElfEncoding','Hexagon'){ Copy-Item -LiteralPath "$($script:Psc.Folder)/$name.dll" -Destination $making }
        $said=& (Get-Process -Id $PID).Path -NoProfile -File $script:Psc.Path -Mode BuildFaculty -Faculty HexagonExecution -RuntimeDirectory $making 2>&1
        if(-not (Test-Path -LiteralPath "$making/HexagonExecution.dll")){ throw "PSC could not build HexagonExecution: $($said | Out-String)" }
        try{ [IO.File]::Move("$making/HexagonExecution.dll",$file) }catch [IO.IOException]{ if(-not (Test-Path -LiteralPath $file)){ throw } }
        Remove-Item -LiteralPath $making -Recurse
    }
    $null=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $file).Path)
}
