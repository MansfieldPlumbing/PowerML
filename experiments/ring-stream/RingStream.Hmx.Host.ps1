#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): the long matrix run of New-HmxRunLibrary.ps1 with 1, 32, 64 and 128 rows, 128 in both orders.
# The weights are random 2-bit codes (the time does not depend on their values); activations are random bytes, zero in the rows a case leaves out.
# For each case one cold call and then warm ones; the answer keeps the record and the sums of the first, a middle and the last tile of the last call. Arguments: Warm, Tiles.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
[int]$tiles = $want.Tiles ? [int]$want.Tiles : 96; [int]$tileWeights = 40960; [int]$groupBytes = 327680
try {
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $path = $M::StringToCoTaskMemUTF8('file:///libbg_hmx_skel.so?bg_hmx_skel_handle_invoke&_modver=1.0&_dom=cdsp')
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    [int]$actBytes = 2 * $groupBytes; [int]$weightBytes = 4096 + $tiles * $tileWeights; [int]$output = 4096 + $tiles * 2 * 8192
    # the wrapper's entry for data that stays on the phone: the weights and the column tables are mapped and named by their addresses there
    $map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
    $mapped = [Collections.Generic.List[object]]::new()
    foreach ($bytes in $weightBytes, 65536) {
        $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
        $mapped.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
    }
    $weightsAt = $mapped[0].Pointer
    $random = [Random]::new(1); [byte[]]$weights = [byte[]]::new($tiles * $tileWeights); $random.NextBytes($weights); [byte[]]$acts = [byte[]]::new($actBytes); $random.NextBytes($acts)
    $M::Copy($weights, 0, [IntPtr]::Add($weightsAt, 4096), $weights.Length)
    # a column table a plane: 32 scales, half precision, that keep bits 0, 8, 16 or 23 and up, then 32 offsets of 0
    [byte[]]$tables = [byte[]]::new(4096); [int]$p = 0; foreach ($e in 24, 16, 8, 1) { for ([int]$column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($tables, 256 * $p + 4 * $column) }; $p++ }
    $M::Copy($tables, 0, $mapped[1].Pointer, 4096)
    $config = $M::AllocHGlobal(32); $in = $M::AllocHGlobal($actBytes + 128); $out = $M::AllocHGlobal($output + 128); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    [int]$k = 0; foreach ($word in 1L, [long]$mapped[0].At, [long]$weightBytes, [long]$mapped[1].At, 4096L) { $M::Copy([BitConverter]::GetBytes([uint32]$word), 0, [IntPtr]::Add($config, $k), 4); $k += 4 }
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, $actBytes), @($out, $output)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    [byte[]]$zero = [byte[]]::new(8192); [byte[]]$record = [byte[]]::new(128)
    # tag, rows, groups, order, repeats
    foreach ($case in @('r1', 1, 1, 0, 400), @('r32', 32, 1, 0, 400), @('r64', 64, 1, 0, 400), @('r128', 128, 2, 0, 200), @('r2x64', 128, 2, 1, 200)) {
        $tag, $rows, $groups, $order, $repeats = $case
        # row r of a group: its 32 inputs of each block stand at 32 r; rows past the case's count are zero
        [byte[]]$mine = $acts.Clone()
        for ([int]$g = 0; $g -lt 2; $g++) { [int]$used = [Math]::Max(0, [Math]::Min(64, $rows - 64 * $g)); for ([int]$b = 0; $b -lt 160; $b++) { [Array]::Clear($mine, $g * $groupBytes + 2048 * $b + 32 * $used, 32 * (64 - $used)) } }
        $M::WriteInt32($weightsAt, 0, $repeats); $M::WriteInt32($weightsAt, 4, $groups); $M::WriteInt32($weightsAt, 8, $order)
        for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
            $M::Copy($mine, 0, $in, $mine.Length); $M::Copy($zero, 0, $out, 8192); [Threading.Thread]::MemoryBarrier()
            $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
            [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 128)
            Say "pass=$tag $pass rc=$code done=$([BitConverter]::ToInt32($record, 44)) stage=$([BitConverter]::ToInt32($record, 36)) power=$([BitConverter]::ToInt32($record, 16)) repeats=$repeats groups=$groups ticks=$([BitConverter]::ToInt64($record, 96)) cycles=$([BitConverter]::ToInt64($record, 104)) call=$([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0))"
            if ($code) { break }
        }
        foreach ($t in 0, ($tiles / 2 - 1), ($tiles - 1)) {
            [byte[]]$sums = [byte[]]::new(8192 * $groups); $M::Copy([IntPtr]::Add($out, 4096 + $t * 8192 * $groups), $sums, 0, 8192 * $groups)
            Say "sums=$tag $t $([Convert]::ToBase64String($sums))"
        }
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=hmx'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
