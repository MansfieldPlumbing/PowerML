<#
.SYNOPSIS
Demucs v4, six stems, on DirectML called directly from PowerShell. No Python, no ONNX Runtime, no TensorRT.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -SelfTest -Weights "models\5c90dfd2.safetensors"
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -Song "song.mp3" -Weights "models\5c90dfd2.safetensors"
.PARAMETER Weights
The author's 5c90dfd2.safetensors (55 MB, huggingface.co/adefossez/HTDemucs-6s).
.PARAMETER SelfTest
Checks each kind of operator, then each step of the model against saved answers, and names the first that differs.
Everything it prints is also saved to demucs-selftest.txt.
.PARAMETER AdapterIndex
Which graphics card, counting from 0. Left out, it picks the one with the most memory.
.PARAMETER Reference
A folder made by Write-DemucsReference.ps1. The self test then compares every number of every step, not a sample of 64.
.PARAMETER NoDriverKernels
Uses DirectML's own shaders in place of the graphics driver's. Slower. Try it if the self test finds wrong numbers.
.PARAMETER CutAfter
Where to cut the model into separate graphs, by step name with * and ?, like "encoder.0,tokens*". The pieces run one after another and hand
their results over on the card. all is one graph for each of the 35 steps, and none is one big graph. Default: none.
One graph is right and repeats to the last bit on both halves of a V340L held at 300 MHz. The steps are in this order:
stft level encoder.0-3 tokens | level_t tencoder.0-3 tokens_t | layers.0 layers_t.0 ... layers.4 layers_t.4 | image decoder.0-3 istft | image_t tdecoder.0-3 sum
.PARAMETER Keep
Results to keep as extra graph outputs, by tensor name, like "f1,t2". Works with -TestSteps, -SelfTest and -Song.
.PARAMETER TestSteps
Joins only the steps named, feeds them the right inputs, and compares what comes out. Add -Keep, -CutAfter, -NoDriverKernels or -Reference to taste.
.PARAMETER Repeat
How many times -TestSteps runs the joined steps, one straight after another, before comparing every run bit for bit. Default 2; try 20 to see
whether the card itself can be trusted. A healthy card gives the same bits every time. Also sets how long -FindFault checks first (default 20).
.PARAMETER UseSplit
Halves tensors with DirectML's own SPLIT in place of two slices. DirectML 1.13 and later gives wrong answers
then, on every card tried, so it is here only to be tested. Works with -SelfTest, -TestSteps and -Song.
.PARAMETER FindFault
Checks first that the card repeats itself, and stops if it doesn't. Then it
joins the steps named, finds the first operator whose result goes wrong, then makes the graph as small as it can while it still goes wrong,
and tries it again with made-up numbers. Ends with a list of the operators and a command that repeats the fault without the weights.
.PARAMETER Replay
What -FindFault printed. Runs that small graph with made-up numbers. Needs no weights.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -TestSteps "encoder.0,encoder.1" -Keep f1 -Weights "models\5c90dfd2.safetensors" -Reference .\reference
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -TestSteps encoder.1 -Repeat 20 -Weights "models\5c90dfd2.safetensors"
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -FindFault "encoder.0,encoder.1" -Weights "models\5c90dfd2.safetensors" -Reference .\reference
#>
#requires -Version 7.4
[CmdletBinding()]
param(
    [string] $Song,
    [string] $Weights,
    [string] $OutDir,
    [int]    $AdapterIndex = -1,
    [switch] $SelfTest,
    [string] $Reference,
    [switch] $NoDriverKernels,
    [string[]] $CutAfter,
    [string[]] $Keep,
    [string[]] $TestSteps,
    [string[]] $FindFault,
    [ValidateRange(0, 1000)][int] $Repeat = 0,
    [switch] $UseSplit,
    [string] $Replay
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ==============================================================================
# 1. Loops that are too slow in interpreted PowerShell
# ==============================================================================

if (-not ('DemucsLoops' -as [type])) { Add-Type -TypeDefinition @'
using System;
public static class DemucsLoops {
    public static float[] HalfToFloat(byte[] raw) {
        var f = new float[raw.Length / 2];
        for (int i = 0; i < f.Length; i++) f[i] = (float)BitConverter.UInt16BitsToHalf(BitConverter.ToUInt16(raw, i * 2));
        return f;
    }
    // how far a is from the right answer: 60 dB means errors a thousand times smaller than the signal
    public static double Match(float[] right, float[] a) {
        double p = 0, e = 0;
        for (int i = 0; i < right.Length; i++) { double r = right[i], d = a[i] - r; p += r * r; e += d * d; }
        return double.IsNaN(e) || double.IsInfinity(e) ? -999 : e == 0 ? 200 : 10 * Math.Log10((p + 1e-30) / e);
    }
    public static bool Same(byte[] a, byte[] b) { return a.AsSpan().SequenceEqual(b); }
    // made-up numbers, the same for the same seed
    public static byte[] Noise(int n, uint seed, float size) {
        var x = new float[n]; uint s = seed * 2654435761 + 1; if (s == 0) s = 1;
        for (int i = 0; i < n; i++) { s ^= s << 13; s ^= s >> 17; s ^= s << 5; x[i] = (s / 2147483648f - 1) * size; }
        var b = new byte[4 * n]; Buffer.BlockCopy(x, 0, b, 0, b.Length); return b;
    }
    public static float[] Transpose(float[] x, int rows, int cols) {
        var o = new float[x.Length];
        for (int r = 0; r < rows; r++) for (int c = 0; c < cols; c++) o[c * rows + r] = x[r * cols + c];
        return o;
    }
    // the same 7.8 s of made-up music every time: left channel, then right
    public static float[] TestMusic(int n) {
        var x = new float[2 * n]; uint s = 2463534242;
        for (int i = 0; i < n; i++) {
            double t = i / 44100.0, beat = (i % 22050) / 44100.0, tick = (i % 11025) / 44100.0, bar = (i % 88200) / 44100.0;
            s ^= s << 13; s ^= s >> 17; s ^= s << 5; double noise = s / 2147483648.0 - 1;
            double kick = 0.5 * Math.Exp(-12 * beat) * Math.Sin(2 * Math.PI * 55 * beat), hat = 0.15 * Math.Exp(-60 * tick) * noise;
            double bass = 0.2 * Math.Sin(2 * Math.PI * 82.5 * t), chord = 0, pluck = 0;
            for (int k = 1; k <= 5; k++) { chord += Math.Sin(2 * Math.PI * 220 * k * t) / k + Math.Sin(2 * Math.PI * 277.5 * k * t) / k; pluck += Math.Exp(-3 * k * bar) * Math.Sin(2 * Math.PI * 330 * k * bar) / k; }
            double voice = 0; for (int k = 1; k <= 8; k++) voice += Math.Sin(2 * Math.PI * 440 * k * t + 3 * Math.Sin(2 * Math.PI * 5 * t)) / (k * k);
            x[i] = (float)(kick + hat + bass + 0.06 * chord + 0.05 * pluck + 0.08 * voice);
            x[n + i] = (float)(kick + 0.6 * hat + bass + 0.03 * chord + 0.1 * pluck + 0.08 * voice);
        }
        return x;
    }
    public static double[] Loudness(float[] x) {
        double sum = 0, sq = 0; int n = x.Length / 2;
        for (int i = 0; i < x.Length; i++) sum += x[i];
        double mean = sum / x.Length;
        for (int i = 0; i < x.Length; i += 2) { double m = (x[i] + x[i + 1]) * 0.5 - mean; sq += m * m; }
        return new[] { mean, Math.Sqrt(sq / n) + 1e-8 };
    }
    public static void Load(float[] x, int at, int n, float mean, float dev, float[] chunk, int size) {
        Array.Clear(chunk);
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
'@ }

# ==============================================================================
# 2. to 4. Native calls, D3D12, DirectML graph builder and safetensors reader, from StableDiffusion.ps1
# ==============================================================================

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
                [System.Reflection.AssemblyName]::new('NativeBinder.' + [Guid]::NewGuid().ToString('N')),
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

    D3D12Context([int] $AdapterIndex) {
        $this.Binder = [NativeBinder]::new()
        $this.Arena = [NativeArena]::new()
        $this.IidResource = $this.Arena.Guid('696442be-a72e-4059-bc79-5b5c98040fad')
        $this.IidHeap = $this.Arena.Guid('8efb471d-616c-4f49-90f7-127bb763fa51')
        $this.IidDmlOp = $this.Arena.Guid('26caae7a-3081-4633-9581-226fbe57695d')
        $this.IidCompiled = $this.Arena.Guid('6b15e56a-bf5c-4902-92d8-da3a650afea4')
        $this.IidInitializer = $this.Arena.Guid('427c1113-435c-469c-8676-4d5dd072f813')
        $this.IidBindingTable = $this.Arena.Guid('29c687dc-de74-4e3b-ab00-1168f2fc3cfc')
        $this.InitDevice($AdapterIndex)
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
        $gone = if ($this.Binder.IsCompiled) {   # ID3D12Device::GetDeviceRemovedReason
            [NativeInterop]::Call_I_P([NativeBinder]::VtableSlot($this.D3DDevice, 37), $this.D3DDevice)
        } else {
            [int]$this.Binder.CallCom($this.D3DDevice, 37, [int], [Type[]]@(), [object[]]@())
        }
        if ($gone -lt 0) { throw "The graphics card stopped answering: $([NativeArena]::HResultHex($gone)). 0x887A0006 means one step ran too long for Windows." }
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
    [string] $Label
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

    [string] $Label = ''            # the step being written, so an error can name it
    [bool] $Alone = $false          # compiles the only operator by itself, for Test-Demucs.ps1
    [uint] $ExecutionFlags = 0      # 1 lets DirectML drop to 16 bit, which breaks Demucs. 2 turns the driver's own kernels off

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

    [DmlTensorRef[]] AddNode([uint] $opType, [IntPtr] $descPtr, [DmlTensorRef[]] $reads, [DmlTensorSpec[]] $specs) {
        $idx = $this.Nodes.Count
        $n = [DmlNodeDef]::new()
        $n.Index = $idx
        $n.OpType = $opType
        $n.Label = $this.Label
        $n.OpDescPtr = $descPtr
        $n.Inputs = $reads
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
        $flat = $this.View($x, [uint[]]@($outer, 1, 1, $last))
        $outSpec = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, [uint[]]@($outer, 1, 1, $last), $null)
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

    [DmlTensorRef[]] Split([DmlTensorRef] $x, [int] $count, [uint] $axis) {
        $xs = $x.Spec.Sizes
        $partSizes = [uint[]]$xs.Clone()
        $partSizes[$axis] = [uint]($xs[$axis] / $count)
        $outSpecs = [DmlTensorSpec[]]::new($count)
        $outDescs = $this.Ctx.Arena.Alloc($count * 16)
        for ($i = 0; $i -lt $count; $i++) {
            $outSpecs[$i] = [DmlGraph]::MakeSpec($x.Spec.DataType, [uint]0, $partSizes, $null)
            $this.WriteTensorDescAt([IntPtr]::Add($outDescs, $i * 16), $outSpecs[$i])
        }
        $d = $this.Ctx.Arena.Alloc(32)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec))
        [NativeArena]::W32($d, 8, [uint]$count)
        [NativeArena]::WP($d, 16, $outDescs)
        [NativeArena]::W32($d, 24, $axis)
        return $this.AddNode([uint]62, $d, [DmlTensorRef[]]@($x), $outSpecs)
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

    # Describes every node and every edge to DirectML and returns the DML_GRAPH_DESC.
    [IntPtr] WriteGraphDesc([IntPtr[]] $ops) {
        $arena = $this.Ctx.Arena
        $nodeDescs = $arena.Alloc($this.Nodes.Count * 16)
        $inputEdges = [System.Collections.Generic.List[IntPtr]]::new()
        $interEdges = [System.Collections.Generic.List[IntPtr]]::new()
        $outputEdges = [System.Collections.Generic.List[IntPtr]]::new()
        for ($ni = 0; $ni -lt $this.Nodes.Count; $ni++) {
            $n = $this.Nodes[$ni]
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
        return $graphDesc
    }

    [CompiledDmlGraph] Compile([System.Collections.Generic.Dictionary[string, byte[]]] $Weights) {
        $arena = $this.Ctx.Arena
        $dml = $this.Ctx.DmlDevice1
        $ops = [IntPtr[]]::new($this.Nodes.Count)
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
                [NativeArena]::CheckHr($hrOp, "IDMLDevice::CreateOperator(node $ni, opType=$($n.OpType), step '$($n.Label)')")
                $ops[$ni] = [NativeArena]::RP($opOut, 0)

            }
            $graphDesc = $this.WriteGraphDesc($ops)

            $compOut = $arena.Alloc(8)
            # IDMLDevice1::CompileGraph (slot 17), flags from ExecutionFlags.
            $hrComp = if ($this.Alone) {   # IDMLDevice::CompileOperator (slot 9)
                if ($ops.Length -ne 1) { throw 'Alone is for a graph of one operator.' }
                [int]$this.Ctx.Binder.CallCom($dml, 9, [int], [Type[]]@([IntPtr], [uint], [IntPtr], [IntPtr]), [object[]]@($ops[0], $this.ExecutionFlags, $this.Ctx.IidCompiled, $compOut))
            } elseif ($this.Ctx.Binder.IsCompiled) {
                [NativeInterop]::Call_I_PUPP([NativeBinder]::VtableSlot($dml, 17), $dml, $graphDesc, $this.ExecutionFlags, $this.Ctx.IidCompiled, $compOut)
            } else {
                [int]$this.Ctx.Binder.CallCom($dml, 17, [int], [Type[]]@([IntPtr], [uint], [IntPtr], [IntPtr]), [object[]]@($graphDesc, $this.ExecutionFlags, $this.Ctx.IidCompiled, $compOut))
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
                        if (-not $Weights.ContainsKey($inp.WeightKey)) {
                            throw "Missing weight tensor '$($inp.WeightKey)' for DirectML graph."
                        }
                        $payload = $Weights[$inp.WeightKey]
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
                    if ($weightStaging.Count -eq 0) {
                        # no weights: nothing to hand over
                    } elseif ($this.Ctx.Binder.IsCompiled) {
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

# Reads an exported ONNX file just far enough to get its weights, and gives them their PyTorch names back.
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
function Read-OnnxGraph([ProtoReader]$r, [byte[]]$File) {
    $g = [OnnxGraph]::new(); $g.File = $File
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
function Read-Onnx([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path))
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

class Weight { [int[]]$Dims; [float[]]$Data }
function ConvertFrom-RawTensor([byte[]]$File, [long]$Offset, [long]$Length, [string]$Type) {
    if ($Type -eq 'F32') { $f = [float[]]::new($Length / 4); [Buffer]::BlockCopy($File, $Offset, $f, 0, $Length); return , $f }
    if ($Type -eq 'F16') {
        $h = [ushort[]]::new($Length / 2); [Buffer]::BlockCopy($File, $Offset, $h, 0, $Length)
        $f = [float[]]::new($h.Length)
        for ($i = 0; $i -lt $h.Length; $i++) { $f[$i] = [float][BitConverter]::UInt16BitsToHalf($h[$i]) }
        return , $f
    }
    throw "tensor type $Type is not handled"
}
function ConvertTo-Transposed([float[]]$f, [int]$rows, [int]$Cols) {
    $o = [float[]]::new($f.Length)
    for ($r = 0; $r -lt $rows; $r++) { $p = $r * $Cols; for ($c = 0; $c -lt $Cols; $c++) { $o[$c * $rows + $r] = $f[$p + $c] } }
    return , $o
}
function Import-ExportedOnnxWeights([string]$path) {
    $g = Read-Onnx $path
    $used = @{}
    foreach ($n in $g.Nodes) { foreach ($i in $n.In) { if ($i.StartsWith('onnx::') -and $g.Tensors.Contains($i)) { $used[$i] = $n } } }
    $w = [ordered]@{}
    foreach ($k in $g.Tensors.Keys) {
        $t = $g.Tensors[$k]
        if ($t.Type -ne 1) { continue }
        $name = $k; $dims = [int[]]$t.Dims; $data = ConvertFrom-RawTensor $g.File $t.Offset $t.Length 'F32'
        if ($k.StartsWith('onnx::')) {
            # the exporter renamed it, but the node that uses it still carries the module's path
            $n = $used[$k]; $parts = [System.Collections.Generic.List[string]]::new()
            foreach ($p in $n.Name.Trim('/').Split('/')) {
                if ($parts.Count -and $p.StartsWith($parts[$parts.Count - 1] + '.')) { $parts[$parts.Count - 1] = $p } else { $parts.Add($p) }
            }
            $parts.RemoveAt($parts.Count - 1); $module = $parts -join '.'
            $kind = $k.Substring(6).Split('_')[0]
            if ($kind -eq 'MatMul') {
                $data = ConvertTo-Transposed $data $dims[0] $dims[1]; $dims = @($dims[1], $dims[0])
                $name = $module + $(if ($module.EndsWith('_attn')) { '.in_proj_weight' } else { '.weight' })
            }
            elseif ($module -match 'dconv\.layers\.\d\.6$') { $name = "$module.scale" }
            elseif ($kind -eq 'Mul') { $name = "$module.weight" }
            else { $name = "$module.bias" }
            if ($dims.Count -eq 2 -and $dims[1] -eq 1) { $dims = @($dims[0]) }
        }
        if ($w.Contains($name)) { throw "two tensors map to $name ($k)" }
        $x = [Weight]::new(); $x.Dims = $dims; $x.Data = $data; $w[$name] = $x
    }
    return $w
}

# Reads any song Windows can decode (MP3, FLAC, M4A, WAV) through Media Foundation, or a WAV file directly.
# Always hands back 44.1 kHz stereo as interleaved 32 bit floats.
class SongFile {
    static [float[]] Read([string] $path) {
        $head = [byte[]]::new(12)
        $fs = [System.IO.File]::OpenRead($path)
        try { $null = $fs.Read($head, 0, 12) } finally { $fs.Dispose() }
        if ([Text.Encoding]::ASCII.GetString($head, 0, 4) -eq 'RIFF') {
            $wav = [SongFile]::ReadWav($path)
            if ($null -ne $wav) { return $wav }
        }
        if (-not $global:IsWindows) { throw "Only 44.1 kHz stereo WAV files can be read away from Windows: $path" }
        return [SongFile]::ReadMediaFoundation($path)
    }

    # returns null when the file is a WAV that needs converting
    static [float[]] ReadWav([string] $path) {
        $b = [System.IO.File]::ReadAllBytes($path)
        [long]$p = 12; [int]$format = 0; [int]$bits = 0; [int]$chan = 0; [int]$rate = 0
        while ($p + 8 -le $b.Length) {
            $id = [Text.Encoding]::ASCII.GetString($b, [int]$p, 4)
            [long]$len = [BitConverter]::ToUInt32($b, [int]$p + 4)
            if ($id -eq 'fmt ') {
                $format = [BitConverter]::ToUInt16($b, [int]$p + 8); $chan = [BitConverter]::ToUInt16($b, [int]$p + 10)
                $rate = [int][BitConverter]::ToUInt32($b, [int]$p + 12); $bits = [BitConverter]::ToUInt16($b, [int]$p + 22)
                if ($format -eq 0xFFFE) { $format = [BitConverter]::ToUInt16($b, [int]$p + 32) }
            } elseif ($id -eq 'data') {
                $at = [int]$p + 8
                [long]$bytes = [Math]::Min($len, $b.Length - $at)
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
            $p += 8 + $len + ($len % 2)
        }
        throw "No audio found in $path"
    }

    static [float[]] ReadMediaFoundation([string] $path) {
        $bind = [NativeBinder]::new()
        $mem = [NativeArena]::new()
        $tP = [IntPtr]; $tU = [uint]; $tI = [int]
        $reader = [IntPtr]::Zero; $want = [IntPtr]::Zero; $got = [IntPtr]::Zero
        try {
            [NativeArena]::CheckHr([int]$bind.CallExport('mfplat.dll', 'MFStartup', $tI, [Type[]]@($tU, $tU), [object[]]@([uint]0x00020070, [uint]0)), 'MFStartup')
            $out = $mem.Alloc(8)
            $url = [System.Runtime.InteropServices.Marshal]::StringToHGlobalUni($path)
            try {
                [NativeArena]::CheckHr([int]$bind.CallExport('mfreadwrite.dll', 'MFCreateSourceReaderFromURL', $tI, [Type[]]@($tP, $tP, $tP), [object[]]@($url, [IntPtr]::Zero, $out)), "Opening $path")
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

    static [void] WriteWav([string] $path, [float[]] $x) {
        $raw = [byte[]]::new($x.Length * 4)
        [Buffer]::BlockCopy($x, 0, $raw, 0, $raw.Length)
        $f = [System.IO.BinaryWriter]::new([System.IO.File]::Create($path))
        try {
            $f.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $f.Write([uint]($raw.Length + 36)); $f.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $f.Write([uint]16)
            $f.Write([ushort]3); $f.Write([ushort]2); $f.Write([uint]44100); $f.Write([uint](44100 * 8)); $f.Write([ushort]8); $f.Write([ushort]32)
            $f.Write([Text.Encoding]::ASCII.GetBytes('data')); $f.Write([uint]$raw.Length); $f.Write($raw)
        } finally { $f.Dispose() }
    }
}

# ==============================================================================
# 5. The operators Demucs needs that the Stable Diffusion graph didn't
# ==============================================================================

class DemucsGraph : DmlGraph {
    [System.Collections.Generic.Dictionary[string, byte[]]] $Data      # every weight and table, by name

    DemucsGraph([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $table) : base($ctx) { $this.Data = $table }

    static [uint[]] Packed([uint[]] $sizes) {
        $st = [uint[]]::new($sizes.Length); [uint]$run = 1
        for ($i = $sizes.Length - 1; $i -ge 0; $i--) { $st[$i] = $run; $run *= $sizes[$i] }
        return $st
    }

    # the same bytes seen with other sizes and strides
    [DmlTensorRef] Restride([DmlTensorRef] $x, [uint[]] $sizes, [uint[]] $strides) {
        $r = [DmlTensorRef]::new()
        $r.Spec = [DmlGraph]::MakeSpec($x.Spec.DataType, $x.Spec.Flags, $sizes, $strides)
        $r.ProducerNodeIndex = $x.ProducerNodeIndex; $r.ProducerOutputIndex = $x.ProducerOutputIndex; $r.GraphInputIndex = $x.GraphInputIndex
        return $r
    }

    # repeats every dimension of size 1 to reach the wanted sizes, without copying
    [DmlTensorRef] Broadcast([DmlTensorRef] $x, [uint[]] $sizes) {
        $have = $x.Spec.Sizes; $st = [DemucsGraph]::Packed($have); $same = $true
        for ($i = 0; $i -lt $sizes.Length; $i++) {
            if ($have[$i] -eq $sizes[$i]) { continue }
            if ($have[$i] -ne 1) { throw "$($this.Label): cannot repeat [$($have -join ',')] to [$($sizes -join ',')]" }
            $st[$i] = 0; $same = $false
        }
        if ($same) { return $x }
        return $this.Restride($x, $sizes, $st)
    }

    [DmlTensorRef] Transpose([DmlTensorRef] $x, [int[]] $order) {
        $st = [DemucsGraph]::Packed($x.Spec.Sizes); $sizes = [uint[]]::new($order.Length); $walk = [uint[]]::new($order.Length)
        for ($i = 0; $i -lt $order.Length; $i++) { $sizes[$i] = $x.Spec.Sizes[$order[$i]]; $walk[$i] = $st[$order[$i]] }
        return $this.Permute($x, $sizes, $walk)
    }

    hidden [DmlTensorRef] Two([uint] $op, [DmlTensorRef] $a, [DmlTensorRef] $b) {
        $sizes = [uint[]]::new($a.Spec.Sizes.Length)
        for ($i = 0; $i -lt $sizes.Length; $i++) { $sizes[$i] = [Math]::Max($a.Spec.Sizes[$i], $b.Spec.Sizes[$i]) }
        $a = $this.Broadcast($a, $sizes); $b = $this.Broadcast($b, $sizes)
        $o = [DmlGraph]::MakeSpec($a.Spec.DataType, 0, $sizes, $null)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($a.Spec)); [NativeArena]::WP($d, 8, $this.AllocTensorDesc($b.Spec)); [NativeArena]::WP($d, 16, $this.AllocTensorDesc($o))
        return $this.AddNode($op, $d, [DmlTensorRef[]]@($a, $b), [DmlTensorSpec[]]@($o))[0]
    }
    [DmlTensorRef] Plus([DmlTensorRef] $a, [DmlTensorRef] $b) { return $this.Two(4, $a, $b) }       # ELEMENT_WISE_ADD
    [DmlTensorRef] Over([DmlTensorRef] $a, [DmlTensorRef] $b) { return $this.Two(10, $a, $b) }      # ELEMENT_WISE_DIVIDE
    [DmlTensorRef] Times([DmlTensorRef] $a, [DmlTensorRef] $b) { return $this.Two(24, $a, $b) }     # ELEMENT_WISE_MULTIPLY
    [DmlTensorRef] Minus([DmlTensorRef] $a, [DmlTensorRef] $b) { return $this.Two(30, $a, $b) }     # ELEMENT_WISE_SUBTRACT

    # square root of (x * scale + bias): DML_ELEMENT_WISE_SQRT_OPERATOR_DESC
    [DmlTensorRef] Root([DmlTensorRef] $x, [float] $scale, [float] $bias) {
        $o = [DmlGraph]::MakeSpec($x.Spec.DataType, 0, $x.Spec.Sizes, $null)
        $sb = $this.Ctx.Arena.Alloc(8); [NativeArena]::WF32($sb, 0, $scale); [NativeArena]::WF32($sb, 4, $bias)
        $d = $this.Ctx.Arena.Alloc(24)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec)); [NativeArena]::WP($d, 8, $this.AllocTensorDesc($o)); [NativeArena]::WP($d, 16, $sb)
        return $this.AddNode(29, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($o))[0]
    }

    # mean over one axis, which stays with size 1: DML_REDUCE_OPERATOR_DESC, function AVERAGE
    [DmlTensorRef] Mean([DmlTensorRef] $x, [uint] $axis) {
        $sizes = [uint[]]$x.Spec.Sizes.Clone(); $sizes[$axis] = 1
        $o = [DmlGraph]::MakeSpec($x.Spec.DataType, 0, $sizes, $null)
        $d = $this.Ctx.Arena.Alloc(40)
        [NativeArena]::W32($d, 0, 2)
        [NativeArena]::WP($d, 8, $this.AllocTensorDesc($x.Spec)); [NativeArena]::WP($d, 16, $this.AllocTensorDesc($o))
        [NativeArena]::W32($d, 24, 1); [NativeArena]::WP($d, 32, $this.Ctx.Arena.UInt32Array([uint[]]@($axis)))
        return $this.AddNode(55, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($o))[0]
    }

    # part of one axis: DML_SLICE_OPERATOR_DESC
    [DmlTensorRef] Cut([DmlTensorRef] $x, [int] $axis, [uint] $from, [uint] $count) {
        $sizes = [uint[]]$x.Spec.Sizes.Clone(); $sizes[$axis] = $count
        $off = [uint[]]::new($sizes.Length); $off[$axis] = $from
        $step = [uint[]]::new($sizes.Length); [Array]::Fill($step, [uint]1)
        $o = [DmlGraph]::MakeSpec($x.Spec.DataType, 0, $sizes, $null)
        $d = $this.Ctx.Arena.Alloc(48)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec)); [NativeArena]::WP($d, 8, $this.AllocTensorDesc($o))
        [NativeArena]::W32($d, 16, [uint]$sizes.Length)
        [NativeArena]::WP($d, 24, $this.Ctx.Arena.UInt32Array($off)); [NativeArena]::WP($d, 32, $this.Ctx.Arena.UInt32Array($sizes)); [NativeArena]::WP($d, 40, $this.Ctx.Arena.UInt32Array($step))
        return $this.AddNode(60, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($o))[0]
    }

    # DML_PADDING_OPERATOR_DESC. Mode 0 fills with zeros, 2 mirrors without repeating the edge.
    [DmlTensorRef] PadAxis([DmlTensorRef] $x, [int] $axis, [uint] $before, [uint] $after, [uint] $mode) {
        $n = $x.Spec.Sizes.Length
        $sizes = [uint[]]$x.Spec.Sizes.Clone(); $sizes[$axis] += $before + $after
        $p0 = [uint[]]::new($n); $p0[$axis] = $before; $p1 = [uint[]]::new($n); $p1[$axis] = $after
        $o = [DmlGraph]::MakeSpec($x.Spec.DataType, 0, $sizes, $null)
        $d = $this.Ctx.Arena.Alloc(48)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec)); [NativeArena]::WP($d, 8, $this.AllocTensorDesc($o))
        [NativeArena]::W32($d, 16, $mode); [NativeArena]::WF32($d, 20, 0.0); [NativeArena]::W32($d, 24, [uint]$n)
        [NativeArena]::WP($d, 32, $this.Ctx.Arena.UInt32Array($p0)); [NativeArena]::WP($d, 40, $this.Ctx.Arena.UInt32Array($p1))
        return $this.AddNode(64, $d, [DmlTensorRef[]]@($x), [DmlTensorSpec[]]@($o))[0]
    }

    # DML_CONVOLUTION_OPERATOR_DESC with everything Demucs uses: uneven kernels, dilation, uneven padding, and the backward
    # direction, which is a transposed convolution. Kernel, stride, dilation are [height, width]; pads are [top, left, bottom, right].
    [DmlTensorRef] Convolve([DmlTensorRef] $x, [string] $name, [uint] $outC, [uint[]] $k, [uint[]] $stride, [uint[]] $dil, [uint[]] $pads, [bool] $back) {
        $xs = $x.Spec.Sizes; $inC = $xs[1]; $size = [uint[]]::new(2)
        foreach ($i in 0, 1) {
            [long]$reach = $dil[$i] * ($k[$i] - 1) + 1; [long]$have = $xs[2 + $i]; [long]$pad = $pads[$i] + $pads[$i + 2]
            $size[$i] = if ($back) { ($have - 1) * $stride[$i] + $reach - $pad } else { [Math]::Floor(($have + $pad - $reach) / $stride[$i]) + 1 }
        }
        $fs = if ($back) { [uint[]]@($inC, $outC, $k[0], $k[1]) } else { [uint[]]@($outC, $inC, $k[0], $k[1]) }
        $w = $this.Weight("$name.weight", $fs, $x.Spec.DataType)
        $b = $this.Weight("$name.bias", [uint[]]@(1, $outC, 1, 1), $x.Spec.DataType)
        $o = [DmlGraph]::MakeSpec($x.Spec.DataType, 0, [uint[]]@($xs[0], $outC, $size[0], $size[1]), $null)
        $mem = $this.Ctx.Arena; $d = $mem.Alloc(104)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($x.Spec)); [NativeArena]::WP($d, 8, $this.AllocTensorDesc($w.Spec))
        [NativeArena]::WP($d, 16, $this.AllocTensorDesc($b.Spec)); [NativeArena]::WP($d, 24, $this.AllocTensorDesc($o))
        [NativeArena]::W32($d, 32, 1)                                   # CROSS_CORRELATION
        [NativeArena]::W32($d, 36, $(if ($back) { 1 } else { 0 }))      # BACKWARD or FORWARD
        [NativeArena]::W32($d, 40, 2)
        [NativeArena]::WP($d, 48, $mem.UInt32Array($stride)); [NativeArena]::WP($d, 56, $mem.UInt32Array($dil))
        [NativeArena]::WP($d, 64, $mem.UInt32Array([uint[]]@($pads[0], $pads[1]))); [NativeArena]::WP($d, 72, $mem.UInt32Array([uint[]]@($pads[2], $pads[3])))
        [NativeArena]::WP($d, 80, $mem.UInt32Array([uint[]]@(0, 0)))
        [NativeArena]::W32($d, 88, 1); [NativeArena]::WP($d, 96, [IntPtr]::Zero)
        return $this.AddNode(53, $d, [DmlTensorRef[]]@($x, $w, $b), [DmlTensorSpec[]]@($o))[0]
    }

    # Softmax goes in as [1,1,n,w], because a V340L with DirectML 1.15.4 refuses [n,1,1,w] with 0x80070057.
    [DmlTensorRef] SoftmaxLast([DmlTensorRef] $x) {
        $s = $x.Spec.Sizes; [uint]$last = $s[$s.Length - 1]; [uint]$rows = 1
        for ($i = 0; $i -lt $s.Length - 1; $i++) { $rows *= $s[$i] }
        $flat = $this.View($x, [uint[]]@(1, 1, $rows, $last))
        $o = [DmlGraph]::MakeSpec($x.Spec.DataType, 0, [uint[]]@(1, 1, $rows, $last), $null)
        $d = $this.Ctx.Arena.Alloc(16)
        [NativeArena]::WP($d, 0, $this.AllocTensorDesc($flat.Spec)); [NativeArena]::WP($d, 8, $this.AllocTensorDesc($o))
        return $this.View($this.AddNode(48, $d, [DmlTensorRef[]]@($flat), [DmlTensorSpec[]]@($o))[0], $s)
    }
    # Parts are cut out one by one, because DirectML gets one thing wrong after a SPLIT: part1 x sigmoid(part2) comes out as
    # part2 x sigmoid(part2). SPLIT itself is right, and so are the same parts added, joined or multiplied without the sigmoid. DirectML 1.8.2,
    # 1.10.1 and 1.12.1 are right, 1.13.1 to 1.15.6 are wrong, on every card tried. It looks as if 1.13 takes x * sigmoid(y) for its new SWISH,
    # x * sigmoid(x), when both come from one operator, without checking that they are the same result of it. Test-Demucs.ps1 -Split shows it.
    static [bool] $UseSplit = $false
    [DmlTensorRef[]] Split([DmlTensorRef] $x, [int] $count, [uint] $axis) {
        if ([DemucsGraph]::UseSplit) { return ([DmlGraph]$this).Split($x, $count, $axis) }
        [uint]$n = $x.Spec.Sizes[$axis] / $count; $parts = [DmlTensorRef[]]::new($count)
        for ($i = 0; $i -lt $count; $i++) { $parts[$i] = $this.Cut($x, $axis, $i * $n, $n) }
        return $parts
    }

    # matrix multiply over the last two axes, repeating whichever side has fewer matrices
    [DmlTensorRef] MatMul([DmlTensorRef] $a, [DmlTensorRef] $b) {
        $p = $a.Spec.Sizes; $q = $b.Spec.Sizes
        $n0 = [Math]::Max($p[0], $q[0]); $n1 = [Math]::Max($p[1], $q[1])
        return $this.Gemm($this.Broadcast($a, [uint[]]@($n0, $n1, $p[2], $p[3])), $this.Broadcast($b, [uint[]]@($n0, $n1, $q[2], $q[3])), $null, $false, $false, 1.0, 0.0)
    }
}

# ==============================================================================
# 6. Demucs v4, six stems (htdemucs_6s), as one graph: waveform in, stems out, Fourier transforms inside
# ==============================================================================

class DemucsModel {
    static [int] $Length = 343980      # samples in a chunk, 7.8 s
    static [int] $Frames = 336

    static [DmlTensorRef] Mean2([DemucsGraph] $g, [DmlTensorRef] $x, [uint[]] $axes) {
        # one axis at a time, the long one first: a single 32 bit sum over half a million values loses digits
        foreach ($a in $axes) { if ($x.Spec.Sizes[$a] -gt 1) { $x = $g.Mean($x, $a) } }
        return $x
    }

    static [DmlTensorRef] Normalize([DemucsGraph] $g, [DmlTensorRef] $x, [string] $p, [uint[]] $axes, [uint[]] $chan) {
        $c = $g.Minus($x, [DemucsModel]::Mean2($g, $x, $axes))
        $dev = $g.Root([DemucsModel]::Mean2($g, $g.Times($c, $c), $axes), 1.0, 1e-5)
        $y = $g.Times($g.Over($c, $dev), $g.Weight("$p.weight", $chan, 1))
        return $g.Plus($y, $g.Weight("$p.bias", $chan, 1))
    }

    static [DmlTensorRef] Gate([DemucsGraph] $g, [DmlTensorRef] $x) {      # GLU
        $half = $g.Split($x, 2, 1)
        return $g.Times($half[0], $g.Sigmoid($half[1]))
    }

    static [DmlTensorRef] Residual([DemucsGraph] $g, [DmlTensorRef] $x, [string] $p) {      # DConv
        [uint]$c = $x.Spec.Sizes[1]; [uint]$h = $c / 8
        foreach ($i in 0, 1) {
            $q = "$p.dconv.layers.$i"; [uint]$dil = 1 + $i
            $y = $g.Convolve($x, "$q.0", $h, @(1, 3), @(1, 1), @(1, $dil), @(0, $dil, 0, $dil), $false)
            $y = $g.Gelu([DemucsModel]::Normalize($g, $y, "$q.1", @(3, 1), @(1, $h, 1, 1)))
            $y = $g.Convolve($y, "$q.3", 2 * $c, @(1, 1), @(1, 1), @(1, 1), @(0, 0, 0, 0), $false)
            $y = [DemucsModel]::Gate($g, [DemucsModel]::Normalize($g, $y, "$q.4", @(3, 1), @(1, (2 * $c), 1, 1)))
            $x = $g.Plus($x, $g.Times($y, $g.Weight("$q.6.scale", @(1, $c, 1, 1), 1)))
        }
        return $x
    }

    static [DmlTensorRef] Encoder([DemucsGraph] $g, [DmlTensorRef] $x, [string] $p, [uint] $c, [bool] $freq) {
        $y = if ($freq) { $g.Convolve($x, "$p.conv", $c, @(8, 1), @(4, 1), @(1, 1), @(2, 0, 2, 0), $false) }
        else { [uint]$extra = (4 - $x.Spec.Sizes[3] % 4) % 4; $g.Convolve($x, "$p.conv", $c, @(1, 8), @(1, 4), @(1, 1), @(0, 2, 0, (2 + $extra)), $false) }
        $y = [DemucsModel]::Residual($g, $g.Gelu($y), $p)
        return [DemucsModel]::Gate($g, $g.Convolve($y, "$p.rewrite", 2 * $c, @(1, 1), @(1, 1), @(1, 1), @(0, 0, 0, 0), $false))
    }

    static [DmlTensorRef] Decoder([DemucsGraph] $g, [DmlTensorRef] $x, [DmlTensorRef] $skip, [string] $p, [uint] $outC, [uint] $want, [bool] $freq, [bool] $last) {
        [uint]$c = $x.Spec.Sizes[1]
        $x = $g.Plus($x, $skip)
        $y = if ($freq) { $g.Convolve($x, "$p.rewrite", 2 * $c, @(3, 3), @(1, 1), @(1, 1), @(1, 1, 1, 1), $false) }
        else { $g.Convolve($x, "$p.rewrite", 2 * $c, @(1, 3), @(1, 1), @(1, 1), @(0, 1, 0, 1), $false) }
        $y = [DemucsModel]::Residual($g, [DemucsModel]::Gate($g, $y), $p)
        $y = if ($freq) { $g.Convolve($y, "$p.conv_tr", $outC, @(8, 1), @(4, 1), @(1, 1), @(2, 0, 2, 0), $true) }
        else { $g.Convolve($y, "$p.conv_tr", $outC, @(1, 8), @(1, 4), @(1, 1), @(0, 2, 0, ($y.Spec.Sizes[3] * 4 + 2 - $want)), $true) }
        if (-not $last) { $y = $g.Gelu($y) }
        return $y
    }

    static [DmlTensorRef] TransformerLayer([DemucsGraph] $g, [DmlTensorRef] $x, [DmlTensorRef] $other, [string] $p) {
        $q = $g.LayerNorm($x, "$p.norm1.weight", "$p.norm1.bias", 1e-5)
        if ($null -ne $other) {
            $y = $g.MultiHeadAttention($q, $g.LayerNorm($other, "$p.norm2.weight", "$p.norm2.bias", 1e-5), 8, 384, 384, "$p.cross_attn", $true, $true, $null); $nf = 'norm3'
        } else { $y = $g.MultiHeadAttention($q, $q, 8, 384, 384, "$p.self_attn", $true, $true, $null); $nf = 'norm2' }
        $one = [uint[]]@(1, 1, 1, 384)
        $x = $g.Plus($x, $g.Times($y, $g.Weight("$p.gamma_1.scale", $one, 1)))
        $y = $g.Linear($g.LayerNorm($x, "$p.$nf.weight", "$p.$nf.bias", 1e-5), "$p.linear1.weight", "$p.linear1.bias", 384, 1536)
        $y = $g.Linear($g.Gelu($y), "$p.linear2.weight", "$p.linear2.bias", 1536, 384)
        $x = $g.Plus($x, $g.Times($y, $g.Weight("$p.gamma_2.scale", $one, 1)))
        return [DemucsModel]::Normalize($g, $x, "$p.norm_out", @(2, 3), $one)
    }

    # (re, im) turned by the twiddle angles, one way or the other
    static [DmlTensorRef[]] Turn([DemucsGraph] $g, [DmlTensorRef] $re, [DmlTensorRef] $im, [bool] $forward) {
        $tc = $g.Weight('twiddle.cos', @(1, 1, 64, 64), 1); $ts = $g.Weight('twiddle.sin', @(1, 1, 64, 64), 1)
        $rc = $g.Times($re, $tc); $is = $g.Times($im, $ts); $ic = $g.Times($im, $tc); $rs = $g.Times($re, $ts)
        if ($forward) { return [DmlTensorRef[]]@($g.Plus($rc, $is), $g.Minus($ic, $rs)) }
        return [DmlTensorRef[]]@($g.Minus($rc, $is), $g.Plus($ic, $rs))
    }

    # A 4096 point transform as a 64 x 64 grid: sample n = 64a + b, frequency k = c + 64d. Window, 64 point transform down
    # the columns, turn every cell by its twiddle, 64 point transform along the rows. 14 times fewer multiplies than one big table.
    static [DmlTensorRef] Forward([DemucsGraph] $g, [DmlTensorRef] $mix) {
        $x = $g.View($g.PadAxis($mix, 3, 1536, 1620, 2), @(1, 2, 339, 1024))
        $hops = [DmlTensorRef[]]::new(4); foreach ($j in 0..3) { $hops[$j] = $g.Cut($x, 2, $j, 336) }
        $x = $g.Times($g.View($g.Join($hops, 3), @(1, 672, 64, 64)), $g.Weight('stft.window', @(1, 1, 64, 64), 1))
        $z = [DemucsModel]::Turn($g, $g.MatMul($g.Weight('stft.cos', @(1, 1, 64, 64), 1), $x), $g.MatMul($g.Weight('stft.sin', @(1, 1, 64, 64), 1), $x), $true)
        $x = $g.MatMul($g.Join($z, 3), $g.Weight('stft.rows', @(1, 1, 128, 64), 1))
        return $g.View($g.Transpose($g.View($x, @(2, 336, 64, 64)), @(0, 3, 2, 1)), @(1, 4, 2048, 336))
    }

    static [DmlTensorRef] Backward([DemucsGraph] $g, [DmlTensorRef] $x) {
        $x = $g.View($g.Transpose($g.View($x, @(12, 64, 64, 336)), @(0, 3, 2, 1)), @(1, 4032, 64, 64))
        $x = $g.MatMul($g.Times($x, $g.Weight('istft.weight', @(1, 1, 64, 64), 1)), $g.Weight('istft.rows', @(1, 1, 64, 128), 1))
        $half = $g.Split($x, 2, 3)
        $z = [DemucsModel]::Turn($g, $half[0], $half[1], $false)
        $x = $g.MatMul($g.Weight('istft.columns', @(1, 1, 64, 128), 1), $g.Join($z, 2))
        $x = $g.View($g.Times($x, $g.Weight('istft.window', @(1, 1, 64, 64), 1)), @(1, 12, 336, 4096))
        $sum = $null
        foreach ($j in 0..3) {      # overlap-add: each frame's four quarters land on four neighbouring hops
            $part = $g.PadAxis($g.Cut($x, 3, 1024 * $j, 1024), 2, $j, 3 - $j, 0)
            $sum = if ($null -eq $sum) { $part } else { $g.Plus($sum, $part) }
        }
        return $g.Cut($g.View($sum, @(1, 1, 12, 347136)), 3, 1536, [DemucsModel]::Length)
    }

    # The model as a list of steps. Each names what it reads and what it leaves behind, so the steps can be joined into one graph
    # for speed or run one at a time to find a fault.
    static [object[]] Steps() {
        $list = [System.Collections.Generic.List[object]]::new()
        $list.Add(@('stft', @('mix'), @('spectrum')))
        $list.Add(@('level', @('spectrum'), @('f0', 'f_mean', 'f_dev')))
        $list.Add(@('level_t', @('mix'), @('t0', 't_mean', 't_dev')))
        foreach ($i in 0..3) { $list.Add(@("encoder.$i", @("f$i"), @("f$($i + 1)"))); $list.Add(@("tencoder.$i", @("t$i"), @("t$($i + 1)"))) }
        $list.Add(@('tokens', @('f4'), @('a0'))); $list.Add(@('tokens_t', @('t4'), @('b0')))
        foreach ($i in 0..4) {
            $cross = $i % 2; $n = $i + 1
            $list.Add(@("layers.$i", $(if ($cross) { @("a$i", "b$i") } else { @("a$i") }), @("a$n")))
            $list.Add(@("layers_t.$i", $(if ($cross) { @("b$i", "a$i") } else { @("b$i") }), @("b$n")))
        }
        $list.Add(@('image', @('a5'), @('g0'))); $list.Add(@('image_t', @('b5'), @('u0')))
        foreach ($i in 0..3) { $list.Add(@("decoder.$i", @("g$i", "f$(4 - $i)"), @("g$($i + 1)"))); $list.Add(@("tdecoder.$i", @("u$i", "t$(4 - $i)"), @("u$($i + 1)"))) }
        $list.Add(@('istft', @('g4', 'f_mean', 'f_dev'), @('w')))
        $list.Add(@('sum', @('w', 'u4', 't_mean', 't_dev'), @('stems')))
        return $list.ToArray()
    }

    # the same steps with each branch kept together, for cutting the model into a few graphs
    static [object[]] BranchSteps() {
        $all = @{}; foreach ($s in [DemucsModel]::Steps()) { $all[$s[0]] = $s }
        $names = @('stft', 'level') + @(0..3 | ForEach-Object { "encoder.$_" }) + @('tokens', 'level_t') + @(0..3 | ForEach-Object { "tencoder.$_" }) + @('tokens_t') +
            @(0..4 | ForEach-Object { "layers.$_"; "layers_t.$_" }) + @('image') + @(0..3 | ForEach-Object { "decoder.$_" }) + @('istft', 'image_t') + @(0..3 | ForEach-Object { "tdecoder.$_" }) + @('sum')
        return @(foreach ($n in $names) { , $all[$n] })
    }

    static [uint[]] SizeOf([string] $name) {
        $chan = 0, 48, 96, 192, 384; $bins = 2048, 512, 128, 32, 8; $long = 343980, 85995, 21499, 5375, 1344
        if ($name -eq 'mix' -or $name -eq 't0') { return @(1, 2, 1, 343980) }
        if ($name -match '_(mean|dev)$') { return @(1, 1, 1, 1) }
        if ($name -eq 'spectrum' -or $name -eq 'f0') { return @(1, 4, 2048, 336) }
        if ($name -eq 'w' -or $name -eq 'stems') { return @(1, 1, 12, 343980) }
        $i = [int]$name.Substring(1)
        switch ($name[0]) {
            'f' { return @(1, $chan[$i], $bins[$i], 336) }
            't' { return @(1, $chan[$i], 1, $long[$i]) }
            'a' { return @(1, 1, 2688, 384) }
            'b' { return @(1, 1, 1344, 384) }
            'g' { return @(1, $(if ($i -eq 4) { 24 } else { $chan[4 - $i] }), $bins[4 - $i], 336) }
            'u' { return @(1, $(if ($i -eq 4) { 12 } else { $chan[4 - $i] }), 1, $long[4 - $i]) }
        }
        throw "unknown tensor $name"
    }

    # writes one step into the graph, reading from and adding to the table of live tensors
    static [void] Build([DemucsGraph] $g, [object[]] $step, [System.Collections.Generic.Dictionary[string, DmlTensorRef]] $live) {
        $name = [string]$step[0]; $g.Label = $name; $reads = @($step[1]); $out = @($step[2]); $x = $live[$reads[0]]
        $kind, $num = $name.Split('.'); $i = [int]$num; $chan = 48, 96, 192, 384
        if ($kind -eq 'stft') { $y = [DemucsModel]::Forward($g, $x) }
        elseif ($kind -in 'level', 'level_t') {      # loudness of the whole chunk, taken out here and put back at the end
            $axes = if ($kind -eq 'level') { @(3, 2, 1) } else { @(3, 1) }
            [double]$n = 1; foreach ($v in $x.Spec.Sizes) { $n *= $v }
            $mean = [DemucsModel]::Mean2($g, $x, $axes); $c = $g.Minus($x, $mean)
            $dev = $g.Root([DemucsModel]::Mean2($g, $g.Times($c, $c), $axes), $n / ($n - 1), 0.0)
            $live[$out[1]] = $mean; $live[$out[2]] = $dev
            $y = $g.Over($c, $g.LinearScale($dev, 1.0, 1e-5))
        }
        elseif ($kind -eq 'encoder') {
            $y = [DemucsModel]::Encoder($g, $x, $name, $chan[$i], $true)
            if ($i -eq 0) { $y = $g.Plus($y, $g.Weight('freq_emb', @(1, 48, 512, 1), 1)) }
        }
        elseif ($kind -eq 'tencoder') { $y = [DemucsModel]::Encoder($g, $x, $name, $chan[$i], $false) }
        elseif ($kind -eq 'tokens') {
            $y = $g.View($g.Transpose($x, @(0, 3, 2, 1)), @(1, 1, 2688, 384))
            $y = $g.Plus($g.LayerNorm($y, 'crosstransformer.norm_in.weight', 'crosstransformer.norm_in.bias', 1e-5), $g.Weight('positions', @(1, 1, 2688, 384), 1))
        }
        elseif ($kind -eq 'tokens_t') {
            $y = $g.View($g.Transpose($x, @(0, 2, 3, 1)), @(1, 1, 1344, 384))
            $y = $g.Plus($g.LayerNorm($y, 'crosstransformer.norm_in_t.weight', 'crosstransformer.norm_in_t.bias', 1e-5), $g.Weight('positions_t', @(1, 1, 1344, 384), 1))
        }
        elseif ($kind -in 'layers', 'layers_t') {
            $other = if ($reads.Count -gt 1) { $live[$reads[1]] } else { $null }
            $y = [DemucsModel]::TransformerLayer($g, $x, $other, "crosstransformer.$name")
        }
        elseif ($kind -eq 'image') { $y = $g.Transpose($g.View($x, @(1, 336, 8, 384)), @(0, 3, 2, 1)) }
        elseif ($kind -eq 'image_t') { $y = $g.Transpose($x, @(0, 3, 1, 2)) }
        elseif ($kind -in 'decoder', 'tdecoder') {
            $size = [DemucsModel]::SizeOf($out[0])
            $y = [DemucsModel]::Decoder($g, $x, $live[$reads[1]], $name, $size[1], $size[3], ($kind -eq 'decoder'), ($i -eq 3))
        }
        elseif ($kind -eq 'istft') { $y = [DemucsModel]::Backward($g, $g.Plus($g.Times($x, $live['f_dev']), $live['f_mean'])) }
        elseif ($kind -eq 'sum') { $y = $g.Plus($x, $g.Plus($g.Times($g.View($live['u4'], @(1, 1, 12, 343980)), $live['t_dev']), $live['t_mean'])) }
        else { throw "unknown step $name" }
        $live[$out[0]] = $y
        foreach ($o in $out) {
            $a = $live[$o].Spec.Sizes -join ','; $b = [DemucsModel]::SizeOf($o) -join ','
            if ($a -ne $b) { throw "$name leaves $o as [$a], expected [$b]" }
        }
    }

    # joins the wanted steps into one graph
    static [DemucsGraph] Graph([D3D12Context] $ctx, [System.Collections.Generic.Dictionary[string, byte[]]] $data, [object[]] $steps, [string[]] $Keep) {
        $g = [DemucsGraph]::new($ctx, $data)
        $live = [System.Collections.Generic.Dictionary[string, DmlTensorRef]]::new([StringComparer]::Ordinal)
        foreach ($s in $steps) {
            foreach ($r in $s[1]) { if (-not $live.ContainsKey($r)) { $live[$r] = $g.Input($r, [DemucsModel]::SizeOf($r), 1) } }
            [DemucsModel]::Build($g, $s, $live)
        }
        foreach ($k in $Keep) { $g.Outputs.Add($live[$k]) }
        return $g
    }
}

# Several graphs run one after another. What one leaves behind, the next reads from the same place on the card, and all share one block
# of working memory, so cutting the model costs a few waits and no copying.
class DemucsChain {
    [D3D12Context] $Ctx
    [System.Collections.Generic.List[CompiledDmlGraph]] $Parts = [System.Collections.Generic.List[CompiledDmlGraph]]::new()
    [System.Collections.Generic.List[string]] $Names = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[int]] $Operators = [System.Collections.Generic.List[int]]::new()
    [System.Collections.Generic.List[ulong]] $Working = [System.Collections.Generic.List[ulong]]::new()
    [System.Collections.Generic.Dictionary[string, IntPtr]] $At = [System.Collections.Generic.Dictionary[string, IntPtr]]::new([StringComparer]::Ordinal)
    [hashtable] $Made = @{}           # tensor -> the part and output it comes from
    [string[]] $Results = @()         # what nothing in the chain reads, and what was asked to be kept
    [IntPtr] $Temporary = [IntPtr]::Zero

    # steps in order; ends: names of the steps after which a graph ends
    DemucsChain([D3D12Context] $context, [System.Collections.Generic.Dictionary[string, byte[]]] $data, [object[]] $steps, [string[]] $ends, [string[]] $Keep, [uint] $flags) {
        $this.Ctx = $context
        $groups = [System.Collections.Generic.List[object]]::new(); $now = [System.Collections.Generic.List[object]]::new()
        foreach ($s in $steps) { $now.Add($s); if ($s[0] -in $ends) { $groups.Add($now.ToArray()); $now.Clear() } }
        if ($now.Count) { $groups.Add($now.ToArray()) }
        $leaves = @($steps | ForEach-Object { $_[2] }); $reads = @($steps | ForEach-Object { $_[1] })
        foreach ($k in $Keep) { if ($k -cnotin $leaves) { throw "-Keep ${k}: these steps make $($leaves -join ', ')." } }
        $this.Results = @($leaves | Where-Object { $_ -cnotin $reads -or $_ -cin $Keep })
        [ulong]$most = 0
        for ($i = 0; $i -lt $groups.Count; $i++) {
            $mine = @($groups[$i] | ForEach-Object { $_[2] }); $later = @(for ($j = $i + 1; $j -lt $groups.Count; $j++) { $groups[$j] | ForEach-Object { $_[1] } })
            $leave = @($mine | Where-Object { $_ -cin $later -or $_ -cin $this.Results })
            $g = [DemucsModel]::Graph($context, $data, $groups[$i], $leave); $g.ExecutionFlags = $flags
            $c = $g.Compile($data); $this.Parts.Add($c); $this.Operators.Add($g.Nodes.Count); $this.Working.Add($c.TemporaryBytes)
            $this.Names.Add($(if ($groups[$i].Count -eq 1) { $groups[$i][0][0] } else { "$($groups[$i][0][0]) to $($groups[$i][-1][0])" }))
            for ($n = 0; $n -lt $c.Inputs.Length; $n++) {
                $name = $c.Inputs[$n].Name
                if ($c.Inputs[$n].OwnedByDml) { continue }
                if ($this.At.ContainsKey($name)) { $null = $context.Binder.ReleaseCom($c.InputBuffers[$n]); $c.InputBuffers[$n] = $this.At[$name] } else { $this.At[$name] = $c.InputBuffers[$n] }
            }
            for ($n = 0; $n -lt $leave.Count; $n++) { $this.At[$leave[$n]] = $c.OutputBuffers[$n]; $this.Made[$leave[$n]] = @($i, $n) }
            if ($c.TemporaryBuffer -ne [IntPtr]::Zero) { $null = $context.Binder.ReleaseCom($c.TemporaryBuffer); $c.TemporaryBuffer = [IntPtr]::Zero; $most = [Math]::Max($most, $c.TemporaryBytes) }
        }
        if ($most -gt 0) {
            $this.Temporary = $context.CreateDefaultVramBuffer($most)
            foreach ($c in $this.Parts) {
                if ($c.TemporaryBytes -eq 0) { continue }
                $b = $context.Arena.Alloc(24); [NativeArena]::WP($b, 0, $this.Temporary); [NativeArena]::W64($b, 8, 0); [NativeArena]::W64($b, 16, $most)
                $d = $context.Arena.Alloc(16); [NativeArena]::W32($d, 0, 1); [NativeArena]::WP($d, 8, $b)
                if ($context.Binder.IsCompiled) { [NativeInterop]::Call_V_PP([NativeBinder]::VtableSlot($c.BindingTable, 10), $c.BindingTable, $d) }
                else { $null = $context.Binder.CallCom($c.BindingTable, 10, [void], [Type[]]@([IntPtr]), [object[]]@($d)) }
            }
        }
    }

    [void] Run([hashtable] $given) {
        foreach ($k in $given.Keys) { if ($this.At.ContainsKey($k)) { $this.Ctx.UploadToVram($this.At[$k], 0, $given[$k]) } }
        foreach ($c in $this.Parts) { $c.Run($null) }
    }
    [byte[]] Read([string] $name) { $w = $this.Made[$name]; return $this.Parts[$w[0]].ReadOutput($w[1]) }
    [string[]] Describe() {
        return @(for ($i = 0; $i -lt $this.Parts.Count; $i++) { "{0,3}  {1,4} operators, {2,5:n0} MB of working memory  {3}" -f ($i + 1), $this.Operators[$i], ($this.Working[$i] / 1MB), $this.Names[$i] })
    }
    [void] Dispose() {
        $gone = [System.Collections.Generic.HashSet[IntPtr]]::new()
        foreach ($c in $this.Parts) {      # a buffer that two graphs share is let go once
            foreach ($list in $c.InputBuffers, $c.OutputBuffers) { for ($i = 0; $i -lt $list.Length; $i++) { if ($list[$i] -ne [IntPtr]::Zero -and -not $gone.Add($list[$i])) { $list[$i] = [IntPtr]::Zero } } }
            $c.Dispose()
        }
        if ($this.Temporary -ne [IntPtr]::Zero) { $null = $this.Ctx.Binder.ReleaseCom($this.Temporary) }
    }
}

# ==============================================================================
# 7. Weights and tables, as bytes ready for the card
# ==============================================================================

function Import-DemucsWeights([string] $path) {
    $out = @{}
    if ($path.EndsWith('.onnx')) { $w = Import-ExportedOnnxWeights $path; foreach ($k in $w.Keys) { $out[$k] = $w[$k].Data }; return $out }
    $f = [SafeTensorFile]::new($path)
    try {
        foreach ($k in $f.Tensors.Keys) {
            $t = $f.Tensors[$k]
            if ($t.DataType -eq 'F16') { $out[$k] = [DemucsLoops]::HalfToFloat($f.ReadRaw($t)) } else { $out[$k] = $f.ReadAsFloat32($k) }
        }
    } finally { $f.Dispose() }
    return $out
}

function ConvertTo-Bytes([float[]] $x) { $b = [byte[]]::new($x.Length * 4); [Buffer]::BlockCopy($x, 0, $b, 0, $b.Length); return , $b }
function ConvertTo-Floats([byte[]] $b) { $x = [float[]]::new([Math]::Floor($b.Length / 4)); [Buffer]::BlockCopy($b, 0, $x, 0, $x.Length * 4); return , $x }

function Get-DemucsData([hashtable] $w) {
    $need = 'encoder.0.conv.weight', 'tdecoder.3.conv_tr.bias', 'crosstransformer.layers.4.norm_out.weight', 'freq_emb.embedding.weight'
    foreach ($n in $need) { if (-not $w.ContainsKey($n)) { throw "These are not the htdemucs_6s weights: $n is missing." } }
    if ($w['decoder.3.conv_tr.bias'].Length -ne 24) { throw 'These are Demucs weights, but not for six stems.' }
    $d = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
    foreach ($k in $w.Keys) {
        if ($k -match '^(.*_attn)\.in_proj_(weight|bias)$') {      # PyTorch keeps query, key and value in one table
            $p = $Matches[1]; $kind = $Matches[2]; $len = 4 * $w[$k].Length / 3; $i = 0
            foreach ($q in 'q_proj', 'k_proj', 'v_proj') { $b = [byte[]]::new($len); [Buffer]::BlockCopy($w[$k], $i * $len, $b, 0, $len); $d["$p.$q.$kind"] = $b; $i++ }
        } else { $d[$k] = ConvertTo-Bytes $w[$k] }
    }
    $e = [DemucsLoops]::Transpose($w['freq_emb.embedding.weight'], 512, 48)
    for ($i = 0; $i -lt $e.Length; $i++) { $e[$i] = $e[$i] * 10 * 0.2 }
    $d['freq_emb'] = ConvertTo-Bytes $e

    # Fourier tables. The Hann window is split between the two directions so that they undo each other.
    $tau = 2 * [Math]::PI; $tab = @{}
    foreach ($n in 'stft.window', 'stft.cos', 'stft.sin', 'twiddle.cos', 'twiddle.sin', 'istft.window', 'istft.weight') { $tab[$n] = [float[]]::new(4096) }
    foreach ($n in 'stft.rows', 'istft.rows', 'istft.columns') { $tab[$n] = [float[]]::new(8192) }
    for ($a = 0; $a -lt 64; $a++) {
        for ($b = 0; $b -lt 64; $b++) {
            $i = 64 * $a + $b; $hann = 0.5 - 0.5 * [Math]::Cos($tau * $i / 4096); $ang = $tau * (($a * $b) % 64) / 64
            $tab['stft.window'][$i] = $hann / 64; $tab['istft.window'][$i] = $hann / 1.5 / 64; $tab['istft.weight'][$i] = 2
            $tab['stft.cos'][$i] = [Math]::Cos($ang); $tab['stft.sin'][$i] = - [Math]::Sin($ang)
            $tab['twiddle.cos'][$i] = [Math]::Cos($tau * $a * $b / 4096); $tab['twiddle.sin'][$i] = [Math]::Sin($tau * $a * $b / 4096)
            $tab['istft.columns'][$a * 128 + $b] = [Math]::Cos($ang); $tab['istft.columns'][$a * 128 + 64 + $b] = - [Math]::Sin($ang)
        }
        for ($j = 0; $j -lt 32; $j++) {
            $ang = $tau * (($a * $j) % 64) / 64; $u = [Math]::Cos($ang); $v = [Math]::Sin($ang)
            $t = $tab['stft.rows']; $t[$a * 64 + $j] = $u; $t[$a * 64 + 32 + $j] = - $v; $t[(64 + $a) * 64 + $j] = $v; $t[(64 + $a) * 64 + 32 + $j] = $u
            $t = $tab['istft.rows']; $t[$j * 128 + $a] = $u; $t[$j * 128 + 64 + $a] = $v; $t[(32 + $j) * 128 + $a] = - $v; $t[(32 + $j) * 128 + 64 + $a] = $u
        }
    }
    $tab['istft.weight'][0] = 1; $tab['istft.weight'][32] = 1      # half the spectrum is stored, so all but the constant term counts twice
    foreach ($n in $tab.Keys) { $d[$n] = ConvertTo-Bytes $tab[$n] }

    # sine positions: one table for time, one for time and frequency
    $pt = [float[]]::new(1344 * 384); $pf = [float[]]::new(2688 * 384)
    for ($i = 0; $i -lt 192; $i++) {
        $f = [Math]::Pow(10000, $i / 191)
        for ($q = 0; $q -lt 1344; $q++) { $a = $q / $f; $pt[$q * 384 + $i] = [Math]::Cos($a); $pt[$q * 384 + 192 + $i] = [Math]::Sin($a) }
    }
    for ($i = 0; $i -lt 96; $i++) {
        $f = [Math]::Exp(-2 * $i * [Math]::Log(10000) / 192)
        for ($q = 0; $q -lt 336; $q++) {
            $s = [Math]::Sin($q * $f); $c = [Math]::Cos($q * $f)
            for ($j = 0; $j -lt 8; $j++) {
                $o = ($q * 8 + $j) * 384 + 2 * $i
                $pf[$o] = $s; $pf[$o + 1] = $c; $pf[$o + 192] = [Math]::Sin($j * $f); $pf[$o + 193] = [Math]::Cos($j * $f)
            }
        }
    }
    $d['positions_t'] = ConvertTo-Bytes $pt; $d['positions'] = ConvertTo-Bytes $pf
    return $d
}

# ==============================================================================
# 8. Self test
# ==============================================================================

# Small versions of every operator, with answers worked out by plain loops.
function Get-OperatorTests {
    $r = [Random]::new(7)
    $new = { param([int] $n) $a = [float[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $a[$i] = $r.NextDouble() * 2 - 1 }; , $a }
    # one row, C channels, W long; answers from the definition of each operator
    $conv = {
        param($x, $w, $b, $cin, $cout, $wide, $k, $stride, $dil, $p0, $p1, $back)
        if ($back) {
            $n = ($wide - 1) * $stride + $k - $p0 - $p1; $y = [float[]]::new($cout * $n)
            for ($o = 0; $o -lt $cout; $o++) { for ($i = 0; $i -lt $n; $i++) { $y[$o * $n + $i] = $b[$o] } }
            for ($c = 0; $c -lt $cin; $c++) { for ($i = 0; $i -lt $wide; $i++) { for ($o = 0; $o -lt $cout; $o++) { for ($j = 0; $j -lt $k; $j++) {
                            $t = $i * $stride + $j - $p0; if ($t -ge 0 -and $t -lt $n) { $y[$o * $n + $t] += $x[$c * $wide + $i] * $w[($c * $cout + $o) * $k + $j] } } } } }
        } else {
            $n = [Math]::Floor(($wide + $p0 + $p1 - $dil * ($k - 1) - 1) / $stride) + 1; $y = [float[]]::new($cout * $n)
            for ($o = 0; $o -lt $cout; $o++) { for ($i = 0; $i -lt $n; $i++) { $s = [double]$b[$o]
                    for ($c = 0; $c -lt $cin; $c++) { for ($j = 0; $j -lt $k; $j++) { $t = $i * $stride + $j * $dil - $p0; if ($t -ge 0 -and $t -lt $wide) { $s += $x[$c * $wide + $t] * $w[($o * $cin + $c) * $k + $j] } } }
                    $y[$o * $n + $i] = $s } }
        }
        , $y
    }
    $tests = [System.Collections.Generic.List[object]]::new()
    $add = { param($name, $sizes, $x, $Weights, $want, $make) $tests.Add([pscustomobject]@{ Name = $name; Sizes = [uint[]]$sizes; X = $x; Weights = $Weights; Want = $want; Make = $make }) }

    $x = & $new 24; $w = & $new (4 * 3 * 3); $b = & $new 4
    & $add 'convolution, dilated' @(1, 3, 1, 8) $x @{ 'c.weight' = $w; 'c.bias' = $b } (& $conv $x $w $b 3 4 8 3 1 2 2 2 $false) { param($g, $t) $g.Convolve($t, 'c', 4, @(1, 3), @(1, 1), @(1, 2), @(0, 2, 0, 2), $false) }
    $x = & $new 27; $w = & $new (4 * 3 * 8); $b = & $new 4
    & $add 'convolution, stride 4, uneven padding' @(1, 3, 1, 9) $x @{ 'c.weight' = $w; 'c.bias' = $b } (& $conv $x $w $b 3 4 9 8 4 1 2 5 $false) { param($g, $t) $g.Convolve($t, 'c', 4, @(1, 8), @(1, 4), @(1, 1), @(0, 2, 0, 5), $false) }
    $x = & $new 15; $w = & $new (3 * 2 * 8); $b = & $new 2
    & $add 'transposed convolution' @(1, 3, 1, 5) $x @{ 'c.weight' = $w; 'c.bias' = $b } (& $conv $x $w $b 3 2 5 8 4 1 2 3 $true) { param($g, $t) $g.Convolve($t, 'c', 2, @(1, 8), @(1, 4), @(1, 1), @(0, 2, 0, 3), $true) }
    & $add 'transposed convolution, upright' @(1, 3, 5, 1) $x @{ 'c.weight' = $w; 'c.bias' = $b } (& $conv $x $w $b 3 2 5 8 4 1 2 3 $true) { param($g, $t) $g.Convolve($t, 'c', 2, @(8, 1), @(4, 1), @(1, 1), @(2, 0, 3, 0), $true) }

    $x = & $new 24; $w = & $new 20; $y = [float[]]::new(30)
    for ($m = 0; $m -lt 6; $m++) { for ($j = 0; $j -lt 5; $j++) { $s = 0.0; for ($k = 0; $k -lt 4; $k++) { $s += $x[$m * 4 + $k] * $w[$k * 5 + $j] }; $y[$m * 5 + $j] = $s } }
    & $add 'matrix multiply, one matrix on the right for all' @(1, 2, 3, 4) $x @{ m = $w } $y { param($g, $t) $g.MatMul($t, $g.Weight('m', @(1, 1, 4, 5), 1)) }
    $w = & $new 15; $y = [float[]]::new(40)
    for ($n = 0; $n -lt 2; $n++) { for ($i = 0; $i -lt 5; $i++) { for ($j = 0; $j -lt 4; $j++) { $s = 0.0; for ($k = 0; $k -lt 3; $k++) { $s += $w[$i * 3 + $k] * $x[$n * 12 + $k * 4 + $j] }; $y[$n * 20 + $i * 4 + $j] = $s } } }
    & $add 'matrix multiply, one matrix on the left for all' @(1, 2, 3, 4) $x @{ m = $w } $y { param($g, $t) $g.MatMul($g.Weight('m', @(1, 1, 5, 3), 1), $t) }

    $y = [float[]]::new(24); for ($i = 0; $i -lt 2; $i++) { for ($j = 0; $j -lt 3; $j++) { for ($k = 0; $k -lt 4; $k++) { $y[$k * 6 + $j * 2 + $i] = $x[$i * 12 + $j * 4 + $k] } } }
    & $add 'reordering axes' @(1, 2, 3, 4) $x @{} $y { param($g, $t) $g.Transpose($t, @(0, 3, 2, 1)) }
    $y = [float[]]::new(6); for ($i = 0; $i -lt 6; $i++) { $s = 0.0; for ($k = 0; $k -lt 4; $k++) { $s += $x[$i * 4 + $k] }; $y[$i] = $s / 4 }
    & $add 'average over an axis' @(1, 2, 3, 4) $x @{} $y { param($g, $t) $g.Mean($t, 3) }
    $y = [float[]]::new(24); for ($i = 0; $i -lt 6; $i++) { $s = 0.0; for ($k = 0; $k -lt 4; $k++) { $s += $x[$i * 4 + $k] }; for ($k = 0; $k -lt 4; $k++) { $v = $x[$i * 4 + $k]; $y[$i * 4 + $k] = ($v - $s / 4) / [Math]::Sqrt(2 * $v * $v + 1) } }
    & $add 'subtract, divide, square root, repeated sizes' @(1, 2, 3, 4) $x @{} $y { param($g, $t) $g.Over($g.Minus($t, $g.Mean($t, 3)), $g.Root($g.Times($t, $t), 2.0, 1.0)) }
    $y = [float[]]::new(20); for ($i = 0; $i -lt 2; $i++) { for ($k = -3; $k -lt 7; $k++) { $q = if ($k -lt 0) { - $k } elseif ($k -gt 3) { 6 - $k } else { $k }; $y[$i * 10 + $k + 3] = $x[$i * 4 + $q] } }
    & $add 'mirrored padding' @(1, 1, 2, 4) ([float[]]$x[0..7]) @{} $y { param($g, $t) $g.PadAxis($t, 3, 3, 3, 2) }
    $y = [float[]]::new(24); for ($i = 0; $i -lt 2; $i++) { for ($j = 0; $j -lt 3; $j++) { for ($k = 0; $k -lt 4; $k++) { $q = $j - 1; $y[($i * 3 + $j) * 4 + $k] = $x[($i * 3 + $j) * 4 + $k] + $(if ($q -ge 0) { $x[($i * 3 + $q + 1) * 4 + $k] } else { 0 }) } } }
    & $add 'cutting and zero padding' @(1, 2, 3, 4) $x @{} $y { param($g, $t) $g.Plus($t, $g.PadAxis($g.Cut($t, 2, 1, 2), 2, 1, 0, 0)) }
    $y = [float[]]::new(24); for ($i = 0; $i -lt 12; $i++) { $y[$i] = $x[12 + $i] / (1 + [Math]::Exp( - $x[$i])); $y[12 + $i] = $x[$i] }
    & $add 'splitting, joining and sigmoid' @(1, 2, 3, 4) $x @{} $y { param($g, $t) $h = $g.Split($t, 2, 1); $g.Join(@($g.Times($h[1], $g.Sigmoid($h[0])), $h[0]), 1) }
    # exact GELU at -2, -1, -0.5, 0, 0.5, 1, 2, 3
    & $add 'GELU' @(1, 1, 1, 8) ([float[]]@(-2, -1, -0.5, 0, 0.5, 1, 2, 3)) @{} ([float[]]@(-0.04550026, -0.15865525, -0.15426877, 0, 0.34573123, 0.84134475, 1.95449974, 2.99595031)) { param($g, $t) $g.Gelu($t) }
    $y = [float[]]::new(24); for ($i = 0; $i -lt 6; $i++) { $s = 0.0; for ($k = 0; $k -lt 4; $k++) { $s += [Math]::Exp($x[$i * 4 + $k]) }; for ($k = 0; $k -lt 4; $k++) { $y[$i * 4 + $k] = [Math]::Exp($x[$i * 4 + $k]) / $s } }
    & $add 'softmax' @(1, 2, 3, 4) $x @{} $y { param($g, $t) $g.SoftmaxLast($t) }
    $w = & $new 4; $b = & $new 4; $y = [float[]]::new(24)
    for ($i = 0; $i -lt 6; $i++) { $s = 0.0; $q = 0.0; for ($k = 0; $k -lt 4; $k++) { $s += $x[$i * 4 + $k] / 4 }; for ($k = 0; $k -lt 4; $k++) { $q += [Math]::Pow($x[$i * 4 + $k] - $s, 2) / 4 }; for ($k = 0; $k -lt 4; $k++) { $y[$i * 4 + $k] = ($x[$i * 4 + $k] - $s) / [Math]::Sqrt($q + 1e-5) * $w[$k] + $b[$k] } }
    & $add 'layer norm' @(1, 1, 6, 4) $x @{ 'n.weight' = $w; 'n.bias' = $b } $y { param($g, $t) $g.LayerNorm($t, 'n.weight', 'n.bias', 1e-5) }
    return $tests
}

function Get-Match([float[]] $right, [float[]] $a) { if ($right.Length -ne $a.Length) { return -999 }; return [DemucsLoops]::Match($right, $a) }
# a fixed scatter of 64 places in a tensor of n values
function Get-Places([int] $n) { if ($n -lt 64) { return 0..($n - 1) }; return 0..63 | ForEach-Object { [int](([long]$_ * 2654435761 + 12345) % $n) } }
function Get-Sample([byte[]] $b) { [float[]]$s = foreach ($i in (Get-Places ($b.Length / 4))) { [BitConverter]::ToSingle($b, 4 * $i) }; return , $s }

function Get-SavedAnswers {
    $b = [Convert]::FromBase64String($script:SavedAnswers); $at = 0; $d = @{}
    foreach ($s in [DemucsModel]::Steps()) { foreach ($o in $s[2]) {
            $n = 1; foreach ($v in [DemucsModel]::SizeOf($o)) { $n *= $v }; $n = [Math]::Min(64, $n)
            $x = [float[]]::new($n); [Buffer]::BlockCopy($b, $at, $x, 0, 4 * $n); $at += 4 * $n; $d[$o] = $x
        } }
    return $d
}

# the right answer for a tensor and the values to hold against it: all of them with -Reference, else the 64 saved in this file
function Read-Reference([string] $name) {
    $f = Join-Path $script:RefDir "$name.f32"
    if (-not (Test-Path -LiteralPath $f)) { throw "$f is missing. Make it with Write-DemucsReference.ps1." }
    return , [IO.File]::ReadAllBytes($f)
}
function Test-Tensor([string] $name, [byte[]] $got, $saved) {
    if ($script:RefDir) { return Get-Match (ConvertTo-Floats (Read-Reference $name)) (ConvertTo-Floats $got) }
    return Get-Match $saved[$name] (Get-Sample $got)
}

# Runs each small sum and says how many were wrong through $script:WrongSums.
function Test-Operators($gpu) {
    $script:WrongSums = 0
    foreach ($t in (Get-OperatorTests)) {
        try {
            $w = New-Inputs @{}; foreach ($k in $t.Weights.Keys) { $w[$k] = ConvertTo-Bytes $t.Weights[$k] }
            $g = [DemucsGraph]::new($gpu, $w); $g.ExecutionFlags = $script:Flags; $g.Label = $t.Name
            $g.Outputs.Add((& $t.Make $g ($g.Input('x', $t.Sizes, 1))))
            $c = $g.Compile($w)
            try { $c.Run((New-Inputs @{ x = (ConvertTo-Bytes $t.X) })); $got = ConvertTo-Floats $c.ReadOutput(0) } finally { $c.Dispose() }
            $db = if ($got.Length -ne $t.Want.Length) { -999 } else { Get-Match $t.Want $got }
            if ($db -ge 80) { "  ok      {0,4:n0} dB  {1}" -f $db, $t.Name } else { $script:WrongSums++; "  WRONG   {0,4:n0} dB  {1}" -f $db, $t.Name; "          expected $($t.Want[0..5] -join ' ')"; "          got      $($got[0..5] -join ' ')" }
        } catch { $script:WrongSums++; "  FAILED           $($t.Name): $($_.Exception.Message)" }
    }
}

function Invoke-DemucsSelfTest([string] $weightPath, [int] $adapter) {
    "Demucs.ps1 self test, PowerShell $($PSVersionTable.PSVersion), $([Environment]::OSVersion.VersionString)"
    $gpu = [D3D12Context]::new($adapter); $bad = 0
    try {
        "Graphics card $($gpu.AdapterInfo.Index): $($gpu.AdapterInfo.Name), $([Math]::Round($gpu.AdapterInfo.DedicatedVramBytes / 1MB)) MB of its own memory"
        foreach ($m in [Diagnostics.Process]::GetCurrentProcess().Modules) { if ($m.ModuleName -eq 'DirectML.dll') { "DirectML $($m.FileVersionInfo.ProductVersion) from $($m.FileName)" } }
        ''
        'Part 1 of 3: one small sum for every operator'
        Test-Operators $gpu; $bad += $script:WrongSums
        ''
        "Part 2 of 3: the model one step at a time, against $(if ($script:RefDir) { "every number in $script:RefDir" } else { 'saved answers' })"
        $data = Get-DemucsData (Import-DemucsWeights $weightPath)
        $mix = if ($script:RefDir) { Read-Reference 'mix' } else { ConvertTo-Bytes ([DemucsLoops]::TestMusic([DemucsModel]::Length)) }
        $right = Get-SavedAnswers; $state = @{ First = ''; Total = 0.0 }; $byStep = $null
        try {
            $byStep = Get-StemsOneByOne $gpu $data $mix {
                param($s, $have, $ms)
                $state.Total += $ms
                foreach ($o in $s[2]) {
                    $db = Test-Tensor $o $have[$o] $right
                    if ($db -lt 45 -and -not $state.First) { $state.First = $s[0] }
                    Write-Host ("  {0} {1,5:n0} dB {2,7:n0} ms  {3} -> {4}" -f $(if ($db -ge 45) { 'ok   ' } else { 'WRONG' }), $db, $ms, $s[0], $o)
                }
            }
        } catch { $bad++; "  FAILED: $($_.Exception.Message)" }
        if ($state.First) { $bad++; "  The first step that differs is $($state.First)." }
        ''
        $ends = Get-Ends 'none'; $sw = [Diagnostics.Stopwatch]::StartNew()
        "Part 3 of 3: the whole model in $(if ($ends.Count) { "graphs that end after $(if ($ends.Count -ge 35) { 'every step' } else { $ends -join ', ' })" } else { 'one graph' })"
        try {
            $c = [DemucsChain]::new($gpu, $data, [DemucsModel]::BranchSteps(), $ends, (Get-Kept), $script:Flags)
            try {
                "  ready on the card in {0:n1} s" -f $sw.Elapsed.TotalSeconds; $c.Describe()
                $r = Invoke-Repeats $gpu $c @{ mix = $mix } 5 @('stems'); $times = $r.Ms
                foreach ($o in $c.Results) { $db = Test-Tensor $o $c.Read($o) $right; "  {0} {1,5:n0} dB  {2}" -f $(if ($db -ge 45) { 'ok   ' } else { $bad++; 'WRONG' }), $db, $o }
                if ($r.Kinds['stems'].Count -gt 1) { $bad++; "  UNSTABLE: five runs gave $($r.Kinds['stems'].Count) different answers. $script:Unstable" } else { '        all five runs are the same to the last bit' }
                if ($byStep) { "        {0,5:n0} dB against the same model run step by step" -f (Get-Match (ConvertTo-Floats $byStep) (ConvertTo-Floats $c.Read('stems'))) }
            } finally { $c.Dispose() }
            "  7.8 s of music in {0} ms, {1:n0} times real time at best" -f (($times | ForEach-Object { '{0:n0}' -f $_ }) -join ', '), (7800 / ($times | Measure-Object -Minimum).Minimum)
        } catch { $bad++; "  FAILED: $($_.Exception.Message)" }
        ''
        if ($bad) { 'SELF TEST FOUND A PROBLEM. Send this whole text back.' } else { 'SELF TEST PASSED. The timing line above is the one to send back.' }
    } finally { $gpu.Dispose() }
}

# ---- joining a few steps, and finding what goes wrong when they are joined ----

$script:OpNames = @{ 1 = 'IDENTITY'; 4 = 'ADD'; 10 = 'DIVIDE'; 24 = 'MULTIPLY'; 29 = 'SQRT'; 30 = 'SUBTRACT'; 40 = 'LINEAR'; 47 = 'SIGMOID'; 48 = 'SOFTMAX'; 53 = 'CONVOLUTION'; 54 = 'GEMM'; 55 = 'REDUCE mean'; 60 = 'SLICE'; 63 = 'JOIN'; 64 = 'PADDING'; 81 = 'ERF'; 115 = 'MEAN_VARIANCE_NORMALIZATION1' }

function Write-CardLine($gpu) {
    "Graphics card $($gpu.AdapterInfo.Index): $($gpu.AdapterInfo.Name), driver kernels $(if ($script:Flags -band 2) { 'off' } else { 'on' })"
    foreach ($m in [Diagnostics.Process]::GetCurrentProcess().Modules) { if ($m.ModuleName -eq 'DirectML.dll') { "DirectML $($m.FileVersionInfo.ProductVersion) from $($m.FileName)" } }
}

# One step of the model the way it is known to be right: with slices, whatever is being tested. An answer key built with the operator under test
# would agree with it.
function New-RightGraph($gpu, $data, $step) {
    $was = [DemucsGraph]::UseSplit; [DemucsGraph]::UseSplit = $false
    try { $g = [DemucsModel]::Graph($gpu, $data, @(, $step), $step[2]); $g.ExecutionFlags = $script:Flags; return $g } finally { [DemucsGraph]::UseSplit = $was }
}
# The right values of what the chosen steps read and leave: from -Reference, or by running every step up to there by itself. Those are held
# against the answers saved in this file, so a wrong key stops the test and never passes it.
function Get-RightValues($gpu, $data, [object[]] $chosen, [string[]] $names) {
    $v = @{}
    if ($script:RefDir) { foreach ($n in $names) { $v[$n] = Read-Reference $n }; return $v }
    $mix = ConvertTo-Bytes ([DemucsLoops]::TestMusic([DemucsModel]::Length)); $v['mix'] = $mix; $have = @{ mix = $mix }
    $all = [DemucsModel]::Steps(); $saved = Get-SavedAnswers; $last = 0; $picked = @($chosen | ForEach-Object { $_[0] })
    for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i][0] -in $picked) { $last = $i } }
    for ($i = 0; $i -le $last; $i++) {
        $s = $all[$i]; $c = (New-RightGraph $gpu $data $s).Compile($data)
        try { $in = @{}; foreach ($r in $s[1]) { $in[$r] = $have[$r] }; $c.Run((New-Inputs $in)); for ($k = 0; $k -lt $s[2].Count; $k++) { $have[$s[2][$k]] = $c.ReadOutput($k) } } finally { $c.Dispose() }
        foreach ($o in $s[2]) { $db = Get-Match $saved[$o] (Get-Sample $have[$o]); if ($db -lt 45) { throw "$o, worked out one step at a time, is $([int]$db) dB from the answer saved in this file, so nothing can be judged by it. Run -SelfTest." } }
        foreach ($k in @($have.Keys)) {      # keep only what is still wanted
            $later = $false; for ($j = $i + 1; $j -le $last; $j++) { if ($k -cin $all[$j][1]) { $later = $true } }
            if (-not $later -and $k -cnotin $names) { $have.Remove($k) }
        }
    }
    return $have
}
function Get-ChosenSteps([string[]] $names) { return , @([DemucsModel]::BranchSteps() | Where-Object { $_[0] -in $names } | ForEach-Object { , $_ }) }
function Format-Verdict([double] $db) { return "{0} {1,5:n0} dB" -f $(if ($db -ge 45) { 'ok   ' } else { 'WRONG' }), $db }

$script:Unstable = 'The same work with the same numbers must give the same bits, so this is the card (clocks, voltage, memory or heat) and not the model. No other result from it can be trusted until this passes.'

# Runs a chain many times with nothing in between but the waits it always has. Each run's results are copied aside on the card and read only
# at the end, so that reading them back doesn't give the card a rest. Then the runs are sorted into those with the same bits.
function Invoke-Repeats($gpu, $chain, [hashtable] $given, [int] $times, [string[]] $watch) {
    $slots = [System.Collections.Generic.List[IntPtr]]::new(); $size = @{}; $from = @{}; [ulong]$all = 0
    foreach ($o in $watch) { $w = $chain.Made[$o]; $size[$o] = $chain.Parts[$w[0]].Outputs[$w[1]].Bytes; $from[$o] = $chain.At[$o]; $all += $size[$o] }
    if ($times * $all -gt 0.4 * $gpu.AdapterInfo.DedicatedVramBytes) { throw "$times runs would keep $([int]($times * $all / 1MB)) MB on the card. Ask for fewer, or for fewer results." }
    $ms = [System.Collections.Generic.List[double]]::new(); $kinds = @{}; foreach ($o in $watch) { $kinds[$o] = [System.Collections.Generic.List[object]]::new() }
    try {
        for ($t = 0; $t -lt $times; $t++) { foreach ($o in $watch) { $slots.Add($gpu.CreateDefaultVramBuffer($size[$o])) } }
        foreach ($k in $given.Keys) { if ($chain.At.ContainsKey($k)) { $gpu.UploadToVram($chain.At[$k], 0, $given[$k]) } }
        $sw = [Diagnostics.Stopwatch]::new(); $n = 0
        for ($t = 0; $t -lt $times; $t++) {
            $sw.Restart(); $chain.Run(@{}); $ms.Add($sw.Elapsed.TotalMilliseconds)
            $gpu.BeginBatch()
            foreach ($o in $watch) {
                $to = $slots[$n++]
                $gpu.TransitionBarrier($from[$o], 0x8, 0x800); $gpu.TransitionBarrier($to, 0x8, 0x400)
                $gpu.CopyBufferRegion($to, 0, $from[$o], 0, $size[$o])
                $gpu.TransitionBarrier($to, 0x400, 0x8); $gpu.TransitionBarrier($from[$o], 0x800, 0x8)
            }
            $gpu.FlushBatch()
        }
        $n = 0
        for ($t = 1; $t -le $times; $t++) {
            foreach ($o in $watch) {
                $b = $gpu.DownloadFromVram($slots[$n++], 0, $size[$o]); $known = $null
                foreach ($k in $kinds[$o]) { if ([DemucsLoops]::Same($k.Bytes, $b)) { $known = $k; break } }
                if ($known) { $known.Runs.Add($t) } else { $kinds[$o].Add([pscustomobject]@{ Bytes = $b; Runs = [System.Collections.Generic.List[int]]@($t) }) }
            }
        }
    } finally { foreach ($s in $slots) { $null = $gpu.Binder.ReleaseCom($s) } }
    return [pscustomobject]@{ Ms = $ms.ToArray(); Kinds = $kinds }
}

function Test-JoinedSteps([string[]] $names, [string] $weightPath, [int] $adapter) {
    $gpu = [D3D12Context]::new($adapter)
    try {
        Write-CardLine $gpu
        $data = Get-DemucsData (Import-DemucsWeights $weightPath); $steps = Get-ChosenSteps $names
        $all = @($steps | ForEach-Object { $_[1]; $_[2] } | Select-Object -Unique)
        $right = Get-RightValues $gpu $data $steps $all
        $c = [DemucsChain]::new($gpu, $data, $steps, (Get-Ends 'none'), (Get-Kept), $script:Flags)
        try {
            $c.Describe(); $times = if ($script:Times) { $script:Times } else { 2 }; $r = Invoke-Repeats $gpu $c $right $times $c.Results; $shaky = $false; $wrong = $false
            foreach ($o in $c.Results) {
                $want = ConvertTo-Floats $right[$o]
                foreach ($k in $r.Kinds[$o]) {
                    $db = Get-Match $want (ConvertTo-Floats $k.Bytes); if ($db -lt 45) { $wrong = $true }
                    "  $(Format-Verdict $db)  $o, $(if ($r.Kinds[$o].Count -eq 1) { "all $times runs the same to the last bit" } else { "run $($k.Runs -join ', ')" })"
                }
                if ($r.Kinds[$o].Count -gt 1) { $shaky = $true }
            }
            "  each run {0:n0} to {1:n0} ms, one straight after another" -f ($r.Ms | Measure-Object -Minimum).Minimum, ($r.Ms | Measure-Object -Maximum).Maximum
            if ($shaky) { "UNSTABLE. $script:Unstable" } elseif ($wrong) { 'WRONG, but the same every time, so it is worth looking for in the graph.' } else { 'RIGHT, and the same every time.' }
        } finally { $c.Dispose() }
    } finally { $gpu.Dispose() }
}

# The part of a graph that leads to one operator's result. Results named in $cut come from outside, so nothing before them is kept.
function New-PartGraph($g, [int] $out, [System.Collections.Generic.HashSet[int]] $cut) {
    $need = [System.Collections.Generic.SortedSet[int]]::new(); $todo = [System.Collections.Generic.Stack[int]]::new(); $null = $need.Add($out); $todo.Push($out)
    while ($todo.Count) { foreach ($r in $g.Nodes[$todo.Pop()].Inputs) { $p = $r.ProducerNodeIndex; if ($p -ge 0 -and -not $cut.Contains($p) -and $need.Add($p)) { $todo.Push($p) } } }
    $s = [DemucsGraph]::new($g.Ctx, $g.Data); $s.ExecutionFlags = $script:Flags; $place = @{}; $in = @{}
    foreach ($n in $need) {
        $old = $g.Nodes[$n]; $s.Label = $old.Label
        $refs = [DmlTensorRef[]]@(foreach ($r in $old.Inputs) {
                $q = [DmlTensorRef]::new(); $q.Spec = $r.Spec
                if ($r.ProducerNodeIndex -ge 0 -and $place.ContainsKey($r.ProducerNodeIndex)) { $q.ProducerNodeIndex = $place[$r.ProducerNodeIndex] }
                else {
                    $key = if ($r.ProducerNodeIndex -ge 0) { "n$($r.ProducerNodeIndex)" } else { $g.Inputs[$r.GraphInputIndex].Name }
                    if (-not $in.ContainsKey($key)) {
                        $d = [DmlInputDef]::new(); $d.Index = $s.Inputs.Count; $d.Name = $key
                        if ($r.ProducerNodeIndex -ge 0) { $d.Spec = $g.Nodes[$r.ProducerNodeIndex].Outputs[0] } else { $o = $g.Inputs[$r.GraphInputIndex]; $d.Spec = $o.Spec; $d.OwnedByDml = $o.OwnedByDml; $d.WeightKey = $o.WeightKey }
                        $in[$key] = $d.Index; $s.Inputs.Add($d)
                    }
                    $q.GraphInputIndex = $in[$key]
                }
                $q })
        $place[$n] = $s.AddNode($old.OpType, $old.OpDescPtr, $refs, $old.Outputs)[0].ProducerNodeIndex
    }
    $r = [DmlTensorRef]::new(); $r.Spec = $g.Nodes[$out].Outputs[0]; $r.ProducerNodeIndex = $place[$out]; $s.Outputs.Add($r)
    return [pscustomobject]@{ Graph = $s; Nodes = [int[]]@($need); Inputs = [string[]]@($s.Inputs | Where-Object { -not $_.OwnedByDml } | ForEach-Object Name) }
}
# runs such a part twice and stops everything if the two answers differ; $value gives the bytes of an input by name
function Invoke-Part($part, $Weights, [scriptblock] $value) {
    $c = $part.Graph.Compile($Weights)
    try {
        $in = @{}; foreach ($k in $part.Inputs) { $in[$k] = & $value $k }
        $c.Run((New-Inputs $in)); $b = $c.ReadOutput(0); $c.Run($null)
        if (-not [DemucsLoops]::Same($b, $c.ReadOutput(0))) { throw "UNSTABLE: a graph of $($part.Nodes.Count) operators gave two different answers in two runs. $script:Unstable" }
        return [pscustomobject]@{ Bytes = $b; Working = $c.TemporaryBytes }
    } finally { $c.Dispose() }
}
# made-up numbers for every input and weight of a part
function New-Noise($g, $part) {
    $w = New-Inputs @{}; $x = @{}
    foreach ($d in $part.Graph.Inputs) { $b = [DemucsLoops]::Noise([int]($d.Spec.Bytes / 4), [uint]($d.Index + 1), $(if ($d.OwnedByDml) { 0.1 } else { 1.0 })); if ($d.OwnedByDml) { $w[$d.WeightKey] = $b } else { $x[$d.Name] = $b } }
    return [pscustomobject]@{ Weights = $w; Inputs = $x }
}
# Runs a part with made-up numbers twice: joined, and one operator at a time, which gives the right answer.
function Test-WithNoise($g, $part, [int] $out) {
    $made = New-Noise $g $part; $have = $made.Inputs; $left = @{}
    foreach ($n in $part.Nodes) { foreach ($r in $g.Nodes[$n].Inputs) { if ($r.ProducerNodeIndex -ge 0) { $left["n$($r.ProducerNodeIndex)"] = $n } } }
    $joined = Invoke-Part $part $made.Weights { param($k) , $have[$k] }
    foreach ($n in $part.Nodes) {
        $others = [System.Collections.Generic.HashSet[int]]::new([int[]]@(0..($g.Nodes.Count - 1) | Where-Object { $_ -ne $n }))
        $have["n$n"] = (Invoke-Part (New-PartGraph $g $n $others) $made.Weights { param($k) , $have[$k] }).Bytes
        foreach ($k in @($left.Keys)) { if ($left[$k] -eq $n -and $k -ne "n$out") { $have.Remove($k); $left.Remove($k) } }
    }
    return [pscustomobject]@{ Db = (Get-Match (ConvertTo-Floats $have["n$out"]) (ConvertTo-Floats $joined.Bytes)); Working = $joined.Working }
}
function Show-Part($g, $part, [int] $out) {
    foreach ($n in $part.Nodes) {
        $o = $g.Nodes[$n]
        $from = foreach ($r in $o.Inputs) {
            $who = if ($r.ProducerNodeIndex -lt 0) { $d = $g.Inputs[$r.GraphInputIndex]; "$(if ($d.OwnedByDml) { 'weight ' })$($d.Name)" } elseif ($r.ProducerNodeIndex -in $part.Nodes) { "#$($r.ProducerNodeIndex)" } else { "outside n$($r.ProducerNodeIndex)" }
            "$who [$($r.Spec.Sizes -join ',')]$(if ($r.Spec.Strides) { " strides [$($r.Spec.Strides -join ',')]" })"
        }
        "  #{0,-4} {1,-12} {2}" -f $n, $script:OpNames[[int]$o.OpType], ($from -join '  +  ')
        "        {0,-12} -> [{1}], {2:n1} MB, in step {3}{4}" -f '', ($o.Outputs[0].Sizes -join ','), ($o.Outputs[0].Bytes / 1MB), $o.Label, $(if ($n -eq $out) { '   <- wrong' })
    }
}

function Find-JoinFault([string[]] $names, [string] $weightPath, [int] $adapter) {
    $gpu = [D3D12Context]::new($adapter); $none = [System.Collections.Generic.HashSet[int]]::new(); $dir = $null
    try {
        Write-CardLine $gpu
        $data = Get-DemucsData (Import-DemucsWeights $weightPath); $steps = Get-ChosenSteps $names; $name = $names -join ','
        $made = @($steps | ForEach-Object { $_[2] }); $read = @($steps | ForEach-Object { $_[1] }); $ends = @($made | Where-Object { $_ -cnotin $read })
        $outside = @($read | Where-Object { $_ -cnotin $made } | Select-Object -Unique)
        $right = Get-RightValues $gpu $data $steps @($outside + $ends)
        $g = [DemucsModel]::Graph($gpu, $data, $steps, $ends); $g.ExecutionFlags = $script:Flags; $count = $g.Nodes.Count

        "1. $name as one graph, $count operators"
        $c = [DemucsChain]::new($gpu, $data, $steps, @(), @(), $script:Flags); $bad = @(); $times = if ($script:Times) { $script:Times } else { 20 }
        try {
            "  {0:n0} MB of working memory" -f ($c.Working[0] / 1MB)
            $r = Invoke-Repeats $gpu $c $right $times $ends
            for ($i = 0; $i -lt $ends.Count; $i++) {
                $k = $r.Kinds[$ends[$i]]
                if ($k.Count -gt 1) { "  UNSTABLE: $($ends[$i]) came out $($k.Count) different ways in $times runs. $script:Unstable"; 'Stopped here.'; return }
                $db = Get-Match (ConvertTo-Floats $right[$ends[$i]]) (ConvertTo-Floats $k[0].Bytes); "  $(Format-Verdict $db)  $($ends[$i]), all $times runs the same to the last bit"; if ($db -lt 45) { $bad += $i }
            }
        } finally { $c.Dispose() }
        if (-not $bad.Count) { 'These steps are right when joined, so there is nothing to look for.'; return }

        [long]$disk = 0; foreach ($n in $g.Nodes) { $disk += $n.Outputs[0].Bytes }
        $dir = Join-Path ([IO.Path]::GetTempPath()) "demucs-findfault-$PID"; $null = [IO.Directory]::CreateDirectory($dir)
        "2. The right result of every operator, each run by itself ($([int]($disk / 1MB)) MB in $dir, removed at the end)"
        $value = { param($k) if ($k -cmatch '^n\d+$') { , [IO.File]::ReadAllBytes((Join-Path $dir $k)) } else { , $right[$k] } }
        for ($n = 0; $n -lt $count; $n++) {
            $others = [System.Collections.Generic.HashSet[int]]::new([int[]]@(0..($count - 1) | Where-Object { $_ -ne $n }))
            [IO.File]::WriteAllBytes((Join-Path $dir "n$n"), (Invoke-Part (New-PartGraph $g $n $others) $data $value).Bytes)
        }
        $sound = $true
        for ($i = 0; $i -lt $ends.Count; $i++) { $db = Get-Match (ConvertTo-Floats $right[$ends[$i]]) (ConvertTo-Floats (& $value "n$($g.Outputs[$i].ProducerNodeIndex)")); "  $(Format-Verdict $db)  $($ends[$i])"; if ($db -lt 45) { $sound = $false } }
        if (-not $sound) { 'An operator is wrong even by itself, so the joining is not what to look at. Run -SelfTest.'; return }

        $try = { param($o, $cut) $p = New-PartGraph $g $o $cut; $r = Invoke-Part $p $data $value; [pscustomobject]@{ Part = $p; Working = $r.Working; Db = (Get-Match (ConvertTo-Floats (& $value "n$o")) (ConvertTo-Floats $r.Bytes)) } }
        '3. The graph grown one operator at a time, until a result is wrong'
        $worst = -1; $label = $g.Nodes[$count - 1].Label      # the last step first: the shorter joins were right
        $order = @(0..($count - 1) | Where-Object { $g.Nodes[$_].Label -eq $label }) + @(0..($count - 1) | Where-Object { $g.Nodes[$_].Label -ne $label })
        foreach ($n in $order) { $t = & $try $n $none; if ($t.Db -lt 45) { $worst = $n; break } }
        if ($worst -lt 0) { 'Every operator is right when the graph ends there, so it goes wrong only as a whole. -Keep and -CutAfter are the ways round it.'; return }
        "  operator #{0}, {1}, in step {2}: {3:n0} dB, with {4} operators and {5:n0} MB of working memory" -f $worst, $script:OpNames[[int]$g.Nodes[$worst].OpType], $g.Nodes[$worst].Label, $t.Db, $t.Part.Nodes.Count, ($t.Working / 1MB)

        '4. Made smaller while it stays wrong'
        $cut = [System.Collections.Generic.HashSet[int]]::new(); $best = $t
        do {
            $before = $best.Part.Nodes.Count
            foreach ($n in @($best.Part.Nodes | Sort-Object -Descending)) {
                if ($n -eq $worst -or $n -notin $best.Part.Nodes) { continue }
                $more = [System.Collections.Generic.HashSet[int]]::new($cut); $null = $more.Add($n); $t = & $try $worst $more
                if ($t.Db -lt 45) { $cut = $more; $best = $t; "  {0,4} operators left, {1:n0} dB, {2:n0} MB of working memory" -f $t.Part.Nodes.Count, $t.Db, ($t.Working / 1MB) }
            }
        } while ($best.Part.Nodes.Count -lt $before)
        Show-Part $g $best.Part $worst

        '5. The same small graph with made-up numbers in place of the weights and the music'
        $z = Test-WithNoise $g $best.Part $worst
        "  $(Format-Verdict $z.Db)"
        $recipe = "${worst}:$(($cut | Where-Object { "n$_" -cin $best.Part.Inputs } | Sort-Object) -join ',')"
        if ($z.Db -lt 45) { 'It needs neither. This runs the same small graph on any machine:'; "  pwsh -ExecutionPolicy Bypass -File .\Demucs.ps1 -FindFault `"$name`" -Replay `"$recipe`"$(if ($script:Flags -band 2) { ' -NoDriverKernels' })" }
        else { "It is right with made-up numbers, so the fault needs the real ones. The small graph is $recipe." }
    } finally {
        $gpu.Dispose()
        if ($dir -and [IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir, $true) }
    }
}

function Invoke-Replay([string[]] $names, [string] $recipe, [int] $adapter) {
    if ($recipe -notmatch '^(\d+):([\d,]*)$') { throw '-Replay looks like 143:100,120.' }
    $out = [int]$Matches[1]; $cut = [System.Collections.Generic.HashSet[int]]::new([int[]]@($Matches[2].Split(',') | Where-Object { $_ }))
    $gpu = [D3D12Context]::new($adapter)
    try {
        Write-CardLine $gpu
        $steps = Get-ChosenSteps $names; $g = [DemucsModel]::Graph($gpu, (New-Inputs @{}), $steps, @()); $part = New-PartGraph $g $out $cut
        "$($part.Nodes.Count) operators, made-up numbers"; Show-Part $g $part $out
        $z = Test-WithNoise $g $part $out
        "  $(Format-Verdict $z.Db)  joined, against one operator at a time; {0:n0} MB of working memory" -f ($z.Working / 1MB)
    } finally { $gpu.Dispose() }
}

# 64 values from each step, from the same model run at 32 bits on a CPU
$script:SavedAnswers = @'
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
'@

# ==============================================================================
# 9. Running it
# ==============================================================================

# "a,b" and a,b are the same list; pwsh -File hands over the first
function Get-List([string[]] $x) { return , [string[]]@($x | Where-Object { $_ } | ForEach-Object { $_.Split(',') } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
# step names that fit a list of patterns, in the order they run
function Select-Steps([string[]] $patterns, [string] $switch) {
    $names = @([DemucsModel]::BranchSteps() | ForEach-Object { $_[0] })
    foreach ($p in $patterns) { if (-not ($names -like $p)) { throw "$switch ${p}: there is no such step. The steps are $($names -join ', ')." } }
    return , [string[]]@($names | Where-Object { $n = $_; @($patterns | Where-Object { $n -like $_ }).Count })
}
function Get-Ends([string] $default) {
    $x = Get-List $(if ($script:CutList) { $script:CutList } else { $default })
    if ($x -contains 'none') { return , [string[]]@() }
    return Select-Steps @($x | ForEach-Object { if ($_ -eq 'all') { '*' } else { $_ } }) '-CutAfter'
}
function Get-Kept { return Get-List $script:KeepList }

function New-Inputs([hashtable] $x) {
    $d = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
    foreach ($k in $x.Keys) { $d[$k] = $x[$k] }
    return $d
}
function Get-StemsOneByOne($ctx, $data, [byte[]] $mix, [scriptblock] $Each) {
    $have = @{ mix = $mix }
    foreach ($s in [DemucsModel]::Steps()) {
        $g = [DemucsModel]::Graph($ctx, $data, @(, $s), $s[2]); $g.ExecutionFlags = $script:Flags
        $c = $g.Compile($data)
        try {
            $in = @{}; foreach ($r in $s[1]) { $in[$r] = $have[$r] }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $c.Run((New-Inputs $in))
            $ms = $sw.Elapsed.TotalMilliseconds
            for ($i = 0; $i -lt $s[2].Count; $i++) { $have[$s[2][$i]] = $c.ReadOutput($i) }
        } finally { $c.Dispose() }
        if ($Each) { & $Each $s $have $ms }
    }
    return , $have['stems']
}

function Split-Song($ctx, $data, [string] $path, [string] $dir) {
    $names = 'drums', 'bass', 'other', 'vocals', 'guitar', 'piano'
    'Reading the song'
    $x = [SongFile]::Read($path); $count = [int]($x.Length / 2)
    $mean, $dev = [DemucsLoops]::Loudness($x)
    $size = [DemucsModel]::Length; $fade = 85995; $hop = $size - $fade
    $stems = @(foreach ($n in $names) { , [float[]]::new($x.Length) }); $weight = [float[]]::new($count)
    $ends = Get-Ends 'none'; $sw = [Diagnostics.Stopwatch]::StartNew()
    'Preparing the model on the card'
    $c = [DemucsChain]::new($ctx, $data, [DemucsModel]::BranchSteps(), $ends, (Get-Kept), $script:Flags)
    "Ready in {0:n1} s, as {1} graph{2}" -f $sw.Elapsed.TotalSeconds, $c.Parts.Count, $(if ($c.Parts.Count -gt 1) { 's' } else { '' })
    try {
        $in = [float[]]::new(2 * $size); $chunks = 0; $all = [Math]::Ceiling($count / $hop); $sw.Restart()
        for ($start = 0; $start -lt $count; $start += $hop) {
            $n = [Math]::Min($size, $count - $start)
            [DemucsLoops]::Load($x, $start, $n, $mean, $dev, $in, $size)
            $mix = ConvertTo-Bytes $in
            $c.Run(@{ mix = $mix }); $y = ConvertTo-Floats $c.Read('stems')
            $w = [DemucsLoops]::Window($size, $n, $fade, $start -eq 0, $start + $size -ge $count)
            [DemucsLoops]::Weigh($weight, $start, $w)
            for ($s = 0; $s -lt 6; $s++) { [DemucsLoops]::Add($y, 2 * $s * $size, $size, $w, $stems[$s], $start) }
            $chunks++
            Write-Progress 'Separating' "chunk $chunks of $all" -PercentComplete (100 * $chunks / $all)
        }
    } finally { $c.Dispose() }
    Write-Progress 'Separating' -Completed
    $took = $sw.Elapsed.TotalSeconds
    $null = [IO.Directory]::CreateDirectory($dir)
    for ($s = 0; $s -lt 6; $s++) {
        [DemucsLoops]::Finish($stems[$s], $weight, $mean, $dev)
        [SongFile]::WriteWav((Join-Path $dir "$($names[$s]).wav"), $stems[$s])
    }
    "Six stems are in $dir"
    "{0:n0} s of music in {1:n1} s, {2:n1} times real time" -f ($count / 44100), $took, ($count / 44100 / $took)
}

$script:Flags = [uint]$(if ($NoDriverKernels) { 2 } else { 0 }); $script:CutList = $CutAfter; [DemucsGraph]::UseSplit = $UseSplit; $script:Times = $Repeat; $script:KeepList = $Keep
if (-not ($Song -or $SelfTest -or $TestSteps -or $FindFault)) { return }
$full = { param($p) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p) }
if ($FindFault -and $UseSplit) { throw '-FindFault reads graphs whose operators have one result each, so it does not go with -UseSplit.' }
$script:RefDir = if ($Reference) { & $full $Reference } else { '' }
$log = Join-Path (Get-Location).ProviderPath $(if ($SelfTest) { 'demucs-selftest.txt' } elseif ($FindFault) { 'demucs-findfault.txt' } else { 'demucs-teststeps.txt' })
if ($Replay) {
    if (-not $FindFault) { throw '-Replay goes with the same -FindFault steps it was printed for.' }
    Invoke-Replay (Select-Steps (Get-List $FindFault) '-FindFault') $Replay $AdapterIndex *>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $log; return
}
if (-not $Weights) { throw 'Point -Weights at 5c90dfd2.safetensors.' }
$weightPath = & $full $Weights
if (-not (Test-Path -LiteralPath $weightPath)) { throw "Weights not found: $weightPath" }
if ($Song) {
    $songPath = & $full $Song
    if (-not (Test-Path -LiteralPath $songPath)) { throw "Song not found: $songPath" }
    $dir = if ($OutDir) { & $full $OutDir } else { Join-Path (Split-Path $songPath) ([IO.Path]::GetFileNameWithoutExtension($songPath) + ' stems') }
}
if ($SelfTest -or $TestSteps -or $FindFault) {
    & {
        if ($SelfTest) { Invoke-DemucsSelfTest $weightPath $AdapterIndex }
        if ($TestSteps) { Test-JoinedSteps (Select-Steps (Get-List $TestSteps) '-TestSteps') $weightPath $AdapterIndex }
        if ($FindFault) { Find-JoinFault (Select-Steps (Get-List $FindFault) '-FindFault') $weightPath $AdapterIndex }
    } *>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $log
    "Saved as $log"
    if (-not $Song) { return }
}
$gpu = [D3D12Context]::new($AdapterIndex)
try {
    "Graphics card $($gpu.AdapterInfo.Index): $($gpu.AdapterInfo.Name)"
    'Reading the weights'
    $table = Get-DemucsData (Import-DemucsWeights $weightPath)
    Split-Song $gpu $table $songPath $dir
} finally { $gpu.Dispose() }
