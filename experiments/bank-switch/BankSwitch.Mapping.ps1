#requires -Version 7.4
# Test-only split lifecycle over the canonical RPCMEM and FastRPC APIs.
function New-BankSwitchMappingApi {
    param([Parameter(Mandatory)][object]$Abi, [Parameter(Mandatory)][IntPtr]$Library)
    [pscustomobject]@{
        Allocate = & $Abi.BindExport $Library 'rpcmem_alloc' ([IntPtr]) ([type[]]@([int],[uint32],[int]))
        Free = & $Abi.BindExport $Library 'rpcmem_free' ([void]) ([type[]]@([IntPtr]))
        ToFd = & $Abi.BindExport $Library 'rpcmem_to_fd' ([int]) ([type[]]@([IntPtr]))
        Map = & $Abi.BindExport $Library 'remote_mem_map' ([int]) ([type[]]@([int],[int],[int],[uint64],[UIntPtr],([uint64]).MakeByRefType()))
        Unmap = & $Abi.BindExport $Library 'remote_mem_unmap' ([int]) ([type[]]@([int],[uint64],[UIntPtr]))
    }
}

function New-BankSwitchBacking {
    param([Parameter(Mandatory)][object]$Api, [Parameter(Mandatory)][int]$Bytes)
    if ($Bytes -le 0 -or ($Bytes % 4096) -ne 0) { throw 'Invalid backing size.' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $pointer = $Api.Allocate.Invoke(25,[uint32]0,$Bytes)
    if ($pointer -eq [IntPtr]::Zero) { throw 'rpcmem_alloc failed.' }
    $fd = $Api.ToFd.Invoke($pointer)
    if ($fd -lt 0) { $Api.Free.Invoke($pointer); throw 'rpcmem_to_fd failed.' }
    [pscustomobject]@{ Pointer=$pointer; Fd=$fd; Bytes=$Bytes; RemoteAddress=[uint64]0
        AllocationMs=$clock.Elapsed.TotalMilliseconds; Freed=$false }
}

function Mount-BankSwitchBacking {
    param([Parameter(Mandatory)][object]$Api, [Parameter(Mandatory)][object]$Backing)
    if ($Backing.Freed -or $Backing.RemoteAddress) { throw 'Backing is not available for mapping.' }
    $mapArguments = [object[]]@(3,$Backing.Fd,0,[uint64]$Backing.Pointer.ToInt64(),[UIntPtr]::new([uint64]$Backing.Bytes),[uint64]0)
    $rc = $Api.Map.DynamicInvoke($mapArguments)
    if ($rc -ne 0) { return [int]$rc }
    $Backing.RemoteAddress = [uint64]$mapArguments[5]
    if (!$Backing.RemoteAddress -or $Backing.RemoteAddress + $Backing.Bytes -gt [uint32]::MaxValue) {
        if ($Backing.RemoteAddress) {
            $rc = $Api.Unmap.Invoke(3,$Backing.RemoteAddress,[UIntPtr]::new([uint64]$Backing.Bytes))
            if ($rc -ne 0) { throw "Out-of-range map cleanup failed rc=$rc." }
        } else { throw 'DSP mapping returned a null address.' }
        $Backing.RemoteAddress = [uint64]0
        return -10001 # Local rejection of a returned address outside the 32-bit range.
    }
    return 0
}

function Dismount-BankSwitchBacking {
    param([Parameter(Mandatory)][object]$Api, [Parameter(Mandatory)][object]$Backing)
    if (!$Backing.RemoteAddress) { throw 'Backing is not mapped.' }
    $rc = $Api.Unmap.Invoke(3,$Backing.RemoteAddress,[UIntPtr]::new([uint64]$Backing.Bytes))
    if ($rc -eq 0) { $Backing.RemoteAddress = [uint64]0 }
    return [int]$rc
}

function Remove-BankSwitchBacking {
    param([Parameter(Mandatory)][object]$Api, [Parameter(Mandatory)][object]$Backing)
    if ($Backing.RemoteAddress -or $Backing.Freed) { throw 'Backing remains mapped or was already freed.' }
    $Api.Free.Invoke($Backing.Pointer)
    $Backing.Freed = $true
}
