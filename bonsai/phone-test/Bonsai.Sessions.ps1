#requires -Version 7.4
# Runs on the phone, inside PowerML's runner: opens one or more sessions on the Hexagon chip, gives them main memory in pieces, and has the test library fill, check, read and multiply it.
# Part limit: how much one session can hold. Part hold: the model's 7.25 GB over several sessions, a row handed from one to the next, then the same work by one session that swaps pieces in and out.
# Every line it finds goes to bonsai-progress.txt at once, so a stop loses nothing. What it returns is the same lines.
# From qualcomm/fastrpc inc/remote.h and inc/rpcmem.h: heap 25 is the system heap; the session requests are 13 (a new session), 15 (its address), 2 (unsigned code); a handle's request 1 is the latency.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi; $culture = [Globalization.CultureInfo]::InvariantCulture
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'bonsai-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Show([double]$value) { $value.ToString('0.000', $culture) }
. ([Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($Phone.Directory, 'BonsaiTasks.ps1'), [ref]$null, [ref]$null).GetScriptBlock())

$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
$latency = & $abi.BindExport $native 'remote_handle64_control' ([int]) ([Type[]]@([uint64], [uint32], [IntPtr], [uint32]))
[int]$MB = 1048576; [int]$piece = 256 * $MB; [int]$outBytes = 65536; [int]$inBytes = 26624; [int]$rowAt = 32768; [int]$rowBytes = 10240
[int]$matrix = 160 * (Get-BonsaiPanel 160); [int]$many = [Math]::Floor($piece / $matrix)                                       # matrices of 5,120 by 5,120 in a piece
$sessions = [Collections.Generic.List[object]]::new(); $pieces = [Collections.Generic.List[object]]::new()
[byte[]]$row = [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, 'bonsai-row.bin')); [byte[]]$tables = [IO.File]::ReadAllBytes([IO.Path]::Combine($Phone.Directory, 'tables.bin'))

