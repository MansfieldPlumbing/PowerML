#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): delayed handles, with no copy of any buffer.
# Buffers are allocated and filled once, in place, and registered with fastrpc_mmap(domain, fd, base, 0, size, FASTRPC_MAP_FD_DELAYED), which the chip then maps with HAP_mmap.
# llama.cpp's Hexagon backend works this way; none of its code is here.
# Arguments: Mode (count or ring), Size (MiB of a buffer), Buffers, Laps, Live (handles registered at once, at most 4), Reserve (MiB that must stay free).
# Mode count registers every buffer and keeps it, until one is refused; then it tries what makes room. It makes no call to the chip.
# Mode ring (the library of New-RingStreamLibrary.ps1 -Handles): one long call maps, streams, digests and unmaps one handle after another while the host registers ahead and releases behind.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi; $culture = [Globalization.CultureInfo]::InvariantCulture
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Show([double]$value) { $value.ToString('0.000', $culture) }
function Get-FreeMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('MemAvailable:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
$frequency = [double][Diagnostics.Stopwatch]::Frequency
function Now { [Diagnostics.Stopwatch]::GetTimestamp() }
function Ms([long]$from, [long]$to = (Now)) { 1000.0 * ($to - $from) / $frequency }
# What the process holds: its file numbers, how many of them are buffers, and how many of its mappings are buffers
function Get-Held {
    $fds = @([IO.Directory]::GetFileSystemEntries('/proc/self/fd')); $buffers = 0
    foreach ($f in $fds) { try { if ([string][IO.File]::ResolveLinkTarget($f, $false) -match 'dmabuf') { $buffers++ } } catch { } }
    $mapped = 0; foreach ($l in [IO.File]::ReadLines('/proc/self/maps')) { if ($l.Contains('dmabuf')) { $mapped++ } }
    "fds=$($fds.Count) buffer_fds=$buffers buffer_maps=$mapped free_mb=$(Get-FreeMB)"
}

$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
$register = & $abi.BindExport $native 'fastrpc_mmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [int], [UIntPtr], [int])); $deregister = & $abi.BindExport $native 'fastrpc_munmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [UIntPtr]))

[int]$MB = 1048576; [int]$size = [int]$want.Size * $MB; [int]$count = $want.Buffers; [int]$laps = $want.Laps; [int]$live = $want.Live; [int]$total = $count * $laps
[int]$mailBytes = 65536; [int]$inBytes = 26624; [int]$outBytes = 65536; [int]$domain = 3; [int]$delayed = 3; [int]$nomap = 16; [uint32]$waitTicks = 96000000
if ($want.Mode -eq 'ring' -and ($live -lt 1 -or $live -gt 4 -or $total -gt 112 -or $live -ge $count)) { throw 'Live is 1..4 and under Buffers; Buffers times Laps is at most 112.' }
$length = [UIntPtr]::new([uint64]$size)
$buffers = [Collections.Generic.List[object]]::new(); $registered = [Collections.Generic.List[int]]::new(); $handle = [uint64]0; $mail = $null; $running = $null; $shell = $null
function Register-Buffer([int]$b, [int]$flags = $delayed) { $code = $register.Invoke($domain, $buffers[$b].Fd, $buffers[$b].Pointer, 0, $length, $flags); if (!$code) { $registered.Add($b) }; [int]$code }
function Unregister-Buffer([int]$b) { $code = $deregister.Invoke($domain, $buffers[$b].Fd, $buffers[$b].Pointer, $length); if (!$code) { $null = $registered.Remove($b) }; [int]$code }

