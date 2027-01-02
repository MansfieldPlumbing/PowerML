# The program that a child process of the host runs, in arm64, made with PSC's encoder and its ELF writer. It knows nothing of Bonsai: over the socket that stands on file number 900 it takes commands of 4,096 bytes, each the address of a function and its
# eight arguments, calls it, and answers what came back. So everything that can go wrong is decided in the host (Arena.ps1), and this never changes.
# A command: 0 the function, or 0 to end; 8 to 71 the arguments; from 128 on whatever the function is to read. With a command may come one file number.
# The answer, 32 bytes: what x0 held, the file number as it is called here or -1, and the counter before and after the call.
# The first thing it says, 32 bytes: where dlopen and dlsym stand, where its own 8,192 bytes stand, the counter's ticks a second. Of those bytes 1,024 to 4,095 are the host's, for what a function has to find or to write, and a command stands from 4,096 on.
class ArenaProgram {
    [Collections.Generic.List[uint]]$Words = [Collections.Generic.List[uint]]::new(); [Collections.Generic.List[PscElfFixup]]$Fixups = [Collections.Generic.List[PscElfFixup]]::new(); [Collections.Generic.Dictionary[string, PscElfImport]]$Imports = [Collections.Generic.Dictionary[string, PscElfImport]]::new()
    [PscElfExport]$State
    [void] Word([uint]$w) { $this.Words.Add($w) }
    [void] Set([int]$r, [int]$v) { $this.Word([PscNativeEncoding]::A64MovWide('movz', $r, $v, $true)) }
    [void] Plus([int]$d, [int]$s, [int]$v) { $this.Word([PscNativeEncoding]::A64AddImmediate($d, $s, $v)) }
    [void] Put([int]$r, [int]$at) { $this.Word([PscNativeEncoding]::A64LoadStore('str64', $r, 19, $at)) }
    [void] Get([int]$r, [int]$at) { $this.Word([PscNativeEncoding]::A64LoadStore('ldr64', $r, 19, $at)) }
    # the slot that holds an imported function's address
    [void] Slot([int]$r, [string]$name) {
        if (!$this.Imports.ContainsKey($name)) { $this.Imports.Add($name, [PscElfImport]::Create($name)) }; $this.Fixups.Add([PscElfFixup]::ToImport(4 * $this.Words.Count, [PscElfFixupKind]::A64PageLoad, $this.Imports[$name]))
        $this.Word([PscNativeEncoding]::A64Adr('adrp', $r, 0)); $this.Word([PscNativeEncoding]::A64LoadStore('ldr64', $r, $r, 0))
    }
    [void] Call([string]$name) { $this.Slot(16, $name); $this.Word([PscNativeEncoding]::A64BranchRegister('blr', 16)) }
    [void] Say([int]$bytes) { $this.Set(0, 900); $this.Plus(1, 19, 192); $this.Set(2, $bytes); $this.Call('write') }
    static [byte[]] Child() {
        [ArenaProgram]$p = [ArenaProgram]::new(); $p.State = [PscElfExport]::CreateWritable('places', [byte[]]::new(8192)); $p.State.Hidden = $true
        # x19 where its own bytes stand
        $p.Fixups.Add([PscElfFixup]::ToExport(0, [PscElfFixupKind]::A64PageAdd, $p.State)); $p.Word([PscNativeEncoding]::A64Adr('adrp', 19, 0)); $p.Plus(19, 19, 0)
        $p.Slot(9, 'dlopen'); $p.Put(9, 192); $p.Slot(9, 'dlsym'); $p.Put(9, 200); $p.Put(19, 208); $p.Word([uint]0xD53BE009L); $p.Put(9, 216); $p.Say(32)
        # a message: no name, one piece of 4,096 bytes, room for one file number, which is -1 if none comes
        [int]$again = $p.Words.Count; $p.Set(9, 0); foreach ($at in [int[]]@(0, 8, 48)) { $p.Put(9, $at) }; $p.Plus(9, 19, 64); $p.Put(9, 16); $p.Set(9, 1); $p.Put(9, 24); $p.Plus(9, 19, 128); $p.Put(9, 32); $p.Set(9, 24); $p.Put(9, 40)
        $p.Word([PscNativeEncoding]::A64MovWide('movn', 9, 0, $true)); $p.Put(9, 144); $p.Plus(9, 19, 2048); $p.Plus(9, 9, 2048); $p.Put(9, 64); $p.Set(9, 4096); $p.Put(9, 72); $p.Set(0, 900); $p.Plus(1, 19, 0); $p.Set(2, 0); $p.Call('recvmsg')
        # the host is gone (cmp w0, 0; b.le), or there is no function: the end
        $p.Word([PscNativeEncoding]::A64CompareImmediate(0, 0)); [int]$gone = $p.Words.Count; $p.Word(0); $p.Get(16, 4096); [int]$none = $p.Words.Count; $p.Word(0)
        for ([int]$r = 0; $r -lt 8; $r++) { $p.Get($r, 4104 + 8 * $r) }; $p.Word([uint]0xD53BE054L); $p.Word([PscNativeEncoding]::A64BranchRegister('blr', 16)); $p.Word([uint]0xD53BE055L); $p.Put(0, 192); $p.Put(20, 208); $p.Put(21, 216)
        $p.Word([PscNativeEncoding]::A64LoadStore('ldr32', 9, 19, 144)); $p.Put(9, 200); $p.Say(32); $p.Word([PscNativeEncoding]::A64Branch('b', 4L * ($again - $p.Words.Count), 0, $true))
        [int]$end = $p.Words.Count; $p.Words[$gone] = [uint](0x5400000DL -bor ((($end - $gone) -band 0x7FFFF) -shl 5)); $p.Words[$none] = [PscNativeEncoding]::A64Branch('cbz', 4L * ($end - $none), 16, $true); $p.Set(0, 0); $p.Call('exit')
        return $p.Made([string[]]@('libc.so', 'libdl.so'))
    }
    [byte[]] Code() { [uint[]]$all = $this.Words.ToArray(); [byte[]]$code = [byte[]]::new(4 * $all.Length); [Buffer]::BlockCopy($all, 0, $code, 0, $code.Length); return $code }
    [byte[]] Made([string[]]$needed) {
        [PscElfExport]$start = [PscElfExport]::Create('start', $this.Code()); $start.Entry = $true; $start.Fixups = $this.Fixups.ToArray(); [PscElfExport[]]$exports = [PscElfExport[]]@($start, $this.State); [PscElfImport[]]$imports_ = [PscElfImport[]]::new($this.Imports.Count); $this.Imports.Values.CopyTo($imports_, 0)
        return [PscElfCodeLibrary]::Link(64, 183, 0, 'arena', $needed, $exports, $imports_, 0, 16384).Bytes
    }
    # What the host itself asks the kernel for, by arm64 Linux's numbers and without a C runtime: each gives back what the kernel says, so -errno where it refuses
    static [byte[]] Calls() {
        [string[]]$names = [string[]]@('dup3', 'close', 'read', 'socketpair', 'sendmsg'); [int[]]$numbers = [int[]]@(24, 57, 63, 199, 211); [PscElfExport[]]$exports = [PscElfExport[]]::new($names.Length)
        for ([int]$n = 0; $n -lt $names.Length; $n++) { [uint[]]$words_ = [uint[]]@([PscNativeEncoding]::A64MovWide('movz', 8, $numbers[$n], $true), [uint]0xD4000001L, [PscNativeEncoding]::A64BranchRegister('ret', 30)); [byte[]]$code = [byte[]]::new(12); [Buffer]::BlockCopy($words_, 0, $code, 0, 12); $exports[$n] = [PscElfExport]::Create("ask_$($names[$n])", $code) }
        return [PscElfCodeLibrary]::Build(64, 183, 0, 'libarena-calls.so', $exports, 16384)
    }
}
