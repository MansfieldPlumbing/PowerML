#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): one library over one fixture folder, every call compared with the PC model's words. check-run.txt: the
# library's short name, then the bytes of the input, the tables and the output. check-expected.bin is the output from byte 4,096. Arguments: Warm.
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
    $run = [Text.Encoding]::UTF8.GetString((Get-File 'check-run.txt')).Trim().Split(' '); $name = $run[0]; [int]$inBytes = $run[1]; [int]$tableBytes = $run[2]; [int]$outBytes = $run[3]; [int]$from = $run.Length -gt 4 ? $run[4] : 4096
    $path = $M::StringToCoTaskMemUTF8("file:///libbg_${name}_skel.so?bg_${name}_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    [byte[]]$rows = Get-File 'check-in.bin'; [byte[]]$tables = Get-File 'check-tables.bin'; [byte[]]$expected = Get-File 'check-expected.bin'
    if ($rows.Length -ne $inBytes -or $tables.Length -ne $tableBytes -or $expected.Length -gt $outBytes - $from) { throw 'The files are not these sizes.' }
    $map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
    $mapped = [Collections.Generic.List[object]]::new(); [int]$weightBytes = (4096 + $tableBytes + 4095) -band -4096
    foreach ($bytes in $weightBytes, 65536) {
        $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
        $mapped.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
    }
    $M::Copy($tables, 0, [IntPtr]::Add($mapped[0].Pointer, 4096), $tables.Length)
    $M::Copy([byte[]]::new(4096), 0, $mapped[1].Pointer, 4096)
    $config = $M::AllocHGlobal(32); $in = $M::AllocHGlobal($inBytes + 128); $out = $M::AllocHGlobal($outBytes + 128); $args3 = $M::AllocHGlobal(48)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    [int]$k = 0; foreach ($word in 1L, [long]$mapped[0].At, [long]$weightBytes, [long]$mapped[1].At, 4096L) { $M::Copy([BitConverter]::GetBytes([uint32]$word), 0, [IntPtr]::Add($config, $k), 4); $k += 4 }
    $M::Copy($rows, 0, $in, $inBytes); [byte[]]$record = [byte[]]::new(192); [byte[]]$zero = [byte[]]::new($outBytes); [byte[]]$got = [byte[]]::new($expected.Length)
    $M::WriteInt32($mapped[0].Pointer, 0, 1); $M::WriteInt32($mapped[0].Pointer, 4, 1); $M::WriteInt32($mapped[0].Pointer, 8, 0)
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, $inBytes), @($out, $outBytes)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    for ([int]$pass = 0; $pass -le [int]$want.Warm; $pass++) {
        $M::Copy($zero, 0, $out, $outBytes); [Threading.Thread]::MemoryBarrier()
        $code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
        [Threading.Thread]::MemoryBarrier(); $M::Copy($out, $record, 0, 192); $M::Copy([IntPtr]::Add($out, $from), $got, 0, $got.Length)
        [int]$wrong = 0; if (![Linq.Enumerable]::SequenceEqual[byte]($got, $expected)) { for ([int]$i = 0; $i -lt $got.Length; $i++) { if ($got[$i] -ne $expected[$i]) { $wrong++ } } }
        Say "$name $pass rc=$code done=$([BitConverter]::ToInt32($record, 44)) wrong=$wrong of=$($got.Length) call=$([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0))"
        # where the wrong words are, for the one-call MLP half: x2 is 64 rows of 5,120 int32 (a tile of 32 columns is down_proj's output tile), then the counts
        if ($wrong -and $name -eq 'mlphalf' -and $from -eq 4096) {
            $words = [Collections.Generic.List[int]]::new(); for ([int]$i = 0; $i -lt $got.Length; $i += 4) { if ([BitConverter]::ToInt32($got, $i) -ne [BitConverter]::ToInt32($expected, $i)) { $words.Add($i / 4) } }
            $x = @($words.Where({ $_ -lt 327680 })); $rows = @($x.ForEach({ [Math]::Floor($_ / 5120) }) | Sort-Object -Unique); $tiles = @($x.ForEach({ [Math]::Floor(($_ % 5120) / 32) }) | Sort-Object -Unique)
            $first = $x | Select-Object -First 6 | ForEach-Object { "r$([Math]::Floor($_ / 5120))c$($_ % 5120):$([BitConverter]::ToInt32($got, 4 * $_))/$([BitConverter]::ToInt32($expected, 4 * $_))" }
            Say "wrong_words=$($words.Count) x2=$($x.Count) counts=$($words.Count - $x.Count) rows=$($rows -join ',') tiles=$($tiles -join ',') first_got/want=$($first -join ' ')"
        }

        # the recurrence has floats in it, so its answer is held against exact arithmetic, as how far off it is: what goes on to out_proj, int32, then the 48 tables, half floats (../bonsai-recur-tables). Then ticks: the unit's
        # thread's ten words, and making, finishing and using of each of the four hands
        if ($name.StartsWith('recur')) {
            $ticks = [int[]]::new(192); $M::Copy([IntPtr]::Add($out, 1024), $ticks, 0, 192); $hands_ = foreach ($h in 0..3) { ($ticks[(68 + 32 * $h)..(70 + 32 * $h)]) -join ',' }; Say "ticks=$($ticks[0..9] -join ',') hands=$($hands_ -join ' ') quit=$([BitConverter]::ToInt32($record, 176))"
            if ($pass -eq 0 -or $pass -eq [int]$want.Warm) {
                [int]$count = ($got.Length - 1572864) / 4; $is = [int[]]::new($count); $was = [int[]]::new($count); [Buffer]::BlockCopy($got, 0, $is, 0, 4 * $count); [Buffer]::BlockCopy($expected, 0, $was, 0, 4 * $count); [double]$d = 0; [double]$all = 0; for ([int]$i = 0; $i -lt $count; $i++) { [double]$v = $was[$i]; [double]$e = $is[$i] - $v; $d += $e * $e; $all += $v * $v }
                [double]$d2 = 0; [double]$all2 = 0; for ([int]$i = 4 * $count; $i -lt $got.Length; $i += 2) { [double]$v = [BitConverter]::ToHalf($expected, $i); [double]$e = [double][BitConverter]::ToHalf($got, $i) - $v; $d2 += $e * $e; $all2 += $v * $v }
                Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'off_by heads={0:0.000}% tables={1:0.000}%', 100 * [Math]::Sqrt($d / $all), 100 * [Math]::Sqrt($d2 / $all2)))
            }
        }
        # the recurrence with out_proj behind it (../bonsai-recur-tables/Half.Program.ps1): x1, int32, held against exact arithmetic as how far off it is, and what was added to x likewise
        if ($name.StartsWith('half') -and ($pass -eq 0 -or $pass -eq [int]$want.Warm)) {
            [int]$count = $got.Length / 4; $is = [int[]]::new($count); $was = [int[]]::new($count); $x = [int[]]::new($count); [Buffer]::BlockCopy($got, 0, $is, 0, 4 * $count); [Buffer]::BlockCopy($expected, 0, $was, 0, 4 * $count); [Buffer]::BlockCopy($rows, 0, $x, 0, 4 * $count)
            [double]$d = 0; [double]$all = 0; [double]$joined = 0; for ([int]$i = 0; $i -lt $count; $i++) { [double]$v = $was[$i]; [double]$e = $is[$i] - $v; $d += $e * $e; $all += $v * $v; $v -= $x[$i]; $joined += $v * $v }
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'off_by x1={0:0.000}% joined={1:0.000}% quit={2}', 100 * [Math]::Sqrt($d / $all), 100 * [Math]::Sqrt($d / $joined), [BitConverter]::ToInt32($record, 176)))
        }
        # a kernel that reports its phases puts their ticks (19.2 MHz) into record words from 64 (New-MlphalfLibrary.ps1)
        if ($name -eq 'mlphalf') {
            [byte[]]$phases = [byte[]]::new(104); $M::Copy([IntPtr]::Add($out, 1024), $phases, 0, 104)
            $t = (0..25).ForEach({ [BitConverter]::ToUInt32($phases, 4 * $_) / 19200.0 })
            $busy = if ($t[3] -gt 0) { 100.0 * $t[4] / $t[3] } else { 0 }
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'phases_ms acts_wait={0:0.00} setup={2:0.00} loop={3:0.00} multiply={4:0.00} busy_share={5:0.0}% wait_weights={6:0.00} wait_planes={7:0.00} wait_codes={8:0.00} drain={9:0.00} inner={10:0.00},{11:0.00},{12:0.00},{13:0.00} fold={14:0.00},{15:0.00},{16:0.00},{17:0.00}', $t[0], $t[1], $t[2], $t[3], $t[4], $busy, $t[5], $t[6], $t[7], $t[8], $t[9], $t[10], $t[11], $t[12], $t[13], $t[14], $t[15], $t[16]) + " residual_ms=$(([BitConverter]::ToUInt32($phases, 68) / 19200.0).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)) timed_out=$([BitConverter]::ToInt32($record, 176)) weight_looks_again=$([BitConverter]::ToUInt32($phases, 4))" + [string]::Format([Globalization.CultureInfo]::InvariantCulture, ' join={0:0.00},{1:0.00},{2:0.00},{3:0.00} row={4:0.00},{5:0.00},{6:0.00},{7:0.00}', [object[]]$t[18..25]))
        }
        if ($code) { break }
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=check'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
