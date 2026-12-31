#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): opens one session, registers four slots of 64 MiB and a mailbox once, and streams 48 slots through them in one long call of the test library.
# The session, memory and second-runspace calls are those of bonsai/phone-test/Bonsai.Sessions.ps1 (New-Memory, Add-Memory, Open-Session, the invoke in another runspace);
# the produced and consumed counts are the mailbox protocol of src/jobs/Kokoro.Generator60x16Run.ps1 and the RingFeed feeder of src/runspace/KokoroGeneratorTailProbe.ps1.
# Arguments: Mode (memory or file), Passes, Reserve (MiB that must stay free). The mailbox layout is in New-RingStreamLibrary.ps1.
# To try the ways of giving up: StallAt:k fills nothing from slot k on, so the chip has to give up by itself (state 2); AbortAt:k raises the host's abort flag there (state 4).
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi; $culture = [Globalization.CultureInfo]::InvariantCulture
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Show([double]$value) { $value.ToString('0.000', $culture) }
function Get-FreeMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('MemAvailable:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
function Get-CachedMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('Cached:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
$frequency = [double][Diagnostics.Stopwatch]::Frequency
function Ms([long]$from, [long]$to) { 1000.0 * ($to - $from) / $frequency }

$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))

[int]$MB = 1048576; [int]$slotBytes = 64 * $MB; [int]$ring = 4; [int]$count = 48; [int]$mailBytes = 65536; [int]$inBytes = 26624; [int]$outBytes = 65536; [int]$domain = 3
[int]$stride = $MB + 4096; [int]$poolBytes = $slotBytes + ($count - 1) * $stride; [uint32]$waitTicks = 96000000
[int]$stallAt = $want.ContainsKey('StallAt') ? $want.StallAt : -1; [int]$abortAt = $want.ContainsKey('AbortAt') ? $want.AbortAt : -1
$mapped = [Collections.Generic.List[object]]::new(); $handle = [uint64]0; $tally = @{ Now = 0L; Peak = 0L }; $running = $null; $shell = $null; $file = [IO.Path]::Combine($Phone.Directory, 'ring-stream.bin')

# Memory both the processor and the chip reach, registered in the session
function Add-Shared([int]$bytes) {
    [int]$free = Get-FreeMB; if ($free - $bytes / $MB -lt [int]$want.Reserve) { throw "guard: $free MiB free, $($want.Reserve) have to stay" }
    $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
    [int]$fd = $toFile.Invoke($p); if ($fd -lt 0) { $release.Invoke($p); throw 'rpcmem_to_fd failed' }
    $a = [object[]]@([int]$domain, $fd, [int]0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a)
    if ($code) { $release.Invoke($p); throw "remote_mem_map failed, code 0x$($code.ToString('X'))" }
    $one = [pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] }; $mapped.Add($one)
    $tally.Now += $bytes; if ($tally.Now -gt $tally.Peak) { $tally.Peak = $tally.Now }
    $one
}

