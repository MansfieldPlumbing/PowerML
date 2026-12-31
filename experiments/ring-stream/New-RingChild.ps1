#requires -Version 7.4
<#
.SYNOPSIS
Emits the arm64 program a child process of the app runs: it opens its own FastRPC session, registers its own buffers as delayed handles and holds them until its standard input closes.

.DESCRIPTION
Experiment only. The program builder (New-Program, Add-Call, Build-Program and the rest) is taken, as the functions stand, from tools/Test-PhoneRoot.ps1 of branch
phone-root-test; PSC links the program. It prints what each call answered on its standard output. Run on the phone as: /system/bin/linker64 ring-child.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$PscPath, [int]$Buffers = 8, [int]$BufferMB = 256)
$ErrorActionPreference = 'Stop'; $repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $null = New-Item -ItemType Directory -Force -Path $Out
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
. "$repo/src/hexagon/PowerML.Psc.ps1"; $null = Import-PowerMLPsc $repo; $enc = [PscNativeEncoding]
$donor = (git -C $repo show 'ba4a1f4:tools/Test-PhoneRoot.ps1' 2>$null) -join "`n"
if (!$donor) { $donor = (git -C $repo show 'origin/phone-root-test:tools/Test-PhoneRoot.ps1') -join "`n" }
$tree = [Management.Automation.Language.Parser]::ParseInput($donor, [ref]$null, [ref]$null)
$names = 'New-Program', 'Get-Place', 'Add-Address', 'Add-Load', 'Add-Call', 'Add-Set', 'Add-Label', 'Add-Jump', 'Build-Program'
$found = @($tree.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $names -ccontains $n.Name }, $true))
if ($found.Count -ne $names.Count) { throw 'The program builder was not found.' }
foreach ($f in $found) { . ([scriptblock]::Create($f.Extent.Text)) }

$p = New-Program; Add-Address $p 19 $p.State; [int]$size = $BufferMB * 1MB
$say = { param([string] $text, [object[]] $more = @()) Add-Call $p 'dprintf' (@(1, "text:$text`n") + $more) }
Add-Call $p 'getpid' @() 'pid'; & $say 'pid=%d' 'pid'
Add-Call $p 'dlopen' 'text:libcdsprpc.so', 2 'library'; Add-Jump $p 'cbnz' 'library' 'loaded' -Whole; Add-Call $p 'dlerror' @() 'why'; & $say 'stop=%s' 'why'; Add-Jump $p 'b' '' 'out'
Add-Label $p 'loaded'
foreach ($name in 'remote_session_control', 'remote_handle64_open', 'remote_handle64_close', 'rpcmem_alloc', 'rpcmem_to_fd', 'fastrpc_mmap') { Add-Call $p 'dlsym' 'library', "text:$name" $name; Add-Jump $p 'cbnz' $name "has $name" -Whole; & $say "stop=no $name"; Add-Jump $p 'b' '' 'out'; Add-Label $p "has $name" }
Add-Set $p 'unsigned' (3L -bor (1L -shl 32)); Add-Call $p '*remote_session_control' 2, '&unsigned', 8 'rc'; & $say 'unsigned_rc=%d' 'rc'
Add-Call $p '*remote_handle64_open' 'text:file:///libkokoro_generator_tail_skel.so?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp', '&handle' 'rc'; & $say 'open_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
foreach ($k in 0..($Buffers - 1)) {
    Add-Call $p '*rpcmem_alloc' 25, 0, $size 'p'; Add-Jump $p 'cbnz' 'p' "got $k" -Whole; & $say "b=$k alloc=none"; Add-Jump $p 'b' '' 'held'; Add-Label $p "got $k"
    Add-Call $p '*rpcmem_to_fd' 'p' 'fd'; Add-Call $p 'memset' 'p', ($k + 1), $size
    Add-Call $p '*fastrpc_mmap' 3, 'fd', 'p', 0, $size, 3 'rc'; & $say "b=$k register_rc=%d" 'rc'; Add-Jump $p 'cbnz' 'rc' 'held'
}
Add-Label $p 'held'; & $say 'ready'
# waits here, holding everything, until the parent closes its end (or dies)
Add-Set $p 'byte' 0; Add-Call $p 'read' 0, '&byte', 1 'got'
Add-Call $p '*remote_handle64_close' 'handle' 'rc'; & $say 'close_rc=%d' 'rc'
Add-Label $p 'out'; Add-Call $p 'exit' 0
$bytes = Build-Program $p @('libc.so', 'libdl.so'); [IO.File]::WriteAllBytes("$Out/ring-child", $bytes)
"Child SHA256=$((Get-FileHash "$Out/ring-child").Hash) Bytes=$($bytes.Length)"
