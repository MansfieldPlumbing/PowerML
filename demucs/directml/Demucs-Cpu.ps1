<#
.SYNOPSIS
Splits a song into six stems (drums, bass, other, vocals, guitar, piano) on the CPU. No Python, no TensorRT.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Demucs-Cpu.ps1 -Song "song.mp3" -Weights ".\models\5c90dfd2.safetensors"
.DESCRIPTION
The first run writes the model next to this script from the weights you point it at (6 s), and downloads ONNX Runtime 1.32 (about 185 MB)
from nuget.org into an onnxruntime folder beside it. Nothing is installed system wide. Needs PowerShell 7.4 or later and about 6 GB of free memory.
Weights: the author's 5c90dfd2.safetensors (55 MB, huggingface.co/adefossez/HTDemucs-6s).
#>
#requires -Version 7.4
param(
    [Parameter(Mandatory)][string]$Song,
    [string]$Weights,
    [string]$OutDir,
    [string]$Model,
    [int]$Threads = 0
)
$ErrorActionPreference = 'Stop'
# ---- native calls (from StableDiffusion.ps1) ----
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

# ---- reading songs ----
# Reads any song Windows can decode (MP3, FLAC, M4A, WAV) through Media Foundation, or a WAV file directly.
# Always hands back 44.1 kHz stereo as interleaved 32 bit floats.
class SongFile {
    static [float[]] Read([string] $Path) {
        $head = [byte[]]::new(12)
        $fs = [System.IO.File]::OpenRead($Path)
        try { $null = $fs.Read($head, 0, 12) } finally { $fs.Dispose() }
        if ([Text.Encoding]::ASCII.GetString($head, 0, 4) -eq 'RIFF') {
            $wav = [SongFile]::ReadWav($Path)
            if ($null -ne $wav) { return $wav }
        }
        if (-not $global:IsWindows) { throw "Only 44.1 kHz stereo WAV files can be read away from Windows: $Path" }
        return [SongFile]::ReadMediaFoundation($Path)
    }

    # returns null when the file is a WAV that needs converting
    static [float[]] ReadWav([string] $Path) {
        $b = [System.IO.File]::ReadAllBytes($Path)
        [long]$p = 12; [int]$format = 0; [int]$bits = 0; [int]$chan = 0; [int]$rate = 0
        while ($p + 8 -le $b.Length) {
            $id = [Text.Encoding]::ASCII.GetString($b, [int]$p, 4)
            [long]$Len = [BitConverter]::ToUInt32($b, [int]$p + 4)
            if ($id -eq 'fmt ') {
                $format = [BitConverter]::ToUInt16($b, [int]$p + 8); $chan = [BitConverter]::ToUInt16($b, [int]$p + 10)
                $rate = [int][BitConverter]::ToUInt32($b, [int]$p + 12); $bits = [BitConverter]::ToUInt16($b, [int]$p + 22)
                if ($format -eq 0xFFFE) { $format = [BitConverter]::ToUInt16($b, [int]$p + 32) }
            } elseif ($id -eq 'data') {
                $at = [int]$p + 8
                [long]$bytes = [Math]::Min($Len, $b.Length - $at)
                if ($rate -ne 44100 -or $chan -ne 2) { return $null }
                if ($format -eq 3 -and $bits -eq 32) {
                    $x = [float[]]::new([int]([Math]::Floor($bytes / 8) * 2))
                    [Buffer]::BlockCopy($b, $at, $x, 0, $x.Length * 4)
                    return $x
                }
                if ($format -eq 1 -and $bits -eq 16) {
                    $h = [short[]]::new([int]([Math]::Floor($bytes / 4) * 2))
                    [Buffer]::BlockCopy($b, $at, $h, 0, $h.Length * 2)
                    $x = [float[]]::new($h.Length)
                    for ($i = 0; $i -lt $h.Length; $i++) { $x[$i] = $h[$i] / 32768 }
                    return $x
                }
                return $null
            }
            $p += 8 + $Len + ($Len % 2)
        }
        throw "No audio found in $Path"
    }

    static [float[]] ReadMediaFoundation([string] $Path) {
        $bind = [NativeBinder]::new()
        $mem = [NativeArena]::new()
        $tP = [IntPtr]; $tU = [uint]; $tI = [int]
        $reader = [IntPtr]::Zero; $want = [IntPtr]::Zero; $got = [IntPtr]::Zero
        try {
            [NativeArena]::CheckHr([int]$bind.CallExport('mfplat.dll', 'MFStartup', $tI, [Type[]]@($tU, $tU), [object[]]@([uint]0x00020070, [uint]0)), 'MFStartup')
            $out = $mem.Alloc(8)
            $url = [System.Runtime.InteropServices.Marshal]::StringToHGlobalUni($Path)
            try {
                [NativeArena]::CheckHr([int]$bind.CallExport('mfreadwrite.dll', 'MFCreateSourceReaderFromURL', $tI, [Type[]]@($tP, $tP, $tP), [object[]]@($url, [IntPtr]::Zero, $out)), "Opening $Path")
            } finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($url) }
            $reader = [NativeArena]::RP($out, 0)
            [NativeArena]::CheckHr([int]$bind.CallExport('mfplat.dll', 'MFCreateMediaType', $tI, [Type[]]@($tP), [object[]]@($out)), 'MFCreateMediaType')
            $want = [NativeArena]::RP($out, 0)
            $kRate = $mem.Guid('5faeeae7-0290-4c31-9e8a-c534f68d9dba'); $kChan = $mem.Guid('37e48bf5-645e-4c5b-89de-ada9e29b696a')
            $kBits = $mem.Guid('f2deb57f-40fa-4764-aa33-ed4f2d1ff669')
            $guids = @(
                @('48eba18e-f8c9-4687-bf11-0a74c9f96a8f', '73647561-0000-0010-8000-00aa00389b71'),   # major type: audio
                @('f7e34c9a-42e8-4714-b74b-cb29d72c35e5', '00000003-0000-0010-8000-00aa00389b71'))   # subtype: 32 bit float
            foreach ($g in $guids) { [NativeArena]::CheckHr([int]$bind.CallCom($want, 24, $tI, [Type[]]@($tP, $tP), [object[]]@($mem.Guid($g[0]), $mem.Guid($g[1]))), 'IMFMediaType::SetGUID') }
            $track = [uint]4294967293L       # MF_SOURCE_READER_FIRST_AUDIO_STREAM
            foreach ($pair in @(@($kRate, 44100), @($kChan, 2), @($kBits, 32))) { [NativeArena]::CheckHr([int]$bind.CallCom($want, 21, $tI, [Type[]]@($tP, $tU), [object[]]@($pair[0], [uint]$pair[1])), 'IMFMediaType::SetUINT32') }
            $hr = [int]$bind.CallCom($reader, 7, $tI, [Type[]]@($tU, $tP, $tP), [object[]]@($track, [IntPtr]::Zero, $want))
            if ($hr -lt 0) {                 # older Windows decodes but does not resample: take the song's own rate
                foreach ($k in @($kRate, $kChan, $kBits)) { $null = $bind.CallCom($want, 19, $tI, [Type[]]@($tP), [object[]]@($k)) }
                [NativeArena]::CheckHr([int]$bind.CallCom($reader, 7, $tI, [Type[]]@($tU, $tP, $tP), [object[]]@($track, [IntPtr]::Zero, $want)), 'IMFSourceReader::SetCurrentMediaType')
            }
            [NativeArena]::CheckHr([int]$bind.CallCom($reader, 6, $tI, [Type[]]@($tU, $tP), [object[]]@($track, $out)), 'IMFSourceReader::GetCurrentMediaType')
            $got = [NativeArena]::RP($out, 0)
            $num = $mem.Alloc(8)
            [NativeArena]::CheckHr([int]$bind.CallCom($got, 7, $tI, [Type[]]@($tP, $tP), [object[]]@($kRate, $num)), 'reading the sample rate')
            $rate = [int][NativeArena]::R32($num, 0)
            [NativeArena]::CheckHr([int]$bind.CallCom($got, 7, $tI, [Type[]]@($tP, $tP), [object[]]@($kChan, $num)), 'reading the channel count')
            $chan = [int][NativeArena]::R32($num, 0)
            if ($rate -ne 44100 -or $chan -notin 1, 2) { throw "Windows decoded this song at $rate Hz with $chan channels. Save it as 44.1 kHz stereo and try again." }

            $parts = [System.Collections.Generic.List[float[]]]::new(); [long]$total = 0
            $actual = $mem.Alloc(8); $flags = $mem.Alloc(8); $time = $mem.Alloc(8); $sOut = $mem.Alloc(8); $bOut = $mem.Alloc(8); $dOut = $mem.Alloc(8)
            while ($true) {
                [NativeArena]::CheckHr([int]$bind.CallCom($reader, 9, $tI, [Type[]]@($tU, $tU, $tP, $tP, $tP, $tP), [object[]]@($track, [uint]0, $actual, $flags, $time, $sOut)), 'IMFSourceReader::ReadSample')
                $sample = [NativeArena]::RP($sOut, 0)
                if ($sample -ne [IntPtr]::Zero) {
                    [NativeArena]::CheckHr([int]$bind.CallCom($sample, 41, $tI, [Type[]]@($tP), [object[]]@($bOut)), 'IMFSample::ConvertToContiguousBuffer')
                    $buf = [NativeArena]::RP($bOut, 0)
                    [NativeArena]::CheckHr([int]$bind.CallCom($buf, 3, $tI, [Type[]]@($tP, $tP, $tP), [object[]]@($dOut, [IntPtr]::Zero, $num)), 'IMFMediaBuffer::Lock')
                    $f = [float[]]::new([int]([NativeArena]::R32($num, 0) / 4))
                    if ($f.Length) { [System.Runtime.InteropServices.Marshal]::Copy([NativeArena]::RP($dOut, 0), $f, 0, $f.Length) }
                    $null = $bind.CallCom($buf, 4, $tI, [Type[]]@(), [object[]]@())
                    $null = $bind.ReleaseCom($buf); $null = $bind.ReleaseCom($sample)
                    $parts.Add($f); $total += $f.Length
                }
                if (([NativeArena]::R32($flags, 0) -band 2) -ne 0) { break }
            }
            $x = [float[]]::new([int]($total * (3 - $chan))); [int]$at = 0
            foreach ($f in $parts) {
                if ($chan -eq 2) { [Array]::Copy($f, 0, $x, $at, $f.Length); $at += $f.Length }
                else { for ($i = 0; $i -lt $f.Length; $i++) { $x[$at++] = $f[$i]; $x[$at++] = $f[$i] } }
            }
            return $x
        } finally {
            foreach ($o in @($got, $want, $reader)) { if ($o -ne [IntPtr]::Zero) { $null = $bind.ReleaseCom($o) } }
            $mem.Dispose()
        }
    }

    static [void] WriteWav([string] $Path, [float[]] $x) {
        $raw = [byte[]]::new($x.Length * 4)
        [Buffer]::BlockCopy($x, 0, $raw, 0, $raw.Length)
        $f = [System.IO.BinaryWriter]::new([System.IO.File]::Create($Path))
        try {
            $f.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $f.Write([uint]($raw.Length + 36)); $f.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $f.Write([uint]16)
            $f.Write([ushort]3); $f.Write([ushort]2); $f.Write([uint]44100); $f.Write([uint](44100 * 8)); $f.Write([ushort]8); $f.Write([ushort]32)
            $f.Write([Text.Encoding]::ASCII.GetBytes('data')); $f.Write([uint]$raw.Length); $f.Write($raw)
        } finally { $f.Dispose() }
    }
}
# ---- ONNX file reader and writer ----
# Reads and writes ONNX files with nothing but PowerShell and the .NET base library.
# The reader keeps tensor data where it is in the file (offset and length), so a 246 MB model costs only its graph.

