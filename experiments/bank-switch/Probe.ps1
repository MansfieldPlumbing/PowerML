#requires -Version 7.4
# Test-only CDSP probe. Weights are immutable after the existing FastRPC binding maps them.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$receipt = Join-Path $root 'receipt.txt'
$lines = [Collections.Generic.List[string]]::new()
$lines.Add('Experiment=BankSwitch')
$lines.Add("Started=$([DateTime]::UtcNow.ToString('o'))")
[IO.File]::WriteAllLines($receipt,$lines)
$maps = [Collections.Generic.List[object]]::new()
$pins = [Collections.Generic.List[object]]::new()
$native = [IntPtr]::Zero
$argsMemory = [IntPtr]::Zero
$opened = $false
$passed = $false
$Marshal = [Runtime.InteropServices.Marshal]
try {
    $binding = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Native.Binding.psm1'), [ref]$null, [ref]$null)
    $abi = $binding.GetScriptBlock().InvokeReturnAsIs(@())
    . (Join-Path $root 'BankSwitch.Reference.ps1')
    . (Join-Path $root 'BankSwitch.Mapping.ps1')
    $blocks = [int][IO.File]::ReadAllText((Join-Path $root 'blocks.txt'))
    if ($blocks -lt 1 -or ($blocks -gt 64 -and $blocks -ne 16384)) { throw 'Invalid fixed block count.' }
    $digest = [int][IO.File]::ReadAllText((Join-Path $root 'digest.txt')) -eq 1
    if ($digest -and $blocks -ne 64) { throw 'Digest test requires 64 blocks.' }
    $sessionCount = [int][IO.File]::ReadAllText((Join-Path $root 'sessions.txt'))
    if ($sessionCount -ne 1) { throw 'This probe requires one default CDSP session.' }
    $search = $root + ';/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp'
    . (Join-Path $root 'KokoroGeneratorTailProbe.ps1') -BindingsOnly
    Set-KokoroNativeSearchPath -Abi $abi -Search $search
    $native = [Runtime.InteropServices.NativeLibrary]::Load('libcdsprpc.so')
    $lines.Add('SearchPathScope=OwnedAppProcess')

    $control = & $abi.BindExport $native 'remote_session_control' ([int]) ([type[]]@([uint32],[IntPtr],[uint32]))
    $open = & $abi.BindExport $native 'remote_handle64_open' ([int]) ([type[]]@([IntPtr],([uint64]).MakeByRefType()))
    $invoke = & $abi.BindExport $native 'remote_handle64_invoke' ([int]) ([type[]]@([uint64],[uint32],[IntPtr]))
    $close = & $abi.BindExport $native 'remote_handle64_close' ([int]) ([type[]]@([uint64]))
    $cfg = $Marshal::AllocHGlobal(8)
    try {
        $Marshal::WriteInt32($cfg,0,3); $Marshal::WriteInt32($cfg,4,1)
        $rc = $control.Invoke(2,$cfg,8); $lines.Add("UnsignedPdRc=$rc")
        if ($rc -ne 0) { throw 'Unsigned PD configuration failed.' }
    } finally { $Marshal::FreeHGlobal($cfg) }
    $uri = [Text.Encoding]::UTF8.GetBytes('file:///libbank_switch_probe_skel.so?bank_switch_probe_skel_handle_invoke&_modver=1.0&_dom=cdsp' + [char]0)
    $g = [Runtime.InteropServices.GCHandle]::Alloc($uri, [Runtime.InteropServices.GCHandleType]::Pinned)
    try { $openArgs = [object[]]@($g.AddrOfPinnedObject(),[uint64]0); $rc = $open.DynamicInvoke($openArgs) }
    finally { $g.Free() }
    $lines.Add("OpenRc=$rc"); if ($rc -ne 0) { throw 'FastRPC open failed.' }
    $handle = [uint64]$openArgs[1]; $opened = $true
    if ($blocks -eq 16384) {
        . (Join-Path $root 'BankSwitch.Overlap.ps1')
        Invoke-BankSwitchOverlap -Abi $abi -Native $native -Handle $handle -Root $root -Lines $lines
        $passed = $true
        return
    }
    # The pointwise kernel reads eight 2 KiB panels for each 128-channel tile.
    $act = New-BankSwitchActivation
    $tables = [byte[]]::new(1024)
    for ($o=0; $o -lt 128; $o++) { [BitConverter]::GetBytes([int]0x6000).CopyTo($tables,($o -shr 5)*256 + ($o -band 31)*4) }
    $tableMaps = [Collections.Generic.List[object]]::new()
    $tableMap = & $abi.NewSharedPayload $native $tables; $maps.Add($tableMap); $tableMaps.Add($tableMap)
    $multi = [int][IO.File]::ReadAllText((Join-Path $root 'multi.txt')) -eq 1
    if ($multi) {
        . (Join-Path $root 'BankSwitch.MultiEntry.ps1')
        Invoke-BankSwitchMultiEntry -Abi $abi -Native $native -Primary $handle -Invoke $invoke -Open $open -Close $close -TableMap $tableMap -Root $root -Lines $lines
        $passed = $true
        return
    }
    $windowMiB = [int][IO.File]::ReadAllText((Join-Path $root 'window.txt'))
    if ($windowMiB) {
        if (!$digest) { throw 'Window tests require the native digest kernel.' }
        . (Join-Path $root 'BankSwitch.ScaleReference.ps1')
        . (Join-Path $root 'BankSwitch.Mapper.ps1')
        . (Join-Path $root 'BankSwitch.Windows.ps1')
        $targets = [int[]]([IO.File]::ReadAllText((Join-Path $root 'targets.txt')).Split(',') | ForEach-Object { [int]$_ })
        $survey = [int][IO.File]::ReadAllText((Join-Path $root 'survey.txt')) -eq 1
        $copyMode = [int][IO.File]::ReadAllText((Join-Path $root 'copy.txt'))
        Invoke-BankSwitchWindows -Abi $abi -Native $native -Handle $handle -Invoke $invoke -Activation $act -TableMap $tableMap -Root $root -WindowMiB $windowMiB -Targets $targets -CheckSimultaneous $survey -CopyMode $copyMode -Lines $lines
        $passed = $true
        return
    }
    $banks = [Collections.Generic.List[object]]::new()
    $bankCount = if ($digest) { 3 } else { [math]::Max(2,$sessionCount) }
    foreach ($bank in 0..($bankCount-1)) {
        $weights = [byte[]]::new(16384*$blocks)
        $patternBank = if ($digest -and $bank -eq 2) { 0 } else { $bank }
        Set-BankSwitchWeights -Destination $weights -Bank $patternBank -ByteOffset 0
        if ($digest -and $bank -eq 2) { $weights[0]++ }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $map = & $abi.NewSharedPayload $native $weights
        $maps.Add($map); $banks.Add($map)
        $lines.Add("Bank=$bank Bytes=$($map.Bytes) AllocationAndMapMs=$($watch.Elapsed.TotalMilliseconds.ToString('F3'))")
    }
    [byte[]]$reference = if ($digest) { [IO.File]::ReadAllBytes((Join-Path $root 'reference.bin')) } else { $null }
    if ($digest -and $reference.Length -ne 10240) { throw 'Invalid reference data.' }
    $out = [byte[]]::new($(if ($digest) { 8256 } else { 64 + 8192*$blocks })); $config = [byte[]]::new(20)
    $argsMemory = $Marshal::AllocHGlobal(48)
    foreach ($bytes in @($config,$act,$out)) {
        $pin = [Runtime.InteropServices.GCHandle]::Alloc($bytes,[Runtime.InteropServices.GCHandleType]::Pinned); $pins.Add($pin)
    }
    for ($i=0; $i -lt 3; $i++) { $Marshal::WriteIntPtr($argsMemory,16*$i,$pins[$i].AddrOfPinnedObject()) }
    $Marshal::WriteInt64($argsMemory,8,20); $Marshal::WriteInt64($argsMemory,24,$act.Length); $Marshal::WriteInt64($argsMemory,40,$out.Length)
    $cases = @(foreach ($bank in 0..($bankCount-1)) { ,@($bank,-1) }) + @(,@(0,-1))
    if (!$digest -and $blocks -eq 1 -and $sessionCount -eq 1) { $cases += @(foreach ($bank in 0,1) { foreach ($block in 0..3) { ,@($bank,$block) } }) }
    $single = [byte[]]::new(8256)
    foreach ($case in $cases) {
        $bank = $case[0]; $block = $case[1]
        $activation = New-BankSwitchActivation -InputBlock $block
        [Buffer]::BlockCopy($activation,0,$act,0,$act.Length)
        $tableIndex = 0
        $callHandle = $handle
        $fields = [uint32[]]@(1,$banks[$bank].RemoteAddress,(16384*$blocks),$tableMaps[$tableIndex].RemoteAddress,1024)
        [Buffer]::BlockCopy($fields,0,$config,0,20); [Array]::Fill($out,[byte]0xA5)
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $rc = $invoke.Invoke([uint64]$callHandle,[uint32]0x03020100,$argsMemory); $watch.Stop()
        $wrong = 0
        $identityWrong = $false
        if ($digest) {
            $expectedBank = if ($bank -eq 2) { 0 } else { $bank }
            $actualIdentity = [byte[]]::new(2048); $expectedIdentity = [byte[]]::new(2048)
            [Buffer]::BlockCopy($out,1024,$actualIdentity,0,2048)
            [Buffer]::BlockCopy($reference,2048+2048*$expectedBank,$expectedIdentity,0,2048)
            $identityWrong = ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($actualIdentity,$expectedIdentity)
            $lines.Add("IdentityBank=$bank Wrong=$identityWrong")
        }
        if (!$digest -and $blocks -eq 1 -and $bank -eq 0 -and $block -eq -1) {
            $lowCounts = [int[]]::new(256)
            for ($at=64; $at -lt 8256; $at+=2) { $lowCounts[$out[$at]]++ }
            $lowNonzero = 4096 - $lowCounts[0]
            $lines.Add("OutputLowByteNonzero=$lowNonzero LowByteValues=$((0..255 | Where-Object { $lowCounts[$_] -gt 0 }) -join ',')")
        }
        for ($batch=0; $batch -lt $blocks; $batch++) {
            if ($digest) {
                $expectedBank = if ($bank -eq 2) { 0 } else { $bank }
                $at = 8 * (64*$expectedBank + $batch)
                if ([BitConverter]::ToUInt32($out,128+8*$batch) -ne [BitConverter]::ToUInt32($reference,$at) -or
                    [BitConverter]::ToUInt32($out,132+8*$batch) -ne [BitConverter]::ToUInt32($reference,$at+4)) { $wrong++ }
            } else {
                [Buffer]::BlockCopy($out,64+8192*$batch,$single,64,8192)
                $wrong += Test-BankSwitchOutput -Output $single -Bank $bank -Batch $batch -InputBlock $block
            }
        }
        $stage = [BitConverter]::ToInt32($out,36); $done = [BitConverter]::ToInt32($out,44)
        $power = [BitConverter]::ToInt32($out,16); $context = [BitConverter]::ToInt32($out,20)
        $vtcm = [BitConverter]::ToInt32($out,24); $hvx = [BitConverter]::ToInt32($out,28); $hmx = [BitConverter]::ToInt32($out,32)
        $ticks = [BitConverter]::ToInt64($out,8) - [BitConverter]::ToInt64($out,0)
        if ($digest) { $lines.Add("ResourceTicks=$((0..5 | ForEach-Object { [BitConverter]::ToUInt32($out,64+4*$_) }) -join ',')") }
        $lines.Add("InvokeBank=$bank InputBlock=$block Rc=$rc Stage=$stage Done=$done PowerRc=$power Context=$context VtcmBytes=$vtcm HvxRc=$hvx HmxRc=$hmx Wrong=$wrong Outputs=$(4096*$blocks) RegionTicks=$ticks InvokeMs=$($watch.Elapsed.TotalMilliseconds.ToString('F3'))")
        $expectedWrong = if ($digest -and $bank -eq 2) { 1 } else { 0 }
        if ($rc -ne 0 -or $stage -ne 7 -or $done -ne 1 -or $power -ne 0 -or $context -le 0 -or $vtcm -lt 262144 -or $hvx -ne 0 -or $hmx -ne 0 -or $ticks -le 0 -or $wrong -ne $expectedWrong -or ($digest -and $identityWrong -ne ($bank -eq 2))) { throw 'HMX result or resource telemetry failed verification.' }
    }
    $passed = $true
} catch { $lines.Add(('Error=' + $_.Exception.Message.Replace($root,'<test-root>')).Replace("`n",' ').Replace("`r",' ')) }
finally {
    $unmapFailed = $false
    foreach ($map in $maps) {
        try {
            $domain = if ($null -ne $map.PSObject.Properties['Domain']) { $map.Domain } else { 3 }
            $rc = $map.Unmap.Invoke($domain,[uint64]$map.RemoteAddress,[UIntPtr]::new([uint64]$map.MappedBytes)); $lines.Add("UnmapDomain=$domain Rc=$rc")
            if ($rc -eq 0) { $map.Free.Invoke($map.Pointer) } else { $passed = $false; $unmapFailed = $true }
        } catch { $lines.Add('UnmapError=' + $_.Exception.Message); $passed = $false; $unmapFailed = $true }
    }
    if (!$lines.Contains('AsyncOutstanding=True')) {
        if ($opened) { $rc = $close.Invoke($handle); $lines.Add("CloseRc=$rc"); if ($rc -ne 0) { $passed = $false } }
        foreach ($pin in $pins) { $pin.Free() }
        if ($argsMemory -ne [IntPtr]::Zero) { $Marshal::FreeHGlobal($argsMemory) }
        if ($native -ne [IntPtr]::Zero) { [Runtime.InteropServices.NativeLibrary]::Free($native) }
    } else { $passed = $false }
    $lines.Add("Passed=$passed")
    [IO.File]::WriteAllLines($receipt,$lines)
}
