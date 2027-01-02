#requires -Version 7.7
# One FastRPC session, two owned immutable windows and two independently mapped
# output/control buffers. No device mapping is changed while its job is active.

function Get-BankSwitchOverlapStatus {
    param([Parameter(Mandatory)][object]$Status, [Parameter(Mandatory)][uint64]$Job, [int]$TimeoutUs = 0)
    $arguments = [object[]]@($Job,$TimeoutUs,[int]0)
    $rc = [int]$Status.DynamicInvoke($arguments)
    if ($rc -ne 0 -and $rc -ne 0x183) { throw "Async status failed rc=$rc." }
    [pscustomobject]@{ Complete=($rc -eq 0); Result=[int]$arguments[2] }
}

function Test-BankSwitchOverlapOutput {
    param([Parameter(Mandatory)][object]$Output, [Parameter(Mandatory)][byte[]]$Expected,
          [Parameter(Mandatory)][byte[]]$Scratch)
    if ($Expected.Length -ne 524288 -or $Scratch.Length -ne $Expected.Length) { throw 'Invalid oracle extent.' }
    for ($chunk=0; $chunk -lt 256; $chunk++) {
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($Output.Pointer,64+$chunk*$Scratch.Length),$Scratch,0,$Scratch.Length)
        if (![Linq.Enumerable]::SequenceEqual[byte]($Scratch,$Expected)) {
            throw "Exact output mismatch in 512 KiB chunk $chunk."
        }
    }
    return 67108864L # 4096 output elements per panel, 16384 panels
}

