#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript). It only loads what PSC compiled (New-BonsaiHost.ps1), binds the C functions, and starts BonsaiHost.Main, which does everything else.
# Arguments: Passes, Threads, Positions, ByBlock (1: a line for every block with every layer's time), Keep (the files stay in files/bonsai/chip unless this is 0), Readers, Layers and Stretches. Prompts stand as token numbers in bonsai-tokens-<n>.txt and the reference's x in x-<layer>.f32, beside this file.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'; $M = [Runtime.InteropServices.Marshal]; $dir = $Phone.Directory; $progress = [IO.Path]::Combine($dir, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
$say = [Action[string]] { param([string]$text) $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
try {
    foreach ($name in [IO.File]::ReadAllLines([IO.Path]::Combine($dir, 'assemblies.txt'))) { [void][Reflection.Assembly]::LoadFrom([IO.Path]::Combine($dir, $name)) }
    $want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
    $bonsai = [IO.Path]::GetFullPath([IO.Path]::Combine($dir, '..', '..', 'bonsai')); $want.Tokens = @([IO.Directory]::GetFiles($dir, 'bonsai-tokens-*.txt') | Sort-Object) -join ','; $want.Expected = $dir; if ($want.Keep -eq '0') { $want.Remove('Keep') } else { $want.Keep = [IO.Path]::Combine($bonsai, 'chip') }; $want.Libraries = @('tokencall', 'layers', 'endcall' | ForEach-Object { [IO.Path]::GetFullPath([IO.Path]::Combine($dir, '..', 'dsp', "libbg_${_}_skel.so")) }) -join ','
    $kernel = [Runtime.InteropServices.NativeLibrary]::Load([IO.Path]::Combine($dir, 'libarena-calls.so')); $bind = { param($library, [string]$name, [Type]$gives, [Type[]]$takes) & $Phone.Abi.BindExport $library $name $gives $takes }
    $calls = @{ allocate = & $bind $Phone.Native 'rpcmem_alloc' ([IntPtr]) @([int], [uint32], [int]); number = & $bind $Phone.Native 'rpcmem_to_fd' ([int]) @([IntPtr]); socketpair = & $bind $kernel 'ask_socketpair' ([int]) @([int], [int], [int], [IntPtr]); dup3 = & $bind $kernel 'ask_dup3' ([int]) @([int], [int], [int])
        close = & $bind $kernel 'ask_close' ([int]) @([int]); sendmsg = & $bind $kernel 'ask_sendmsg' ([IntPtr]) @([int], [IntPtr], [int]); read = & $bind $kernel 'ask_read' ([IntPtr]) @([int], [IntPtr], [IntPtr]) }
    $search = [IO.Path]::GetFullPath([IO.Path]::Combine($dir, '..', 'dsp')) + ';/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp'
    [void][BonsaiHost]::Main($dir, [IO.Path]::Combine($bonsai, 'bonsai-2.5-27b-ptq1_0-from-gguf.safetensors'), $want, [HostCalls]::new($calls), $say, '/system/bin/linker64', [string[]]@([IO.Path]::Combine($dir, 'arena')), [string[]]@('ADSP_LIBRARY_PATH', $search, 'DSP_LIBRARY_PATH', $search, 'LD_LIBRARY_PATH', '/vendor/lib64'))
}
catch { $one = $_.Exception; while ($one.InnerException) { $one = $one.InnerException }; $say.Invoke("error=$(($one.Message + ' ' + $one.StackTrace + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))") }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
