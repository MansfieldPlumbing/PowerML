#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): one of the MLP slice's matrix runs (New-MlpSlice.ps1's files, New-HmxRunLibrary.ps1's library) with 1, 2 and 4
# groups of 64 rows and the most the library holds, for each weight load. Group g's rows are the file's rows turned by g (row r is row (r + g) mod 64), so that a group
# that lands in another's place is seen. For each, one cold call and then warm ones; the outputs of the last call with one group and with the most go back. Arguments: Warm.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
try {
    $tiles, $depth, $most = [int[]][IO.File]::ReadAllText([IO.Path]::Combine($Phone.Directory, 'mlp-run.txt')).Split(' ')
    [int]$tileWeights = 256 * $depth; [int]$groupBytes = 2048 * $depth
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $path = $M::StringToCoTaskMemUTF8('file:///libbg_mlp_skel.so?bg_mlp_skel_handle_invoke&_modver=1.0&_dom=cdsp')
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    [int]$actBytes = $most * $groupBytes; [int]$weightBytes = 4096 + $tiles * $tileWeights; [int]$output = 4096 + $tiles * $most * 8192
    $map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
    $mapped = [Collections.Generic.List[object]]::new()
    foreach ($bytes in $weightBytes, 65536) {
        $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
        $mapped.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
    }
    $weightsAt = $mapped[0].Pointer
    [byte[]]$weights = [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, 'mlp-weights.bin')); if ($weights.Length -ne $tiles * $tileWeights) { throw 'The weights are not this size.' }
    $M::Copy($weights, 0, [IntPtr]::Add($weightsAt, 4096), $weights.Length)
    [byte[]]$base = [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, 'mlp-acts.bin')); [byte[]]$acts = [byte[]]::new($actBytes)
    for ([int]$g = 0; $g -lt $most; $g++) { for ([int]$b = 0; $b -lt $depth; $b++) { for ([int]$r = 0; $r -lt 64; $r++) { [Array]::Copy($base, 2048 * $b + 32 * (($r + $g) % 64), $acts, $g * $groupBytes + 2048 * $b + 32 * $r, 32) } } }
    [byte[]]$tables = [byte[]]::new(4096); [int]$p = 0; foreach ($e in 24, 16, 8, 1) { for ([int]$column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($tables, 256 * $p + 4 * $column) }; $p++ }
    $M::Copy($tables, 0, $mapped[1].Pointer, 4096)
    $config = $M::AllocHGlobal(32); $in = $M::AllocHGlobal($actBytes + 128); $out = $M::AllocHGlobal($output + 128); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    [int]$k = 0; foreach ($word in 1L, [long]$mapped[0].At, [long]$weightBytes, [long]$mapped[1].At, 4096L) { $M::Copy([BitConverter]::GetBytes([uint32]$word), 0, [IntPtr]::Add($config, $k), 4); $k += 4 }
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, $actBytes), @($out, $output)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    $M::Copy($acts, 0, $in, $actBytes); [byte[]]$record = [byte[]]::new(192); [byte[]]$zero = [byte[]]::new($output)
    foreach ($groups in @(1, 2, 4, 6, 16, $most | Where-Object { $_ -le $most } | Sort-Object -Unique)) {
        $M::WriteInt32($weightsAt, 0, 1); $M::WriteInt32($weightsAt, 4, $groups); $M::WriteInt32($weightsAt, 8, 0)
        for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
            $M::Copy($zero, 0, $out, $output); [Threading.Thread]::MemoryBarrier()
            $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
            [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 192)
            Say "pass=$groups $pass rc=$code done=$([BitConverter]::ToInt32($record, 44)) power=$([BitConverter]::ToInt32($record, 16)) ticks=$([BitConverter]::ToInt64($record, 96)) cycles=$([BitConverter]::ToInt64($record, 104)) call=$([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0)) split=$((112, 116, 120, 124, 128, 176 | ForEach-Object { [BitConverter]::ToUInt32($record, $_) }) -join ',')"
            if ($code) { break }
        }
        if ($groups -eq 1 -or $groups -eq $most) { [byte[]]$sums = [byte[]]::new($tiles * $groups * 8192); $M::Copy([IntPtr]::Add($out, 4096), $sums, 0, $sums.Length); Say "sums=$groups $([Convert]::ToBase64String($sums))" }
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=mlp'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
