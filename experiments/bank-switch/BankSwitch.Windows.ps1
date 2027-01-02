#requires -Version 7.7
# Isolated test orchestration over the existing RPCMEM and FastRPC APIs.

function Assert-BankSwitchHeadroom {
    param([Parameter(Mandatory)][long]$AdditionalBytes, [Parameter(Mandatory)][string]$Root)
    if ([IO.File]::Exists((Join-Path $Root 'stop.txt'))) { throw 'Host requested a safety stop.' }
    $line = [IO.File]::ReadLines('/proc/meminfo') | Where-Object { $_ -match '^MemAvailable:' } | Select-Object -First 1
    if (!$line) { throw 'MemAvailable is unavailable.' }
    $available = [long](($line -split '\s+')[1]) * 1024
    if ($available -lt 2GB + $AdditionalBytes) { throw "Memory safety reserve reached. AvailableBytes=$available RequestedBytes=$AdditionalBytes." }
    return $available
}

function Get-BankSwitchPercentiles {
    param([Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[double]]$Values)
    if (!$Values.Count) { return 'Count=0' }
    $sorted = $Values.ToArray(); [Array]::Sort($sorted)
    $median = ($sorted[[int][math]::Floor(($sorted.Length-1)/2)] + $sorted[[int][math]::Floor($sorted.Length/2)]) / 2
    $p95 = $sorted[[int][math]::Ceiling(0.95*$sorted.Length)-1]
    return "Count=$($sorted.Length) MedianMs=$($median.ToString('F3')) P95Ms=$($p95.ToString('F3')) MaxMs=$($sorted[-1].ToString('F3'))"
}

function Set-BankSwitchWindowChunk {
    param([Parameter(Mandatory)][byte[]]$Scratch, [Parameter(Mandatory)][byte[]]$Template,
          [Parameter(Mandatory)][ValidateRange(0,3)][int]$Bank, [Parameter(Mandatory)][int]$Chunk)
    if ($Chunk -lt 0 -or $Chunk -gt 2097151) { throw 'Chunk index outside encoding range.' }
    [Buffer]::BlockCopy($Template,0,$Scratch,0,1048576)
    # Column zero encodes the upper bits of each half's index. All remaining
    # bytes retain the independently generated, bank-specific template.
    for ($bit=0; $bit -lt 21; $bit++) {
        if ((($Chunk -shr $bit) -band 1) -eq 0) { continue }
        $row = $bit + 10
        $value = [byte](1 + ((3*$Bank + 4 + 2*$row + ($row -shr 2)) % 7))
        $offset = 128*($row -shr 2) + ($row -band 3)
        for ($half=0; $half -lt 1024; $half++) { $Scratch[1024*$half+$offset] = $value }
    }
}