class OnnxTensor {
    [string]$Name
    [int]$Type            # 1 float, 6 int32, 7 int64, 9 bool, 10 float16
    [long[]]$Dims = @()
    [int]$Offset          # where the raw bytes start in the file that was read
    [int]$Length
    [byte[]]$Raw          # set when the bytes don't come from a file
}
class OnnxNode {
    [string]$Name
    [string]$Op
    [string]$Domain = ''
    [string[]]$In = @()
    [string[]]$Out = @()
    [System.Collections.Specialized.OrderedDictionary]$Attr = [ordered]@{}
}
class OnnxValue { [string]$Name; [int]$Type; [object[]]$Dims = @() }
class OnnxGraph {
    [string]$Name = 'graph'
    [string]$Producer = ''
    [long]$Opset = 17
    [long]$IrVersion = 8
    [System.Collections.Generic.List[OnnxNode]]$Nodes = [System.Collections.Generic.List[OnnxNode]]::new()
    [System.Collections.Specialized.OrderedDictionary]$Tensors = [ordered]@{}
    [System.Collections.Generic.List[OnnxValue]]$Inputs = [System.Collections.Generic.List[OnnxValue]]::new()
    [System.Collections.Generic.List[OnnxValue]]$Outputs = [System.Collections.Generic.List[OnnxValue]]::new()
    [System.Collections.Specialized.OrderedDictionary]$Shapes = [ordered]@{}      # value_info: name -> OnnxValue
    [byte[]]$File
}

class ProtoReader {
    [byte[]]$B; [int]$P; [int]$End
    [int]$Field; [int]$Wire; [long]$Num; [int]$Start; [int]$Len
    ProtoReader([byte[]]$raw, [int]$from, [int]$size) { $this.B = $raw; $this.P = $from; $this.End = $from + $size }
    [long] Varint() {
        [ulong]$v = 0; $shift = 0
        while ($true) {
            $c = $this.B[$this.P]; $this.P++
            $v = $v -bor (([ulong]($c -band 127)) -shl $shift)
            if ($c -lt 128) { break }
            $shift += 7
        }
        return [BitConverter]::ToInt64([BitConverter]::GetBytes($v), 0)
    }
    [bool] Next() {
        if ($this.P -ge $this.End) { return $false }
        $tag = $this.Varint()
        $this.Field = [int]($tag -shr 3); $this.Wire = [int]($tag -band 7)
        switch ($this.Wire) {
            0 { $this.Num = $this.Varint() }
            1 { $this.Start = $this.P; $this.Len = 8; $this.P += 8 }
            2 { $this.Len = [int]$this.Varint(); $this.Start = $this.P; $this.P += $this.Len }
            5 { $this.Start = $this.P; $this.Len = 4; $this.P += 4 }
            default { throw "wire type $($this.Wire) at $($this.P)" }
        }
        return $true
    }
    [string] Text() { return [Text.Encoding]::UTF8.GetString($this.B, $this.Start, $this.Len) }
    [ProtoReader] Sub() { return [ProtoReader]::new($this.B, $this.Start, $this.Len) }
}

