#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): delayed handles, with no copy of any buffer.
# Buffers are allocated and filled once, in place, and registered with fastrpc_mmap(domain, fd, base, 0, size, FASTRPC_MAP_FD_DELAYED). llama.cpp's Hexagon backend works this way; none of its code is here.
# Arguments: Size (MiB of a buffer), Buffers, Reserve (MiB that must stay free),
#   Alloc (rpcmem = rpcmem_alloc, alloc2 = rpcmem_alloc2, heap = /dev/dma_heap/system without rpcmem), Flags (of the rpcmem call),
#   Sessions (1 or 2; the second is asked for as bonsai/phone-test/Bonsai.Sessions.ps1 does), Probe (1: the library of New-RingStreamLibrary.ps1 -Probe is called, and the chip tries HAP_mmap on file numbers).
# Every session registers buffers, one after another, until one is refused. Then, in the first session, it tries what makes room.
# Session options of every open: remote_session_control 2 (unsigned code) for the domain, nothing else; the first session is the default one of domain 3.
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
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$register = & $abi.BindExport $native 'fastrpc_mmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [int], [UIntPtr], [int])); $deregister = & $abi.BindExport $native 'fastrpc_munmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [UIntPtr]))

$map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))

[int]$MB = 1048576; [int]$size = [int]$want.Size * $MB; [int]$count = $want.Buffers; [int]$delayed = 3; [int]$nomap = 16; [int]$wantSessions = $want.Sessions; [bool]$probe = $want.Probe -eq '1'; [string]$how = $want.Alloc; [uint32]$allocFlags = $want.Flags
$length = [UIntPtr]::new([uint64]$size)
$buffers = [Collections.Generic.List[object]]::new(); $registered = [Collections.Generic.List[object]]::new(); $sessions = [Collections.Generic.List[object]]::new()

# not every build of the library exports rpcmem_alloc2; llama.cpp then uses rpcmem_alloc with the same heap and flags
if ($how -eq 'alloc2') { $alloc2 = & $abi.BindExport $native 'rpcmem_alloc2' ([IntPtr]) ([Type[]]@([int], [uint32], [UIntPtr])) }
if ($how -eq 'heap') {
    $libc = [Runtime.InteropServices.NativeLibrary]::Load('libc.so')
    $openFile = & $abi.BindExport $libc 'open' ([int]) ([Type[]]@([IntPtr], [int])); $ioctl = & $abi.BindExport $libc 'ioctl' ([int]) ([Type[]]@([int], [UIntPtr], [IntPtr])); $closeFile = & $abi.BindExport $libc 'close' ([int]) ([Type[]]@([int]))
    $mapPages = & $abi.BindExport $libc 'mmap' ([IntPtr]) ([Type[]]@([IntPtr], [UIntPtr], [int], [int], [int], [long])); $unmapPages = & $abi.BindExport $libc 'munmap' ([int]) ([Type[]]@([IntPtr], [UIntPtr]))
    $heap = $openFile.Invoke($M::StringToCoTaskMemUTF8('/dev/dma_heap/system'), 0); Say "dma_heap_open fd=$heap"; if ($heap -lt 0) { throw '/dev/dma_heap/system did not open.' }
}
function New-Buffer {
    if ($how -eq 'heap') {
        # struct dma_heap_allocation_data: length, then fd out, fd flags (read and write, close on exec), heap flags; DMA_HEAP_IOCTL_ALLOC = 0xC0184800
        $ask = $M::AllocHGlobal(24); $M::WriteInt64($ask, 0, [long]$size); $M::WriteInt32($ask, 8, 0); $M::WriteInt32($ask, 12, 0x80002); $M::WriteInt64($ask, 16, 0L)
        if ($ioctl.Invoke($heap, [UIntPtr]::new([uint64]3222816768), $ask)) { return $null }
        [int]$fd = $M::ReadInt32($ask, 8); $p = $mapPages.Invoke([IntPtr]::Zero, $length, 3, 1, $fd, 0L); if ($p.ToInt64() -eq -1) { $null = $closeFile.Invoke($fd); return $null }
    }
    else {
        $p = if ($how -eq 'alloc2') { $alloc2.Invoke(25, $allocFlags, $length) } else { $allocate.Invoke(25, $allocFlags, $size) }
        if ($p -eq [IntPtr]::Zero) { return $null }
        [int]$fd = $toFile.Invoke($p); if ($fd -lt 0 -and !($allocFlags -band 0x40000000)) { $release.Invoke($p); return $null }
    }
    [pscustomobject]@{ Pointer = $p; Fd = $fd; Freed = $false }
}
function Remove-Buffer($one) {
    if ($one.Freed) { return }
    if ($how -eq 'heap') { $null = $unmapPages.Invoke($one.Pointer, $length); $null = $closeFile.Invoke($one.Fd) } else { $release.Invoke($one.Pointer) }
    $one.Freed = $true
}
function Register-Buffer($session, [int]$b, [int]$flags = $delayed) { $code = $register.Invoke($session.Domain, $buffers[$b].Fd, $buffers[$b].Pointer, 0, $length, $flags); if (!$code) { $registered.Add([pscustomobject]@{ Session = $session; B = $b }) }; [int]$code }
function Unregister-Buffer($session, [int]$b) { $code = $deregister.Invoke($session.Domain, $buffers[$b].Fd, $buffers[$b].Pointer, $length); if (!$code) { foreach ($r in @($registered)) { if ($r.B -eq $b -and $r.Session.Number -eq $session.Number) { $null = $registered.Remove($r) } } }; [int]$code }

