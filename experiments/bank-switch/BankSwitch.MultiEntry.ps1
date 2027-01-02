#requires -Version 7.7
# Two independently emitted fixed entry points share immutable weights.
function Invoke-BankSwitchMultiEntry {
    param([Parameter(Mandatory)][object]$Abi, [Parameter(Mandatory)][IntPtr]$Native,
          [Parameter(Mandatory)][uint64]$Primary, [Parameter(Mandatory)][object]$Invoke,
          [Parameter(Mandatory)][object]$Open, [Parameter(Mandatory)][object]$Close,
          [Parameter(Mandatory)][object]$TableMap, [Parameter(Mandatory)][string]$Root,
          [Parameter(Mandatory)][Collections.Generic.List[string]]$Lines)
    $maps = [Collections.Generic.List[object]]::new()
    $secondary = [uint64]0; $opened = $false; $argsMemory = [IntPtr]::Zero
    $Marshal = [Runtime.InteropServices.Marshal]
    $reference = [IO.File]::ReadAllBytes((Join-Path $Root 'state-reference.bin'))
    if ($reference.Length -ne 7680) { throw 'Invalid mutable-state reference.' }
    try {
        $weights = [byte[]]::new(1048576)
        Set-BankSwitchWeights -Destination $weights -Bank 0 -ByteOffset 0
        $weightMap = & $Abi.NewSharedPayload $Native $weights; $maps.Add($weightMap)
        $stateA = New-BankSwitchActivation -InputBlock 0
        $stateB = New-BankSwitchActivation -InputBlock 1
        $stateAOther = New-BankSwitchActivation -InputBlock 2
        $actA = & $Abi.NewSharedPayload $Native $stateA; $maps.Add($actA)
        $actB = & $Abi.NewSharedPayload $Native $stateB; $maps.Add($actB)
        $outA = & $Abi.NewSharedPayload $Native -AllocationBytes 8256; $maps.Add($outA)
        $outB = & $Abi.NewSharedPayload $Native -AllocationBytes 8256; $maps.Add($outB)
        $uri = [Text.Encoding]::UTF8.GetBytes('file:///libbank_switch_secondary_skel.so?bank_switch_secondary_skel_handle_invoke&_modver=1.0&_dom=cdsp' + [char]0)
        $pin = [Runtime.InteropServices.GCHandle]::Alloc($uri,[Runtime.InteropServices.GCHandleType]::Pinned)
        try { $openArgs = [object[]]@($pin.AddrOfPinnedObject(),[uint64]0); $rc = $Open.DynamicInvoke($openArgs) }
        finally { $pin.Free() }
        if ($rc -ne 0) { throw "Secondary entry open failed rc=$rc." }
        $secondary = [uint64]$openArgs[1]; $opened = $true
        $argsMemory = $Marshal::AllocHGlobal(48)
        $config = [byte[]]::new(20)
        $configPin = [Runtime.InteropServices.GCHandle]::Alloc($config,[Runtime.InteropServices.GCHandleType]::Pinned)
        try {
            $fields = [uint32[]]@(1,$weightMap.RemoteAddress,1048576,$TableMap.RemoteAddress,1024)
            [Buffer]::BlockCopy($fields,0,$config,0,20)
            $Marshal::WriteIntPtr($argsMemory,0,$configPin.AddrOfPinnedObject()); $Marshal::WriteInt64($argsMemory,8,20)
            $Marshal::WriteInt64($argsMemory,24,24576); $Marshal::WriteInt64($argsMemory,40,8256)
            $run = {
                param([uint64]$Handle,[object]$Activation,[object]$Output,[int]$State,[string]$Entry)
                $Marshal::WriteIntPtr($argsMemory,16,$Activation.Pointer); $Marshal::WriteIntPtr($argsMemory,32,$Output.Pointer)
                $poison = [byte[]]::new(8256); [Array]::Fill($poison,[byte]0xA5)
                $Marshal::Copy($poison,0,$Output.Pointer,$poison.Length); [Threading.Thread]::MemoryBarrier()
                $timer = [Diagnostics.Stopwatch]::StartNew()
                $result = $Invoke.Invoke($Handle,[uint32]0x03020100,$argsMemory); $timer.Stop()
                $out = [byte[]]::new(8256); $Marshal::Copy($Output.Pointer,$out,0,$out.Length)
                $wrong = 0
                for ($batch=0; $batch -lt 64; $batch++) {
                    $at=2560*$State+8*$batch
                    if ([BitConverter]::ToUInt32($out,128+8*$batch) -ne [BitConverter]::ToUInt32($reference,$at) -or
                        [BitConverter]::ToUInt32($out,132+8*$batch) -ne [BitConverter]::ToUInt32($reference,$at+4)) { $wrong++ }
                }
                $actual = [byte[]]::new(2048); $expected = [byte[]]::new(2048)
                [Buffer]::BlockCopy($out,1024,$actual,0,2048)
                [Buffer]::BlockCopy($reference,2560*$State+512,$expected,0,2048)
                $identity = [Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($actual,$expected)
                $stage = [BitConverter]::ToInt32($out,36); $done = [BitConverter]::ToInt32($out,44)
                $power = [BitConverter]::ToInt32($out,16); $context = [BitConverter]::ToInt32($out,20)
                $vtcm = [BitConverter]::ToInt32($out,24); $hvx = [BitConverter]::ToInt32($out,28); $hmx = [BitConverter]::ToInt32($out,32)
                $ticks = [BitConverter]::ToInt64($out,8)-[BitConverter]::ToInt64($out,0)
                $Lines.Add("Entry=$Entry State=$State Rc=$result Stage=$stage Done=$done PowerRc=$power Context=$context VtcmBytes=$vtcm HvxRc=$hvx HmxRc=$hmx Ticks=$ticks WrongPanels=$wrong IdentityMatch=$identity InvokeMs=$($timer.Elapsed.TotalMilliseconds.ToString('F3'))")
                if ($result -ne 0 -or $stage -ne 7 -or $done -ne 1 -or $power -ne 0 -or $context -le 0 -or
                    $vtcm -lt 262144 -or $hvx -ne 0 -or $hmx -ne 0 -or $ticks -le 0 -or $wrong -ne 0 -or !$identity) {
                    throw 'Independent native entry or mutable-state verification failed.'
                }
            }
            & $run $Primary $actA $outA 0 'A'
            & $run $secondary $actB $outB 1 'B'
            & $run $Primary $actA $outA 0 'A'
            $Marshal::Copy($stateAOther,0,$actA.Pointer,$stateAOther.Length); [Threading.Thread]::MemoryBarrier()
            & $run $Primary $actA $outA 2 'A'
            & $run $secondary $actB $outB 1 'B'
            $Lines.Add('IndependentEntriesAndMutableStates=True SharedWeightBytes=1048576')
        } finally { $configPin.Free() }
    } finally {
        $cleanup = $false
        if ($opened) { $rc = $Close.Invoke($secondary); $Lines.Add("SecondaryCloseRc=$rc"); if ($rc -ne 0) { $cleanup = $true } }
        if ($argsMemory -ne [IntPtr]::Zero) { $Marshal::FreeHGlobal($argsMemory) }
        foreach ($map in $maps) {
            try {
                $rc = $map.Unmap.Invoke(3,[uint64]$map.RemoteAddress,[UIntPtr]::new([uint64]$map.MappedBytes))
                if ($rc -ne 0) { throw "Unmap rc=$rc." }
                $map.Free.Invoke($map.Pointer)
            } catch { $cleanup = $true; $Lines.Add('MultiEntryCleanupError=' + $_.Exception.Message) }
        }
        if ($cleanup) { throw 'Multi-entry cleanup failed.' }
    }
}