try {
    Say "mode=$($want.Mode)"; Say "free_mb_before=$(Get-FreeMB)"; Say "cached_mb_before=$(Get-CachedMB)"
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, $domain); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code 0x$($code.ToString('X'))." }
    $path = $M::StringToCoTaskMemUTF8("file:///$($Phone.Library)?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code 0x$($code.ToString('X'))." }; $handle = [uint64]$a[1]

    $t0 = [Diagnostics.Stopwatch]::GetTimestamp()
    $mail = Add-Shared $mailBytes; $slots = @(foreach ($n in 1..$ring) { Add-Shared $slotBytes })
    Say "register_ms=$(Show (Ms $t0 ([Diagnostics.Stopwatch]::GetTimestamp())))"; Say "registered_bytes=$($tally.Now)"; Say "free_mb_registered=$(Get-FreeMB)"
    $t0 = [Diagnostics.Stopwatch]::GetTimestamp(); [byte[]]$pool = [byte[]]::new($poolBytes); [Random]::new(7).NextBytes($pool)
    Say "generate_ms=$(Show (Ms $t0 ([Diagnostics.Stopwatch]::GetTimestamp()))) bytes=$poolBytes"

    [byte[]]$staging = $null; $stream = $null
    if ($want.Mode -eq 'file') {
        $t0 = [Diagnostics.Stopwatch]::GetTimestamp(); $stream = [IO.FileStream]::new($file, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None, 1)
        try { for ([int]$k = 0; $k -lt $count; $k++) { $stream.Write($pool, $k * $stride, $slotBytes) }; $stream.Flush($true) } finally { $stream.Dispose() }
        Say "file_write_ms=$(Show (Ms $t0 ([Diagnostics.Stopwatch]::GetTimestamp()))) bytes=$([long]$count * $slotBytes)"; Say "cached_mb_after_write=$(Get-CachedMB)"
        [byte[]]$staging = [byte[]]::new($slotBytes)
    }

    $in = $M::AllocHGlobal($inBytes + 128); $out = $M::AllocHGlobal($outBytes + 128); $config = $M::AllocHGlobal(32); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    foreach ($pair in @(0, 1), @(4, [long]$mail.At), @(8, $mailBytes), @(12, [long]$mail.At), @(16, $mailBytes)) { $M::Copy([BitConverter]::GetBytes([uint32]$pair[1]), 0, [IntPtr]::Add($config, $pair[0]), 4) }
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, $inBytes), @($out, $outBytes)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    [uint32[]]$words = @([uint32]$count, $waitTicks) + @($slots | ForEach-Object { [uint32]$_.At }) + @([uint32]$mail.At, [uint32]($slotBytes / $MB))
    [byte[]]$head = [byte[]]::new($inBytes); [Buffer]::BlockCopy($words, 0, $head, 0, 4 * $words.Length); $M::Copy($head, 0, $in, $inBytes)
    $base = $mail.Pointer; [byte[]]$zero = [byte[]]::new($mailBytes)
    # The call waits in a second runspace, made as the RingFeed feeder of the harness makes its own
    $space = [runspacefactory]::CreateRunspace([initialsessionstate]::CreateDefault2()); $space.Open()

    foreach ($pass in 1..[int]$want.Passes) {
        $M::Copy($zero, 0, $base, $mailBytes); for ([int]$n = 0; $n -lt 128; $n += 8) { $M::WriteInt64($out, $n, 0L) }; [Threading.Thread]::MemoryBarrier()
        if ($want.Mode -eq 'file') { $stream = [IO.FileStream]::new($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 1, [IO.FileOptions]::SequentialScan) }
        [double]$waitMs = 0; [double]$sourceMs = 0; [double]$copyMs = 0; [int]$waits = 0; [string]$gaveUp = ''
        $shell = [powershell]::Create(); $shell.Runspace = $space; $null = $shell.AddScript('param($call,$handle,$block) $call.DynamicInvoke([object[]]@($handle,[uint32]0x03020100,$block))').AddArgument($Phone.Invoke).AddArgument($handle).AddArgument($args3)
        $start = [Diagnostics.Stopwatch]::GetTimestamp(); $running = $shell.BeginInvoke()
        for ([int]$k = 0; $k -lt $count; $k++) {
            # a slot is free once the chip has taken all but the last three before this one
            $t0 = [Diagnostics.Stopwatch]::GetTimestamp(); [bool]$held = $false
            while ($M::ReadInt32($base, 128) -lt $k - ($ring - 1)) {
                $held = $true
                if ($running.IsCompleted) { $gaveUp = "the call ended before slot $k was free"; break }
                if ((Ms $t0 ([Diagnostics.Stopwatch]::GetTimestamp())) -gt 10000) { $gaveUp = "slot $k was not freed in 10 s"; break }
                [Threading.Thread]::Sleep(0)
            }
            $t1 = [Diagnostics.Stopwatch]::GetTimestamp(); if ($held) { $waits++ }; $waitMs += Ms $t0 $t1; if ($gaveUp) { break }
            if ($k -eq $stallAt) { break }
            if ($k -eq $abortAt) { $M::WriteInt32($base, 4, 1); [Threading.Thread]::MemoryBarrier(); break }
            [IntPtr]$to = $slots[$k % $ring].Pointer
            if ($want.Mode -eq 'file') { $stream.ReadExactly($staging, 0, $slotBytes); $t2 = [Diagnostics.Stopwatch]::GetTimestamp(); $sourceMs += Ms $t1 $t2; $M::Copy($staging, 0, $to, $slotBytes) }
            else { $t2 = $t1; $M::Copy($pool, $k * $stride, $to, $slotBytes) }
            for ([int]$n = 0; $n -lt 64; $n++) { $M::WriteInt32($to, $n * $MB, ($pass -shl 24) -bor ($k -shl 8) -bor $n) }
            [Threading.Thread]::MemoryBarrier(); $M::WriteInt32($base, 0, $k + 1); [Threading.Thread]::MemoryBarrier()
            $copyMs += Ms $t2 ([Diagnostics.Stopwatch]::GetTimestamp())
        }
        $filled = [Diagnostics.Stopwatch]::GetTimestamp()
        if ($gaveUp) { $M::WriteInt32($base, 4, 1); [Threading.Thread]::MemoryBarrier() }
        if (!$running.AsyncWaitHandle.WaitOne(20000)) { throw "The call did not return within 20 s. $gaveUp" }
        $end = [Diagnostics.Stopwatch]::GetTimestamp(); $codes = @($shell.EndInvoke($running)); $running = $null; $shell.Dispose(); $shell = $null
        if ($stream) { $stream.Dispose(); $stream = $null }
        [int]$code = $codes[-1]; [int]$consumed = $M::ReadInt32($base, 128); [int]$state = $M::ReadInt32($base, 132)
        [long]$ticks = ($M::ReadInt32($base, 136) -band 4294967295L); [long]$cycles = ($M::ReadInt32($base, 140) -band 4294967295L)
        Say "pass=$pass code=$code state=$state consumed=$consumed produced=$($M::ReadInt32($base, 0)) done=$($M::ReadInt32($out, 44)) stage=$($M::ReadInt32($out, 36)) gave_up=$gaveUp"
        Say "pass_ms=$pass wall=$(Show (Ms $start $end)) host_loop=$(Show (Ms $start $filled)) host_wait=$(Show $waitMs) host_waits=$waits source=$(Show $sourceMs) copy=$(Show $copyMs) dsp_call=$(Show ($ticks / 19200.0)) dsp_mhz=$(if ($ticks) { Show ($cycles * 19.2 / $ticks) } else { 0 })"
        if ($code -or $state -ne 1 -or $consumed -ne $count) { throw "Pass $pass did not finish. $gaveUp" }
        [byte[]]$d = [byte[]]::new(256)
        for ([int]$k = 0; $k -lt $count; $k++) {
            $M::Copy([IntPtr]::Add($base, 4096 + 256 * $k), $d, 0, 256); Say "digest=$pass $k $([Convert]::ToHexString($d))"
            [int]$r = 32768 + 64 * $k
            Say "slot=$pass $k $(($M::ReadInt32($base, $r) -band 4294967295L)) $(($M::ReadInt32($base, $r + 4) -band 4294967295L)) $(($M::ReadInt32($base, $r + 8) -band 4294967295L)) $(($M::ReadInt32($base, $r + 12) -band 4294967295L)) $(($M::ReadInt32($base, $r + 16) -band 4294967295L))"
        }
    }
    Say "finished=$($want.Mode)"
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    # Nothing the chip may still be using is unmapped
    if ($null -ne $running) { try { $M::WriteInt32($mapped[0].Pointer, 4, 1) } catch { }; if ($running.AsyncWaitHandle.WaitOne(20000)) { $running = $null } }
    if ($null -eq $running) {
        foreach ($one in $mapped) { try { [int]$code = $unmap.Invoke($domain, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); if (!$code) { $release.Invoke($one.Pointer); $tally.Now -= $one.Bytes } else { Say "note=unmap code $code" } } catch { Say "note=release failed" } }
        if ($handle) { $null = $Phone.Close.DynamicInvoke([object[]]@($handle)) }
        if ($shell) { $shell.Dispose() }
    }
    else { Say 'note=the call is still out; memory is left to the end of the app' }
    if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) }
    Say "file_removed=$(![IO.File]::Exists($file))"; Say "registered_peak_bytes=$($tally.Peak)"; Say "registered_left_bytes=$($tally.Now)"; Say "free_mb_after=$(Get-FreeMB)"
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
