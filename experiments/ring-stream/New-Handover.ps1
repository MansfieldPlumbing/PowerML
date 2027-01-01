#requires -Version 7.4
<#
.SYNOPSIS
Emits what times a handover between arenas: two Hexagon V73 libraries and the arm64 program a child process of the app runs. Exact on the OnePlus 11 (README).

.DESCRIPTION
Experiment only. One buffer, the baton, is mapped by every arena's process. An arena in its turn reads the first bytes of it (64 rows of 5,120 numbers) into fast memory by DMA, makes every word
3 x + 65,537 (arena + 1), writes them back by DMA and tells the next arena. Whoever holds the turn is the only one that touches them, so the words at the end say whether a turn was lost, doubled or read too early.
Forms, word 3 of a call's input:
  0  a call a turn. The child's processor looks for its word and then calls; the wrapper takes all fast memory, the vector and the matrix unit, and gives them back.
  1  one call for all turns, each arena with 2 MiB of its own the whole time, held without the matrix unit's context; that one is asked for and given back each turn, and so is the vector unit.
  2  one call for all turns, and all 8 MiB taken for each turn and given back after it, on the chip, without the processor.
The input: word 0 the arena, 1 how many, 2 turns to take in this call, 3 the form, 4 the baton's address for the chip, 5 the bytes that move, 6 the longest wait in ticks of 19.2 MHz, 7 is 1 for the control: it looks at its
word without dropping its line first, which is what stopped the first phone run.
The baton: the numbers from 0; from 1,572,864 on 128 bytes an arena with its word in them, how many turns it has been given; from 1,573,376 on 128 an arena with how many turns it has had; from 2,097,152 on 128 bytes a turn, ticks:
0 the turn seen, 4 everything taken, 8 numbers in fast memory, 12 changed, 16 written back, 20 given back, 24 the arena.
THE ARENAS DO NOT SHARE CACHED LINES, though they run on one chip. A session's addresses reach the chip's caches with that session's stream number above them (Linux, drivers/misc/fastrpc.c, fastrpc_sid_offset), so one byte of the
baton has as many cached copies as there are arenas. They pass things as three processors without coherence would: the writer cleans its line to memory, the reader drops its own copy before every look (dcinva, as Kokoro's live
session looks at its mailbox). So that a dropped line never holds anything new, EVERY 128 BYTES HAVE ONE WRITER: an arena's word is written by the one before it alone (the first one also by the app, before any call) and only goes up.
The record: 0 and 8 first and last tick, 44 is 1 at the end, 176 how it ended: 1 well, 2 no turn came, 3 the turn's fast memory or matrix unit was not given, 4 the part to keep was not given; 180 the word as last seen, 184 looks.The program builder is Test-PhoneRoot.ps1's of branch phone-root-test, as in New-RingChild.ps1.
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [int]$BatonMB = 4)
$ErrorActionPreference = 'Stop'; $repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path; $null = New-Item -ItemType Directory -Force -Path $Out; $Out = (Resolve-Path -LiteralPath $Out).Path
$Base = (Resolve-Path -LiteralPath $Base).Path; $env:POWERML_PSC = (Resolve-Path -LiteralPath $PscPath).Path; $PowerML = $Base
. "$Base/Invoke-HexagonDevelopment.ps1"; . "$Base/src/jobs/PowerML.ResBlockRun.ps1"; . "$Base/src/jobs/PowerML.ResidentPayload.ps1"
. "$Base/yue2/phone-test/LowBit.Common.ps1"; . "$repo/src/hexagon/PowerML.DmaCopy.ps1"; . "$PSScriptRoot/RingStream.Faculty.ps1"; Import-HexagonExecution $Out
$baton = @{ Words = 1572864; Counts = 512; Turns = 2097152; Part = 2097152 }; $keep = @{ Part = 512; Unit = 768; Held = 272; Next = 276; Saw = 180; Looks = 184 }

