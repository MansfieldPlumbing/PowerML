# The host's side of its child processes (Arena.Program.ps1). Each has a chip session of its own, because one process sees only about 2.4 GB of memory from there. The host allocates and fills all memory once and hands each child the file numbers of what it needs.
# PSC compiles this with Bonsai.Host.ps1; it runs in the app's .NET on the phone.

# What the host takes from the system, as delegates: allocate (kind, flags, bytes), number (the file number of such memory), and the kernel's socketpair, dup3, close, sendmsg and read
class HostCalls {
    [Delegate]$Allocate; [Delegate]$Number; [Delegate]$Pair; [Delegate]$Dup; [Delegate]$Close; [Delegate]$Send; [Delegate]$Read
    HostCalls([Collections.IDictionary]$c) { $this.Allocate = [Delegate]$c['allocate']; $this.Number = [Delegate]$c['number']; $this.Pair = [Delegate]$c['socketpair']; $this.Dup = [Delegate]$c['dup3']; $this.Close = [Delegate]$c['close']; $this.Send = [Delegate]$c['sendmsg']; $this.Read = [Delegate]$c['read'] }
    static [long] Ask([Delegate]$what, [object[]]$with) { [object]$said = $what.DynamicInvoke($with); if ($said -is [IntPtr]) { return ([IntPtr]$said).ToInt64() }; return [Convert]::ToInt64($said) }
}

# Memory that the host and its children share, and the chip with them
class SharedMemory {
    [IntPtr]$At; [long]$Bytes; [int]$File; [string]$Name
    SharedMemory([HostCalls]$calls, [string]$name, [long]$bytes) {
        $this.Name = $name; $this.Bytes = ($bytes + 4095) -band -4096L; if ($this.Bytes -gt 2147479552L) { throw "$name takes $bytes bytes, and one piece of memory ends below 2 GiB." }
        $this.At = [IntPtr]::new([HostCalls]::Ask($calls.Allocate, [object[]]@(25, [uint]0, [int]$this.Bytes))); if ($this.At -eq [IntPtr]::Zero) { throw "There was no memory for $name, $bytes bytes." }; $this.File = [int][HostCalls]::Ask($calls.Number, [object[]]@($this.At)); if ($this.File -lt 0) { throw "$name has no file number." }
    }
    [IntPtr] Place([long]$at) { return [IntPtr]::new($this.At.ToInt64() + $at) }
    [void] Write([long]$at, [byte[]]$what, [int]$from, [int]$many) { if ($at -lt 0 -or $at + $many -gt $this.Bytes) { throw "$($this.Name) has no bytes at $at." }; [Runtime.InteropServices.Marshal]::Copy($what, $from, $this.Place($at), $many) }
    [byte[]] Read([long]$at, [int]$many) { if ($at -lt 0 -or $at + $many -gt $this.Bytes) { throw "$($this.Name) has no bytes at $at." }; [byte[]]$made = [byte[]]::new($many); [Runtime.InteropServices.Marshal]::Copy($this.Place($at), $made, 0, $many); return $made }
    [void] PutWord([long]$at, [int]$value) { [Runtime.InteropServices.Marshal]::WriteInt32($this.Place($at), $value) }
    [int] Word([long]$at) { return [Runtime.InteropServices.Marshal]::ReadInt32($this.Place($at)) }
}

