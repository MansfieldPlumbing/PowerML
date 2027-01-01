#requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AdbScript,[Parameter(Mandatory)][hashtable]$Transport,
    [Parameter(Mandatory)][string]$Package,[Parameter(Mandatory)][string]$EmissionDirectory,
    [Parameter(Mandatory)][string]$ImportsAssembly,[Parameter(Mandatory)][string]$ResultDirectory,
    [ValidateRange(30,1800)][int]$TimeoutSeconds=600)
$ErrorActionPreference='Stop'
if($Package -notmatch '^[A-Za-z0-9_.]+$'){throw 'Invalid Android package.'}
if(Test-Path -LiteralPath $ResultDirectory){throw 'Choose a new result directory.'}
$plan=Import-Clixml -LiteralPath (Join-Path $EmissionDirectory 'plan.clixml')
$lib=Join-Path $EmissionDirectory 'libbonsai_gate_skel.so'
if((Get-FileHash -LiteralPath $lib).Hash -cne $plan.LibrarySHA256){throw 'Native library digest mismatch.'}
$files=[ordered]@{'Start.ps1'=(Join-Path $PSScriptRoot 'Start.BonsaiGate.ps1');
    'Test-BonsaiGateDevice.ps1'=(Join-Path $PSScriptRoot 'Test-BonsaiGateDevice.ps1');
    'BonsaiGateDeviceImports.dll'=$ImportsAssembly;'libbonsai_gate_skel.so'=$lib;'given.bin'=(Join-Path $EmissionDirectory 'given.bin');
    'plan.clixml'=(Join-Path $EmissionDirectory 'plan.clixml')}
