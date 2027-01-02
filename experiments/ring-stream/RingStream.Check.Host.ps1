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

        # the matrix unit's half precision products (New-HalfproductFixture.ps1): for each of 16 sets how many numbers are off by 1, 2 and more units in the last place, and some of them as row, output: got/want in hex
        if ($name -eq 'halfproduct' -and $wrong -and !$pass) {
            for ([int]$p = 0; $p -lt 16; $p++) {
                [int[]]$off = 0, 0, 0; $some = [Collections.Generic.List[string]]::new()
                for ([int]$k = 0; $k -lt 1024; $k++) {
                    [int]$g = [BitConverter]::ToUInt16($got, 2048 * $p + 2 * $k); [int]$w = [BitConverter]::ToUInt16($expected, 2048 * $p + 2 * $k); if ($g -eq $w) { continue }
                    [int]$d = [Math]::Abs(($g -band 32768 ? 32768 - $g : $g) - ($w -band 32768 ? 32768 - $w : $w)); $off[[Math]::Min(3, [Math]::Max(1, $d)) - 1]++; if ($some.Count -lt 12 -and ($d -gt 1 -or $off[0] % 41 -eq 1)) { $some.Add("$(2 * ($k -shr 6) + ($k -band 1)),$(($k -band 63) -shr 1):$($g.ToString('X4'))/$($w.ToString('X4'))") }
                }
                Say "set $p off_by_1=$($off[0]) by_2=$($off[1]) more=$($off[2]) of=1024 $($some -join ' ')"
            }
        }
        # the vector unit's float steps (New-VectorfloatFixture.ps1): for each of the eleven how many numbers differ by one and by more in the last place, and some as number: got/want in hex; then four loops of 100,000 packets in ticks of 19.2 MHz
        if ($name -eq 'vectorfloat' -and $pass -eq 1) {
            for ([int]$p = 0; $p -lt 11; $p++) {
                [int]$size = $p -in 5, 9, 10 ? 2 : 4; [int]$near_ = 0; [int]$more = 0; $some = [Collections.Generic.List[string]]::new()
                for ([int]$i = 16384 * $p; $i -lt 16384 * ($p + 1); $i += $size) {
                    [long]$g = $size -eq 2 ? [BitConverter]::ToInt16($got, $i) : [BitConverter]::ToInt32($got, $i); [long]$w = $size -eq 2 ? [BitConverter]::ToInt16($expected, $i) : [BitConverter]::ToInt32($expected, $i); if ($g -eq $w) { continue }
                    if ([Math]::Abs($g - $w) -eq 1) { $near_++ } else { $more++ }; if ($some.Count -lt 16 -and ($near_ + $more) % 23 -eq 1) { $some.Add("$(($i - 16384 * $p) / $size):$($g.ToString($size -eq 2 ? 'X4' : 'X8'))/$($w.ToString($size -eq 2 ? 'X4' : 'X8'))") }
                }
                Say "step $p off_by_1=$near_ more=$more $($some -join ' ')"
            }
        }
        if ($name -eq 'vectorfloat') { [byte[]]$clock = [byte[]]::new(64); $M::Copy([IntPtr]::Add($out, 1024), $clock, 0, 64); Say "loops_ticks $(((0..3).ForEach({ [BitConverter]::ToInt64($clock, 16 * $_ + 8) - [BitConverter]::ToInt64($clock, 16 * $_) })) -join ' ')" }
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
        # a recurrent layer's attention half in one call, or the whole layer (../bonsai-recur-tables): at how many ticks each stage ended and which stage was the last; then x1 or x2, int32, held against exact arithmetic as how far off it is, and what was added to x likewise
        if ($name -in 'recurone', 'recurtwo', 'halfone', 'halftwo', 'layerone', 'layertwo') { $laps = [int[]]::new(128); $M::Copy([IntPtr]::Add($out, 1280), $laps, 0, 128); if ($laps[8]) { Say "laps=$((0..3).ForEach({ $laps[(9 + 32 * $_)..(18 + 32 * $_)] -join ',' }) -join ' ')" } }
        # a record's place may be lost: the wrapper writes its clock into bytes 64 to 79 when the call returns. So nothing is read that cannot be one
        if ($name -in 'halfone', 'halftwo', 'layerone', 'layertwo') { foreach ($stage_ in 0, [BitConverter]::ToInt32($record, 64), ($name.StartsWith('layer') ? [BitConverter]::ToInt32($record, 68) : 0)) { if ($stage_ -lt 0 -or $stage_ -gt $outBytes - 4096 -or $stage_ % 4096) { Say "no record at $stage_"; continue }; $ticks = [int[]]::new(192); $M::Copy([IntPtr]::Add($out, $stage_ + 1024), $ticks, 0, 192); Say "from $stage_ ticks=$($ticks[0..9] -join ',') hands=$((0..3).ForEach({ $ticks[(68 + 32 * $_)..(70 + 32 * $_)] -join ',' }) -join ' ')" } }
        if ($name -in 'halfone', 'halftwo', 'layerone', 'layertwo') { Say "stages=$((52, 56, 60).ForEach({ [BitConverter]::ToInt32($record, $_) }) -join ',') last=$([BitConverter]::ToInt32($record, 48)) quit=$([BitConverter]::ToInt32($record, 176))" }
        if ($name -in 'halfone', 'halftwo', 'layerone', 'layertwo' -and ($pass -eq 0 -or $pass -eq [int]$want.Warm)) {
            [int]$count = $got.Length / 4; $is = [int[]]::new($count); $was = [int[]]::new($count); $x = [int[]]::new($count); [Buffer]::BlockCopy($got, 0, $is, 0, 4 * $count); [Buffer]::BlockCopy($expected, 0, $was, 0, 4 * $count); [Buffer]::BlockCopy($rows, 0, $x, 0, 4 * $count)
            [double]$d = 0; [double]$all = 0; [double]$joined = 0; for ([int]$i = 0; $i -lt $count; $i++) { [double]$v = $was[$i]; [double]$e = $is[$i] - $v; $d += $e * $e; $all += $v * $v; $v -= $x[$i]; $joined += $v * $v }
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'off_by {3}={0:0.000}% joined={1:0.000}% quit={2}', 100 * [Math]::Sqrt($d / $all), 100 * [Math]::Sqrt($d / $joined), [BitConverter]::ToInt32($record, 176), ($name.StartsWith('half') ? 'x1' : 'x2')))
        }
        # several layers in one call (../bonsai-layers): for each layer at how many ticks it was through and x handed on, and its stages' ends within it; what emptying the recurrent states took, before the call's ticks; then x behind the last one against exact arithmetic
        if ($name -eq 'layers') {
            $each = [int[]]::new(1024); $M::Copy([IntPtr]::Add($out, 4096), $each, 0, 1024); [int]$ran = [BitConverter]::ToInt32($record, 48); Say "layers=$ran ends=$((0..([Math]::Max(1, $ran) - 1)).ForEach({ $each[(16 * $_)..(16 * $_ + 3)] -join ',' }) -join ' ') emptied=$([BitConverter]::ToInt32($record, 80)) quit=$([BitConverter]::ToInt32($record, 176))"
            [int]$count = $got.Length / 4; $is = [int[]]::new($count); $was = [int[]]::new($count); [Buffer]::BlockCopy($got, 0, $is, 0, 4 * $count); [Buffer]::BlockCopy($expected, 0, $was, 0, 4 * $count); [double]$d = 0; [double]$all = 0; for ([int]$i = 0; $i -lt $count; $i++) { [double]$v = $was[$i]; [double]$e = $is[$i] - $v; $d += $e * $e; $all += $v * $v }
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'off_by x={0:0.000}%', 100 * [Math]::Sqrt($d / $all)))
        }
        # a kernel that reports its phases puts their ticks (19.2 MHz) into record words from 64 (New-MlphalfLibrary.ps1)
        if ($name -eq 'mlphalf') {
            [byte[]]$phases = [byte[]]::new(104); $M::Copy([IntPtr]::Add($out, 1024), $phases, 0, 104)
            $t = (0..25).ForEach({ [BitConverter]::ToUInt32($phases, 4 * $_) / 19200.0 })
            $busy = if ($t[3] -gt 0) { 100.0 * $t[4] / $t[3] } else { 0 }
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'phases_ms acts_wait={0:0.00} setup={2:0.00} loop={3:0.00} multiply={4:0.00} busy_share={5:0.0}% wait_weights={6:0.00} wait_planes={7:0.00} wait_codes={8:0.00} drain={9:0.00} inner={10:0.00},{11:0.00},{12:0.00},{13:0.00} fold={14:0.00},{15:0.00},{16:0.00},{17:0.00}', $t[0], $t[1], $t[2], $t[3], $t[4], $busy, $t[5], $t[6], $t[7], $t[8], $t[9], $t[10], $t[11], $t[12], $t[13], $t[14], $t[15], $t[16]) + " residual_ms=$(([BitConverter]::ToUInt32($phases, 68) / 19200.0).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)) timed_out=$([BitConverter]::ToInt32($record, 176)) weight_looks_again=$([BitConverter]::ToUInt32($phases, 4))" + [string]::Format([Globalization.CultureInfo]::InvariantCulture, ' join={0:0.00},{1:0.00},{2:0.00},{3:0.00} row={4:0.00},{5:0.00},{6:0.00},{7:0.00}', [object[]]$t[18..25]))
        }
        # the unit's output table with real scales (New-TablescaleFixture.ps1): for each of the eight tables how many bytes are off, and some of them as set, output, row: got/want
        if ($name -eq 'tablescale' -and $wrong -and !$pass) {
            for ([int]$p = 0; $p -lt 8; $p++) {
                [int]$many = 0; $some = [Collections.Generic.List[string]]::new()
                for ([int]$g = 0; $g -lt 40; $g++) { for ([int]$k = 0; $k -lt 2048; $k++) { [int]$i = 16384 * $g + 2048 * $p + $k; if ($got[$i] -ne $expected[$i]) { $many++; if ($some.Count -lt 40 -and $many % 97 -eq 1) { $some.Add("$g,$(($k -band 127) -shr 2),$(4 * ($k -shr 7) + ($k -band 3)):$($got[$i])/$($expected[$i])") } } } }
                Say "table $p wrong=$many of=81920 $($some -join ' ')"
            }
        }
        # the unpacking probe (New-UnpackedLibrary.ps1): what the unit's thread waited for weights, then each hand's ticks unpacking and waiting
        if ($name -eq 'unpacked') {
            [byte[]]$phases = [byte[]]::new(1792); $M::Copy($out, $phases, 0, 1792)
            Say "ticks unit_waits=$([BitConverter]::ToInt32($phases, 1028)) hands=$((0..3).ForEach({ "$([BitConverter]::ToInt32($phases, 1296 + 128 * $_))+$([BitConverter]::ToInt32($phases, 1300 + 128 * $_))" }) -join ',')"
        }
        # the attention programs' matrix thread: ticks (19.2 MHz) from record byte 1,024, in AttentionCall.Program.ps1's order
        if ($name -like 'attn*') {
            [byte[]]$words = [byte[]]::new(40); $M::Copy([IntPtr]::Add($out, 1024), $words, 0, 40); $t = (0..9).ForEach({ [BitConverter]::ToUInt32($words, 4 * $_) / 19200.0 }); $call = ([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0)) / 19200.0
            Say ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'ms call={10:0.00} first_copies={0:0.00} weights={1:0.00} free_place={2:0.00} codes={3:0.00} multiplying={4:0.00} end={5:0.00} scores_reads={6:0.00} between={7:0.00} before_first={8:0.00} after_last={9:0.00} busy_share={11:0.0}%', [object[]]($t + $call + (100 * $t[4] / [Math]::Max($call, 0.001)))))
        }
        if ($code) { break }
    }
    $null = $Phone.Close.DynamicInvoke([object[]]@($handle))
    foreach ($one in $mapped) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)); $release.Invoke($one.Pointer) }
    Say 'finished=check'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