# ---- The chip's side. r16 arena, r17 what fast memory is held by, r18 fast memory, r19 turns left, r20 input, r21 the baton, r22 the form, r23 the record, r24 how it ends, r25 turns this arena has had (a clock fills two registers, so r24 takes none), r26 the next arena's word, r27 this one's
$far = [Collections.Generic.List[hashtable]]::new()
$call = { param([string]$to) $l = @{Op='lo';x=14;i=0}; $h = @{Op='hi';x=14;i=0}; $pc = @{Op='add-pc';d=15;i=0}; $j.Add($pc); $j.Add($l); $j.Add($h); $j.Add(@{Op='add';d=14;s=14;t=15}); $far.Add(@{Pc=$pc;Low=$l;High=$h;To=$to}); & $op @{Op='callr';s=14} }
$move = { param([int]$d, [int]$s) & $op @{Op='addi';d=$d;s=$s;i=0} }; $plus = { param([int]$d, [int]$s, [int]$t) & $op @{Op='add';d=$d;s=$s;t=$t} }; $import = { param([string]$n) & $op @{Op='got-call';Import=$n;d=14} }
$now = { param([int]$o) & $op @{Op='hwticks';d=0}; & $write 23 (128 + $o) 0 }      # a turn's ticks wait in the record until the turn is given on
$clean = { param([int]$r) & $op @{Op='syncht'}; & $op @{Op='dccleana';s=$r}; & $op @{Op='syncht'} }
& $label 'connected_job'; & $enter 0; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
# the wrapper's question for fast memory stands in its frame, 128 bytes up; what it holds comes back to it in r17, which $enter put at byte 4
& $op @{Op='addi';d=0;s=29;i=184}; & $write 23 256 0; & $op @{Op='addi';d=0;s=29;i=4}; & $write 23 260 0
& $read 16 20 0; & $read 19 20 8; & $read 22 20 12; & $read 21 20 16
& $place 1 21 $baton.Words; & $op @{Op='asl-i';d=27;s=16;i=7}; & $plus 27 27 1
& $op @{Op='addi';d=2;s=16;i=1}; & $read 3 20 4; & $op @{Op='eq';d=0;s=2;t=3}; & $op @{Op='jump-p';u=0;Label='is_last'}; & $jump 'not_last'; & $label 'is_last'; & $op @{Op='imm';d=2;i=0}; & $label 'not_last'
& $op @{Op='asl-i';d=26;s=2;i=7}; & $plus 26 26 1
# what the next one's word becomes, beyond this arena's count before the turn: 1, or 2 from the last arena to the first, whose first turn the app gave
& $op @{Op='imm';d=3;i=1}; & $when 2 0 'to_first'; & $jump 'to_next'; & $label 'to_first'; & $op @{Op='imm';d=3;i=2}; & $label 'to_next'; & $write 23 $keep.Next 3
& $op @{Op='addi';d=1;s=27;i=$baton.Counts}; & $op @{Op='dcinva';s=1}; & $op @{Op='syncht'}; & $read 25 27 $baton.Counts
& $when 22 0 'round'; & $move 0 17; & $import 'compute_resource_hmx_unlock'; & $import 'qurt_hvx_unlock'; & $call 'let_go'; & $when 22 2 'round'
# the part this arena keeps, asked for without the matrix unit, and the matrix unit alone for the turns
foreach ($at in $keep.Part, $keep.Unit) { & $op @{Op='addi';d=0;s=23;i=$at}; & $import 'compute_resource_attr_init' }
& $op @{Op='addi';d=0;s=23;i=$keep.Part}; & $imm 1 $baton.Part; & $op @{Op='imm';d=2;i=0}; & $op @{Op='imm';d=3;i=0}; & $import 'compute_resource_attr_set_vtcm_param_v2'
& $op @{Op='addi';d=0;s=23;i=$keep.Unit}; & $op @{Op='imm';d=1;i=1}; & $import 'compute_resource_attr_set_hmx_param'
& $op @{Op='addi';d=0;s=23;i=$keep.Part}; & $imm 1 2000000; & $import 'compute_resource_acquire'; & $write 23 $keep.Held 0; & $move 1 0; & $when 1 0 'no_part'
& $op @{Op='addi';d=0;s=23;i=$keep.Part}; & $op @{Op='addi';d=1;s=23;i=264}; & $op @{Op='addi';d=2;s=23;i=268}; & $import 'compute_resource_attr_get_vtcm_ptr_v2'; & $read 18 23 264; & $when 18 0 'no_part'
& $label 'round'
# waits until it has been given more turns than it has had. Nobody but the arena before writes this line, so dropping this arena's copy of it loses nothing
& $op @{Op='hwticks';d=8}; & $read 5 20 28; & $op @{Op='imm';d=6;i=0}
& $label 'look'; & $when 5 1 'plain'; & $op @{Op='dcinva';s=27}; & $op @{Op='syncht'}; & $label 'plain'; & $read 1 27 0; & $op @{Op='addi';d=6;s=6;i=1}
& $op @{Op='gtu';d=0;s=1;t=25}; & $op @{Op='jump-p';u=0;Label='seen'}; & $op @{Op='hwticks';d=2}; & $op @{Op='sub';d=2;s=2;t=8}; & $read 3 20 24; & $op @{Op='gtu';d=0;s=2;t=3}; & $op @{Op='jump-p';u=0;Label='no_turn'}; & $op @{Op='pause';i=8}; & $jump 'look'
& $label 'seen'; & $now 0
& $when 22 0 'taken'; & $call 'take'; & $move 1 0; & $when 1 0 'no_room'
& $label 'taken'; & $now 4
& $place 0 23 2048; & $move 1 21; & $move 2 18; & $read 3 20 20; & $call 'dma_copy'; & $now 8
& $move 0 18; & $read 1 20 20; & $op @{Op='lsr-i';d=1;s=1;i=7}; & $imm 2 65537; & $op @{Op='addi';d=3;s=16;i=1}; & $op @{Op='mpyi';d=2;s=2;t=3}; & $op @{Op='imm';d=3;i=1}; & $call 'body_change'; & $op @{Op='syncht'}; & $now 12
& $place 0 23 2048; & $move 1 18; & $move 2 21; & $read 3 20 20; & $call 'dma_copy'; & $now 16
& $when 22 0 'given'; & $call 'give'; & $label 'given'; & $now 20
& $read 1 23 $keep.Next; & $plus 1 1 25; & $write 26 0 1; & $clean 26
# the turn is the next one's. What is left to write is this arena's own: the turn's ticks at 128 (arenas x turns it has had + arena), and its count
& $read 3 20 4; & $op @{Op='mpyi';d=3;s=3;t=25}; & $plus 3 3 16; & $op @{Op='asl-i';d=3;s=3;i=7}; & $plus 3 3 21; & $place 3 3 $baton.Turns
foreach ($o in 0, 4, 8, 12, 16, 20) { & $read 0 23 (128 + $o); & $write 3 $o 0 }; & $write 3 24 16; & $clean 3
& $op @{Op='addi';d=25;s=25;i=1}; & $write 27 $baton.Counts 25; & $op @{Op='addi';d=3;s=27;i=$baton.Counts}; & $clean 3
& $op @{Op='addi';d=19;s=19;i=-1}; & $when 19 0 'well'; & $jump 'round'
& $label 'well'; & $op @{Op='imm';d=24;i=1}; & $jump 'back'
& $label 'no_turn'; & $write 23 $keep.Saw 1; & $write 23 $keep.Looks 6; & $op @{Op='imm';d=24;i=2}; & $jump 'back'
& $label 'no_room'; & $op @{Op='imm';d=24;i=3}; & $jump 'back'; & $label 'no_part'; & $op @{Op='imm';d=24;i=4}
# the wrapper gives back what it took, so it has to be held again. What this arena kept goes first
& $label 'back'; & $when 22 0 'over'; & $when 22 2 'whole'; & $read 0 23 $keep.Held; & $op @{Op='imm';d=1;i=0}; & $op @{Op='eq';d=0;s=0;t=1}; & $op @{Op='jump-p';u=0;Label='whole'}; & $import 'compute_resource_release'; & $label 'whole'; & $call 'take_all'
& $label 'over'; & $write 23 176 24; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $write 23 44 0; & $leave