try {
    Say "mode=$($want.Mode) size_mb=$($want.Size) buffers=$count laps=$laps live=$live"; Say "free_mb_before=$(Get-FreeMB)"; Say "held_before $(Get-Held)"
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, $domain); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code 0x$($code.ToString('X'))." }
    $path = $M::StringToCoTaskMemUTF8("file:///$($Phone.Library)?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code 0x$($code.ToString('X'))." }; $handle = [uint64]$a[1]

    # The buffers, each allocated and filled once, in place
    $t0 = Now
    for ([int]$b = 0; $b -lt $count; $b++) {
        [int]$free = Get-FreeMB; if ($free - $size / $MB -lt [int]$want.Reserve) { Say "guard: $free MiB free, $($want.Reserve) have to stay; stopped at $b buffers"; break }
        $p = $allocate.Invoke(25, [uint32]0, $size); if ($p -eq [IntPtr]::Zero) { Say "rpcmem_alloc gave nothing at buffer $b"; break }
        [int]$fd = $toFile.Invoke($p); if ($fd -lt 0) { $release.Invoke($p); throw 'rpcmem_to_fd failed' }
        $buffers.Add([pscustomobject]@{ Pointer = $p; Fd = $fd })
        [int]$pages = $size -shr 12; [int]$tag = ($b + 1) -shl 20
        for ([int]$n = 0; $n -lt $pages; $n++) { $M::WriteInt32($p, ($n -shl 12) + (($n -band 1023) -shl 2), $tag -bor $n) }
    }
    [Threading.Thread]::MemoryBarrier()
    Say "allocate_fill_ms=$(Show (Ms $t0)) buffers_allocated=$($buffers.Count) bytes=$([long]$buffers.Count * $size)"; Say "free_mb_allocated=$(Get-FreeMB)"; Say "held_allocated $(Get-Held)"
    if ($buffers.Count -ne $count) { throw 'Not every buffer was allocated.' }

    if ($want.Mode -eq 'count') {
        # The other flag, tried once while nothing is registered
        $t0 = Now; [int]$code = Register-Buffer 0 $nomap; Say "nomap b=0 rc=$code ms=$(Show (Ms $t0))"; if (!$code) { Say "nomap release rc=$(Unregister-Buffer 0)" }
        [int]$refused = -1
        for ([int]$b = 0; $b -lt $count; $b++) {
            $t0 = Now; [int]$code = Register-Buffer $b; $ms = Ms $t0
            Say "register b=$b fd=$($buffers[$b].Fd) rc=$code ms=$(Show $ms) $(Get-Held)"
            if ($code) { $refused = $b; break }
        }
        Say "delayed_at_once=$($registered.Count) bytes=$([long]$registered.Count * $size)"
        if ($refused -ge 0) {
            # What makes room again, one thing at a time
            [int]$code = Unregister-Buffer 0; Say "release b=0 rc=$code $(Get-Held)"
            $t0 = Now; [int]$code = Register-Buffer $refused; Say "after_releasing_one refused_b=$refused rc=$code ms=$(Show (Ms $t0))"; if (!$code) { $null = Unregister-Buffer $refused }
            foreach ($b in @($registered)) { $t0 = Now; [int]$code = Unregister-Buffer $b; Say "release b=$b rc=$code ms=$(Show (Ms $t0))" }
            Say "after_releasing_all held $(Get-Held)"
            $t0 = Now; [int]$code = Register-Buffer $refused; Say "after_releasing_all refused_b=$refused rc=$code ms=$(Show (Ms $t0))"; if (!$code) { $null = Unregister-Buffer $refused }
            $t0 = Now; [int]$code = Register-Buffer 0; Say "a_buffer_registered_before b=0 rc=$code ms=$(Show (Ms $t0))"; if (!$code) { $null = Unregister-Buffer 0 }
            [int]$code = Register-Buffer $refused $nomap; Say "nomap refused_b=$refused rc=$code"; if (!$code) { $null = Unregister-Buffer $refused }
            # The control: memory freed, which gives room back
            foreach ($f in @(0..($count - 1) | Where-Object { $_ -ne $refused } | Select-Object -First 4)) { $release.Invoke($buffers[$f].Pointer); $buffers[$f].Pointer = [IntPtr]::Zero }
            $t0 = Now; [int]$code = Register-Buffer $refused; Say "after_freeing_four refused_b=$refused rc=$code ms=$(Show (Ms $t0)) $(Get-Held)"; if (!$code) { $null = Unregister-Buffer $refused }
        }
    }
    else {
        # The mailbox alone is mapped for the whole call
        $mail = [pscustomobject]@{ Pointer = $allocate.Invoke(25, [uint32]0, $mailBytes); At = [uint64]0 }
        if ($mail.Pointer -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave no mailbox' }
        $a = [object[]]@([int]$domain, [int]$toFile.Invoke($mail.Pointer), [int]0, [uint64]$mail.Pointer.ToInt64(), [UIntPtr]::new([uint64]$mailBytes), [uint64]0)
        [int]$code = $map.DynamicInvoke($a); if ($code) { throw "The mailbox did not map, code $code" }; $mail.At = [uint64]$a[5]
        $base = $mail.Pointer; [byte[]]$zero = [byte[]]::new($mailBytes); $M::Copy($zero, 0, $base, $mailBytes)

        $in = $M::AllocHGlobal($inBytes + 128); $out = $M::AllocHGlobal($outBytes + 128); $config = $M::AllocHGlobal(32); $args3 = $M::AllocHGlobal(48)
        $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
        for ([int]$n = 0; $n -lt 128; $n += 8) { $M::WriteInt64($out, $n, 0L) }
        foreach ($pair in @(0, 1), @(4, [long]$mail.At), @(8, $mailBytes), @(12, [long]$mail.At), @(16, $mailBytes)) { $M::Copy([BitConverter]::GetBytes([uint32]$pair[1]), 0, [IntPtr]::Add($config, $pair[0]), 4) }
        [int]$k = 0; foreach ($pair in @($config, 20), @($in, $inBytes), @($out, $outBytes)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
        [uint32[]]$words = @([uint32]$total, $waitTicks, [uint32]0, [uint32]0, [uint32]0, [uint32]0, [uint32]$mail.At, [uint32]($size / $MB), [uint32]$size)
        [byte[]]$head = [byte[]]::new($inBytes); [Buffer]::BlockCopy($words, 0, $head, 0, 4 * $words.Length); $M::Copy($head, 0, $in, $inBytes)
        [Threading.Thread]::MemoryBarrier()
        $space = [runspacefactory]::CreateRunspace([initialsessionstate]::CreateDefault2()); $space.Open()
        $shell = [powershell]::Create(); $shell.Runspace = $space; $null = $shell.AddScript('param($call,$handle,$block) $call.DynamicInvoke([object[]]@($handle,[uint32]0x03020100,$block))').AddArgument($Phone.Invoke).AddArgument($handle).AddArgument($args3)
        $start = Now; $running = $shell.BeginInvoke()

        [int]$next = 0; [int]$released = 0; [string]$gaveUp = ''; [int]$refused = -1; $progressed = Now
        while ($released -lt $total) {
            [int]$consumed = $M::ReadInt32($base, 128)
            # release what the chip has unmapped, oldest first
            if ($released -lt $consumed) {
                [int]$b = $released % $count
                $t0 = Now; [int]$code = Unregister-Buffer $b; $ms = Ms $t0
                Say "release k=$released b=$b fd=$($buffers[$b].Fd) rc=$code ms=$(Show $ms) $(Get-Held)"
                if ($code) { $gaveUp = "fastrpc_munmap refused with $code at handle $released"; break }
                $released++; $progressed = Now; continue
            }
            if ($next -lt $total -and $next - $released -lt $live -and $refused -lt 0) {
                [int]$b = $next % $count; [int]$before = $next - $consumed
                $t0 = Now; [int]$code = Register-Buffer $b; $ms = Ms $t0; [int]$after = $next - $M::ReadInt32($base, 128)
                Say "register k=$next b=$b fd=$($buffers[$b].Fd) rc=$code ms=$(Show $ms) chip_had_before=$before chip_had_after=$after $(Get-Held)"
                if ($code) { $refused = $next; continue }
                $M::WriteInt32($base, 16 + 4 * ($next % 4), $buffers[$b].Fd); [Threading.Thread]::MemoryBarrier()
                $next++; $M::WriteInt32($base, 0, $next); [Threading.Thread]::MemoryBarrier(); $progressed = Now; continue
            }
            if ($refused -ge 0 -and $released -ge $next) { break }
            if ($running.IsCompleted -and $M::ReadInt32($base, 128) -le $released) { $gaveUp = "the call ended with $released of $total handles done"; break }
            if ((Ms $progressed) -gt 10000) { $gaveUp = "nothing moved in 10 s at $released of $total"; break }
            [Threading.Thread]::Sleep(0)
        }
        $loop = Now
        if ($gaveUp -or $refused -ge 0) { $M::WriteInt32($base, 4, 1); [Threading.Thread]::MemoryBarrier() }
        if (!$running.AsyncWaitHandle.WaitOne(20000)) { throw "The call did not return within 20 s. $gaveUp" }
        $end = Now; $codes = @($shell.EndInvoke($running)); $running = $null
        [int]$code = $codes[-1]; [int]$consumed = $M::ReadInt32($base, 128); [long]$ticks = ($M::ReadInt32($base, 136) -band 4294967295L); [long]$cycles = ($M::ReadInt32($base, 140) -band 4294967295L)
        Say "call code=$code state=$($M::ReadInt32($base, 132)) consumed=$consumed produced=$($M::ReadInt32($base, 0)) refused_at=$refused gave_up=$gaveUp"
        Say "times wall=$(Show (Ms $start $end)) host_loop=$(Show (Ms $start $loop)) dsp_call=$(Show ($ticks / 19200.0)) dsp_mhz=$(if ($ticks) { Show ($cycles * 19.2 / $ticks) } else { 0 }) bytes=$([long]$consumed * $size)"
        [byte[]]$d = [byte[]]::new(256)
        for ([int]$k = 0; $k -lt $consumed; $k++) {
            $M::Copy([IntPtr]::Add($base, 4096 + 256 * $k), $d, 0, 256); Say "digest=$k $($k % $count) $([Convert]::ToHexString($d))"
            [int]$r = 32768 + 64 * $k
            Say "slot=$k $((@(0, 4, 8, 12, 16, 20, 24, 28) | ForEach-Object { $M::ReadInt32($base, $r + $_) -band 4294967295L }) -join ' ')"
        }
    }
    Say "finished=$($want.Mode)"
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    # Nothing the chip may still be using is released
    if ($null -ne $running) { try { $M::WriteInt32($mail.Pointer, 4, 1) } catch { }; if ($running.AsyncWaitHandle.WaitOne(20000)) { $running = $null } }
    if ($null -eq $running) {
        foreach ($b in @($registered)) { try { [int]$code = Unregister-Buffer $b; if ($code) { Say "note=release of buffer $b code $code" } } catch { Say 'note=release failed' } }
        foreach ($one in $buffers) { if ($one.Pointer -ne [IntPtr]::Zero) { $release.Invoke($one.Pointer) } }
        if ($null -ne $mail -and $mail.At) { $null = $unmap.Invoke($domain, [uint64]$mail.At, [UIntPtr]::new([uint64]$mailBytes)); $release.Invoke($mail.Pointer) }
        if ($handle) { $null = $Phone.Close.DynamicInvoke([object[]]@($handle)) }
        if ($shell) { $shell.Dispose() }
    }
    else { Say 'note=the call is still out; memory is left to the end of the app' }
    Say "free_mb_after=$(Get-FreeMB)"; Say "held_after $(Get-Held)"
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