function Get-FreeMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('MemAvailable:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
# Memory both the phone's processor and the chip can reach. Nothing is taken if the phone would be left with less than the reserve.
function New-Memory([int]$bytes) {
    [int]$free = Get-FreeMB; if ($free - $bytes / $MB -lt [int]$want.Reserve) { return [pscustomobject]@{ Pointer = [IntPtr]::Zero; Why = "guard: $free MB free, $($want.Reserve) MB have to stay" } }
    $p = $allocate.Invoke(25, [uint32]0, $bytes); if ($p -eq [IntPtr]::Zero) { return [pscustomobject]@{ Pointer = $p; Why = 'rpcmem_alloc gave nothing' } }
    [int]$file = $toFile.Invoke($p); if ($file -lt 0) { $release.Invoke($p); return [pscustomobject]@{ Pointer = [IntPtr]::Zero; Why = 'rpcmem_to_fd failed' } }
    [pscustomobject]@{ Pointer = $p; File = $file; Bytes = $bytes; Session = $null; At = [uint64]0; First = 0; Why = '' }
}
# Gives memory a place in a session; 0 if it worked
function Add-Memory($session, $memory) {
    $a = [object[]]@([int]$session.Domain, [int]$memory.File, [int]0, [uint64]$memory.Pointer.ToInt64(), [UIntPtr]::new([uint64]$memory.Bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { return $code }
    [uint64]$at = $a[5]; if ($at -eq 0 -or $at + [uint64]$memory.Bytes -gt 4294967296) { $null = $unmap.Invoke([int]$session.Domain, $at, [UIntPtr]::new([uint64]$memory.Bytes)); return -1 }
    $memory.Session = $session; $memory.At = $at; return 0
}
function Remove-Memory($memory) { if ($null -eq $memory.Session) { return 0 }; [int]$code = $unmap.Invoke([int]$memory.Session.Domain, [uint64]$memory.At, [UIntPtr]::new([uint64]$memory.Bytes)); if (!$code) { $memory.Session = $null; $memory.At = [uint64]0 }; $code }

function Open-Session([int]$number) {
    $block = $M::AllocHGlobal(64); $name = $M::StringToCoTaskMemUTF8('cdsp'); $title = $M::StringToCoTaskMemUTF8("bonsai$number"); [int]$domain = 3; [int]$id = 0; $text = "file:///$($Phone.Library)?kokoro_generator_tail_skel_handle_invoke&_modver=1.0"
    $clear = { for ([int]$k = 0; $k -lt 64; $k += 8) { $M::WriteInt64($block, $k, 0L) } }
    if ($number) {
        & $clear; $M::WriteIntPtr($block, 0, $name); $M::WriteInt32($block, 8, 4); $M::WriteIntPtr($block, 16, $title); $M::WriteInt32($block, 24, 7); $M::WriteInt32($block, 32, $number)
        [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]13, $block, [uint32]40)); if ($code) { throw "A new session was refused, code 0x$($code.ToString('X'))." }
        $domain = $M::ReadInt32($block, 28); $id = $M::ReadInt32($block, 32)
    }
    & $clear; $M::WriteInt32($block, 0, $domain); $M::WriteInt32($block, 4, 1); [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused in session $number, code 0x$($code.ToString('X'))." }
    $address = "$text&_dom=cdsp$($id ? "&_session=$id" : '')"
    if ($number) {
        $given = $M::StringToCoTaskMemUTF8($text); $room = $M::AllocHGlobal(512); for ([int]$k = 0; $k -lt 512; $k += 8) { $M::WriteInt64($room, $k, 0L) }
        & $clear; $M::WriteIntPtr($block, 0, $name); $M::WriteInt32($block, 8, 4); $M::WriteInt32($block, 12, $id); $M::WriteIntPtr($block, 16, $given); $M::WriteInt32($block, 24, $text.Length); $M::WriteIntPtr($block, 32, $room); $M::WriteInt32($block, 40, 512)
        [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]15, $block, [uint32]48)); if ($code) { Say "note=no address from the driver for session $number, code 0x$($code.ToString('X')); the usual one is used" } else { $address = $M::PtrToStringUTF8($room) }
    }
    $path = $M::StringToCoTaskMemUTF8($address); $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open in session $number, code 0x$($code.ToString('X')), $address" }
    $s = [pscustomobject]@{ Number = $number; Domain = $domain; Handle = [uint64]$a[1]; In = $M::AllocHGlobal($inBytes + 128); Out = $M::AllocHGlobal($outBytes + 128); Config = $M::AllocHGlobal(32); Block = $M::AllocHGlobal(48); Small = $null; Calls = 0 }
    $s.In = [IntPtr](($s.In.ToInt64() + 127) -band -128L); $s.Out = [IntPtr](($s.Out.ToInt64() + 127) -band -128L)
    $sessions.Add($s); $s.Small = New-Memory 65536; if ($s.Small.Pointer -eq [IntPtr]::Zero) { throw $s.Small.Why }; $M::Copy($tables, 0, $s.Small.Pointer, $tables.Length); [int]$code = Add-Memory $s $s.Small; if ($code) { throw "Session $number took no memory, code $code." }
    foreach ($pair in @(0, 1), @(4, [long]$s.Small.At), @(8, 65536), @(12, [long]$s.Small.At), @(16, 65536)) { $M::Copy([BitConverter]::GetBytes([uint32]$pair[1]), 0, [IntPtr]::Add($s.Config, $pair[0]), 4) }
    [int]$k = 0; foreach ($pair in @($s.Config, 20), @($s.In, $inBytes), @($s.Out, $outBytes)) { $M::WriteIntPtr($s.Block, 16 * $k, $pair[0]); $M::WriteInt64($s.Block, 16 * $k + 8, [long]$pair[1]); $k++ }
    Say "session=$number domain=$domain id=$id"; $s
}
function Set-Tasks($s, [object[]]$tasks, [byte[]]$given) {
    if ($tasks.Count -gt 127) { throw 'Too many tasks at once.' }; [byte[]]$all = [byte[]]::new(16384); [int]$k = 0; foreach ($t in $tasks) { [Buffer]::BlockCopy($t, 0, $all, 128 * $k, 128); $k++ }; $s.Calls = $tasks.Count
    $M::Copy($all, 0, $s.In, 16384); if ($given) { $M::Copy($given, 0, [IntPtr]::Add($s.In, 16384), $rowBytes) }; for ([int]$k = 0; $k -lt 128; $k += 8) { $M::WriteInt64($s.Out, $k, 0L) }
}
# What came back. Times are the chip's 19.2 MHz clock, one clock for all sessions: Entry when the call arrived, Start when it had fast memory and the locks, End when the work was done, Return when all was given back.
function Get-Answer($s, [int]$code) {
    [byte[]]$o = [byte[]]::new($outBytes); $M::Copy($s.Out, $o, 0, $outBytes); [int]$stage = [BitConverter]::ToInt32($o, 36); [int]$done = [BitConverter]::ToInt32($o, 44)
    if ($code -or $done -ne 1) { throw "Session $($s.Number) did not finish its call: code 0x$($code.ToString('X')), stage $stage, done $done." }
    $records = @(for ([int]$k = 0; $k -lt $s.Calls; $k++) { $r = Read-BonsaiRecord $o $k; if ($r.State -ne 1) { throw "Task $k of session $($s.Number) stopped with state $($r.State) after $($r.Done)." }; $r })
    [byte[]]$next = [byte[]]::new($rowBytes); [Buffer]::BlockCopy($o, $rowAt, $next, 0, $rowBytes)
    [pscustomobject]@{ Records = $records; Row = $next; Entry = [BitConverter]::ToInt64($o, 64); Start = [BitConverter]::ToInt64($o, 0); End = [BitConverter]::ToInt64($o, 8); Return = [BitConverter]::ToInt64($o, 72) }
}
function Invoke-Tasks($s, [object[]]$tasks, [byte[]]$given) { Set-Tasks $s $tasks $given; Get-Answer $s ([int]$Phone.Invoke.DynamicInvoke([object[]]@($s.Handle, [uint32]0x03020100, $s.Block))) }
# Fill, check or read all of some memory; the pieces of a session in one call
function Invoke-Memory([int]$kind, [object[]]$which) {
    [int]$wrong = 0; [double]$ms = 0; [long]$bytes = 0; [long]$cycles = 0
    foreach ($group in $which | Group-Object { $_.Session.Number }) {
        $some = @($group.Group); $r = Invoke-Tasks $some[0].Session @(foreach ($p in $some) { , (New-BonsaiMemory $kind ([uint32]$p.At) ([int]($p.Bytes / $MB)) ([uint32]$p.First)) }) $null
        for ([int]$k = 0; $k -lt $some.Count; $k++) { $x = $r.Records[$k]; $ms += $x.Ms; $cycles += $x.Cycles; $bytes += $some[$k].Bytes; if ($kind -eq 2 -and $x.Wrong) { $wrong += $x.Wrong; Say "wrong=piece at block $($some[$k].First): $($x.Wrong) blocks of 1 MB, the first is number $($x.FirstWrong)" } }
    }
    [pscustomobject]@{ Wrong = $wrong; Ms = $ms; Bytes = $bytes; GBs = $bytes / $ms / 1e6; MHz = $cycles / $ms / 1e3 }
}
# One word's numbers through the matrices of a piece: the first only, or all of them
function New-Walk($p, [int]$count, [switch]$FromLast) { , (New-BonsaiMultiply -Tiles 160 -Panels (160 * $count) -OutPanels 160 -Batch 16 -Address ([uint32]$p.At) -RowAt $rowAt -OutAt 45056 -Together -Bare -ToNext -Down 16 -OtherThread -FromLast:$FromLast) }
function Get-Hash([byte[]]$b) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)) }
function Middle([double[]]$v) { $s = [double[]]($v | Sort-Object); ($s[[int][Math]::Floor(($s.Length - 1) / 2)] + $s[[int][Math]::Floor($s.Length / 2)]) / 2 }
function Clear-All {
    foreach ($p in $pieces) { try { if ((Remove-Memory $p) -eq 0) { $release.Invoke($p.Pointer) } } catch { } }; $pieces.Clear()
    foreach ($s in $sessions) { try { if ($null -ne $s.Small -and (Remove-Memory $s.Small) -eq 0) { $release.Invoke($s.Small.Pointer) }; $null = $Phone.Close.DynamicInvoke([object[]]@($s.Handle)) } catch { } }; $sessions.Clear()
}

