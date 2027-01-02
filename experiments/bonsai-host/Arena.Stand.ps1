# In place of FastRPC's library, for a test on a computer (Test-BonsaiHost.ps1): arm64 functions of the same names. A call copies its input behind byte 16,384 of its output, adds 1 to the first number there, and says in the record that it is done.
# So what comes out in the end says whether every child ran once, in the right order, on the memory that was meant. PSC compiles it behind Arena.Program.ps1.
class ArenaStand {
    static [PscElfExport] Make([string]$name, [ArenaProgram]$p) { [PscElfExport]$e = [PscElfExport]::Create($name, $p.Code()); $e.Fixups = $p.Fixups.ToArray(); return $e }
    static [void] Return([ArenaProgram]$p) { $p.Set(0, 0); $p.Word([PscNativeEncoding]::A64BranchRegister('ret', 30)) }
    static [byte[]] Library() {
        [Collections.Generic.List[PscElfExport]]$all = [Collections.Generic.List[PscElfExport]]::new(); [ArenaProgram]$call = [ArenaProgram]::new()
        foreach ($name in [string[]]@('remote_session_control', 'remote_register_buf')) { [ArenaProgram]$p = [ArenaProgram]::new(); [ArenaStand]::Return($p); $all.Add([ArenaStand]::Make($name, $p)) }
        # the handle is a number, and a mapping's address on the chip is the lower half of the child's own
        [ArenaProgram]$open = [ArenaProgram]::new(); $open.Set(9, 77); $open.Word([PscNativeEncoding]::A64LoadStore('str64', 9, 1, 0)); [ArenaStand]::Return($open); $all.Add([ArenaStand]::Make('remote_handle64_open', $open))
        [ArenaProgram]$map = [ArenaProgram]::new(); $map.Word([PscNativeEncoding]::A64LoadStore('str64', 3, 5, 0)); [ArenaStand]::Return($map); $all.Add([ArenaStand]::Make('remote_mem_map', $map))
        # x2: the list: 16 the input, 24 its bytes, 32 the output. x19 the output, x20 the input, x21 its bytes
        $call.Word([PscNativeEncoding]::A64PairTransfer('stp-pre', 29, 30, 31, -48)); $call.Word([PscNativeEncoding]::A64PairTransfer('stp', 19, 20, 31, 16)); $call.Word([PscNativeEncoding]::A64LoadStore('ldr64', 19, 2, 32)); $call.Word([PscNativeEncoding]::A64LoadStore('ldr64', 20, 2, 16)); $call.Word([PscNativeEncoding]::A64LoadStore('ldr64', 2, 2, 24))
        $call.Word([PscNativeEncoding]::A64MovRegister(1, 20, $true)); $call.Set(9, 16384); $call.Word([PscNativeEncoding]::A64AddRegister(0, 19, 9)); $call.Call('memcpy'); $call.Set(9, 16384); $call.Word([PscNativeEncoding]::A64AddRegister(9, 19, 9)); $call.Word([PscNativeEncoding]::A64LoadStore('ldr32', 10, 9, 0)); $call.Plus(10, 10, 1); $call.Word([uint]0xB900012AL)
        $call.Set(9, 0); $call.Put(9, 0); $call.Set(9, 19200); $call.Put(9, 8); $call.Set(9, 1); $call.Word([uint]0xB9002E69L)
        $call.Word([PscNativeEncoding]::A64PairTransfer('ldp', 19, 20, 31, 16)); $call.Word([PscNativeEncoding]::A64PairTransfer('ldp-post', 29, 30, 31, 48)); [ArenaStand]::Return($call); $all.Add([ArenaStand]::Make('remote_handle64_invoke', $call))
        [PscElfImport[]]$imports_ = [PscElfImport[]]::new($call.Imports.Count); $call.Imports.Values.CopyTo($imports_, 0); return [PscElfCodeLibrary]::Link(64, 183, 0, 'libstand.so', [string[]]@('libc.so'), $all.ToArray(), $imports_, 0, 16384).Bytes
    }
}
