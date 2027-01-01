#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): times the variants of the 64-row gate projection (New-GateTimingLibraries.ps1). For each, in one open session,
# one cold call and then warm ones. The five buffers are registered as the experiment's own device test registers them. Arguments: Warm (number of warm calls).
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$register = & $abi.BindExport $native 'remote_register_buf' ([void]) ([Type[]]@([IntPtr], [int], [int]))
try {
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    foreach ($entry in [IO.File]::ReadAllLines([IO.Path]::Combine($Phone.Directory, 'gate-variants.txt'))) {
        $info = @{}; foreach ($pair in $entry.Split(' ')) { $two = $pair.Split('=', 2); if ($two.Length -eq 2) { $info[$two[0]] = $two[1] } }
        $tag = $entry.Split(' ')[0]; [int]$small = $info.small; [int]$head = $info.head
        $given = [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, "gate-given-$tag.bin"))
        $path = $M::StringToCoTaskMemUTF8("file:///libbg_${tag}_skel.so?bg_${tag}_skel_handle_invoke&_modver=1.0&_dom=cdsp")
        $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { Say "open=$tag rc=$code"; continue }; $handle = [uint64]$a[1]
        $output = [int]([Math]::Ceiling(($small + 128) / 4096.0) * 4096); $sizes = @(4096, 4096, [int]([Math]::Ceiling($given.Length / 4096.0) * 4096), 4096, $output)
        $buffers = @(foreach ($size in $sizes) { $p = $allocate.Invoke(25, [uint32]0, $size); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }; $register.Invoke($p, $size, $toFile.Invoke($p)); $p })
        $M::WriteInt32($buffers[0], 0, 2); $M::WriteInt32($buffers[1], 0, 0); $M::Copy($given, 0, $buffers[2], $given.Length); $M::WriteInt32($buffers[3], 0, 0)
        $args5 = $M::AllocHGlobal(80); $lengths = @(4, 4, $given.Length, 4, $output)
        for ([int]$i = 0; $i -lt 5; $i++) { $M::WriteIntPtr($args5, 16 * $i, $buffers[$i]); $M::WriteInt64($args5, 16 * $i + 8, [long]$lengths[$i]) }
        $zero = [byte[]]::new($small); $page = [byte[]]::new($small); $clock = [Diagnostics.Stopwatch]::new()
        for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
            $M::Copy($zero, 0, $buffers[4], $small); [Threading.Thread]::MemoryBarrier()
            $clock.Restart(); $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x02040100, $args5)); $clock.Stop()
            [Threading.Thread]::MemoryBarrier(); $M::Copy($buffers[4], $page, 0, $small)
            $out = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$page[$head..($head + 8191)]))
            Say "pass=$tag $pass rc=$code stage=$([BitConverter]::ToInt32($page, 36)) done=$([BitConverter]::ToInt32($page, 44)) ms=$($clock.Elapsed.TotalMilliseconds.ToString('0.0000', [Globalization.CultureInfo]::InvariantCulture)) ticks=$([BitConverter]::ToInt64($page, 8) - [BitConverter]::ToInt64($page, 0)) power=$([BitConverter]::ToInt32($page, 16)) core=$([BitConverter]::ToUInt32($page, 48)) hmx=$([BitConverter]::ToUInt32($page, 52)) clockrc=$([BitConverter]::ToInt32($page, 56)),$([BitConverter]::ToInt32($page, 60)) out=$out"
            if ($code) { break }
        }
        Say "page=$tag $([Convert]::ToBase64String($page))"
        $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
        for ([int]$i = 0; $i -lt 5; $i++) { $register.Invoke($buffers[$i], $sizes[$i], -1); $release.Invoke($buffers[$i]) }
        $M::FreeHGlobal($args5)
    }
    Say 'finished=gate'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
