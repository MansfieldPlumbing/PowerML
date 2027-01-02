# ggml's own functions, declared from PowerShell. Defines the type [Ggml].
# Letters: p pointer, i int, l 64-bit, f float, y byte, v nothing, I and G the two settings structs. The first letter is what comes back.
. $PSScriptRoot/paths.ps1
& {
    if ('Ggml' -as [type]) { return }
    $suffix = $IsWindows ? '.dll' : '.so'; $prefix = $IsWindows ? '' : 'lib'
    $base = Join-Path $GgmlFolder "${prefix}ggml-base$suffix"
    $baseLoaded = [Runtime.InteropServices.NativeLibrary]::Load($base); $cpu = Join-Path $GgmlFolder "${prefix}ggml-cpu$suffix"
    if (-not (Test-Path -LiteralPath $cpu)) {
        # The published downloads hold one ggml-cpu file for each kind of processor. Each says how well it suits this one; 0 means not at all.
        $best = 0; $cpu = $null
        foreach ($file in Get-ChildItem -LiteralPath $GgmlFolder -Filter "${prefix}ggml-cpu-*$suffix") {
            $handle = [Runtime.InteropServices.NativeLibrary]::Load($file.FullName); $ask = [IntPtr]::Zero; $score = 0
            if ([Runtime.InteropServices.NativeLibrary]::TryGetExport($handle, 'ggml_backend_score', [ref]$ask)) {
                $call = [Reflection.Emit.DynamicMethod]::new('Score', [int], [type[]]@(), $true); $il = $call.GetILGenerator(); $il.Emit([Reflection.Emit.OpCodes]::Ldc_I8, $ask.ToInt64()); $il.Emit([Reflection.Emit.OpCodes]::Conv_I)
                $il.EmitCalli([Reflection.Emit.OpCodes]::Calli, [Runtime.InteropServices.CallingConvention]::Cdecl, [int], [type[]]@()); $il.Emit([Reflection.Emit.OpCodes]::Ret); $score = $call.Invoke($null, @())
            }
            if ($score -gt $best) { $best = $score; $cpu = $file.FullName }
        }
        if (-not $cpu) { throw "No ggml-cpu library in $GgmlFolder suits this processor" }
    }
    $module = [Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly('Yue2.Ggml', 'Run').DefineDynamicModule('Ggml')
    $struct = {
        param($Name, $Fields)
        $type = $module.DefineType($Name, 'Public, SequentialLayout, Sealed', [ValueType])
        foreach ($field in $Fields) { $null = $type.DefineField($field[0], $field[1], 'Public') }
        $type.CreateType()
    }
    $kind = [Collections.Generic.Dictionary[char, type]]::new()
    $kind['p'] = [IntPtr]; $kind['i'] = [int]; $kind['l'] = [long]; $kind['f'] = [float]; $kind['y'] = [byte]; $kind['v'] = [void]
    $kind['I'] = & $struct 'GgmlInit' @(('Size', [long]), ('Buffer', [IntPtr]), ('NoAlloc', [byte]))
    $kind['G'] = & $struct 'GgufInit' @(('NoAlloc', [byte]), ('Context', [IntPtr]))
    $builder = $module.DefineType('Ggml', 'Public, Abstract, Sealed')
    # Each method loads its arguments and calls the library's function at its address.
    $declare = {
        param($Library, $Table)
        $handle = $Library -eq $base ? $baseLoaded : [Runtime.InteropServices.NativeLibrary]::Load($Library)
        foreach ($name in $Table.Keys) {
            [type[]]$types = $Table[$name].ToCharArray() | ForEach-Object { $kind[$_] }
            [type[]]$takes = @($types | Select-Object -Skip 1)
            $full = $name -like 'gguf*' ? $name : "ggml_$name"
            $il = $builder.DefineMethod($full, 'Public, Static', $types[0], $takes).GetILGenerator()
            for ($i = 0; $i -lt $takes.Count; $i++) { $il.Emit([Reflection.Emit.OpCodes]::Ldarg, [int16]$i) }
            $il.Emit([Reflection.Emit.OpCodes]::Ldc_I8, [Runtime.InteropServices.NativeLibrary]::GetExport($handle, $full).ToInt64()); $il.Emit([Reflection.Emit.OpCodes]::Conv_I)
            $il.EmitCalli([Reflection.Emit.OpCodes]::Calli, [Runtime.InteropServices.CallingConvention]::Cdecl, $types[0], $takes); $il.Emit([Reflection.Emit.OpCodes]::Ret)
        }
    }
    & $declare $base ([ordered]@{
        init = 'pI'; free = 'vp'; gguf_init_from_file = 'ppG'; get_tensor = 'ppp'; get_data = 'pp'; nelements = 'lp'; nrows = 'lp'; nbytes = 'lp'; used_mem = 'lp'
        new_tensor_1d = 'ppil'; new_tensor_2d = 'ppill'; new_tensor_4d = 'ppillll'
        mul_mat = 'pppp'; add = 'pppp'; sub = 'pppp'; mul = 'pppp'; div = 'pppp'; scale = 'pppf'; neg = 'ppp'; rms_norm = 'pppf'; silu = 'ppp'; sin = 'ppp'; sqr = 'ppp'; exp = 'ppp'; cast = 'pppi'
        reshape_2d = 'pppll'; reshape_3d = 'ppplll'; reshape_4d = 'pppllll'; permute = 'pppiiii'; transpose = 'ppp'; cont = 'ppp'; concat = 'ppppi'; get_rows = 'pppp'; cpy = 'pppp'
        view_1d = 'pppll'; view_2d = 'pppllll'; view_4d = 'pppllllllll'; tri = 'pppi'; fill = 'pppf'; soft_max = 'ppp'; soft_max_ext = 'ppppff'; rope_ext = 'pppppiiiffffff'
        conv_1d = 'ppppiii'; conv_transpose_1d = 'ppppiii'; new_graph_custom = 'pply'; build_forward_expand = 'vpp'
    })
    & $declare $cpu ([ordered]@{ graph_compute_with_ctx = 'ippi'; cpu_init = 'v' })
    $null = $builder.CreateType()
    ('Ggml' -as [type])::ggml_cpu_init()
}
