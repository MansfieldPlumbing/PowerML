#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): delayed handles, with no copy of any buffer.
# Buffers are allocated and filled once, in place, and registered with fastrpc_mmap(domain, fd, base, 0, size, FASTRPC_MAP_FD_DELAYED), which the chip then maps with HAP_mmap.
# llama.cpp's Hexagon backend works this way; none of its code is here.
# Arguments: Size (MiB of a buffer), Buffers, Reserve (MiB that must stay free). It registers every buffer and keeps it until one is refused, then tries what makes room.
# It makes no call to the chip: chip-side HAP_mmap is not written.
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
$register = & $abi.BindExport $native 'fastrpc_mmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [int], [UIntPtr], [int])); $deregister = & $abi.BindExport $native 'fastrpc_munmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [UIntPtr]))

[int]$MB = 1048576; [int]$size = [int]$want.Size * $MB; [int]$count = $want.Buffers; 
[int]$domain = 3; [int]$delayed = 3; [int]$nomap = 16
$length = [UIntPtr]::new([uint64]$size)
$buffers = [Collections.Generic.List[object]]::new(); $registered = [Collections.Generic.List[int]]::new(); $handle = [uint64]0
function Register-Buffer([int]$b, [int]$flags = $delayed) { $code = $register.Invoke($domain, $buffers[$b].Fd, $buffers[$b].Pointer, 0, $length, $flags); if (!$code) { $registered.Add($b) }; [int]$code }
function Unregister-Buffer([int]$b) { $code = $deregister.Invoke($domain, $buffers[$b].Fd, $buffers[$b].Pointer, $length); if (!$code) { $null = $registered.Remove($b) }; [int]$code }

try {
    Say "size_mb=$($want.Size) buffers=$count"; Say "free_mb_before=$(Get-FreeMB)"; Say "held_before $(Get-Held)"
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
    Say "finished=count"
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    foreach ($b in @($registered)) { try { [int]$code = Unregister-Buffer $b; if ($code) { Say "note=release of buffer $b code $code" } } catch { Say 'note=release failed' } }
    foreach ($one in $buffers) { if ($one.Pointer -ne [IntPtr]::Zero) { $release.Invoke($one.Pointer) } }
    if ($handle) { $null = $Phone.Close.DynamicInvoke([object[]]@($handle)) }
    Say "free_mb_after=$(Get-FreeMB)"; Say "held_after $(Get-Held)"
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
