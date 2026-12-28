[CmdletBinding()]
param(
    [string] $Checkpoint,
    [string] $Prompt,
    [string] $NegativePrompt = '',
    [string] $TokenizerDir,
    [string] $OutputPath = 'output.png',
    [string] $InitImage,
    [string] $MaskImage,
    [string] $VaePath,
    [string] $TaesdEncoderPath,
    [string] $TaesdDecoderPath,
    [string] $LoraPath,
    [float]  $LoraScale = 1.0,
    [int]    $Steps = 6,
    [int]    $Seed = 42,
    [int]    $Width = 512,
    [int]    $Height = 512,
    [float]  $Strength = 1.0,
    [int]    $MaskBlur = 8,
    [int]    $ContextPadding = 32,
    [switch] $InpaintFullRes,
    [int]    $OutpaintLeft = 0,
    [int]    $OutpaintTop = 0,
    [int]    $OutpaintRight = 0,
    [int]    $OutpaintBottom = 0,
    [int]    $OutpaintOverlap = 32,
    [int]    $AdapterIndex = -1,
    [switch] $SelfTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ==============================================================================
# 1. Native Interop (PSC LibraryImport / UnmanagedCallConv + V340L Binder)
# ==============================================================================

class NativeInterop {
    [System.Runtime.InteropServices.LibraryImport('kernel32.dll', EntryPoint = 'GetCurrentThreadId')]
    static [uint] GetCurrentThreadId() { throw 'native' }

    [System.Runtime.InteropServices.LibraryImport('kernel32.dll', EntryPoint = 'CreateEventW', SetLastError = $true)]
    static [IntPtr] CreateEventW([IntPtr] $lpEventAttributes, [int] $bManualReset, [int] $bInitialState, [IntPtr] $lpName) { throw 'native' }

    [System.Runtime.InteropServices.LibraryImport('kernel32.dll', EntryPoint = 'WaitForSingleObject', SetLastError = $true)]
    static [uint] WaitForSingleObject([IntPtr] $hHandle, [uint] $dwMilliseconds) { throw 'native' }

    [System.Runtime.InteropServices.LibraryImport('kernel32.dll', EntryPoint = 'CloseHandle', SetLastError = $true)]
    static [int] CloseHandle([IntPtr] $hObject) { throw 'native' }

    [System.Runtime.InteropServices.LibraryImport('dxgi.dll', EntryPoint = 'CreateDXGIFactory1')]
    static [int] CreateDXGIFactory1([IntPtr] $riid, [IntPtr] $ppFactory) { throw 'native' }

    [System.Runtime.InteropServices.LibraryImport('d3d12.dll', EntryPoint = 'D3D12CreateDevice')]
    static [int] D3D12CreateDevice([IntPtr] $pAdapter, [int] $MinimumFeatureLevel, [IntPtr] $riid, [IntPtr] $ppDevice) { throw 'native' }

    [System.Runtime.InteropServices.LibraryImport('DirectML.dll', EntryPoint = 'DMLCreateDevice')]
    static [int] DMLCreateDevice([IntPtr] $d3d12Device, [uint] $flags, [IntPtr] $riid, [IntPtr] $ppDevice) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_P([IntPtr] $fn, [IntPtr] $a) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [uint] Call_U_P([IntPtr] $fn, [IntPtr] $a) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [ulong] Call_UL_P([IntPtr] $fn, [IntPtr] $a) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [void] Call_V_P([IntPtr] $fn, [IntPtr] $a) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [IntPtr] Call_P_PP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_PP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_UP([IntPtr] $fn, [IntPtr] $a, [uint] $b, [IntPtr] $c) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_PPP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [IntPtr] $c) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_PPPP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [IntPtr] $c, [IntPtr] $d) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_PUPP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [uint] $c, [IntPtr] $d, [IntPtr] $e) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_UPPP([IntPtr] $fn, [IntPtr] $a, [uint] $b, [IntPtr] $c, [IntPtr] $d, [IntPtr] $e) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_ULPP([IntPtr] $fn, [IntPtr] $a, [ulong] $b, [uint] $c, [IntPtr] $d, [IntPtr] $e) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_ULP([IntPtr] $fn, [IntPtr] $a, [ulong] $b, [IntPtr] $c) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_PUL([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [ulong] $c) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_UUPPPP([IntPtr] $fn, [IntPtr] $a, [uint] $b, [uint] $c, [IntPtr] $d, [IntPtr] $e, [IntPtr] $f, [IntPtr] $g) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_PUPPPP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [uint] $c, [IntPtr] $d, [int] $e, [IntPtr] $f, [IntPtr] $g, [IntPtr] $h) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [int] Call_I_UPP([IntPtr] $fn, [IntPtr] $a, [uint] $b, [IntPtr] $c, [IntPtr] $d) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [void] Call_V_PP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [void] Call_V_UP([IntPtr] $fn, [IntPtr] $a, [uint] $b, [IntPtr] $c) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [void] Call_V_PPP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [IntPtr] $c) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [void] Call_V_PPPP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [IntPtr] $c, [IntPtr] $d) { throw 'native' }

    [System.Runtime.InteropServices.UnmanagedCallConv(CallConvs = [Runtime.CompilerServices.CallConvStdcall])]
    static [void] Call_V_PUUP([IntPtr] $fn, [IntPtr] $a, [IntPtr] $b, [ulong] $c, [IntPtr] $d, [ulong] $e, [ulong] $f) { throw 'native' }
}

class NativeBinder {
    hidden [System.Reflection.Emit.ModuleBuilder] $Module
    hidden [System.Collections.Generic.Dictionary[string, Type]] $DelegateTypes = [System.Collections.Generic.Dictionary[string, Type]]::new()
    hidden [System.Collections.Generic.Dictionary[string, Delegate]] $Calls = [System.Collections.Generic.Dictionary[string, Delegate]]::new()
    hidden [System.Collections.Generic.Dictionary[string, IntPtr]] $Libraries = [System.Collections.Generic.Dictionary[string, IntPtr]]::new([StringComparer]::OrdinalIgnoreCase)
    [bool] $IsCompiled = $false

    NativeBinder() {
        $compiled = $false
        try {
            $null = [NativeInterop]::GetCurrentThreadId()
            $compiled = $true
        } catch {
            $compiled = $false
        }
        $this.IsCompiled = $compiled
        if (-not $compiled) {
            $asm = [System.Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly(
                [System.Reflection.AssemblyName]::new('SdNativeBinder.' + [Guid]::NewGuid().ToString('N')),
                [System.Reflection.Emit.AssemblyBuilderAccess]::Run)
            $this.Module = $asm.DefineDynamicModule('Native')
        }
    }

    [IntPtr] LoadLib([string] $name) {
        if (-not $this.Libraries.ContainsKey($name)) {
            $this.Libraries[$name] = [System.Runtime.InteropServices.NativeLibrary]::Load($name)
        }
        return $this.Libraries[$name]
    }

    [IntPtr] GetExport([string] $lib, [string] $name) {
        return [System.Runtime.InteropServices.NativeLibrary]::GetExport($this.LoadLib($lib), $name)
    }

    [Delegate] GetCall([IntPtr] $addr, [Type] $ret, [Type[]] $paramTypes) {
        if ($addr -eq [IntPtr]::Zero) { throw 'Null native address.' }
        $sb = [System.Text.StringBuilder]::new()
        $null = $sb.Append($ret.FullName).Append(':')
        for ($i = 0; $i -lt $paramTypes.Length; $i++) {
            if ($i -gt 0) { $null = $sb.Append(',') }
            $null = $sb.Append($paramTypes[$i].FullName)
        }
        $sig = $sb.ToString()
        if (-not $this.DelegateTypes.ContainsKey($sig)) {
            $tb = $this.Module.DefineType('Call_' + [Guid]::NewGuid().ToString('N'), 'Class,Public,Sealed', [MulticastDelegate])
            $ctor = $tb.DefineConstructor('Public,HideBySig,RTSpecialName', [System.Reflection.CallingConventions]::Standard, [Type[]]@([object], [IntPtr]))
            $ctor.SetImplementationFlags('Runtime,Managed')
            $inv = $tb.DefineMethod('Invoke', 'Public,HideBySig,NewSlot,Virtual', $ret, $paramTypes)
            $inv.SetImplementationFlags('Runtime,Managed')
            $attr = [System.Reflection.Emit.CustomAttributeBuilder]::new(
                [System.Runtime.InteropServices.UnmanagedFunctionPointerAttribute].GetConstructor([Type[]]@([System.Runtime.InteropServices.CallingConvention])),
                [object[]]@([System.Runtime.InteropServices.CallingConvention]::StdCall))
            $tb.SetCustomAttribute($attr)
            $this.DelegateTypes[$sig] = $tb.CreateType()
        }
        $key = $addr.ToInt64().ToString() + ':' + $sig
        if (-not $this.Calls.ContainsKey($key)) {
            $this.Calls[$key] = [System.Runtime.InteropServices.Marshal]::GetDelegateForFunctionPointer($addr, $this.DelegateTypes[$sig])
        }
        return $this.Calls[$key]
    }

    static [IntPtr] VtableSlot([IntPtr] $obj, [int] $slot) {
        if ($obj -eq [IntPtr]::Zero) { throw 'Null COM pointer.' }
        $vt = [System.Runtime.InteropServices.Marshal]::ReadIntPtr($obj)
        return [System.Runtime.InteropServices.Marshal]::ReadIntPtr($vt, $slot * [IntPtr]::Size)
    }

    [object] CallExport([string] $lib, [string] $name, [Type] $ret, [Type[]] $types, [object[]] $argv) {
        $d = $this.GetCall($this.GetExport($lib, $name), $ret, $types)
        return $d.DynamicInvoke($argv)
    }

    [object] CallCom([IntPtr] $obj, [int] $slot, [Type] $ret, [Type[]] $types, [object[]] $argv) {
        $fullTypes = [Type[]]::new(1 + $types.Length)
        $fullTypes[0] = [IntPtr]
        for ($i = 0; $i -lt $types.Length; $i++) { $fullTypes[$i + 1] = $types[$i] }
        $d = $this.GetCall([NativeBinder]::VtableSlot($obj, $slot), $ret, $fullTypes)
        $fullArgs = [object[]]::new(1 + $argv.Length)
        $fullArgs[0] = $obj
        for ($i = 0; $i -lt $argv.Length; $i++) { $fullArgs[$i + 1] = $argv[$i] }
        return $d.DynamicInvoke($fullArgs)
    }

    [int] CreateDXGIFactory1([IntPtr] $riid, [IntPtr] $ppFactory) {
        if ($this.IsCompiled) { return [NativeInterop]::CreateDXGIFactory1($riid, $ppFactory) }
        return [int]$this.CallExport('dxgi.dll', 'CreateDXGIFactory1', [int], [Type[]]@([IntPtr], [IntPtr]), [object[]]@($riid, $ppFactory))
    }

    [int] D3D12CreateDevice([IntPtr] $adapter, [int] $level, [IntPtr] $riid, [IntPtr] $ppDevice) {
        if ($this.IsCompiled) { return [NativeInterop]::D3D12CreateDevice($adapter, $level, $riid, $ppDevice) }
        return [int]$this.CallExport('d3d12.dll', 'D3D12CreateDevice', [int], [Type[]]@([IntPtr], [int], [IntPtr], [IntPtr]), [object[]]@($adapter, $level, $riid, $ppDevice))
    }

    [int] DMLCreateDevice([IntPtr] $d3d, [uint] $flags, [IntPtr] $riid, [IntPtr] $ppDevice) {
        if ($this.IsCompiled) { return [NativeInterop]::DMLCreateDevice($d3d, $flags, $riid, $ppDevice) }
        return [int]$this.CallExport('DirectML.dll', 'DMLCreateDevice', [int], [Type[]]@([IntPtr], [uint], [IntPtr], [IntPtr]), [object[]]@($d3d, $flags, $riid, $ppDevice))
    }

    [IntPtr] CreateEventW([IntPtr] $attr, [int] $manual, [int] $init, [IntPtr] $name) {
        if ($this.IsCompiled) { return [NativeInterop]::CreateEventW($attr, $manual, $init, $name) }
        return [IntPtr]$this.CallExport('kernel32.dll', 'CreateEventW', [IntPtr], [Type[]]@([IntPtr], [int], [int], [IntPtr]), [object[]]@($attr, $manual, $init, $name))
    }

    [uint] WaitForSingleObject([IntPtr] $h, [uint] $ms) {
        if ($this.IsCompiled) { return [NativeInterop]::WaitForSingleObject($h, $ms) }
        return [uint]$this.CallExport('kernel32.dll', 'WaitForSingleObject', [uint], [Type[]]@([IntPtr], [uint]), [object[]]@($h, $ms))
    }

    [int] CloseHandle([IntPtr] $h) {
        if ($this.IsCompiled) { return [NativeInterop]::CloseHandle($h) }
        return [int]$this.CallExport('kernel32.dll', 'CloseHandle', [int], [Type[]]@([IntPtr]), [object[]]@($h))
    }

    [uint] ReleaseCom([IntPtr] $obj) {
        if ($obj -eq [IntPtr]::Zero) { return 0 }
        if ($this.IsCompiled) { return [NativeInterop]::Call_U_P([NativeBinder]::VtableSlot($obj, 2), $obj) }
        return [uint]$this.CallCom($obj, 2, [uint], [Type[]]@(), [object[]]@())
    }

    [void] Dispose() {
        foreach ($lib in $this.Libraries.Values) {
            if ($lib -ne [IntPtr]::Zero) { [System.Runtime.InteropServices.NativeLibrary]::Free($lib) }
        }
        $this.Libraries.Clear()
        $this.Calls.Clear()
        $this.DelegateTypes.Clear()
    }
}

class NativeArena {
    [System.Collections.Generic.List[IntPtr]] $Blocks = [System.Collections.Generic.List[IntPtr]]::new()

    [IntPtr] Alloc([int] $bytes) {
        $sz = [Math]::Max(1, $bytes)
        $p = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($sz)
        [System.Runtime.InteropServices.Marshal]::Copy([byte[]]::new($sz), 0, $p, $sz)
        $this.Blocks.Add($p)
        return $p
    }

    [IntPtr] Guid([string] $g) {
        $p = $this.Alloc(16)
        [System.Runtime.InteropServices.Marshal]::Copy(([Guid]$g).ToByteArray(), 0, $p, 16)
        return $p
    }

    [IntPtr] UInt32Array([uint[]] $vals) {
        $p = $this.Alloc($vals.Length * 4)
        for ($i = 0; $i -lt $vals.Length; $i++) { [NativeArena]::W32($p, $i * 4, $vals[$i]) }
        return $p
    }

    static [void] W32([IntPtr] $p, [int] $off, [uint] $v) {
        [System.Runtime.InteropServices.Marshal]::WriteInt32($p, $off, [BitConverter]::ToInt32([BitConverter]::GetBytes($v), 0))
    }

    static [void] WI32([IntPtr] $p, [int] $off, [int] $v) {
        [System.Runtime.InteropServices.Marshal]::WriteInt32($p, $off, $v)
    }

    static [void] W64([IntPtr] $p, [int] $off, [ulong] $v) {
        [System.Runtime.InteropServices.Marshal]::WriteInt64($p, $off, [BitConverter]::ToInt64([BitConverter]::GetBytes($v), 0))
    }

    static [void] WP([IntPtr] $p, [int] $off, [IntPtr] $v) {
        [System.Runtime.InteropServices.Marshal]::WriteIntPtr($p, $off, $v)
    }

    static [void] WF32([IntPtr] $p, [int] $off, [float] $v) {
        [System.Runtime.InteropServices.Marshal]::WriteInt32($p, $off, [BitConverter]::ToInt32([BitConverter]::GetBytes($v), 0))
    }

    static [uint] R32([IntPtr] $p, [int] $off) {
        return [BitConverter]::ToUInt32([BitConverter]::GetBytes([System.Runtime.InteropServices.Marshal]::ReadInt32($p, $off)), 0)
    }

    static [ulong] R64([IntPtr] $p, [int] $off) {
        return [BitConverter]::ToUInt64([BitConverter]::GetBytes([System.Runtime.InteropServices.Marshal]::ReadInt64($p, $off)), 0)
    }

    static [IntPtr] RP([IntPtr] $p, [int] $off) {
        return [System.Runtime.InteropServices.Marshal]::ReadIntPtr($p, $off)
    }

    static [string] HResultHex([int] $hr) {
        return '0x{0:X8}' -f [BitConverter]::ToUInt32([BitConverter]::GetBytes($hr), 0)
    }

    static [void] CheckHr([int] $hr, [string] $op) {
        if ($hr -lt 0) { throw "$op failed: $([NativeArena]::HResultHex($hr))" }
    }

    static [ulong] Align4([ulong] $v) {
        return [ulong]($v + ((4 - ($v % 4)) % 4))
    }

    static [ulong] Align256([ulong] $v) {
        return [ulong]($v + ((256 - ($v % 256)) % 256))
    }

    [void] Dispose() {
        for ($i = $this.Blocks.Count - 1; $i -ge 0; $i--) {
            $p = $this.Blocks[$i]
            if ($p -ne [IntPtr]::Zero) { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($p) }
        }
        $this.Blocks.Clear()
    }
}

# ==============================================================================
# 2. D3D12 / DirectML Execution Context (V340L + Subsystem Resource Semantics)
# ==============================================================================

class GpuAdapterInfo {
    [int]    $Index
    [string] $Name
    [uint]   $VendorId
    [uint]   $DeviceId
    [ulong]  $DedicatedVramBytes
    [uint]   $Flags
}

class D3D12Context {
    [NativeBinder] $Binder
    [NativeArena]  $Arena
    [GpuAdapterInfo] $AdapterInfo
    [IntPtr] $Factory = [IntPtr]::Zero
    [IntPtr] $Adapter = [IntPtr]::Zero
    [IntPtr] $D3DDevice = [IntPtr]::Zero
    [IntPtr] $DmlDevice1 = [IntPtr]::Zero
    [IntPtr] $Queue = [IntPtr]::Zero
    [IntPtr] $Allocator = [IntPtr]::Zero
    [IntPtr] $CommandList = [IntPtr]::Zero
    [IntPtr] $Recorder = [IntPtr]::Zero
    [IntPtr] $Fence = [IntPtr]::Zero
    [IntPtr] $FenceEvent = [IntPtr]::Zero
    [ulong]  $FenceValue = 0
    [bool]   $BatchRecording = $false
    [System.Collections.Generic.List[IntPtr]] $BatchGarbage = [System.Collections.Generic.List[IntPtr]]::new()

    hidden [IntPtr] $IidResource
    hidden [IntPtr] $IidHeap
    hidden [IntPtr] $IidDmlOp
    hidden [IntPtr] $IidCompiled
    hidden [IntPtr] $IidInitializer
    hidden [IntPtr] $IidBindingTable

    D3D12Context([int] $adapterIndex) {
        $this.Binder = [NativeBinder]::new()
        $this.Arena = [NativeArena]::new()
        $this.IidResource = $this.Arena.Guid('696442be-a72e-4059-bc79-5b5c98040fad')
        $this.IidHeap = $this.Arena.Guid('8efb471d-616c-4f49-90f7-127bb763fa51')
        $this.IidDmlOp = $this.Arena.Guid('26caae7a-3081-4633-9581-226fbe57695d')
        $this.IidCompiled = $this.Arena.Guid('6b15e56a-bf5c-4902-92d8-da3a650afea4')
        $this.IidInitializer = $this.Arena.Guid('427c1113-435c-469c-8676-4d5dd072f813')
        $this.IidBindingTable = $this.Arena.Guid('29c687dc-de74-4e3b-ab00-1168f2fc3cfc')
        $this.InitDevice($adapterIndex)
    }

    [void] InitDevice([int] $requestedAdapter) {
        $iidFac = $this.Arena.Guid('770aae78-f26f-4dba-a829-253c83d1b387')
        $iidDev = $this.Arena.Guid('189819f1-1db6-4b57-be54-1821339b85f7')
        $iidDml1 = $this.Arena.Guid('a0884f9a-d2be-4355-aa5d-5901281ad1d2')
        $iidQueue = $this.Arena.Guid('0ec870a6-5d7e-4c22-8cfc-5baae07616ed')
        $iidAlloc = $this.Arena.Guid('6102dee4-af59-4b09-b999-b44d73f09b24')
        $iidList = $this.Arena.Guid('5b160d0f-ac1b-4185-8ba8-b3ae42a5a455')
        $iidFence = $this.Arena.Guid('0a753dcf-c4d8-4b91-adf6-be5a60d95a76')
        $iidRec = $this.Arena.Guid('e6857a76-2e3e-4fdd-bff4-5d2ba10fb453')

        $outPtr = $this.Arena.Alloc(8)
        [NativeArena]::CheckHr($this.Binder.CreateDXGIFactory1($iidFac, $outPtr), 'CreateDXGIFactory1')
        $this.Factory = [NativeArena]::RP($outPtr, 0)

        $bestAdapter = [IntPtr]::Zero
        $bestD3D = [IntPtr]::Zero
        $bestInfo = $null
        $idx = 0
        $descBuf = $this.Arena.Alloc(312)

        while ($true) {
            $adOut = $this.Arena.Alloc(8)
            $hr = if ($this.Binder.IsCompiled) {
                [NativeInterop]::Call_I_UP([NativeBinder]::VtableSlot($this.Factory, 12), $this.Factory, [uint]$idx, $adOut)
            } else {
                [int]$this.Binder.CallCom($this.Factory, 12, [int], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]$idx, $adOut))
            }
            if ([BitConverter]::ToUInt32([BitConverter]::GetBytes($hr), 0) -eq 0x887A0002L) { break }
            [NativeArena]::CheckHr($hr, "IDXGIFactory1::EnumAdapters1($idx)")
            $ad = [NativeArena]::RP($adOut, 0)

            $hrDesc = if ($this.Binder.IsCompiled) {
                [NativeInterop]::Call_I_PP([NativeBinder]::VtableSlot($ad, 10), $ad, $descBuf)
            } else {
                [int]$this.Binder.CallCom($ad, 10, [int], [Type[]]@([IntPtr]), [object[]]@($descBuf))
            }
            [NativeArena]::CheckHr($hrDesc, "IDXGIAdapter1::GetDesc1($idx)")

            $info = [GpuAdapterInfo]::new()
            $info.Index = $idx
            $info.Name = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($descBuf, 128).TrimEnd([char]0)
            $info.VendorId = [NativeArena]::R32($descBuf, 256)
            $info.DeviceId = [NativeArena]::R32($descBuf, 260)
            $info.DedicatedVramBytes = [NativeArena]::R64($descBuf, 272)
            $info.Flags = [NativeArena]::R32($descBuf, 304)

            $isSoftware = ($info.Flags -band 2) -ne 0
            $matchesRequest = ($requestedAdapter -ge 0 -and $idx -eq $requestedAdapter)
            $eligible = if ($requestedAdapter -ge 0) { $matchesRequest } else { -not $isSoftware }

            if ($eligible) {
                $d3dOut = $this.Arena.Alloc(8)
                $d3dHr = $this.Binder.D3D12CreateDevice($ad, 0xB000, $iidDev, $d3dOut)
                if ($d3dHr -ge 0) {
                    $candD3D = [NativeArena]::RP($d3dOut, 0)
                    $pick = $false
                    if ($requestedAdapter -ge 0) {
                        $pick = $true
                    } elseif ($null -eq $bestInfo) {
                        $pick = $true
                    } elseif ($info.DedicatedVramBytes -gt $bestInfo.DedicatedVramBytes) {
                        $pick = $true
                    } elseif ($info.DedicatedVramBytes -eq $bestInfo.DedicatedVramBytes -and $info.VendorId -eq 0x1002 -and $bestInfo.VendorId -ne 0x1002) {
                        $pick = $true
                    }

                    if ($pick) {
                        if ($bestD3D -ne [IntPtr]::Zero) { $null = $this.Binder.ReleaseCom($bestD3D) }
                        if ($bestAdapter -ne [IntPtr]::Zero) { $null = $this.Binder.ReleaseCom($bestAdapter) }
                        $bestAdapter = $ad
                        $bestD3D = $candD3D
                        $bestInfo = $info
                        if ($requestedAdapter -ge 0) { break }
                        $idx++
                        continue
                    } else {
                        $null = $this.Binder.ReleaseCom($candD3D)
                    }
                } elseif ($requestedAdapter -ge 0) {
                    $null = $this.Binder.ReleaseCom($ad)
                    [NativeArena]::CheckHr($d3dHr, "D3D12CreateDevice(adapter $requestedAdapter)")
                }
            }
            $null = $this.Binder.ReleaseCom($ad)
            $idx++
        }

