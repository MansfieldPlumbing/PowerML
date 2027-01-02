#requires -Version 7.4
# PowerML uses PSC for everything about Hexagon that is not speech: the instructions, packets, the library writer, the replay that checks
# saved state, and matrix kernels. PSC compiles those parts itself, once for each PSC.ps1, and they are kept in build/psc.
# Always today's PSC: POWERML_PSC (or the older KOKOROKU_PSC) if set, a PSC folder beside this checkout, or else the newest commit on GitHub. Never pinned, so what
# was used goes on record: $script:Psc has the commit, if known, and the hash.
function Get-PowerMLPsc {
    param([Parameter(Mandatory)][string]$Root)
    $known=@($env:POWERML_PSC;$env:KOKOROKU_PSC;foreach($name in 'PSC','psc'){ Join-Path $Root "../$name/PSC.ps1" }) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if($known){
        $path=(Resolve-Path -LiteralPath $known).Path; $commit=$null
        if(Get-Command git -ErrorAction Ignore){ $said=git -C (Split-Path $path) log -1 --format=%H -- PSC.ps1 2>$null; if($LASTEXITCODE -eq 0){ $commit="$said"; if(git -C (Split-Path $path) status --porcelain -- PSC.ps1){ $commit+=' with changes' } }; $global:LASTEXITCODE=0 }
    } else {
        $commit=(Invoke-RestMethod -Uri 'https://api.github.com/repos/MansfieldPlumbing/PSC/commits/main').sha
        $path=Join-Path $Root "build/psc/source/$commit/PSC.ps1"
        if(-not (Test-Path -LiteralPath $path)){
            $null=New-Item -ItemType Directory -Force -Path (Split-Path $path); $part="$path.$PID"
            Invoke-WebRequest -Uri "https://raw.githubusercontent.com/MansfieldPlumbing/PSC/$commit/PSC.ps1" -OutFile $part; Move-Item -LiteralPath $part -Destination $path -Force
        }
    }
    [pscustomobject]@{Path=$path;Commit=$commit;SHA256=(Get-FileHash -LiteralPath $path).Hash}
}
function Get-PowerMLD3D12Compute {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)]$Psc)
    # The faculty is emitted by the same PSC revision as the model build.
    $folder=Join-Path $Root "build/psc/d3d12/$($Psc.SHA256)"
    $dll=Join-Path $folder 'D3D12Compute.dll'
    if(!(Test-Path -LiteralPath $dll)){
        $making="$folder.d3d12.$PID.$([Guid]::NewGuid().ToString('N'))"
        $null=[IO.Directory]::CreateDirectory($making)
        try{
            & $Psc.Path -Mode BuildFaculty -Faculty D3D12Compute -RuntimeDirectory $making | Out-Null
            $built=Join-Path $making 'D3D12Compute.dll'
            if(!(Test-Path -LiteralPath $built)){throw 'PSC did not produce the D3D12Compute faculty'}
            $null=[IO.Directory]::CreateDirectory($folder)
            try{Move-Item -LiteralPath $built -Destination $dll -ErrorAction Stop}
            catch{if(!(Test-Path -LiteralPath $dll)){throw}}
        }finally{if(Test-Path -LiteralPath $making){Remove-Item -LiteralPath $making -Recurse -Force}}
    }
    return $dll
}
function Import-PowerMLPsc {
    param([Parameter(Mandatory)][string]$Root)
    $psc=Get-PowerMLPsc $Root; $faculties='NativeEncoding','ElfEncoding','PacketIssue','Hexagon'
    $folder=Join-Path $Root "build/psc/$($psc.SHA256)"
    if(-not (Test-Path -LiteralPath $folder)){
        # In a folder of its own first: a build that stops halfway, or two at once, leave nothing half made behind.
        $making="$folder.$PID"; $null=New-Item -ItemType Directory -Force -Path $making; $pwsh=(Get-Process -Id $PID).Path
        # Hexagon is built on the first two, so it comes after them.
        foreach($round in @('NativeEncoding','ElfEncoding','PacketIssue'),@('Hexagon')){
            $made=@(foreach($name in $round){ Start-Process -FilePath $pwsh -PassThru -NoNewWindow -RedirectStandardOutput "$making/$name.log" -RedirectStandardError "$making/$name.err" -ArgumentList @('-NoProfile','-File',"`"$($psc.Path)`"",'-Mode','BuildFaculty','-Faculty',$name,'-RuntimeDirectory',"`"$making`"") })
            foreach($one in $made){ $null=$one.Handle; $one.WaitForExit() }
            foreach($name in $round){ if(-not (Test-Path -LiteralPath "$making/$name.dll")){ throw "PSC could not build ${name}: $(Get-Content -Raw "$making/$name.err")" } }
        }
        try{ Move-Item -LiteralPath $making -Destination $folder }catch{ if(-not (Test-Path -LiteralPath "$folder/Hexagon.dll")){ throw } }
    }
    foreach($name in $faculties){ $null=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath "$folder/$name.dll").Path) }
    $psc | Add-Member -NotePropertyName Folder -NotePropertyValue $folder -PassThru
}