function Read-OnnxTensor([ProtoReader]$r) {
    $t = [OnnxTensor]::new(); $dims = [System.Collections.Generic.List[long]]::new()
    $other = [System.Collections.Generic.List[byte]]::new()
    while ($r.Next()) {
        switch ($r.Field) {
            1 { if ($r.Wire -eq 0) { $dims.Add($r.Num) } else { $s = $r.Sub(); while ($s.P -lt $s.End) { $dims.Add($s.Varint()) } } }
            2 { $t.Type = [int]$r.Num }
            4 { if ($r.Wire -eq 2) { $t.Offset = $r.Start; $t.Length = $r.Len } else { $other.AddRange([byte[]]$r.B[$r.Start..($r.Start + 3)]) } }
            7 { if ($r.Wire -eq 0) { $other.AddRange([BitConverter]::GetBytes([long]$r.Num)) } else { $s = $r.Sub(); while ($s.P -lt $s.End) { $other.AddRange([BitConverter]::GetBytes([long]$s.Varint())) } } }
            8 { $t.Name = $r.Text() }
            9 { $t.Offset = $r.Start; $t.Length = $r.Len }
            13 { throw 'external tensor data is not supported' }
        }
    }
    if ($other.Count) { $t.Raw = $other.ToArray(); $t.Length = $other.Count }
    $t.Dims = $dims.ToArray(); return $t
}
function Read-OnnxAttribute([ProtoReader]$r) {
    $name = ''; $value = $null; $ints = [System.Collections.Generic.List[long]]::new(); $many = $false
    while ($r.Next()) {
        switch ($r.Field) {
            1 { $name = $r.Text() }
            2 { $value = [BitConverter]::ToSingle($r.B, $r.Start) }
            3 { $value = [long]$r.Num }
            4 { $value = $r.Text() }
            5 { $value = Read-OnnxTensor $r.Sub() }
            6 { $value = Read-OnnxGraph $r.Sub() $r.B }
            8 { $many = $true; if ($r.Wire -eq 0) { $ints.Add($r.Num) } else { $s = $r.Sub(); while ($s.P -lt $s.End) { $ints.Add($s.Varint()) } } }
        }
    }
    if ($many) { $value = [long[]]$ints.ToArray() }
    return [pscustomobject]@{ Name = $name; Value = $value }
}
function Read-OnnxValue([ProtoReader]$r) {
    $v = [OnnxValue]::new()
    while ($r.Next()) {
        if ($r.Field -eq 1) { $v.Name = $r.Text() }
        elseif ($r.Field -eq 2) {
            $ty = $r.Sub()
            while ($ty.Next()) { if ($ty.Field -eq 1) { $tt = $ty.Sub()
                while ($tt.Next()) {
                    if ($tt.Field -eq 1) { $v.Type = [int]$tt.Num }
                    elseif ($tt.Field -eq 2) { $sh = $tt.Sub(); $d = @()
                        while ($sh.Next()) { $dim = $sh.Sub(); $x = '?'; while ($dim.Next()) { $x = if ($dim.Field -eq 1) { $dim.Num } else { $dim.Text() } }; $d += , $x }
                        $v.Dims = $d }
                } } }
        }
    }
    return $v
}
function Read-OnnxGraph([ProtoReader]$r, [byte[]]$file) {
    $g = [OnnxGraph]::new(); $g.File = $file
    while ($r.Next()) {
        switch ($r.Field) {
            1 {
                $n = [OnnxNode]::new(); $s = $r.Sub()
                $i = [System.Collections.Generic.List[string]]::new(); $o = [System.Collections.Generic.List[string]]::new()
                while ($s.Next()) {
                    switch ($s.Field) {
                        1 { $i.Add($s.Text()) } 2 { $o.Add($s.Text()) } 3 { $n.Name = $s.Text() } 4 { $n.Op = $s.Text() } 7 { $n.Domain = $s.Text() }
                        5 { $a = Read-OnnxAttribute $s.Sub(); $n.Attr[$a.Name] = $a.Value }
                    }
                }
                $n.In = $i.ToArray(); $n.Out = $o.ToArray(); $g.Nodes.Add($n)
            }
            2 { $g.Name = $r.Text() }
            5 { $t = Read-OnnxTensor $r.Sub(); $g.Tensors[$t.Name] = $t }
            11 { $g.Inputs.Add((Read-OnnxValue $r.Sub())) }
            12 { $g.Outputs.Add((Read-OnnxValue $r.Sub())) }
            13 { $v = Read-OnnxValue $r.Sub(); $g.Shapes[$v.Name] = $v }
        }
    }
    return $g
}
function Read-Onnx([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    $r = [ProtoReader]::new($bytes, 0, $bytes.Length)
    $g = $null; $opset = 0L; $ir = 0L; $producer = ''
    while ($r.Next()) {
        switch ($r.Field) {
            1 { $ir = $r.Num }
            2 { $producer = $r.Text() }
            3 { $producer += ' ' + $r.Text() }
            7 { $g = Read-OnnxGraph $r.Sub() $bytes }
            8 { $s = $r.Sub(); $dom = ''; $v = 0L; while ($s.Next()) { if ($s.Field -eq 1) { $dom = $s.Text() } else { $v = $s.Num } }; if ($dom -eq '') { $opset = $v } }
        }
    }
    $g.Opset = $opset; $g.IrVersion = $ir; $g.Producer = $producer
    return $g
}

# ---- writing ----
class ProtoWriter {
    [IO.MemoryStream]$S = [IO.MemoryStream]::new()
    [void] Varint([long]$v) {
        [ulong]$u = [BitConverter]::ToUInt64([BitConverter]::GetBytes($v), 0)
        while ($u -ge 128) { $this.S.WriteByte([byte](($u -band 127) -bor 128)); $u = $u -shr 7 }
        $this.S.WriteByte([byte]$u)
    }
    [void] Int([int]$f, [long]$v) { $this.Varint(($f -shl 3)); $this.Varint($v) }
    [void] Float([int]$f, [float]$v) { $this.Varint(($f -shl 3) -bor 5); $b = [BitConverter]::GetBytes($v); $this.S.Write($b, 0, 4) }
    [void] Bytes([int]$f, [byte[]]$b) { $this.Varint(($f -shl 3) -bor 2); $this.Varint($b.Length); $this.S.Write($b, 0, $b.Length) }
    [void] Slice([int]$f, [byte[]]$b, [int]$o, [int]$n) { $this.Varint(($f -shl 3) -bor 2); $this.Varint($n); $this.S.Write($b, $o, $n) }
    [void] Text([int]$f, [string]$t) { $this.Bytes($f, [Text.Encoding]::UTF8.GetBytes($t)) }
    [void] Sub([int]$f, [ProtoWriter]$w) { $this.Varint(($f -shl 3) -bor 2); $this.Varint($w.S.Length); $w.S.WriteTo($this.S) }
}
function ConvertTo-OnnxTensorProto([OnnxTensor]$t, [byte[]]$file) {
    $w = [ProtoWriter]::new()
    foreach ($d in $t.Dims) { $w.Int(1, $d) }
    $w.Int(2, $t.Type)
    if ($t.Name) { $w.Text(8, $t.Name) }
    if ($null -ne $t.Raw) { $w.Bytes(9, $t.Raw) } else { $w.Slice(9, $file, $t.Offset, $t.Length) }
    return $w
}
function Write-Onnx([OnnxGraph]$g, [string]$Path) {
    $gw = [ProtoWriter]::new()
    foreach ($n in $g.Nodes) {
        $w = [ProtoWriter]::new()
        foreach ($x in $n.In) { $w.Text(1, $x) }
        foreach ($x in $n.Out) { $w.Text(2, $x) }
        $w.Text(3, $n.Name); $w.Text(4, $n.Op)
        foreach ($k in $n.Attr.Keys) {
            $a = [ProtoWriter]::new(); $a.Text(1, $k); $v = $n.Attr[$k]
            if ($v -is [OnnxTensor]) { $a.Sub(5, (ConvertTo-OnnxTensorProto $v $g.File)); $a.Int(20, 4) }
            elseif ($v -is [float] -or $v -is [double]) { $a.Float(2, [float]$v); $a.Int(20, 1) }
            elseif ($v -is [string]) { $a.Text(4, $v); $a.Int(20, 3) }
            elseif ($v -is [array]) { foreach ($i in $v) { $a.Int(8, [long]$i) }; $a.Int(20, 7) }
            else { $a.Int(3, [long]$v); $a.Int(20, 2) }
            $w.Sub(5, $a)
        }
        $gw.Sub(1, $w)
    }
    $gw.Text(2, $g.Name)
    foreach ($k in $g.Tensors.Keys) { $gw.Sub(5, (ConvertTo-OnnxTensorProto $g.Tensors[$k] $g.File)) }
    foreach ($pair in @(@(11, $g.Inputs), @(12, $g.Outputs), @(13, @($g.Shapes.Values)))) {
        foreach ($v in $pair[1]) {
            $sh = [ProtoWriter]::new()
            foreach ($d in $v.Dims) { $dw = [ProtoWriter]::new(); if ($d -is [string]) { $dw.Text(2, $d) } else { $dw.Int(1, [long]$d) }; $sh.Sub(1, $dw) }
            $tt = [ProtoWriter]::new(); $tt.Int(1, $v.Type); if ($v.Dims.Count) { $tt.Sub(2, $sh) }
            $ty = [ProtoWriter]::new(); $ty.Sub(1, $tt)
            $w = [ProtoWriter]::new(); $w.Text(1, $v.Name); $w.Sub(2, $ty); $gw.Sub($pair[0], $w)
        }
    }
    $m = [ProtoWriter]::new()
    $m.Int(1, $g.IrVersion); $m.Text(2, $g.Producer)
    $m.Sub(7, $gw)
    $op = [ProtoWriter]::new(); $op.Text(1, ''); $op.Int(2, $g.Opset); $m.Sub(8, $op)
    $f = [IO.File]::Create($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)); try { $m.S.WriteTo($f) } finally { $f.Dispose() }
}
# ---- weights ----
# Gets the htdemucs_6s weights as a table of PyTorch name -> tensor, from either
#   * the author's own safetensors file (huggingface.co/adefossez/HTDemucs-6s, 5c90dfd2.safetensors), or
#   * an ONNX file that PyTorch exported from the same model (the names are recovered from the graph).
# Nothing here runs code from a file: safetensors is a JSON header followed by raw numbers.

class Weight { [int[]]$Dims; [float[]]$Data }

function ConvertFrom-RawTensor([byte[]]$file, [long]$Offset, [long]$Length, [string]$Type) {
    if ($Type -eq 'F32') { $f = [float[]]::new($Length / 4); [Buffer]::BlockCopy($file, $Offset, $f, 0, $Length); return , $f }
    if ($Type -eq 'F16') {
        $h = [ushort[]]::new($Length / 2); [Buffer]::BlockCopy($file, $Offset, $h, 0, $Length)
        $f = [float[]]::new($h.Length)
        for ($i = 0; $i -lt $h.Length; $i++) { $f[$i] = [float][BitConverter]::UInt16BitsToHalf($h[$i]) }
        return , $f
    }
    throw "tensor type $Type is not handled"
}