function Copy-BankSwitchWindow {
    param([Parameter(Mandatory)][IntPtr]$sourcePointer, [Parameter(Mandatory)][IntPtr]$destinationPointer,
          [Parameter(Mandatory)][int]$copyLength, [Parameter(Mandatory)][byte[]]$stagingBytes)
    if ($sourcePointer -eq [IntPtr]::Zero -or $destinationPointer -eq [IntPtr]::Zero -or
        $copyLength -le 0 -or $stagingBytes.Length -eq 0) { throw 'Invalid copy window.' }
    for ($position=0; $position -lt $copyLength; $position+=$partLength) {
        $partLength = [math]::Min($stagingBytes.Length,$copyLength-$position)
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($sourcePointer,$position),$stagingBytes,0,$partLength)
        [Runtime.InteropServices.Marshal]::Copy($stagingBytes,0,[IntPtr]::Add($destinationPointer,$position),$partLength)
    }
    [Threading.Thread]::MemoryBarrier()
}
function Invoke-BankSwitchWindows {
    param([Parameter(Mandatory)][object]$Abi, [Parameter(Mandatory)][IntPtr]$Native,
          [Parameter(Mandatory)][uint64]$Handle, [Parameter(Mandatory)][object]$Invoke,
          [Parameter(Mandatory)][byte[]]$Activation, [Parameter(Mandatory)][object]$TableMap,
          [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][int]$WindowMiB,
          [Parameter(Mandatory)][int[]]$Targets, [Parameter(Mandatory)][bool]$CheckSimultaneous,
          [Parameter(Mandatory)][ValidateRange(0,2)][int]$CopyMode,
          [Parameter(Mandatory)][Collections.Generic.List[string]]$Lines)
    if ($WindowMiB -notin 64,128,256 -or !$Targets.Length) { throw 'Invalid window configuration.' }
    $api = New-BankSwitchMappingApi -Abi $Abi -Library $Native
    $entries = [Collections.Generic.List[object]]::new()
    $mapper = [SyntheticWeightMapper]::new(6,4)
    $logicalState = @(for ($i=0; $i -lt 6; $i++) { [pscustomobject]@{ Completed=0L; LastTicks=0L } })
    $pins = [Collections.Generic.List[object]]::new()
    $mem = [IntPtr]::Zero
    $copyBacking = $null; $copyScratch = if ($CopyMode) { [byte[]]::new(8388608) } else { $null }
    $scaleCopyBytes = 0L; $scaleCopyTimes = [Collections.Generic.List[double]]::new()
    $totalBytes = 0L; $priorTarget = 0; $unmapFailures = 0
    $referenceBytes = [IO.File]::ReadAllBytes((Join-Path $Root 'reference.bin'))
    if ($referenceBytes.Length -ne 10240) { throw 'Invalid reference data.' }
    $references = @(foreach ($bank in 0..3) {
        $template = [byte[]]::new(1048576)
        Set-BankSwitchWeights -Destination $template -Bank $bank -ByteOffset 0
        $s1 = [long[]]::new(64); $s2 = [long[]]::new(64)
        for ($b=0; $b -lt 64; $b++) {
            $s1[$b] = [BitConverter]::ToUInt32($referenceBytes,8*(64*$bank+$b))
            $s2[$b] = [BitConverter]::ToUInt32($referenceBytes,8*(64*$bank+$b)+4)
        }
        [pscustomobject]@{ Bank=$bank; Template=$template; Sum1=$s1; Sum2=$s2 }
    })
    $scratch = [byte[]]::new(1048576)
    $out = [byte[]]::new(8256); $config = [byte[]]::new(20)
    $wall = [Diagnostics.Stopwatch]::StartNew()
    $invokeTimes = [Collections.Generic.List[double]]::new()
    $switchTimes = [Collections.Generic.List[double]]::new()
    $controlTimes = [Collections.Generic.List[double]]::new()
    $mapTimes = [Collections.Generic.List[double]]::new()
    $unmapTimes = [Collections.Generic.List[double]]::new()
    $resourceTimes = @(for ($i=0; $i -lt 6; $i++) { ,([Collections.Generic.List[double]]::new()) })
    $metrics = [pscustomobject]@{ Calls=0L; Maps=0L; Unmaps=0L }
    $invokeCount = 0L; $verifiedBytes = 0L; $mappingCount = 0L
    try {
        $mem = [Runtime.InteropServices.Marshal]::AllocHGlobal(48)
        foreach ($bytes in @($config,$Activation,$out)) {
            $pins.Add([Runtime.InteropServices.GCHandle]::Alloc($bytes,[Runtime.InteropServices.GCHandleType]::Pinned))
        }
        for ($i=0; $i -lt 3; $i++) { [Runtime.InteropServices.Marshal]::WriteIntPtr($mem,16*$i,$pins[$i].AddrOfPinnedObject()) }
        [Runtime.InteropServices.Marshal]::WriteInt64($mem,8,20)
        [Runtime.InteropServices.Marshal]::WriteInt64($mem,24,$Activation.Length)
        [Runtime.InteropServices.Marshal]::WriteInt64($mem,40,$out.Length)
        $call = {
            param($entry,[int]$localChunk,[int]$expectedChunk=-1,$destination=$null)
            $activeBacking = if ($destination) { $destination } else { $entry.Backing }
            $address = $activeBacking.RemoteAddress + [uint64]($localChunk * 1048576L)
            if (!$activeBacking.RemoteAddress) { throw 'Invocation requires an active DSP mapping.' }
            $fields = [uint32[]]@(1,[uint32]$address,1048576,$TableMap.RemoteAddress,1024)
            [Buffer]::BlockCopy($fields,0,$config,0,20); [Array]::Fill($out,[byte]0xA5)
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $rc = $Invoke.Invoke($Handle,[uint32]0x03020100,$mem); $timer.Stop()
            $metrics.Calls++
            $power = [BitConverter]::ToInt32($out,16); $context = [BitConverter]::ToInt32($out,20)
            $vtcm = [BitConverter]::ToInt32($out,24); $hvx = [BitConverter]::ToInt32($out,28); $hmx = [BitConverter]::ToInt32($out,32)
            $ticks = [BitConverter]::ToInt64($out,8) - [BitConverter]::ToInt64($out,0)
            if ($rc -ne 0 -or [BitConverter]::ToInt32($out,36) -ne 7 -or [BitConverter]::ToInt32($out,44) -ne 1 -or
                $power -ne 0 -or $context -le 0 -or $vtcm -lt 262144 -or $hvx -ne 0 -or $hmx -ne 0 -or $ticks -le 0) {
                throw "HMX telemetry failed. Rc=$rc Power=$power Context=$context Vtcm=$vtcm Hvx=$hvx Hmx=$hmx Ticks=$ticks."
            }
            $reference = $references[$entry.Bank]
            $chunk = $entry.StartChunk + $localChunk
            $checkChunk = if ($expectedChunk -ge 0) { $expectedChunk } else { $chunk }
            $actualIdentity = [byte[]]::new(2048); $expectedIdentity = [byte[]]::new(2048)
            [Buffer]::BlockCopy($out,1024,$actualIdentity,0,2048)
            [Buffer]::BlockCopy($referenceBytes,2048+2048*$entry.Bank,$expectedIdentity,0,2048)
            for ($bit=0; $bit -lt 21; $bit++) {
                if ((($checkChunk -shr $bit) -band 1) -eq 0) { continue }
                $row = $bit+10
                $value = 4*(1 + ((3*$entry.Bank + 4 + 2*$row + ($row -shr 2)) % 7))
                $expectedIdentity[128*($row -shr 1)+2*($row -band 1)+1] = [byte]$value
            }
            if (![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($actualIdentity,$expectedIdentity)) {
                throw "HMX identity mismatch. Bank=$($entry.Bank) ActualChunk=$chunk ExpectedChunk=$checkChunk."
            }
            $delta = Get-BankSwitchScaleDigest -Reference $reference -Batch ([long]$checkChunk * 64)
            $d1 = ([long]$delta.Sum1 - $reference.Sum1[0]) -band 0xFFFFFFFFL
            $d2 = ([long]$delta.Sum2 - $reference.Sum2[0]) -band 0xFFFFFFFFL
            for ($batch=0; $batch -lt 64; $batch++) {
                $expected1 = ($reference.Sum1[$batch]+$d1) -band 0xFFFFFFFFL
                $expected2 = ($reference.Sum2[$batch]+$d2) -band 0xFFFFFFFFL
                if ([BitConverter]::ToUInt32($out,128+8*$batch) -ne $expected1 -or
                    [BitConverter]::ToUInt32($out,132+8*$batch) -ne $expected2) {
                    throw "HMX digest mismatch. Bank=$($entry.Bank) Chunk=$chunk Batch=$batch."
                }
            }
            $resources = @(0..5 | ForEach-Object { [BitConverter]::ToUInt32($out,64+4*$_) })
            for ($i=0; $i -lt 6; $i++) { $resourceTimes[$i].Add($resources[$i] / 19200.0) }
            [pscustomobject]@{ Ms=$timer.Elapsed.TotalMilliseconds; Ticks=$ticks; Resources=$resources }
        }
        $logicalCall = {
            param([int]$logicalId,[int]$chunk,$destination=$null)
            if ([IO.File]::Exists((Join-Path $Root 'stop.txt'))) { throw 'Host requested a safety stop.' }
            $lease = $mapper.Acquire($logicalId,([long]$chunk*1048576L),1048576L)
            try {
                $physicalBank = [int]$lease.Backing.Handle
                $entry = $null
                foreach ($candidate in $entries) {
                    if ($candidate.Bank -eq $physicalBank -and $chunk -ge $candidate.StartChunk -and
                        $chunk -lt $candidate.StartChunk+$candidate.Chunks) { $entry=$candidate; break }
                }
                if (!$entry) { throw 'Logical range has no physical backing.' }
                $result = & $call $entry ($chunk-$entry.StartChunk) -1 $destination
                $logicalState[$logicalId].Completed++; $logicalState[$logicalId].LastTicks=$result.Ticks
                return $result
            } finally { $mapper.Release($lease) }
        }
        $mount = {
            param($entry)
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $rc = Mount-BankSwitchBacking -Api $api -Backing $entry.Backing; $timer.Stop()
            if ($rc -ne 0) { throw "DSP map failed rc=$rc bank=$($entry.Bank) chunk=$($entry.StartChunk)." }
            $metrics.Maps++
            $timer.Elapsed.TotalMilliseconds
        }
        $unmount = {
            param($entry)
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $rc = Dismount-BankSwitchBacking -Api $api -Backing $entry.Backing; $timer.Stop()
            if ($rc -ne 0) { throw "DSP unmap failed rc=$rc." }
            $metrics.Unmaps++
            $timer.Elapsed.TotalMilliseconds
        }
        if ($CopyMode -eq 2) {
            $windowBytes = [int]($WindowMiB*1048576)
            $null = Assert-BankSwitchHeadroom -AdditionalBytes $windowBytes -Root $Root
            $copyBacking = New-BankSwitchBacking -Api $api -Bytes $windowBytes
            $copyEntry = [pscustomobject]@{ Bank=-1; StartChunk=0; Chunks=$WindowMiB; Backing=$copyBacking }
            $null = & $mount $copyEntry

            $scalePublish = {
                param($source)
                if ($source.Backing.Bytes -gt $windowBytes -or $source.Backing.RemoteAddress) { throw 'Invalid unmapped copy source.' }
                if ([IO.File]::Exists((Join-Path $Root 'stop.txt'))) { throw 'Host requested a safety stop.' }
                $timer = [Diagnostics.Stopwatch]::StartNew()
                Copy-BankSwitchWindow -sourcePointer $source.Backing.Pointer -destinationPointer $copyBacking.Pointer -copyLength $source.Backing.Bytes -stagingBytes $copyScratch
                [Threading.Thread]::MemoryBarrier(); $timer.Stop()
                $timer.Elapsed.TotalMilliseconds
            }
            $Lines.Add("CopyDestinationBytes=$windowBytes PersistentDestinationMaps=1")
        }
        foreach ($target in $Targets) {
            if ($target -le $priorTarget -or ($target % 4) -ne 0) { throw 'Targets must increase and divide equally across four banks.' }
            $oldChunks = $priorTarget / 4; $newChunks = $target / 4
            $allocationMs = 0.0; $populationMs = 0.0
            for ($bank=0; $bank -lt 4; $bank++) {
                for ($start=$oldChunks; $start -lt $newChunks; $start+=$WindowMiB) {
                    $count = [math]::Min($WindowMiB,$newChunks-$start); $bytes = [int]($count*1048576)
                    $available = Assert-BankSwitchHeadroom -AdditionalBytes $bytes -Root $Root
                    $backing = New-BankSwitchBacking -Api $api -Bytes $bytes
                    $entry = [pscustomobject]@{ Bank=$bank; StartChunk=$start; Chunks=$count; Backing=$backing }
                    $entries.Add($entry); $allocationMs += $backing.AllocationMs
                    $timer = [Diagnostics.Stopwatch]::StartNew()
                    for ($chunk=0; $chunk -lt $count; $chunk++) {
                        if ([IO.File]::Exists((Join-Path $Root 'stop.txt'))) { throw 'Host requested a safety stop.' }
                        Set-BankSwitchWindowChunk -Scratch $scratch -Template $references[$bank].Template -Bank $bank -Chunk ($start+$chunk)
                        [Runtime.InteropServices.Marshal]::Copy($scratch,0,[IntPtr]::Add($backing.Pointer,$chunk*1048576),1048576)
                    }
                    $timer.Stop(); $populationMs += $timer.Elapsed.TotalMilliseconds
                    $totalBytes += $bytes
                    $Lines.Add("AllocatedBank=$bank StartMiB=$start Bytes=$bytes AllocationMs=$($backing.AllocationMs.ToString('F3')) PopulateMs=$($timer.Elapsed.TotalMilliseconds.ToString('F3')) AvailableBefore=$available")
                }
            }
            $Lines.Add("StageTargetMiB=$target ResidentAllocatedBytes=$totalBytes AllocationMs=$($allocationMs.ToString('F3')) PopulateMs=$($populationMs.ToString('F3'))")
            [IO.File]::WriteAllLines((Join-Path $Root 'receipt.txt'),$Lines)
            $priorTarget = $target
            $bindings = @(foreach ($bank in 0..3) {
                $binding = [SyntheticWeightBacking]::new($bank,([long]$newChunks*1048576L))
                $mapper.Bind($bank,$binding); $binding
            })
            if ($switchTimes.Count -eq 0 -and $CopyMode -ne 2) {
                $first = $entries[0]; $bankEntries = @(foreach ($bank in 0..3) { @($entries | Where-Object { $_.Bank -eq $bank })[0] })
                $second = $bankEntries[1]
                $mapper.Bind(4,$bindings[0]); $mapper.Bind(5,$bindings[0])
                $null = & $mount $first
                $cold = & $logicalCall 0 0
                $Lines.Add("FirstAccessMs=$($cold.Ms.ToString('F3')) FirstAccessTicks=$($cold.Ticks) ResourceTicks=$($cold.Resources -join ',')")
                $identityRejected = $false
                try { $null = & $call $first 0 1 }
                catch { if ($_.Exception.Message -like 'HMX identity mismatch.*') { $identityRejected = $true } else { throw } }
                if (!$identityRejected) { throw 'Wrong-index negative control unexpectedly passed.' }
                $Lines.Add('WrongIndexRejected=True')
                $null = & $logicalCall 4 0; $null = & $logicalCall 5 0
                $lease = $mapper.Acquire(4,0,1048576L)
                try {
                    $blocked = $false
                    try { $mapper.Bind(4,$bindings[1]) } catch { $blocked = $true }
                    if (!$blocked) { throw 'Active invocation allowed rebinding.' }
                } finally { $mapper.Release($lease) }
                $mapper.Bind(4,$bindings[1]); $null = & $unmount $first; $null = & $mount $second
                $null = & $logicalCall 4 0
                $mapper.Bind(4,$bindings[0]); $null = & $unmount $second; $null = & $mount $first
                $null = & $logicalCall 4 0
                $Lines.Add('LogicalAliasAndRebindVerified=True ActiveRebindRejected=True')
                for ($n=0; $n -lt 401; $n++) { $controlTimes.Add([double](& $logicalCall 0 0).Ms) }
                $null = & $unmount $first
                $previous = $null
                for ($n=0; $n -lt 401; $n++) {
                    $bank = $n % 4; $next = $bankEntries[$bank]
                    $timer = [Diagnostics.Stopwatch]::StartNew()
                    if ($previous) { $null = & $unmount $previous }
                    $null = & $mount $next; $timer.Stop()
                    if ($previous) { $switchTimes.Add($timer.Elapsed.TotalMilliseconds) }
                    $null = & $logicalCall $bank 0; $previous = $next
                }
                $null = & $unmount $previous
                $Lines.Add('ControlInvoke ' + (Get-BankSwitchPercentiles $controlTimes))
                $Lines.Add('WindowSwitch ' + (Get-BankSwitchPercentiles $switchTimes))
                $Lines.Add('FourBankCycles=100 CompletedSwitches=400')
            }
            # Survey simultaneous mappings only while the 32-bit domain could
            # plausibly contain them. Stop at the first failed map.
            $traversalTimer = [Diagnostics.Stopwatch]::StartNew()
            $performSimultaneous = $CopyMode -eq 0 -and $CheckSimultaneous -and $totalBytes -le 4GB
            $performSimultaneousMapped = [Collections.Generic.List[object]]::new()
            if ($performSimultaneous) {
                foreach ($entry in $entries) {
                    $timer = [Diagnostics.Stopwatch]::StartNew()
                    $rc = Mount-BankSwitchBacking -Api $api -Backing $entry.Backing; $timer.Stop()
                    if ($rc -ne 0) { $Lines.Add("SimultaneousMapFailed Rc=$rc MappedBytes=$(($performSimultaneousMapped | ForEach-Object { $_.Backing.Bytes } | Measure-Object -Sum).Sum) TargetMiB=$target"); throw "Simultaneous mapping stopped at rc=$rc." }
                    $performSimultaneousMapped.Add($entry); $mapTimes.Add($timer.Elapsed.TotalMilliseconds); $mappingCount++
                    $metrics.Maps++
                    foreach ($other in $performSimultaneousMapped) {
                        if ([object]::ReferenceEquals($other,$entry)) { continue }
                        if ($entry.Backing.RemoteAddress -lt $other.Backing.RemoteAddress + $other.Backing.Bytes -and
                            $other.Backing.RemoteAddress -lt $entry.Backing.RemoteAddress + $entry.Backing.Bytes) { throw 'Simultaneous DSP mappings overlap.' }
                    }
                    $Lines.Add("SimultaneousMap Bank=$($entry.Bank) StartMiB=$($entry.StartChunk) Bytes=$($entry.Backing.Bytes) Address=$($entry.Backing.RemoteAddress) MapMs=$($timer.Elapsed.TotalMilliseconds.ToString('F3'))")
                }
            }
            $stageTimer = [Diagnostics.Stopwatch]::StartNew()
            $stageBytes = 0L
            try {
                foreach ($entry in $entries) {
                    $null = Assert-BankSwitchHeadroom -AdditionalBytes 0 -Root $Root
                    if ($CopyMode -eq 2) {
                        $scaleCopyTimes.Add([double](& $scalePublish $entry)); $scaleCopyBytes += $entry.Backing.Bytes
                    } elseif (!$performSimultaneous) { $mapTimes.Add([double](& $mount $entry)); $mappingCount++ }
                    for ($chunk=0; $chunk -lt $entry.Chunks; $chunk++) {
                        $destination = if ($CopyMode -eq 2) { $copyBacking } else { $null }
                        $result = & $logicalCall $entry.Bank ($entry.StartChunk+$chunk) $destination
                        $invokeTimes.Add([double]$result.Ms); $invokeCount++; $stageBytes += 1048576
                    }
                    if (!$performSimultaneous -and $CopyMode -ne 2) { $unmapTimes.Add([double](& $unmount $entry)) }
                }
            } finally {
                if ($performSimultaneous) {
                    for ($i=$performSimultaneousMapped.Count-1; $i -ge 0; $i--) { $unmapTimes.Add([double](& $unmount $performSimultaneousMapped[$i])) }
                }
            }
            $stageTimer.Stop(); $traversalTimer.Stop(); $verifiedBytes = $stageBytes
            $mode = if ($CopyMode -eq 2) { 'PhysicalCopy' } elseif ($performSimultaneous) { 'Simultaneous' } else { 'Window' }
            $Lines.Add("TraversalTargetMiB=$target VerifiedBytes=$stageBytes MappingMode=$mode ComputeAndValidationMs=$($stageTimer.Elapsed.TotalMilliseconds.ToString('F3')) WallMs=$($traversalTimer.Elapsed.TotalMilliseconds.ToString('F3'))")
            [IO.File]::WriteAllLines((Join-Path $Root 'receipt.txt'),$Lines)
        }
        if ($CopyMode -eq 1) {
            # All source backings remain allocated and unmapped. Only the
            # owned destination is persistently mapped during these copies.
            $bytes = [int]($WindowMiB*1048576)
            $null = Assert-BankSwitchHeadroom -AdditionalBytes $bytes -Root $Root
            $copyBacking = New-BankSwitchBacking -Api $api -Bytes $bytes
            $copyEntry = [pscustomobject]@{ Bank=-1; StartChunk=0; Chunks=$WindowMiB; Backing=$copyBacking }
            $null = & $mount $copyEntry

            $copyTimes = [Collections.Generic.List[double]]::new(); $copyBytes=0L
            $publish = {
                param($source)
                if ($source.Backing.Bytes -ne $bytes -or $source.Backing.RemoteAddress) { throw 'Copy source is not an unmapped full window.' }
                if ([IO.File]::Exists((Join-Path $Root 'stop.txt'))) { throw 'Host requested a safety stop.' }
                $timer = [Diagnostics.Stopwatch]::StartNew()
                Copy-BankSwitchWindow -sourcePointer $source.Backing.Pointer -destinationPointer $copyBacking.Pointer -copyLength $bytes -stagingBytes $copyScratch
                [Threading.Thread]::MemoryBarrier(); $timer.Stop()
                return $timer.Elapsed.TotalMilliseconds
            }
            $null = & $publish $bankEntries[0]; $copyBytes += $bytes
            $null = & $logicalCall 0 0 $copyBacking
            for ($n=1; $n -le 100; $n++) {
                $bank = $n % 4
                $copyTimes.Add([double](& $publish $bankEntries[$bank])); $copyBytes += $bytes
                $null = & $logicalCall $bank 0 $copyBacking
            }
            # Traverse every copied window. The all-word digest can collide.
            # The first output crouton is checked byte for byte.
            $copyTraversal = [Diagnostics.Stopwatch]::StartNew()
            foreach ($bank in 0..3) {
                $null = & $publish $bankEntries[$bank]; $copyBytes += $bytes
                for ($chunk=0; $chunk -lt $WindowMiB; $chunk++) { $null = & $logicalCall $bank $chunk $copyBacking }
            }
            $copyTraversal.Stop()
            $null = & $unmount $copyEntry
            $Lines.Add('MatchedRemapSwitch ' + (Get-BankSwitchPercentiles ($switchTimes.GetRange(0,100))))
            $Lines.Add('PhysicalCopySwitch ' + (Get-BankSwitchPercentiles $copyTimes))
            $Lines.Add("PhysicalCopyBytes=$copyBytes HostCopyLegBytes=$($copyBytes*2L) CopiedWindowTraversedBytes=$($bytes*4L) CopyTraversalWallMs=$($copyTraversal.Elapsed.TotalMilliseconds.ToString('F3')) PersistentDestinationMaps=1 CopySwitchComputeBytes=1048576")
        }
        if ($CopyMode -eq 2) {
            $Lines.Add("PhysicalCopyBytes=$scaleCopyBytes HostCopyLegBytes=$($scaleCopyBytes*2L) DestinationMaps=1")
            $Lines.Add('PhysicalCopyWindow ' + (Get-BankSwitchPercentiles $scaleCopyTimes))
        }
        $Lines.Add("TraversedSourceBytes=$verifiedBytes AllocatedSourceBytes=$totalBytes TraversalInvocations=$invokeCount TraversalMapCount=$mappingCount InitialPopulationBytes=$totalBytes RemapSwitchCopyBytes=0 DdrToVtcmBytes=$($metrics.Calls*1048576L) TotalInvocations=$($metrics.Calls) TotalMaps=$($metrics.Maps) TotalUnmaps=$($metrics.Unmaps)")
        $Lines.Add('Invoke ' + (Get-BankSwitchPercentiles $invokeTimes))
        $Lines.Add('Map ' + (Get-BankSwitchPercentiles $mapTimes))
        $Lines.Add('Unmap ' + (Get-BankSwitchPercentiles $unmapTimes))
        $resourceNames = @('VtcmHmxAcquire','HvxLock','HmxLock','HmxUnlock','HvxUnlock','VtcmHmxRelease')
        for ($i=0; $i -lt 6; $i++) { $Lines.Add("Resource=$($resourceNames[$i]) " + (Get-BankSwitchPercentiles $resourceTimes[$i])) }
        $Lines.Add("TotalWallMs=$($wall.Elapsed.TotalMilliseconds.ToString('F3'))")
        for ($i=0; $i -lt 6; $i++) { $Lines.Add("LogicalId=$i Completed=$($logicalState[$i].Completed) LastTicks=$($logicalState[$i].LastTicks)") }
    } finally {

        if ($copyBacking) {
            try {
                if ($copyBacking.RemoteAddress) {
                    $rc = Dismount-BankSwitchBacking -Api $api -Backing $copyBacking
                    $Lines.Add("CleanupDestinationUnmapRc=$rc")
                    if ($rc -ne 0) { throw "Unmap rc=$rc." }
                }
                Remove-BankSwitchBacking -Api $api -Backing $copyBacking
                $Lines.Add('CleanupDestinationFreed=True')
            } catch { $unmapFailures++; $Lines.Add('CopyBackingCleanupError=' + $_.Exception.Message) }
        }
        for ($i=$entries.Count-1; $i -ge 0; $i--) {
            $backing = $entries[$i].Backing
            try {
                if ($backing.RemoteAddress) {
                    $rc = Dismount-BankSwitchBacking -Api $api -Backing $backing
                    if ($rc -ne 0) { throw "Unmap rc=$rc." }
                }
                Remove-BankSwitchBacking -Api $api -Backing $backing
            } catch { $unmapFailures++; $Lines.Add('BackingCleanupError=' + $_.Exception.Message) }
        }
        foreach ($pin in $pins) { $pin.Free() }
        if ($mem -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeHGlobal($mem) }
        $Lines.Add("BackingCleanupCount=$($entries.Count-$unmapFailures) BackingCleanupFailures=$unmapFailures")
        if ($unmapFailures) { throw 'Backing cleanup failed.' }
    }
}