        if ($bestD3D -eq [IntPtr]::Zero) {
            if ($requestedAdapter -ge 0) { throw "Requested DXGI adapter index $requestedAdapter was not found or could not create D3D12 device." }
            throw 'No hardware D3D12 adapter found.'
        }

        $this.Adapter = $bestAdapter
        $this.D3DDevice = $bestD3D
        $this.AdapterInfo = $bestInfo

        $dmlOut = $this.Arena.Alloc(8)
        [NativeArena]::CheckHr($this.Binder.DMLCreateDevice($this.D3DDevice, [uint]0, $iidDml1, $dmlOut), 'DMLCreateDevice(IDMLDevice1)')
        $this.DmlDevice1 = [NativeArena]::RP($dmlOut, 0)

        $qDesc = $this.Arena.Alloc(16)
        $qOut = $this.Arena.Alloc(8)
        $qHr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_PPPP([NativeBinder]::VtableSlot($this.D3DDevice, 8), $this.D3DDevice, $qDesc, $iidQueue, $qOut)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 8, [int], [Type[]]@([IntPtr], [IntPtr], [IntPtr]), [object[]]@($qDesc, $iidQueue, $qOut))
        }
        [NativeArena]::CheckHr($qHr, 'ID3D12Device::CreateCommandQueue')
        $this.Queue = [NativeArena]::RP($qOut, 0)

        $aOut = $this.Arena.Alloc(8)
        $aHr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_UPP([NativeBinder]::VtableSlot($this.D3DDevice, 9), $this.D3DDevice, [uint]0, $iidAlloc, $aOut)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 9, [int], [Type[]]@([uint], [IntPtr], [IntPtr]), [object[]]@([uint]0, $iidAlloc, $aOut))
        }
        [NativeArena]::CheckHr($aHr, 'ID3D12Device::CreateCommandAllocator')
        $this.Allocator = [NativeArena]::RP($aOut, 0)

        $lOut = $this.Arena.Alloc(8)
        $lHr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_UUPPPP([NativeBinder]::VtableSlot($this.D3DDevice, 12), $this.D3DDevice, [uint]0, [uint]0, $this.Allocator, [IntPtr]::Zero, $iidList, $lOut)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 12, [int], [Type[]]@([uint], [uint], [IntPtr], [IntPtr], [IntPtr], [IntPtr]), [object[]]@([uint]0, [uint]0, $this.Allocator, [IntPtr]::Zero, $iidList, $lOut))
        }
        [NativeArena]::CheckHr($lHr, 'ID3D12Device::CreateCommandList')
        $this.CommandList = [NativeArena]::RP($lOut, 0)
        $this.CloseCommandList()

        $rOut = $this.Arena.Alloc(8)
        $rHr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_PPP([NativeBinder]::VtableSlot($this.DmlDevice1, 11), $this.DmlDevice1, $iidRec, $rOut)
        } else {
            [int]$this.Binder.CallCom($this.DmlDevice1, 11, [int], [Type[]]@([IntPtr], [IntPtr]), [object[]]@($iidRec, $rOut))
        }
        [NativeArena]::CheckHr($rHr, 'IDMLDevice::CreateCommandRecorder')
        $this.Recorder = [NativeArena]::RP($rOut, 0)

        $fOut = $this.Arena.Alloc(8)
        $fHr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_ULPP([NativeBinder]::VtableSlot($this.D3DDevice, 36), $this.D3DDevice, [ulong]0, [uint]0, $iidFence, $fOut)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 36, [int], [Type[]]@([ulong], [uint], [IntPtr], [IntPtr]), [object[]]@([ulong]0, [uint]0, $iidFence, $fOut))
        }
        [NativeArena]::CheckHr($fHr, 'ID3D12Device::CreateFence')
        $this.Fence = [NativeArena]::RP($fOut, 0)

        $this.FenceEvent = $this.Binder.CreateEventW([IntPtr]::Zero, 0, 0, [IntPtr]::Zero)
        if ($this.FenceEvent -eq [IntPtr]::Zero) { throw 'CreateEventW failed.' }
    }

    [IntPtr] CreateBuffer([ulong] $bytes, [uint] $heapType, [uint] $flags, [uint] $initialState) {
        $sz = [NativeArena]::Align256([Math]::Max([ulong]256, $bytes))
        $hp = $this.Arena.Alloc(24)
        [NativeArena]::W32($hp, 0, $heapType)
        [NativeArena]::W32($hp, 12, 1)
        [NativeArena]::W32($hp, 16, 1)

        $rd = $this.Arena.Alloc(56)
        [NativeArena]::W32($rd, 0, 1)   # D3D12_RESOURCE_DIMENSION_BUFFER
        [NativeArena]::W64($rd, 8, 0)   # Alignment
        [NativeArena]::W64($rd, 16, $sz)
        [NativeArena]::W32($rd, 24, 1)  # Height
        [NativeArena]::W32($rd, 28, 0x00010001) # DepthOrArraySize=1, MipLevels=1
        [NativeArena]::W32($rd, 32, 0)  # Format UNKNOWN
        [NativeArena]::W32($rd, 36, 1)  # SampleDesc.Count=1
        [NativeArena]::W32($rd, 40, 0)  # SampleDesc.Quality=0
        [NativeArena]::W32($rd, 44, 1)  # D3D12_TEXTURE_LAYOUT_ROW_MAJOR
        [NativeArena]::W32($rd, 48, $flags)

        $out = $this.Arena.Alloc(8)
        $hr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_PUPPPP([NativeBinder]::VtableSlot($this.D3DDevice, 27), $this.D3DDevice, $hp, [uint]0, $rd, [int]$initialState, [IntPtr]::Zero, $this.IidResource, $out)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 27, [int], [Type[]]@([IntPtr], [uint], [IntPtr], [int], [IntPtr], [IntPtr], [IntPtr]), [object[]]@($hp, [uint]0, $rd, [int]$initialState, [IntPtr]::Zero, $this.IidResource, $out))
        }
        [NativeArena]::CheckHr($hr, 'ID3D12Device::CreateCommittedResource')
        return [NativeArena]::RP($out, 0)
    }

    [IntPtr] CreateDefaultVramBuffer([ulong] $bytes) {
        return $this.CreateBuffer($bytes, [uint]1, [uint]4, [uint]0x8)
    }

    [IntPtr] CreateDescriptorHeap([uint] $count) {
        $hd = $this.Arena.Alloc(16)
        [NativeArena]::W32($hd, 0, 0) # CBV_SRV_UAV
        [NativeArena]::W32($hd, 4, [Math]::Max([uint]1, $count))
        [NativeArena]::W32($hd, 8, 1) # SHADER_VISIBLE
        $out = $this.Arena.Alloc(8)
        $hr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_PPPP([NativeBinder]::VtableSlot($this.D3DDevice, 14), $this.D3DDevice, $hd, $this.IidHeap, $out)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 14, [int], [Type[]]@([IntPtr], [IntPtr], [IntPtr]), [object[]]@($hd, $this.IidHeap, $out))
        }
        [NativeArena]::CheckHr($hr, 'ID3D12Device::CreateDescriptorHeap')
        return [NativeArena]::RP($out, 0)
    }

    [ulong] GetDescriptorCpuStart([IntPtr] $heap) {
        $blk = $this.Arena.Alloc(8)
        if ($this.Binder.IsCompiled) {
            $null = [NativeInterop]::Call_P_PP([NativeBinder]::VtableSlot($heap, 9), $heap, $blk)
        } else {
            $null = $this.Binder.CallCom($heap, 9, [IntPtr], [Type[]]@([IntPtr]), [object[]]@($blk))
        }
        return [NativeArena]::R64($blk, 0)
    }

    [ulong] GetDescriptorGpuStart([IntPtr] $heap) {
        $blk = $this.Arena.Alloc(8)
        if ($this.Binder.IsCompiled) {
            $null = [NativeInterop]::Call_P_PP([NativeBinder]::VtableSlot($heap, 10), $heap, $blk)
        } else {
            $null = $this.Binder.CallCom($heap, 10, [IntPtr], [Type[]]@([IntPtr]), [object[]]@($blk))
        }
        return [NativeArena]::R64($blk, 0)
    }

    [void] WriteUploadBuffer([IntPtr] $res, [byte[]] $bytes) {
        $mappedOut = $this.Arena.Alloc(8)
        $hr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_UPP([NativeBinder]::VtableSlot($res, 8), $res, [uint]0, [IntPtr]::Zero, $mappedOut)
        } else {
            [int]$this.Binder.CallCom($res, 8, [int], [Type[]]@([uint], [IntPtr], [IntPtr]), [object[]]@([uint]0, [IntPtr]::Zero, $mappedOut))
        }
        [NativeArena]::CheckHr($hr, 'ID3D12Resource::Map(upload)')
        $ptr = [NativeArena]::RP($mappedOut, 0)
        [System.Runtime.InteropServices.Marshal]::Copy($bytes, 0, $ptr, $bytes.Length)
        $range = $this.Arena.Alloc(16)
        [NativeArena]::W64($range, 0, 0)
        [NativeArena]::W64($range, 8, [ulong]$bytes.Length)
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($res, 9), $res, [uint]0, $range)
        } else {
            $null = $this.Binder.CallCom($res, 9, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]0, $range))
        }
    }

    [void] ReadReadbackBuffer([IntPtr] $res, [byte[]] $dst) {
        $range = $this.Arena.Alloc(16)
        [NativeArena]::W64($range, 0, 0)
        [NativeArena]::W64($range, 8, [ulong]$dst.Length)
        $mappedOut = $this.Arena.Alloc(8)
        $hr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_UPP([NativeBinder]::VtableSlot($res, 8), $res, [uint]0, $range, $mappedOut)
        } else {
            [int]$this.Binder.CallCom($res, 8, [int], [Type[]]@([uint], [IntPtr], [IntPtr]), [object[]]@([uint]0, $range, $mappedOut))
        }
        [NativeArena]::CheckHr($hr, 'ID3D12Resource::Map(readback)')
        $ptr = [NativeArena]::RP($mappedOut, 0)
        [System.Runtime.InteropServices.Marshal]::Copy($ptr, $dst, 0, $dst.Length)
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($res, 9), $res, [uint]0, [IntPtr]::Zero)
        } else {
            $null = $this.Binder.CallCom($res, 9, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]0, [IntPtr]::Zero))
        }
    }

    [void] ResetCommandList() {
        $hrA = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_P([NativeBinder]::VtableSlot($this.Allocator, 8), $this.Allocator)
        } else {
            [int]$this.Binder.CallCom($this.Allocator, 8, [int], [Type[]]@(), [object[]]@())
        }
        [NativeArena]::CheckHr($hrA, 'ID3D12CommandAllocator::Reset')
        $hrL = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_PPP([NativeBinder]::VtableSlot($this.CommandList, 10), $this.CommandList, $this.Allocator, [IntPtr]::Zero)
        } else {
            [int]$this.Binder.CallCom($this.CommandList, 10, [int], [Type[]]@([IntPtr], [IntPtr]), [object[]]@($this.Allocator, [IntPtr]::Zero))
        }
        [NativeArena]::CheckHr($hrL, 'ID3D12GraphicsCommandList::Reset')
    }

    [void] CloseCommandList() {
        $hr = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_P([NativeBinder]::VtableSlot($this.CommandList, 9), $this.CommandList)
        } else {
            [int]$this.Binder.CallCom($this.CommandList, 9, [int], [Type[]]@(), [object[]]@())
        }
        [NativeArena]::CheckHr($hr, 'ID3D12GraphicsCommandList::Close')
    }

    [void] TransitionBarrier([IntPtr] $res, [uint] $before, [uint] $after) {
        if ($before -eq $after) { return }
        $b = $this.Arena.Alloc(32)
        [NativeArena]::W32($b, 0, 0) # TRANSITION
        [NativeArena]::W32($b, 4, 0)
        [NativeArena]::WP($b, 8, $res)
        [NativeArena]::W32($b, 16, [uint]::MaxValue)
        [NativeArena]::W32($b, 20, $before)
        [NativeArena]::W32($b, 24, $after)
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($this.CommandList, 26), $this.CommandList, [uint]1, $b)
        } else {
            $null = $this.Binder.CallCom($this.CommandList, 26, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]1, $b))
        }
    }

    [void] UavBarrier([IntPtr] $res) {
        $b = $this.Arena.Alloc(32)
        [NativeArena]::W32($b, 0, 2) # D3D12_RESOURCE_BARRIER_TYPE_UAV
        [NativeArena]::W32($b, 4, 0)
        [NativeArena]::WP($b, 8, $res)
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($this.CommandList, 26), $this.CommandList, [uint]1, $b)
        } else {
            $null = $this.Binder.CallCom($this.CommandList, 26, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]1, $b))
        }
    }

    [void] CopyBufferRegion([IntPtr] $dst, [ulong] $dstOff, [IntPtr] $src, [ulong] $srcOff, [ulong] $bytes) {
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_PUUP([NativeBinder]::VtableSlot($this.CommandList, 15), $this.CommandList, $dst, $dstOff, $src, $srcOff, $bytes)
        } else {
            $null = $this.Binder.CallCom($this.CommandList, 15, [void], [Type[]]@([IntPtr], [ulong], [IntPtr], [ulong], [ulong]), [object[]]@($dst, $dstOff, $src, $srcOff, $bytes))
        }
    }

    [void] SetDescriptorHeaps([IntPtr] $heap) {
        $arr = $this.Arena.Alloc(8)
        [NativeArena]::WP($arr, 0, $heap)
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($this.CommandList, 28), $this.CommandList, [uint]1, $arr)
        } else {
            $null = $this.Binder.CallCom($this.CommandList, 28, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]1, $arr))
        }
    }

    [void] RecordDispatch([IntPtr] $dispatchable, [IntPtr] $bindingTable) {
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_PPPP([NativeBinder]::VtableSlot($this.Recorder, 8), $this.Recorder, $this.CommandList, $dispatchable, $bindingTable)
        } else {
            $null = $this.Binder.CallCom($this.Recorder, 8, [void], [Type[]]@([IntPtr], [IntPtr], [IntPtr]), [object[]]@($this.CommandList, $dispatchable, $bindingTable))
        }
    }

    [void] ExecuteAndWait() {
        $this.CloseCommandList()
        $lists = $this.Arena.Alloc(8)
        [NativeArena]::WP($lists, 0, $this.CommandList)
        if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($this.Queue, 10), $this.Queue, [uint]1, $lists)
        } else {
            $null = $this.Binder.CallCom($this.Queue, 10, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]1, $lists))
        }
        $target = ++$this.FenceValue
        $hrSig = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_I_PUL([NativeBinder]::VtableSlot($this.Queue, 14), $this.Queue, $this.Fence, $target)
        } else {
            [int]$this.Binder.CallCom($this.Queue, 14, [int], [Type[]]@([IntPtr], [ulong]), [object[]]@($this.Fence, $target))
        }
        [NativeArena]::CheckHr($hrSig, 'ID3D12CommandQueue::Signal')

        $completed = if ($this.Binder.IsCompiled) {
            [NativeInterop]::Call_UL_P([NativeBinder]::VtableSlot($this.Fence, 8), $this.Fence)
        } else {
            [ulong]$this.Binder.CallCom($this.Fence, 8, [ulong], [Type[]]@(), [object[]]@())
        }
        if ($completed -lt $target) {
            $hrEv = if ($this.Binder.IsCompiled) {
                [NativeInterop]::Call_I_ULP([NativeBinder]::VtableSlot($this.Fence, 9), $this.Fence, $target, $this.FenceEvent)
            } else {
                [int]$this.Binder.CallCom($this.Fence, 9, [int], [Type[]]@([ulong], [IntPtr]), [object[]]@($target, $this.FenceEvent))
            }
            [NativeArena]::CheckHr($hrEv, 'ID3D12Fence::SetEventOnCompletion')
            $w = $this.Binder.WaitForSingleObject($this.FenceEvent, [uint]::MaxValue)
            if ($w -ne 0) { throw "WaitForSingleObject failed: $w" }
        }
    }

    [void] BeginBatch() {
        if ($this.BatchRecording) { return }
        $this.ResetCommandList()
        $this.BatchRecording = $true
    }

    [void] FlushBatch() {
        if (-not $this.BatchRecording) { return }
        $this.ExecuteAndWait()
        foreach ($res in $this.BatchGarbage) {
            if ($res -ne [IntPtr]::Zero) { $null = $this.Binder.ReleaseCom($res) }
        }
        $this.BatchGarbage.Clear()
        $this.BatchRecording = $false
    }

    [void] UploadToVram([IntPtr] $defaultBuf, [ulong] $dstOffset, [byte[]] $bytes) {
        if ($defaultBuf -eq [IntPtr]::Zero -or $bytes.Length -eq 0) { return }
        $up = $this.CreateBuffer([ulong]$bytes.Length, [uint]2, [uint]0, [uint]0xAC3)
        $this.WriteUploadBuffer($up, $bytes)
        if ($this.BatchRecording) {
            $this.TransitionBarrier($defaultBuf, [uint]0x8, [uint]0x400)
            $this.CopyBufferRegion($defaultBuf, $dstOffset, $up, [ulong]0, [ulong]$bytes.Length)
            $this.TransitionBarrier($defaultBuf, [uint]0x400, [uint]0x8)
            $this.BatchGarbage.Add($up)
        } else {
            $this.ResetCommandList()
            $this.TransitionBarrier($defaultBuf, [uint]0x8, [uint]0x400)
            $this.CopyBufferRegion($defaultBuf, $dstOffset, $up, [ulong]0, [ulong]$bytes.Length)
            $this.TransitionBarrier($defaultBuf, [uint]0x400, [uint]0x8)
            $this.ExecuteAndWait()
            $null = $this.Binder.ReleaseCom($up)
        }
    }

    [IntPtr] UploadResident([byte[]] $bytes) {
        $buf = $this.CreateDefaultVramBuffer([ulong]$bytes.Length)
        $this.UploadToVram($buf, [ulong]0, $bytes)
        return $buf
    }

    [byte[]] DownloadFromVram([IntPtr] $defaultBuf, [ulong] $srcOffset, [ulong] $bytes) {
        $this.FlushBatch()
        $rb = $this.CreateBuffer($bytes, [uint]3, [uint]0, [uint]0x400)
        $this.ResetCommandList()
        $this.TransitionBarrier($defaultBuf, [uint]0x8, [uint]0x800)
        $this.CopyBufferRegion($rb, [ulong]0, $defaultBuf, $srcOffset, $bytes)
        $this.TransitionBarrier($defaultBuf, [uint]0x800, [uint]0x8)
        $this.ExecuteAndWait()
        $out = [byte[]]::new([int]$bytes)
        $this.ReadReadbackBuffer($rb, $out)
        $null = $this.Binder.ReleaseCom($rb)
        return $out
    }

    [void] Dispose() {
        $this.FlushBatch()
        if ($this.FenceEvent -ne [IntPtr]::Zero) {
            $null = $this.Binder.CloseHandle($this.FenceEvent)
            $this.FenceEvent = [IntPtr]::Zero
        }
        $ptrs = @($this.Fence, $this.Recorder, $this.CommandList, $this.Allocator, $this.Queue, $this.DmlDevice1, $this.D3DDevice, $this.Adapter, $this.Factory)
        foreach ($p in $ptrs) {
            if ($p -ne [IntPtr]::Zero) { $null = $this.Binder.ReleaseCom($p) }
        }
        $this.Arena.Dispose()
        $this.Binder.Dispose()
    }
}

# ==============================================================================
# 3. DirectML Graph Builder & Compiled Executable
# ==============================================================================

class DmlTensorSpec {
    [uint]   $DataType    # 1=F32, 2=F16, 3=U32, 6=I32
    [uint]   $Flags       # 0=NONE, 1=OWNED_BY_DML
    [uint[]] $Sizes
    [uint[]] $Strides
    [ulong]  $Bytes
}

class DmlTensorRef {
    [DmlTensorSpec] $Spec
    [int]    $ProducerNodeIndex = -1
    [int]    $ProducerOutputIndex = 0
    [int]    $GraphInputIndex = -1
}

class DmlInputDef {
    [int]    $Index
    [string] $Name
    [DmlTensorSpec] $Spec
    [bool]   $OwnedByDml
    [string] $WeightKey
}

class DmlNodeDef {
    [int]    $Index
    [uint]   $OpType
    [IntPtr] $OpDescPtr
    [DmlTensorRef[]] $Inputs
    [DmlTensorSpec[]] $Outputs
}

class DmlBindingProps {
    [uint]  $RequiredDescriptors
    [ulong] $TemporaryBytes
    [ulong] $PersistentBytes
}

class CompiledDmlGraph {
    [D3D12Context] $Ctx
    [IntPtr] $CompiledOp = [IntPtr]::Zero
    [IntPtr] $BindingTable = [IntPtr]::Zero
    [IntPtr] $DescriptorHeap = [IntPtr]::Zero
    [IntPtr] $PersistentBuffer = [IntPtr]::Zero
    [IntPtr] $TemporaryBuffer = [IntPtr]::Zero
    [ulong]  $PersistentBytes = 0
    [ulong]  $TemporaryBytes = 0
    [uint]   $DescriptorCount = 0
    [DmlInputDef[]] $Inputs
    [DmlTensorSpec[]] $Outputs
    [IntPtr[]] $InputBuffers
    [IntPtr[]] $OutputBuffers

    CompiledDmlGraph([D3D12Context] $context) {
        $this.Ctx = $context
    }

    [void] Run([System.Collections.Generic.Dictionary[string, byte[]]] $dynamicInputs) {
        $inDescs = $this.Ctx.Arena.Alloc($this.Inputs.Length * 16)
        for ($i = 0; $i -lt $this.Inputs.Length; $i++) {
            $inp = $this.Inputs[$i]
            if ($inp.OwnedByDml) {
                [NativeArena]::W32($inDescs, $i * 16, 0) # NONE
                [NativeArena]::WP($inDescs, $i * 16 + 8, [IntPtr]::Zero)
            } else {
                if ($null -ne $dynamicInputs -and $dynamicInputs.ContainsKey($inp.Name)) {
                    $this.Ctx.UploadToVram($this.InputBuffers[$i], [ulong]0, $dynamicInputs[$inp.Name])
                }
                $bb = $this.Ctx.Arena.Alloc(24)
                [NativeArena]::WP($bb, 0, $this.InputBuffers[$i])
                [NativeArena]::W64($bb, 8, 0)
                [NativeArena]::W64($bb, 16, [NativeArena]::Align4($inp.Spec.Bytes))
                [NativeArena]::W32($inDescs, $i * 16, 1) # BUFFER
                [NativeArena]::WP($inDescs, $i * 16 + 8, $bb)
            }
        }

        $outDescs = $this.Ctx.Arena.Alloc($this.Outputs.Length * 16)
        for ($i = 0; $i -lt $this.Outputs.Length; $i++) {
            $bb = $this.Ctx.Arena.Alloc(24)
            [NativeArena]::WP($bb, 0, $this.OutputBuffers[$i])
            [NativeArena]::W64($bb, 8, 0)
            [NativeArena]::W64($bb, 16, [NativeArena]::Align4($this.Outputs[$i].Bytes))
            [NativeArena]::W32($outDescs, $i * 16, 1)
            [NativeArena]::WP($outDescs, $i * 16 + 8, $bb)
        }

        if ($this.Ctx.Binder.IsCompiled) {
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($this.BindingTable, 8), $this.BindingTable, [uint]$this.Inputs.Length, $inDescs)
            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($this.BindingTable, 9), $this.BindingTable, [uint]$this.Outputs.Length, $outDescs)
        } else {
            $null = $this.Ctx.Binder.CallCom($this.BindingTable, 8, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]$this.Inputs.Length, $inDescs))
            $null = $this.Ctx.Binder.CallCom($this.BindingTable, 9, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]$this.Outputs.Length, $outDescs))
        }

        $this.Ctx.BeginBatch()
        $this.Ctx.SetDescriptorHeaps($this.DescriptorHeap)
        $this.Ctx.RecordDispatch($this.CompiledOp, $this.BindingTable)
        for ($i = 0; $i -lt $this.OutputBuffers.Length; $i++) {
            $this.Ctx.UavBarrier($this.OutputBuffers[$i])
        }
        $this.Ctx.FlushBatch()
    }

    [byte[]] ReadOutput([int] $index) {
        return $this.Ctx.DownloadFromVram($this.OutputBuffers[$index], [ulong]0, $this.Outputs[$index].Bytes)
    }

    [void] Dispose() {
        foreach ($b in $this.InputBuffers) { if ($b -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($b) } }
        foreach ($b in $this.OutputBuffers) { if ($b -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($b) } }
        if ($this.TemporaryBuffer -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($this.TemporaryBuffer) }
        if ($this.PersistentBuffer -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($this.PersistentBuffer) }
        if ($this.BindingTable -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($this.BindingTable) }
        if ($this.DescriptorHeap -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($this.DescriptorHeap) }
        if ($this.CompiledOp -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($this.CompiledOp) }
    }
}