function Import-SafeTensors([string]$Path) {
    $b = [IO.File]::ReadAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    $n = [int][BitConverter]::ToUInt64($b, 0)
    $head = [Text.Encoding]::UTF8.GetString($b, 8, $n) | ConvertFrom-Json -AsHashtable
    $w = [ordered]@{}
    foreach ($k in $head.Keys) {
        if ($k -eq '__metadata__') { continue }
        $e = $head[$k]; $o = $e.data_offsets
        $t = [Weight]::new(); $t.Dims = [int[]]$e.shape
        $t.Data = ConvertFrom-RawTensor $b (8 + $n + $o[0]) ($o[1] - $o[0]) $e.dtype
        $w[$k] = $t
    }
    return $w
}

function ConvertTo-HalfBytes([float[]]$f) {
    $u = [ushort[]]::new($f.Length)
    for ($i = 0; $i -lt $u.Length; $i++) { $u[$i] = [BitConverter]::HalfToUInt16Bits([Half]$f[$i]) }
    $b = [byte[]]::new($u.Length * 2); [Buffer]::BlockCopy($u, 0, $b, 0, $b.Length); return , $b
}
function ConvertTo-Transposed([float[]]$f, [int]$Rows, [int]$Cols) {
    $o = [float[]]::new($f.Length)
    for ($r = 0; $r -lt $Rows; $r++) { $p = $r * $Cols; for ($c = 0; $c -lt $Cols; $c++) { $o[$c * $Rows + $r] = $f[$p + $c] } }
    return , $o
}

