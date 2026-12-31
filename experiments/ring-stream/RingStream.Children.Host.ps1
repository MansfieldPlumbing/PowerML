#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): can child processes of the app each have a window of their own?
# The app process registers its own buffers as delayed handles and keeps them; then it starts one child after another (ring-child, New-RingChild.ps1), each of which registers
# its own and holds them until its standard input closes. No buffer is copied. Arguments: Own (buffers of 256 MiB the app keeps), Children, Reserve (MiB that must stay free).
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
function Get-FreeMB { foreach ($l in [IO.File]::ReadLines('/proc/meminfo')) { if ($l.StartsWith('MemAvailable:')) { return [int]([long]($l -replace '\D') / 1024) } }; return 0 }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
$register = & $abi.BindExport $native 'fastrpc_mmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [int], [UIntPtr], [int])); $deregister = & $abi.BindExport $native 'fastrpc_munmap' ([int]) ([Type[]]@([int], [int], [IntPtr], [UIntPtr]))
[int]$size = 268435456; $length = [UIntPtr]::new([uint64]$size); $own = [Collections.Generic.List[object]]::new(); $children = [Collections.Generic.List[object]]::new(); $handle = [uint64]0
$program = [IO.Path]::Combine($Phone.Directory, 'ring-child')
$search = [IO.Path]::GetFullPath([IO.Path]::Combine($Phone.Directory, '..', 'dsp')) + ';/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp'
try {
    Say "free_mb_before=$(Get-FreeMB)"
    $block = $M::AllocHGlobal(16); $M::WriteInt32($block, 0, 3); $M::WriteInt32($block, 4, 1)
    [int]$code = $Phone.Control.DynamicInvoke([object[]]@([uint32]2, $block, [uint32]8)); if ($code) { throw "Unsigned code was refused, code $code." }
    $path = $M::StringToCoTaskMemUTF8("file:///$($Phone.Library)?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp")
    $a = [object[]]@($path, [uint64]0); [int]$code = $Phone.Open.DynamicInvoke($a); if ($code) { throw "The library did not open, code $code." }; $handle = [uint64]$a[1]
    for ([int]$b = 0; $b -lt [int]$want.Own; $b++) {
        if ((Get-FreeMB) - 256 -lt [int]$want.Reserve) { Say "guard at own buffer $b"; break }
        $p = $allocate.Invoke(25, [uint32]0, $size); if ($p -eq [IntPtr]::Zero) { Say "allocation failed at $b"; break }
        [int]$fd = $toFile.Invoke($p); $one = [pscustomobject]@{ Pointer = $p; Fd = $fd; Registered = $false }; $own.Add($one)
        for ([int]$n = 0; $n -lt 65536; $n++) { $M::WriteInt32($p, $n -shl 12, (($b + 1) -shl 20) -bor $n) }
        [int]$code = $register.Invoke(3, $fd, $p, 0, $length, 3); if ($code) { Say "own b=$b register_rc=$code"; break }; $one.Registered = $true
    }
    Say "parent pid=$PID registered=$(@($own | Where-Object Registered).Count) free_mb=$(Get-FreeMB)"
    for ([int]$c = 1; $c -le [int]$want.Children; $c++) {
        if ((Get-FreeMB) - 2048 -lt [int]$want.Reserve) { Say "guard before child $c : $(Get-FreeMB) MiB free"; break }
        $start = [Diagnostics.ProcessStartInfo]::new('/system/bin/linker64'); $start.ArgumentList.Add($program); $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
        $start.Environment['ADSP_LIBRARY_PATH'] = $search; $start.Environment['DSP_LIBRARY_PATH'] = $search; $start.Environment['LD_LIBRARY_PATH'] = '/vendor/lib64'
        $clock = [Diagnostics.Stopwatch]::StartNew(); $child = [Diagnostics.Process]::Start($start); $children.Add($child); $errors = $child.StandardError.ReadToEndAsync()
        $reading = $child.StandardOutput.ReadLineAsync(); [bool]$ready = $false
        while ($clock.Elapsed.TotalSeconds -lt 30) {
            if (!$reading.Wait(200)) { continue }
            $line = $reading.Result; if ($null -eq $line) { break }; Say "child=$c $line"; if ($line -eq 'ready') { $ready = $true; break }; $reading = $child.StandardOutput.ReadLineAsync()
        }
        Say "child=$c ready=$ready after_ms=$([int]$clock.Elapsed.TotalMilliseconds) exited=$($child.HasExited) free_mb=$(Get-FreeMB)"
        if (!$ready) { if (!$child.WaitForExit(2000)) { $child.Kill() }; $null = $child.WaitForExit(5000); Say "child=$c exit_code=$($child.ExitCode)"; if ($errors.Wait(3000)) { $said = $errors.Result; Say "child=$c stderr=$($said.Substring(0, [Math]::Min(600, $said.Length)).Replace("`n", ' '))" }; break }
    }
    Say "alive_together=$(@($children | Where-Object { !$_.HasExited }).Count) free_mb=$(Get-FreeMB)"
    Say 'finished=children'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
finally {
    foreach ($child in $children) { try { if (!$child.HasExited) { $child.StandardInput.Close(); if (!$child.WaitForExit(10000)) { $child.Kill(); $null = $child.WaitForExit(5000); Say "note=killed child $($child.Id)" } else { Say "child_exit pid=$($child.Id) code=$($child.ExitCode)" } } } catch { Say "note=could not end a child: $($_.Exception.Message)" } }
    foreach ($one in $own) { if ($one.Registered) { $null = $deregister.Invoke(3, $one.Fd, $one.Pointer, $length) }; $release.Invoke($one.Pointer) }
    if ($handle) { $null = $Phone.Close.DynamicInvoke([object[]]@($handle)) }
    Say "free_mb_after=$(Get-FreeMB)"
}
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
