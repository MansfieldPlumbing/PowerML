#requires -Version 7.4
# Test-host native imports. PSC compiles these declarations for the Android host.
class BonsaiGateFastRpc {
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='rpcmem_alloc')]
    static [IntPtr] Allocate([int]$heap,[uint32]$flags,[int]$size) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='rpcmem_free')]
    static [void] Free([IntPtr]$buffer) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='rpcmem_to_fd')]
    static [int] ToFd([IntPtr]$buffer) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='remote_register_buf')]
    static [void] Register([IntPtr]$buffer,[int]$size,[int]$fd) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='remote_session_control')]
    static [int] Control([uint32]$request,[IntPtr]$config,[uint32]$size) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='remote_handle_control')]
    static [int] ControlPath([uint32]$request,[IntPtr]$config,[uint32]$size) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='remote_handle64_open')]
    static [int] Open([IntPtr]$uri,[IntPtr]$handle) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='remote_handle64_close')]
    static [int] Close([uint64]$handle) { throw 'PSC native import required' }
    [System.Runtime.InteropServices.LibraryImport('libcdsprpc.so',EntryPoint='remote_handle64_invoke')]
    static [int] Invoke([uint64]$handle,[uint32]$scalars,[IntPtr]$arguments) { throw 'PSC native import required' }
}