function Import-ExportedOnnxWeights([string]$Path) {
    $g = Read-Onnx $Path
    $Used = @{}
    foreach ($n in $g.Nodes) { foreach ($i in $n.In) { if ($i.StartsWith('onnx::') -and $g.Tensors.Contains($i)) { $Used[$i] = $n } } }
    $w = [ordered]@{}
    foreach ($k in $g.Tensors.Keys) {
        $t = $g.Tensors[$k]
        if ($t.Type -ne 1) { continue }
        $name = $k; $dims = [int[]]$t.Dims; $Data = ConvertFrom-RawTensor $g.File $t.Offset $t.Length 'F32'
        if ($k.StartsWith('onnx::')) {
            # the exporter renamed it, but the node that uses it still carries the module's path
            $n = $Used[$k]; $parts = [System.Collections.Generic.List[string]]::new()
            foreach ($p in $n.Name.Trim('/').Split('/')) {
                if ($parts.Count -and $p.StartsWith($parts[$parts.Count - 1] + '.')) { $parts[$parts.Count - 1] = $p } else { $parts.Add($p) }
            }
            $parts.RemoveAt($parts.Count - 1); $module = $parts -join '.'
            $kind = $k.Substring(6).Split('_')[0]
            if ($kind -eq 'MatMul') {
                $Data = ConvertTo-Transposed $Data $dims[0] $dims[1]; $dims = @($dims[1], $dims[0])
                $name = $module + $(if ($module.EndsWith('_attn')) { '.in_proj_weight' } else { '.weight' })
            }
            elseif ($module -match 'dconv\.layers\.\d\.6$') { $name = "$module.scale" }
            elseif ($kind -eq 'Mul') { $name = "$module.weight" }
            else { $name = "$module.bias" }
            if ($dims.Count -eq 2 -and $dims[1] -eq 1) { $dims = @($dims[0]) }
        }
        if ($w.Contains($name)) { throw "two tensors map to $name ($k)" }
        $x = [Weight]::new(); $x.Dims = $dims; $x.Data = $Data; $w[$name] = $x
    }
    return $w
}
# ---- the model ----
function New-DemucsGraph {
<#
.SYNOPSIS
Writes the six stem Demucs v4 model (htdemucs_6s) as one ONNX graph: waveform in, six stems out.
No Python, no PyTorch, no exporter. Every shape is fixed, no tensor has more than five dimensions, and there is
no Shape/Gather/Cast bookkeeping in the graph.
.PARAMETER Weights
The author's 5c90dfd2.safetensors, or an ONNX file exported from the same model.
.PARAMETER Precision
Float: 32 bit throughout. Half: 16 bit storage. ONNX Runtime quietly computes most of it at 32 bits, so this is for file size only.
Real 16 bit hardware must keep the sums inside every normalization, both transforms, the final sum and decoder.3's residual branches at 32 bits.
.PARAMETER Fold
Folds layer scales into the weights next to them. The arithmetic is the same with 52 fewer operations.
#>
param(
    [Parameter(Mandatory)][string]$Weights,
    [Parameter(Mandatory)][string]$out,
    [ValidateSet('Float', 'Half')][string]$Precision = 'Float',
    [switch]$Fold,
    [string]$Report
)
$ErrorActionPreference = 'Stop'
$w = if ($Weights.EndsWith('.onnx')) { Import-ExportedOnnxWeights $Weights } else { Import-SafeTensors $Weights }

$g = [OnnxGraph]::new(); $g.Name = 'htdemucs_6s'; $g.Producer = 'New-DemucsGraph.ps1'; $g.Opset = 20; $g.IrVersion = 9
$Shape = @{}                                                   # tensor name -> dimensions
$Type = @{ mix = 1 }                                           # tensor name -> element type
$Stat = [System.Collections.Generic.List[object]]::new()       # one row per operation: multiplies and tensor sizes
$RealType = if ($Precision -eq 'Half') { 10 } else { 1 }
$script:Wide = $false                                          # true while writing the 32 bit statistics
$Used = [System.Collections.Generic.HashSet[string]]::new()

function Size([int[]]$d) { $n = 1L; foreach ($x in $d) { $n *= $x }; return $n }
function Const([string]$name, [int[]]$dims, [float[]]$Data) {
    $Type = if ($Wide) { 1 } else { $RealType }
    if ($Wide) { $name += '.wide' }
    if (!$g.Tensors.Contains($name)) {
        if ((Size $dims) -ne $Data.Length) { throw "$name has $($Data.Length) values for [$($dims -join ',')]" }
        $t = [OnnxTensor]::new(); $t.Name = $name; $t.Type = $Type; $t.Dims = [long[]]$dims
        if ($Type -eq 10) { $t.Raw = ConvertTo-HalfBytes $Data } else { $t.Raw = [byte[]]::new($Data.Length * 4); [Buffer]::BlockCopy($Data, 0, $t.Raw, 0, $t.Raw.Length) }
        $g.Tensors[$name] = $t; $Shape[$name] = $dims
    }
    return $name
}
function Num([float]$v) { return Const "n$v" @() @($v) }
function Ints([long[]]$v) {
    $name = 'i' + ($v -join '_')
    if (!$g.Tensors.Contains($name)) { $t = [OnnxTensor]::new(); $t.Name = $name; $t.Type = 7; $t.Dims = @($v.Length); $t.Raw = [byte[]]::new($v.Length * 8); [Buffer]::BlockCopy($v, 0, $t.Raw, 0, $t.Raw.Length); $g.Tensors[$name] = $t }
    return $name
}
function Param([string]$name, [int[]]$dims) { [void]$Used.Add($name); return Const $name $dims $w[$name].Data }
function Emit([string]$op, [string]$name, [string[]]$in, [int[]]$OutShape, $attr = @{}, [long]$Macs = 0) {
    $n = [OnnxNode]::new(); $n.Op = $op; $n.Name = $name; $n.In = $in; $n.Out = @($name)
    foreach ($k in ($attr.Keys | Sort-Object)) { $n.Attr[$k] = $attr[$k] }
    $g.Nodes.Add($n); $Shape[$name] = $OutShape
    $Type[$name] = if ($op -eq 'Cast') { $attr.to } else { $(foreach ($i in $in) { if ($Type.ContainsKey($i)) { $Type[$i]; break } }) }
    $Stat.Add([pscustomobject]@{ Op = $op; Name = $name; Macs = $Macs; In = ($Shape[$in[0]] -join 'x'); Out = ($OutShape -join 'x'); InValues = (Size $Shape[$in[0]]); OutValues = (Size $OutShape) })
    return $name
}
function Reshape([string]$n, $x, [int[]]$s) { return Emit Reshape $n @($x, (Ints $s)) $s }
function Transpose([string]$n, $x, [int[]]$p) { $d = $Shape[$x]; return Emit Transpose $n @($x) ([int[]]($p | ForEach-Object { $d[$_] })) @{ perm = [long[]]$p } }
function Slice([string]$n, $x, [int]$axis, [int]$from, [int]$to) { $s = [int[]]$Shape[$x].Clone(); $s[$axis] = $to - $from; return Emit Slice $n @($x, (Ints $from), (Ints $to), (Ints $axis)) $s }
function MatMul([string]$n, $a, $b) {
    $da = $Shape[$a]; $db = $Shape[$b]
    if ($da.Count -ge $db.Count) { $s = [int[]]$da.Clone(); $s[-1] = $db[-1] } else { $s = [int[]]$db.Clone(); $s[-2] = $da[-2] }
    return Emit MatMul $n @($a, $b) $s @{} ((Size $s) * $da[-1])
}
function Same([string]$op, [string]$n, [string[]]$in, $attr = @{}) {
    $s = $Shape[$in[0]]; foreach ($i in $in) { if ((Size $Shape[$i]) -gt (Size $s)) { $s = $Shape[$i] } }
    return Emit $op $n $in $s $attr
}
function Convert-Real([string]$n, $x, [int]$to) { if ($Precision -eq 'Float') { return $x }; return Emit Cast $n @($x) $Shape[$x] @{ to = $to } }

# ---------- layers ----------
function Conv([string]$n, $x, [string]$p, [int[]]$k, [int[]]$stride = @(1, 1), [int[]]$pads = @(0, 0, 0, 0), [int[]]$dil = @(1, 1)) {
    $d = $Shape[$x]; $w0 = $w["$p.weight"]; $c = $w0.Dims[0]
    $h = [Math]::Floor(($d[2] + $pads[0] + $pads[2] - $dil[0] * ($k[0] - 1) - 1) / $stride[0]) + 1
    $t = [Math]::Floor(($d[3] + $pads[1] + $pads[3] - $dil[1] * ($k[1] - 1) - 1) / $stride[1]) + 1
    $s = [int[]]@(1, $c, $h, $t)
    return Emit Conv $n @($x, (Param "$p.weight" @($c, $d[1], $k[0], $k[1])), (Param "$p.bias" @($c))) $s `
        @{ kernel_shape = [long[]]$k; strides = [long[]]$stride; pads = [long[]]$pads; dilations = [long[]]$dil } ((Size $s) * $d[1] * $k[0] * $k[1])
}
function ConvUp([string]$n, $x, [string]$p, [int[]]$k, [int[]]$stride, [int[]]$pads) {
    $d = $Shape[$x]; $c = $w["$p.weight"].Dims[1]
    $s = [int[]]@(1, $c, (($d[2] - 1) * $stride[0] + $k[0] - $pads[0] - $pads[2]), (($d[3] - 1) * $stride[1] + $k[1] - $pads[1] - $pads[3]))
    return Emit ConvTranspose $n @($x, (Param "$p.weight" @($d[1], $c, $k[0], $k[1])), (Param "$p.bias" @($c))) $s `
        @{ kernel_shape = [long[]]$k; strides = [long[]]$stride; pads = [long[]]$pads } ((Size $d) * $c * $k[0] * $k[1])
}
# Average over two axes, the long one first. One running 32 bit sum over half a million values loses digits;
# an average of short averages doesn't, and it can be computed a tile at a time.
function Average([string]$n, $x, [int[]]$axes) {
    foreach ($a in ($axes | Sort-Object -Descending)) {
        $m = [int[]]$Shape[$x].Clone(); $m[$a] = 1
        $x = Emit ReduceMean "$n/axis$a" @($x, (Ints $a)) $m @{ keepdims = 1L }
    }
    return $x
}
# zero mean and unit variance over the given axes, then a learned scale and offset per channel
function Normalize([string]$n, $x, [string]$p, [int[]]$axes, [int[]]$chan, [float[]]$scale) {
    $d = Same Sub "$n/centered" @($x, (Average "$n/mean" $x $axes))
    $var = Average "$n/variance" (Same Mul "$n/squared" @($d, $d)) $axes
    $dev = Same Sqrt "$n/deviation" @((Same Add "$n/variance_eps" @($var, (Num 1e-5))))
    $y = Same Div "$n/unit" @($d, $dev)
    if ($scale) {
        $a = [float[]]$w["$p.weight"].Data.Clone(); $b = [float[]]$w["$p.bias"].Data.Clone()
        for ($i = 0; $i -lt $scale.Length; $i++) { $a[$i] *= $scale[$i]; $b[$i] *= $scale[$i] }      # the first half feeds the value side of the gate
        [void]$Used.Add("$p.weight"); [void]$Used.Add("$p.bias")
        $wn = Const "$p.weight" $chan $a; $bn = Const "$p.bias" $chan $b
    }
    else { $wn = Param "$p.weight" $chan; $bn = Param "$p.bias" $chan }
    return Same Add "$n/out" @((Same Mul "$n/scaled" @($y, $wn)), $bn)
}
function Gate([string]$n, $x) {       # GLU: half the channels switch the other half
    $c = $Shape[$x][1] / 2
    $a = Slice "$n/value" $x 1 0 $c; $b = Slice "$n/switch" $x 1 $c (2 * $c)
    return Same Mul "$n/out" @($a, (Same Sigmoid "$n/sigmoid" @($b)))
}
function Residual([string]$n, $x, [string]$p) {      # DConv: two small dilated branches added back
    foreach ($i in 0, 1) {
        $q = "$p.dconv.layers.$i"; $m = "$n/dconv$i"; $dil = 1 -shl $i
        $h = $w["$q.0.weight"].Dims[0]; $c = $w["$q.3.weight"].Dims[0]
        $y = Conv "$m/squeeze" $x "$q.0" @(1, 3) @(1, 1) @(0, $dil, 0, $dil) @(1, $dil)
        $y = Normalize "$m/norm1" $y "$q.1" @(1, 3) @(1, $h, 1, 1)
        $y = Same Gelu "$m/gelu" @($y)
        $y = Conv "$m/expand" $y "$q.3" @(1, 1)
        $scale = $w["$q.6.scale"].Data
        if ($Fold) { [void]$Used.Add("$q.6.scale"); $y = Normalize "$m/norm2" $y "$q.4" @(1, 3) @(1, $c, 1, 1) $scale; $y = Gate "$m/gate" $y }
        else { $y = Normalize "$m/norm2" $y "$q.4" @(1, 3) @(1, $c, 1, 1); $y = Gate "$m/gate" $y; $y = Same Mul "$m/scale" @($y, (Param "$q.6.scale" @(1, ($c / 2), 1, 1))) }
        $x = Same Add "$m/add" @($x, $y)
    }
    return $x
}
function Encoder([string]$p, $x, [bool]$freq) {
    if ($freq) { $y = Conv "$p/conv" $x "$p.conv" @(8, 1) @(4, 1) @(2, 0, 2, 0) }
    else { $extra = (4 - $Shape[$x][3] % 4) % 4; $y = Conv "$p/conv" $x "$p.conv" @(1, 8) @(1, 4) @(0, 2, 0, (2 + $extra)) }
    $y = Residual $p (Same Gelu "$p/gelu" @($y)) $p
    return Gate "$p/gate" (Conv "$p/rewrite" $y "$p.rewrite" @(1, 1))
}
function Decoder([string]$p, $x, $skip, [int]$Length, [bool]$freq, [bool]$last) {
    $x = Same Add "$p/skip" @($x, $skip)
    $y = if ($freq) { Conv "$p/rewrite" $x "$p.rewrite" @(3, 3) @(1, 1) @(1, 1, 1, 1) } else { Conv "$p/rewrite" $x "$p.rewrite" @(1, 3) @(1, 1) @(0, 1, 0, 1) }
    $y = Residual $p (Gate "$p/gate" $y) $p
    $y = if ($freq) { ConvUp "$p/up" $y "$p.conv_tr" @(8, 1) @(4, 1) @(2, 0, 2, 0) }
    else { ConvUp "$p/up" $y "$p.conv_tr" @(1, 8) @(1, 4) @(0, 2, 0, ($Shape[$y][3] * 4 + 2 - $Length)) }
    if (!$last) { $y = Same Gelu "$p/gelu_out" @($y) }
    return $y
}
function LayerNorm([string]$n, $x, [string]$p) { return Same LayerNormalization $n @($x, (Param "$p.weight" @(384)), (Param "$p.bias" @(384))) @{ axis = -1L; epsilon = [float]1e-5 } }
function Linear([string]$n, $x, [string]$name, [float[]]$w, [float[]]$b, [int]$cin, [int]$cout, [float[]]$scale) {
    # PyTorch keeps [out, in]; MatMul wants [in, out]
    $t = ConvertTo-Transposed $w $cout $cin; $b = [float[]]$b.Clone()
    if ($scale) { for ($r = 0; $r -lt $cin; $r++) { $o = $r * $cout; for ($c = 0; $c -lt $cout; $c++) { $t[$o + $c] *= $scale[$c] } }; for ($c = 0; $c -lt $cout; $c++) { $b[$c] *= $scale[$c] } }
    $y = MatMul "$n/matmul" $x (Const "$name.weight" @($cin, $cout) $t)
    return Same Add "$n/out" @($y, (Const "$name.bias" @($cout) $b))
}
function Part([float[]]$a, [int]$from, [int]$Len) { $o = [float[]]::new($Len); [Array]::Copy($a, $from, $o, 0, $Len); return , $o }
function Attention([string]$n, $q, $k, [string]$p, [float[]]$scale) {
    foreach ($s in 'in_proj_weight', 'in_proj_bias', 'out_proj.weight', 'out_proj.bias') { [void]$Used.Add("$p.$s") }
    $iw = $w["$p.in_proj_weight"].Data; $ib = $w["$p.in_proj_bias"].Data; $sz = 384 * 384
    $l = $Shape[$q][1]; $s = $Shape[$k][1]
    $soft = [float[]]::new(384); [Array]::Fill($soft, [float](1 / [Math]::Sqrt(48)))        # the 1/sqrt(d) of the score goes into the query weights
    $a = Linear "$n/query" $q "$p.query" (Part $iw 0 $sz) (Part $ib 0 384) 384 384 $soft
    $b = Linear "$n/key" $k "$p.key" (Part $iw $sz $sz) (Part $ib 384 384) 384 384
    $c = Linear "$n/value" $k "$p.value" (Part $iw (2 * $sz) $sz) (Part $ib 768 384) 384 384
    $a = Transpose "$n/query_heads" (Reshape "$n/query_split" $a @($l, 8, 48)) @(1, 0, 2)
    $b = Transpose "$n/key_heads" (Reshape "$n/key_split" $b @($s, 8, 48)) @(1, 2, 0)
    $c = Transpose "$n/value_heads" (Reshape "$n/value_split" $c @($s, 8, 48)) @(1, 0, 2)
    $y = MatMul "$n/mix" (Same Softmax "$n/softmax" @((MatMul "$n/score" $a $b)) @{ axis = -1L }) $c
    $y = Reshape "$n/merge" (Transpose "$n/merge_heads" $y @(1, 0, 2)) @(1, $l, 384)
    return Linear "$n/project" $y "$p.out_proj" $w["$p.out_proj.weight"].Data $w["$p.out_proj.bias"].Data 384 384 $scale
}
function Scaled([string]$n, $y, [string]$p) { if ($Fold) { return $y }; return Same Mul $n @($y, (Param $p @(384))) }
function TransformerLayer([string]$p, $x, $other) {
    $g1 = $null; $g2 = $null
    if ($Fold) { $g1 = $w["$p.gamma_1.scale"].Data; $g2 = $w["$p.gamma_2.scale"].Data; [void]$Used.Add("$p.gamma_1.scale"); [void]$Used.Add("$p.gamma_2.scale") }
    $q = LayerNorm "$p/norm1" $x "$p.norm1"
    if ($other) { $y = Attention "$p/attention" $q (LayerNorm "$p/norm2" $other "$p.norm2") "$p.cross_attn" $g1; $nf = 'norm3' }
    else { $y = Attention "$p/attention" $q $q "$p.self_attn" $g1; $nf = 'norm2' }
    $x = Same Add "$p/add1" @($x, (Scaled "$p/scale1" $y "$p.gamma_1.scale"))
    foreach ($l in 'linear1', 'linear2') { [void]$Used.Add("$p.$l.weight"); [void]$Used.Add("$p.$l.bias") }
    $y = Linear "$p/widen" (LayerNorm "$p/$nf" $x "$p.$nf") "$p.linear1" $w["$p.linear1.weight"].Data $w["$p.linear1.bias"].Data 384 1536
    $y = Linear "$p/narrow" (Same Gelu "$p/gelu" @($y)) "$p.linear2" $w["$p.linear2.weight"].Data $w["$p.linear2.bias"].Data 1536 384 $g2
    $x = Same Add "$p/add2" @($x, (Scaled "$p/scale2" $y "$p.gamma_2.scale"))
    return Normalize "$p/norm_out" $x "$p.norm_out" @(1, 2) @(1, 1, 384)
}

# ---------- the transforms ----------
$n = 4096; $Tau = 2 * [Math]::PI
$Hann = [double[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $Hann[$i] = 0.5 - 0.5 * [Math]::Cos($Tau * $i / $n) }
# A 4096 point transform as a 64 x 64 grid: sample n = 64*a + b, frequency k = c + 64*d.
#   window, 64 point transform down the columns, turn each cell by its twiddle, 64 point transform along the rows.
# Each frame stays in its own 64 x 64 block from start to finish, so any number of frames can be done at a time.
# "Planes" means all real parts, then all imaginary parts.
function Get-FourierMatrices {
    $m = @{}
    foreach ($k in 'Window', 'Cos', 'Sin', 'TwCos', 'TwSin', 'OutWindow') { $m[$k] = [float[]]::new(4096) }
    $m.Rows = [float[]]::new(128 * 64); $m.RowsBack = [float[]]::new(64 * 128); $m.ColsBack = [float[]]::new(64 * 128)
    for ($a = 0; $a -lt 64; $a++) { for ($b = 0; $b -lt 64; $b++) {
            $i = 64 * $a + $b
            $m.Window[$i] = $Hann[$i] / 64
            $m.OutWindow[$i] = $Hann[$i] / 1.5 / 64
            $m.Cos[$i] = [Math]::Cos($Tau * (($a * $b) % 64) / 64); $m.Sin[$i] = - [Math]::Sin($Tau * (($a * $b) % 64) / 64)
            $m.TwCos[$i] = [Math]::Cos($Tau * $a * $b / 4096); $m.TwSin[$i] = [Math]::Sin($Tau * $a * $b / 4096)
            $m.ColsBack[$a * 128 + $b] = $m.Cos[$i]; $m.ColsBack[$a * 128 + 64 + $b] = $m.Sin[$i]
        } }
    for ($b = 0; $b -lt 64; $b++) { for ($d = 0; $d -lt 32; $d++) {
            $u = [Math]::Cos($Tau * (($b * $d) % 64) / 64); $v = [Math]::Sin($Tau * (($b * $d) % 64) / 64)
            $m.Rows[$b * 64 + $d] = $u; $m.Rows[$b * 64 + 32 + $d] = - $v; $m.Rows[(64 + $b) * 64 + $d] = $v; $m.Rows[(64 + $b) * 64 + 32 + $d] = $u
            $m.RowsBack[$d * 128 + $b] = $u; $m.RowsBack[$d * 128 + 64 + $b] = $v; $m.RowsBack[(32 + $d) * 128 + $b] = - $v; $m.RowsBack[(32 + $d) * 128 + 64 + $b] = $u
        } }
    return $m
}
# (re, im) times (c, s) or its mirror image
function Turn([string]$n, $re, $im, $c, $s, [bool]$forward) {
    $rc = Same Mul "$n/re_cos" @($re, $c); $is = Same Mul "$n/im_sin" @($im, $s); $ic = Same Mul "$n/im_cos" @($im, $c); $rs = Same Mul "$n/re_sin" @($re, $s)
    if ($forward) { return @((Same Add "$n/re" @($rc, $is)), (Same Sub "$n/im" @($ic, $rs))) }
    return @((Same Sub "$n/re" @($rc, $is)), (Same Add "$n/im" @($ic, $rs)))
}

# ---------- the model ----------
$Len = 343980; $t = 336; $Stems = 6
$v = [OnnxValue]::new(); $v.Name = 'mix'; $v.Type = 1; $v.Dims = @(1, 2, $Len); $g.Inputs.Add($v); $Shape['mix'] = @(1, 2, $Len)

function Standardize([string]$n, $x, [int[]]$axes) {       # always 32 bit: these sum hundreds of thousands of values
    $script:Wide = $true
    $count = Size $Shape[$x]
    $mean = Average "$n/mean" $x $axes
    $d = Same Sub "$n/centered" @($x, $mean)
    $var = Average "$n/variance" (Same Mul "$n/squared" @($d, $d)) $axes
    $dev = Same Sqrt "$n/deviation" @((Same Mul "$n/unbiased" @($var, (Num ($count / ($count - 1))))))
    $y = Same Div "$n/unit" @($d, (Same Add "$n/deviation_eps" @($dev, (Num 1e-5))))
    $script:Wide = $false
    return @{ Mean = $mean; Dev = $dev; Out = $y }
}

$pad = Emit Pad 'stft/pad' @('mix', (Ints @(0, 0, 1536, 0, 0, 1620))) @(1, 2, 347136) @{ mode = 'reflect' }
$m = Get-FourierMatrices
$hops = Reshape 'stft/hops' $pad @(2, 339, 1024)
$fr = Emit Concat 'stft/frames' @(0..3 | ForEach-Object { Slice "stft/hop$_" $hops 1 $_ ($_ + $t) }) @(2, $t, 4096) @{ axis = 2L }
$f = $t * 2
$x = Same Mul 'stft/windowed' @((Reshape 'stft/grid' (Convert-Real 'stft/half' $fr 10) @($f, 64, 64)), (Const 'stft.window' @(64, 64) $m.Window))
$tc = Const 'twiddle.cos' @(64, 64) $m.TwCos; $ts = Const 'twiddle.sin' @(64, 64) $m.TwSin
$re, $im = Turn 'stft/turn' (MatMul 'stft/columns_re' (Const 'stft.cos' @(64, 64) $m.Cos) $x) (MatMul 'stft/columns_im' (Const 'stft.sin' @(64, 64) $m.Sin) $x) $tc $ts $true
$x = Emit Concat 'stft/planes' @($re, $im) @($f, 64, 128) @{ axis = 2L }
$x = MatMul 'stft/rows' $x (Const 'stft.rows' @(128, 64) $m.Rows)                                  # [frame, c, (re|im) d]
$x = Transpose 'stft/time_last' (Reshape 'stft/flat' $x @(2, $t, 4096)) @(0, 2, 1)
$x = Transpose 'stft/order' (Reshape 'stft/bins' $x @(2, 64, 64, $t)) @(0, 2, 1, 3)
$spec = Reshape 'stft/spectrum' $x @(1, 4, 2048, $t)
$sf = Standardize 'spectrum' (Convert-Real 'spectrum/full' $spec 1) @(1, 2, 3)
$st = Standardize 'waveform' 'mix' @(1, 2)
$x = Convert-Real 'spectrum/half' $sf.Out 10
$xt = Reshape 'waveform/image' (Convert-Real 'waveform/half' $st.Out 10) @(1, 2, 1, $Len)

$skips = @(); $skipsT = @(); $lengths = @()
foreach ($i in 0..3) {
    $lengths += $Shape[$xt][3]
    $xt = Encoder "tencoder.$i" $xt $false; $skipsT += $xt
    $x = Encoder "encoder.$i" $x $true
    if ($i -eq 0) {
        [void]$Used.Add('freq_emb.embedding.weight')
        $e = ConvertTo-Transposed $w['freq_emb.embedding.weight'].Data 512 48; for ($j = 0; $j -lt $e.Length; $j++) { $e[$j] = $e[$j] * 10 * 0.2 }
        $x = Same Add 'encoder.0/frequency' @($x, (Const 'freq_emb' @(1, 48, 512, 1) $e))
    }
    $skips += $x
}

# sine positions: one table for time, one for time and frequency
$pt = [float[]]::new(1344 * 384); for ($p = 0; $p -lt 1344; $p++) { for ($i = 0; $i -lt 192; $i++) { $a = $p / [Math]::Pow(10000, $i / 191); $pt[$p * 384 + $i] = [Math]::Cos($a); $pt[$p * 384 + 192 + $i] = [Math]::Sin($a) } }
$pf = [float[]]::new(2688 * 384)
for ($i = 0; $i -lt 96; $i++) {
    $f = [Math]::Exp(2 * $i * - ([Math]::Log(10000) / 192))
    for ($t1 = 0; $t1 -lt $t; $t1++) { for ($fq = 0; $fq -lt 8; $fq++) {
            $o = ($t1 * 8 + $fq) * 384
            $pf[$o + 2 * $i] = [Math]::Sin($t1 * $f); $pf[$o + 2 * $i + 1] = [Math]::Cos($t1 * $f); $pf[$o + 192 + 2 * $i] = [Math]::Sin($fq * $f); $pf[$o + 193 + 2 * $i] = [Math]::Cos($fq * $f)
        } }
}
$x = Reshape 'crosstransformer/tokens' (Transpose 'crosstransformer/to_tokens' $x @(0, 3, 2, 1)) @(1, 2688, 384)
$x = Same Add 'crosstransformer/positions' @((LayerNorm 'crosstransformer/norm_in' $x 'crosstransformer.norm_in'), (Const 'positions' @(1, 2688, 384) $pf))
$xt = Reshape 'crosstransformer/tokens_t' (Transpose 'crosstransformer/to_tokens_t' $xt @(0, 2, 3, 1)) @(1, 1344, 384)
$xt = Same Add 'crosstransformer/positions_t' @((LayerNorm 'crosstransformer/norm_in_t' $xt 'crosstransformer.norm_in_t'), (Const 'positions_t' @(1, 1344, 384) $pt))
foreach ($i in 0..4) {
    if ($i % 2) { $old = $x; $x = TransformerLayer "crosstransformer.layers.$i" $x $xt; $xt = TransformerLayer "crosstransformer.layers_t.$i" $xt $old }
    else { $x = TransformerLayer "crosstransformer.layers.$i" $x $null; $xt = TransformerLayer "crosstransformer.layers_t.$i" $xt $null }
}
$x = Transpose 'crosstransformer/from_tokens' (Reshape 'crosstransformer/grid' $x @(1, $t, 8, 384)) @(0, 3, 2, 1)
$xt = Transpose 'crosstransformer/from_tokens_t' (Reshape 'crosstransformer/grid_t' $xt @(1, 1, 1344, 384)) @(0, 3, 1, 2)

foreach ($i in 0..3) {
    $x = Decoder "decoder.$i" $x $skips[3 - $i] 0 $true ($i -eq 3)
    $xt = Decoder "tdecoder.$i" $xt $skipsT[3 - $i] $lengths[3 - $i] $false ($i -eq 3)
}

$k = $Stems * 2
$sdev = Convert-Real 'spectrum/deviation_half' $sf.Dev 10; $smean = Convert-Real 'spectrum/mean_half' $sf.Mean 10
$x = Same Add 'istft/offset' @((Same Mul 'istft/loudness' @($x, $sdev)), $smean)
$f = $k * $t
$x = Transpose 'istft/order' (Reshape 'istft/bins' $x @($k, 64, 64, $t)) @(0, 2, 1, 3)
$x = Transpose 'istft/time_first' (Reshape 'istft/flat' $x @($k, 4096, $t)) @(0, 2, 1)
$wt = [float[]]::new(4096); [Array]::Fill($wt, [float]2); $wt[0] = 1; $wt[32] = 1       # half the spectrum is stored, so it counts twice, except the constant term
$x = Same Mul 'istft/weighted' @((Reshape 'istft/planes' $x @($f, 64, 64)), (Const 'istft.weight' @(64, 64) $wt))
$x = MatMul 'istft/rows' $x (Const 'istft.rows' @(64, 128) $m.RowsBack)                            # [frame, c, (re|im) b]
$re, $im = Turn 'istft/turn' (Slice 'istft/re' $x 2 0 64) (Slice 'istft/im' $x 2 64 128) $tc $ts $false
$x = MatMul 'istft/columns' (Const 'istft.columns' @(64, 128) $m.ColsBack) (Emit Concat 'istft/stack' @($re, $im) @($f, 128, 64) @{ axis = 1L })
$fr = Reshape 'istft/frames' (Same Mul 'istft/windowed' @($x, (Const 'istft.window' @(64, 64) $m.OutWindow))) @($k, $t, 4096)
$sum = $null
foreach ($j in 0..3) {
    $piece = Slice "istft/piece$j" $fr 2 (1024 * $j) (1024 * ($j + 1))
    $piece = Emit Pad "istft/shift$j" @($piece, (Ints @(0, $j, 0, 0, (3 - $j), 0))) @($k, 339, 1024) @{ mode = 'constant' }
    $sum = if ($sum) { Same Add "istft/overlap$j" @($sum, $piece) } else { $piece }
}
$x = Reshape 'istft/line' $sum @($k, 347136)
$x = Reshape 'istft/stems' (Slice 'istft/trim' $x 1 1536 (1536 + $Len)) @(1, $Stems, 2, $Len)
$tdev = Convert-Real 'waveform/deviation_half' $st.Dev 10; $tmean = Convert-Real 'waveform/mean_half' $st.Mean 10
$xt = Reshape 'waveform/stems' $xt @(1, $Stems, 2, $Len)
$xt = Same Add 'waveform/offset' @((Same Mul 'waveform/loudness' @($xt, $tdev)), $tmean)
$x = Convert-Real 'stems_full' (Same Add 'stems_sum' @($x, $xt)) 1
$last = $g.Nodes[$g.Nodes.Count - 1]; $last.Out = @('stems')
$v = [OnnxValue]::new(); $v.Name = 'stems'; $v.Type = 1; $v.Dims = @(1, $Stems, 2, $Len); $g.Outputs.Add($v)

$left = @($w.Keys | Where-Object { !$Used.Contains($_) }); if ($left) { throw "weights never used: $($left -join ', ')" }
# every tensor's shape goes into the file, so a compiler has nothing to work out
foreach ($n in $g.Nodes) {
    if ($n.Out[0] -eq 'stems') { continue }
    $v = [OnnxValue]::new(); $v.Name = $n.Out[0]; $v.Dims = [object[]]$Shape[$n.Out[0]]; $v.Type = $Type[$n.Out[0]]; $g.Shapes[$v.Name] = $v
}
Write-Onnx $g $out
if ($Report) { $Stat | Export-Csv $Report }
"{0}: {1} operations, {2} tensors, {3:n1} billion multiplies, {4:n0} MB" -f (Split-Path $out -Leaf), $g.Nodes.Count, $g.Tensors.Count, (($Stat | Measure-Object Macs -Sum).Sum / 1e9), ((Get-Item $out).Length / 1e6)
}
# ---- running it ----
# Runs an ONNX file through ONNX Runtime's CPU engine from PowerShell. Used for checking and timing only.
function New-Session([string]$Path, [int]$Threads = 4, [string]$level = 'ORT_ENABLE_ALL', [string]$SaveTo, [switch]$Profile) {
    $o = [Microsoft.ML.OnnxRuntime.SessionOptions]::new()
    $o.IntraOpNumThreads = $Threads
    $o.GraphOptimizationLevel = $level
    $o.LogSeverityLevel = 'ORT_LOGGING_LEVEL_ERROR'
    if ($SaveTo) { $o.OptimizedModelFilePath = $SaveTo }
    if ($Profile) { $o.EnableProfiling = $true }
    return [Microsoft.ML.OnnxRuntime.InferenceSession]::new($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path), $o)
}
function Invoke-Session($Session, [float[]]$Data, [int[]]$Shape) {
    $t = [Microsoft.ML.OnnxRuntime.Tensors.DenseTensor[float]]::new([Memory[float]]::new($Data), [int[]]$Shape, $false)
    $in = [System.Collections.Generic.List[Microsoft.ML.OnnxRuntime.NamedOnnxValue]]::new()
    $in.Add([Microsoft.ML.OnnxRuntime.NamedOnnxValue]::CreateFromTensor[float](@($Session.InputMetadata.Keys)[0], $t))
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = $Session.Run($in)
    $sw.Stop()
    $out = [ordered]@{}
    foreach ($x in $r) { $out[$x.Name] = $x.AsTensor[float]().Buffer.ToArray() }
    $r.Dispose()
    return [pscustomobject]@{ Ms = $sw.Elapsed.TotalMilliseconds; Out = $out }
}
function Read-Floats([string]$Path) {
    $b = [IO.File]::ReadAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)); $f = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $f, 0, $b.Length); return , $f
}
function Write-Floats([string]$Path, [float[]]$f) {
    $b = [byte[]]::new($f.Length * 4); [Buffer]::BlockCopy($f, 0, $b, 0, $b.Length); [IO.File]::WriteAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path), $b)
}
$names = 'drums', 'bass', 'other', 'vocals', 'guitar', 'piano'
$full = { param($p) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p) }
$songPath = & $full $Song
if (!(Test-Path -LiteralPath $songPath)) { throw "Song not found: $songPath" }
if (!$OutDir) { $OutDir = Join-Path (Split-Path $songPath) ([IO.Path]::GetFileNameWithoutExtension($songPath) + ' stems') }

