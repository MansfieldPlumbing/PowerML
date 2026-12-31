#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): how fast DMA reads mapped buffers into fast memory (New-RingStreamLibrary.ps1 -Dma), with 1, 2 and 4 engines.
# For each number of engines the buffers are allocated, filled and mapped anew, so the first pass is the first read through a new mapping; the passes after it read the same set again.
# Variants (read-variants.txt, a line each: tag, rpcmem flags, engines): the library libbg_rd_<tag>_skel.so is opened, the buffers are allocated with those flags (0 uncached on the CPU side, 1 cached).
# Megabyte m of buffer b is the byte (29 b + m) mod 256. No buffer is copied. Arguments: Buffers (of 256 MiB), Passes, Reserve (MiB that must stay free).
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Get-FreeMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('MemAvailable:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
function Get-Word([IntPtr]$at, [int]$offset) { [BitConverter]::ToUInt32([BitConverter]::GetBytes($M::ReadInt32($at, $offset)), 0) }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
$libc = [Runtime.InteropServices.NativeLibrary]::Load('libc.so'); $fill = & $abi.BindExport $libc 'memset' ([IntPtr]) ([Type[]]@([IntPtr], [int], [UIntPtr]))
function New-Mapped([int]$bytes, [uint32]$flags = 0) {
    $p = $allocate.Invoke(25, $flags, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
    $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { $release.Invoke($p); throw "remote_mem_map failed, code $code" }
    [pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] }
}
function Remove-Mapped($one) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
[int]$count = [int]$want.Buffers; $set = [Collections.Generic.List[object]]::new(); $mail = $null; $handle = [uint64]0
try {
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $mail = New-Mapped 65536; $base = $mail.Pointer
    $in = $M::AllocHGlobal(26752); $out = $M::AllocHGlobal(65664); $config = $M::AllocHGlobal(32); $args3 = $M::AllocHGlobal(48); [byte[]]$zero = [byte[]]::new(65536)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    foreach ($pair in @(0, 1), @(4, [long]$mail.At), @(8, 65536), @(12, [long]$mail.At), @(16, 65536)) { $M::Copy([BitConverter]::GetBytes([uint32]$pair[1]), 0, [IntPtr]::Add($config, $pair[0]), 4) }
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, 26624), @($out, 65536)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    foreach ($entry in [IO.File]::ReadAllLines([IO.Path]::Combine($Phone.Directory, 'read-variants.txt'))) {
    $tag, $flags, $list = $entry.Split(' ')
    $path = $M::StringToCoTaskMemUTF8("file:///libbg_rd_${tag}_skel.so?bg_rd_${tag}_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { Say "open=$tag rc=$code"; continue }; $handle = [uint64]$a[1]
    foreach ($engines in [int[]]$list.Split(',')) {
        for ([int]$b = 0; $b -lt $count; $b++) {
            if ((Get-FreeMB) - 256 -lt [int]$want.Reserve) { throw "guard at buffer $b" }
            $one = New-Mapped 268435456 ([uint32]$flags); $set.Add($one)
            for ([int]$meg = 0; $meg -lt 256; $meg++) { $null = $fill.Invoke([IntPtr]::Add($one.Pointer, $meg * 1MB), (29 * $b + $meg) -band 255, [UIntPtr]::new([uint64]1MB)) }
        }
        Say "variant=$tag engines=$engines mapped=$count free_mb=$(Get-FreeMB)"
        [uint32[]]$words = [uint32[]]::new(48); $words[0] = $engines; $words[6] = [uint32]$mail.At
        for ([int]$b = 0; $b -lt $count; $b++) { $words[9 + $b] = [uint32]$set[$b].At }
        [int]$chunks = 128 * $count
        foreach ($e in 0..($engines - 1)) { $words[40 + 2 * $e] = [uint32]($chunks * $e / $engines); $words[41 + 2 * $e] = [uint32]($chunks * ($e + 1) / $engines) }
        [byte[]]$head = [byte[]]::new(26624); [Buffer]::BlockCopy($words, 0, $head, 0, 192)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        foreach ($pass in 1..([int]$want.Passes)) {
            $M::Copy($zero, 0, $base, 65536); $M::Copy($head, 0, $in, 26624); [Threading.Thread]::MemoryBarrier()
            [int]$code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
            Say "call variant=$tag power=$($M::ReadInt32($out, 16)) engines=$engines pass=$pass rc=$code state=$($M::ReadInt32($base, 132)) ticks=$(Get-Word $base 136) cycles=$(Get-Word $base 140) at=$($clock.ElapsedMilliseconds)"
            foreach ($e in 0..($engines - 1)) { [int]$r = 32768 + 64 * $e; Say "engine=$tag $engines $pass $e $(Get-Word $base $r) $(Get-Word $base ($r + 4)) $(Get-Word $base ($r + 8)) $(Get-Word $base ($r + 12))" }
        }
        foreach ($one in $set) { Remove-Mapped $one }; $set.Clear()
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle)); $handle = [uint64]0
    }
    Say 'finished=read'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    foreach ($one in $set) { Remove-Mapped $one }
    if ($mail) { Remove-Mapped $mail }
    if ($handle) { $null = $Phone.Close.DynamicInvoke([object[]]@($handle)) }
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