try {
    Say "part=$($want.Part)"; Say "free_mb_before=$(Get-FreeMB)"
    $first = Open-Session 0
    if ($want.Part -eq 'limit') {
        # ---- Pieces of 256 MB until something says no, then smaller ones
        [int]$blocks = 0; [int]$checked = 0; $by = 'size'
        foreach ($size in 256, 64, 16) {
            while ($blocks -lt 4096) {
                $p = New-Memory ($size * $MB); if ($p.Pointer -eq [IntPtr]::Zero) { Say "stopped=$($blocks) MB held, no more $size MB pieces: $($p.Why)"; $by = 'phone'; break }
                [int]$code = Add-Memory $first $p; if ($code) { $release.Invoke($p.Pointer); Say "stopped=$($blocks) MB held, a $size MB piece was refused by the session: code $code (0x$($code.ToString('X')))"; break }
                $p.First = $blocks; $pieces.Add($p); $null = Invoke-Memory 1 @($p); $blocks += $size
                if ($blocks -ge $checked + 512) { $r = Invoke-Memory 2 $pieces.ToArray(); Say "step=$blocks MB held, wrong blocks $($r.Wrong), free on the phone $(Get-FreeMB) MB, highest address 0x$(([long]($pieces | ForEach-Object { [long]$_.At + $_.Bytes } | Measure-Object -Maximum).Maximum).ToString('X'))"; $checked = $blocks; if ($r.Wrong) { throw 'Memory came back wrong.' } }
            }
        }
        $r = Invoke-Memory 2 $pieces.ToArray(); Say "limit_mb=$blocks"; Say "limit_by=$($by -eq 'phone' ? 'the phone, so a session may take more' : 'the session')"; Say "limit_pieces=$(@($pieces | Where-Object Bytes -eq $piece).Count)"; Say "limit_wrong=$($r.Wrong)"; Say "check_gbs=$(Show $r.GBs)"
        foreach ($n in 1..3) { $r = Invoke-Memory 3 $pieces.ToArray(); Say "limit_read=$(Show $r.GBs) GB/s over $($r.Bytes) bytes at $([int]$r.MHz) MHz" }
    }
    else {
        # ---- As much of the model's size as the phone gives, the same share to each session
        [int]$target = [int]$want.Pieces; [int]$per = [int]$want.PerSession; [int]$open = [Math]::Min(4, [Math]::Max(2, [Math]::Ceiling($target / $per)))
        # A session that takes less than its share leaves the rest to the next ones; four sessions at most
        :sessions for ([int]$n = 0; $n -lt 4 -and $pieces.Count -lt $target; $n++) {
            if ($n) { try { $null = Open-Session $n } catch { Say "session_failed=$($_.Exception.Message)"; break } }; $s = $sessions[$n]; [int]$share = [Math]::Ceiling(($target - $pieces.Count) / [Math]::Max(1, $open - $n))
            for ([int]$k = 0; $k -lt $share; $k++) {
                $p = New-Memory $piece; if ($p.Pointer -eq [IntPtr]::Zero) { Say "stopped=$($pieces.Count) pieces of 256 MB held: $($p.Why)"; break sessions }
                [int]$code = Add-Memory $s $p; if ($code) { $release.Invoke($p.Pointer); Say "refused=session $n held $k pieces and took no more, code $code (0x$($code.ToString('X')))"; break }
                $p.First = 256 * $pieces.Count; $pieces.Add($p); $null = Invoke-Memory 1 @($p)
            }
        }
        if (!$pieces.Count) { throw 'No memory was held.' }
        $used = @($sessions | Where-Object { $n = $_.Number; @($pieces | Where-Object { $_.Session.Number -eq $n }).Count }); [long]$bytes = 1L * $pieces.Count * $piece
        Say "held_pieces=$($pieces.Count)"; Say "held_bytes=$bytes"; Say "held_sessions=$($used.Count)"; Say "held_share=$((@($used | ForEach-Object { $n = $_.Number; @($pieces | Where-Object { $_.Session.Number -eq $n }).Count }) -join ','))"; Say "free_mb_held=$(Get-FreeMB)"
        $r = Invoke-Memory 2 $pieces.ToArray(); Say "held_wrong=$($r.Wrong)"; if ($r.Wrong) { throw 'Memory came back wrong.' }
        foreach ($n in 1..3) { $r = Invoke-Memory 3 $pieces.ToArray(); Say "held_read=$(Show $r.GBs) GB/s over $($r.Bytes) bytes at $([int]$r.MHz) MHz" }

        # ---- Handing on: one matrix of 7 MB in each session, the row from one to the next, 20 times round. Then the same without a change of session, and all of it again with the driver told to answer fast
        $mine = @{}; foreach ($s in $used) { $n = $s.Number; $mine[$n] = @($pieces | Where-Object { $_.Session.Number -eq $n }) }
        foreach ($fast in 0, 1) {
            if ($fast) { $l = $M::AllocHGlobal(8); foreach ($s in $used) { foreach ($mode in 1, 3) { $M::WriteInt32($l, 0, $mode); $M::WriteInt32($l, 4, $mode -eq 1 ? 100 : 9999); $code = $latency.Invoke($s.Handle, [uint32]1, $l, [uint32]8); if ($code) { Say "note=latency mode $mode was refused in session $($s.Number), code $code" } } } }
            foreach ($kind in 'change', 'same') {
                $order = @($kind -eq 'change' ? $used : @(foreach ($n in 1..[Math]::Max(2, $used.Count)) { $used[0] })); if ($kind -eq 'change' -and $used.Count -lt 2) { Say 'note=only one session holds memory, so nothing is handed on'; continue }
                $all = [Collections.Generic.List[double]]::new(); $back = [Collections.Generic.List[double]]::new(); $away = [Collections.Generic.List[double]]::new(); $ready = [Collections.Generic.List[double]]::new(); $hashes = [Collections.Generic.List[string]]::new(); $before = $null
                foreach ($round in 1..20) { [byte[]]$now = $row
                    foreach ($s in $order) { $r = Invoke-Tasks $s @(, (New-Walk $mine[$s.Number][0] 1)) $now; $now = $r.Row
                        if ($before) { $all.Add(($r.Start - $before.End) / 19200.0); $back.Add(($before.Return - $before.End) / 19200.0); $away.Add(($r.Entry - $before.Return) / 19200.0); $ready.Add(($r.Start - $r.Entry) / 19200.0) }; $before = $r }
                    $hashes.Add((Get-Hash $now)) }
                $all.RemoveAt(0); $back.RemoveAt(0); $away.RemoveAt(0); $ready.RemoveAt(0)
                Say "hand_$($kind)_$($fast)=$(Show (Middle $all.ToArray())) ms from the end of one's work to the start of the other's, median of $($all.Count); worst $(Show ($all | Measure-Object -Maximum).Maximum); giving back $(Show (Middle $back.ToArray())), the phone between $(Show (Middle $away.ToArray())), getting ready $(Show (Middle $ready.ToArray()))"
                $kinds = @($hashes | Sort-Object -Unique); Say "row_$($kind)_$($fast)=$($kinds -join ',')"
            }
        }

        # ---- One word through everything held, session after session
        [string]$last = ''
        foreach ($round in 1..5) { [byte[]]$now = $row; $start = 0L; $end = 0L; [double]$work = 0; [double]$waits = 0; [long]$cycles = 0
            foreach ($s in $used) { [int]$k = 0; $tasks = @(foreach ($p in $mine[$s.Number]) { , (New-Walk $p $many -FromLast:($k -gt 0)); $k++ }); $r = Invoke-Tasks $s $tasks $now; $now = $r.Row; if (!$start) { $start = $r.Start }; $end = $r.End; foreach ($x in $r.Records) { $work += $x.Ms; $cycles += $x.Cycles; $waits += $x.WaitCopies } }
            $last = Get-Hash $now; Say "walk=$(Show (($end - $start) / 19200.0)) ms for $(1L*$pieces.Count*$many*$matrix) bytes of weights, $(Show $work) in the multiplies, $(Show (100.0*$waits/$cycles)) % of that waiting for memory, $([int]($cycles / $work / 1000)) MHz"; Say "row_walk=$last" }

        # ---- The same by one session with windows: most pieces stay, the others come and go in the one place left
        foreach ($p in $pieces) { $code = Remove-Memory $p; if ($code) { throw "A piece would not come out, code $code." } }
        while ($pieces.Count -lt $target) {                                                                                    # what the sessions did not take, this route can still hold
            $p = New-Memory $piece; if ($p.Pointer -eq [IntPtr]::Zero) { Say "window_stopped=$($pieces.Count) pieces of 256 MB held: $($p.Why)"; break }; $p.First = 256 * $pieces.Count; $pieces.Add($p)
            $code = Add-Memory $first $p; if ($code) { throw "A piece would not go in, code $code." }; $null = Invoke-Memory 1 @($p); $null = Remove-Memory $p }
        [int]$wrong = 0; foreach ($p in $pieces) { $code = Add-Memory $first $p; if ($code) { throw "A piece would not go in, code $code." }; $wrong += (Invoke-Memory 2 @($p)).Wrong; $code = Remove-Memory $p; if ($code) { throw "A piece would not come out, code $code." } }
        Say "window_pieces=$($pieces.Count)"; Say "window_wrong=$wrong"; Say "free_mb_window=$(Get-FreeMB)"; if ($wrong) { throw 'Memory came back wrong.' }
        foreach ($size in 16, 64, 256) { $p = $null; $mine0 = $true; if ($size -eq 256) { $p = $pieces[$pieces.Count - 1]; $mine0 = $false; $null = Remove-Memory $p } else { $p = New-Memory ($size * $MB) }
            if ($p.Pointer -eq [IntPtr]::Zero) { Say "note=no $size MB for timing a swap: $($p.Why)"; continue }
            $in = [Collections.Generic.List[double]]::new(); $out = [Collections.Generic.List[double]]::new(); [int]$code = 0
            foreach ($n in 1..10) { $clock = [Diagnostics.Stopwatch]::StartNew(); $code = Add-Memory $first $p; $a = $clock.Elapsed.TotalMilliseconds; if ($code) { break }; $clock.Restart(); $null = Remove-Memory $p; $in.Add($a); $out.Add($clock.Elapsed.TotalMilliseconds) }
            if ($mine0) { $release.Invoke($p.Pointer) }; if ($code) { Say "note=a swap of $size MB failed, code $code"; continue }
            Say "swap_$($size)=in $(Show (Middle $in.ToArray())) ms, out $(Show (Middle $out.ToArray())) ms, medians of 10; worst $(Show ($in | Measure-Object -Maximum).Maximum) and $(Show ($out | Measure-Object -Maximum).Maximum)" }
        [int]$stay = [Math]::Min($per - 1, $pieces.Count - 1); for ([int]$k = 0; $k -lt $pieces.Count; $k++) { $p = $pieces[$k]; if ($k -lt $stay) { if (!$p.Session) { $code = Add-Memory $first $p; if ($code) { $stay = $k; Say "note=only $k pieces could stay, code $code"; break } } } elseif ($p.Session) { $null = Remove-Memory $p } }
        for ([int]$k = $stay; $k -lt $pieces.Count; $k++) { if ($pieces[$k].Session) { $null = Remove-Memory $pieces[$k] } }
        [object[]]$staying = @($pieces | Select-Object -First $stay); [object[]]$moving = @($pieces | Select-Object -Skip $stay); Say "windows=$stay pieces stay, $($moving.Count) come and go"
        $walkAll = { param($some) [int]$k = 0; @(foreach ($p in $some) { , (New-Walk $p $many -FromLast:($k -gt 0)); $k++ }) }
        foreach ($round in 1..3) { $clock = [Diagnostics.Stopwatch]::StartNew(); [byte[]]$now = $row; [double]$swaps = 0; [double]$work = 0
            if ($stay) { $r = Invoke-Tasks $first (& $walkAll $staying) $now; $now = $r.Row; foreach ($x in $r.Records) { $work += $x.Ms } }
            foreach ($p in $moving) { $one = [Diagnostics.Stopwatch]::StartNew(); $code = Add-Memory $first $p; if ($code) { throw "A piece would not go in, code $code." }; $swaps += $one.Elapsed.TotalMilliseconds; $r = Invoke-Tasks $first @(, (New-Walk $p $many)) $now; $now = $r.Row; $work += $r.Records[0].Ms; $one.Restart(); $code = Remove-Memory $p; if ($code) { throw "A piece would not come out, code $code." }; $swaps += $one.Elapsed.TotalMilliseconds }
            Say "window_walk=$(Show $clock.Elapsed.TotalMilliseconds) ms by the phone's clock for $(1L*$pieces.Count*$many*$matrix) bytes of weights, $(Show $swaps) of it swapping $($moving.Count) pieces, $(Show $work) in the multiplies"; Say "row_window=$(Get-Hash $now)" }
        # Swapping while the chip works on the pieces that stay
        if ($stay) {
            Set-Tasks $first (& $walkAll $staying) $row; $alone = Get-Answer $first ([int]$Phone.Invoke.DynamicInvoke([object[]]@($first.Handle, [uint32]0x03020100, $first.Block))); [double]$quiet = ($alone.End - $alone.Start) / 19200.0
            $shell = [powershell]::Create(); try { $null = $shell.AddScript('param($call,$handle,$block) foreach($n in 1..5){ [int]$c=$call.DynamicInvoke([object[]]@($handle,[uint32]0x03020100,$block)); $c; if($c){ break } }').AddArgument($Phone.Invoke).AddArgument($first.Handle).AddArgument($first.Block)
                Set-Tasks $first (& $walkAll $staying) $row; $working = $shell.BeginInvoke(); [Threading.Thread]::Sleep(20); $in = [Collections.Generic.List[double]]::new(); $p = $moving[0]
                while (!$working.IsCompleted -and $in.Count -lt 100) { $clock = [Diagnostics.Stopwatch]::StartNew(); $code = Add-Memory $first $p; if ($code) { Say "note=no swap while the chip works, code $code"; break }; $null = Remove-Memory $p; if (!$working.IsCompleted) { $in.Add($clock.Elapsed.TotalMilliseconds) } }
                $codes = @($shell.EndInvoke($working)); $busy = Get-Answer $first ([int]$codes[-1])
                if ($in.Count) { Say "swap_busy=$(Show (Middle $in.ToArray())) ms in and out while the chip works, median of $($in.Count); the chip's work took $(Show (($busy.End - $busy.Start) / 19200.0)) ms beside it, $(Show $quiet) alone" } else { Say "note=no swap fitted beside the chip's work" }
            } finally { $shell.Dispose() }
        }
    }
    Say "finished=$($want.Part)"
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally { Clear-All; Say "free_mb_after=$(Get-FreeMB)" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