# ONNX Runtime, kept in a folder beside this script and checked before use
$ortDir = Join-Path $PSScriptRoot 'onnxruntime'
$native = if ($IsWindows) { 'runtimes/win-x64/native/onnxruntime.dll' } else { 'runtimes/linux-x64/native/libonnxruntime.so' }
if (!(Test-Path (Join-Path $ortDir (Split-Path $native -Leaf)))) {
    $null = New-Item -ItemType Directory -Force $ortDir
    $packages = @(
        @('microsoft.ml.onnxruntime.managed', '7a353aae8873bcd621ba959f23ded579c9b116a018eca7af6242d05ee3a4e753', 'lib/net8.0/Microsoft.ML.OnnxRuntime.dll'),
        @('microsoft.ml.onnxruntime', 'a9150bc2992cbbb6722070da9910e1ffa989a8bfc67bdd5bb8e745ca755641db', $native))
    foreach ($k in $packages) {
        "Downloading $($k[0]) 1.32.0 from nuget.org"
        $zip = Join-Path $ortDir "$($k[0]).zip"
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/$($k[0])/1.32.0/$($k[0]).1.32.0.nupkg" -OutFile $zip
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $k[1]) { Remove-Item $zip; throw "$($k[0]) did not arrive intact. Run this again." }
        $z = [IO.Compression.ZipFile]::OpenRead($zip)
        try { [IO.Compression.ZipFileExtensions]::ExtractToFile($z.GetEntry($k[2]), (Join-Path $ortDir (Split-Path $k[2] -Leaf)), $true) } finally { $z.Dispose() }
        Remove-Item $zip
    }
}
Add-Type -Path (Join-Path $ortDir 'Microsoft.ML.OnnxRuntime.dll')

