#requires -Version 7.4
<#
.SYNOPSIS
Emits the arm64 program a child process of the app runs: it is handed the file numbers of buffers the app process allocated and filled, maps them in a FastRPC session of its
own, keeps them, has the chip digest each, and holds them until its standard input closes.

.DESCRIPTION
Experiment only. The program builder (New-Program, Add-Call, Build-Program and the rest) is taken, as the functions stand, from tools/Test-PhoneRoot.ps1 of branch
phone-root-test; PSC links the program. It prints what each call answered on its standard output. Run on the phone as: /system/bin/linker64 ring-child.
The file numbers come as one SCM_RIGHTS message on file 900, a socket. Nothing of a buffer is copied or written. After "mapped" it waits for a byte on its standard
input. Then, for each buffer, one call of the library of New-RingStreamLibrary.ps1 takes its four quarters as the four slots of that library's ring, and the four
digests are printed as lines "d=buffer quarter part hex".
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$PscPath, [int]$Buffers = 8, [int]$BufferMB = 256,
    # how many times it takes its buffers through the chip, each after a byte on its standard input
    [int]$Rounds = 1)
$ErrorActionPreference = 'Stop'; $repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $null = New-Item -ItemType Directory -Force -Path $Out
$env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path
. "$repo/src/hexagon/PowerML.Psc.ps1"; $null = Import-PowerMLPsc $repo; $enc = [PscNativeEncoding]
$donor = (git -C $repo show '0b020bcb:tools/Test-PhoneRoot.ps1') -join "`n"; if ($LASTEXITCODE) { throw 'Fetch branch phone-root-test first.' }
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
foreach ($name in 'remote_session_control', 'remote_handle64_open', 'remote_handle64_invoke', 'remote_handle64_close', 'rpcmem_alloc', 'rpcmem_to_fd', 'remote_mem_map') { Add-Call $p 'dlsym' 'library', "text:$name" $name; Add-Jump $p 'cbnz' $name "has $name" -Whole; & $say "stop=no $name"; Add-Jump $p 'b' '' 'out'; Add-Label $p "has $name" }
Add-Set $p 'unsigned' (3L -bor (1L -shl 32)); Add-Call $p '*remote_session_control' 2, '&unsigned', 8 'rc'; & $say 'unsigned_rc=%d' 'rc'
Add-Call $p '*remote_handle64_open' 'text:file:///libkokoro_generator_tail_skel.so?kokoro_generator_tail_skel_handle_invoke&_modver=1.0&_dom=cdsp', '&handle' 'rc'; & $say 'open_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
# register x10 = what a place holds, plus a number
$pointer = { param([string] $place, [long] $plus) Add-Load $p 10 $place; if ($plus) { Add-Load $p 9 $plus; $p.Words.Add($enc::A64AddRegister(10, 10, 9)) } }
# 32 or 64 bits of a number or of a place, to an address held in a place, plus a number
# (PSC's A64LoadStore has no 32-bit store, so 4 bytes go by memcpy)
$put = { param([string] $place, [long] $plus, $what, [int] $bits = 32)
    if ($bits -eq 64) { & $pointer $place $plus; Add-Load $p 9 $what; $p.Words.Add($enc::A64LoadStore('str64', 9, 10, 0)) }
    else { Add-Set $p 'four' $what; & $pointer $place $plus; $p.Words.Add($enc::A64LoadStore('str64', 10, 19, (Get-Place $p 'to'))); Add-Call $p 'memcpy' 'to', '&four', 4 } }
