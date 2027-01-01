#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): the joined block's library (New-JoinedLibrary.ps1) over New-JoinedSlice.ps1's files. Mode 0 folds each tile
# while the matrix unit goes on to the next; mode 1 runs all the matrix work first and folds after it. Every call's results are compared here, word for word, with the
# expected ones. Arguments: Warm.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Get-File([string]$name) { , [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, $name)) }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
try {
    $shape = [IO.File]::ReadAllText([IO.Path]::Combine($Phone.Directory, 'jn-run.txt')).Split(' '); [int]$tiles = $shape[0]
    # inputs over 32: a third word, 160 where there is none
    [int]$depth = if ($shape.Length -gt 2) { $shape[2] } else { 160 }; [int]$tableBytes = [Math]::Max(10496, (64 * $depth + 128 + 255) -band -256); [int]$planeBytes = 1024 * $depth
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $path = $M::StringToCoTaskMemUTF8('file:///libbg_joined_skel.so?bg_joined_skel_handle_invoke&_modver=1.0&_dom=cdsp')
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    [byte[]]$weights = Get-File 'jn-weights.bin'; [byte[]]$tables = Get-File 'jn-tables.bin'; [byte[]]$acts = Get-File 'jn-acts.bin'; [byte[]]$expected = Get-File 'jn-expected.bin'
    if ($weights.Length -ne 256 * $depth * $tiles -or $tables.Length -ne $tableBytes * $tiles -or $expected.Length -ne 8192 * $tiles -or $acts.Length -ne 2048 * $depth) { throw 'The files are not these sizes.' }
    [int]$weightBytes = 4096 + $weights.Length + $tables.Length; [int]$actBytes = $acts.Length; [int]$results = 4096 + $tiles * 8192 + 32768; [int]$largest = $results + $tiles * $planeBytes
    $map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
    $mapped = [Collections.Generic.List[object]]::new()
    foreach ($bytes in $weightBytes, 65536) {
        $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
        $mapped.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
    }
    $weightsAt = $mapped[0].Pointer
    $M::Copy($weights, 0, [IntPtr]::Add($weightsAt, 4096), $weights.Length); $M::Copy($tables, 0, [IntPtr]::Add($weightsAt, 4096 + $weights.Length), $tables.Length)
    [byte[]]$columns = [byte[]]::new(4096); [int]$p = 0; foreach ($e in 24, 16, 8, 1) { for ([int]$column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($columns, 256 * $p + 4 * $column) }; $p++ }
    $M::Copy($columns, 0, $mapped[1].Pointer, 4096)
    $config = $M::AllocHGlobal(32); $in = $M::AllocHGlobal($actBytes + 128); $out = $M::AllocHGlobal($largest + 128); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    [int]$k = 0; foreach ($word in 1L, [long]$mapped[0].At, [long]$weightBytes, [long]$mapped[1].At, 4096L) { $M::Copy([BitConverter]::GetBytes([uint32]$word), 0, [IntPtr]::Add($config, $k), 4); $k += 4 }
    $M::Copy($acts, 0, $in, $actBytes); [byte[]]$record = [byte[]]::new(192); [byte[]]$zero = [byte[]]::new($largest); [byte[]]$got = [byte[]]::new($tiles * 8192)
    foreach ($mode in 0, 1) {
        $M::WriteInt32($weightsAt, 0, 1); $M::WriteInt32($weightsAt, 4, 1); $M::WriteInt32($weightsAt, 8, $mode)
        [int]$output = if ($mode) { $largest } else { $results }
        [int]$k = 0; foreach ($pair in @($config, 20), @($in, $actBytes), @($out, $output)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
        for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
            $M::Copy($zero, 0, $out, $output); [Threading.Thread]::MemoryBarrier()
            $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
            [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 192); $M::Copy([IntPtr]::Add($out, 4096), $got, 0, $got.Length)
            [int]$wrong = 0
            if (![Linq.Enumerable]::SequenceEqual([byte[]]$got, [byte[]]$expected)) { for ([int]$i = 0; $i -lt $got.Length; $i += 4) { if ([BitConverter]::ToInt32($got, $i) -ne [BitConverter]::ToInt32($expected, $i)) { $wrong++ } } }
            Say "joined=$mode $pass rc=$code done=$([BitConverter]::ToInt32($record, 44)) wrong=$wrong call=$([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0)) cycles=$([BitConverter]::ToInt64($record, 104)) split=$((112, 116, 120, 124, 128, 132, 136, 176 | ForEach-Object { [BitConverter]::ToUInt32($record, $_) }) -join ',')"
            if ($code) { break }
        }
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=joined'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