if (!$Model) { $Model = Join-Path $PSScriptRoot 'htdemucs_6s_fast.onnx' }
if (!(Test-Path $Model)) {
    if (!$Weights) { throw 'First run: point -Weights at 5c90dfd2.safetensors.' }
    if (!(Test-Path $Weights)) { throw "Weights not found: $Weights" }
    'Writing the model'
    $part = "$(& $full $Model).part"
    New-DemucsGraph -Weights $Weights -Out $part
    [IO.File]::Move($part, (& $full $Model), $true)
}

# the only compiled part: adding chunks together sample by sample is too slow in interpreted PowerShell
Add-Type -TypeDefinition @'
public static class StemMix {
    public static double[] Loudness(float[] x) {
        double sum = 0, sq = 0; int n = x.Length / 2;
        for (int i = 0; i < x.Length; i++) sum += x[i];
        double mean = sum / x.Length;
        for (int i = 0; i < x.Length; i += 2) { double m = (x[i] + x[i + 1]) * 0.5 - mean; sq += m * m; }
        return new[] { mean, System.Math.Sqrt(sq / n) + 1e-8 };
    }
    public static void Load(float[] x, int at, int n, float mean, float dev, float[] chunk, int size) {
        System.Array.Clear(chunk);
        for (int i = 0; i < n; i++) { chunk[i] = (x[2 * (at + i)] - mean) / dev; chunk[size + i] = (x[2 * (at + i) + 1] - mean) / dev; }
    }
    public static float[] Window(int size, int n, int fade, bool first, bool last) {
        var w = new float[n];
        for (int i = 0; i < n; i++) w[i] = !first && i < fade ? i / (float)fade : !last && i > size - fade ? (size - i) / (float)fade : 1f;
        return w;
    }
    public static void Weigh(float[] weight, int at, float[] w) { for (int i = 0; i < w.Length; i++) weight[at + i] += w[i]; }
    public static void Add(float[] y, int left, int size, float[] w, float[] stem, int at) {
        for (int i = 0; i < w.Length; i++) { stem[2 * (at + i)] += y[left + i] * w[i]; stem[2 * (at + i) + 1] += y[left + size + i] * w[i]; }
    }
    public static void Finish(float[] stem, float[] weight, float mean, float dev) {
        for (int i = 0; i < weight.Length; i++) { float g = weight[i] > 1e-7f ? weight[i] : 1f; stem[2 * i] = stem[2 * i] / g * dev + mean; stem[2 * i + 1] = stem[2 * i + 1] / g * dev + mean; }
    }
}
'@