# the mailbox (mapped for the chip), and the call's three buffers and its list of them
foreach ($one in @('mail', 65536), @('cfg', 4096), @('in', 28672), @('out', 65536), @('list', 4096)) { Add-Call $p '*rpcmem_alloc' 25, 0, $one[1] $one[0]; Add-Jump $p 'cbz' $one[0] 'out' -Whole; Add-Call $p 'memset' $one[0], 0, $one[1] }
Add-Call $p '*rpcmem_to_fd' 'mail' 'fd'; Add-Call $p '*remote_mem_map' 3, 'fd', 0, 'mail', 65536, '&mail at' 'rc'; & $say 'mailbox_map_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
& $put 'cfg' 0 1; & $put 'cfg' 4 'mail at'; & $put 'cfg' 8 65536; & $put 'cfg' 12 'mail at'; & $put 'cfg' 16 65536
$k = 0; foreach ($one in @('cfg', 20), @('in', 26624), @('out', 65536)) { & $put 'list' (16 * $k) $one[0] 64; & $put 'list' (16 * $k + 8) ([long]$one[1]) 64; $k++ }
# the file numbers: msghdr at 0, its one iovec at 64, the byte it carries at 96, the control message at 128 (length, level, type, then the numbers from 144)
Add-Call $p '*rpcmem_alloc' 25, 0, 4096 'sock'; Add-Jump $p 'cbz' 'sock' 'out' -Whole; Add-Call $p 'memset' 'sock', 0, 4096
$address = { param([long] $plus) & $pointer 'sock' $plus; $p.Words.Add($enc::A64LoadStore('str64', 10, 19, (Get-Place $p 'where'))) }
& $address 64; & $put 'sock' 16 'where' 64; & $put 'sock' 24 1 64
& $address 96; & $put 'sock' 64 'where' 64; & $put 'sock' 72 1 64
& $address 128; & $put 'sock' 32 'where' 64; & $put 'sock' 40 ((16 + 4 * $Buffers + 7) -band -8) 64
Add-Call $p 'recvmsg' 900, 'sock', 0 'got'; & $say 'received=%d' 'got'
& $pointer 'sock' 136; $p.Words.Add($enc::A64LoadStore('ldr64', 9, 10, 0)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'kind'))); & $say 'control=0x%llx' 'kind'
foreach ($b in 0..($Buffers - 1)) {
    & $pointer 'sock' (144 + 4 * $b); $p.Words.Add($enc::A64LoadStore('ldr32', 9, 10, 0)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p "fd$b")))
    Add-Call $p 'mmap' 0, $size, 3, 1, "fd$b", 0 "p$b"
    Add-Call $p '*remote_mem_map' 3, "fd$b", 0, "p$b", $size, "&at$b" 'rc'; & $say "b=$b map_rc=%d" 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
}
& $say 'mapped'
foreach ($round in 1..$Rounds) {
Add-Set $p 'byte' 0; Add-Call $p 'read' 0, '&byte', 1 'got'
foreach ($b in 0..($Buffers - 1)) {
    Add-Call $p 'memset' 'mail', 0, 65536; & $put 'mail' 0 4
    & $put 'in' 0 4; & $put 'in' 4 96000000; foreach ($q in 0..3) { & $pointer "at$b" ([long]$q * ($size / 4)); $p.Words.Add($enc::A64LoadStore('str64', 10, 19, (Get-Place $p 'where'))); & $put 'in' (8 + 4 * $q) 'where' }; & $put 'in' 24 'mail at'; & $put 'in' 28 ($BufferMB / 4)
    Add-Call $p '*remote_handle64_invoke' 'handle', 0x03020100, 'list' 'rc'
    & $pointer 'mail' 132; $p.Words.Add($enc::A64LoadStore('ldr32', 9, 10, 0)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'state')))
    & $say "call b=$b rc=%d state=%d" 'rc', 'state'
    foreach ($q in 0..3) { foreach ($part in 0..7) {
        foreach ($w in 0..3) { & $pointer 'mail' (4096 + 256 * $q + 32 * $part + 8 * $w); $p.Words.Add($enc::A64LoadStore('ldr64', 9, 10, 0)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p "v$w"))) }
        & $say "d=$b $q $part %016llx %016llx %016llx %016llx" 'v0', 'v1', 'v2', 'v3'
    } }
}
& $say 'done'
}
# waits here, holding everything, until the parent closes its end (or dies)
Add-Call $p 'read' 0, '&byte', 1 'got'
Add-Call $p '*remote_handle64_close' 'handle' 'rc'; & $say 'close_rc=%d' 'rc'
Add-Label $p 'out'; Add-Call $p 'exit' 0
$bytes = Build-Program $p @('libc.so', 'libdl.so'); [IO.File]::WriteAllBytes("$Out/ring-child", $bytes)
"Child SHA256=$((Get-FileHash "$Out/ring-child").Hash) Bytes=$($bytes.Length)"
