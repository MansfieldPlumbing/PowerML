#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): the whole joined block (New-JoinedBlockLibrary.ps1) over New-JoinedSlice.ps1's files. Mode 0 folds beside the
# matrix unit (depth first), mode 1 runs each pass's matrix work first and folds after it (layer first). Every call's down results and row steps are compared here with
# the first call's, byte for byte; one last call also copies gate's and up's results out of fast memory and compares them with the expected words. Arguments: Warm;
# Steady, seconds of mode 0 calls one after another, with a line every five seconds.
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
    $path = $M::StringToCoTaskMemUTF8('file:///libbg_block_skel.so?bg_block_skel_handle_invoke&_modver=1.0&_dom=cdsp')
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    $parts = foreach ($name in 'jn-weights.bin', 'jn-tables.bin', 'jb-weights.bin', 'jb-tables.bin', 'jb-rows.bin') { , (Get-File $name) }
    [byte[]]$acts = Get-File 'jn-acts.bin'; [byte[]]$expected = Get-File 'jn-expected.bin'
    [int]$weightBytes = 4096; foreach ($part in $parts) { $weightBytes += $part.Length }
    if ($weightBytes -ne 4989952 -or $acts.Length -ne 327680 -or $expected.Length -ne 524288) { throw "The files are not these sizes ($weightBytes)." }
    [int]$actBytes = $acts.Length; [int]$results = 1941504; [int]$largest = $results + 64 * 163840; [int]$down = 160 * 8192; [int]$kept = $down + 256
    $map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
    $mapped = [Collections.Generic.List[object]]::new()
    foreach ($bytes in $weightBytes, 65536) {
        $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
        $mapped.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
    }
    $weightsAt = $mapped[0].Pointer; [int]$at = 4096; foreach ($part in $parts) { $M::Copy($part, 0, [IntPtr]::Add($weightsAt, $at), $part.Length); $at += $part.Length }
    [byte[]]$columns = [byte[]]::new(4096); [int]$p = 0; foreach ($e in 24, 16, 8, 1) { for ([int]$column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($columns, 256 * $p + 4 * $column) }; $p++ }
    $M::Copy($columns, 0, $mapped[1].Pointer, 4096)
    $config = $M::AllocHGlobal(32); $in = $M::AllocHGlobal($actBytes + 128); $out = $M::AllocHGlobal($largest + 128); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    [int]$k = 0; foreach ($word in 1L, [long]$mapped[0].At, [long]$weightBytes, [long]$mapped[1].At, 4096L) { $M::Copy([BitConverter]::GetBytes([uint32]$word), 0, [IntPtr]::Add($config, $k), 4); $k += 4 }
    $M::Copy($acts, 0, $in, $actBytes); [byte[]]$record = [byte[]]::new(192); [byte[]]$zero = [byte[]]::new($largest); [byte[]]$got = [byte[]]::new($kept); $keep = @{ First = $null }
    function Invoke-One([int]$mode, [string]$tag) {
        $M::WriteInt32($weightsAt, 0, 1); $M::WriteInt32($weightsAt, 4, 1); $M::WriteInt32($weightsAt, 8, $mode)
        [int]$output = if ($mode -band 1) { $largest } else { $results }
        [int]$k = 0; foreach ($pair in @($config, 20), @($in, $actBytes), @($out, $output)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
        $M::Copy($zero, 0, $out, $output); [Threading.Thread]::MemoryBarrier()
        $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
        [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 192); $M::Copy([IntPtr]::Add($out, 4096), $got, 0, $kept)
        if ($null -eq $keep.First) { $keep.First = [byte[]]$got.Clone() }
        [int]$differ = 0; if (![Linq.Enumerable]::SequenceEqual([byte[]]$got, [byte[]]$keep.First)) { for ([int]$i = 0; $i -lt $kept; $i += 4) { if ([BitConverter]::ToInt32($got, $i) -ne [BitConverter]::ToInt32($keep.First, $i)) { $differ++ } } }
        Say "block=$mode $tag rc=$code done=$([BitConverter]::ToInt32($record, 44)) differ=$differ call=$([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0)) cycles=$([BitConverter]::ToInt64($record, 104)) decode=$([BitConverter]::ToUInt32($record, 184)) split=$((112, 116, 120, 124, 128, 132, 136, 140, 180, 176 | ForEach-Object { [BitConverter]::ToUInt32($record, $_) }) -join ',')"
        $code
    }
    :modes foreach ($mode in 0, 1) { for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) { if (Invoke-One $mode "$pass") { break modes } } }
    # mode 4: the block as in mode 0, then the digit decode on the four threads; its digits are checked for every thread's last vector
    for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
        $null = Invoke-One 4 "$pass"
        [int]$bad = 0; [byte[]]$seen = [byte[]]::new(768)
        foreach ($w in 0..3) {
            $M::Copy([IntPtr]::Add($out, 1875968 + 16384 * $w + 9216), $seen, 0, 768)
            for ([int]$k = 0; $k -lt 128; $k++) { [int]$x = $seen[$k]; [int]$power = 1; for ([int]$n = 1; $n -le 5; $n++) { if ($seen[128 * $n + $k] -ne (((($x * $power) -band 255) * 3) -shr 8)) { $bad++ }; $power *= 3 } }
        }
        Say "decodecheck=$pass wrong=$bad of 2560"
    }
    $null = Invoke-One 2 '0'
    [byte[]]$n = [byte[]]::new($expected.Length); $M::Copy([IntPtr]::Add($out, 1318912), $n, 0, $n.Length); [int]$wrong = 0
    for ([int]$i = 0; $i -lt $n.Length; $i += 4) { if ([BitConverter]::ToInt32($n, $i) -ne [BitConverter]::ToInt32($expected, $i)) { $wrong++ } }
    Say "gateup wrong=$wrong of $($n.Length / 4)"
    if ([int]$want.Steady) {
        # Matrix unit, vector threads and weight reads together for as long as asked. A call's own clock and the matrix unit's share come from its record; down's results
        # are compared in every 64th call, and nothing is cleared or written down in between, so that the calls follow each other closely.
        $clock = [Diagnostics.Stopwatch]::StartNew(); [int]$window = 0; [int]$bad = 0; [int]$code = 0
        while ($window -lt [int]$want.Steady -and !$code) {
            [int]$calls = 0; [long]$ticks = 0; [long]$matrix = 0; [long]$cycles = 0; [long]$longest = 0; [int]$checked = 0; [double]$from = $clock.Elapsed.TotalSeconds; $window += 5
            while ($clock.Elapsed.TotalSeconds -lt $window) {
                $M::WriteInt32($weightsAt, 0, 1); $M::WriteInt32($weightsAt, 4, 1); $M::WriteInt32($weightsAt, 8, 0); $M::WriteInt32($out, 44, 0)
                $M::WriteIntPtr($args3, 32, $out); $M::WriteInt64($args3, 40, [long]$results); [Threading.Thread]::MemoryBarrier()
                $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3)); [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 192)
                if ($code -or [BitConverter]::ToInt32($record, 44) -ne 1) { Say "steadystop rc=$code done=$([BitConverter]::ToInt32($record, 44))"; if (!$code) { $code = -1 }; break }
                [long]$took = [BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0); $ticks += $took; $longest = [Math]::Max($longest, $took)
                $matrix += [BitConverter]::ToUInt32($record, 112); $cycles += [BitConverter]::ToInt64($record, 104); $calls++
                if ($calls % 64 -eq 1) { $M::Copy([IntPtr]::Add($out, 4096), $got, 0, $kept); $checked++; if (![Linq.Enumerable]::SequenceEqual([byte[]]$got, [byte[]]$keep.First)) { $bad++ } }
            }
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'steady={0:0.0} to={1:0.0} calls={2} ticks={3} matrix={4} cycles={5} longest={6} checked={7} bad={8}', $from, $clock.Elapsed.TotalSeconds, $calls, $ticks, $matrix, $cycles, $longest, $checked, $bad))
        }
    }
    Say "results=$([Convert]::ToBase64String($keep.First))"
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=block'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