'Reading the song'
$x = [SongFile]::Read($songPath)
$count = [int]($x.Length / 2)
$mean, $dev = [StemMix]::Loudness($x)
$size = 343980; $fade = 85995; $hop = $size - $fade
$Stems = @(foreach ($n in $names) { , [float[]]::new($x.Length) }); $weight = [float[]]::new($count)
$Session = New-Session $Model $Threads
$in = [float[]]::new(2 * $size); $ms = 0.0; $chunks = 0; $all = [Math]::Ceiling($count / $hop)
for ($start = 0; $start -lt $count; $start += $hop) {
    $n = [Math]::Min($size, $count - $start)
    [StemMix]::Load($x, $start, $n, $mean, $dev, $in, $size)
    $r = Invoke-Session $Session $in (1, 2, $size); $y = $r.Out['stems']; $ms += $r.Ms
    $w = [StemMix]::Window($size, $n, $fade, $start -eq 0, $start + $size -ge $count)
    [StemMix]::Weigh($weight, $start, $w)
    for ($s = 0; $s -lt 6; $s++) { [StemMix]::Add($y, 2 * $s * $size, $size, $w, $Stems[$s], $start) }
    $chunks++
    Write-Progress 'Separating' "chunk $chunks of $all, $([int]$r.Ms) ms" -PercentComplete (100 * $chunks / $all)
}
Write-Progress 'Separating' -Completed
$dir = & $full $OutDir; $null = [IO.Directory]::CreateDirectory($dir)
for ($s = 0; $s -lt 6; $s++) {
    [StemMix]::Finish($Stems[$s], $weight, $mean, $dev)
    [SongFile]::WriteWav((Join-Path $dir "$($names[$s]).wav"), $Stems[$s])
}
"Six stems are in $dir"
"{0:n0} s of music in {1} chunks: {2:n1} s in the model, {3:n1} times real time" -f ($count / 44100), $chunks, ($ms / 1000), ($count / 44.1 / $ms)