$null=[IO.Directory]::CreateDirectory($ResultDirectory)
$temp='/data/local/tmp/bonsai-gate-'+[guid]::NewGuid().ToString('N'); $target='files/bonsai-gate-resident'
$created=$false;$tempCreated=$false;$started=$false;$appPid='';$receipt='';$failure=$null
function Invoke-GateShell([string]$Command){
    $r=& $AdbScript shell @Transport $Command
    if($r.ExitCode -ne 0){throw "Device shell failed with exit $($r.ExitCode)."};[string]$r.Stdout
}
try {
    $model=(Invoke-GateShell 'getprop ro.product.model').Trim();$soc=(Invoke-GateShell 'getprop ro.soc.model').Trim()
    if($model -ne 'CPH2451' -or $soc -ne 'SM8550'){throw 'Unexpected device.'}
    $health=Invoke-GateShell 'grep "^MemAvailable:" /proc/meminfo; dumpsys thermalservice | grep "Thermal Status:"'
    if($health -notmatch 'MemAvailable:\s*(\d+)' -or [long]$Matches[1] -lt 3145728 -or $health -notmatch 'Thermal Status:\s*0\s*$'){throw 'Device headroom or thermal state is insufficient.'}
    $clear=(Invoke-GateShell "if pidof $Package >/dev/null || run-as $Package test -e files/Start.ps1 || run-as $Package test -e files/PROFILE.PS1 || run-as $Package test -e $target; then echo busy; else echo clear; fi").Trim()
    if($clear -ne 'clear'){throw 'Application or target paths are already in use.'}
    $null=Invoke-GateShell "run-as $Package mkdir $target";$created=$true
    $null=Invoke-GateShell "mkdir $temp";$tempCreated=$true
    foreach($name in $files.Keys){
        $path=$files[$name];$hash=(Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
        $null=& $AdbScript push @Transport $path "$temp/$name"
        $null=Invoke-GateShell "run-as $Package cp $temp/$name $target/$name"
        $remote=((Invoke-GateShell "run-as $Package sha256sum $target/$name").Trim() -split '\s+')[0]
        if($remote -cne $hash){throw "Staged digest mismatch for $name."}
    }
    $clear=(Invoke-GateShell "if pidof $Package >/dev/null || run-as $Package test -e files/Start.ps1 || run-as $Package test -e files/PROFILE.PS1; then echo busy; else echo clear; fi").Trim()
    if($clear -ne 'clear'){throw 'Application startup changed before launch.'}
    $started=$true
    $null=Invoke-GateShell "run-as $Package cp $target/Start.ps1 files/Start.ps1 && run-as $Package cp $target/Start.ps1 files/PROFILE.PS1"
    $null=Invoke-GateShell "monkey -p $Package -c android.intent.category.LAUNCHER 1"
    $watch=[Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Seconds 3
        $p=(Invoke-GateShell "pidof $Package || true").Trim()
        if(!$appPid -and $p -match '^\d+$'){$appPid=$p}
        if($appPid -and $p -and $p -ne $appPid){throw 'Application process changed.'}
        $health=Invoke-GateShell 'grep "^MemAvailable:" /proc/meminfo; dumpsys thermalservice | grep "Thermal Status:"'
        if($health -notmatch 'MemAvailable:\s*(\d+)' -or [long]$Matches[1] -lt 2097152 -or $health -notmatch 'Thermal Status:\s*0\s*$'){throw 'Device headroom or thermal reserve reached.'}
        $receipt=Invoke-GateShell "run-as $Package cat $target/receipt.txt 2>/dev/null || true"
    }while($receipt -notmatch '(?m)^Passed=' -and $watch.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    [IO.File]::WriteAllText((Join-Path $ResultDirectory 'receipt.txt'),$receipt)
    foreach($pass in 'cold','warm'){
        $name="page-$pass.bin"
        if((Invoke-GateShell "run-as $Package test -f $target/$name && echo yes || echo no").Trim() -eq 'yes'){
            $null=Invoke-GateShell "run-as $Package cat $target/$name > $temp/$name"
            $null=& $AdbScript pull @Transport "$temp/$name" (Join-Path $ResultDirectory $name)
        }
    }
    if($receipt -notmatch '(?m)^Passed=True\s*$'){throw 'Device test did not complete successfully.'}
}catch{$failure=$_}
finally {
    if($started){
        try{
            if($receipt -notmatch '(?m)^Passed='){
                $null=Invoke-GateShell "run-as $Package touch $target/stop.txt"
                $grace=[Diagnostics.Stopwatch]::StartNew()
                do{Start-Sleep -Seconds 2;$receipt=Invoke-GateShell "run-as $Package cat $target/receipt.txt 2>/dev/null || true"}while($receipt -notmatch '(?m)^Passed=' -and $grace.Elapsed.TotalSeconds -lt 30)
            }
            $hash=(Get-FileHash -LiteralPath $files['Start.ps1']).Hash.ToLowerInvariant()
            foreach($name in 'files/Start.ps1','files/PROFILE.PS1'){
                $actual=((Invoke-GateShell "run-as $Package sha256sum $name 2>/dev/null || true").Trim() -split '\s+')[0]
                if($actual -eq $hash){$null=Invoke-GateShell "run-as $Package rm $name"}elseif($actual){throw 'Startup file changed.'}
            }
            $p=(Invoke-GateShell "pidof $Package || true").Trim()
            if($appPid -and $p -eq $appPid){$null=Invoke-GateShell "am force-stop $Package"}elseif($p){throw 'Application process ownership unconfirmed.'}
        }catch{$failure=$_}
    }
    if($created){try{if((Invoke-GateShell "pidof $Package || true").Trim()){throw 'Application still active.'};$null=Invoke-GateShell "run-as $Package rm -r $target"}catch{$failure=$_}}
    if($tempCreated){try{$null=Invoke-GateShell "rm -r $temp"}catch{$failure=$_}}
}
if($failure){throw $failure}
[pscustomobject]@{Receipt=(Join-Path $ResultDirectory 'receipt.txt');Cold=(Join-Path $ResultDirectory 'page-cold.bin');Warm=(Join-Path $ResultDirectory 'page-warm.bin')}
