#requires -Version 7.4
# Runs in the existing Android PowerShell app. Native imports are compiled by PSC.
$ErrorActionPreference='Stop'
$marshal=[Runtime.InteropServices.Marshal]; $root=$PSScriptRoot
$lines=[Collections.Generic.List[string]]::new(); $buffers=[Collections.Generic.List[object]]::new()
$rpc=$null; $handle=0UL; $opened=$false; $argsMemory=[IntPtr]::Zero; $passed=$false; $calls=0
function Write-GateReceipt { [IO.File]::WriteAllLines((Join-Path $root 'receipt.txt'),$lines) }
try {
    $assembly=[Reflection.Assembly]::LoadFrom((Join-Path $root 'BonsaiGateDeviceImports.dll'))
    $rpc=$assembly.GetType('BonsaiGateFastRpc',$true)
    $pathKey=$marshal::StringToCoTaskMemUTF8('BONSAI_GATE')
    $pathValue=$marshal::StringToCoTaskMemUTF8($root+'/')
    $pathConfig=$marshal::AllocHGlobal(24)
    try {
        $marshal::WriteInt32($pathConfig,0,[Text.Encoding]::UTF8.GetByteCount($root+'/')+1)
        $marshal::WriteIntPtr($pathConfig,8,$pathKey);$marshal::WriteIntPtr($pathConfig,16,$pathValue)
        $pathRc=$rpc::ControlPath(5,$pathConfig,24);$lines.Add("SetPathRc=$pathRc")
        if($pathRc -ne 0){throw 'FastRPC custom path control is unsupported.'}
    } finally {$marshal::FreeHGlobal($pathConfig);$marshal::FreeCoTaskMem($pathKey);$marshal::FreeCoTaskMem($pathValue)}
    $cfg=$marshal::AllocHGlobal(8)
    try {$marshal::WriteInt32($cfg,0,3);$marshal::WriteInt32($cfg,4,1);$rc=$rpc::Control(2,$cfg,8);$lines.Add("UnsignedPdRc=$rc");if($rc -ne 0){throw 'Unsigned PD configuration failed.'}}finally{$marshal::FreeHGlobal($cfg)}
    $uri=$marshal::StringToCoTaskMemUTF8('file://BONSAI_GATE/libbonsai_gate_skel.so?bonsai_gate_skel_handle_invoke&_modver=1.0&_dom=cdsp')
    $h=$marshal::AllocHGlobal(8)
    try {
        $marshal::WriteInt64($h,0);$rc=$rpc::Open($uri,$h);$lines.Add("OpenRc=$rc");if($rc -ne 0){throw 'CDSP session open failed.'}
        $handle=[BitConverter]::ToUInt64([BitConverter]::GetBytes($marshal::ReadInt64($h)),0);$opened=$true
    }finally{$marshal::FreeHGlobal($h);$marshal::FreeCoTaskMem($uri)}
    $given=[IO.File]::ReadAllBytes((Join-Path $root 'given.bin'))
    if($given.Length -ne 1132544){throw 'Given buffer length mismatch.'}
    $plan=Import-Clixml -LiteralPath (Join-Path $root 'plan.clixml')
    $pageBytes=[int]$plan.Small; $outputAllocation=[int]([Math]::Ceiling(($pageBytes+128)/4096.0)*4096)
    $config=[BitConverter]::GetBytes([int]2); $dummy=[byte[]]::new(4)
    $sizes=@(4096,4096,1134592,4096,$outputAllocation)
    for($i=0;$i -lt 5;$i++){
        $p=$rpc::Allocate(25,0,$sizes[$i]);if($p -eq [IntPtr]::Zero){throw 'RPC allocation failed.'}
        $b=[pscustomobject]@{Pointer=$p;Bytes=$sizes[$i];Registered=$false};$buffers.Add($b)
        $fd=$rpc::ToFd($p);if($fd -lt 0){throw 'RPC backing fd unavailable.'}
        $rpc::Register($p,$sizes[$i],$fd);$b.Registered=$true
    }
    $marshal::Copy($config,0,$buffers[0].Pointer,4);$marshal::Copy($dummy,0,$buffers[1].Pointer,4)
    $marshal::Copy($given,0,$buffers[2].Pointer,$given.Length);$marshal::Copy($dummy,0,$buffers[3].Pointer,4)
    $argsMemory=$marshal::AllocHGlobal(80)
    $zero=[byte[]]::new($pageBytes)
    for($i=0;$i -lt 5;$i++){
        $marshal::WriteIntPtr($argsMemory,16*$i,$buffers[$i].Pointer)
        $length=@(4,4,$given.Length,4,$outputAllocation)[$i];$marshal::WriteInt64($argsMemory,16*$i+8,$length)
    }
    foreach($pass in 'cold','warm'){
        if([IO.File]::Exists((Join-Path $root 'stop.txt'))){throw 'Host requested stop.'}
        $marshal::Copy($zero,0,$buffers[4].Pointer,$zero.Length);[Threading.Thread]::MemoryBarrier()
        $clock=[Diagnostics.Stopwatch]::StartNew();$rc=$rpc::Invoke($handle,0x02040100,$argsMemory);$clock.Stop();$calls++
        [Threading.Thread]::MemoryBarrier();$page=[byte[]]::new($pageBytes);$marshal::Copy($buffers[4].Pointer,$page,0,$page.Length)
        $stage=[BitConverter]::ToInt32($page,36);$done=[BitConverter]::ToInt32($page,44)
        $lines.Add("Pass=$pass Rc=$rc Stage=$stage Done=$done HostMs=$($clock.Elapsed.TotalMilliseconds.ToString('R',[Globalization.CultureInfo]::InvariantCulture))")
        $lines.Add("PowerRc=$([BitConverter]::ToInt32($page,16)) Context=$([BitConverter]::ToInt32($page,20)) VtcmGranted=$([BitConverter]::ToInt32($page,24)) HvxRc=$([BitConverter]::ToInt32($page,28)) HmxRc=$([BitConverter]::ToInt32($page,32))")
        [IO.File]::WriteAllBytes((Join-Path $root "page-$pass.bin"),$page);Write-GateReceipt
        if($rc -ne 0 -or $stage -ne 7 -or $done -ne 1){throw 'Native execution did not complete.'}
    }
    $passed=$true
} catch { $lines.Add('Error='+$_.Exception.Message.Replace($root,'<test-root>').Replace("`n",' ').Replace("`r",' ')) }
finally {
    foreach($b in $buffers){try{if($b.Registered){$rpc::Register($b.Pointer,$b.Bytes,-1)};$rpc::Free($b.Pointer)}catch{$passed=$false;$lines.Add('BufferCleanupError')}}
    if($opened){$rc=$rpc::Close($handle);$lines.Add("CloseRc=$rc");if($rc -ne 0){$passed=$false}}
    if($argsMemory -ne [IntPtr]::Zero){$marshal::FreeHGlobal($argsMemory)}
    $lines.Add("Invocations=$calls ExplicitRegistrations=$($buffers.Count) ExplicitMaps=0 ImplicitFastRpcMaps=Unknown HelperLifetime=WithinInvocation")
    $lines.Add("Passed=$passed");Write-GateReceipt
}