function Invoke-BankSwitchOverlap {
    param([Parameter(Mandatory)][object]$Abi, [Parameter(Mandatory)][IntPtr]$Native,
          [Parameter(Mandatory)][uint64]$Handle, [Parameter(Mandatory)][string]$Root,
          [Parameter(Mandatory)][Collections.Generic.List[string]]$Lines)
    . (Join-Path $Root 'BankSwitch.Windows.ps1')
    $marshal = [Runtime.InteropServices.Marshal]
    $api = New-BankSwitchMappingApi -Abi $Abi -Library $Native
    # All three exports are required. Do not substitute a synchronous call.
    $submit = & $Abi.BindExport $Native 'remote_handle64_invoke_async' ([int]) ([type[]]@([uint64],[IntPtr],[uint32],[IntPtr]))
    $status = & $Abi.BindExport $Native 'fastrpc_async_get_status' ([int]) ([type[]]@([uint64],[int],([int]).MakeByRefType()))
    $release = & $Abi.BindExport $Native 'fastrpc_release_async_job' ([int]) ([type[]]@([uint64]))
    $windows = [Collections.Generic.List[object]]::new()
    $shared = [Collections.Generic.List[object]]::new()
    $pins = [Collections.Generic.List[object]]::new()
    $argsMemory = [IntPtr]::Zero; $descriptor = [IntPtr]::Zero
    $activeJob = [uint64]0; $jobActive = $false; $cleanupError = $false
    $mapTimes = [Collections.Generic.List[double]]::new(); $unmapTimes = [Collections.Generic.List[double]]::new()
    $gapTimes = [Collections.Generic.List[double]]::new(); $verificationTimes = [Collections.Generic.List[double]]::new()
    $expected = @(foreach ($bank in 0,1) { ,([IO.File]::ReadAllBytes((Join-Path $Root "overlap-expected-$bank.bin"))) })
    $weights = @(foreach ($bank in 0,1) { ,([IO.File]::ReadAllBytes((Join-Path $Root "overlap-weights-$bank.bin"))) })
    if ($expected[0].Length -ne 524288 -or $expected[1].Length -ne 524288 -or $weights[0].Length -ne 1048576 -or $weights[1].Length -ne 1048576 -or
        [Linq.Enumerable]::SequenceEqual[byte]($weights[0],$weights[1])) { throw 'Invalid or identical test data.' }
    $scratch = [byte[]]::new(524288); $poison = [byte[]]::new(1048576); [Array]::Fill($poison,[byte]0xA5)
    $outputs = [Collections.Generic.List[object]]::new(); $tables = [Collections.Generic.List[object]]::new()
    $activation = New-BankSwitchActivation; $config = [byte[]]::new(20)
    $totalChecked = 0L; $baselineTicks = 0L; $overlapTicks = 0L; $previousEnd = 0L; $pendingVerify = -1; $pendingBank = -1
    $baselineWall = [Diagnostics.Stopwatch]::new(); $overlapWall = [Diagnostics.Stopwatch]::new()
    try {
        $null = Assert-BankSwitchHeadroom -AdditionalBytes 1GB -Root $Root
        for ($bank=0; $bank -lt 2; $bank++) {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $backing = New-BankSwitchBacking -Api $api -Bytes 268435456; $windows.Add($backing)
            for ($at=0; $at -lt $backing.Bytes; $at+=1048576) {
                $marshal::Copy($weights[$bank],0,[IntPtr]::Add($backing.Pointer,$at),1048576)
            }
            [Threading.Thread]::MemoryBarrier(); $watch.Stop()
            $Lines.Add("Window=$bank Bytes=$($backing.Bytes) AllocationAndPopulationMs=$($watch.Elapsed.TotalMilliseconds.ToString('F3'))")
            $output = & $Abi.NewSharedPayload $Native -AllocationBytes 134217792
            $shared.Add($output); $outputs.Add($output)
            $table = [byte[]]::new(4096)
            for ($o=0; $o -lt 128; $o++) { [BitConverter]::GetBytes([int]0x6000).CopyTo($table,($o -shr 5)*256 + ($o -band 31)*4) }
            [BitConverter]::GetBytes([uint32]$output.RemoteAddress).CopyTo($table,1280)
            $tableMap = & $Abi.NewSharedPayload $Native $table; $shared.Add($tableMap); $tables.Add($tableMap)
        }
        $dummy = & $Abi.NewSharedPayload $Native -AllocationBytes 12288; $shared.Add($dummy)
        $argsMemory = $marshal::AllocHGlobal(48); $descriptor = $marshal::AllocHGlobal(32)
        foreach ($bytes in @($config,$activation)) { $pins.Add([Runtime.InteropServices.GCHandle]::Alloc($bytes,[Runtime.InteropServices.GCHandleType]::Pinned)) }
        for ($i=0; $i -lt 2; $i++) { $marshal::WriteIntPtr($argsMemory,16*$i,$pins[$i].AddrOfPinnedObject()) }
        $marshal::WriteIntPtr($argsMemory,32,$dummy.Pointer)
        $marshal::WriteInt64($argsMemory,8,20); $marshal::WriteInt64($argsMemory,24,$activation.Length); $marshal::WriteInt64($argsMemory,40,12288)
        $rc = Mount-BankSwitchBacking -Api $api -Backing $windows[0]
        if ($rc -ne 0) { throw "Initial map failed rc=$rc." }
        # Each arm has one untimed warmup and 41 measured invocations. The
        # overlap arm has forty swaps and one final consumed target.
        for ($iteration=-42; $iteration -le 41; $iteration++) {
            $null = Assert-BankSwitchHeadroom -AdditionalBytes 0 -Root $Root
            if ($iteration -eq -41) { $baselineWall.Start() }
            if ($iteration -eq 1) { $overlapWall.Start() }
            $bank = if ($iteration -le 0) { 0 } else { ($iteration-1) % 2 }
            $slot = if ($iteration -ge -41 -and $iteration -le -1) { ($iteration+41) % 2 } else { $bank }
            $doSwap = $iteration -ge 1 -and $iteration -le 40
            $control = [IntPtr]::Add($tables[$slot].Pointer,1024)
            for ($at=0; $at -lt 128; $at+=4) { $marshal::WriteInt32($control,$at,0) }
            for ($at=0; $at -lt 134217728; $at+=1048576) { $marshal::Copy($poison,0,[IntPtr]::Add($outputs[$slot].Pointer,64+$at),1048576) }
            $fields = [uint32[]]@(1,[uint32]$windows[$bank].RemoteAddress,268435456,[uint32]$tables[$slot].RemoteAddress,1024)
            [Buffer]::BlockCopy($fields,0,$config,0,20); [Threading.Thread]::MemoryBarrier()
            for ($at=0; $at -lt 32; $at+=4) { $marshal::WriteInt32($descriptor,$at,0) }
            $marshal::WriteInt32($descriptor,0,2) # FASTRPC_ASYNC_POLL, LP64 descriptor
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $rc = $submit.Invoke($Handle,$descriptor,[uint32]0x03020100,$argsMemory)
            if ($rc -ne 0) { throw "Async submit failed rc=$rc." }
            $activeJob = [uint64]$marshal::ReadInt64($descriptor,8); $jobActive = $true
            if (!$activeJob) { throw 'Async submit returned a null job ID.' }
            if ($doSwap) {
                do {
                    if ($marshal::ReadInt32($control,32) -eq 1) { break }
                    $s = Get-BankSwitchOverlapStatus -Status $status -Job $activeJob
                    if ($s.Complete) { throw 'HMX finished before the start handshake was observed.' }
                    if ([IO.File]::Exists((Join-Path $Root 'stop.txt')) -or $watch.Elapsed.TotalSeconds -gt 120) { throw 'Start handshake safety timeout.' }
                    Start-Sleep -Milliseconds 1
                } while ($true)
                $next = 1-$bank
                $mapEnter = [Diagnostics.Stopwatch]::GetTimestamp()
                $mapWatch = [Diagnostics.Stopwatch]::StartNew()
                $rc = Mount-BankSwitchBacking -Api $api -Backing $windows[$next]; $mapWatch.Stop()
                $mapReturn = [Diagnostics.Stopwatch]::GetTimestamp()
                if ($rc -ne 0) { throw "Overlapping map failed rc=$rc." }
                $mapTimes.Add($mapWatch.Elapsed.TotalMilliseconds)
                if ($marshal::ReadInt32($control,32) -eq 2) {
                    $Lines.Add("MapBlocked Iteration=$iteration HostEnter=$mapEnter HostReturn=$mapReturn")
                    throw 'Mapping returned after the HMX loop ended. Stopping swaps.'
                }
                $marshal::WriteInt32($control,0,1); [Threading.Thread]::MemoryBarrier()
            }
            if ($pendingVerify -ge 0) {
                $verifyWatch = [Diagnostics.Stopwatch]::StartNew()
                $totalChecked += Test-BankSwitchOverlapOutput -Output $outputs[$pendingVerify] -Expected $expected[$pendingBank] -Scratch $scratch
                $verifyWatch.Stop(); $verificationTimes.Add($verifyWatch.Elapsed.TotalMilliseconds); $pendingVerify = -1; $pendingBank = -1
            }
            do {
                $s = Get-BankSwitchOverlapStatus -Status $status -Job $activeJob -TimeoutUs 100000
                if (!$s.Complete -and ([IO.File]::Exists((Join-Path $Root 'stop.txt')) -or $watch.Elapsed.TotalSeconds -gt 120)) { throw 'Async execution safety timeout.' }
            } while (!$s.Complete)
            $jobActive = $false
            $releaseRc = $release.Invoke($activeJob); if ($releaseRc -ne 0) { throw "Async release failed rc=$releaseRc." }
            $watch.Stop()
            $header = [byte[]]::new(64); $marshal::Copy($outputs[$slot].Pointer,$header,0,64)
            $start = $marshal::ReadInt64($control,40); $ack = $marshal::ReadInt64($control,48)
            $end = $marshal::ReadInt64($control,56); $remaining = $marshal::ReadInt32($control,64)
            $power = [BitConverter]::ToInt32($header,16); $context = [BitConverter]::ToInt32($header,20)
            $vtcm = [BitConverter]::ToInt32($header,24); $hvx = [BitConverter]::ToInt32($header,28); $hmx = [BitConverter]::ToInt32($header,32)
            if ($s.Result -ne 0 -or [BitConverter]::ToInt32($header,36) -ne 7 -or [BitConverter]::ToInt32($header,44) -ne 1 -or
                $power -ne 0 -or $context -le 0 -or $vtcm -lt 262144 -or $hvx -ne 0 -or $hmx -ne 0 -or $start -le 0 -or $end -le $start) {
                throw "HMX telemetry failed result=$($s.Result) power=$power context=$context vtcm=$vtcm hvx=$hvx hmx=$hmx start=$start end=$end."
            }
            if ($doSwap -and ($ack -lt $start -or $ack -ge $end -or $remaining -le 0)) {
                $Lines.Add("OverlapUnproven Iteration=$iteration Start=$start Ack=$ack End=$end Remaining=$remaining MapMs=$($mapTimes[-1].ToString('F3'))")
                throw 'Map return was not proven before the final HMX panel. Stopping swaps.'
            }
            if ($iteration -ge 2 -and $previousEnd -gt 0) {
                if ($start -lt $previousEnd) { throw 'DSP counter moved backwards.' }
                $gapTimes.Add(($start-$previousEnd)/19200.0)
                $Lines.Add("DspGap Swap=$($iteration-1) PreviousEnd=$previousEnd NextStart=$start Ticks=$($start-$previousEnd)")
            }
            $previousEnd = $end
            if ($iteration -eq -42 -or $iteration -eq 0) {
                $totalChecked += Test-BankSwitchOverlapOutput -Output $outputs[$slot] -Expected $expected[$bank] -Scratch $scratch
                $Lines.Add("Warmup Iteration=$iteration DspTicks=$($end-$start) VerifiedElements=67108864")
            } else {
                if ($iteration -lt 0) { $baselineTicks += $end-$start } else { $overlapTicks += $end-$start }
                $pendingVerify = $slot; $pendingBank = $bank
                if ($iteration -eq -1) {
                    $verifyWatch = [Diagnostics.Stopwatch]::StartNew()
                    $totalChecked += Test-BankSwitchOverlapOutput -Output $outputs[$pendingVerify] -Expected $expected[$pendingBank] -Scratch $scratch
                    $verifyWatch.Stop(); $verificationTimes.Add($verifyWatch.Elapsed.TotalMilliseconds)
                    $pendingVerify = -1; $pendingBank = -1; $baselineWall.Stop()
                }
            }
            if ($doSwap) {
                $Lines.Add("Swap=$iteration Bank=$bank HostEnter=$mapEnter HostReturn=$mapReturn HostCounterHz=$([Diagnostics.Stopwatch]::Frequency) MapMs=$($mapTimes[-1].ToString('F3')) Start=$start Ack=$ack End=$end PanelsRemaining=$remaining")
                $unmapWatch = [Diagnostics.Stopwatch]::StartNew()
                $rc = Dismount-BankSwitchBacking -Api $api -Backing $windows[$bank]; $unmapWatch.Stop()
                if ($rc -ne 0) { throw "Window unmap failed rc=$rc." }
                $unmapTimes.Add($unmapWatch.Elapsed.TotalMilliseconds)
                $Lines.Add("Unmap Swap=$iteration Ms=$($unmapWatch.Elapsed.TotalMilliseconds.ToString('F3'))")
            }
        }
        $verifyWatch = [Diagnostics.Stopwatch]::StartNew()
        $totalChecked += Test-BankSwitchOverlapOutput -Output $outputs[$pendingVerify] -Expected $expected[$pendingBank] -Scratch $scratch
        $verifyWatch.Stop(); $verificationTimes.Add($verifyWatch.Elapsed.TotalMilliseconds); $overlapWall.Stop()
        $Lines.Add("VerifiedElements=$totalChecked VerifiedOutputBytes=$($totalChecked*2) WeightBytesPerInvocation=268435456 BaselineInvocations=41 OverlapInvocations=41 Warmups=2 Swaps=40 HostInterbankCopyBytes=0 DspDdrToVtcmBytes=$([long]84*268435456)")
        $armBytes = [long]41*268435456
        $baselineGBs = $armBytes / ($baselineWall.Elapsed.TotalMilliseconds * 1000000.0)
        $overlapGBs = $armBytes / ($overlapWall.Elapsed.TotalMilliseconds * 1000000.0)
        $Lines.Add("BaselineWallMs=$($baselineWall.Elapsed.TotalMilliseconds.ToString('F3')) BaselineDspTicks=$baselineTicks WallGBs=$($baselineGBs.ToString('F6'))")
        $Lines.Add("OverlapWallMs=$($overlapWall.Elapsed.TotalMilliseconds.ToString('F3')) OverlapDspTicks=$overlapTicks CounterHz=19200000 WeightBytesPerArm=$armBytes WallGBs=$($overlapGBs.ToString('F6')) Ratio=$(($overlapGBs/$baselineGBs).ToString('F6'))")
        $Lines.Add('Map ' + (Get-BankSwitchPercentiles $mapTimes)); $Lines.Add('Unmap ' + (Get-BankSwitchPercentiles $unmapTimes))
        $Lines.Add('DspGap ' + (Get-BankSwitchPercentiles $gapTimes)); $Lines.Add('Verification ' + (Get-BankSwitchPercentiles $verificationTimes))
    } finally {
        $Lines.Add("VerifiedElementsSoFar=$totalChecked")
        if ($jobActive) {
            try {
                $drain = [Diagnostics.Stopwatch]::StartNew()
                do {
                    $s = Get-BankSwitchOverlapStatus -Status $status -Job $activeJob -TimeoutUs 100000
                } while (!$s.Complete -and $drain.Elapsed.TotalSeconds -lt 30)
                if (!$s.Complete) { throw 'Async job did not drain within the cleanup budget.' }
                $jobActive = $false
                $rc = $release.Invoke($activeJob); $Lines.Add("DrainReleaseRc=$rc"); if ($rc -ne 0) { $cleanupError = $true }
            } catch { $Lines.Add('AsyncOutstanding=True'); $cleanupError = $true }
        }
        if (!$jobActive) {
            foreach ($backing in $windows) {
                try {
                    if ($backing.RemoteAddress) { $rc = Dismount-BankSwitchBacking -Api $api -Backing $backing; $Lines.Add("WindowUnmapRc=$rc"); if ($rc -ne 0) { $cleanupError = $true; continue } }
                    Remove-BankSwitchBacking -Api $api -Backing $backing
                } catch { $cleanupError = $true; $Lines.Add('WindowCleanupFailed=True') }
            }
            foreach ($item in $shared) {
                try {
                    $rc = $item.Unmap.Invoke(3,[uint64]$item.RemoteAddress,[UIntPtr]::new([uint64]$item.MappedBytes))
                    $Lines.Add("SharedUnmapRc=$rc"); if ($rc -ne 0) { $cleanupError = $true; continue }
                    $item.Free.Invoke($item.Pointer)
                } catch { $cleanupError = $true; $Lines.Add('SharedCleanupFailed=True') }
            }
            foreach ($pin in $pins) { $pin.Free() }
            if ($argsMemory -ne [IntPtr]::Zero) { $marshal::FreeHGlobal($argsMemory) }
            if ($descriptor -ne [IntPtr]::Zero) { $marshal::FreeHGlobal($descriptor) }
        }
        if ($cleanupError) { throw 'Overlap resources did not cleanly release.' }
    }
}
