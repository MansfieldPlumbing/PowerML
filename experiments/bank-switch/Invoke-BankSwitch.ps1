#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Library, [Parameter(Mandatory)][string]$ReceiptDirectory,
      [ValidateSet(1)][int]$Sessions = 1,
      [ValidateSet(0,64,128,256)][int]$WindowMiB = 0,
      [int[]]$TargetsMiB = @(),
      [switch]$WindowOnly,
      [switch]$CopyControl,
      [switch]$CopyScale,
      [switch]$Overlap,
      [string]$SecondaryLibrary,
      [ValidateRange(20,7200)][int]$TimeoutSeconds = 90)
$ErrorActionPreference = 'Stop'
if ($Overlap) {
    if ($Sessions -ne 1 -or $WindowMiB -or $TargetsMiB.Length -or $WindowOnly -or $CopyControl -or $CopyScale -or $SecondaryLibrary -or
        [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $Library) 'blocks.txt')).Trim() -ne '16384') {
        throw 'Overlap requires the fixed 256 MiB kernel and one session.'
    }
}
elseif ([IO.File]::ReadAllText((Join-Path (Split-Path -Parent $Library) 'blocks.txt')).Trim() -eq '16384') {
    throw 'The fixed 256 MiB kernel requires explicit overlap mode.'
}
$package = 'dev.mansfieldplumbing.kokoro'
$target = 'files/bank-switch-probe-20261229'
$temp = '/data/local/tmp/bank-switch-' + [Guid]::NewGuid().ToString('N')
$owner = @(Get-Process -Name adb -ErrorAction SilentlyContinue | Where-Object {
    @(Get-NetTCPConnection -LocalPort 5037 -State Listen -OwningProcess $_.Id -ErrorAction SilentlyContinue).Count -eq 1
})
if ($owner.Count -ne 1) { throw 'Exactly one existing ADB server is required.' }
$ownerId = $owner[0].Id; $exe = $owner[0].Path; $started = $owner[0].StartTime
$binary = Get-Item -LiteralPath $exe
if ($binary.LastWriteTime -gt $started) { throw 'The existing server executable changed after startup.' }
$ownerHash = (Get-FileHash -LiteralPath $exe).Hash
$assertOwner = {
    $current = Get-Process -Id $ownerId -ErrorAction SilentlyContinue
    if (!$current -or $current.StartTime -ne $started -or $current.Path -ne $exe) { throw 'ADB server ownership changed.' }
}
& $assertOwner
$devices = @(& $exe devices 2>&1)
if ($LASTEXITCODE -ne 0) { throw 'ADB device query failed.' }
$entries = @($devices | Select-Object -Skip 1 | Where-Object { $_ -match '^\S+\s+device\s*$' })
if ($entries.Count -ne 1) { throw 'Exactly one authorized device is required.' }
$serial = ($entries[0] -split '\s+')[0]
$adb = { param([string[]]$Arguments)
    & $assertOwner
    $result = @(& $exe -s $serial @Arguments 2>&1); $rc = $LASTEXITCODE
    & $assertOwner
    if ($rc -ne 0) { throw "ADB operation $($Arguments[0]) failed with code $rc." }
    $result
}
$shell = { param([string]$Command) & $adb @('shell',$Command) }
$baseline = @(& $shell 'getprop ro.soc.model; getprop ro.product.model; getprop ro.build.fingerprint; getprop ro.build.version.release; getprop ro.build.version.security_patch; uname -r; grep -E "^(MemTotal|MemAvailable|SwapFree):" /proc/meminfo; dumpsys thermalservice | grep "Thermal Status:"')
if ($baseline[0].Trim() -ne 'SM8550') { throw 'The attached device is not SM8550.' }
$thermal = @($baseline | Where-Object { $_ -match 'Thermal Status:' })
if ($thermal.Count -ne 1 -or $thermal[0] -notmatch 'Thermal Status:\s*0\s*$') { throw 'Thermal status is not normal.' }
$memory = @($baseline | Where-Object { $_ -match '^MemAvailable:' })
$minimumKiB = if ($Overlap) { 3145728L } elseif ($WindowMiB) { 2097152L } else { 1048576L }
if ($memory.Count -ne 1 -or [long](($memory[0] -split '\s+')[1]) -lt $minimumKiB) { throw 'Initial memory safety reserve unavailable.' }
$clear = @(& $shell "if pidof $package >/dev/null || run-as $package test -e files/Start.ps1 || run-as $package test -e files/PROFILE.PS1 || run-as $package test -e $target; then echo busy; else echo clear; fi")
if (($clear -join '').Trim() -ne 'clear') { throw 'App or test startup paths are already in use.' }
if (!(Test-Path -LiteralPath $Library)) { throw 'Library missing.' }
[void][IO.Directory]::CreateDirectory($ReceiptDirectory)
$sessionFile = Join-Path $ReceiptDirectory 'sessions.txt'
[IO.File]::WriteAllText($sessionFile,[string]$Sessions)
$libraryDirectory = Split-Path -Parent $Library
$digestPath = Join-Path $libraryDirectory 'digest.txt'
$digest = (Test-Path -LiteralPath $digestPath) -and [IO.File]::ReadAllText($digestPath).Trim() -eq '1'
$invalidatePath = Join-Path $libraryDirectory 'invalidate.txt'
$invalidate = (Test-Path -LiteralPath $invalidatePath) -and [IO.File]::ReadAllText($invalidatePath).Trim() -eq '1'
if ($CopyControl -and (!$invalidate -or $WindowMiB -ne 64 -or $TargetsMiB.Count -ne 1 -or $TargetsMiB[0] -ne 256 -or !$WindowOnly)) {
    throw 'Copy control requires an invalidating kernel and a window-only 4 × 64 MiB test.'
}
if ($CopyScale -and (!$invalidate -or !$WindowOnly -or !$WindowMiB -or $CopyControl)) { throw 'Copy scale requires an invalidating kernel and window-only mode.' }
if ($SecondaryLibrary) {
    if ($WindowMiB -or !$digest -or $Sessions -ne 1 -or !(Test-Path -LiteralPath $SecondaryLibrary)) { throw 'Invalid multi-entry configuration.' }
    foreach ($dir in $libraryDirectory,(Split-Path -Parent $SecondaryLibrary)) {
        if ([IO.File]::ReadAllText((Join-Path $dir 'activation-cache.txt')).Trim() -ne '1') { throw 'Multi-entry kernels require activation cache maintenance.' }
    }
}
$log = [Collections.Generic.List[string]]::new()
$log.Add("OwnerSHA256=$ownerHash"); foreach ($line in $baseline) { $log.Add([string]$line) }
$files = @(
    @((Join-Path $PSScriptRoot 'Probe.ps1'),'Probe.ps1'),
    @((Join-Path $PSScriptRoot 'Start.ps1'),'Start.ps1'),
    @((Join-Path $PSScriptRoot 'BankSwitch.Reference.ps1'),'BankSwitch.Reference.ps1'),
    @((Join-Path $PSScriptRoot 'BankSwitch.Mapping.ps1'),'BankSwitch.Mapping.ps1'),
    @($sessionFile,'sessions.txt'),
    @((Join-Path (Split-Path -Parent $Library) 'blocks.txt'),'blocks.txt'),
    @((Join-Path $PSScriptRoot '../../src/runspace/Native.Binding.psm1'),'Native.Binding.psm1'),
    @((Join-Path $PSScriptRoot '../../src/runspace/KokoroGeneratorTailProbe.ps1'),'KokoroGeneratorTailProbe.ps1'),
    @((Resolve-Path -LiteralPath $Library).Path,'libbank_switch_probe_skel.so')
)
if ($Overlap) {
    $files += ,@((Join-Path $PSScriptRoot 'BankSwitch.Overlap.ps1'),'BankSwitch.Overlap.ps1')
    $files += ,@((Join-Path $PSScriptRoot 'BankSwitch.Windows.ps1'),'BankSwitch.Windows.ps1')
    $manifestPath = Join-Path $libraryDirectory 'overlap-manifest.txt'
    $manifest = [IO.File]::ReadAllLines($manifestPath)
    foreach ($line in $manifest) {
        if ($line -match '^Source:(.+)=([A-F0-9]{64})$') {
            $sourcePath = if ($Matches[1].Contains('/')) { Join-Path $PSScriptRoot "../../$($Matches[1])" } else { Join-Path $PSScriptRoot $Matches[1] }
            if ((Get-FileHash -LiteralPath $sourcePath).Hash -ne $Matches[2]) { throw 'The native build source changed after emission.' }
        } elseif ($line -match '^Data:(.+)=([A-F0-9]{64})$') {
            if ((Get-FileHash -LiteralPath (Join-Path $libraryDirectory $Matches[1])).Hash -ne $Matches[2]) { throw 'The generated data changed after emission.' }
        } elseif ($line -match '^ElfSHA256=([A-F0-9]{64})$') {
            if ((Get-FileHash -LiteralPath $Library).Hash -ne $Matches[1]) { throw 'The native library changed after emission.' }
        }
    }
    $files += ,@($manifestPath,'overlap-manifest.txt')
    foreach ($bank in 0,1) {
        foreach ($kind in 'weights','expected') {
            $name = "overlap-$kind-$bank.bin"
            $files += ,@((Join-Path $libraryDirectory $name),$name)
        }
    }
}
$digestFile = Join-Path $ReceiptDirectory 'digest.txt'
[IO.File]::WriteAllText($digestFile,[string][int]$digest)
$files += ,@($digestFile,'digest.txt')
if ($digest) { $files += ,@((Join-Path $libraryDirectory 'reference.bin'),'reference.bin') }
$windowFile = Join-Path $ReceiptDirectory 'window.txt'
[IO.File]::WriteAllText($windowFile,[string]$WindowMiB)
$files += ,@($windowFile,'window.txt')
$multiFile = Join-Path $ReceiptDirectory 'multi.txt'
[IO.File]::WriteAllText($multiFile,[string][int][bool]$SecondaryLibrary)
$files += ,@($multiFile,'multi.txt')
if ($SecondaryLibrary) {
    $files += ,@((Join-Path $PSScriptRoot 'BankSwitch.MultiEntry.ps1'),'BankSwitch.MultiEntry.ps1')
    $files += ,@((Resolve-Path -LiteralPath $SecondaryLibrary).Path,'libbank_switch_secondary_skel.so')
    $files += ,@((Join-Path (Split-Path -Parent $SecondaryLibrary) 'state-reference.bin'),'state-reference.bin')
}
if ($WindowMiB) {
    if (!$digest -or $Sessions -ne 1 -or !$TargetsMiB.Length) { throw 'Window mode requires the digest kernel, default session, and targets.' }
    $targetFile = Join-Path $ReceiptDirectory 'targets.txt'
    [IO.File]::WriteAllText($targetFile,($TargetsMiB -join ','))
    $files += ,@($targetFile,'targets.txt')
    $surveyFile = Join-Path $ReceiptDirectory 'survey.txt'
    [IO.File]::WriteAllText($surveyFile,[string][int](!$WindowOnly))
    $files += ,@($surveyFile,'survey.txt')
    $copyFile = Join-Path $ReceiptDirectory 'copy.txt'
    $copyMode = if ($CopyScale) { 2 } elseif ($CopyControl) { 1 } else { 0 }
    [IO.File]::WriteAllText($copyFile,[string]$copyMode)
    $files += ,@($copyFile,'copy.txt')
    $files += ,@((Join-Path $PSScriptRoot 'BankSwitch.ScaleReference.ps1'),'BankSwitch.ScaleReference.ps1')
    $files += ,@((Join-Path $PSScriptRoot 'BankSwitch.Mapper.ps1'),'BankSwitch.Mapper.ps1')
    $files += ,@((Join-Path $PSScriptRoot 'BankSwitch.Windows.ps1'),'BankSwitch.Windows.ps1')
}
$created = $false; $tempCreated = $false; $startup = $false; $launchedPid = $null
$healthSamples = 0; $minimumAvailableKiB = [long]::MaxValue; $maxThermalStatus = 0
$failure = $null; $receipt = ''; $cleanupFailed = $false
$readForCleanup = { param([string]$Command)
    for ($attempt=0; $attempt -lt 5; $attempt++) {
        try { return @(& $shell $Command) }
        catch { if ($attempt -eq 4) { throw }; Start-Sleep -Seconds 1 }
    }
}
$startHash = (Get-FileHash -LiteralPath $files[1][0]).Hash.ToLowerInvariant()
foreach ($file in $files) { $log.Add("Artifact=$($file[1]) SHA256=$((Get-FileHash -LiteralPath $file[0]).Hash)") }
try {
    $null = & $shell "run-as $package mkdir $target"; $created = $true
    $null = & $shell "mkdir $temp"; $tempCreated = $true
    foreach ($file in $files) {
        $name = $file[1]; $hash = (Get-FileHash -LiteralPath $file[0]).Hash.ToLowerInvariant()
        $null = & $adb @('push',$file[0],"$temp/$name")
        $null = & $shell "run-as $package cp $temp/$name $target/$name"
        $remoteHash = ((& $shell "run-as $package sha256sum $target/$name") -join '').Split(' ')[0]
        if ($remoteHash -ne $hash) { throw "Staging hash mismatch for $name." }
    }
    $again = @(& $shell "if pidof $package >/dev/null || run-as $package test -e files/Start.ps1 || run-as $package test -e files/PROFILE.PS1; then echo busy; else echo clear; fi")
    if (($again -join '').Trim() -ne 'clear') { throw 'App state changed before launch.' }
    $startup = $true
    $null = & $shell "run-as $package cp $target/Start.ps1 files/Start.ps1 && run-as $package cp $target/Start.ps1 files/PROFILE.PS1"
    $null = & $shell "monkey -p $package -c android.intent.category.LAUNCHER 1"
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Seconds 2
        $pidText = ((& $shell "pidof $package || true") -join '').Trim()
        if (!$launchedPid -and $pidText -match '^\d+$') { $launchedPid = $pidText }
        if ($launchedPid -and $pidText -and $pidText -ne $launchedPid) { throw 'App process changed during test.' }
        $health = @(& $shell 'grep "^MemAvailable:" /proc/meminfo; dumpsys thermalservice | grep "Thermal Status:"')
        $available = @($health | Where-Object { $_ -match '^MemAvailable:' })
        $normal = @($health | Where-Object { $_ -match 'Thermal Status:\s*0\s*$' })
        $thermalLine = @($health | Where-Object { $_ -match 'Thermal Status:\s*(\d+)' })
        if ($available.Count -eq 1 -and $thermalLine.Count -eq 1) {
            $healthSamples++
            $minimumAvailableKiB = [math]::Min($minimumAvailableKiB,[long](($available[0] -split '\s+')[1]))
            if ($thermalLine[0] -match 'Thermal Status:\s*(\d+)') { $maxThermalStatus = [math]::Max($maxThermalStatus,[int]$Matches[1]) }
        }
        if ($available.Count -ne 1 -or [long](($available[0] -split '\s+')[1]) -lt $minimumKiB -or $normal.Count -ne 1) {
            $log.Add('Stopped=MemoryOrThermal')
            $null = & $shell "run-as $package touch $target/stop.txt"
            $grace = [Diagnostics.Stopwatch]::StartNew()
            do {
                Start-Sleep -Seconds 2
                $receipt = ((& $shell "run-as $package cat $target/receipt.txt 2>/dev/null || true") -join "`n")
            } while ($receipt -notmatch '(?m)^Passed=' -and $grace.Elapsed.TotalSeconds -lt 30)
            throw 'Memory or thermal safety gate failed.'
        }
        $receipt = ((& $shell "run-as $package cat $target/receipt.txt 2>/dev/null || true") -join "`n")
    } while ($receipt -notmatch '(?m)^Passed=' -and $watch.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    $log.Add($receipt)
    if ($Sessions -eq 0) {
        if ($receipt -notmatch '(?m)^ProbeCompleted=True\s*$' -or $receipt -notmatch '(?m)^ReservationRc=(-?\d+)') { throw 'Reservation probe did not complete cleanly.' }
        $reserveRc = [int]$Matches[1]
        if ($reserveRc -eq 0 -and ($receipt -notmatch '(?m)^ReservationRc=0 .*OpenRc=0 CloseRc=0\s*$' -or $receipt -notmatch '(?m)^CloseRc=0\s*$')) {
            throw 'A reserved session did not open and close cleanly.'
        }
    } elseif ($receipt -notmatch '(?m)^Passed=True\s*$') { throw 'Device HMX verification did not pass.' }
} catch {
    $failure = $_
    $log.Add('RunError=' + $_.Exception.Message.Replace($exe,'<owner>').Replace($serial,'<device>'))
    if ($startup) {
        try { $null = & $readForCleanup "run-as $package touch $target/stop.txt" }
        catch { $log.Add('StopSignalUnavailable=True') }
        if ($receipt -notmatch '(?m)^Passed=') {
            $grace = [Diagnostics.Stopwatch]::StartNew()
            do {
                try { $receipt = ((& $readForCleanup "run-as $package cat $target/receipt.txt 2>/dev/null || true") -join "`n") }
                catch { break }
                if ($receipt -match '(?m)^Passed=') { break }
                Start-Sleep -Seconds 2
            } while ($grace.Elapsed.TotalSeconds -lt 30)
        }
    }
} finally {
    if ($receipt -and !$log.Contains($receipt)) { $log.Add($receipt) }
    if ($startup) {
        foreach ($name in 'files/Start.ps1','files/PROFILE.PS1') {
            try {
                $hash = ((& $readForCleanup "run-as $package sha256sum $name 2>/dev/null || true") -join '').Split(' ')[0]
                if ($hash -eq $startHash) { $null = & $shell "run-as $package rm $name" }
                elseif ($hash) { throw 'Startup hash changed.' }
            } catch { $cleanupFailed = $true; $log.Add("CleanupConflict=$name") }
        }
        try {
            $currentPid = ((& $readForCleanup "pidof $package || true") -join '').Trim()
            if ($launchedPid -and $currentPid -eq $launchedPid) { $null = & $shell "am force-stop $package" }
            elseif ($currentPid) { throw 'App process ownership is unconfirmed.' }
        } catch { $cleanupFailed = $true; $log.Add('CleanupConflict=AppProcess') }
    }
    if ($created) {
        try {
            $pidRemaining = ((& $readForCleanup "pidof $package || true") -join '').Trim()
            if ($pidRemaining) { throw 'App still active.' }
            $null = & $shell "run-as $package rm -r $target"
        } catch { $cleanupFailed = $true; $log.Add('CleanupConflict=TestDirectory') }
    }
    if ($tempCreated) {
        try { $null = & $shell "rm -r $temp" }
        catch { $cleanupFailed = $true; $log.Add('CleanupConflict=TempDirectory') }
    }
    try {
        $after = @(& $readForCleanup 'grep -E "^(MemTotal|MemAvailable|SwapFree):" /proc/meminfo; dumpsys thermalservice | grep "Thermal Status:"')
        foreach ($line in $after) { $log.Add('After=' + [string]$line) }
    } catch { $cleanupFailed = $true; $log.Add('After=Unavailable') }
    $log.Add("HealthSamples=$healthSamples MinimumAvailableKiB=$minimumAvailableKiB MaxThermalStatus=$maxThermalStatus")
    try {
        $clean = ((& $readForCleanup "if pidof $package >/dev/null || run-as $package test -e files/Start.ps1 || run-as $package test -e files/PROFILE.PS1 || run-as $package test -e $target; then echo busy; else echo clear; fi") -join '').Trim()
        $log.Add("AppPathsAfter=$clean"); if ($clean -ne 'clear') { $cleanupFailed = $true }
        & $assertOwner; $log.Add('OwnerRetained=True')
    } catch { $cleanupFailed = $true; $log.Add('OwnerOrPathsAfter=Unavailable') }
    $log.Add("CleanupFailed=$cleanupFailed")
    [IO.File]::WriteAllLines((Join-Path $ReceiptDirectory 'device-receipt.txt'),$log)
}
if ($failure) { throw $failure }
if ($cleanupFailed) { throw 'Test cleanup requires inspection. See device receipt.' }