# One child process
class Arena {
    [HostCalls]$Calls; [int]$Number; [Diagnostics.Process]$Process; [int]$Socket = -1; [IntPtr]$Message; [IntPtr]$Command; [IntPtr]$Answer; [long]$State; [long]$Dlopen; [long]$Dlsym; [double]$Rate; [int]$LastFile; [long]$LastTicks; [long]$Library; [int]$Used
    [Collections.Generic.Dictionary[string, long]]$Known = [Collections.Generic.Dictionary[string, long]]::new(); [Collections.Generic.Dictionary[string, long]]$Mapped = [Collections.Generic.Dictionary[string, long]]::new(); [Collections.Generic.Dictionary[string, long]]$Seen = [Collections.Generic.Dictionary[string, long]]::new()
    # $program and $arguments: what runs the child's file; $about: what stands in its environment besides the host's own, name after value by turns
    Arena([HostCalls]$calls, [int]$number, [string]$program, [string[]]$arguments, [string[]]$about) {
        $this.Calls = $calls; $this.Number = $number; $this.Message = [Runtime.InteropServices.Marshal]::AllocHGlobal(256); $this.Command = [Runtime.InteropServices.Marshal]::AllocHGlobal(4096); $this.Answer = [Runtime.InteropServices.Marshal]::AllocHGlobal(4096)
        # the child's end stands on 900 while the process starts, and the host's own closes itself there
        [long]$made = [HostCalls]::Ask($calls.Pair, [object[]]@(1, 0x80001, 0, $this.Message)); if ($made) { throw "No pair of sockets, $made." }; $this.Socket = [Runtime.InteropServices.Marshal]::ReadInt32($this.Message, 0); [int]$theirs = [Runtime.InteropServices.Marshal]::ReadInt32($this.Message, 4)
        if ([HostCalls]::Ask($calls.Dup, [object[]]@($theirs, 900, 0)) -ne 900) { throw 'The socket could not stand on 900.' }
        try {
            [Diagnostics.ProcessStartInfo]$start = [Diagnostics.ProcessStartInfo]::new($program); foreach ($one in $arguments) { $start.ArgumentList.Add($one) }; $start.UseShellExecute = $false; $start.RedirectStandardError = $true; for ([int]$n = 0; $n -lt $about.Length; $n += 2) { $start.Environment[$about[$n]] = $about[$n + 1] }; $this.Process = [Diagnostics.Process]::Start($start)
        } finally { $null = [HostCalls]::Ask($calls.Close, [object[]]@(900)); $null = [HostCalls]::Ask($calls.Close, [object[]]@($theirs)) }
        $this.Hear($this.Answer, 32); $this.Dlopen = [Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 0); $this.Dlsym = [Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 8); $this.State = [Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 16); $this.Rate = [double][Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 24)
    }
    [void] Hear([IntPtr]$to, [int]$bytes) {
        [int]$had = 0; while ($had -lt $bytes) { [long]$got = [HostCalls]::Ask($this.Calls.Read, [object[]]@($this.Socket, [IntPtr]::new($to.ToInt64() + $had), [IntPtr]::new([long]($bytes - $had)))); if ($got -le 0) { throw "Child $($this.Number) is gone: $($this.Why())" }; $had += [int]$got }
    }
    [string] Why() { if (!$this.Process.WaitForExit(2000)) { return 'its socket closed, and it still runs' }; [string]$said = $this.Process.StandardError.ReadToEnd(); if ($said.Length -gt 300) { $said = $said.Substring(0, 300) }; return "it ended with $($this.Process.ExitCode) $said" }
    [void] Say([int]$file) {
        [IntPtr]$m = $this.Message; for ([int]$n = 0; $n -lt 256; $n += 8) { [Runtime.InteropServices.Marshal]::WriteInt64($m, $n, 0) }; [long]$at = $m.ToInt64(); [Runtime.InteropServices.Marshal]::WriteInt64($m, 16, $at + 64); [Runtime.InteropServices.Marshal]::WriteInt64($m, 24, 1); [Runtime.InteropServices.Marshal]::WriteInt64($m, 64, $this.Command.ToInt64()); [Runtime.InteropServices.Marshal]::WriteInt64($m, 72, 4096)
        if ($file -ge 0) { [Runtime.InteropServices.Marshal]::WriteInt64($m, 32, $at + 128); [Runtime.InteropServices.Marshal]::WriteInt64($m, 40, 24); [Runtime.InteropServices.Marshal]::WriteInt64($m, 128, 20); [Runtime.InteropServices.Marshal]::WriteInt32($m, 136, 1); [Runtime.InteropServices.Marshal]::WriteInt32($m, 140, 1); [Runtime.InteropServices.Marshal]::WriteInt32($m, 144, $file) }
        [long]$sent = [HostCalls]::Ask($this.Calls.Send, [object[]]@($this.Socket, $m, 0)); if ($sent -ne 4096) { throw "Child $($this.Number) took $sent of 4,096 bytes." }
    }
    # Calls a function there. $with stands from byte 128 of the command on while it runs
    [void] Begin([long]$function, [long[]]$arguments, [byte[]]$with, [int]$file) {
        if (!$function -or $arguments.Length -gt 8 -or ($with -and $with.Length -gt 3968)) { throw 'No such call.' }; [Runtime.InteropServices.Marshal]::WriteInt64($this.Command, 0, $function); for ([int]$n = 0; $n -lt 8; $n++) { [long]$one = 0; if ($n -lt $arguments.Length) { $one = $arguments[$n] }; [Runtime.InteropServices.Marshal]::WriteInt64($this.Command, 8 + 8 * $n, $one) }
        if ($with) { [Runtime.InteropServices.Marshal]::Copy($with, 0, [IntPtr]::new($this.Command.ToInt64() + 128), $with.Length) }; $this.Say($file)
    }
    [long] End() { $this.Hear($this.Answer, 32); $this.LastFile = [Runtime.InteropServices.Marshal]::ReadInt32($this.Answer, 8); $this.LastTicks = [Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 24) - [Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 16); return [Runtime.InteropServices.Marshal]::ReadInt64($this.Answer, 0) }
    [long] Ask([long]$function, [long[]]$arguments, [byte[]]$with, [int]$file) { $this.Begin($function, $arguments, $with, $file); return $this.End() }
    # an int that a function gives back stands in the lower half
    static [int] Int([long]$x) { return [BitConverter]::ToInt32([BitConverter]::GetBytes($x), 0) }
    [long] With() { return $this.State + 4096 + 128 }
    static [byte[]] Text([string]$t) { return [Text.Encoding]::UTF8.GetBytes($t + [char]0) }
    [long] Find([string]$name) { if ($this.Known.ContainsKey($name)) { return $this.Known[$name] }; [long]$at = $this.Ask($this.Dlsym, [long[]]@($this.Library, $this.With()), [Arena]::Text($name), -1); if (!$at) { throw "Child $($this.Number) finds no $name." }; $this.Known[$name] = $at; return $at }
    [long] Open([string]$library) { [long]$at = $this.Ask($this.Dlopen, [long[]]@($this.With(), 2), [Arena]::Text($library), -1); if (!$at) { throw "Child $($this.Number) can't load $library." }; return $at }
    # $many of its 3,072 bytes that stay, filled with $what
    [long] Keep([byte[]]$what) { [long]$at = $this.State + 1024 + $this.Used; $this.Used += ($what.Length + 15) -band -16; if ($this.Used -gt 3072) { throw 'The child has no more room.' }; $null = $this.Ask($this.Find('memcpy'), [long[]]@($at, $this.With(), $what.Length), $what, -1); return $at }
    [byte[]] Fetch([long]$at, [int]$many) { $this.Begin($this.Find('write'), [long[]]@(900, $at, $many), $null, -1); [IntPtr]$to = [Runtime.InteropServices.Marshal]::AllocHGlobal($many); try { $this.Hear($to, $many); [byte[]]$made = [byte[]]::new($many); [Runtime.InteropServices.Marshal]::Copy($to, $made, 0, $many); $null = $this.End(); return $made } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($to) } }
    # A session with the chip of its own. $system: the library whose dlsym finds the C functions; $driver: FastRPC's
    [void] Session([string]$system, [string]$driver) {
        $this.Library = $this.Open($system); foreach ($name in [string[]]@('memcpy', 'write', 'mmap', 'getpid')) { $null = $this.Find($name) }; $this.Library = $this.Open($driver)
        [long]$unsigned = $this.Keep([BitConverter]::GetBytes(3L -bor (1L -shl 32))); [int]$rc = [Arena]::Int($this.Ask($this.Find('remote_session_control'), [long[]]@(2, $unsigned, 8), $null, -1)); if ($rc) { throw "Child $($this.Number): unsigned code was refused, $rc." }
    }
    [long] Load([string]$uri) { [long]$to = $this.Keep([byte[]]::new(8)); [int]$rc = [Arena]::Int($this.Ask($this.Find('remote_handle64_open'), [long[]]@($this.With(), $to), [Arena]::Text($uri), -1)); if ($rc) { throw "Child $($this.Number) can't open $uri, $rc." }; return [BitConverter]::ToInt64($this.Fetch($to, 8), 0) }
    # Shared memory into this child; $chip: and for good into its session's addresses there
    [void] Share([SharedMemory]$one, [bool]$chip) {
        if (!$this.Seen.ContainsKey($one.Name)) {
            $null = $this.Ask($this.Find('getpid'), [long[]]::new(0), $null, $one.File); [int]$file = $this.LastFile; if ($file -lt 0) { throw "Child $($this.Number) got no file number for $($one.Name)." }
            [long]$at = $this.Ask($this.Find('mmap'), [long[]]@(0, $one.Bytes, 3, 1, $file, 0), $null, -1); if ($at -eq -1L -or $at -eq 0) { throw "Child $($this.Number) can't map $($one.Name)." }; $this.Seen[$one.Name] = $at; $null = $this.Ask($this.Find('remote_register_buf'), [long[]]@($at, $one.Bytes, $file), $null, -1); $one.File = $one.File
            if ($chip) { [long]$to = $this.Keep([byte[]]::new(8)); [int]$rc = [Arena]::Int($this.Ask($this.Find('remote_mem_map'), [long[]]@(3, $file, 0, $at, $one.Bytes, $to), $null, -1)); if ($rc) { throw "Child $($this.Number): the chip doesn't take $($one.Name), $($one.Bytes) bytes, $rc." }; $this.Mapped[$one.Name] = [BitConverter]::ToInt64($this.Fetch($to, 8), 0) }
        }
    }
    [void] Stop() { try { if ($this.Process -and !$this.Process.HasExited) { [Runtime.InteropServices.Marshal]::WriteInt64($this.Command, 0, 0L); $this.Say(-1); if (!$this.Process.WaitForExit(5000)) { $this.Process.Kill() } } } catch [Exception] { try { $this.Process.Kill() } catch [Exception] { } } finally { if ($this.Socket -ge 0) { $null = [HostCalls]::Ask($this.Calls.Close, [object[]]@($this.Socket)); $this.Socket = -1 } } }
}

