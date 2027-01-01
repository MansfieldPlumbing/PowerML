#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): the row step's library (New-RowLibrary.ps1) over New-RowFixture.ps1's files. Every call's codes and its two
# words a row are compared here with the PC model's. Arguments: Warm.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Get-File([string]$name) { , [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, $name)) }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
try {
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $path = $M::StringToCoTaskMemUTF8('file:///libbg_row_skel.so?bg_row_skel_handle_invoke&_modver=1.0&_dom=cdsp')
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    [byte[]]$rows = Get-File 'row-in.bin'; [byte[]]$tables = Get-File 'row-tables.bin'; [byte[]]$expected = Get-File 'row-expected.bin'; [byte[]]$found = Get-File 'row-found.bin'
    if ($rows.Length -ne 1310720 -or $tables.Length -ne 61440 -or $expected.Length -ne 327680 -or $found.Length -ne 512) { throw 'The files are not these sizes.' }
    $map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
    $mapped = [Collections.Generic.List[object]]::new()
    foreach ($bytes in 65536, 65536) {
        $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
        $mapped.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
    }
    $M::Copy($tables, 0, [IntPtr]::Add($mapped[0].Pointer, 4096), $tables.Length)
    $M::Copy([byte[]]::new(4096), 0, $mapped[1].Pointer, 4096)
    $config = $M::AllocHGlobal(32); $in = $M::AllocHGlobal($rows.Length + 128); $out = $M::AllocHGlobal(376960 + 128); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    [int]$k = 0; foreach ($word in 1L, [long]$mapped[0].At, 65536L, [long]$mapped[1].At, 4096L) { $M::Copy([BitConverter]::GetBytes([uint32]$word), 0, [IntPtr]::Add($config, $k), 4); $k += 4 }
    $M::Copy($rows, 0, $in, $rows.Length); [byte[]]$record = [byte[]]::new(192); [byte[]]$zero = [byte[]]::new(376960); [byte[]]$got = [byte[]]::new(327680); [byte[]]$two = [byte[]]::new(512)
    $M::WriteInt32($mapped[0].Pointer, 0, 1); $M::WriteInt32($mapped[0].Pointer, 4, 1); $M::WriteInt32($mapped[0].Pointer, 8, 0)
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, $rows.Length), @($out, 376960)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
        $M::Copy($zero, 0, $out, 376960); [Threading.Thread]::MemoryBarrier()
        $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
        [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 192); $M::Copy([IntPtr]::Add($out, 4096), $got, 0, 327680); $M::Copy([IntPtr]::Add($out, 331776), $two, 0, 512)
        [int]$wrong = 0; [int]$rowsWrong = 0
        for ([int]$i = 0; $i -lt 327680; $i++) { if ($got[$i] -ne $expected[$i]) { $wrong++ } }
        for ([int]$i = 0; $i -lt 512; $i += 4) { if ([BitConverter]::ToInt32($two, $i) -ne [BitConverter]::ToInt32($found, $i)) { $rowsWrong++ } }
        Say "row $pass rc=$code done=$([BitConverter]::ToInt32($record, 44)) wrong=$wrong words_wrong=$rowsWrong call=$([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0))"
        if ($code) { break }
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=row'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
