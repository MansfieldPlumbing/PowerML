#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): arenas in processes of the app.
# The app process is the one loader: it allocates every buffer of every arena and fills it once. It maps its own arena for the chip and keeps it, then starts one child per
# other arena (ring-child, New-RingChild.ps1) and hands each the file numbers of that arena's buffers over a socket (SCM_RIGHTS). With everything mapped, the chip digests
# every arena. Then the first child is killed and a new one is handed the same file numbers. No buffer is copied.
# Arguments: Arenas (processes with the app's), PerArena (buffers), Size (MiB of a buffer), Reserve (MiB that must stay free).
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Get-FreeMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('MemAvailable:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$map = & $abi.BindExport $native 'remote_mem_map' ([int]) ([Type[]]@([int], [int], [int], [uint64], [UIntPtr], ([uint64]).MakeByRefType())); $unmap = & $abi.BindExport $native 'remote_mem_unmap' ([int]) ([Type[]]@([int], [uint64], [UIntPtr]))
$libc = [Runtime.InteropServices.NativeLibrary]::Load('libc.so'); $fill = & $abi.BindExport $libc 'memset' ([IntPtr]) ([Type[]]@([IntPtr], [int], [UIntPtr]))
[int]$sizeMB = [int]$want.Size; [int]$size = $sizeMB * 1MB; [int]$MB = 1048576; [int]$arenas = [int]$want.Arenas; [int]$per = [int]$want.PerArena; $own = [Collections.Generic.List[object]]::new(); $held = [Collections.Generic.List[IntPtr]]::new(); $children = [Collections.Generic.List[object]]::new(); $handle = [uint64]0; $mail = $null; $mailbox = $null
$search = [IO.Path]::GetFullPath([IO.Path]::Combine($Phone.Directory, '..', 'dsp')) + ';/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp'
$socketpair = & $abi.BindExport $libc 'socketpair' ([int]) ([Type[]]@([int], [int], [int], [IntPtr])); $dup2 = & $abi.BindExport $libc 'dup2' ([int]) ([Type[]]@([int], [int])); $close = & $abi.BindExport $libc 'close' ([int]) ([Type[]]@([int]))
$sendmsg = & $abi.BindExport $libc 'sendmsg' ([IntPtr]) ([Type[]]@([int], [IntPtr], [int]))
function Add-Mapping([IntPtr]$p, [int]$bytes) {
    $a = [object[]]@(3, [int]$toFile.Invoke($p), 0, [uint64]$p.ToInt64(), [UIntPtr]::new([uint64]$bytes), [uint64]0); [int]$code = $map.DynamicInvoke($a); if ($code) { throw "remote_mem_map failed, code $code" }
    $own.Add([pscustomobject]@{ Pointer = $p; Bytes = $bytes; At = [uint64]$a[5] })
}
# One message on a socket carrying the file numbers of buffers
function Send-Files([int]$socket, [int[]]$files) {
    [int]$length = 16 + 4 * $files.Length; [int]$control = ($length + 7) -band -8
    $block = $M::AllocHGlobal(512); for ([int]$i = 0; $i -lt 512; $i += 8) { $M::WriteInt64($block, $i, 0) }
    $M::WriteIntPtr($block, 16, [IntPtr]::Add($block, 64)); $M::WriteInt64($block, 24, 1); $M::WriteIntPtr($block, 64, [IntPtr]::Add($block, 96)); $M::WriteInt64($block, 72, 1)
    $M::WriteIntPtr($block, 32, [IntPtr]::Add($block, 128)); $M::WriteInt64($block, 40, $control)
    $M::WriteInt64($block, 128, $length); $M::WriteInt32($block, 136, 1); $M::WriteInt32($block, 140, 1); $M::Copy($files, 0, [IntPtr]::Add($block, 144), $files.Length)
    [long]$sent = ([IntPtr]$sendmsg.Invoke($socket, $block, 0)).ToInt64(); $M::FreeHGlobal($block); if ($sent -ne 1) { throw "sendmsg gave $sent" }
}
# A child for one arena: its end of a socket is file 100 when it starts
function Start-Arena([int]$label, [int]$arena) {
    $pair = $M::AllocHGlobal(8); if ($socketpair.Invoke(1, 0x80001, 0, $pair)) { throw 'socketpair failed' }
    [int]$mine = $M::ReadInt32($pair, 0); [int]$theirs = $M::ReadInt32($pair, 4); $M::FreeHGlobal($pair)
    if ([IO.File]::Exists('/proc/self/fd/900') -or [IO.Directory]::Exists('/proc/self/fd/900')) { throw 'file 900 is taken' }
    Say "starting child=$label socket=$mine,$theirs"
    if ($dup2.Invoke($theirs, 900) -ne 900) { throw 'dup2 failed' }
    $start = [Diagnostics.ProcessStartInfo]::new('/system/bin/linker64'); $start.ArgumentList.Add([IO.Path]::Combine($Phone.Directory, 'ring-child')); $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    $start.Environment['ADSP_LIBRARY_PATH'] = $search; $start.Environment['DSP_LIBRARY_PATH'] = $search; $start.Environment['LD_LIBRARY_PATH'] = '/vendor/lib64'
    $clock = [Diagnostics.Stopwatch]::StartNew(); $process = [Diagnostics.Process]::Start($start); $null = $close.Invoke(900); $null = $close.Invoke($theirs); Say "started child=$label"
    $one = [pscustomobject]@{ Number = $label; Process = $process; Errors = $process.StandardError.ReadToEndAsync(); Reading = $null }; $children.Add($one)
    [int[]]$files = @(0..($per - 1) | ForEach-Object { [int]$toFile.Invoke($held[$arena * $per + $_]) })
    Send-Files $mine $files; $null = $close.Invoke($mine); Say "sent child=$label files=$($files -join ',')"
    if (!(Read-Child $one 'mapped')) { throw "child $label did not map its buffers" }
    Say "child=$label arena=$arena ready_after_ms=$([int]$clock.Elapsed.TotalMilliseconds) free_mb=$(Get-FreeMB)"
}
function Step-Child($one) { $one.Process.StandardInput.Write('g'); $one.Process.StandardInput.Flush(); if (!(Read-Child $one 'done')) { throw "child $($one.Number) did not finish" } }
# The child's lines up to one that says $until, within 120 s
function Read-Child($one, [string]$until) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 120) {
        if (!$one.Reading) { $one.Reading = $one.Process.StandardOutput.ReadLineAsync() }
        if (!$one.Reading.Wait(200)) { continue }
        $line = $one.Reading.Result; $one.Reading = $null; if ($null -eq $line) { break }
        Say "child=$($one.Number) $line"; if ($line -eq $until) { return $true }
    }
    Say "child=$($one.Number) did not say $until; exited=$($one.Process.HasExited)"
    if ($one.Errors.Wait(3000)) { $said = $one.Errors.Result; Say "child=$($one.Number) stderr=$($said.Substring(0, [Math]::Min(600, $said.Length)).Replace("`n", ' '))" }
    return $false
}
try {
    Say "free_mb_before=$(Get-FreeMB)"
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $path = $M::StringToCoTaskMemUTF8("file:///$($Phone.Library)?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    $mail = $allocate.Invoke(25, [uint32]0, 65536); if ($mail -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
    Add-Mapping $mail 65536; $mailbox = $own[0]; $own.RemoveAt(0); $mail = $mailbox
    # ---- The loader: every buffer of every arena, once. Megabyte m of buffer b of arena c is the byte (83 c + 29 b + m) mod 256
    $loading = [Diagnostics.Stopwatch]::StartNew()
    for ([int]$c = 0; $c -lt $arenas; $c++) {
        for ([int]$b = 0; $b -lt $per; $b++) {
            if ((Get-FreeMB) - $sizeMB -lt [int]$want.Reserve) { throw "guard at buffer $b of arena $c" }
            $p = $allocate.Invoke(25, [uint32]0, $size); if ($p -eq [IntPtr]::Zero) { throw "rpcmem_alloc gave nothing at buffer $b of arena $c" }
            $held.Add($p)
            for ([int]$meg = 0; $meg -lt $sizeMB; $meg++) { $null = $fill.Invoke([IntPtr]::Add($p, $meg * $MB), (83 * $c + 29 * $b + $meg) -band 255, [UIntPtr]::new([uint64]$MB)) }
        }
    }
    Say "parent pid=$PID allocated=$($held.Count) load_ms=$([int]$loading.Elapsed.TotalMilliseconds) free_mb=$(Get-FreeMB)"
    for ([int]$b = 0; $b -lt $per; $b++) { Add-Mapping $held[$b] $size }
    Say "parent mapped=$($own.Count) free_mb=$(Get-FreeMB)"
    for ([int]$c = 1; $c -lt $arenas; $c++) { Start-Arena $c $c }
    Say "all_mapped buffers=$($per * $arenas) alive=$(@($children | Where-Object { !$_.Process.HasExited }).Count) free_mb=$(Get-FreeMB)"
    # The app's own buffers, digested by the same call a child makes
    $base = $mail.Pointer; $in = $M::AllocHGlobal(26752); $out = $M::AllocHGlobal(65664); $config = $M::AllocHGlobal(32); $args3 = $M::AllocHGlobal(48); [byte[]]$zero = [byte[]]::new(65536)
    $in = [IntPtr](($in.ToInt64() + 127) -band -128L); $out = [IntPtr](($out.ToInt64() + 127) -band -128L)
    foreach ($pair in @(0, 1), @(4, [long]$mail.At), @(8, 65536), @(12, [long]$mail.At), @(16, 65536)) { $M::Copy([BitConverter]::GetBytes([uint32]$pair[1]), 0, [IntPtr]::Add($config, $pair[0]), 4) }
    [int]$k = 0; foreach ($pair in @($config, 20), @($in, 26624), @($out, 65536)) { $M::WriteIntPtr($args3, 16 * $k, $pair[0]); $M::WriteInt64($args3, 16 * $k + 8, [long]$pair[1]); $k++ }
    for ([int]$b = 0; $b -lt $own.Count; $b++) {
        $M::Copy($zero, 0, $base, 65536); $M::WriteInt32($base, 0, 4)
        [uint32[]]$words = @([uint32]4, [uint32]96000000) + @(0..3 | ForEach-Object { [uint32]($own[$b].At + $_ * ($size / 4)) }) + @([uint32]$mail.At, [uint32]($sizeMB / 4))
        [byte[]]$head = [byte[]]::new(26624); [Buffer]::BlockCopy($words, 0, $head, 0, 32); $M::Copy($head, 0, $in, 26624); [Threading.Thread]::MemoryBarrier()
        [int]$code = $Phone.Invoke.DynamicInvoke([object[]]@($handle, [uint32]0x03020100, $args3))
        Say "parent call b=$b rc=$code state=$($M::ReadInt32($base, 132))"
        [byte[]]$d = [byte[]]::new(256); foreach ($q in 0..3) { $M::Copy([IntPtr]::Add($base, 4096 + 256 * $q), $d, 0, 256); Say "parent_digest=$b $q $([Convert]::ToHexString($d))" }
    }
    foreach ($one in @($children)) { Step-Child $one }
    Say "all_still_alive=$(@($children | Where-Object { !$_.Process.HasExited }).Count) free_mb=$(Get-FreeMB)"
    # ---- A child dies and another takes its arena, with nothing loaded again
    if ($arenas -gt 1) {
        $clock = [Diagnostics.Stopwatch]::StartNew(); $children[0].Process.Kill(); if (!$children[0].Process.WaitForExit(5000)) { throw 'the killed child did not exit' }
        Say "killed child=1 after_ms=$([int]$clock.Elapsed.TotalMilliseconds) free_mb=$(Get-FreeMB)"
        Start-Arena $arenas 1; Step-Child $children[$children.Count - 1]
        Say "replaced_after_ms=$([int]$clock.Elapsed.TotalMilliseconds)"
    }
    Say 'finished=children'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    foreach ($one in $children) { $process = $one.Process; try { if (!$process.HasExited) { $process.StandardInput.Close(); if (!$process.WaitForExit(10000)) { $process.Kill(); $null = $process.WaitForExit(5000); Say "note=killed child $($one.Number)" } else { Say "child_exit number=$($one.Number) code=$($process.ExitCode)" } } } catch { Say "note=could not end a child: $($_.Exception.Message)" } }
    foreach ($one in @($own) + @($mailbox)) { if ($one) { $null = $unmap.Invoke(3, [uint64]$one.At, [UIntPtr]::new([uint64]$one.Bytes)) } }
    foreach ($p in $held) { $release.Invoke($p) }
    if ($mailbox) { $release.Invoke($mailbox.Pointer) }
    if ($handle) { $null = $Phone.Close.DynamicInvoke([object[]]@($handle)) }
    Say "free_mb_after=$(Get-FreeMB)"
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