function Open-Session([int]$number) {
    $block = $M::AllocHGlobal(64); $name = $M::StringToCoTaskMemUTF8('cdsp'); [int]$domain = 3; [int]$id = 0
    $text = "file:///$($Phone.Library)?kokoro_generator_tail_skel_handle_invoke&_modver=1.0"
    $clear = { for ([int]$k = 0; $k -lt 64; $k += 8) { $M::WriteInt64($block, $k, 0L) } }
    if ($number) {
        # request 13: a new session of the domain
        $title = $M::StringToCoTaskMemUTF8("ring$number")
        & $clear; $M::WriteIntPtr($block, 0, $name); $M::WriteInt32($block, 8, 4); $M::WriteIntPtr($block, 16, $title); $M::WriteInt32($block, 24, 5); $M::WriteInt32($block, 32, $number)
        [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]13, $block, [uint32]40))
        if ($code) { Say "session_reserve number=$number rc=$code (0x$($code.ToString('X')))"; $domain = 3 + 4 * $number; $id = $number }
        else { $domain = $M::ReadInt32($block, 28); $id = $M::ReadInt32($block, 32); Say "session_reserve number=$number rc=0 domain=$domain id=$id" }
    }
    & $clear; $M::WriteInt32($block, 0, $domain); $M::WriteInt32($block, 4, 1); [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8))
    if ($code) { Say "session=$number unsigned_rc=$code (0x$($code.ToString('X'))) domain=$domain"; if (!$number) { throw 'Unsigned code was refused.' } }
    $path = $M::StringToCoTaskMemUTF8("$text&_dom=cdsp$($id ? "&_session=$id" : '')"); $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a)
    if ($code) { Say "session=$number open_rc=$code (0x$($code.ToString('X'))) domain=$domain id=$id"; return $null }
    $s = [pscustomobject]@{ Number = $number; Domain = $domain; Handle = [uint64]$a[1]; Mail = $null; At = [uint64]0; In = [IntPtr]::Zero; Block = [IntPtr]::Zero }
    Say "session=$number open_rc=0 domain=$domain id=$id"
    if ($probe) {
        $s.Mail = $allocate.Invoke(25, [uint32]1, 65536); $a = [object[]]@([int]$domain, [int]$toFile.Invoke($s.Mail), [int]0, [uint64]$s.Mail.ToInt64(), [UIntPtr]::new([uint64]65536), [uint64]0)
        [int]$code = $map.DynamicInvoke($a); if ($code) { Say "session=$number mailbox_map_rc=$code"; return $null }; $s.At = [uint64]$a[5]
        $s.In = [IntPtr](($M::AllocHGlobal(26752).ToInt64() + 127) -band -128L); $out = [IntPtr](($M::AllocHGlobal(65664).ToInt64() + 127) -band -128L); $config = $M::AllocHGlobal(32); $s.Block = $M::AllocHGlobal(48)
        foreach ($pair in @(0, 1), @(4, [long]$s.At), @(8, 65536), @(12, [long]$s.At), @(16, 65536)) { $M::Copy([BitConverter]::GetBytes([uint32]$pair[1]), 0, [IntPtr]::Add($config, $pair[0]), 4) }
        [int]$k = 0; foreach ($pair in @($config, 20), @($s.In, 26624), @($out, 65536)) { $M::WriteIntPtr($s.Block, 16 * $k, $pair[0]); $M::WriteInt64($s.Block, 16 * $k + 8, [long]$pair[1]); $k++ }
    }
    $sessions.Add($s); $s
}
# The chip tries HAP_mmap on the file numbers of these buffers, one at a time, reads each one's first word and unmaps it
function Invoke-Probe($s, [int[]]$which, [string]$what) {
    for ([int]$k = 0; $k -lt 26624; $k += 8) { $M::WriteInt64($s.In, $k, 0L) }; for ([int]$k = 0; $k -lt 65536; $k += 8) { $M::WriteInt64($s.Mail, $k, 0L) }
    $M::WriteInt32($s.In, 0, $which.Length); $M::WriteInt32($s.In, 8, $size); $M::Copy([BitConverter]::GetBytes([uint32]$s.At), 0, [IntPtr]::Add($s.In, 24), 4); for ([int]$k = 0; $k -lt $which.Length; $k++) { $M::WriteInt32($s.In, 32 + 4 * $k, $buffers[$which[$k]].Fd) }
    [Threading.Thread]::MemoryBarrier(); [int]$code = $Phone.Invoke.DynamicInvoke([object[]]@($s.Handle, [uint32]0x03020100, $s.Block))
    [int]$done = $M::ReadInt32($s.Mail, 128); [int]$mapped = 0; [int]$right = 0; $ticks = [Collections.Generic.List[double]]::new(); $first = ''
    for ([int]$k = 0; $k -lt $done; $k++) {
        [int]$r = 32768 + 64 * $k; [int]$at = $M::ReadInt32($s.Mail, $r); [int]$word = $M::ReadInt32($s.Mail, $r + 4)
        if ($at -ne -1) { $mapped++; if ($word -eq (($which[$k] + 1) -shl 20)) { $right++ }; $ticks.Add($M::ReadInt32($s.Mail, $r + 8) / 19200.0); if (!$first) { $first = "first_at=0x$($at.ToString('X8')) unmap_rc=$($M::ReadInt32($s.Mail, $r + 12))" } }
    }
    Say "probe=$what session=$($s.Number) rc=$code asked=$($which.Length) done=$done mapped=$mapped first_word_right=$right hap_mmap_ms=$(($ticks | ForEach-Object { Show $_ }) -join ',') $first"
}