class DmlGraph {
    [D3D12Context] $Ctx
    [System.Collections.Generic.List[DmlInputDef]] $Inputs = [System.Collections.Generic.List[DmlInputDef]]::new()
    [System.Collections.Generic.List[DmlNodeDef]] $Nodes = [System.Collections.Generic.List[DmlNodeDef]]::new()
    [System.Collections.Generic.List[DmlTensorRef]] $Outputs = [System.Collections.Generic.List[DmlTensorRef]]::new()
    [System.Collections.Generic.Dictionary[string, DmlTensorRef]] $WeightCache = [System.Collections.Generic.Dictionary[string, DmlTensorRef]]::new([StringComparer]::Ordinal)

    DmlGraph([D3D12Context] $context) {
        $this.Ctx = $context
    }

    static [ulong] ComputeBytes([uint] $dtype, [uint[]] $sizes, [uint[]] $strides) {
        $elemSize = if ($dtype -eq 2) { [ulong]2 } else { [ulong]4 }
        if ($null -eq $strides) {
            [ulong]$count = 1
            foreach ($s in $sizes) { $count *= $s }
            return [NativeArena]::Align4($count * $elemSize)
        }
        [ulong]$last = 0
        for ($i = 0; $i -lt $sizes.Length; $i++) {
            $last += [ulong]($sizes[$i] - 1) * [ulong]$strides[$i]
        }
        return [NativeArena]::Align4(($last + 1) * $elemSize)
    }

    static [DmlTensorSpec] MakeSpec([uint] $dtype, [uint] $flags, [uint[]] $sizes, [uint[]] $strides) {
        $sp = [DmlTensorSpec]::new()
        $sp.DataType = $dtype
        $sp.Flags = $flags
        $sp.Sizes = $sizes
        $sp.Strides = $strides
        $sp.Bytes = [DmlGraph]::ComputeBytes($dtype, $sizes, $strides)
        return $sp
    }

    [IntPtr] AllocTensorDesc([DmlTensorSpec] $spec) {
        $buf = $this.Ctx.Arena.Alloc(48)
        [NativeArena]::W32($buf, 0, $spec.DataType)
        [NativeArena]::W32($buf, 4, $spec.Flags)
        [NativeArena]::W32($buf, 8, [uint]$spec.Sizes.Length)
        [NativeArena]::WP($buf, 16, $this.Ctx.Arena.UInt32Array($spec.Sizes))
        [NativeArena]::WP($buf, 24, $(if ($null -ne $spec.Strides) { $this.Ctx.Arena.UInt32Array($spec.Strides) } else { [IntPtr]::Zero }))
        [NativeArena]::W64($buf, 32, $spec.Bytes)
        [NativeArena]::W32($buf, 40, [uint]16)

        $td = $this.Ctx.Arena.Alloc(16)
        [NativeArena]::W32($td, 0, [uint]1) # DML_TENSOR_TYPE_BUFFER
        [NativeArena]::WP($td, 8, $buf)
        return $td
    }

    [void] WriteTensorDescAt([IntPtr] $td, [DmlTensorSpec] $spec) {
        $buf = $this.Ctx.Arena.Alloc(48)
        [NativeArena]::W32($buf, 0, $spec.DataType)
        [NativeArena]::W32($buf, 4, $spec.Flags)
        [NativeArena]::W32($buf, 8, [uint]$spec.Sizes.Length)
        [NativeArena]::WP($buf, 16, $this.Ctx.Arena.UInt32Array($spec.Sizes))
        [NativeArena]::WP($buf, 24, $(if ($null -ne $spec.Strides) { $this.Ctx.Arena.UInt32Array($spec.Strides) } else { [IntPtr]::Zero }))
        [NativeArena]::W64($buf, 32, $spec.Bytes)
        [NativeArena]::W32($buf, 40, [uint]16)
        [NativeArena]::W32($td, 0, [uint]1)
        [NativeArena]::WP($td, 8, $buf)
    }

    [DmlTensorRef] Input([string] $name, [uint[]] $sizes, [uint] $dtype) {
        $idx = $this.Inputs.Count
        $spec = [DmlGraph]::MakeSpec($dtype, [uint]0, $sizes, $null)
        $def = [DmlInputDef]::new()
        $def.Index = $idx
        $def.Name = $name
        $def.Spec = $spec
        $def.OwnedByDml = $false
        $this.Inputs.Add($def)
        $tr = [DmlTensorRef]::new()
        $tr.Spec = $spec
        $tr.GraphInputIndex = $idx
        return $tr
    }

    [DmlTensorRef] Weight([string] $weightKey, [uint[]] $sizes, [uint] $dtype) {
        $cacheKey = $weightKey + ':' + $dtype + ':' + ($sizes -join 'x')
        if ($this.WeightCache.ContainsKey($cacheKey)) { return $this.WeightCache[$cacheKey] }
        $idx = $this.Inputs.Count
        $spec = [DmlGraph]::MakeSpec($dtype, [uint]1, $sizes, $null) # OWNED_BY_DML
        $def = [DmlInputDef]::new()
        $def.Index = $idx
        $def.Name = $weightKey
        $def.Spec = $spec
        $def.OwnedByDml = $true
        $def.WeightKey = $weightKey
        $this.Inputs.Add($def)
        $tr = [DmlTensorRef]::new()
        $tr.Spec = $spec
        $tr.GraphInputIndex = $idx
        $this.WeightCache[$cacheKey] = $tr
        return $tr
    }

    [DmlTensorRef] WeightBroadcast([string] $weightKey, [uint[]] $logicalSizes, [uint[]] $strides, [uint] $dtype) {
        $base = $this.Weight($weightKey, [uint[]]@(1, $logicalSizes[1], 1, 1), $dtype)
        $tr = [DmlTensorRef]::new()
        $tr.Spec = [DmlGraph]::MakeSpec($dtype, [uint]1, $logicalSizes, $strides)
        $tr.GraphInputIndex = $base.GraphInputIndex
        return $tr
    }