# let_go gives back what r17 holds and tells the wrapper's frame. take asks for a turn's: everything, or beside a kept part the matrix unit alone. r0 is 1 if it was given
& $label 'give'; & $op @{Op='allocframe';Bytes=8}; & $move 0 17; & $import 'compute_resource_hmx_unlock'; & $import 'qurt_hvx_unlock'; & $call 'let_go'; & $op @{Op='dealloc-return'}
& $label 'let_go'; & $op @{Op='allocframe';Bytes=8}; & $move 0 17; & $import 'compute_resource_release'; & $op @{Op='imm';d=17;i=0}; & $read 1 23 260; & $write 1 0 17; & $op @{Op='dealloc-return'}
& $label 'take'; & $when 22 2 'take_all'; & $op @{Op='allocframe';Bytes=8}; & $op @{Op='addi';d=0;s=23;i=$keep.Unit}; & $imm 1 2000000; & $import 'compute_resource_acquire'; & $move 17 0; & $when 17 0 'took_none'; & $jump 'units'
& $label 'take_all'; & $op @{Op='allocframe';Bytes=8}; & $read 0 23 256; & $imm 1 2000000; & $import 'compute_resource_acquire'; & $move 17 0; & $when 17 0 'took_none'; & $read 1 23 260; & $write 1 0 17
& $read 0 23 256; & $op @{Op='addi';d=1;s=23;i=264}; & $op @{Op='addi';d=2;s=23;i=268}; & $import 'compute_resource_attr_get_vtcm_ptr_v2'; & $read 18 23 264; & $when 18 0 'took_none'
& $label 'units'; & $op @{Op='imm';d=0;i=1}; & $import 'qurt_hvx_lock'; & $move 0 17; & $import 'compute_resource_hmx_lock'; & $op @{Op='imm';d=0;i=1}; & $op @{Op='dealloc-return'}
& $label 'took_none'; & $op @{Op='imm';d=0;i=0}; & $op @{Op='dealloc-return'}
& $label 'dma_copy'; foreach ($part in @(New-PowerMLDmaCopySteps)) { & $op $part }