# A call of one of the libraries, ready to be made again and again: its three buffers stand where they stand
class ArenaCall {
    [Arena]$Arena; [long]$Handle; [long]$List; [SharedMemory]$Out; [string]$Name; [double]$Milliseconds; [double]$Child; [double]$Chip
    ArenaCall([Arena]$arena, [string]$name, [long]$handle, [SharedMemory]$weights, [SharedMemory]$parameters, [SharedMemory]$in, [long]$inAt, [long]$inBytes, [SharedMemory]$out, [long]$outBytes) {
        $this.Arena = $arena; $this.Name = $name; $this.Handle = $handle; $this.Out = $out; if ($inAt + $inBytes -gt $in.Bytes -or $outBytes -gt $out.Bytes) { throw "$name's buffers are too short." }
        [byte[]]$about = [byte[]]::new(20); [long[]]$words = [long[]]@(1, $arena.Mapped[$weights.Name], $weights.Bytes, $arena.Mapped[$parameters.Name], 4096); for ([int]$n = 0; $n -lt 5; $n++) { [Array]::Copy([BitConverter]::GetBytes($words[$n]), 0, $about, 4 * $n, 4) }; [long]$first = $arena.Keep($about)
        [byte[]]$list_ = [byte[]]::new(48); [long[]]$all = [long[]]@($first, 20, ($arena.Seen[$in.Name] + $inAt), $inBytes, $arena.Seen[$out.Name], $outBytes); for ([int]$n = 0; $n -lt 6; $n++) { [BitConverter]::GetBytes($all[$n]).CopyTo($list_, 8 * $n) }; $this.List = $arena.Keep($list_)
    }
    # Once. The three times: as the host saw it, as the child's driver call took, and from the chip's first tick to its last
    [void] Run() {
        $this.Out.PutWord(44, 0); [long]$from = [Diagnostics.Stopwatch]::GetTimestamp(); [int]$rc = [Arena]::Int($this.Arena.Ask($this.Arena.Find('remote_handle64_invoke'), [long[]]@($this.Handle, 0x03020100, $this.List), $null, -1)); $this.Milliseconds = [Diagnostics.Stopwatch]::GetElapsedTime($from).TotalMilliseconds; $this.Child = 1000.0 * $this.Arena.LastTicks / $this.Arena.Rate
        [byte[]]$record = $this.Out.Read(0, 192); $this.Chip = ([BitConverter]::ToInt64($record, 8) - [BitConverter]::ToInt64($record, 0)) / 19200.0; [int]$done = [BitConverter]::ToInt32($record, 44); if ($rc -or $done -ne 1) { throw "$($this.Name): rc=$rc done=$done quit=$([BitConverter]::ToInt32($record, 176)) part=$([BitConverter]::ToInt32($record, 48))" }
    }
}