    [DmlTensorRef] View([DmlTensorRef] $x, [uint[]] $newSizes) {
        $newSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, $x.Spec.Flags, $newSizes, $null)
        if ($newSpec.Bytes -ne $x.Spec.Bytes) {
            throw "View byte size mismatch: $($x.Spec.Bytes) vs $($newSpec.Bytes)"
        }
        $tr = [DmlTensorRef]::new()
        $tr.Spec = $newSpec
        $tr.ProducerNodeIndex = $x.ProducerNodeIndex
        $tr.ProducerOutputIndex = $x.ProducerOutputIndex
        $tr.GraphInputIndex = $x.GraphInputIndex
        return $tr
    }

    [DmlTensorRef[]] AddNode([uint] $opType, [IntPtr] $descPtr, [DmlTensorRef[]] $from, [DmlTensorSpec[]] $specs) {
        $idx = $this.Nodes.Count
        $n = [DmlNodeDef]::new()
        $n.Index = $idx
        $n.OpType = $opType
        $n.OpDescPtr = $descPtr
        $n.Inputs = $from
        $n.Outputs = $specs
        $this.Nodes.Add($n)
        $refs = [DmlTensorRef[]]::new($specs.Length)
        for ($i = 0; $i -lt $specs.Length; $i++) {
            $r = [DmlTensorRef]::new()
            $r.Spec = $specs[$i]
            $r.ProducerNodeIndex = $idx
            $r.ProducerOutputIndex = $i
            $refs[$i] = $r
        }
        return $refs
    }

    [DmlTensorRef] Permute([DmlTensorRef] $x, [uint[]] $newSizes, [uint[]] $inStrides) {
        $inView = [DmlTensorRef]::new()
        $inView.Spec = [DmlGraph]::MakeSpec($x.Spec.DataType, $x.Spec.Flags, $newSizes, $inStrides)
        $inView.ProducerNodeIndex = $x.ProducerNodeIndex
        $inView.ProducerOutputIndex = $x.ProducerOutputIndex
        $inView.GraphInputIndex = $x.GraphInputIndex
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $newSizes, $null)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($inView.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        [NativeArena]::WP($d, 16, [IntPtr]::Zero)
        return $this.AddNode([uint]1, $d, [DmlTensorRef[]]@($inView), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Add([DmlTensorRef] $a, [DmlTensorRef] $b) {
        $outSpec = [DmlGraph]::MakeSpec($a.Spec.DataType, [uint]0, $a.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($a.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($b.Spec))
        [NativeArena]::WP($d, 16, $this.AllocTensorDesc($outSpec))
        return $this.AddNode([uint]4, $d, [DmlTensorRef[]]@($a, $b), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Mul([DmlTensorRef] $a, [DmlTensorRef] $b) {
        $outSpec = [DmlGraph]::MakeSpec($a.Spec.DataType, [uint]0, $a.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($a.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($b.Spec))
        [NativeArena]::WP($d, 16, $this.AllocTensorDesc($outSpec))
        return $this.AddNode([uint]24, $d, [DmlTensorRef[]]@($a, $b), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] LinearScale([DmlTensorRef] $x, [float] $alpha, [float] $beta) {
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $x.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        [NativeArena]::WF32($d, 16, $alpha)
        [NativeArena]::WF32($d, 20, $beta)
        return $this.AddNode([uint]40, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Relu([DmlTensorRef] $x) {
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $x.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(16)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        return $this.AddNode([uint]44, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Sigmoid([DmlTensorRef] $x) {
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $x.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(16)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        return $this.AddNode([uint]47, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Tanh([DmlTensorRef] $x) {
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $x.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(16)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        return $this.AddNode([uint]51, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Silu([DmlTensorRef] $x) {
        return $this.Mul($x, $this.Sigmoid($x))
    }

    [DmlTensorRef] QuickGelu([DmlTensorRef] $x) {
        return $this.Mul($x, $this.Sigmoid($this.LinearScale($x, 1.702, 0.0)))
    }

    [DmlTensorRef] Gelu([DmlTensorRef] $x) {
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $x.Spec.Sizes, $null)
        $sb = $this.Ctx.Arena.Alloc(8)
        [NativeArena]::WF32($sb, 0, 0.70710678)
        [NativeArena]::WF32($sb, 4, 0.0)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        [NativeArena]::WP($d, 16, $sb)
        $erf = $this.AddNode([uint]81, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
        $halfOnePlus = $this.LinearScale($erf, 0.5, 0.5)
        return $this.Mul($x, $halfOnePlus)
    }

    [DmlTensorRef] SoftmaxLast([DmlTensorRef] $x) {
        $s = $x.Spec.Sizes
        [uint]$outer = 1
        for ($i = 0; $i -lt $s.Length - 1; $i++) { $outer *= $s[$i] }
        [uint]$last = $s[$s.Length - 1]
        # 1, 1, N, W: a V340L refused N, 1, 1, W in Demucs.ps1 (0x80070057)
        $flat = $this.View($x, [uint[]]@(1, 1, $outer, $last))
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, [uint[]]@(1, 1, $outer, $last), $null)
        $d = $this.Ctx.Arena.Alloc(16)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($flat.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        $res = $this.AddNode([uint]48, $d, [DmlTensorRef[]]@($flat), [DmlTensorSpec[]]@($outSpec))[0]
        return $this.View($res, $s)
    }

    [DmlTensorRef] Conv2d([DmlTensorRef] $x, [string] $wKey, [string] $bKey, [uint] $inCh, [uint] $outCh, [uint] $k, [uint] $stride, [uint] $padStart, [uint] $padEnd) {
        $xs = $x.Spec.Sizes
        $outH = [uint](($xs[2] + $padStart + $padEnd - $k) / $stride + 1)
        $outW = [uint](($xs[3] + $padStart + $padEnd - $k) / $stride + 1)
        $w = $this.Weight($wKey, [uint[]]@($outCh, $inCh, $k, $k), $x.Spec.DataType)
        $b = $null
        if (-not [string]::IsNullOrEmpty($bKey)) {
            $b = $this.Weight($bKey, [uint[]]@(1, $outCh, 1, 1), $x.Spec.DataType)
        }
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, [uint[]]@($xs[0], $outCh, $outH, $outW), $null)
        $d = $this.Ctx.Arena.Alloc(104)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($w.Spec))
        [NativeArena]::WP($d, 16, $(if ($null -ne $b) { $this.AllocTensorDesc($b.Spec) } else { [IntPtr]::Zero }))
        [NativeArena]::WP($d, 24, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 32, [uint]1) # DML_CONVOLUTION_MODE_CROSS_CORRELATION
        [NativeArena]::W32($d, 36, [uint]0) # DML_CONVOLUTION_DIRECTION_FORWARD
        [NativeArena]::W32($d, 40, [uint]2)
        [NativeArena]::WP($d, 48, $this.Ctx.Arena.UInt32Array([uint[]]@($stride, $stride)))
        [NativeArena]::WP($d, 56, $this.Ctx.Arena.UInt32Array([uint[]]@(1, 1)))
        [NativeArena]::WP($d, 64, $this.Ctx.Arena.UInt32Array([uint[]]@($padStart, $padStart)))
        [NativeArena]::WP($d, 72, $this.Ctx.Arena.UInt32Array([uint[]]@($padEnd, $padEnd)))
        [NativeArena]::WP($d, 80, $this.Ctx.Arena.UInt32Array([uint[]]@(0, 0)))
        [NativeArena]::W32($d, 88, [uint]1)
        [NativeArena]::WP($d, 96, [IntPtr]::Zero)

        $inRefs = if ($null -ne $b) { [DmlTensorRef[]]@($x, $w, $b) } else { [DmlTensorRef[]]@($x, $w) }
        return $this.AddNode([uint]53, $d, $inRefs, [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Gemm([DmlTensorRef] $a, [DmlTensorRef] $b, [DmlTensorRef] $c, [bool] $transA, [bool] $transB, [float] $alpha, [float] $beta) {
        $as = $a.Spec.Sizes
        $bs = $b.Spec.Sizes
        $m = if ($transA) { $as[3] } else { $as[2] }
        $n = if ($transB) { $bs[2] } else { $bs[3] }
        $outSpec = [DmlGraph]::MakeSpec($a.Spec.DataType, [uint]0, [uint[]]@($as[0], $as[1], $m, $n), $null)
        $d = $this.Ctx.Arena.Alloc(56)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($a.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($b.Spec))
        [NativeArena]::WP($d, 16, $(if ($null -ne $c) { $this.AllocTensorDesc($c.Spec) } else { [IntPtr]::Zero }))
        [NativeArena]::WP($d, 24, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 32, $(if ($transA) { [uint]1 } else { [uint]0 }))
        [NativeArena]::W32($d, 36, $(if ($transB) { [uint]1 } else { [uint]0 }))
        [NativeArena]::WF32($d, 40, $alpha)
        [NativeArena]::WF32($d, 44, $beta)
        [NativeArena]::WP($d, 48, [IntPtr]::Zero)
        $inRefs = if ($null -ne $c) { [DmlTensorRef[]]@($a, $b, $c) } else { [DmlTensorRef[]]@($a, $b) }
        return $this.AddNode([uint]54, $d, $inRefs, [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Linear([DmlTensorRef] $x, [string] $wKey, [string] $bKey, [uint] $inDim, [uint] $outDim) {
        $xs = $x.Spec.Sizes
        $w = $this.Weight($wKey, [uint[]]@(1, 1, $outDim, $inDim), $x.Spec.DataType)
        $y = $this.Gemm($x, $w, $null, $false, $true, 1.0, 0.0)
        if (-not [string]::IsNullOrEmpty($bKey)) {
            $bBase = $this.Weight($bKey, [uint[]]@(1, 1, 1, $outDim), $x.Spec.DataType)
            $bCast = [DmlTensorRef]::new()
            $bCast.Spec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]1, [uint[]]@($xs[0], $xs[1], $xs[2], $outDim), [uint[]]@(0, 0, 0, 1))
            $bCast.GraphInputIndex = $bBase.GraphInputIndex
            $y = $this.Add($y, $bCast)
        }
        return $y
    }

    [DmlTensorRef] LayerNorm([DmlTensorRef] $x, [string] $wKey, [string] $bKey, [float] $eps) {
        $xs = $x.Spec.Sizes
        $dim = $xs[3]
        $w = $this.Weight($wKey, [uint[]]@(1, 1, 1, $dim), $x.Spec.DataType)
        $b = $this.Weight($bKey, [uint[]]@(1, 1, 1, $dim), $x.Spec.DataType)
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $xs, $null)
        $d = $this.Ctx.Arena.Alloc(64)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($w.Spec))
        [NativeArena]::WP($d, 16, $this.AllocTensorDesc($b.Spec))
        [NativeArena]::WP($d, 24, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 32, [uint]1)
        [NativeArena]::WP($d, 40, $this.Ctx.Arena.UInt32Array([uint[]]@(3)))
        [NativeArena]::WI32($d, 48, 1)
        [NativeArena]::WF32($d, 52, $eps)
        [NativeArena]::WP($d, 56, [IntPtr]::Zero)
        return $this.AddNode([uint]115, $d, [DmlTensorRef[]]@($x, $w, $b), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] GroupNorm([DmlTensorRef] $x, [uint] $groups, [string] $wKey, [string] $bKey, [float] $eps) {
        $xs = $x.Spec.Sizes
        [uint]$n = $xs[0]
        [uint]$c = $xs[1]
        [uint]$h = $xs[2]
        [uint]$w = $xs[3]
        $grouped = $this.View($x, [uint[]]@($n, $groups, [uint]($c / $groups), [uint]($h * $w)))
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $grouped.Spec.Sizes, $null)
        $d = $this.Ctx.Arena.Alloc(64)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($grouped.Spec))
        [NativeArena]::WP($d, 8, [IntPtr]::Zero)
        [NativeArena]::WP($d, 16, [IntPtr]::Zero)
        [NativeArena]::WP($d, 24, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 32, [uint]2)
        [NativeArena]::WP($d, 40, $this.Ctx.Arena.UInt32Array([uint[]]@(2, 3)))
        [NativeArena]::WI32($d, 48, 1)
        [NativeArena]::WF32($d, 52, $eps)
        [NativeArena]::WP($d, 56, [IntPtr]::Zero)
        $normed = $this.AddNode([uint]115, $d, [DmlTensorRef[]]@($grouped), [DmlTensorSpec[]]@($outSpec))[0]
        $normed4d = $this.View($normed, $xs)
        $gamma = $this.WeightBroadcast($wKey, $xs, [uint[]]@(0, 1, 0, 0), $x.Spec.DataType)
        $beta = $this.WeightBroadcast($bKey, $xs, [uint[]]@(0, 1, 0, 0), $x.Spec.DataType)
        return $this.Add($this.Mul($normed4d, $gamma), $beta)
    }

    [DmlTensorRef] Upsample2x([DmlTensorRef] $x) {
        $xs = $x.Spec.Sizes
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, [uint[]]@($xs[0], $xs[1], [uint]($xs[2] * 2), [uint]($xs[3] * 2)), $null)
        $d = $this.Ctx.Arena.Alloc(32)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 16, [uint]2)
        [NativeArena]::W32($d, 20, [uint]2)
        [NativeArena]::W32($d, 24, [uint]0) # NEAREST_NEIGHBOR
        return $this.AddNode([uint]66, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Gather([DmlTensorRef] $table, [DmlTensorRef] $indices, [uint] $axis, [uint] $indexDims) {
        $ts = $table.Spec.Sizes
        $is = $indices.Spec.Sizes
        $outDims = [uint[]]@($ts[0], $ts[1], $is[3], $ts[3])
        $outSpec = [DmlGraph]::MakeSpec($table.Spec.DataType, [uint]0, $outDims, $null)
        $d = $this.Ctx.Arena.Alloc(32)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($table.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($indices.Spec))
        [NativeArena]::WP($d, 16, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 24, $axis)
        [NativeArena]::W32($d, 28, $indexDims)
        return $this.AddNode([uint]67, $d, [DmlTensorRef[]]@($table, $indices), [DmlTensorSpec[]]@($outSpec))[0]
    }

    # Slices, not DML_OPERATOR_SPLIT: on a V340L a * sigmoid(b) of a SPLIT's halves came out as b * sigmoid(b). Here GEGLU and the encoder's mean depend on it.
    # One of count equal parts. A part that nobody reads must not be cut at all: DirectML refuses a graph with a loose end (0x80070057).
    [DmlTensorRef] Part([DmlTensorRef] $x, [int] $which, [int] $count, [uint] $axis) {
        $xs = $x.Spec.Sizes
        $size = [uint[]]$xs.Clone(); $size[$axis] = [uint]($xs[$axis] / $count)
        $steps = [uint[]]::new($xs.Length); [Array]::Fill($steps, [uint]1)
        $from = [uint[]]::new($xs.Length); $from[$axis] = [uint]($which * $size[$axis])
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $size, $null)
        $d = $this.Ctx.Arena.Alloc(48)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 16, [uint]$xs.Length)
        [NativeArena]::WP($d, 24, $this.Ctx.Arena.UInt32Array($from))
        [NativeArena]::WP($d, 32, $this.Ctx.Arena.UInt32Array($size))
        [NativeArena]::WP($d, 40, $this.Ctx.Arena.UInt32Array($steps))
        return $this.AddNode([uint]60, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] Join([DmlTensorRef[]] $tensors, [uint] $axis) {
        $first = $tensors[0].Spec
        $outSizes = [uint[]]$first.Sizes.Clone()
        [uint]$sumAxis = 0
        $inDescs = $this.Ctx.Arena.Alloc($tensors.Length * 16)
        for ($i = 0; $i -lt $tensors.Length; $i++) {
            $sumAxis += $tensors[$i].Spec.Sizes[$axis]
            $this.WriteTensorDescAt([IntPtr]::Add($inDescs, $i * 16), $tensors[$i].Spec)
        }
        $outSizes[$axis] = $sumAxis
        $outSpec = [DmlGraph]::MakeSpec($first.DataType, [uint]0, $outSizes, $null)
        $d = $this.Ctx.Arena.Alloc(32)
        [NativeArena]::W32($d, 0, [uint]$tensors.Length)
        [NativeArena]::WP($d, 8, $inDescs)
        [NativeArena]::WP($d, 16, $this.AllocTensorDesc($outSpec))
        [NativeArena]::W32($d, 24, $axis)
        return $this.AddNode([uint]63, $d, $tensors, [DmlTensorSpec[]]@($outSpec))[0]
    }

    [DmlTensorRef] MultiHeadAttention([DmlTensorRef] $qSrc, [DmlTensorRef] $kvSrc, [int] $heads, [int] $qDim, [int] $kvDim, [string] $prefix, [bool] $qkvBias, [bool] $outBias, [DmlTensorRef] $mask) {
        $qLen = $qSrc.Spec.Sizes[2]
        $kvLen = $kvSrc.Spec.Sizes[2]
        $headDim = [uint]($qDim / $heads)
        $qProj = $this.Linear($qSrc, "$prefix.q_proj.weight", $(if ($qkvBias) { "$prefix.q_proj.bias" } else { $null }), [uint]$qDim, [uint]$qDim)
        $kProj = $this.Linear($kvSrc, "$prefix.k_proj.weight", $(if ($qkvBias) { "$prefix.k_proj.bias" } else { $null }), [uint]$kvDim, [uint]$qDim)
        $vProj = $this.Linear($kvSrc, "$prefix.v_proj.weight", $(if ($qkvBias) { "$prefix.v_proj.bias" } else { $null }), [uint]$kvDim, [uint]$qDim)

        $q4 = $this.Permute($this.View($qProj, [uint[]]@(1, $qLen, [uint]$heads, $headDim)), [uint[]]@(1, [uint]$heads, $qLen, $headDim), [uint[]]@(($qLen * $qDim), $headDim, $qDim, 1))
        $k4 = $this.Permute($this.View($kProj, [uint[]]@(1, $kvLen, [uint]$heads, $headDim)), [uint[]]@(1, [uint]$heads, $kvLen, $headDim), [uint[]]@(($kvLen * $qDim), $headDim, $qDim, 1))
        $v4 = $this.Permute($this.View($vProj, [uint[]]@(1, $kvLen, [uint]$heads, $headDim)), [uint[]]@(1, [uint]$heads, $kvLen, $headDim), [uint[]]@(($kvLen * $qDim), $headDim, $qDim, 1))

        $scale = [float](1.0 / [Math]::Sqrt($headDim))
        $scores = $this.Gemm($q4, $k4, $null, $false, $true, $scale, 0.0)
        if ($null -ne $mask) {
            $maskCast = [DmlTensorRef]::new()
            $maskCast.Spec = [DmlGraph]::MakeSpec($mask.Spec.DataType, $mask.Spec.Flags, [uint[]]@(1, [uint]$heads, $qLen, $kvLen), [uint[]]@(($qLen * $kvLen), 0, $kvLen, 1))
            $maskCast.ProducerNodeIndex = $mask.ProducerNodeIndex
            $maskCast.ProducerOutputIndex = $mask.ProducerOutputIndex
            $maskCast.GraphInputIndex = $mask.GraphInputIndex
            $scores = $this.Add($scores, $maskCast)
        }
        $probs = $this.SoftmaxLast($scores)
        $ctx4 = $this.Gemm($probs, $v4, $null, $false, $false, 1.0, 0.0)
        $ctxMerged = $this.Permute($ctx4, [uint[]]@(1, $qLen, [uint]$heads, $headDim), [uint[]]@(($qLen * $qDim), $headDim, ($qLen * $headDim), 1))
        $ctxFlat = $this.View($ctxMerged, [uint[]]@(1, 1, $qLen, [uint]$qDim))
        return $this.Linear($ctxFlat, "$prefix.out_proj.weight", $(if ($outBias) { "$prefix.out_proj.bias" } else { $null }), [uint]$qDim, [uint]$qDim)
    }

    [DmlBindingProps] QueryBindingProperties([IntPtr] $dispatchable) {
        $blk = $this.Ctx.Arena.Alloc(24)
        $ret = if ($this.Ctx.Binder.IsCompiled) {
            [NativeInterop]::Call_P_PP([NativeBinder]::VtableSlot($dispatchable, 8), $dispatchable, $blk)
        } else {
            $this.Ctx.Binder.CallCom($dispatchable, 8, [IntPtr], [Type[]]@([IntPtr]), [object[]]@($blk))
        }
        if ($ret -ne $blk) { throw 'IDMLDispatchable::GetBindingProperties returned unexpected pointer.' }
        $p = [DmlBindingProps]::new()
        $p.RequiredDescriptors = [NativeArena]::R32($blk, 0)
        $p.TemporaryBytes = [NativeArena]::R64($blk, 8)
        $p.PersistentBytes = [NativeArena]::R64($blk, 16)
        return $p
    }

    [CompiledDmlGraph] Compile([System.Collections.Generic.Dictionary[string, byte[]]] $weights) {
        $arena = $this.Ctx.Arena
        $dml = $this.Ctx.DmlDevice1
        $ops = [IntPtr[]]::new($this.Nodes.Count)
        $nodeDescs = $arena.Alloc($this.Nodes.Count * 16)

        $inputEdges = [System.Collections.Generic.List[IntPtr]]::new()
        $interEdges = [System.Collections.Generic.List[IntPtr]]::new()
        $outputEdges = [System.Collections.Generic.List[IntPtr]]::new()

        try {
            for ($ni = 0; $ni -lt $this.Nodes.Count; $ni++) {
                $n = $this.Nodes[$ni]
                $opDesc = $arena.Alloc(16)
                [NativeArena]::W32($opDesc, 0, $n.OpType)
                [NativeArena]::WP($opDesc, 8, $n.OpDescPtr)
                $opOut = $arena.Alloc(8)
                $hrOp = if ($this.Ctx.Binder.IsCompiled) {
                    [NativeInterop]::Call_I_PPPP([NativeBinder]::VtableSlot($dml, 8), $dml, $opDesc, $this.Ctx.IidDmlOp, $opOut)
                } else {
                    [int]$this.Ctx.Binder.CallCom($dml, 8, [int], [Type[]]@([IntPtr], [IntPtr], [IntPtr]), [object[]]@($opDesc, $this.Ctx.IidDmlOp, $opOut))
                }
                [NativeArena]::CheckHr($hrOp, "IDMLDevice::CreateOperator(node $ni, opType=$($n.OpType))")
                $ops[$ni] = [NativeArena]::RP($opOut, 0)

                $opNodeDesc = $arena.Alloc(16)
                [NativeArena]::WP($opNodeDesc, 0, $ops[$ni])
                [NativeArena]::W32($nodeDescs, $ni * 16, [uint]1) # DML_GRAPH_NODE_TYPE_OPERATOR
                [NativeArena]::WP($nodeDescs, $ni * 16 + 8, $opNodeDesc)

                for ($inIdx = 0; $inIdx -lt $n.Inputs.Length; $inIdx++) {
                    $ref = $n.Inputs[$inIdx]
                    if ($ref.GraphInputIndex -ge 0) {
                        $ie = $arena.Alloc(24)
                        [NativeArena]::W32($ie, 0, [uint]$ref.GraphInputIndex)
                        [NativeArena]::W32($ie, 4, [uint]$ni)
                        [NativeArena]::W32($ie, 8, [uint]$inIdx)
                        $ge = $arena.Alloc(16)
                        [NativeArena]::W32($ge, 0, [uint]1) # INPUT
                        [NativeArena]::WP($ge, 8, $ie)
                        $inputEdges.Add($ge)
                    } else {
                        $ie = $arena.Alloc(24)
                        [NativeArena]::W32($ie, 0, [uint]$ref.ProducerNodeIndex)
                        [NativeArena]::W32($ie, 4, [uint]$ref.ProducerOutputIndex)
                        [NativeArena]::W32($ie, 8, [uint]$ni)
                        [NativeArena]::W32($ie, 12, [uint]$inIdx)
                        $ge = $arena.Alloc(16)
                        [NativeArena]::W32($ge, 0, [uint]3) # INTERMEDIATE
                        [NativeArena]::WP($ge, 8, $ie)
                        $interEdges.Add($ge)
                    }
                }
            }

            for ($oi = 0; $oi -lt $this.Outputs.Count; $oi++) {
                $ref = $this.Outputs[$oi]
                $oe = $arena.Alloc(24)
                [NativeArena]::W32($oe, 0, [uint]$ref.ProducerNodeIndex)
                [NativeArena]::W32($oe, 4, [uint]$ref.ProducerOutputIndex)
                [NativeArena]::W32($oe, 8, [uint]$oi)
                $ge = $arena.Alloc(16)
                [NativeArena]::W32($ge, 0, [uint]2) # OUTPUT
                [NativeArena]::WP($ge, 8, $oe)
                $outputEdges.Add($ge)
            }

            $inEdgeBlock = if ($inputEdges.Count -gt 0) { $arena.Alloc($inputEdges.Count * 16) } else { [IntPtr]::Zero }
            for ($i = 0; $i -lt $inputEdges.Count; $i++) {
                [NativeArena]::W32($inEdgeBlock, $i * 16, [NativeArena]::R32($inputEdges[$i], 0))
                [NativeArena]::WP($inEdgeBlock, $i * 16 + 8, [NativeArena]::RP($inputEdges[$i], 8))
            }
            $outEdgeBlock = if ($outputEdges.Count -gt 0) { $arena.Alloc($outputEdges.Count * 16) } else { [IntPtr]::Zero }
            for ($i = 0; $i -lt $outputEdges.Count; $i++) {
                [NativeArena]::W32($outEdgeBlock, $i * 16, [NativeArena]::R32($outputEdges[$i], 0))
                [NativeArena]::WP($outEdgeBlock, $i * 16 + 8, [NativeArena]::RP($outputEdges[$i], 8))
            }
            $midEdgeBlock = if ($interEdges.Count -gt 0) { $arena.Alloc($interEdges.Count * 16) } else { [IntPtr]::Zero }
            for ($i = 0; $i -lt $interEdges.Count; $i++) {
                [NativeArena]::W32($midEdgeBlock, $i * 16, [NativeArena]::R32($interEdges[$i], 0))
                [NativeArena]::WP($midEdgeBlock, $i * 16 + 8, [NativeArena]::RP($interEdges[$i], 8))
            }

            $graphDesc = $arena.Alloc(72)
            [NativeArena]::W32($graphDesc, 0, [uint]$this.Inputs.Count)
            [NativeArena]::W32($graphDesc, 4, [uint]$this.Outputs.Count)
            [NativeArena]::W32($graphDesc, 8, [uint]$this.Nodes.Count)
            [NativeArena]::WP($graphDesc, 16, $nodeDescs)
            [NativeArena]::W32($graphDesc, 24, [uint]$inputEdges.Count)
            [NativeArena]::WP($graphDesc, 32, $inEdgeBlock)
            [NativeArena]::W32($graphDesc, 40, [uint]$outputEdges.Count)
            [NativeArena]::WP($graphDesc, 48, $outEdgeBlock)
            [NativeArena]::W32($graphDesc, 56, [uint]$interEdges.Count)
            [NativeArena]::WP($graphDesc, 64, $midEdgeBlock)

            $compOut = $arena.Alloc(8)
            # IDMLDevice1::CompileGraph (slot 17), flags = ALLOW_HALF_PRECISION_COMPUTATION (1), meta-commands enabled.
            $hrComp = if ($this.Ctx.Binder.IsCompiled) {
                [NativeInterop]::Call_I_PUPP([NativeBinder]::VtableSlot($dml, 17), $dml, $graphDesc, [uint]1, $this.Ctx.IidCompiled, $compOut)
            } else {
                [int]$this.Ctx.Binder.CallCom($dml, 17, [int], [Type[]]@([IntPtr], [uint], [IntPtr], [IntPtr]), [object[]]@($graphDesc, [uint]1, $this.Ctx.IidCompiled, $compOut))
            }
            [NativeArena]::CheckHr($hrComp, 'IDMLDevice1::CompileGraph')
            $compiledOp = [NativeArena]::RP($compOut, 0)

            $compList = $arena.Alloc(8)
            [NativeArena]::WP($compList, 0, $compiledOp)
            $initOut = $arena.Alloc(8)
            $hrInit = if ($this.Ctx.Binder.IsCompiled) {
                [NativeInterop]::Call_I_UPPP([NativeBinder]::VtableSlot($dml, 10), $dml, [uint]1, $compList, $this.Ctx.IidInitializer, $initOut)
            } else {
                [int]$this.Ctx.Binder.CallCom($dml, 10, [int], [Type[]]@([uint], [IntPtr], [IntPtr], [IntPtr]), [object[]]@([uint]1, $compList, $this.Ctx.IidInitializer, $initOut))
            }
            [NativeArena]::CheckHr($hrInit, 'IDMLDevice::CreateOperatorInitializer')
            $initializer = [NativeArena]::RP($initOut, 0)

            $execProps = $this.QueryBindingProperties($compiledOp)
            $initProps = $this.QueryBindingProperties($initializer)

            $result = [CompiledDmlGraph]::new($this.Ctx)
            $result.CompiledOp = $compiledOp
            $result.DescriptorCount = $execProps.RequiredDescriptors
            $result.PersistentBytes = $execProps.PersistentBytes
            $result.TemporaryBytes = [Math]::Max($execProps.TemporaryBytes, $initProps.TemporaryBytes)
            $result.Inputs = $this.Inputs.ToArray()
            $result.Outputs = @($this.Outputs | ForEach-Object { $_.Spec })
            $result.InputBuffers = [IntPtr[]]::new($this.Inputs.Count)
            $result.OutputBuffers = [IntPtr[]]::new($this.Outputs.Count)

            if ($result.PersistentBytes -gt 0) {
                $result.PersistentBuffer = $this.Ctx.CreateDefaultVramBuffer($result.PersistentBytes)
            }
            if ($result.TemporaryBytes -gt 0) {
                $result.TemporaryBuffer = $this.Ctx.CreateDefaultVramBuffer($result.TemporaryBytes)
            }

            for ($i = 0; $i -lt $this.Outputs.Count; $i++) {
                $result.OutputBuffers[$i] = $this.Ctx.CreateDefaultVramBuffer($this.Outputs[$i].Spec.Bytes)
            }

            $weightStaging = [System.Collections.Generic.List[IntPtr]]::new()
            $this.Ctx.BeginBatch()
            try {
                $initBufBindings = $arena.Alloc($this.Inputs.Count * 24)
                for ($i = 0; $i -lt $this.Inputs.Count; $i++) {
                    $inp = $this.Inputs[$i]
                    if ($inp.OwnedByDml) {
                        if (-not $weights.ContainsKey($inp.WeightKey)) {
                            throw "Missing weight tensor '$($inp.WeightKey)' for DirectML graph."
                        }
                        $payload = $weights[$inp.WeightKey]
                        if ([ulong]$payload.Length -ne $inp.Spec.Bytes) {
                            throw "Weight byte length mismatch for '$($inp.WeightKey)': expected $($inp.Spec.Bytes), got $($payload.Length)."
                        }
                        $wBuf = $this.Ctx.UploadResident($payload)
                        $weightStaging.Add($wBuf)
                        [NativeArena]::WP($initBufBindings, $i * 24, $wBuf)
                        [NativeArena]::W64($initBufBindings, $i * 24 + 8, 0)
                        [NativeArena]::W64($initBufBindings, $i * 24 + 16, $inp.Spec.Bytes)
                    } else {
                        $result.InputBuffers[$i] = $this.Ctx.CreateDefaultVramBuffer($inp.Spec.Bytes)
                    }
                }
                $this.Ctx.FlushBatch()

                $initHeap = $this.Ctx.CreateDescriptorHeap($initProps.RequiredDescriptors)
                $initBtDesc = $arena.Alloc(32)
                [NativeArena]::WP($initBtDesc, 0, $initializer)
                [NativeArena]::W64($initBtDesc, 8, $this.Ctx.GetDescriptorCpuStart($initHeap))
                [NativeArena]::W64($initBtDesc, 16, $this.Ctx.GetDescriptorGpuStart($initHeap))
                [NativeArena]::W32($initBtDesc, 24, [Math]::Max([uint]1, $initProps.RequiredDescriptors))
                $initBtOut = $arena.Alloc(8)
                $hrBt = if ($this.Ctx.Binder.IsCompiled) {
                    [NativeInterop]::Call_I_PPPP([NativeBinder]::VtableSlot($dml, 12), $dml, $initBtDesc, $this.Ctx.IidBindingTable, $initBtOut)
                } else {
                    [int]$this.Ctx.Binder.CallCom($dml, 12, [int], [Type[]]@([IntPtr], [IntPtr], [IntPtr]), [object[]]@($initBtDesc, $this.Ctx.IidBindingTable, $initBtOut))
                }
                [NativeArena]::CheckHr($hrBt, 'IDMLDevice::CreateBindingTable(initializer)')
                $initBt = [NativeArena]::RP($initBtOut, 0)

                try {
                    $bufArray = $arena.Alloc(16)
                    [NativeArena]::W32($bufArray, 0, [uint]$this.Inputs.Count)
                    [NativeArena]::WP($bufArray, 8, $initBufBindings)
                    $initInBind = $arena.Alloc(16)
                    [NativeArena]::W32($initInBind, 0, [uint]2) # DML_BINDING_TYPE_BUFFER_ARRAY
                    [NativeArena]::WP($initInBind, 8, $bufArray)
                    if ($this.Ctx.Binder.IsCompiled) {
                        [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($initBt, 8), $initBt, [uint]1, $initInBind)
                    } else {
                        $null = $this.Ctx.Binder.CallCom($initBt, 8, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]1, $initInBind))
                    }

                    if ($result.PersistentBytes -gt 0) {
                        $pBindBuf = $arena.Alloc(24)
                        [NativeArena]::WP($pBindBuf, 0, $result.PersistentBuffer)
                        [NativeArena]::W64($pBindBuf, 8, 0)
                        [NativeArena]::W64($pBindBuf, 16, $result.PersistentBytes)
                        $pBind = $arena.Alloc(16)
                        [NativeArena]::W32($pBind, 0, [uint]1)
                        [NativeArena]::WP($pBind, 8, $pBindBuf)
                        if ($this.Ctx.Binder.IsCompiled) {
                            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($initBt, 9), $initBt, [uint]1, $pBind)
                        } else {
                            $null = $this.Ctx.Binder.CallCom($initBt, 9, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]1, $pBind))
                        }
                    } else {
                        if ($this.Ctx.Binder.IsCompiled) {
                            [NativeInterop]::Call_V_UP([NativeBinder]::VtableSlot($initBt, 9), $initBt, [uint]0, [IntPtr]::Zero)
                        } else {
                            $null = $this.Ctx.Binder.CallCom($initBt, 9, [void], [Type[]]@([uint], [IntPtr]), [object[]]@([uint]0, [IntPtr]::Zero))
                        }
                    }

                    if ($initProps.TemporaryBytes -gt 0) {
                        $tBindBuf = $arena.Alloc(24)
                        [NativeArena]::WP($tBindBuf, 0, $result.TemporaryBuffer)
                        [NativeArena]::W64($tBindBuf, 8, 0)
                        [NativeArena]::W64($tBindBuf, 16, $initProps.TemporaryBytes)
                        $tBind = $arena.Alloc(16)
                        [NativeArena]::W32($tBind, 0, [uint]1)
                        [NativeArena]::WP($tBind, 8, $tBindBuf)
                        if ($this.Ctx.Binder.IsCompiled) {
                            [NativeInterop]::Call_V_PP([NativeBinder]::VtableSlot($initBt, 10), $initBt, $tBind)
                        } else {
                            $null = $this.Ctx.Binder.CallCom($initBt, 10, [void], [Type[]]@([IntPtr]), [object[]]@($tBind))
                        }
                    }

                    $this.Ctx.ResetCommandList()
                    $this.Ctx.SetDescriptorHeaps($initHeap)
                    $this.Ctx.RecordDispatch($initializer, $initBt)
                    if ($result.PersistentBytes -gt 0) {
                        $this.Ctx.UavBarrier($result.PersistentBuffer)
                    }
                    $this.Ctx.ExecuteAndWait()
                } finally {
                    $null = $this.Ctx.Binder.ReleaseCom($initBt)
                    $null = $this.Ctx.Binder.ReleaseCom($initHeap)
                    $null = $this.Ctx.Binder.ReleaseCom($initializer)
                }
            } finally {
                foreach ($wb in $weightStaging) {
                    if ($wb -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($wb) }
                }
            }

            $result.DescriptorHeap = $this.Ctx.CreateDescriptorHeap($execProps.RequiredDescriptors)
            $btDesc = $arena.Alloc(32)
            [NativeArena]::WP($btDesc, 0, $compiledOp)
            [NativeArena]::W64($btDesc, 8, $this.Ctx.GetDescriptorCpuStart($result.DescriptorHeap))
            [NativeArena]::W64($btDesc, 16, $this.Ctx.GetDescriptorGpuStart($result.DescriptorHeap))
            [NativeArena]::W32($btDesc, 24, [Math]::Max([uint]1, $execProps.RequiredDescriptors))
            $btOut = $arena.Alloc(8)
            $hrExecBt = if ($this.Ctx.Binder.IsCompiled) {
                [NativeInterop]::Call_I_PPPP([NativeBinder]::VtableSlot($dml, 12), $dml, $btDesc, $this.Ctx.IidBindingTable, $btOut)
            } else {
                [int]$this.Ctx.Binder.CallCom($dml, 12, [int], [Type[]]@([IntPtr], [IntPtr], [IntPtr]), [object[]]@($btDesc, $this.Ctx.IidBindingTable, $btOut))
            }
            [NativeArena]::CheckHr($hrExecBt, 'IDMLDevice::CreateBindingTable(exec)')
            $result.BindingTable = [NativeArena]::RP($btOut, 0)

            if ($execProps.PersistentBytes -gt 0) {
                $pb = $arena.Alloc(24)
                [NativeArena]::WP($pb, 0, $result.PersistentBuffer)
                [NativeArena]::W64($pb, 8, 0)
                [NativeArena]::W64($pb, 16, $execProps.PersistentBytes)
                $pbd = $arena.Alloc(16)
                [NativeArena]::W32($pbd, 0, [uint]1)
                [NativeArena]::WP($pbd, 8, $pb)
                if ($this.Ctx.Binder.IsCompiled) {
                    [NativeInterop]::Call_V_PP([NativeBinder]::VtableSlot($result.BindingTable, 11), $result.BindingTable, $pbd)
                } else {
                    $null = $this.Ctx.Binder.CallCom($result.BindingTable, 11, [void], [Type[]]@([IntPtr]), [object[]]@($pbd))
                }
            }
            if ($execProps.TemporaryBytes -gt 0) {
                $tb = $arena.Alloc(24)
                [NativeArena]::WP($tb, 0, $result.TemporaryBuffer)
                [NativeArena]::W64($tb, 8, 0)
                [NativeArena]::W64($tb, 16, $execProps.TemporaryBytes)
                $tbd = $arena.Alloc(16)
                [NativeArena]::W32($tbd, 0, [uint]1)
                [NativeArena]::WP($tbd, 8, $tb)
                if ($this.Ctx.Binder.IsCompiled) {
                    [NativeInterop]::Call_V_PP([NativeBinder]::VtableSlot($result.BindingTable, 10), $result.BindingTable, $tbd)
                } else {
                    $null = $this.Ctx.Binder.CallCom($result.BindingTable, 10, [void], [Type[]]@([IntPtr]), [object[]]@($tbd))
                }
            }

            return $result
        } finally {
            for ($i = $ops.Length - 1; $i -ge 0; $i--) {
                if ($ops[$i] -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($ops[$i]) }
            }
        }
    }
}

# ==============================================================================
# 4. Safetensors Ingestion & LCM-LoRA Weight Merging (DirectAI Port)
# ==============================================================================

class TensorDesc {
    [string] $Name
    [string] $DataType
    [long[]] $Shape
    [long]   $Offset
    [long]   $Length
}

class SafeTensorFile {
    hidden [System.IO.FileStream] $Stream
    hidden [long] $DataStart
    [System.Collections.Generic.Dictionary[string, TensorDesc]] $Tensors

    SafeTensorFile([string] $path) {
        $this.Stream = [System.IO.File]::OpenRead($path)
        try {
            $lenBuf = [byte[]]::new(8)
            $this.Stream.ReadExactly($lenBuf, 0, 8)
            $headerLen = [BitConverter]::ToInt64($lenBuf, 0)
            if ($headerLen -lt 2 -or $headerLen -gt 32000000 -or $headerLen -gt ($this.Stream.Length - 8)) {
                throw "Invalid safetensors header length in '$path'."
            }
            $this.DataStart = 8 + $headerLen
            $hdrBytes = [byte[]]::new([int]$headerLen)
            $this.Stream.ReadExactly($hdrBytes, 0, [int]$headerLen)
            $json = [System.Text.Json.JsonDocument]::Parse([System.Text.Encoding]::UTF8.GetString($hdrBytes))
            try {
                $dict = [System.Collections.Generic.Dictionary[string, TensorDesc]]::new([StringComparer]::Ordinal)
                foreach ($entry in $json.RootElement.EnumerateObject()) {
                    if ($entry.Name -eq '__metadata__') { continue }
                    $v = $entry.Value
                    $dtype = $v.GetProperty('dtype').GetString()
                    $shapeList = [System.Collections.Generic.List[long]]::new()
                    foreach ($d in $v.GetProperty('shape').EnumerateArray()) {
                        $dim = $d.GetInt64()
                        if ($dim -le 0) { throw "Invalid tensor dimension in $($entry.Name)." }
                        $shapeList.Add($dim)
                    }
                    $offsets = [long[]]::new(2)
                    $oi = 0
                    foreach ($o in $v.GetProperty('data_offsets').EnumerateArray()) {
                        if ($oi -ge 2) { throw "Invalid data_offsets in $($entry.Name)." }
                        $offsets[$oi++] = $o.GetInt64()
                    }
                    if ($oi -ne 2) { throw "Invalid data_offsets count in $($entry.Name)." }
                    [long]$elemCount = 1
                    foreach ($dim in $shapeList) { $elemCount *= $dim }
                    [int]$elemBytes = switch ($dtype) {
                        'F16'  { 2 }
                        'BF16' { 2 }
                        'F32'  { 4 }
                        'I32'  { 4 }
                        'I64'  { 8 }
                        default { throw "Unsupported safetensors dtype '$dtype' on $($entry.Name)." }
                    }
                    [long]$expectedLen = $elemCount * $elemBytes
                    if ($offsets[0] -lt 0 -or $offsets[1] -lt $offsets[0] -or $offsets[1] -gt ($this.Stream.Length - $this.DataStart) -or ($offsets[1] - $offsets[0]) -ne $expectedLen) {
                        throw "Invalid safetensors extent for $($entry.Name)."
                    }
                    $td = [TensorDesc]::new()
                    $td.Name = $entry.Name
                    $td.DataType = $dtype
                    $td.Shape = $shapeList.ToArray()
                    $td.Offset = $offsets[0]
                    $td.Length = $offsets[1] - $offsets[0]
                    $dict.Add($entry.Name, $td)
                }
                $ordered = [System.Collections.Generic.List[TensorDesc]]::new($dict.Values)
                $ordered.Sort([Comparison[TensorDesc]]{ param($a, $b) $a.Offset.CompareTo($b.Offset) })
                [long]$prevEnd = 0
                foreach ($t in $ordered) {
                    if ($t.Offset -ne $prevEnd) { throw 'Safetensors payload has gaps or overlaps.' }
                    $prevEnd = $t.Offset + $t.Length
                }
                if ($prevEnd -ne ($this.Stream.Length - $this.DataStart)) { throw 'Unaccounted safetensors payload bytes.' }
                $this.Tensors = $dict
            } finally {
                $json.Dispose()
            }
        } catch {
            $this.Stream.Dispose()
            throw
        }
    }

    [byte[]] ReadRaw([TensorDesc] $t) {
        $bytes = [byte[]]::new([int]$t.Length)
        $this.Stream.Position = $this.DataStart + $t.Offset
        $this.Stream.ReadExactly($bytes, 0, $bytes.Length)
        return $bytes
    }

    [float[]] ReadAsFloat32([string] $name) {
        $t = $this.Tensors[$name]
        $raw = $this.ReadRaw($t)
        [int]$n = [int]($t.Length / $(if ($t.DataType -in 'F16', 'BF16') { 2 } else { 4 }))
        $res = [float[]]::new($n)
        if ($t.DataType -eq 'F32') {
            [Buffer]::BlockCopy($raw, 0, $res, 0, $raw.Length)
        } elseif ($t.DataType -eq 'F16') {
            for ($i = 0; $i -lt $n; $i++) {
                $bits = [BitConverter]::ToUInt16($raw, $i * 2)
                $res[$i] = [float][BitConverter]::UInt16BitsToHalf($bits)
            }
        } elseif ($t.DataType -eq 'BF16') {
            for ($i = 0; $i -lt $n; $i++) {
                [uint]$hi = [BitConverter]::ToUInt16($raw, $i * 2)
                $res[$i] = [BitConverter]::Int32BitsToSingle([int]($hi -shl 16))
            }
        } else {
            throw "Cannot convert $($t.DataType) tensor '$name' to float32."
        }
        return $res
    }

    [byte[]] ReadAsHalfBytes([string] $name) {
        $t = $this.Tensors[$name]
        $raw = $this.ReadRaw($t)
        if ($t.DataType -eq 'F16') {
            if (($raw.Length % 4) -eq 0) { return $raw }
            $padded = [byte[]]::new([int][NativeArena]::Align4([ulong]$raw.Length))
            [Array]::Copy($raw, 0, $padded, 0, $raw.Length)
            return $padded
        }
        $f = $this.ReadAsFloat32($name)
        return [SafeTensorFile]::FloatsToHalfBytes($f)
    }

    static [byte[]] FloatsToHalfBytes([float[]] $vals) {
        $byteLen = [int][NativeArena]::Align4([ulong]($vals.Length * 2))
        $bytes = [byte[]]::new($byteLen)
        for ($i = 0; $i -lt $vals.Length; $i++) {
            $bits = [BitConverter]::HalfToUInt16Bits([Half]$vals[$i])
            $bytes[$i * 2] = [byte]($bits -band 0xFF)
            $bytes[$i * 2 + 1] = [byte](($bits -shr 8) -band 0xFF)
        }
        return $bytes
    }

    static [float[]] HalfBytesToFloats([byte[]] $bytes, [int] $count) {
        $res = [float[]]::new($count)
        for ($i = 0; $i -lt $count; $i++) {
            $bits = [BitConverter]::ToUInt16($bytes, $i * 2)
            $res[$i] = [float][BitConverter]::UInt16BitsToHalf($bits)
        }
        return $res
    }

    [void] Dispose() {
        if ($null -ne $this.Stream) { $this.Stream.Dispose() }
    }
}

class LoraMerger {
    static [string] DiffusersUnetToLdm([string] $name, [System.Collections.Generic.Dictionary[string, byte[]]] $baseWeights) {
        if ($name -eq 'conv_in') { return 'model.diffusion_model.input_blocks.0.0.weight' }
        if ($name -eq 'conv_out') { return 'model.diffusion_model.out.2.weight' }
        $n = $name
        $n = $n.Replace('time_embedding.linear_1', 'time_embed.0').Replace('time_embedding.linear_2', 'time_embed.2')
        $n = [regex]::Replace($n, '^down_blocks\.(\d+)\.(resnets|attentions)\.(\d+)\.', {
            param($m)
            $b = 1 + 3 * [int]$m.Groups[1].Value + [int]$m.Groups[3].Value
            $s = if ($m.Groups[2].Value -eq 'resnets') { 0 } else { 1 }
            "input_blocks.$b.$s."
        })
        $n = [regex]::Replace($n, '^down_blocks\.(\d+)\.downsamplers\.0\.conv', {
            param($m)
            $b = 3 * ([int]$m.Groups[1].Value + 1)
            "input_blocks.$b.0.op"
        })
        $n = $n.Replace('mid_block.resnets.0.', 'middle_block.0.').Replace('mid_block.attentions.0.', 'middle_block.1.').Replace('mid_block.resnets.1.', 'middle_block.2.')
        $n = [regex]::Replace($n, '^up_blocks\.(\d+)\.(resnets|attentions)\.(\d+)\.', {
            param($m)
            $b = 3 * [int]$m.Groups[1].Value + [int]$m.Groups[3].Value
            $s = if ($m.Groups[2].Value -eq 'resnets') { 0 } else { 1 }
            "output_blocks.$b.$s."
        })
        $n = [regex]::Replace($n, '^up_blocks\.(\d+)\.upsamplers\.0\.conv', {
            param($m)
            $b = 3 * [int]$m.Groups[1].Value + 2
            if ($baseWeights.ContainsKey("model.diffusion_model.output_blocks.$b.1.conv.weight")) {
                "output_blocks.$b.1.conv"
            } else {
                "output_blocks.$b.2.conv"
            }
        })
        if ($name.Contains('.resnets.')) {
            $n = $n.Replace('.conv1', '.in_layers.2').Replace('.conv2', '.out_layers.3').Replace('.time_emb_proj', '.emb_layers.1').Replace('.conv_shortcut', '.skip_connection')
        }
        return 'model.diffusion_model.' + $n + '.weight'
    }

    static [string] KohyaUnetToDiffusersBase([string] $kohya) {
        $s = $kohya -replace '^lora_unet_', ''
        $tokens = @(
            'down_blocks', 'up_blocks', 'mid_block', 'time_embedding', 'conv_in', 'conv_out',
            'resnets', 'attentions', 'downsamplers', 'upsamplers', 'transformer_blocks',
            'attn1', 'attn2', 'to_q', 'to_k', 'to_v', 'to_out', 'ff', 'net', 'proj_in', 'proj_out',
            'time_emb_proj', 'conv_shortcut', 'linear_1', 'linear_2', 'conv1', 'conv2', 'conv', 'proj'
        )
        foreach ($tok in $tokens) {
            $s = $s -replace "_${tok}_", ".${tok}."
            $s = $s -replace "^${tok}_", "${tok}."
            $s = $s -replace "_${tok}$", ".${tok}"
        }
        $s = [regex]::Replace($s, '_(\d+)_', '.$1.')
        $s = [regex]::Replace($s, '_(\d+)\.', '.$1.')
        $s = [regex]::Replace($s, '\.(\d+)_', '.$1.')
        $s = [regex]::Replace($s, '_(\d+)$', '.$1')
        return $s
    }

    static [int] Merge([string] $loraPath, [float] $scale, [System.Collections.Generic.Dictionary[string, byte[]]] $weights) {
        $lora = [SafeTensorFile]::new($loraPath)
        try {
            $bases = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.Dictionary[string, string]]]::new([StringComparer]::Ordinal)
            foreach ($key in $lora.Tensors.Keys) {
                $base = $null
                $kind = $null
                if ($key -match '^(.+)\.(lora\.down|lora_down|lora_A)\.weight$') {
                    $base = $Matches[1]; $kind = 'down'
                } elseif ($key -match '^(.+)\.(lora\.up|lora_up|lora_B)\.weight$') {
                    $base = $Matches[1]; $kind = 'up'
                } elseif ($key -match '^(.+)\.alpha$') {
                    $base = $Matches[1]; $kind = 'alpha'
                }
                if ($null -eq $base) { continue }
                if (-not $bases.ContainsKey($base)) {
                    $bases[$base] = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
                }
                $bases[$base][$kind] = $key
            }

            $mergedCount = 0
            foreach ($entry in $bases.GetEnumerator()) {
                $base = $entry.Key
                $parts = $entry.Value
                if (-not $parts.ContainsKey('down') -or -not $parts.ContainsKey('up')) { continue }

                $targetKey = $null
                if ($base.StartsWith('unet.', [StringComparison]::Ordinal)) {
                    $targetKey = [LoraMerger]::DiffusersUnetToLdm($base.Substring(5), $weights)
                } elseif ($base.StartsWith('lora_unet_', [StringComparison]::Ordinal)) {
                    $diff = [LoraMerger]::KohyaUnetToDiffusersBase($base)
                    $targetKey = [LoraMerger]::DiffusersUnetToLdm($diff, $weights)
                } else {
                    continue
                }
                if (-not $weights.ContainsKey($targetKey)) { continue }

                $downDesc = $lora.Tensors[$parts['down']]
                $upDesc = $lora.Tensors[$parts['up']]
                [int]$rank = [int]$downDesc.Shape[0]
                [int]$outDim = [int]$upDesc.Shape[0]
                [int]$inFlat = 1
                for ($i = 1; $i -lt $downDesc.Shape.Length; $i++) { $inFlat *= [int]$downDesc.Shape[$i] }

                $alpha = [float]$rank
                if ($parts.ContainsKey('alpha')) {
                    $alphaVals = $lora.ReadAsFloat32($parts['alpha'])
                    $alpha = $alphaVals[0]
                }
                [float]$mult = $scale * ($alpha / [float]$rank)

                $downF = $lora.ReadAsFloat32($parts['down'])
                $upF = $lora.ReadAsFloat32($parts['up'])
                $baseBytes = $weights[$targetKey]
                [int]$expectedElems = $outDim * $inFlat
                if ($baseBytes.Length -lt ($expectedElems * 2)) { continue }
                $baseF = [SafeTensorFile]::HalfBytesToFloats($baseBytes, $expectedElems)

                for ($o = 0; $o -lt $outDim; $o++) {
                    $oOff = $o * $inFlat
                    $uOff = $o * $rank
                    for ($i = 0; $i -lt $inFlat; $i++) {
                        [float]$acc = 0.0
                        for ($r = 0; $r -lt $rank; $r++) {
                            $acc += $upF[$uOff + $r] * $downF[$r * $inFlat + $i]
                        }
                        $baseF[$oOff + $i] += $mult * $acc
                    }
                }
                $weights[$targetKey] = [SafeTensorFile]::FloatsToHalfBytes($baseF)
                $mergedCount++
            }
            return $mergedCount
        } finally {
            $lora.Dispose()
        }
    }
}

# ==============================================================================
# 5. CLIP Byte-Pair Tokenizer & LCM Scheduler (DirectAI Port)
# ==============================================================================

class ClipTokenizer {
    hidden [System.Collections.Generic.Dictionary[string, int]] $Vocab
    hidden [System.Collections.Generic.Dictionary[string, int]] $BpeRanks
    hidden [regex] $TokenRegex
    hidden [System.Collections.Generic.Dictionary[byte, char]] $ByteEncoder
    static [int] $MaxTokenLength = 77
    static [int] $StartTokenId = 49406
    static [int] $EndTokenId = 49407

    ClipTokenizer([string] $tokenizerDir) {
        $vocabPath = Join-Path $tokenizerDir 'vocab.json'
        $mergesPath = Join-Path $tokenizerDir 'merges.txt'
        if (-not (Test-Path -LiteralPath $vocabPath)) { throw "vocab.json not found in '$tokenizerDir'." }
        if (-not (Test-Path -LiteralPath $mergesPath)) { throw "merges.txt not found in '$tokenizerDir'." }

        $vocabText = [System.IO.File]::ReadAllText($vocabPath)
        $json = [System.Text.Json.JsonDocument]::Parse($vocabText)
        try {
            $this.Vocab = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
            foreach ($p in $json.RootElement.EnumerateObject()) {
                $this.Vocab[$p.Name] = $p.Value.GetInt32()
            }
        } finally {
            $json.Dispose()
        }

        $this.ByteEncoder = [ClipTokenizer]::BuildByteEncoder()
        $this.BpeRanks = [ClipTokenizer]::LoadMerges($mergesPath)
        $this.TokenRegex = [regex]::new("<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+", [System.Text.RegularExpressions.RegexOptions]::Compiled -bor [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    static [System.Collections.Generic.Dictionary[byte, char]] BuildByteEncoder() {
        $bs = [System.Collections.Generic.List[int]]::new()
        for ($b = [int][char]'!'; $b -le [int][char]'~'; $b++) { $bs.Add($b) }
        for ($b = 0xA1; $b -le 0xAC; $b++) { $bs.Add($b) }
        for ($b = 0xAE; $b -le 0xFF; $b++) { $bs.Add($b) }
        $cs = [System.Collections.Generic.List[int]]::new($bs)
        $n = 0
        for ($b = 0; $b -lt 256; $b++) {
            if (-not $bs.Contains($b)) {
                $bs.Add($b)
                $cs.Add(256 + $n)
                $n++
            }
        }
        $map = [System.Collections.Generic.Dictionary[byte, char]]::new()
        for ($i = 0; $i -lt $bs.Count; $i++) {
            $map[[byte]$bs[$i]] = [char]$cs[$i]
        }
        return $map
    }

    static [System.Collections.Generic.Dictionary[string, int]] LoadMerges([string] $mergesPath) {
        $ranks = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        $rank = 0
        foreach ($line in [System.IO.File]::ReadLines($mergesPath)) {
            $trimmed = $line.Trim()
            if ([string]::IsNullOrEmpty($trimmed) -or $trimmed.StartsWith('#')) { continue }
            $parts = $trimmed.Split([char[]]@(' '), [StringSplitOptions]::RemoveEmptyEntries)
            if ($parts.Length -eq 2) {
                $ranks["$($parts[0])`t$($parts[1])"] = $rank++
            }
        }
        return $ranks
    }

    [System.Collections.Generic.List[string]] Bpe([string] $token) {
        if ($token.Length -le 1) {
            $single = [System.Collections.Generic.List[string]]::new()
            $single.Add($token + '</w>')
            return $single
        }
        $word = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $token.Length - 1; $i++) { $word.Add($token[$i].ToString()) }
        $word.Add($token[$token.Length - 1].ToString() + '</w>')

        while ($word.Count -gt 1) {
            $minKey = $null
            $minA = $null
            $minB = $null
            $minRank = [int]::MaxValue
            for ($i = 0; $i -lt $word.Count - 1; $i++) {
                $key = "$($word[$i])`t$($word[$i + 1])"
                if ($this.BpeRanks.ContainsKey($key) -and $this.BpeRanks[$key] -lt $minRank) {
                    $minRank = $this.BpeRanks[$key]
                    $minKey = $key
                    $minA = $word[$i]
                    $minB = $word[$i + 1]
                }
            }
            if ($null -eq $minKey) { break }
            $newWord = [System.Collections.Generic.List[string]]::new()
            $i = 0
            while ($i -lt $word.Count) {
                if ($i -lt $word.Count - 1 -and $word[$i] -eq $minA -and $word[$i + 1] -eq $minB) {
                    $newWord.Add($minA + $minB)
                    $i += 2
                } else {
                    $newWord.Add($word[$i])
                    $i++
                }
            }
            $word = $newWord
        }
        return $word
    }

    [int[]] Tokenize([string] $text) {
        $tokens = [System.Collections.Generic.List[int]]::new()
        $tokens.Add([ClipTokenizer]::StartTokenId)
        if (-not [string]::IsNullOrWhiteSpace($text)) {
            $lower = $text.ToLowerInvariant()
            $regexMatches = $this.TokenRegex.Matches($lower)
            foreach ($m in $regexMatches) {
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($m.Value)
                $sb = [System.Text.StringBuilder]::new()
                foreach ($b in $bytes) {
                    if ($this.ByteEncoder.ContainsKey($b)) {
                        $null = $sb.Append($this.ByteEncoder[$b])
                    }
                }
                $bpeTokens = $this.Bpe($sb.ToString())
                foreach ($bt in $bpeTokens) {
                    if ($this.Vocab.ContainsKey($bt)) {
                        $tokens.Add($this.Vocab[$bt])
                        if ($tokens.Count -ge ([ClipTokenizer]::MaxTokenLength - 1)) { break }
                    }
                }
                if ($tokens.Count -ge ([ClipTokenizer]::MaxTokenLength - 1)) { break }
            }
        }
        $tokens.Add([ClipTokenizer]::EndTokenId)
        $result = [int[]]::new([ClipTokenizer]::MaxTokenLength)
        for ($i = 0; $i -lt [ClipTokenizer]::MaxTokenLength; $i++) {
            $result[$i] = if ($i -lt $tokens.Count) { $tokens[$i] } else { [ClipTokenizer]::EndTokenId }
        }
        return $result
    }
}

class LcmScheduler {
    [int]     $TrainSteps
    [float[]] $AlphasCumprod

    LcmScheduler() {
        $this.Init(1000, 0.00085, 0.012)
    }

    [void] Init([int] $trained, [float] $betaStart, [float] $betaEnd) {
        $this.TrainSteps = $trained
        $this.AlphasCumprod = [float[]]::new($trained)
        $start = [float][Math]::Sqrt($betaStart)
        $end = [float][Math]::Sqrt($betaEnd)
        [float]$cumprod = 1.0
        for ($i = 0; $i -lt $trained; $i++) {
            $t = [float]$i / [float]($trained - 1)
            $betaSqrt = $start + $t * ($end - $start)
            $alpha = 1.0 - ($betaSqrt * $betaSqrt)
            $cumprod *= $alpha
            $this.AlphasCumprod[$i] = $cumprod
        }
    }

    [int[]] GenerateTimesteps([int] $numSteps, [int] $originalSteps) {
        $k = [int]($this.TrainSteps / $originalSteps)
        $origin = [int[]]::new($originalSteps)
        for ($i = 0; $i -lt $originalSteps; $i++) {
            $origin[$i] = ($i + 1) * $k - 1
        }
        [Array]::Reverse($origin)
        $ts = [int[]]::new($numSteps)
        for ($i = 0; $i -lt $numSteps; $i++) {
            $idx = [int][Math]::Floor([float]$i * $originalSteps / $numSteps)
            $ts[$i] = $origin[$idx]
        }
        return $ts
    }

    static [float] NextGaussian([Random] $rng) {
        $u1 = [Math]::Max($rng.NextDouble(), 1e-7)
        $u2 = $rng.NextDouble()
        return [float]([Math]::Sqrt(-2.0 * [Math]::Log($u1)) * [Math]::Cos(2.0 * [Math]::PI * $u2))
    }

    [float[]] GenerateInitialLatents([int] $channels, [int] $height, [int] $width, [int] $seed) {
        $len = $channels * $height * $width
        $latents = [float[]]::new($len)
        $rng = if ($seed -ge 0) { [Random]::new($seed) } else { [Random]::new() }
        for ($i = 0; $i -lt $len; $i += 2) {
            $u1 = [Math]::Max($rng.NextDouble(), 1e-7)
            $u2 = $rng.NextDouble()
            $radius = [Math]::Sqrt(-2.0 * [Math]::Log($u1))
            $theta = 2.0 * [Math]::PI * $u2
            $latents[$i] = [float]($radius * [Math]::Cos($theta))
            if (($i + 1) -lt $len) {
                $latents[$i + 1] = [float]($radius * [Math]::Sin($theta))
            }
        }
        return $latents
    }

    [float[]] AddNoise([float[]] $cleanLatents, [float[]] $noise, [int] $timestep) {
        $a = $this.AlphasCumprod[$timestep]
        $sqrtA = [float][Math]::Sqrt($a)
        $sqrtB = [float][Math]::Sqrt(1.0 - $a)
        $out = [float[]]::new($cleanLatents.Length)
        for ($i = 0; $i -lt $cleanLatents.Length; $i++) {
            $out[$i] = $sqrtA * $cleanLatents[$i] + $sqrtB * $noise[$i]
        }
        return $out
    }

    [float[]] Step([float[]] $modelOutput, [int] $timestep, [float[]] $sample, [int] $nextTimestep, [bool] $isLastStep, [Random] $rng) {
        $len = $sample.Length
        $prev = [float[]]::new($len)
        $alphaT = $this.AlphasCumprod[$timestep]
        $alphaPrev = if ($nextTimestep -ge 0) { $this.AlphasCumprod[$nextTimestep] } else { [float]1.0 }
        $sqrtAlphaT = [float][Math]::Sqrt($alphaT)
        $sqrtBetaT = [float][Math]::Sqrt(1.0 - $alphaT)
        $sqrtAlphaPrev = [float][Math]::Sqrt($alphaPrev)
        $sqrtBetaPrev = [float][Math]::Sqrt(1.0 - $alphaPrev)

        [float]$sigmaData = 0.5
        [float]$scaledT = [float]$timestep * 10.0
        [float]$scaledSq = $scaledT * $scaledT
        [float]$sigmaSq = $sigmaData * $sigmaData
        [float]$cSkip = $sigmaSq / ($scaledSq + $sigmaSq)
        [float]$cOut = $scaledT / [float][Math]::Sqrt($scaledSq + $sigmaSq)

        for ($i = 0; $i -lt $len; $i++) {
            $predX0 = ($sample[$i] - $sqrtBetaT * $modelOutput[$i]) / $sqrtAlphaT
            $denoised = $cOut * $predX0 + $cSkip * $sample[$i]
            if (-not $isLastStep) {
                $noise = if ($null -ne $rng) { [LcmScheduler]::NextGaussian($rng) } else { [float]0.0 }
                $prev[$i] = $sqrtAlphaPrev * $denoised + $sqrtBetaPrev * $noise
            } else {
                $prev[$i] = $denoised
            }
        }
        return $prev
    }

    static [float[]] TimestepEmbedding([int] $timestep, [int] $dim) {
        $half = [int]($dim / 2)
        $emb = [float[]]::new($dim)
        $logMax = [Math]::Log(10000.0)
        for ($i = 0; $i -lt $half; $i++) {
            $freq = [Math]::Exp(-$logMax * $i / $half)
            $arg = [double]$timestep * $freq
            $emb[$i] = [float][Math]::Cos($arg)
            $emb[$i + $half] = [float][Math]::Sin($arg)
        }
        return $emb
    }
}

# ==============================================================================
# 6. SD 1.5 Computational Topologies (CLIP, UNet 4ch/9ch, VAE, TAESD)
# ==============================================================================

class SdModelBuilder {
    static [DmlTensorRef] ResBlock([DmlGraph] $g, [DmlTensorRef] $x, [DmlTensorRef] $tEmbSilu, [string] $p, [uint] $inC, [uint] $outC) {
        $h = $g.Silu($g.GroupNorm($x, 32, "$p.in_layers.0.weight", "$p.in_layers.0.bias", 1e-5))
        $h = $g.Conv2d($h, "$p.in_layers.2.weight", "$p.in_layers.2.bias", $inC, $outC, 3, 1, 1, 1)
        $emb = $g.Linear($tEmbSilu, "$p.emb_layers.1.weight", "$p.emb_layers.1.bias", 1280, $outC)
        $xs = $h.Spec.Sizes
        $embCast = [DmlTensorRef]::new()
        $embCast.Spec = [DmlGraph]::MakeSpec($h.Spec.DataType, 0, $xs, [uint[]]@(0, 1, 0, 0))
        $embCast.ProducerNodeIndex = $emb.ProducerNodeIndex
        $embCast.ProducerOutputIndex = $emb.ProducerOutputIndex
        $h = $g.Add($h, $embCast)
        $h = $g.Silu($g.GroupNorm($h, 32, "$p.out_layers.0.weight", "$p.out_layers.0.bias", 1e-5))
        $h = $g.Conv2d($h, "$p.out_layers.3.weight", "$p.out_layers.3.bias", $outC, $outC, 3, 1, 1, 1)
        $skip = if ($inC -ne $outC) {
            $g.Conv2d($x, "$p.skip_connection.weight", "$p.skip_connection.bias", $inC, $outC, 1, 1, 0, 0)
        } else { $x }
        return $g.Add($h, $skip)
    }

    static [DmlTensorRef] SpatialTransformer([DmlGraph] $g, [DmlTensorRef] $x, [DmlTensorRef] $ctx, [string] $p, [uint] $c, [int] $heads) {
        $xs = $x.Spec.Sizes
        $hw = [uint]($xs[2] * $xs[3])
        $h = $g.GroupNorm($x, 32, "$p.norm.weight", "$p.norm.bias", 1e-6)
        $h = $g.Conv2d($h, "$p.proj_in.weight", "$p.proj_in.bias", $c, $c, 1, 1, 0, 0)
        $h = $g.Permute($g.View($h, [uint[]]@(1, $c, 1, $hw)), [uint[]]@(1, 1, $hw, $c), [uint[]]@(($c * $hw), ($c * $hw), 1, $hw))

        $tb = "$p.transformer_blocks.0"
        $n1 = $g.LayerNorm($h, "$tb.norm1.weight", "$tb.norm1.bias", 1e-5)
        $a1 = [SdModelBuilder]::UnetAttention($g, $n1, $n1, $heads, [int]$c, [int]$c, "$tb.attn1")
        $h = $g.Add($h, $a1)

        $n2 = $g.LayerNorm($h, "$tb.norm2.weight", "$tb.norm2.bias", 1e-5)
        $a2 = [SdModelBuilder]::UnetAttention($g, $n2, $ctx, $heads, [int]$c, 768, "$tb.attn2")
        $h = $g.Add($h, $a2)

        $n3 = $g.LayerNorm($h, "$tb.norm3.weight", "$tb.norm3.bias", 1e-5)
        $proj = $g.Linear($n3, "$tb.ff.net.0.proj.weight", "$tb.ff.net.0.proj.bias", $c, [uint]($c * 8))
        $parts = [DmlTensorRef[]]@($g.Part($proj, 0, 2, 3), $g.Part($proj, 1, 2, 3))
        $geglu = $g.Mul($parts[0], $g.Gelu($parts[1]))
        $ff = $g.Linear($geglu, "$tb.ff.net.2.weight", "$tb.ff.net.2.bias", [uint]($c * 4), $c)
        $h = $g.Add($h, $ff)

        $h4 = $g.Permute($h, $xs, [uint[]]@(($c * $hw), 1, ($xs[3] * $c), $c))
        $h4 = $g.Conv2d($h4, "$p.proj_out.weight", "$p.proj_out.bias", $c, $c, 1, 1, 0, 0)
        return $g.Add($x, $h4)
    }

    static [DmlTensorRef] UnetAttention([DmlGraph] $g, [DmlTensorRef] $qSrc, [DmlTensorRef] $kvSrc, [int] $heads, [int] $qDim, [int] $kvDim, [string] $p) {
        $qLen = $qSrc.Spec.Sizes[2]
        $kvLen = $kvSrc.Spec.Sizes[2]
        $headDim = [uint]($qDim / $heads)
        $qProj = $g.Linear($qSrc, "$p.to_q.weight", $null, [uint]$qDim, [uint]$qDim)
        $kProj = $g.Linear($kvSrc, "$p.to_k.weight", $null, [uint]$kvDim, [uint]$qDim)
        $vProj = $g.Linear($kvSrc, "$p.to_v.weight", $null, [uint]$kvDim, [uint]$qDim)

        $q4 = $g.Permute($g.View($qProj, [uint[]]@(1, $qLen, [uint]$heads, $headDim)), [uint[]]@(1, [uint]$heads, $qLen, $headDim), [uint[]]@(($qLen * $qDim), $headDim, $qDim, 1))
        $k4 = $g.Permute($g.View($kProj, [uint[]]@(1, $kvLen, [uint]$heads, $headDim)), [uint[]]@(1, [uint]$heads, $kvLen, $headDim), [uint[]]@(($kvLen * $qDim), $headDim, $qDim, 1))
        $v4 = $g.Permute($g.View($vProj, [uint[]]@(1, $kvLen, [uint]$heads, $headDim)), [uint[]]@(1, [uint]$heads, $kvLen, $headDim), [uint[]]@(($kvLen * $qDim), $headDim, $qDim, 1))

        $scale = [float](1.0 / [Math]::Sqrt($headDim))
        $scores = $g.Gemm($q4, $k4, $null, $false, $true, $scale, 0.0)
        $probs = $g.SoftmaxLast($scores)
        $ctx4 = $g.Gemm($probs, $v4, $null, $false, $false, 1.0, 0.0)
        $ctxMerged = $g.Permute($ctx4, [uint[]]@(1, $qLen, [uint]$heads, $headDim), [uint[]]@(($qLen * $qDim), $headDim, ($qLen * $headDim), 1))
        $ctxFlat = $g.View($ctxMerged, [uint[]]@(1, 1, $qLen, [uint]$qDim))
        return $g.Linear($ctxFlat, "$p.to_out.0.weight", "$p.to_out.0.bias", [uint]$qDim, [uint]$qDim)
    }

    static [CompiledDmlGraph] CompileClipTextEncoder([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $weights) {
        $g = [DmlGraph]::new($ctx)
        $prefix = 'cond_stage_model.transformer.text_model'
        $inputIds = $g.Input('input_ids', [uint[]]@(1, 1, 1, 77), 3) # UINT32
        $causalMask = $g.Input('causal_mask', [uint[]]@(1, 1, 77, 77), 2) # F16
        $tokTable = $g.Weight("$prefix.embeddings.token_embedding.weight", [uint[]]@(1, 1, 49408, 768), 2)
        $posTable = $g.Weight("$prefix.embeddings.position_embedding.weight", [uint[]]@(1, 1, 77, 768), 2)

        $x = $g.Add($g.Gather($tokTable, $inputIds, 2, 1), $posTable)
        for ($l = 0; $l -lt 12; $l++) {
            $lp = "$prefix.encoder.layers.$l"
            $n1 = $g.LayerNorm($x, "$lp.layer_norm1.weight", "$lp.layer_norm1.bias", 1e-5)
            $attn = $g.MultiHeadAttention($n1, $n1, 12, 768, 768, "$lp.self_attn", $true, $true, $causalMask)
            $x = $g.Add($x, $attn)
            $n2 = $g.LayerNorm($x, "$lp.layer_norm2.weight", "$lp.layer_norm2.bias", 1e-5)
            $fc1 = $g.QuickGelu($g.Linear($n2, "$lp.mlp.fc1.weight", "$lp.mlp.fc1.bias", 768, 3072))
            $fc2 = $g.Linear($fc1, "$lp.mlp.fc2.weight", "$lp.mlp.fc2.bias", 3072, 768)
            $x = $g.Add($x, $fc2)
        }
        $out = $g.LayerNorm($x, "$prefix.final_layer_norm.weight", "$prefix.final_layer_norm.bias", 1e-5)
        $g.Outputs.Add($out)
        return $g.Compile($weights)
    }

    static [CompiledDmlGraph] CompileUnet([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $weights, [uint] $inChannels, [uint] $latentH, [uint] $latentW) {
        $g = [DmlGraph]::new($ctx)
        $p = 'model.diffusion_model'
        $xIn = $g.Input('sample', [uint[]]@(1, $inChannels, $latentH, $latentW), 2)
        $tSin = $g.Input('t_sin', [uint[]]@(1, 1, 1, 320), 2)
        $ctxIn = $g.Input('encoder_hidden_states', [uint[]]@(1, 1, 77, 768), 2)

        $tEmb = $g.Linear($tSin, "$p.time_embed.0.weight", "$p.time_embed.0.bias", 320, 1280)
        $tEmb = $g.Silu($tEmb)
        $tEmb = $g.Linear($tEmb, "$p.time_embed.2.weight", "$p.time_embed.2.bias", 1280, 1280)
        $tEmbSilu = $g.Silu($tEmb)

        $skips = [System.Collections.Generic.List[DmlTensorRef]]::new()
        $h = $g.Conv2d($xIn, "$p.input_blocks.0.0.weight", "$p.input_blocks.0.0.bias", $inChannels, 320, 3, 1, 1, 1)
        $skips.Add($h)

        $inSpecs = @(
            @(1, 320, 320, 1), @(2, 320, 320, 1), @(3, 320, 320, 2),
            @(4, 320, 640, 1), @(5, 640, 640, 1), @(6, 640, 640, 2),
            @(7, 640, 1280, 1), @(8, 1280, 1280, 1), @(9, 1280, 1280, 2),
            @(10, 1280, 1280, 0), @(11, 1280, 1280, 0)
        )
        foreach ($sp in $inSpecs) {
            $idx = $sp[0]; $ic = [uint]$sp[1]; $oc = [uint]$sp[2]; $kind = $sp[3]
            if ($kind -eq 2) {
                $h = $g.Conv2d($h, "$p.input_blocks.$idx.0.op.weight", "$p.input_blocks.$idx.0.op.bias", $ic, $oc, 3, 2, 1, 1)
            } else {
                $h = [SdModelBuilder]::ResBlock($g, $h, $tEmbSilu, "$p.input_blocks.$idx.0", $ic, $oc)
                if ($kind -eq 1) {
                    $h = [SdModelBuilder]::SpatialTransformer($g, $h, $ctxIn, "$p.input_blocks.$idx.1", $oc, 8)
                }
            }
            $skips.Add($h)
        }

        $h = [SdModelBuilder]::ResBlock($g, $h, $tEmbSilu, "$p.middle_block.0", 1280, 1280)
        $h = [SdModelBuilder]::SpatialTransformer($g, $h, $ctxIn, "$p.middle_block.1", 1280, 8)
        $h = [SdModelBuilder]::ResBlock($g, $h, $tEmbSilu, "$p.middle_block.2", 1280, 1280)

        $outSpecs = @(
            @(0, 1280, 1280, 1280, 0, 0), @(1, 1280, 1280, 1280, 0, 0), @(2, 1280, 1280, 1280, 0, 1),
            @(3, 1280, 1280, 1280, 1, 0), @(4, 1280, 1280, 1280, 1, 0), @(5, 1280, 640, 1280, 1, 2),
            @(6, 1280, 640, 640, 1, 0),  @(7, 640, 640, 640, 1, 0),   @(8, 640, 320, 640, 1, 2),
            @(9, 640, 320, 320, 1, 0),   @(10, 320, 320, 320, 1, 0),  @(11, 320, 320, 320, 1, 0)
        )
        foreach ($sp in $outSpecs) {
            $idx = $sp[0]; $hc = [uint]$sp[1]; $sc = [uint]$sp[2]; $oc = [uint]$sp[3]; $hasAttn = $sp[4]; $upSlot = $sp[5]
            $skip = $skips[$skips.Count - 1]
            $skips.RemoveAt($skips.Count - 1)
            $h = $g.Join([DmlTensorRef[]]@($h, $skip), 1)
            $h = [SdModelBuilder]::ResBlock($g, $h, $tEmbSilu, "$p.output_blocks.$idx.0", [uint]($hc + $sc), $oc)
            if ($hasAttn -eq 1) {
                $h = [SdModelBuilder]::SpatialTransformer($g, $h, $ctxIn, "$p.output_blocks.$idx.1", $oc, 8)
            }
            if ($upSlot -gt 0) {
                $h = $g.Upsample2x($h)
                $h = $g.Conv2d($h, "$p.output_blocks.$idx.$upSlot.conv.weight", "$p.output_blocks.$idx.$upSlot.conv.bias", $oc, $oc, 3, 1, 1, 1)
            }
        }

        $h = $g.Silu($g.GroupNorm($h, 32, "$p.out.0.weight", "$p.out.0.bias", 1e-5))
        $out = $g.Conv2d($h, "$p.out.2.weight", "$p.out.2.bias", 320, 4, 3, 1, 1, 1)
        $g.Outputs.Add($out)
        return $g.Compile($weights)
    }

    static [DmlTensorRef] VaeResBlock([DmlGraph] $g, [DmlTensorRef] $x, [string] $p, [uint] $inC, [uint] $outC) {
        $h = $g.Silu($g.GroupNorm($x, 32, "$p.norm1.weight", "$p.norm1.bias", 1e-6))
        $h = $g.Conv2d($h, "$p.conv1.weight", "$p.conv1.bias", $inC, $outC, 3, 1, 1, 1)
        $h = $g.Silu($g.GroupNorm($h, 32, "$p.norm2.weight", "$p.norm2.bias", 1e-6))
        $h = $g.Conv2d($h, "$p.conv2.weight", "$p.conv2.bias", $outC, $outC, 3, 1, 1, 1)
        $skip = if ($inC -ne $outC) {
            $g.Conv2d($x, "$p.nin_shortcut.weight", "$p.nin_shortcut.bias", $inC, $outC, 1, 1, 0, 0)
        } else { $x }
        return $g.Add($h, $skip)
    }

    static [DmlTensorRef] VaeMidAttention([DmlGraph] $g, [DmlTensorRef] $x, [string] $p, [uint] $c) {
        $xs = $x.Spec.Sizes
        $hw = [uint]($xs[2] * $xs[3])
        $h = $g.GroupNorm($x, 32, "$p.norm.weight", "$p.norm.bias", 1e-6)
        $q = $g.Conv2d($h, "$p.q.weight", "$p.q.bias", $c, $c, 1, 1, 0, 0)
        $k = $g.Conv2d($h, "$p.k.weight", "$p.k.bias", $c, $c, 1, 1, 0, 0)
        $v = $g.Conv2d($h, "$p.v.weight", "$p.v.bias", $c, $c, 1, 1, 0, 0)

        $qFlat = $g.Permute($g.View($q, [uint[]]@(1, $c, 1, $hw)), [uint[]]@(1, 1, $hw, $c), [uint[]]@(($c * $hw), ($c * $hw), 1, $hw))
        $kFlat = $g.Permute($g.View($k, [uint[]]@(1, $c, 1, $hw)), [uint[]]@(1, 1, $hw, $c), [uint[]]@(($c * $hw), ($c * $hw), 1, $hw))
        $vFlat = $g.Permute($g.View($v, [uint[]]@(1, $c, 1, $hw)), [uint[]]@(1, 1, $hw, $c), [uint[]]@(($c * $hw), ($c * $hw), 1, $hw))

        $scale = [float](1.0 / [Math]::Sqrt($c))
        $probs = $g.SoftmaxLast($g.Gemm($qFlat, $kFlat, $null, $false, $true, $scale, 0.0))
        $attn = $g.Gemm($probs, $vFlat, $null, $false, $false, 1.0, 0.0)
        $attn4d = $g.Permute($attn, $xs, [uint[]]@(($c * $hw), 1, ($xs[3] * $c), $c))
        $proj = $g.Conv2d($attn4d, "$p.proj_out.weight", "$p.proj_out.bias", $c, $c, 1, 1, 0, 0)
        return $g.Add($x, $proj)
    }

    static [CompiledDmlGraph] CompileVaeDecoder([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $weights, [uint] $latentH, [uint] $latentW) {
        $g = [DmlGraph]::new($ctx)
        $f = 'first_stage_model'
        $xIn = $g.Input('latent_sample', [uint[]]@(1, 4, $latentH, $latentW), 2)
        $h = $g.Conv2d($xIn, "$f.post_quant_conv.weight", "$f.post_quant_conv.bias", 4, 4, 1, 1, 0, 0)
        $h = $g.Conv2d($h, "$f.decoder.conv_in.weight", "$f.decoder.conv_in.bias", 4, 512, 3, 1, 1, 1)

        $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.decoder.mid.block_1", 512, 512)
        $h = [SdModelBuilder]::VaeMidAttention($g, $h, "$f.decoder.mid.attn_1", 512)
        $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.decoder.mid.block_2", 512, 512)

        $upSpecs = @(
            @(3, 512, 512, $true),
            @(2, 512, 512, $true),
            @(1, 512, 256, $true),
            @(0, 256, 128, $false)
        )
        foreach ($sp in $upSpecs) {
            $lvl = $sp[0]; $ic = [uint]$sp[1]; $oc = [uint]$sp[2]; $hasUp = [bool]$sp[3]
            $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.decoder.up.$lvl.block.0", $ic, $oc)
            $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.decoder.up.$lvl.block.1", $oc, $oc)
            $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.decoder.up.$lvl.block.2", $oc, $oc)
            if ($hasUp) {
                $h = $g.Upsample2x($h)
                $h = $g.Conv2d($h, "$f.decoder.up.$lvl.upsample.conv.weight", "$f.decoder.up.$lvl.upsample.conv.bias", $oc, $oc, 3, 1, 1, 1)
            }
        }
        $h = $g.Silu($g.GroupNorm($h, 32, "$f.decoder.norm_out.weight", "$f.decoder.norm_out.bias", 1e-6))
        $out = $g.Conv2d($h, "$f.decoder.conv_out.weight", "$f.decoder.conv_out.bias", 128, 3, 3, 1, 1, 1)
        $g.Outputs.Add($out)
        return $g.Compile($weights)
    }

    static [CompiledDmlGraph] CompileVaeEncoder([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $weights, [uint] $imgH, [uint] $imgW) {
        $g = [DmlGraph]::new($ctx)
        $f = 'first_stage_model'
        $xIn = $g.Input('sample', [uint[]]@(1, 3, $imgH, $imgW), 2)
        $h = $g.Conv2d($xIn, "$f.encoder.conv_in.weight", "$f.encoder.conv_in.bias", 3, 128, 3, 1, 1, 1)

        $downSpecs = @(
            @(0, 128, 128, $true),
            @(1, 128, 256, $true),
            @(2, 256, 512, $true),
            @(3, 512, 512, $false)
        )
        foreach ($sp in $downSpecs) {
            $lvl = $sp[0]; $ic = [uint]$sp[1]; $oc = [uint]$sp[2]; $hasDown = [bool]$sp[3]
            $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.encoder.down.$lvl.block.0", $ic, $oc)
            $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.encoder.down.$lvl.block.1", $oc, $oc)
            if ($hasDown) {
                $h = $g.Conv2d($h, "$f.encoder.down.$lvl.downsample.conv.weight", "$f.encoder.down.$lvl.downsample.conv.bias", $oc, $oc, 3, 2, 0, 1)
            }
        }
        $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.encoder.mid.block_1", 512, 512)
        $h = [SdModelBuilder]::VaeMidAttention($g, $h, "$f.encoder.mid.attn_1", 512)
        $h = [SdModelBuilder]::VaeResBlock($g, $h, "$f.encoder.mid.block_2", 512, 512)

        $h = $g.Silu($g.GroupNorm($h, 32, "$f.encoder.norm_out.weight", "$f.encoder.norm_out.bias", 1e-6))
        $h = $g.Conv2d($h, "$f.encoder.conv_out.weight", "$f.encoder.conv_out.bias", 512, 8, 3, 1, 1, 1)
        $h = $g.Conv2d($h, "$f.quant_conv.weight", "$f.quant_conv.bias", 8, 8, 1, 1, 0, 0)
        $g.Outputs.Add($g.Part($h, 0, 2, 1))        # the mean; the spread is not used
        return $g.Compile($weights)
    }

    static [DmlTensorRef] TaesdBlock([DmlGraph] $g, [DmlTensorRef] $x, [string] $p) {
        $h = $g.Relu($g.Conv2d($x, "$p.conv.0.weight", "$p.conv.0.bias", 64, 64, 3, 1, 1, 1))
        $h = $g.Relu($g.Conv2d($h, "$p.conv.2.weight", "$p.conv.2.bias", 64, 64, 3, 1, 1, 1))
        $h = $g.Conv2d($h, "$p.conv.4.weight", "$p.conv.4.bias", 64, 64, 3, 1, 1, 1)
        return $g.Relu($g.Add($h, $x))
    }

    static [CompiledDmlGraph] CompileTaesdDecoder([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $weights, [uint] $latentH, [uint] $latentW) {
        $g = [DmlGraph]::new($ctx)
        $xIn = $g.Input('latent_sample', [uint[]]@(1, 4, $latentH, $latentW), 2)
        $clamped = $g.LinearScale($g.Tanh($g.LinearScale($xIn, [float](1.0 / 3.0), 0.0)), 3.0, 0.0)
        $h = $g.Relu($g.Conv2d($clamped, 'taesd_dec.1.weight', 'taesd_dec.1.bias', 4, 64, 3, 1, 1, 1))
        foreach ($idx in @(3, 4, 5)) { $h = [SdModelBuilder]::TaesdBlock($g, $h, "taesd_dec.$idx") }
        $h = $g.Conv2d($g.Upsample2x($h), 'taesd_dec.7.weight', $null, 64, 64, 3, 1, 1, 1)
        foreach ($idx in @(8, 9, 10)) { $h = [SdModelBuilder]::TaesdBlock($g, $h, "taesd_dec.$idx") }
        $h = $g.Conv2d($g.Upsample2x($h), 'taesd_dec.12.weight', $null, 64, 64, 3, 1, 1, 1)
        foreach ($idx in @(13, 14, 15)) { $h = [SdModelBuilder]::TaesdBlock($g, $h, "taesd_dec.$idx") }
        $h = $g.Conv2d($g.Upsample2x($h), 'taesd_dec.17.weight', $null, 64, 64, 3, 1, 1, 1)
        $h = [SdModelBuilder]::TaesdBlock($g, $h, 'taesd_dec.18')
        $out = $g.Conv2d($h, 'taesd_dec.19.weight', 'taesd_dec.19.bias', 64, 3, 3, 1, 1, 1)
        $g.Outputs.Add($out)
        return $g.Compile($weights)
    }

    static [CompiledDmlGraph] CompileTaesdEncoder([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $weights, [uint] $imgH, [uint] $imgW) {
        $g = [DmlGraph]::new($ctx)
        $xIn = $g.Input('sample', [uint[]]@(1, 3, $imgH, $imgW), 2)
        $h = $g.Conv2d($xIn, 'taesd_enc.0.weight', 'taesd_enc.0.bias', 3, 64, 3, 1, 1, 1)
        $h = [SdModelBuilder]::TaesdBlock($g, $h, 'taesd_enc.1')
        $h = $g.Conv2d($h, 'taesd_enc.2.weight', $null, 64, 64, 3, 2, 1, 1)
        foreach ($idx in @(3, 4, 5)) { $h = [SdModelBuilder]::TaesdBlock($g, $h, "taesd_enc.$idx") }
        $h = $g.Conv2d($h, 'taesd_enc.6.weight', $null, 64, 64, 3, 2, 1, 1)
        foreach ($idx in @(7, 8, 9)) { $h = [SdModelBuilder]::TaesdBlock($g, $h, "taesd_enc.$idx") }
        $h = $g.Conv2d($h, 'taesd_enc.10.weight', $null, 64, 64, 3, 2, 1, 1)
        foreach ($idx in @(11, 12, 13)) { $h = [SdModelBuilder]::TaesdBlock($g, $h, "taesd_enc.$idx") }
        $out = $g.Conv2d($h, 'taesd_enc.14.weight', 'taesd_enc.14.bias', 64, 4, 3, 1, 1, 1)
        $g.Outputs.Add($out)
        return $g.Compile($weights)
    }
}

# ==============================================================================
# 7. Image I/O, Mask Preparation, Contextual Crop & Compositing
# ==============================================================================

class ImageBuffer {
    [int]    $Width
    [int]    $Height
    [byte[]] $Rgb # Packed RGB24, length = Width * Height * 3

    ImageBuffer([int] $w, [int] $h) {
        $this.Width = $w
        $this.Height = $h
        $this.Rgb = [byte[]]::new($w * $h * 3)
    }

    static [uint] Crc32([byte[]] $data, [int] $offset, [int] $len) {
        [long]$crc = 0xFFFFFFFFL
        for ($i = 0; $i -lt $len; $i++) {
            $crc = $crc -bxor [long]$data[$offset + $i]
            for ($b = 0; $b -lt 8; $b++) {
                if (($crc -band 1L) -ne 0L) { $crc = ($crc -shr 1) -bxor 0xEDB88320L }
                else { $crc = $crc -shr 1 }
            }
        }
        return [uint]($crc -bxor 0xFFFFFFFFL)
    }

    static [void] WriteBe32([System.IO.Stream] $s, [uint] $v) {
        $b = [byte[]]@(
            [byte](($v -shr 24) -band 0xFF),
            [byte](($v -shr 16) -band 0xFF),
            [byte](($v -shr 8) -band 0xFF),
            [byte]($v -band 0xFF)
        )
        $s.Write($b, 0, 4)
    }

    static [uint] ReadBe32([byte[]] $b, [int] $off) {
        return ([uint]$b[$off] -shl 24) -bor ([uint]$b[$off + 1] -shl 16) -bor ([uint]$b[$off + 2] -shl 8) -bor [uint]$b[$off + 3]
    }

    static [void] WritePngChunk([System.IO.Stream] $s, [string] $type, [byte[]] $payload) {
        [ImageBuffer]::WriteBe32($s, [uint]$payload.Length)
        $buf = [byte[]]::new(4 + $payload.Length)
        $tBytes = [System.Text.Encoding]::ASCII.GetBytes($type)
        [Array]::Copy($tBytes, 0, $buf, 0, 4)
        if ($payload.Length -gt 0) { [Array]::Copy($payload, 0, $buf, 4, $payload.Length) }
        $s.Write($buf, 0, $buf.Length)
        [ImageBuffer]::WriteBe32($s, [ImageBuffer]::Crc32($buf, 0, $buf.Length))
    }

    [void] Save([string] $path) {
        $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
        if ($ext -eq '.ppm') {
            $hdr = [System.Text.Encoding]::ASCII.GetBytes("P6`n$($this.Width) $($this.Height)`n255`n")
            $fs = [System.IO.File]::Create($path)
            try {
                $fs.Write($hdr, 0, $hdr.Length)
                $fs.Write($this.Rgb, 0, $this.Rgb.Length)
            } finally { $fs.Dispose() }
            return
        }
        if ($ext -eq '.bmp') {
            $stride = (($this.Width * 3 + 3) -band (-bnot 3))
            $imgSize = $stride * $this.Height
            $fileSize = 54 + $imgSize
            $out = [byte[]]::new($fileSize)
            $out[0] = [byte][char]'B'; $out[1] = [byte][char]'M'
            [Array]::Copy([BitConverter]::GetBytes($fileSize), 0, $out, 2, 4)
            [Array]::Copy([BitConverter]::GetBytes(54), 0, $out, 10, 4)
            [Array]::Copy([BitConverter]::GetBytes(40), 0, $out, 14, 4)
            [Array]::Copy([BitConverter]::GetBytes($this.Width), 0, $out, 18, 4)
            [Array]::Copy([BitConverter]::GetBytes($this.Height), 0, $out, 22, 4)
            $out[26] = 1; $out[28] = 24
            [Array]::Copy([BitConverter]::GetBytes($imgSize), 0, $out, 34, 4)
            for ($y = 0; $y -lt $this.Height; $y++) {
                $srcY = $this.Height - 1 - $y
                $dstRow = 54 + $y * $stride
                $srcRow = $srcY * $this.Width * 3
                for ($x = 0; $x -lt $this.Width; $x++) {
                    $out[$dstRow + $x * 3 + 0] = $this.Rgb[$srcRow + $x * 3 + 2]
                    $out[$dstRow + $x * 3 + 1] = $this.Rgb[$srcRow + $x * 3 + 1]
                    $out[$dstRow + $x * 3 + 2] = $this.Rgb[$srcRow + $x * 3 + 0]
                }
            }
            [System.IO.File]::WriteAllBytes($path, $out)
            return
        }

        # Standard PNG writer (RGB 8-bit, ZLib compressed)
        $fs = [System.IO.File]::Create($path)
        try {
            $sig = [byte[]]@(137, 80, 78, 71, 13, 10, 26, 10)
            $fs.Write($sig, 0, 8)
            $ihdr = [byte[]]::new(13)
            $wb = [BitConverter]::GetBytes([uint]$this.Width)
            $hb = [BitConverter]::GetBytes([uint]$this.Height)
            $ihdr[0] = $wb[3]; $ihdr[1] = $wb[2]; $ihdr[2] = $wb[1]; $ihdr[3] = $wb[0]
            $ihdr[4] = $hb[3]; $ihdr[5] = $hb[2]; $ihdr[6] = $hb[1]; $ihdr[7] = $hb[0]
            $ihdr[8] = 8; $ihdr[9] = 2 # 8-bit RGB
            [ImageBuffer]::WritePngChunk($fs, 'IHDR', $ihdr)

            $rowBytes = $this.Width * 3
            $raw = [byte[]]::new(($rowBytes + 1) * $this.Height)
            for ($y = 0; $y -lt $this.Height; $y++) {
                $raw[$y * ($rowBytes + 1)] = 0
                [Array]::Copy($this.Rgb, $y * $rowBytes, $raw, $y * ($rowBytes + 1) + 1, $rowBytes)
            }
            $ms = [System.IO.MemoryStream]::new()
            $zs = [System.IO.Compression.ZLibStream]::new($ms, [System.IO.Compression.CompressionLevel]::Fastest, $true)
            $zs.Write($raw, 0, $raw.Length)
            $zs.Dispose()
            [ImageBuffer]::WritePngChunk($fs, 'IDAT', $ms.ToArray())
            $ms.Dispose()
            [ImageBuffer]::WritePngChunk($fs, 'IEND', [byte[]]@())
        } finally {
            $fs.Dispose()
        }
    }

    static [byte] Paeth([int] $a, [int] $b, [int] $c) {
        $p = $a + $b - $c
        $pa = [Math]::Abs($p - $a)
        $pb = [Math]::Abs($p - $b)
        $pc = [Math]::Abs($p - $c)
        if ($pa -le $pb -and $pa -le $pc) { return [byte]$a }
        if ($pb -le $pc) { return [byte]$b }
        return [byte]$c
    }

    static [ImageBuffer] Load([string] $path) {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        if ($bytes.Length -ge 8 -and $bytes[0] -eq 137 -and $bytes[1] -eq 80 -and $bytes[2] -eq 78 -and $bytes[3] -eq 71) {
            $pos = 8
            $w = 0; $h = 0; $bitDepth = 0; $colorType = 0
            $idat = [System.IO.MemoryStream]::new()
            try {
                while ($pos + 12 -le $bytes.Length) {
                    [int]$len = [int][ImageBuffer]::ReadBe32($bytes, $pos)
                    $ctype = [System.Text.Encoding]::ASCII.GetString($bytes, $pos + 4, 4)
                    $dataPos = $pos + 8
                    if ($ctype -eq 'IHDR') {
                        $w = [int][ImageBuffer]::ReadBe32($bytes, $dataPos)
                        $h = [int][ImageBuffer]::ReadBe32($bytes, $dataPos + 4)
                        $bitDepth = [int]$bytes[$dataPos + 8]
                        $colorType = [int]$bytes[$dataPos + 9]
                        if ($bitDepth -ne 8 -or ($colorType -notin 0, 2, 6)) {
                            throw "Unsupported PNG format (bitDepth=$bitDepth, colorType=$colorType)."
                        }
                    } elseif ($ctype -eq 'IDAT') {
                        $idat.Write($bytes, $dataPos, $len)
                    } elseif ($ctype -eq 'IEND') {
                        break
                    }
                    $pos = $dataPos + $len + 4
                }
                $idat.Position = 0
                $decomp = [System.IO.MemoryStream]::new()
                $zs = [System.IO.Compression.ZLibStream]::new($idat, [System.IO.Compression.CompressionMode]::Decompress)
                $zs.CopyTo($decomp)
                $zs.Dispose()
                $raw = $decomp.ToArray()
                $decomp.Dispose()

                $bpp = if ($colorType -eq 0) { 1 } elseif ($colorType -eq 2) { 3 } else { 4 }
                $stride = $w * $bpp
                $unfiltered = [byte[]]::new($h * $stride)
                for ($y = 0; $y -lt $h; $y++) {
                    $f = [int]$raw[$y * ($stride + 1)]
                    $inRow = $y * ($stride + 1) + 1
                    $outRow = $y * $stride
                    for ($x = 0; $x -lt $stride; $x++) {
                        $v = [int]$raw[$inRow + $x]
                        $a = if ($x -ge $bpp) { [int]$unfiltered[$outRow + $x - $bpp] } else { 0 }
                        $b = if ($y -gt 0) { [int]$unfiltered[$outRow - $stride + $x] } else { 0 }
                        $c = if ($x -ge $bpp -and $y -gt 0) { [int]$unfiltered[$outRow - $stride + $x - $bpp] } else { 0 }
                        $recon = switch ($f) {
                            0 { $v }
                            1 { ($v + $a) -band 0xFF }
                            2 { ($v + $b) -band 0xFF }
                            3 { ($v + (($a + $b) -shr 1)) -band 0xFF }
                            4 { ($v + [int][ImageBuffer]::Paeth($a, $b, $c)) -band 0xFF }
                            default { throw "Unsupported PNG filter $f." }
                        }
                        $unfiltered[$outRow + $x] = [byte]$recon
                    }
                }
                $img = [ImageBuffer]::new($w, $h)
                for ($i = 0; $i -lt ($w * $h); $i++) {
                    if ($bpp -eq 1) {
                        $g = $unfiltered[$i]
                        $img.Rgb[$i * 3 + 0] = $g; $img.Rgb[$i * 3 + 1] = $g; $img.Rgb[$i * 3 + 2] = $g
                    } else {
                        $img.Rgb[$i * 3 + 0] = $unfiltered[$i * $bpp + 0]
                        $img.Rgb[$i * 3 + 1] = $unfiltered[$i * $bpp + 1]
                        $img.Rgb[$i * 3 + 2] = $unfiltered[$i * $bpp + 2]
                    }
                }
                return $img
            } finally { $idat.Dispose() }
        }
        if ($bytes.Length -ge 54 -and $bytes[0] -eq 66 -and $bytes[1] -eq 77) {
            $off = [BitConverter]::ToInt32($bytes, 10)
            $w = [BitConverter]::ToInt32($bytes, 18)
            $hRaw = [BitConverter]::ToInt32($bytes, 22)
            $topDown = $hRaw -lt 0
            $h = [Math]::Abs($hRaw)
            $bpp = [int]([BitConverter]::ToUInt16($bytes, 28) / 8)
            $stride = (($w * $bpp + 3) -band (-bnot 3))
            $img = [ImageBuffer]::new($w, $h)
            for ($y = 0; $y -lt $h; $y++) {
                $srcY = if ($topDown) { $y } else { $h - 1 - $y }
                for ($x = 0; $x -lt $w; $x++) {
                    $sIdx = $off + $srcY * $stride + $x * $bpp
                    $dIdx = ($y * $w + $x) * 3
                    $img.Rgb[$dIdx + 0] = $bytes[$sIdx + 2]
                    $img.Rgb[$dIdx + 1] = $bytes[$sIdx + 1]
                    $img.Rgb[$dIdx + 2] = $bytes[$sIdx + 0]
                }
            }
            return $img
        }
        throw "Unsupported image file format '$path' (supports PNG and 24/32-bit BMP)."
    }

    [ImageBuffer] ResizeBilinear([int] $newW, [int] $newH) {
        if ($newW -eq $this.Width -and $newH -eq $this.Height) {
            $copy = [ImageBuffer]::new($newW, $newH)
            [Array]::Copy($this.Rgb, 0, $copy.Rgb, 0, $this.Rgb.Length)
            return $copy
        }
        $dst = [ImageBuffer]::new($newW, $newH)
        for ($y = 0; $y -lt $newH; $y++) {
            $gy = ($y + 0.5) * ($this.Height / [double]$newH) - 0.5
            $y0 = [Math]::Clamp([int][Math]::Floor($gy), 0, $this.Height - 1)
            $y1 = [Math]::Clamp($y0 + 1, 0, $this.Height - 1)
            $fy = [Math]::Clamp($gy - $y0, 0.0, 1.0)
            for ($x = 0; $x -lt $newW; $x++) {
                $gx = ($x + 0.5) * ($this.Width / [double]$newW) - 0.5
                $x0 = [Math]::Clamp([int][Math]::Floor($gx), 0, $this.Width - 1)
                $x1 = [Math]::Clamp($x0 + 1, 0, $this.Width - 1)
                $fx = [Math]::Clamp($gx - $x0, 0.0, 1.0)
                for ($c = 0; $c -lt 3; $c++) {
                    $v00 = $this.Rgb[($y0 * $this.Width + $x0) * 3 + $c]
                    $v10 = $this.Rgb[($y0 * $this.Width + $x1) * 3 + $c]
                    $v01 = $this.Rgb[($y1 * $this.Width + $x0) * 3 + $c]
                    $v11 = $this.Rgb[($y1 * $this.Width + $x1) * 3 + $c]
                    $top = $v00 + ($v10 - $v00) * $fx
                    $bot = $v01 + ($v11 - $v01) * $fx
                    $dst.Rgb[($y * $newW + $x) * 3 + $c] = [byte][Math]::Clamp([Math]::Round($top + ($bot - $top) * $fy), 0, 255)
                }
            }
        }
        return $dst
    }

    [ImageBuffer] Crop([int] $x0, [int] $y0, [int] $cw, [int] $ch) {
        $out = [ImageBuffer]::new($cw, $ch)
        for ($y = 0; $y -lt $ch; $y++) {
            $sy = [Math]::Clamp($y0 + $y, 0, $this.Height - 1)
            if ($x0 -ge 0 -and ($x0 + $cw) -le $this.Width) { [Array]::Copy($this.Rgb, ($sy * $this.Width + $x0) * 3, $out.Rgb, $y * $cw * 3, $cw * 3); continue }
            for ($x = 0; $x -lt $cw; $x++) {   # past the edge: the edge pixel again
                $sx = [Math]::Clamp($x0 + $x, 0, $this.Width - 1)
                [Array]::Copy($this.Rgb, ($sy * $this.Width + $sx) * 3, $out.Rgb, ($y * $cw + $x) * 3, 3)
            }
        }
        return $out
    }

    [float[]] ToNchwFloat([bool] $zeroToOne) {
        $hw = $this.Width * $this.Height
        $res = [float[]]::new(3 * $hw)
        for ($i = 0; $i -lt $hw; $i++) {
            for ($c = 0; $c -lt 3; $c++) {
                $v = [float]$this.Rgb[$i * 3 + $c] / 255.0
                $res[$c * $hw + $i] = if ($zeroToOne) { $v } else { $v * 2.0 - 1.0 }
            }
        }
        return $res
    }

    static [ImageBuffer] FromNchwFloat([float[]] $planes, [int] $w, [int] $h, [bool] $zeroToOne) {
        $img = [ImageBuffer]::new($w, $h)
        $hw = $w * $h
        for ($i = 0; $i -lt $hw; $i++) {
            for ($c = 0; $c -lt 3; $c++) {
                $v = $planes[$c * $hw + $i]
                $scaled = if ($zeroToOne) { $v * 255.0 } else { ($v * 0.5 + 0.5) * 255.0 }
                $img.Rgb[$i * 3 + $c] = [byte][Math]::Clamp([Math]::Round($scaled), 0, 255)
            }
        }
        return $img
    }

    [float[]] ExtractGrayMask() {
        $n = $this.Width * $this.Height
        $m = [float[]]::new($n)
        for ($i = 0; $i -lt $n; $i++) {
            $m[$i] = [float]$this.Rgb[$i * 3] / 255.0
        }
        return $m
    }

    static [float[]] BlurMask([float[]] $mask, [int] $w, [int] $h, [int] $radius) {
        if ($radius -le 0) { return $mask }
        $tmp = [float[]]::new($w * $h)
        $dst = [float[]]::new($w * $h)
        $diam = 2 * $radius + 1
        for ($y = 0; $y -lt $h; $y++) {
            for ($x = 0; $x -lt $w; $x++) {
                [float]$sum = 0
                for ($dx = -$radius; $dx -le $radius; $dx++) {
                    $sx = [Math]::Clamp($x + $dx, 0, $w - 1)
                    $sum += $mask[$y * $w + $sx]
                }
                $tmp[$y * $w + $x] = $sum / $diam
            }
        }
        for ($y = 0; $y -lt $h; $y++) {
            for ($x = 0; $x -lt $w; $x++) {
                [float]$sum = 0
                for ($dy = -$radius; $dy -le $radius; $dy++) {
                    $sy = [Math]::Clamp($y + $dy, 0, $h - 1)
                    $sum += $tmp[$sy * $w + $x]
                }
                $dst[$y * $w + $x] = $sum / $diam
            }
        }
        return $dst
    }

    # 1 on the whole mask, falling to 0 within radius pixels outside it, so nothing under the mask shows through.
    static [float[]] RampMask([float[]] $mask, [int] $w, [int] $h, [int] $radius) {
        $n = $w * $h
        $near = [float[]]::new($n)
        $far = $radius + 1
        for ($y = 0; $y -lt $h; $y++) {
            $row = $y * $w
            $d = $far
            for ($x = 0; $x -lt $w; $x++) { $d = if ($mask[$row + $x] -ge 0.5) { 0 } else { [Math]::Min($far, $d + 1) }; $near[$row + $x] = $d }
            $d = $far
            for ($x = $w - 1; $x -ge 0; $x--) { $d = if ($mask[$row + $x] -ge 0.5) { 0 } else { [Math]::Min($far, $d + 1) }; if ($d -lt $near[$row + $x]) { $near[$row + $x] = $d } }
        }
        $dst = [float[]]::new($n)
        for ($y = 0; $y -lt $h; $y++) {
            $lo = [Math]::Max(0, $y - $radius); $hi = [Math]::Min($h - 1, $y + $radius)
            for ($x = 0; $x -lt $w; $x++) {
                $best = $far * $far
                for ($sy = $lo; $sy -le $hi; $sy++) {
                    $a = $near[$sy * $w + $x]; $b = $sy - $y
                    $q = $a * $a + $b * $b
                    if ($q -lt $best) { $best = $q }
                }
                $t = 1.0 - [Math]::Sqrt($best) / $far
                $dst[$y * $w + $x] = if ($t -le 0) { 0.0 } else { $t * $t * (3.0 - 2.0 * $t) }
            }
        }
        return $dst
    }

    # Room around the box in the model's own shape, so that nothing is squeezed. It may reach past the picture; those pixels count as unknown.
    static [int[]] ShapedWindow([int[]] $box, [int] $w, [int] $h, [int] $workW, [int] $workH) {
        $scale = [Math]::Max($box[2] / [double]$workW, $box[3] / [double]$workH)
        $scale = [Math]::Max($scale, [Math]::Min(1.0, [Math]::Max($w / [double]$workW, $h / [double]$workH)))
        $cw = [int][Math]::Ceiling($workW * $scale); $ch = [int][Math]::Ceiling($workH * $scale)
        $cx = $box[0] + [int][Math]::Floor(($box[2] - $cw) / 2); $cy = $box[1] + [int][Math]::Floor(($box[3] - $ch) / 2)
        $cx = [Math]::Clamp($cx, [Math]::Min(0, $w - $cw), [Math]::Max(0, $w - $cw)); $cy = [Math]::Clamp($cy, [Math]::Min(0, $h - $ch), [Math]::Max(0, $h - $ch))
        if ($cw -gt $w) { $cx = -[int][Math]::Floor(($cw - $w) / 2) }
        if ($ch -gt $h) { $cy = -[int][Math]::Floor(($ch - $h) / 2) }
        return @($cx, $cy, $cw, $ch)
    }

    static [int[]] MaskBoundingBox([float[]] $mask, [int] $w, [int] $h, [int] $pad) {
        $minX = $w; $minY = $h; $maxX = -1; $maxY = -1
        for ($y = 0; $y -lt $h; $y++) {
            for ($x = 0; $x -lt $w; $x++) {
                if ($mask[$y * $w + $x] -gt 0.01) {
                    if ($x -lt $minX) { $minX = $x }
                    if ($y -lt $minY) { $minY = $y }
                    if ($x -gt $maxX) { $maxX = $x }
                    if ($y -gt $maxY) { $maxY = $y }
                }
            }
        }
        if ($maxX -lt $minX) { return @(0, 0, $w, $h) }
        $x0 = [Math]::Max(0, $minX - $pad)
        $y0 = [Math]::Max(0, $minY - $pad)
        $x1 = [Math]::Min($w, $maxX + 1 + $pad)
        $y1 = [Math]::Min($h, $maxY + 1 + $pad)
        return @($x0, $y0, ($x1 - $x0), ($y1 - $y0))
    }

    static [void] CompositeInplace([ImageBuffer] $base, [ImageBuffer] $patch, [float[]] $mask, [int] $x0, [int] $y0) {
        for ($y = 0; $y -lt $patch.Height; $y++) {
            $by = $y0 + $y
            if ($by -lt 0 -or $by -ge $base.Height) { continue }
            for ($x = 0; $x -lt $patch.Width; $x++) {
                $bx = $x0 + $x
                if ($bx -lt 0 -or $bx -ge $base.Width) { continue }
                $a = [Math]::Clamp($mask[$by * $base.Width + $bx], 0.0, 1.0)
                $bIdx = ($by * $base.Width + $bx) * 3
                $pIdx = ($y * $patch.Width + $x) * 3
                for ($c = 0; $c -lt 3; $c++) {
                    $v = $base.Rgb[$bIdx + $c] * (1.0 - $a) + $patch.Rgb[$pIdx + $c] * $a
                    $base.Rgb[$bIdx + $c] = [byte][Math]::Clamp([Math]::Round($v), 0, 255)
                }
            }
        }
    }
}

# ==============================================================================
# 8. Diffusion Pipeline (Single-GPU Persistent Compilation & Execution)
# ==============================================================================

class DiffusionPipeline {
    [D3D12Context]   $Ctx
    [ClipTokenizer]  $Tokenizer
    [LcmScheduler]   $Scheduler
    [CompiledDmlGraph] $ClipGraph
    [CompiledDmlGraph] $UnetGraph
    [CompiledDmlGraph] $VaeDecGraph
    [CompiledDmlGraph] $VaeEncGraph
    [int] $UnetInChannels = 4
    [int] $LatentH = 64
    [int] $LatentW = 64
    [bool] $UseTaesdDec = $false
    [bool] $UseTaesdEnc = $false
    [byte[]] $CausalMaskBytes
    static [float] $VaeScale = 0.18215

    DiffusionPipeline([string] $ckptPath, [string] $tokDir, [string] $vaePath, [string] $taesdEncPath, [string] $taesdDecPath, [string] $loraPath, [float] $loraScale, [int] $width, [int] $height, [int] $adapterIndex, [bool] $needEncoder) {
        if (($width % 8) -ne 0 -or ($height % 8) -ne 0 -or $width -lt 8 -or $height -lt 8) {
            throw 'Width and Height must be positive multiples of 8.'
        }
        $this.LatentW = [int]($width / 8)
        $this.LatentH = [int]($height / 8)
        $this.Tokenizer = [ClipTokenizer]::new($tokDir)
        $this.Scheduler = [LcmScheduler]::new()
        $this.Ctx = [D3D12Context]::new($adapterIndex)

        $weights = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
        $ckpt = [SafeTensorFile]::new($ckptPath)
        try {
            $convInKey = 'model.diffusion_model.input_blocks.0.0.weight'
            if (-not $ckpt.Tensors.ContainsKey($convInKey)) { throw "Checkpoint missing '$convInKey'." }
            $this.UnetInChannels = [int]$ckpt.Tensors[$convInKey].Shape[1]
            if ($this.UnetInChannels -notin 4, 9) { throw "Unsupported SD1.5 UNet input channels: $($this.UnetInChannels)." }

            foreach ($k in $ckpt.Tensors.Keys) {
                if ($k.StartsWith('cond_stage_model.', [StringComparison]::Ordinal) -or
                    $k.StartsWith('model.diffusion_model.', [StringComparison]::Ordinal) -or
                    $k.StartsWith('first_stage_model.', [StringComparison]::Ordinal)) {
                    $weights[$k] = $ckpt.ReadAsHalfBytes($k)
                }
            }
        } finally {
            $ckpt.Dispose()
        }

        if (-not [string]::IsNullOrEmpty($vaePath)) {
            $vae = [SafeTensorFile]::new($vaePath)
            try {
                foreach ($k in $vae.Tensors.Keys) {
                    $normKey = if ($k.StartsWith('first_stage_model.', [StringComparison]::Ordinal)) { $k } else { 'first_stage_model.' + $k }
                    $weights[$normKey] = $vae.ReadAsHalfBytes($k)
                }
            } finally { $vae.Dispose() }
        }

        if (-not [string]::IsNullOrEmpty($loraPath)) {
            $null = [LoraMerger]::Merge($loraPath, $loraScale, $weights)
        }

        if (-not [string]::IsNullOrEmpty($taesdDecPath)) {
            $td = [SafeTensorFile]::new($taesdDecPath)
            try {
                foreach ($k in $td.Tensors.Keys) {
                    $s = $k -replace '^(decoder\.layers\.|decoder\.)', ''
                    $weights['taesd_dec.' + $s] = $td.ReadAsHalfBytes($k)
                }
                $this.UseTaesdDec = $true
            } finally { $td.Dispose() }
        }
        if (-not [string]::IsNullOrEmpty($taesdEncPath)) {
            $te = [SafeTensorFile]::new($taesdEncPath)
            try {
                foreach ($k in $te.Tensors.Keys) {
                    $s = $k -replace '^(encoder\.layers\.|encoder\.)', ''
                    $weights['taesd_enc.' + $s] = $te.ReadAsHalfBytes($k)
                }
                $this.UseTaesdEnc = $true
            } finally { $te.Dispose() }
        }

        $maskF = [float[]]::new(77 * 77)
        for ($q = 0; $q -lt 77; $q++) {
            for ($k = 0; $k -lt 77; $k++) {
                $maskF[$q * 77 + $k] = if ($k -gt $q) { [float]-10000.0 } else { [float]0.0 }
            }
        }
        $this.CausalMaskBytes = [SafeTensorFile]::FloatsToHalfBytes($maskF)

        $this.ClipGraph = [SdModelBuilder]::CompileClipTextEncoder($this.Ctx, $weights)
        $this.UnetGraph = [SdModelBuilder]::CompileUnet($this.Ctx, $weights, [uint]$this.UnetInChannels, [uint]$this.LatentH, [uint]$this.LatentW)
        $this.VaeDecGraph = if ($this.UseTaesdDec) {
            [SdModelBuilder]::CompileTaesdDecoder($this.Ctx, $weights, [uint]$this.LatentH, [uint]$this.LatentW)
        } else {
            [SdModelBuilder]::CompileVaeDecoder($this.Ctx, $weights, [uint]$this.LatentH, [uint]$this.LatentW)
        }
        if ($needEncoder -or $this.UnetInChannels -eq 9) {
            $this.VaeEncGraph = if ($this.UseTaesdEnc) {
                [SdModelBuilder]::CompileTaesdEncoder($this.Ctx, $weights, [uint]$height, [uint]$width)
            } else {
                [SdModelBuilder]::CompileVaeEncoder($this.Ctx, $weights, [uint]$height, [uint]$width)
            }
        }
    }

    [byte[]] EncodePrompt([string] $prompt) {
        $tokens = $this.Tokenizer.Tokenize($prompt)
        $idBytes = [byte[]]::new(77 * 4)
        for ($i = 0; $i -lt 77; $i++) {
            [Array]::Copy([BitConverter]::GetBytes([uint]$tokens[$i]), 0, $idBytes, $i * 4, 4)
        }
        $inMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
        $inMap['input_ids'] = $idBytes
        $inMap['causal_mask'] = $this.CausalMaskBytes
        $this.ClipGraph.Run($inMap)
        return $this.ClipGraph.ReadOutput(0)
    }

    [float[]] EncodeImage([ImageBuffer] $img) {
        $rgbF = $img.ToNchwFloat($this.UseTaesdEnc)
        $inMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
        $inMap['sample'] = [SafeTensorFile]::FloatsToHalfBytes($rgbF)
        $this.VaeEncGraph.Run($inMap)
        $raw = $this.VaeEncGraph.ReadOutput(0)
        $lat = [SafeTensorFile]::HalfBytesToFloats($raw, 4 * $this.LatentH * $this.LatentW)
        for ($i = 0; $i -lt $lat.Length; $i++) { $lat[$i] *= [DiffusionPipeline]::VaeScale }
        return $lat
    }

    [ImageBuffer] DecodeLatents([float[]] $latents) {
        $unscaled = [float[]]::new($latents.Length)
        for ($i = 0; $i -lt $latents.Length; $i++) { $unscaled[$i] = $latents[$i] / [DiffusionPipeline]::VaeScale }
        $inMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
        $inMap['latent_sample'] = [SafeTensorFile]::FloatsToHalfBytes($unscaled)
        $this.VaeDecGraph.Run($inMap)
        $w = $this.LatentW * 8; $h = $this.LatentH * 8
        $raw = $this.VaeDecGraph.ReadOutput(0)
        $rgbF = [SafeTensorFile]::HalfBytesToFloats($raw, 3 * $h * $w)
        return [ImageBuffer]::FromNchwFloat($rgbF, $w, $h, $this.UseTaesdDec)
    }

    [ImageBuffer] Generate([string] $prompt, [ImageBuffer] $initImg, [float[]] $pixelMask, [int] $steps, [int] $seed, [float] $strength, [int] $maskBlur, [int] $ctxPad, [bool] $inpaintFullRes, [int] $outLeft, [int] $outTop, [int] $outRight, [int] $outBottom, [int] $overlap) {
        $workW = $this.LatentW * 8
        $workH = $this.LatentH * 8
        $promptBytes = $this.EncodePrompt($prompt)

        if ($null -eq $initImg) {
            $latents = $this.Scheduler.GenerateInitialLatents(4, $this.LatentH, $this.LatentW, $seed)
            $timesteps = $this.Scheduler.GenerateTimesteps($steps, 50)
            $rng = if ($seed -ge 0) { [Random]::new($seed + 1) } else { [Random]::new() }
            for ($i = 0; $i -lt $steps; $i++) {
                $t = $timesteps[$i]
                $nextT = if ($i -lt ($steps - 1)) { $timesteps[$i + 1] } else { 0 }
                $inMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
                $inMap['sample'] = [SafeTensorFile]::FloatsToHalfBytes($latents)
                $inMap['t_sin'] = [SafeTensorFile]::FloatsToHalfBytes([LcmScheduler]::TimestepEmbedding($t, 320))
                $inMap['encoder_hidden_states'] = $promptBytes
                $this.UnetGraph.Run($inMap)
                $eps = [SafeTensorFile]::HalfBytesToFloats($this.UnetGraph.ReadOutput(0), $latents.Length)
                $latents = $this.Scheduler.Step($eps, $t, $latents, $nextT, ($i -eq ($steps - 1)), $rng)
            }
            return $this.DecodeLatents($latents)
        }

        # Handle Outpainting canvas expansion if any padding > 0
        $baseImg = $initImg
        $baseMask = $pixelMask
        if ($outLeft -gt 0 -or $outTop -gt 0 -or $outRight -gt 0 -or $outBottom -gt 0) {
            $newW = $initImg.Width + $outLeft + $outRight
            $newH = $initImg.Height + $outTop + $outBottom
            $expanded = [ImageBuffer]::new($newW, $newH)
            $expMask = [float[]]::new($newW * $newH)
            for ($y = 0; $y -lt $newH; $y++) {
                $sy = [Math]::Clamp($y - $outTop, 0, $initImg.Height - 1)
                for ($x = 0; $x -lt $newW; $x++) {
                    $sx = [Math]::Clamp($x - $outLeft, 0, $initImg.Width - 1)
                    $inside = ($x -ge $outLeft -and $x -lt ($outLeft + $initImg.Width) -and $y -ge $outTop -and $y -lt ($outTop + $initImg.Height))
                    $dOff = ($y * $newW + $x) * 3
                    $sOff = ($sy * $initImg.Width + $sx) * 3
                    $expanded.Rgb[$dOff + 0] = $initImg.Rgb[$sOff + 0]
                    $expanded.Rgb[$dOff + 1] = $initImg.Rgb[$sOff + 1]
                    $expanded.Rgb[$dOff + 2] = $initImg.Rgb[$sOff + 2]
                    $expMask[$y * $newW + $x] = if ($inside) {
                        if ($null -ne $pixelMask) { $pixelMask[$sy * $initImg.Width + $sx] } else { [float]0.0 }
                    } else { [float]1.0 }
                    # A strip of the old picture beside each new side is painted again, or the old edge stays visible
                    if ($inside -and (($outLeft -gt 0 -and $x -lt $outLeft + $overlap) -or ($outRight -gt 0 -and $x -ge $outLeft + $initImg.Width - $overlap) -or ($outTop -gt 0 -and $y -lt $outTop + $overlap) -or ($outBottom -gt 0 -and $y -ge $outTop + $initImg.Height - $overlap))) { $expMask[$y * $newW + $x] = [float]1.0 }
                }
            }
            $baseImg = $expanded
            $baseMask = $expMask
        }

        if ($null -eq $baseMask) {
            # Image-to-Image
            $resized = $baseImg.ResizeBilinear($workW, $workH)
            $initLatents = $this.EncodeImage($resized)
            $timesteps = $this.Scheduler.GenerateTimesteps($steps, 50)
            $startStep = [Math]::Clamp([int][Math]::Floor((1.0 - $strength) * $steps), 0, $steps - 1)
            $noise = $this.Scheduler.GenerateInitialLatents(4, $this.LatentH, $this.LatentW, $seed)
            $latents = if ($strength -ge 0.999) { $noise } else { $this.Scheduler.AddNoise($initLatents, $noise, $timesteps[$startStep]) }
            $rng = if ($seed -ge 0) { [Random]::new($seed + 1) } else { [Random]::new() }
            for ($i = $startStep; $i -lt $steps; $i++) {
                $t = $timesteps[$i]
                $nextT = if ($i -lt ($steps - 1)) { $timesteps[$i + 1] } else { 0 }
                $inMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
                $inMap['sample'] = [SafeTensorFile]::FloatsToHalfBytes($latents)
                $inMap['t_sin'] = [SafeTensorFile]::FloatsToHalfBytes([LcmScheduler]::TimestepEmbedding($t, 320))
                $inMap['encoder_hidden_states'] = $promptBytes
                $this.UnetGraph.Run($inMap)
                $eps = [SafeTensorFile]::HalfBytesToFloats($this.UnetGraph.ReadOutput(0), $latents.Length)
                $latents = $this.Scheduler.Step($eps, $t, $latents, $nextT, ($i -eq ($steps - 1)), $rng)
            }
            return $this.DecodeLatents($latents)
        }

        # Inpainting / Outpainting. The whole mask is painted; the feather lies outside it, and the model paints that strip too.
        $featheredMask = [ImageBuffer]::RampMask($baseMask, $baseImg.Width, $baseImg.Height, $maskBlur)
        $box = if ($inpaintFullRes) { [ImageBuffer]::MaskBoundingBox($featheredMask, $baseImg.Width, $baseImg.Height, $ctxPad) } else { @(0, 0, $baseImg.Width, $baseImg.Height) }
        $win = [ImageBuffer]::ShapedWindow($box, $baseImg.Width, $baseImg.Height, $workW, $workH)
        $cropX = $win[0]; $cropY = $win[1]; $cropW = $win[2]; $cropH = $win[3]
        $cropImg = $baseImg.Crop($cropX, $cropY, $cropW, $cropH).ResizeBilinear($workW, $workH)

        # A latent cell is 8 by 8 pixels. If any of them is to be painted, or unknown, the whole cell is.
        $latentMask = [float[]]::new($this.LatentH * $this.LatentW)
        for ($y = 0; $y -lt $cropH; $y++) {
            $by = $cropY + $y
            $ly = [Math]::Min($this.LatentH - 1, [int][Math]::Floor($y * $this.LatentH / [double]$cropH))
            for ($x = 0; $x -lt $cropW; $x++) {
                $bx = $cropX + $x
                $out = $by -lt 0 -or $bx -lt 0 -or $by -ge $baseImg.Height -or $bx -ge $baseImg.Width
                if ($out -or $featheredMask[$by * $baseImg.Width + $bx] -gt 0) {
                    $latentMask[$ly * $this.LatentW + [Math]::Min($this.LatentW - 1, [int][Math]::Floor($x * $this.LatentW / [double]$cropW))] = [float]1.0
                }
            }
        }
        $hwLat = $this.LatentH * $this.LatentW

        $initLatents = $this.EncodeImage($cropImg)
        $maskedLatents = $null
        if ($this.UnetInChannels -eq 9) {
            $maskedImg = [ImageBuffer]::new($workW, $workH)
            for ($i = 0; $i -lt ($workW * $workH); $i++) {
                if ($latentMask[[int][Math]::Floor($i / $workW / 8) * $this.LatentW + [int][Math]::Floor(($i % $workW) / 8)] -le 0.5) {
                    $maskedImg.Rgb[$i * 3 + 0] = $cropImg.Rgb[$i * 3 + 0]
                    $maskedImg.Rgb[$i * 3 + 1] = $cropImg.Rgb[$i * 3 + 1]
                    $maskedImg.Rgb[$i * 3 + 2] = $cropImg.Rgb[$i * 3 + 2]
                } else {
                    $maskedImg.Rgb[$i * 3 + 0] = 127
                    $maskedImg.Rgb[$i * 3 + 1] = 127
                    $maskedImg.Rgb[$i * 3 + 2] = 127
                }
            }
            $maskedLatents = $this.EncodeImage($maskedImg)
        }

        $timesteps = $this.Scheduler.GenerateTimesteps($steps, 50)
        $startStep = if ($this.UnetInChannels -eq 9 -or $strength -ge 0.999) { 0 } else { [Math]::Clamp([int][Math]::Floor((1.0 - $strength) * $steps), 0, $steps - 1) }
        $noise = $this.Scheduler.GenerateInitialLatents(4, $this.LatentH, $this.LatentW, $seed)
        $latents = if ($this.UnetInChannels -eq 9) {
            $noise
        } else {
            $baseNoise = if ($strength -ge 0.999) { $noise } else { $this.Scheduler.AddNoise($initLatents, $noise, $timesteps[$startStep]) }
            # Kept cells start at the same noise as the rest. Clean ones would look far too strong to the model.
            $keptNoisy = $this.Scheduler.AddNoise($initLatents, $noise, $timesteps[$startStep])
            $blended = [float[]]::new($baseNoise.Length)
            for ($c = 0; $c -lt 4; $c++) {
                for ($p = 0; $p -lt $hwLat; $p++) {
                    $idx = $c * $hwLat + $p
                    $blended[$idx] = if ($latentMask[$p] -gt 0.5) { $baseNoise[$idx] } else { $keptNoisy[$idx] }
                }
            }
            $blended
        }

        $rng = if ($seed -ge 0) { [Random]::new($seed + 1) } else { [Random]::new() }
        for ($i = $startStep; $i -lt $steps; $i++) {
            $t = $timesteps[$i]
            $nextT = if ($i -lt ($steps - 1)) { $timesteps[$i + 1] } else { 0 }
            $unetSample = if ($this.UnetInChannels -eq 9) {
                $cat = [float[]]::new(9 * $hwLat)
                [Array]::Copy($latents, 0, $cat, 0, 4 * $hwLat)
                [Array]::Copy($latentMask, 0, $cat, 4 * $hwLat, $hwLat)
                [Array]::Copy($maskedLatents, 0, $cat, 5 * $hwLat, 4 * $hwLat)
                $cat
            } else { $latents }

            $inMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
            $inMap['sample'] = [SafeTensorFile]::FloatsToHalfBytes($unetSample)
            $inMap['t_sin'] = [SafeTensorFile]::FloatsToHalfBytes([LcmScheduler]::TimestepEmbedding($t, 320))
            $inMap['encoder_hidden_states'] = $promptBytes
            $this.UnetGraph.Run($inMap)
            $eps = [SafeTensorFile]::HalfBytesToFloats($this.UnetGraph.ReadOutput(0), $latents.Length)
            $stepOut = $this.Scheduler.Step($eps, $t, $latents, $nextT, ($i -eq ($steps - 1)), $rng)

            if ($this.UnetInChannels -eq 9) {
                $latents = $stepOut
            } else {
                $refLat = if ($i -eq ($steps - 1)) { $initLatents } else {
                    $n2 = $this.Scheduler.GenerateInitialLatents(4, $this.LatentH, $this.LatentW, $seed + 100 + $i)
                    $this.Scheduler.AddNoise($initLatents, $n2, $nextT)
                }
                for ($c = 0; $c -lt 4; $c++) {
                    for ($p = 0; $p -lt $hwLat; $p++) {
                        $idx = $c * $hwLat + $p
                        $latents[$idx] = if ($latentMask[$p] -gt 0.5) { $stepOut[$idx] } else { $refLat[$idx] }
                    }
                }
            }
        }

        $decoded = $this.DecodeLatents($latents).ResizeBilinear($cropW, $cropH)
        $finalImg = [ImageBuffer]::new($baseImg.Width, $baseImg.Height)
        [Array]::Copy($baseImg.Rgb, 0, $finalImg.Rgb, 0, $baseImg.Rgb.Length)
        [ImageBuffer]::CompositeInplace($finalImg, $decoded, $featheredMask, $cropX, $cropY)
        return $finalImg
    }

    [void] Dispose() {
        if ($null -ne $this.VaeEncGraph) { $this.VaeEncGraph.Dispose() }
        if ($null -ne $this.VaeDecGraph) { $this.VaeDecGraph.Dispose() }
        if ($null -ne $this.UnetGraph) { $this.UnetGraph.Dispose() }
        if ($null -ne $this.ClipGraph) { $this.ClipGraph.Dispose() }
        if ($null -ne $this.Ctx) { $this.Ctx.Dispose() }
    }
}

# ==============================================================================
# 9. Portable Self-Test & Entrypoint
# ==============================================================================

function Invoke-PortableSelfTest {
    $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ('sd_test_' + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $tmpDir
    try {
        # 1. Safetensors write + parse + LoraMerger check
        $w0 = [float[]]@(1.0, 2.0, 3.0, 4.0)
        $wBytes = [SafeTensorFile]::FloatsToHalfBytes($w0)
        $hdrObj = '{"model.diffusion_model.input_blocks.0.0.weight":{"dtype":"F16","shape":[1,4,1,1],"data_offsets":[0,8]}}'
        $hdrBytes = [System.Text.Encoding]::UTF8.GetBytes($hdrObj)
        $sfPath = Join-Path $tmpDir 'test.safetensors'
        $fs = [System.IO.File]::Create($sfPath)
        $fs.Write([BitConverter]::GetBytes([long]$hdrBytes.Length), 0, 8)
        $fs.Write($hdrBytes, 0, $hdrBytes.Length)
        $fs.Write($wBytes, 0, 8)
        $fs.Dispose()

        $st = [SafeTensorFile]::new($sfPath)
        $rt = $st.ReadAsFloat32('model.diffusion_model.input_blocks.0.0.weight')
        $st.Dispose()
        if ($rt.Length -ne 4 -or $rt[0] -ne 1.0 -or $rt[3] -ne 4.0) { throw 'Safetensors round-trip failed.' }

        # 2. LoRA merge check
        $downBytes = [SafeTensorFile]::FloatsToHalfBytes([float[]]@(1.0, 0.5, 0.0, 1.0))
        $upBytes = [SafeTensorFile]::FloatsToHalfBytes([float[]]@(2.0, 1.0))
        $alphaBytes = [SafeTensorFile]::FloatsToHalfBytes([float[]]@(2.0))
        $loraHdr = '{"unet.conv_in.lora.down.weight":{"dtype":"F16","shape":[2,2,1,1],"data_offsets":[0,8]},"unet.conv_in.lora.up.weight":{"dtype":"F16","shape":[1,2,1,1],"data_offsets":[8,12]},"unet.conv_in.alpha":{"dtype":"F16","shape":[1],"data_offsets":[12,14]}}'
        $lhBytes = [System.Text.Encoding]::UTF8.GetBytes($loraHdr)
        $loraFile = Join-Path $tmpDir 'lora.safetensors'
        $fs2 = [System.IO.File]::Create($loraFile)
        $fs2.Write([BitConverter]::GetBytes([long]$lhBytes.Length), 0, 8)
        $fs2.Write($lhBytes, 0, $lhBytes.Length)
        $fs2.Write($downBytes, 0, 8)
        $fs2.Write($upBytes, 0, 4)
        $fs2.Write($alphaBytes, 0, 2)
        $fs2.Dispose()

        $weightsMap = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
        $weightsMap['model.diffusion_model.input_blocks.0.0.weight'] = [SafeTensorFile]::FloatsToHalfBytes([float[]]@(0.0, 0.0))
        $merged = [LoraMerger]::Merge($loraFile, 1.0, $weightsMap)
        if ($merged -ne 1) { throw "Expected 1 merged LoRA tensor; got $merged." }
        $mergedF = [SafeTensorFile]::HalfBytesToFloats($weightsMap['model.diffusion_model.input_blocks.0.0.weight'], 2)
        if ([Math]::Abs($mergedF[0] - 2.0) -gt 1e-3 -or [Math]::Abs($mergedF[1] - 2.0) -gt 1e-3) {
            throw "LoRA math mismatch: $($mergedF[0]), $($mergedF[1])"
        }

        # 3. CLIP tokenizer check
        $tokDir = Join-Path $tmpDir 'tok'
        $null = New-Item -ItemType Directory -Path $tokDir
        [System.IO.File]::WriteAllText((Join-Path $tokDir 'vocab.json'), '{"<|startoftext|>":49406,"<|endoftext|>":49407,"hello</w>":10,"wo":11,"rld</w>":12,"world</w>":13}')
        [System.IO.File]::WriteAllText((Join-Path $tokDir 'merges.txt'), "#version: 0.2`nh e`nhe l`nhel l`nhell o</w>`nw o`nr l`nrl d</w>`nwo rld</w>")
        $tok = [ClipTokenizer]::new($tokDir)
        $ids = $tok.Tokenize('Hello world')
        if ($ids.Length -ne 77 -or $ids[0] -ne 49406 -or $ids[1] -ne 10 -or $ids[2] -ne 13 -or $ids[3] -ne 49407) {
            throw "Tokenizer output mismatch: $($ids[0..4] -join ',')"
        }

        # 4. LCM scheduler + timestep embedding + image/mask/crop/composite + PNG round-trip check
        $sched = [LcmScheduler]::new()
        $ts = $sched.GenerateTimesteps(6, 50)
        $lat = $sched.GenerateInitialLatents(4, 8, 8, 42)
        $eps = [float[]]::new($lat.Length)
        $stepped = $sched.Step($eps, $ts[0], $lat, $ts[1], $false, [Random]::new(43))
        $tEmb = [LcmScheduler]::TimestepEmbedding(999, 320)
        if ($ts.Length -ne 6 -or $stepped.Length -ne $lat.Length -or $tEmb.Length -ne 320) { throw 'Scheduler step check failed.' }

        $img = [ImageBuffer]::new(16, 16)
        $img.Rgb[0] = 200; $img.Rgb[1] = 100; $img.Rgb[2] = 50
        $pngPath = Join-Path $tmpDir 'test.png'
        $img.Save($pngPath)
        $loaded = [ImageBuffer]::Load($pngPath)
        if ($loaded.Width -ne 16 -or $loaded.Rgb[0] -ne 200 -or $loaded.Rgb[1] -ne 100 -or $loaded.Rgb[2] -ne 50) {
            throw 'PNG save/load round-trip failed.'
        }
        $rawMask = [float[]]::new(16 * 16)
        $rawMask[8 * 16 + 8] = 1.0
        $blurred = [ImageBuffer]::BlurMask($rawMask, 16, 16, 1)
        $bbox = [ImageBuffer]::MaskBoundingBox($blurred, 16, 16, 2)
        if ($bbox.Length -ne 4 -or $bbox[2] -lt 3 -or $bbox[3] -lt 3) { throw 'Mask bounding box check failed.' }
        $patch = [ImageBuffer]::new($bbox[2], $bbox[3])
        $patch.Rgb[0] = 10; $patch.Rgb[1] = 20; $patch.Rgb[2] = 30
        [ImageBuffer]::CompositeInplace($loaded, $patch, $blurred, $bbox[0], $bbox[1])

        Write-Output "PORTABLE_SELF_TEST_PASS: safetensors=ok lora_merge=$merged tok=$($ids[0..3] -join ',') steps=$($ts -join ',') bbox=$($bbox -join 'x') png=ok"
    } finally {
        if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force }
    }
}

if ($SelfTest) {
    Invoke-PortableSelfTest
    return
}

if (-not [string]::IsNullOrEmpty($Checkpoint)) {
    if ([string]::IsNullOrEmpty($TokenizerDir)) {
        $TokenizerDir = Join-Path (Split-Path -Parent $Checkpoint) 'tokenizer'
    }
    $initBuf = if (-not [string]::IsNullOrEmpty($InitImage)) { [ImageBuffer]::Load($InitImage) } else { $null }
    $maskArr = if (-not [string]::IsNullOrEmpty($MaskImage)) { ([ImageBuffer]::Load($MaskImage)).ExtractGrayMask() } else { $null }
    $pipe = [DiffusionPipeline]::new(
        $Checkpoint, $TokenizerDir, $VaePath, $TaesdEncoderPath, $TaesdDecoderPath,
        $LoraPath, $LoraScale, $Width, $Height, $AdapterIndex, ($null -ne $initBuf)
    )
    try {
        $result = $pipe.Generate(
            $Prompt, $initBuf, $maskArr, $Steps, $Seed, $Strength,
            $MaskBlur, $ContextPadding, [bool]$InpaintFullRes,
            $OutpaintLeft, $OutpaintTop, $OutpaintRight, $OutpaintBottom, $OutpaintOverlap
        )
        $result.Save($OutputPath)
        Write-Output "Generated $OutputPath ($($result.Width)x$($result.Height)) on $($pipe.Ctx.AdapterInfo.Name)"
    } finally {
        $pipe.Dispose()
    }
}