$change = { $k = [StepList]::new('change'); $k.R2('vsplat', 2, 2); $k.Loop(0, 1, 'vector'); $k.Load('vload', 0, 0, 0); $k.R3('vasl-w', 1, 0, 3); $k.R3('vadd-w', 0, 0, 1); $k.R3('vadd-w', 0, 0, 2); $k.Store('vstore', 0, 0, 0); $k.I('addi', 0, 0, 128); $k.Op('endloop0'); $k.Op('return'); , $k.Steps.ToArray() }
$kernel = @([HexagonStep]::FromTables($script:Hexagon, [object[]]@(, @{Op='label';Name='body_change'}))) + @([HexagonPackets]::Group($script:Hexagon, [HexagonStep]::FromTables($script:Hexagon, [object[]](& $change)), [HexagonPacketOptions]::Create(4, 15, $true)))
foreach ($one in @('hand', 8388608L), @('handpart', 2097152L)) {
    $layout = [ordered]@{ Tiles = 1; InputBytes = 4096; WeightBytes = 4096; ParameterBytes = 4096; OutputBytes = 8192L; VtcmBytes = $one[1]; PcmOffset = 0; Samples = 4096; ResidentPayloads = $true }
    foreach ($f in $far) { $f.Low.i = 0; $f.High.i = 0 }; [Collections.Generic.List[hashtable]]$list = [hashtable[]](Get-LowBitFront $j.ToArray() $layout)
    if ($one[1] -lt 4194304) { $pages = 0; for ($i = 0; $i -lt $list.Count; $i++) { if ($list[$i].Op -eq 'hi' -and $list[$i].x -eq 2 -and $list[$i].i -eq 0x40) { $list[$i] = @{ Op = 'hi'; x = 2; i = 0 }; $pages++ } }; if ($pages -ne 1) { throw "The size of fast memory's pages stands $pages times." } }
    $put = { $all = [Collections.Generic.List[HexagonStep]]::new(); $all.AddRange([HexagonStep]::FromTables($script:Hexagon, [object[]]$list.ToArray())); $all.AddRange([HexagonStep[]]$kernel); , $all.ToArray() }
    [int]$n = 0; foreach ($f in $far) { $list.Insert($list.IndexOf($f.Pc), @{Op='label';Name="asks_$n"}); $n++ }; $code = [HexagonLayout]::Create($script:Hexagon, (& $put))
    [int]$n = 0; foreach ($f in $far) { [long]$d = ($code.Labels[$f.To] - $code.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i = $d -band 65535; $f.High.i = $d -shr 16; $n++ }
    $made = [HexagonLibrary]::Create($script:Hexagon, [HexagonTarget]::V73(), "libbg_$($one[0])_skel.so", "bg_$($one[0])_skel_handle_invoke", (& $put)); [IO.File]::WriteAllBytes("$Out/libbg_$($one[0])_skel.so", $made.Bytes)
    "$($one[0]) Library SHA256=$((Get-FileHash "$Out/libbg_$($one[0])_skel.so").Hash) Bytes=$($made.Bytes.Length) VtcmBytes=$($one[1]) PscSHA256=$($script:Psc.SHA256) Imports=$($made.Layout.Imports -join ',')"
}

# ---- The processor's side: one arena. Run as /system/bin/linker64 hand-child, the baton's file number on file 900 as New-RingChild.ps1 has it, and in its environment ARENA_LIBRARY, ARENA (0 on), ARENAS, TURNS, FORM, BYTES, PLAIN (1: the control), TICKS (the longest wait).
. "$repo/src/hexagon/PowerML.Psc.ps1"; $null = Import-PowerMLPsc $repo; $enc = [PscNativeEncoding]
$donor = (git -C $repo show '0b020bcb:tools/Test-PhoneRoot.ps1') -join "`n"; if ($LASTEXITCODE) { throw 'Fetch branch phone-root-test first.' }
$tree = [Management.Automation.Language.Parser]::ParseInput($donor, [ref]$null, [ref]$null); $names = 'New-Program', 'Get-Place', 'Add-Address', 'Add-Load', 'Add-Call', 'Add-Set', 'Add-Fetch', 'Add-Label', 'Add-Jump', 'Build-Program'
$found = @($tree.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $names -ccontains $n.Name }, $true)); if ($found.Count -ne $names.Count) { throw 'The program builder was not found.' }; foreach ($f in $found) { . ([scriptblock]::Create($f.Extent.Text)) }
$p = New-Program; Add-Address $p 19 $p.State; $size = $BatonMB * 1MB
$say = { param([string]$text_, [object[]]$more = @()) Add-Call $p 'dprintf' (@(1, "text:$text_`n") + $more) }
# a place becomes another place plus a number or a place; 32 or 64 bits to an address in a place, plus a number
$sum = { param([string]$to, $one, $two) Add-Load $p 9 $one; Add-Load $p 10 $two; $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p $to))) }
$put_ = { param([string]$place_, [long]$more, $what, [int]$bits = 32) & $sum 'to' $place_ $more; Add-Set $p 'put' $what; Add-Call $p 'memcpy' 'to', '&put', ($bits / 8) }
Add-Call $p 'getpid' @() 'pid'; & $say 'pid=%d' 'pid'
foreach ($name in 'ARENA', 'ARENAS', 'TURNS', 'FORM', 'BYTES', 'PLAIN', 'TICKS') { Add-Call $p 'getenv' "text:$name" 'said'; Add-Jump $p 'cbz' 'said' 'out' -Whole; Add-Call $p 'atoi' 'said' $name }; Add-Call $p 'getenv' 'text:ARENA_LIBRARY' 'path'; Add-Jump $p 'cbz' 'path' 'out' -Whole
Add-Call $p 'dlopen' 'text:libcdsprpc.so', 2 'library'; Add-Jump $p 'cbnz' 'library' 'loaded' -Whole; Add-Call $p 'dlerror' @() 'why'; & $say 'stop=%s' 'why'; Add-Jump $p 'b' '' 'out'; Add-Label $p 'loaded'
foreach ($name in 'remote_session_control', 'remote_handle64_open', 'remote_handle64_invoke', 'remote_handle64_close', 'rpcmem_alloc', 'rpcmem_to_fd', 'remote_mem_map') { Add-Call $p 'dlsym' 'library', "text:$name" $name; Add-Jump $p 'cbnz' $name "has $name" -Whole; & $say "stop=no $name"; Add-Jump $p 'b' '' 'out'; Add-Label $p "has $name" }
Add-Set $p 'unsigned' (3L -bor (1L -shl 32)); Add-Call $p '*remote_session_control' 2, '&unsigned', 8 'rc'; & $say 'unsigned_rc=%d' 'rc'
Add-Call $p '*remote_handle64_open' 'path', '&handle' 'rc'; & $say 'open_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
foreach ($one in @('mail', 65536), @('cfg', 4096), @('in', 8192), @('out_', 12288), @('list', 4096), @('sock', 4096)) { Add-Call $p '*rpcmem_alloc' 25, 0, $one[1] $one[0]; Add-Jump $p 'cbz' $one[0] 'out' -Whole; Add-Call $p 'memset' $one[0], 0, $one[1] }
Add-Call $p '*rpcmem_to_fd' 'mail' 'fd'; Add-Call $p '*remote_mem_map' 3, 'fd', 0, 'mail', 65536, '&mail at' 'rc'; & $say 'small_map_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
# the file number of the baton: msghdr at 0, its one iovec at 64, the byte it carries at 96, the control message at 128, the number at 144
& $sum 'where' 'sock' 64; & $put_ 'sock' 16 'where' 64; & $put_ 'sock' 24 1 64; & $sum 'where' 'sock' 96; & $put_ 'sock' 64 'where' 64; & $put_ 'sock' 72 1 64; & $sum 'where' 'sock' 128; & $put_ 'sock' 32 'where' 64; & $put_ 'sock' 40 24 64
Add-Call $p 'recvmsg' 900, 'sock', 0 'got'; & $sum 'where' 'sock' 144; Add-Fetch $p 'baton fd' 'where'; & $say 'received=%d' 'got'
Add-Call $p 'mmap' 0, $size, 3, 1, 'baton fd', 0 'baton'; Add-Call $p '*remote_mem_map' 3, 'baton fd', 0, 'baton', $size, '&baton at' 'rc'; & $say 'baton_map_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
# the wrapper's config, the call's input (New-Handover.ps1's top) and its list of three buffers
foreach ($one in @(0, 1), @(4, 'mail at'), @(8, 4096), @(12, 'mail at'), @(16, 4096)) { & $put_ 'cfg' $one[0] $one[1] }
foreach ($one in @(0, 'ARENA'), @(4, 'ARENAS'), @(8, 'TURNS'), @(12, 'FORM'), @(16, 'baton at'), @(20, 'BYTES'), @(24, 'TICKS'), @(28, 'PLAIN')) { & $put_ 'in' $one[0] $one[1] }
$k = 0; foreach ($one in @('cfg', 20), @('in', 4096), @('out_', 8192)) { & $put_ 'list' (16 * $k) $one[0] 64; & $put_ 'list' (16 * $k + 8) ([long]$one[1]) 64; $k++ }
# its word in the baton: 128 bytes an arena, by seven doublings
& $sum 'word' 'ARENA' 'ARENA'; foreach ($n in 1..6) { & $sum 'word' 'word' 'word' }; & $sum 'word' 'word' 'baton'; & $sum 'word' 'word' $baton.Words
Add-Set $p 'less' 0; Add-Set $p 'calls' 1; Add-Jump $p 'cbnz' 'FORM' 'one call'; Add-Set $p 'calls' 'TURNS'; & $put_ 'in' 8 1; Add-Label $p 'one call'
& $say 'mapped'; Add-Set $p 'byte' 0; Add-Call $p 'read' 0, '&byte', 1 'got'
Add-Label $p 'again'; Add-Jump $p 'cbnz' 'FORM' 'turn'; Add-Set $p 'looks' 500000000
# its word says how many turns it was given: one more than it has had, or as many. Looks are counted, not timed: 2,000,000,000 took less than a minute on the OnePlus
Add-Label $p 'look'; Add-Fetch $p 'flag' 'word'; & $sum 'other' 'flag' 'less'; Add-Jump $p 'cbnz' 'other' 'turn'; & $sum 'looks' 'looks' ([long]-1); Add-Jump $p 'cbnz' 'looks' 'look' -Whole; & $say 'stop=the processor saw no turn'; Add-Jump $p 'b' '' 'end'
Add-Label $p 'turn'; Add-Call $p '*remote_handle64_invoke' 'handle', 0x03020100, 'list' 'rc'; Add-Jump $p 'cbnz' 'rc' 'end'
& $sum 'where' 'out_' 176; Add-Fetch $p 'how' 'where'; & $sum 'other' 'how' ([long]-1); Add-Jump $p 'cbnz' 'other' 'end'; & $sum 'less' 'less' ([long]-1); & $sum 'calls' 'calls' ([long]-1); Add-Jump $p 'cbnz' 'calls' 'again' -Whole
Add-Label $p 'end'; & $sum 'where' 'out_' 36; Add-Fetch $p 'stage' 'where'; & $sum 'where' 'out_' 24; Add-Fetch $p 'fast' 'where'; & $say 'rc=%d how=%d stage=%d fast_bytes=%d calls_left=%lld' 'rc', 'how', 'stage', 'fast', 'calls'
# a turn that never came: what the chip read last and how often it looked, beside what stands in memory. Memory ahead of the chip: the chip read an old copy. Both old: the word was never written out
& $sum 'where' 'out_' 180; Add-Fetch $p 'saw' 'where'; & $sum 'where' 'out_' 184; Add-Fetch $p 'looks' 'where'; Add-Fetch $p 'flag' 'word'; & $sum 'where' 'word' $baton.Counts; Add-Fetch $p 'had' 'where'; & $say 'word: chip=%d looks=%d memory=%d had=%d' 'saw', 'looks', 'flag', 'had'
& $say 'done'; Add-Call $p 'read' 0, '&byte', 1 'got'; Add-Call $p '*remote_handle64_close' 'handle' 'rc'; & $say 'close_rc=%d' 'rc'
Add-Label $p 'out'; Add-Call $p 'exit' 0
$bytes = Build-Program $p @('libc.so', 'libdl.so'); [IO.File]::WriteAllBytes("$Out/hand-child", $bytes); "Child SHA256=$((Get-FileHash "$Out/hand-child").Hash) Bytes=$($bytes.Length)"
# What the app itself asks the kernel for, to hand a file number to a child: four system calls of arm64 Linux, without a C runtime (RingStream.Handover.Host.ps1). Each gives back what the kernel says, so -errno when refused
$calls = foreach ($one in @('dup3', 24), @('close', 57), @('socketpair', 199), @('sendmsg', 211)) { $code = [byte[]]::new(12); [Buffer]::BlockCopy([uint32[]]@($enc::A64MovWide('movz', 8, $one[1], $true), 0xD4000001L, $enc::A64BranchRegister('ret', 30)), 0, $code, 0, 12); [PscElfExport]::Create("ask_$($one[0])", $code) }
$bytes = [PscElfCodeLibrary]::Build(64, 183, 0, 'libhand-calls.so', [PscElfExport[]]$calls, 16384); [IO.File]::WriteAllBytes("$Out/libhand-calls.so", $bytes); "Calls SHA256=$((Get-FileHash "$Out/libhand-calls.so").Hash) Bytes=$($bytes.Length)"