try {
    Say "size_mb=$($want.Size) buffers=$count alloc=$how flags=0x$($allocFlags.ToString('X')) sessions=$wantSessions probe=$probe"; Say "free_mb_before=$(Get-FreeMB)"
    $first = Open-Session 0; if (!$first) { throw 'No session.' }

    # The buffers, each allocated and filled once, in place; all of them before any is registered
    $t0 = Now
    for ([int]$b = 0; $b -lt $count; $b++) {
        [int]$free = Get-FreeMB; if ($free - $size / $MB -lt [int]$want.Reserve) { Say "guard: $free MiB free, $($want.Reserve) have to stay; stopped at $b buffers"; break }
        $one = New-Buffer; if (!$one) { Say "allocation failed at buffer $b"; break }
        $buffers.Add($one); [int]$pages = $size -shr 12; [int]$tag = ($b + 1) -shl 20
        for ([int]$n = 0; $n -lt $pages; $n++) { $M::WriteInt32($one.Pointer, ($n -shl 12) + (($n -band 1023) -shl 2), $tag -bor $n) }
    }
    [Threading.Thread]::MemoryBarrier()
    Say "allocate_fill_ms=$(Show (Ms $t0)) buffers_allocated=$($buffers.Count) first_fd=$($buffers[0].Fd) free_mb_allocated=$(Get-FreeMB)"
    if ($buffers.Count -ne $count) { throw 'Not every buffer was allocated.' }

    $t0 = Now; [int]$code = Register-Buffer $first 0 $nomap; Say "nomap b=0 rc=$code ms=$(Show (Ms $t0))"; if (!$code) { Say "nomap release rc=$(Unregister-Buffer $first 0)" }
    if ($probe) { Invoke-Probe $first ([int[]](0..($count - 1))) 'nothing_registered' }

    [int]$next = 0; [int]$refused = -1
    for ([int]$n = 0; $n -lt $wantSessions; $n++) {
        $s = if ($n) { Open-Session $n } else { $first }; if (!$s) { break }
        [int]$from = $next
        while ($next -lt $count) { [int]$code = Register-Buffer $s $next; if ($code) { Say "refused session=$n b=$next rc=$code"; if (!$n) { $refused = $next }; break }; $next++ }
        Say "session=$n registered=$($next - $from) total=$next total_bytes=$([long]$next * $size)"
        if ($probe -and $next -gt $from) { Invoke-Probe $s ([int[]]($from..($next - 1))) 'registered' }
    }
    if ($refused -ge 0 -and $wantSessions -eq 1) {
        if ($probe) {
            # Everything has been mapped and unmapped by the chip. Now the host releases all of it.
            foreach ($r in @($registered)) { $null = Unregister-Buffer $r.Session $r.B }
            [int]$code = Register-Buffer $first $refused; Say "after_chip_unmap_and_host_release refused_b=$refused rc=$code"; if (!$code) { $null = Unregister-Buffer $first $refused }
        }
        else {
            [int]$code = Unregister-Buffer $first 0; [int]$code2 = Register-Buffer $first $refused; Say "after_releasing_one release_rc=$code refused_b=$refused rc=$code2"; if (!$code2) { $null = Unregister-Buffer $first $refused }
            foreach ($r in @($registered)) { $null = Unregister-Buffer $r.Session $r.B }
            [int]$code = Register-Buffer $first $refused; Say "after_releasing_all refused_b=$refused rc=$code"; if (!$code) { $null = Unregister-Buffer $first $refused }
            foreach ($f in @(0..($count - 1) | Where-Object { $_ -ne $refused } | Select-Object -First 4)) { Remove-Buffer $buffers[$f] }
            [int]$code = Register-Buffer $first $refused; Say "after_freeing_four refused_b=$refused rc=$code"; if (!$code) { $null = Unregister-Buffer $first $refused }
        }
    }
    Say 'finished=count'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    foreach ($r in @($registered)) { try { [int]$code = Unregister-Buffer $r.Session $r.B; if ($code) { Say "note=release of buffer $($r.B) code $code" } } catch { Say 'note=release failed' } }
    foreach ($s in $sessions) { try { if ($s.At) { $null = $unmap.Invoke($s.Domain, [uint64]$s.At, [UIntPtr]::new([uint64]65536)) }; if ($s.Mail) { $release.Invoke($s.Mail) }; $null = $Phone.Close.DynamicInvoke([object[]]@($s.Handle)) } catch { Say 'note=close failed' } }
    foreach ($one in $buffers) { try { Remove-Buffer $one } catch { Say 'note=free failed' } }
    Say "free_mb_after=$(Get-FreeMB)"
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
