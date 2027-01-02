#requires -Version 7.4
<#
.SYNOPSIS
Runs a program of our own on a phone as root, over USB, and brings back what it said and what the kernel and the Hexagon chip logged meanwhile.
.DESCRIPTION
The phone needs USB debugging and a build where "adb root" works. No app is used or installed. PSC writes both programs here, from the steps in this file:
an arm64 one that calls the phone's own FastRPC library, and a small Hexagon one that it opens on the chip.

The test that it runs is one open question: one session on a OnePlus 11's chip took eight pieces of 256 MB and refused the ninth with code 14.
Another took 2 GB as twelve pieces, so it is not a limit of eight. Each run is one
session, and three of them tell what ran out:
  big     pieces of 256 MB until one is refused
  small   pieces of 64 MB until one is refused: the same total means bytes ran out, not places
  many    512 pieces of 1 MB: whether there is a limit on their number
  turns   24 pieces of 256 MB, 6 GB in all, each mapped, read and unmapped in turn: whether more weights than fit at once can go through one session. On
          December 30 a run that did this was refused, also with code 14, once 3 GB of pieces existed
  swap    the same with memory from other places, more of it than fits at once: which kind gives its room on the chip back when it is unmapped. The usual
          kind doesn't: the driver keeps a buffer's addresses until the buffer itself is freed. Tries each of the phone's system heaps, and pages of our own
          through /dev/udmabuf, one session after the other, and leaves out what the phone doesn't have.
          It times each swap, and swaps on while the chip reads another piece
When a piece is refused, the program asks for it again without a place among the chip's own addresses (the driver's NOMAP kind). If the driver takes it then, the
memory was fine and the chip's addresses had run out. It then fills up with smaller pieces, has the chip read every piece, and trades one piece for the refused one.

What it changes on the phone: "adb root" restarts the phone's debugging service as root, and this puts it back if it was not root before. A folder in /data/local/tmp
holds the programs and is removed at the end. Lines that start with "powerml:" go into the kernel's log, which the phone forgets by itself. A run takes up to 2.6 GB of memory for some seconds, or 6 GB for turns and 2.8 GB for swap, and is skipped if there isn't 2 GB more than that free. No setting, app or
system file is touched, and SELinux stays as it is.

Everything that comes back is in build/phone-root on this PC. phone-root-result.txt is the one to send: it has no serial number or account, only lines about FastRPC, memory maps and the chip.
.EXAMPLE
./tools/Test-PhoneRoot.ps1
.EXAMPLE
./tools/Test-PhoneRoot.ps1 -BuildOnly
#>
param(
    [ValidateSet('big', 'small', 'many', 'turns', 'swap')][string[]] $Runs = @('big', 'small', 'many', 'turns', 'swap'),
    [string] $Soc = 'SM8550',
    [string] $Device = '',
    [string] $Out,
    [switch] $BuildOnly,
    [string] $Adb,                       # PSC's adb.ps1; found beside PSC.ps1
    [ValidateSet('Android', 'Linux')][string] $System = 'Android'    # Linux only for checking the arm64 program on a PC
)
$ErrorActionPreference = 'Stop'; $root = Split-Path $PSScriptRoot; if (!$Out) { $Out = "$root/build/phone-root" }; $null = New-Item -ItemType Directory -Force $Out
. "$root/src/hexagon/PowerML.Psc.ps1"; $psc = Import-PowerMLPsc $root; $catalog = [HexagonCatalog]::V73(); $enc = [PscNativeEncoding]

# ---- An arm64 program made of calls. Every value has a place of 8 bytes in one block of the program's own memory, which x19 points at. A call takes numbers,
# texts, places and the addresses of places, and leaves what it returns in a place. Numbers have places too, filled in from the start.
function New-Program {
    @{ Words = [Collections.Generic.List[uint]]::new(); Fixups = [Collections.Generic.List[PscElfFixup]]::new(); Imports = [ordered]@{}; Texts = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        Places = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal); Values = [Collections.Generic.List[long]]::new(); Labels = @{}; Jumps = [Collections.Generic.List[object]]::new(); State = [PscElfExport]::CreateWritable('places', [byte[]]::new(8)) }
}
function Get-Place($P, [string] $Key, [long] $First = 0) {
    $at = 0; if (!$P.Places.TryGetValue($Key, [ref]$at)) { $at = 8 * $P.Values.Count; if ($at -gt 32760) { throw 'The program has too many places.' }; $P.Places.Add($Key, $at); $P.Values.Add($First) }; $at
}
function Add-Address($P, [int] $Register, $Export) {
    $P.Fixups.Add([PscElfFixup]::ToExport(4 * $P.Words.Count, [PscElfFixupKind]::A64PageAdd, $Export)); $P.Words.Add($enc::A64Adr('adrp', $Register, 0)); $P.Words.Add($enc::A64AddImmediate($Register, $Register, 0))
}
# What an argument can be: a number, 'text:...', '&place' for the address of a place, or a place's name for what is in it.
function Add-Load($P, [int] $Register, $What) {
    $bring = { param($at) $P.Words.Add($enc::A64LoadStore('ldr64', $Register, 19, $at)) }
    if ($What -isnot [string]) { & $bring (Get-Place $P "=$What" $What) }
    elseif ($What.StartsWith('text:')) {
        $text = $What.Substring(5); if (!$P.Texts.Contains($text)) { $one = [PscElfExport]::CreateData("text$($P.Texts.Count)", [Text.Encoding]::UTF8.GetBytes($text + [char]0)); $one.Hidden = $true; $P.Texts.Add($text, $one) }
        Add-Address $P $Register $P.Texts[[object]$text]
    }
    elseif ($What.StartsWith('&')) { $at = Get-Place $P $What.Substring(1); & $bring (Get-Place $P "=$at" $at); $P.Words.Add($enc::A64AddRegister($Register, 19, $Register)) }
    else { & $bring (Get-Place $P $What) }
}
# Calls a function of a library that the program links to or, with '*', one whose address is in a place.
function Add-Call($P, [string] $Function, [object[]] $Arguments, [string] $Result) {
    if ($Arguments.Count -gt 8) { throw "$Function has too many arguments." }
    for ($i = 0; $i -lt $Arguments.Count; $i++) { Add-Load $P $i $Arguments[$i] }
    if ($Function.StartsWith('*')) { Add-Load $P 16 $Function.Substring(1) } else {
        if (!$P.Imports.Contains($Function)) { $P.Imports.Add($Function, [PscElfImport]::Create($Function)) }
        $P.Fixups.Add([PscElfFixup]::ToImport(4 * $P.Words.Count, [PscElfFixupKind]::A64PageLoad, $P.Imports[$Function])); $P.Words.Add($enc::A64Adr('adrp', 16, 0)); $P.Words.Add($enc::A64LoadStore('ldr64', 16, 16, 0))
    }
    $P.Words.Add($enc::A64BranchRegister('blr', 16)); if ($Result) { $P.Words.Add($enc::A64LoadStore('str64', 0, 19, (Get-Place $P $Result))) }
}
function Add-Set($P, [string] $Place, $What) { Add-Load $P 9 $What; $P.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $P $Place))) }
# The 32 bits at an address that a place holds.
function Add-Fetch($P, [string] $Place, [string] $Address) { Add-Load $P 9 $Address; $P.Words.Add($enc::A64LoadStore('ldr32', 9, 9, 0)); $P.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $P $Place))) }
function Add-Label($P, [string] $Key) { $P.Labels.Add($Key, $P.Words.Count) }
# Goes to a label if a place is zero ('cbz') or is not ('cbnz'): its lower 32 bits, or with -Whole all of it. 'b' always goes.
function Add-Jump($P, [string] $Kind, [string] $Place, [string] $Label, [switch] $Whole) { if ($Kind -ne 'b') { Add-Load $P 9 $Place }; $P.Jumps.Add(@($P.Words.Count, $Kind, [bool]$Whole, $Label)); $P.Words.Add(0) }
function Build-Program($P, [string[]] $Needed) {
    foreach ($j in $P.Jumps) { $far = 4L * ($P.Labels[$j[3]] - $j[0]); $P.Words[$j[0]] = $j[1] -eq 'adr' ? $enc::A64Adr('adr', 9, $far) : $enc::A64Branch($j[1], $far, 9, $j[2]) }
    $words = $P.Words.ToArray(); $code = [byte[]]::new(4 * $words.Length); [Buffer]::BlockCopy($words, 0, $code, 0, $code.Length); $values = $P.Values.ToArray(); $P.State.Data = [byte[]]::new(8 * $values.Length); [Buffer]::BlockCopy($values, 0, $P.State.Data, 0, $P.State.Data.Length); $P.State.Hidden = $true
    $start = [PscElfExport]::Create('start', $code); $start.Entry = $true; $start.Fixups = $P.Fixups.ToArray()
    , [PscElfCodeLibrary]::Link(64, 183, 0, 'phone-program', $Needed, [PscElfExport[]](@($start) + @($P.Texts.Values) + @($P.State)), [PscElfImport[]]@($P.Imports.Values), 0, 16384).Bytes
}

# ---- The Hexagon side: opened by FastRPC, it adds up one 32-bit number at every step of a piece of memory, so that the chip itself says that it can reach it.
function New-ReaderLibrary {
    $steps = [Collections.Generic.List[hashtable]]::new(); $op = { param([hashtable] $one) $steps.Add($one) }; $imm = { param($r, [long] $v) & $op @{ Op = 'lo'; x = $r; i = $v -band 65535 }; & $op @{ Op = 'hi'; x = $r; i = $v -shr 16 } }
    $is = { param([long] $v, $to) & $imm 4 $v; & $op @{ Op = 'eq'; d = 0; s = 2; t = 4 }; & $op @{ Op = 'jump-p'; u = 0; Label = $to } }; $back = { param($v) & $op @{ Op = 'imm'; d = 0; i = $v }; & $op @{ Op = 'return' } }
    # r2 says which call it is: 0 opens and wants a handle, 1 closes, 2 reads: a list of two, r3, with where the numbers come from and go to
    & $is 0x00020001 'open'; & $is 0x01000010 'close'; & $is 0x02010100 'read'; & $back 20
    & $op @{ Op = 'label'; Name = 'open' }; & $op @{ Op = 'imm'; d = 4; i = 1 }; & $op @{ Op = 'store'; s = 3; t = 4; Offset = 16 }; & $op @{ Op = 'imm'; d = 4; i = 0 }; & $op @{ Op = 'store'; s = 3; t = 4; Offset = 20 }
    & $op @{ Op = 'label'; Name = 'close' }; & $back 0
    & $op @{ Op = 'label'; Name = 'read' }; & $op @{ Op = 'load'; d = 4; s = 3; Offset = 0 }; & $op @{ Op = 'load'; d = 5; s = 3; Offset = 8 }
    & $op @{ Op = 'load'; d = 6; s = 4; Offset = 0 }; & $op @{ Op = 'load'; d = 7; s = 4; Offset = 4 }; & $op @{ Op = 'load'; d = 8; s = 4; Offset = 8 }; & $op @{ Op = 'imm'; d = 9; i = 0 }; & $op @{ Op = 'imm'; d = 11; i = 0 }
    & $op @{ Op = 'label'; Name = 'more' }; & $op @{ Op = 'load'; d = 10; s = 6; Offset = 0 }; & $op @{ Op = 'add'; d = 9; s = 9; t = 10 }; & $op @{ Op = 'add'; d = 6; s = 6; t = 8 }; & $op @{ Op = 'addi'; d = 7; s = 7; i = -1 }
    & $op @{ Op = 'gtu'; d = 0; s = 7; t = 11 }; & $op @{ Op = 'jump-p'; u = 0; Label = 'more' }; & $op @{ Op = 'store'; s = 5; t = 9; Offset = 0 }; & $op @{ Op = 'imm'; d = 4; i = 1 }; & $op @{ Op = 'store'; s = 5; t = 4; Offset = 4 }; & $back 0
    , [HexagonLibrary]::Create($catalog, [HexagonTarget]::V73(), 'libphone_reader_skel.so', 'phone_reader_skel_handle_invoke', [HexagonStep]::FromTables($catalog, [object[]]$steps.ToArray())).Bytes
}

$script:AskChip = { param([string] $name, [int] $mb, [int] $fill)
        # In: address, how many, how far apart. Out: their sum and a 1. Two places each: the second half of the first is 'how many'
        $want = (0x01010101L * $fill * $mb) -band 0xffffffffL
        Add-Fetch $p 'low' "&$name at"; Add-Set $p 'in 0' ([long]$mb -shl 32); Add-Load $p 9 'low'; Add-Load $p 10 'in 0'; $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'in 0'))); Add-Set $p 'out' 0
        Add-Call $p '*remote_handle64_invoke' 'handle', 0x02010100, '&list 0' 'rc'; Add-Set $p 'want' ($want -bor (1L -shl 32))
        # Same if want - out is 0: both are one 64-bit number, so compare by adding the negative that memcmp gives
        Add-Call $p 'memcmp' '&want', '&out', 8 'other'; Add-Call $p 'labs' 'other' 'other' }
# Pieces one after the other: get it, fill it, map it, have the chip read it, unmap it, keep it. Then the whole round again. Runs inside New-MapRun.
$script:TakeTurns = {
    $see = { param([string] $name, [int] $fill, [string] $lap)      # the chip reads a piece that is mapped, and then it goes out
        & $ask $name $Size $fill; Add-Jump $p 'cbnz' 'rc' "$name bad $lap"; Add-Jump $p 'cbnz' 'other' "$name bad $lap"; Add-Load $p 9 'good'; Add-Load $p 10 ([long]$Size); $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'good'))); Add-Jump $p 'b' '' "$name out $lap"
        Add-Label $p "$name bad $lap"; & $say "read=$name WRONG rc=%d want=0x%llx got=0x%llx" 'rc', 'want', 'out'; Add-Set $p 'wrong' 1
        Add-Label $p "$name out $lap"; Add-Call $p '*remote_mem_unmap' 3, "$name at", ($Size * $MB) 'rc'; Add-Jump $p 'cbz' 'rc' "$name went $lap"; & $say "unmap=$name rc=%d" 'rc'; Add-Label $p "$name went $lap" }
    $again = { param([string] $name, [string] $bad) & $clock 'a'; Add-Call $p $errno @() 'errno at'; Add-Call $p 'memset' 'errno at', 0, 4; Add-Call $p '*remote_mem_map' 3, "$name fd", 0, "$name p", ($Size * $MB), "&$name at" 'rc'; & $clock 'b'; Add-Fetch $p 'errno' 'errno at'
        & $say "again=$name rc=%d errno=%d at=0x%llx" 'rc', 'errno', "$name at"; & $say "again=$name from=%lld.%09lld to=%lld.%09lld" 'a s', 'a n', 'b s', 'b n'; Add-Jump $p 'cbnz' 'rc' $bad }
    for ($k = 0; $k -lt $Many; $k++) { & $map "p$k" ($Size * $MB) (1 + $k) 'refused' $false; & $see "p$k" (1 + $k) 'one' }
    & $say "refused=none pieces=$Many"; & $note 'every piece again'
    for ($k = 0; $k -lt $Many; $k++) { & $again "p$k" 'end'; & $see "p$k" (1 + $k) 'two' }
    if ($From) { . $script:SwapBeside }
    Add-Jump $p 'b' '' 'end'
    Add-Label $p 'refused'; & $note 'refused with rc %d' 'rc'; & $say 'refused=yes bytes=%lld rc=%d errno=%d' 'size', 'rc', 'errno'; Add-Set $p 'left p' 'p'; Add-Set $p 'left fd' 'fd'; Add-Set $p 'left size' 'size'
    # Does a piece that was in before still go in?
    & $note 'a piece that was in before'; & $again 'p0' 'new'; & $see 'p0' 1 'more'
    # Does the refused one go in once four earlier pieces are given back?
    Add-Label $p 'new'; & $note 'four pieces given back, then the refused one'; foreach ($k in 0..3) { Add-Jump $p 'cbz' "p$k p" "p$k back" -Whole; & $drop "p$k" ($Size * $MB); Add-Set $p "p$k p" 0; Add-Label $p "p$k back" }
    & $again 'left' 'end'; Add-Call $p '*remote_mem_unmap' 3, 'left at', 'left size' 'rc'; & $say 'unmap=left rc=%d' 'rc'
    Add-Label $p 'full'; Add-Label $p 'end'; & $say 'read_mb=%lld wrong=%lld' 'good', 'wrong'
    foreach ($n in @(0..($Many - 1) | ForEach-Object { "p$_" }) + 'left') { Add-Jump $p 'cbz' "$n p" "$n gone" -Whole; & $drop $n ($Size * $MB); Add-Label $p "$n gone" }
    Add-Call $p '*remote_handle64_close' 'handle' 'rc'; & $say 'close_rc=%d' 'rc'; & $say 'finished=yes'; Add-Label $p 'out'; Add-Call $p 'exit' 0
}

# Swaps while the chip reads: a second thread has the chip add up all of the first piece, a number every 128 bytes, and meanwhile the others go in, are read and go out. Then, for
# pages of our own, how long a new buffer over the first piece's pages takes: made, mapped, unmapped and closed, eight times. Runs inside New-MapRun.
$script:SwapBeside = {
    & $note 'swaps while the chip reads'; & $again 'p0' 'end'; $count = $Size * 8192
    foreach ($n in 'h in 0', 'h in 1', 'h out', 'h list 0', 'h list 1', 'h list 2', 'h list 3', 'h a s', 'h a n', 'h b s', 'h b n', 'thread', 'h done', 'h rc') { $null = Get-Place $p $n }
    Add-Fetch $p 'low' '&p0 at'; Add-Load $p 9 'low'; Add-Load $p 10 ([long]$count -shl 32); $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'h in 0'))); Add-Set $p 'h in 1' 128
    Add-Load $p 9 '&h in 0'; $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'h list 0'))); Add-Set $p 'h list 1' 12; Add-Load $p 9 '&h out'; $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'h list 2'))); Add-Set $p 'h list 3' 8
    $p.Jumps.Add(@($p.Words.Count, 'adr', $false, 'helper')); $p.Words.Add(0); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'helper'))); Add-Call $p 'pthread_create' '&thread', 0, 'helper', 0 'rc'; & $say 'beside_thread rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'beside over'
    for ($k = 1; $k -lt $Many; $k++) {
        & $clock 'a'; Add-Call $p '*remote_mem_map' 3, "p$k fd", 0, "p$k p", ($Size * $MB), "&p$k at" 'rc'; & $clock 'b'; Add-Jump $p 'cbnz' 'rc' "p$k aside"; & $see "p$k" (1 + $k) 'beside'
        Add-Label $p "p$k aside"; & $say "beside=p$k rc=%d from=%lld.%09lld to=%lld.%09lld" 'rc', 'a s', 'a n', 'b s', 'b n' }
    Add-Label $p 'beside wait'; Add-Jump $p 'cbnz' 'h done' 'beside read'; Add-Call $p 'usleep' 200; Add-Jump $p 'b' '' 'beside wait'; Add-Label $p 'beside read'; & $say 'beside_read rc=%d sum=0x%llx' 'h rc', 'h out'; & $say 'beside_read from=%lld.%09lld to=%lld.%09lld' 'h a s', 'h a n', 'h b s', 'h b n'
    Add-Label $p 'beside over'; Add-Call $p '*remote_mem_unmap' 3, 'p0 at', ($Size * $MB) 'rc'
    if ($From -eq 'udmabuf') {
        & $note 'new buffers over the same pages'; Add-Set $p 'ask 1' 0; Add-Set $p 'ask 2' ($Size * $MB); Add-Fetch $p 'low' '&first pages'; Add-Load $p 9 'low'; Add-Load $p 10 (1L -shl 32); $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'ask 0')))
        foreach ($k in 0..7) { & $clock 'a'; Add-Call $p 'ioctl' 'source', 0x40187542, '&ask 0' 'fd'; Add-Call $p '*remote_mem_map' 3, 'fd', 0, 'p0 p', ($Size * $MB), '&p0 at' 'rc'; & $clock 'b'; Add-Jump $p 'cbnz' 'rc' "fresh $k"; & $see 'p0' 1 "fresh$k"; Add-Label $p "fresh $k"; Add-Call $p 'close' 'fd'; & $say "fresh=$k rc=%d from=%lld.%09lld to=%lld.%09lld" 'rc', 'a s', 'a n', 'b s', 'b n' }
    }
    Add-Jump $p 'b' '' 'end'
    # The second thread. It rests once it is through, until the program ends.
    Add-Label $p 'helper'; Add-Address $p 19 $p.State; & $clock 'h a'; Add-Call $p '*remote_handle64_invoke' 'handle', 0x02010100, '&h list 0' 'h rc'; & $clock 'h b'; Add-Set $p 'h done' 1; Add-Label $p 'helper rests'; Add-Call $p 'pause' @(); Add-Jump $p 'b' '' 'helper rests'
}

# ---- One run: open a session on the chip, map pieces until one is refused, and find out what ran out
# From: where the memory comes from. Nothing is the FastRPC library's own allocator; 'heap:' and a name is that heap of the phone's; 'udmabuf' is ordinary pages, wrapped by the kernel.
function New-MapRun([int] $Size, [int] $Many, [switch] $Turns, [string] $From) {
    $p = New-Program; $MB = 1048576; Add-Address $p 19 $p.State
    $say = { param([string] $text, [object[]] $more = @()) Add-Call $p 'dprintf' (@(1, "text:$text`n") + $more) }
    $chip = 'remote_session_control', 'remote_handle64_open', 'remote_handle64_invoke', 'remote_handle64_close', 'rpcmem_alloc', 'rpcmem_free', 'rpcmem_to_fd', 'remote_mem_map', 'remote_mem_unmap', 'fastrpc_mmap', 'fastrpc_munmap'
    Add-Call $p 'getuid' @() 'uid'; & $say 'uid=%d' 'uid'
    Add-Call $p 'dlopen' 'text:libcdsprpc.so', 2 'library'; Add-Jump $p 'cbnz' 'library' 'loaded' -Whole; Add-Call $p 'dlerror' @() 'why'; & $say 'stop=The FastRPC library did not load: %s' 'why'; Add-Jump $p 'b' '' 'out'
    Add-Label $p 'loaded'
    foreach ($name in $chip) { Add-Call $p 'dlsym' 'library', "text:$name" $name; Add-Jump $p 'cbnz' $name "has $name" -Whole; & $say "stop=The FastRPC library has no $name"; Add-Jump $p 'b' '' 'out'; Add-Label $p "has $name" }
    # An unsigned session: domain 3, on
    Add-Set $p 'unsigned' (3L -bor (1L -shl 32)); Add-Call $p '*remote_session_control' 2, '&unsigned', 8 'rc'; & $say 'unsigned_rc=%d' 'rc'
    Add-Call $p '*remote_handle64_open' 'text:file:///libphone_reader_skel.so?phone_reader_skel_handle_invoke&_modver=1.0&_dom=cdsp', '&handle' 'rc'; & $say 'open_rc=%d' 'rc'; Add-Jump $p 'cbnz' 'rc' 'out'
    # A line in the kernel's log before each piece, so that what the kernel says stands beside what was asked
    Add-Call $p 'open' 'text:/dev/kmsg', 1 'log'; $note = { param([string] $text, [object[]] $more = @()) Add-Call $p 'dprintf' (@('log', "text:powerml: $text`n") + $more) }
    $errno = $System -eq 'Android' ? '__errno' : '__errno_location'
    # A clock reading stands in two places: seconds, and nanoseconds
    $clock = { param($name) $null = Get-Place $p "$name s"; $null = Get-Place $p "$name n"; Add-Call $p 'clock_gettime' 1, "&$name s" }
    foreach ($n in 'a', 'b') { $null = Get-Place $p "$n s"; $null = Get-Place $p "$n n" }
    # Memory from somewhere else: its address into 'p', or 0, and the number that stands for the buffer into 'fd'. And a way to give it back
    $get = { param([string] $name, [int] $bytes) Add-Set $p 'p' 0
        if ($From -eq 'udmabuf') {
            # Pages of our own under a name, which must not get smaller from here on (1033, 2); then the kernel makes a buffer of them: which, close with the program, from where, how much
            Add-Call $p 'memfd_create' "text:$name", 3 'pages'; Add-Call $p 'ftruncate' 'pages', $bytes; Add-Call $p 'fcntl' 'pages', 1033, 2; Add-Set $p 'ask 1' 0; Add-Set $p 'ask 2' $bytes; Add-Fetch $p 'low' '&pages'; Add-Load $p 9 'low'; Add-Load $p 10 (1L -shl 32); $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'ask 0')))
            Add-Call $p 'ioctl' 'source', 0x40187542, '&ask 0' 'fd'; Add-Fetch $p 'low' '&fd'; Add-Call $p 'mmap' 0, $bytes, 3, 1, 'pages', 0 'p'; if ($name -eq 'p0') { Add-Set $p 'first pages' 'pages' } else { Add-Call $p 'close' 'pages' }
        } else { Add-Set $p 'ask 0' $bytes; Add-Set $p 'ask 1' (0x80002L -shl 32); Add-Set $p 'ask 2' 0; Add-Call $p 'ioctl' 'source', 0xC0184800L, '&ask 0' 'rc'; Add-Jump $p 'cbnz' 'rc' "$name none"; Add-Fetch $p 'fd' '&ask 1'; Add-Call $p 'mmap' 0, $bytes, 3, 1, 'fd', 0 'p' }
        # mmap says no with -1, and so does the kernel for a buffer
        foreach ($k in 'p', 'fd') { Add-Load $p 9 $k; Add-Load $p 10 1L; $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'no'))); Add-Jump $p 'cbnz' 'no' "$name $k is"; Add-Label $p "$name $k no"; Add-Set $p 'p' 0; Add-Label $p "$name $k is" }
        Add-Label $p "$name none" }
    $drop = { param([string] $name, [long] $bytes) if ($From) { Add-Call $p 'munmap' "$name p", $bytes; Add-Call $p 'close' "$name fd" } else { Add-Call $p '*rpcmem_free' "$name p" } }
    if ($From) { foreach ($n in 'ask 0', 'ask 1', 'ask 2', 'sync', 'pages', 'fd') { $null = Get-Place $p $n }; $node = $From -eq 'udmabuf' ? '/dev/udmabuf' : "/dev/dma_heap/$($From.Substring(5))"; Add-Call $p 'open' "text:$node", 2 'source'; & $say "source=$node fd=%d" 'source' }
    # Gets memory, fills it with a number of its own and maps it. Goes to $refused with it in 'p', 'fd' and 'size'
    $map = { param([string] $name, [int] $bytes, [int] $fill, [string] $refused, [bool] $quiet)
        Add-Set $p 'size' $bytes; Add-Set $p 'fill' $fill; if ($From) { & $get $name $bytes } else { Add-Call $p '*rpcmem_alloc' 25, 0, $bytes 'p' }; Add-Jump $p 'cbnz' 'p' "$name got" -Whole; & $say "piece=$name bytes=$bytes alloc=none"; Add-Jump $p 'b' '' 'full'
        Add-Label $p "$name got"; if ($From) { Add-Set $p 'sync' 3; Add-Call $p 'ioctl' 'fd', 0x40086200, '&sync'; Add-Call $p 'memset' 'p', $fill, $bytes; Add-Set $p 'sync' 7; Add-Call $p 'ioctl' 'fd', 0x40086200, '&sync' } else { Add-Call $p '*rpcmem_to_fd' 'p' 'fd'; Add-Call $p 'memset' 'p', $fill, $bytes }; Add-Call $p $errno @() 'errno at'; Add-Call $p 'memset' 'errno at', 0, 4; if (!$quiet) { & $note "piece $name of $bytes bytes" }; & $clock 'a'
        Add-Call $p '*remote_mem_map' 3, 'fd', 0, 'p', $bytes, "&$name at" 'rc'; & $clock 'b'; Add-Fetch $p 'errno' 'errno at'
        if (!$quiet) { & $say "piece=$name bytes=$bytes rc=%d errno=%d at=0x%llx" 'rc', 'errno', "$name at" }
        Add-Jump $p 'cbnz' 'rc' $refused; Add-Set $p "$name p" 'p'; Add-Set $p "$name fd" 'fd'
    }
    $tail = $Turns ? @() : @(128, 64, 32, 16, 8, 4, 2, 1); $ask = $script:AskChip
    foreach ($n in 'in 0', 'in 1', 'out', 'want', 'list 0', 'list 1', 'list 2', 'list 3') { $null = Get-Place $p $n }
    Add-Set $p 'in 1' $MB; Add-Load $p 9 '&in 0'; $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'list 0'))); Add-Set $p 'list 1' 12; Add-Load $p 9 '&out'; $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'list 2'))); Add-Set $p 'list 3' 8
    if ($Turns) { . $script:TakeTurns; return Build-Program $p ($System -eq 'Android' ? @('libc.so', 'libdl.so') : @('libc.so.6')) }
    for ($k = 0; $k -lt $Many; $k++) { & $map "p$k" ($Size * $MB) (1 + $k % 250) 'refused' ($Many -gt 100) }
    & $say "refused=none pieces=$Many"; Add-Jump $p 'b' '' 'read'
    Add-Label $p 'refused'; & $note 'refused with rc %d' 'rc'; & $say 'refused=yes bytes=%lld rc=%d errno=%d' 'size', 'rc', 'errno'; & $say 'refused_from=%lld.%09lld to=%lld.%09lld' 'a s', 'a n', 'b s', 'b n'
    Add-Set $p 'left p' 'p'; Add-Set $p 'left fd' 'fd'; Add-Set $p 'left size' 'size'; Add-Set $p 'left fill' 'fill'
    # The same piece without a place on the chip (16), and with one that only the chip asks for later (3)
    foreach ($way in @(16, 'nomap'), @(3, 'delayed')) {
        & $note "the same piece again, $($way[1])"; Add-Call $p 'memset' 'errno at', 0, 4; Add-Call $p '*fastrpc_mmap' 3, 'fd', 'p', 0, 'size', $way[0] 'rc'; Add-Fetch $p 'errno' 'errno at'; & $say "again=$($way[1]) rc=%d errno=%d" 'rc', 'errno'
        Add-Jump $p 'cbnz' 'rc' "no $($way[1])"; Add-Call $p '*fastrpc_munmap' 3, 'fd', 'p', 'size' 'rc'; & $say "again=$($way[1]) undone rc=%d" 'rc'; Add-Label $p "no $($way[1])"
    }
    foreach ($s in $tail) { if ($s -ge $Size) { continue }; & $map "s$s" ($s * $MB) (251 + $s % 4) "s$s no" $false; Add-Jump $p 'b' '' "s$s done"; Add-Label $p "s$s no"; Add-Call $p '*rpcmem_free' 'p'; Add-Set $p "s$s at" 0; Add-Label $p "s$s done" }
    Add-Jump $p 'b' '' 'read'; Add-Label $p 'full'; Add-Set $p 'short' 1
    # The chip reads a number out of every MB of every piece
    Add-Label $p 'read'; $all = @(0..($Many - 1) | ForEach-Object { , @("p$_", $Size, (1 + $_ % 250)) }) + @($tail | Where-Object { $_ -lt $Size } | ForEach-Object { , @("s$_", $_, (251 + $_ % 4)) })
    foreach ($one in $all) {
        Add-Jump $p 'cbz' "$($one[0]) at" "$($one[0]) skip" -Whole; & $ask $one[0] $one[1] $one[2]
        Add-Jump $p 'cbnz' 'rc' "$($one[0]) bad"; Add-Jump $p 'cbnz' 'other' "$($one[0]) bad"; Add-Load $p 9 'good'; Add-Load $p 10 ([long]$one[1]); $p.Words.Add($enc::A64AddRegister(9, 9, 10)); $p.Words.Add($enc::A64LoadStore('str64', 9, 19, (Get-Place $p 'good'))); Add-Jump $p 'b' '' "$($one[0]) skip"
        Add-Label $p "$($one[0]) bad"; & $say "read=$($one[0]) WRONG rc=%d want=0x%llx got=0x%llx" 'rc', 'want', 'out'; Add-Set $p 'wrong' 1; Add-Label $p "$($one[0]) skip"
    }
    & $say 'read_mb=%lld wrong=%lld' 'good', 'wrong'
    # One piece out, the refused one in, and the chip reads it
    Add-Jump $p 'cbz' 'left p' 'end' -Whole; Add-Call $p '*remote_mem_unmap' 3, 'p0 at', ($Size * $MB) 'rc'; & $say 'trade_out rc=%d' 'rc'; Add-Set $p 'p0 at' 0; Add-Jump $p 'cbnz' 'rc' 'end'
    & $clock 'a'; Add-Call $p '*remote_mem_map' 3, 'left fd', 0, 'left p', 'left size', '&left at' 'rc'; & $clock 'b'; & $say 'trade_in rc=%d at=0x%llx from=%lld.%09lld to=%lld.%09lld' 'rc', 'left at', 'a s', 'a n', 'b s', 'b n'; Add-Jump $p 'cbnz' 'rc' 'end'
    # Its fill is only known while it runs, so the chip's sum is printed and checked on the PC
    & $ask 'left' $Size 0; & $say "trade_read rc=%d fill=%lld mb=$Size sum=0x%llx" 'rc', 'left fill', 'out'
    # Everything back
    Add-Label $p 'end'
    foreach ($one in $all) { $n = $one[0]; Add-Jump $p 'cbz' "$n at" "$n free" -Whole; Add-Call $p '*remote_mem_unmap' 3, "$n at", ($one[1] * $MB) 'rc'; Add-Jump $p 'cbz' 'rc' "$n free"; & $say "unmap=$n rc=%d" 'rc'; Add-Label $p "$n free"; Add-Jump $p 'cbz' "$n p" "$n gone" -Whole; Add-Call $p '*rpcmem_free' "$n p"; Add-Label $p "$n gone" }
    Add-Jump $p 'cbz' 'left at' 'left free' -Whole; Add-Call $p '*remote_mem_unmap' 3, 'left at', 'left size' 'rc'; & $say 'unmap=left rc=%d' 'rc'; Add-Label $p 'left free'; Add-Jump $p 'cbz' 'left p' 'left gone' -Whole; Add-Call $p '*rpcmem_free' 'left p'; Add-Label $p 'left gone'
    Add-Call $p '*remote_handle64_close' 'handle' 'rc'; & $say 'close_rc=%d' 'rc'; & $say 'finished=yes'
    Add-Label $p 'out'; Add-Call $p 'exit' 0
    Build-Program $p ($System -eq 'Android' ? @('libc.so', 'libdl.so') : @('libc.so.6'))
}

$kinds = @{ big = @(256, 12); small = @(64, 48); many = @(1, 512); turns = @(256, 24); 'swap-system' = @(256, 11, 'heap:system'); 'swap-qcom' = @(256, 11, 'heap:qcom,system'); 'swap-plain' = @(256, 11, 'heap:system-uncached'); 'swap-pages' = @(64, 44, 'udmabuf') }
$these = @(foreach ($run in $Runs) { if ($run -eq 'swap') { 'swap-pages', 'swap-system', 'swap-qcom', 'swap-plain' } else { $run } })
$made = [ordered]@{ 'libphone_reader_skel.so' = New-ReaderLibrary }; foreach ($run in $these) { $made["run-$run"] = New-MapRun $kinds[$run][0] $kinds[$run][1] -Turns:($run -match '^(turns|swap)') -From $kinds[$run][2] }
foreach ($name in $made.Keys) { [IO.File]::WriteAllBytes("$Out/$name", $made[$name]); '{0,-26}{1,9:N0} bytes  {2}' -f $name, $made[$name].Length, (Get-FileHash -LiteralPath "$Out/$name").Hash }
if ($BuildOnly) { return }

# ---- The phone
if (!$Adb) { $Adb = "$(Split-Path $psc.Path)/scripts/adb.ps1" }; if (!(Test-Path -LiteralPath $Adb)) { throw "PSC's adb.ps1 is not at $Adb. Update the PSC folder beside this one (git pull), or pass -Adb." }
$which = $Device; $ask = { param([string] $line) $r = & $Adb shell -Api -Device $which $line; if ($null -eq $r) { throw 'The phone gave no answer.' }; ([string]$r.Stdout).Trim() }
if (!$which) {
    $found = @(& $Adb devices -Api | Where-Object { $_.IsAccessible -or $_.Connected } | ForEach-Object { [string]$_.Index } | Where-Object { ([string](& $Adb shell -Api -Device $_ 'getprop ro.soc.model').Stdout).Trim() -eq $Soc })
    if ($found.Count -ne 1) { throw "$($found.Count) phones with the chip $Soc answer. Plug one in with USB debugging on, or pass -Device or -Soc." }; $which = $found[0]
}
$lines = [Collections.Generic.List[string]]::new(); $say = { param([string] $text) $lines.Add($text); Write-Host $text }
$value = { param([string] $text, [string] $name) ([regex]::Match($text, "(?m)^$name[=:]\s*(\S+)")).Groups[1].Value }
$free = { [long](& $value (& $ask 'cat /proc/meminfo') 'MemAvailable') / 1024 }
$folder = "/data/local/tmp/powerml-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"; $wasRoot = (& $ask 'id -u') -eq '0'; $made2 = $false; $commit = git -C $root rev-parse HEAD 2>$null; $global:LASTEXITCODE = 0
$words = 'powerml:|fastrpc|adsprpc|cdsp|smmu|iommu|iova|dma-?buf|dma_heap'; $sums = [ordered]@{}
try {
    if (!$wasRoot) { $null = & $Adb root -Api -Device $which }
    & $say "Phone root test, $([DateTime]::Now.ToString('yyyy-MM-dd HH:mm')). PowerML $commit, PSC $($psc.SHA256.Substring(0, 16))."
    & $say "$(& $ask 'getprop ro.product.model'), $(& $ask 'getprop ro.soc.model'), Android $(& $ask 'getprop ro.build.version.release'), security patch $(& $ask 'getprop ro.build.version.security_patch'), kernel $(& $ask 'uname -r')."
    $uid = & $ask 'id -u'; & $say "Root: user $uid$($wasRoot ? ', as it already was' : ', after adb root'). SELinux: $(& $ask 'getenforce'), as $(& $ask 'cat /proc/self/attr/current' | ForEach-Object { $_.Trim([char]0) })."
    if ($uid -ne '0') { throw 'adb root did not make this phone answer as root, so nothing was run.' }
    & $say "Memory: $([int]([long](& $value (& $ask 'cat /proc/meminfo') 'MemTotal') / 1024)) MB, $([int](& $free)) MB free to use. The chip's library: $(& $ask 'ls /vendor/lib64/libcdsprpc.so /system/lib64/libcdsprpc.so 2>/dev/null' | ForEach-Object { $_ -replace '\s+', ' ' })."
    $null = & $ask "mkdir $folder"; $made2 = $true
    foreach ($name in $made.Keys) {
        $null = & $Adb push -Api -Device $which "$Out/$name" "$folder/$name"; $there = (& $ask "sha256sum $folder/$name").Split(' ')[0]
        if ($there -ne (Get-FileHash -LiteralPath "$Out/$name").Hash) { throw "$name did not arrive whole." }
    }
    # A file with this name beside the program lets the chip's own messages into the phone's log for this program alone
    $null = & $ask "for n in linker64 $(@($these.ForEach({ "run-$_" })) -join ' '); do echo 0x1f > $folder/`$n.farf; done"
    if ($these -match 'swap') {
        # What the phone has to offer, and how much of the chip's addresses the phone's device tree gives each session
        & $say "Heaps: $((& $ask 'ls /dev/dma_heap 2>/dev/null') -replace '\s+', ' '). udmabuf: $(& $ask 'ls -l /dev/udmabuf 2>&1'), $(& $ask 'zcat /proc/config.gz 2>/dev/null | grep -E "UDMABUF|DMABUF_HEAPS|HUGETLBFS"' | ForEach-Object { $_ -replace '\s+', ' ' }), at most $(& $ask 'cat /sys/module/udmabuf/parameters/size_limit_mb 2>/dev/null') MB a buffer."
        & $say "Chip addresses: $((& $ask 'for f in $(find /proc/device-tree/ -name "qcom,iommu-dma-addr-pool" 2>/dev/null | grep -i fastrpc); do echo $(echo $f | sed "s/.*fastrpc.//") $(xxd -p $f); done') -replace '\r?\n', '; ')"
    }
    foreach ($run in $these) {
        if ($kinds[$run][2]) { $node = $kinds[$run][2] -eq 'udmabuf' ? '/dev/udmabuf' : "/dev/dma_heap/$($kinds[$run][2].Substring(5))"; if ((& $ask "ls $node 2>/dev/null") -ne $node) { & $say ''; & $say "== $run`: this phone has no $node."; continue } }
        $has = & $free; & $say ''; & $say "== $run`: up to $($kinds[$run][1]) pieces of $($kinds[$run][0]) MB"; $needs = $run -eq 'turns' ? 8200 : $kinds[$run][2] ? 4900 : 4500; if ($has -lt $needs) { & $say "Skipped: $([int]$has) MB free, and it needs $needs. Close some apps and run it again with -Runs $run."; continue }
        $began = & $ask 'date +%s.%N' | ForEach-Object { $_ -replace '(\.\d{3})\d*', '$1' }; $null = & $ask "echo 'powerml: run $run begins' > /dev/kmsg"
        $exit = & $ask "cd $folder && ADSP_LIBRARY_PATH='$folder;/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp' DSP_LIBRARY_PATH='$folder;/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp' LD_LIBRARY_PATH=/vendor/lib64 timeout 120 /system/bin/linker64 $folder/run-$run > run-$run.txt 2>&1; echo `$?"
        $null = & $ask "echo 'powerml: run $run ends' > /dev/kmsg"; $said = & $ask "cat $folder/run-$run.txt"; [IO.File]::WriteAllText("$Out/$run.txt", $said)
        foreach ($l in $said -split "`r?`n") { & $say $l }; if ($exit -ne '0' -or $said -notmatch '(?m)^finished=yes') { & $say "It did not run to its end: exit $exit$($exit -eq '124' ? ', stopped after two minutes' : '')." }
        # What the kernel said between the two marks, and what the phone's log said since then. All of it stays on this PC; the lines about this go into the result.
        $kernel = [Text.Encoding]::UTF8.GetString([byte[]](& $Adb exec-out -Api -Device $which 'dmesg')) -split "`r?`n"; $since = [Array]::FindLastIndex([string[]]$kernel, [Predicate[string]] { param($x) $x.Contains("powerml: run $run begins") }); $kernel = $since -ge 0 ? $kernel[$since..($kernel.Length - 1)] : $kernel; [IO.File]::WriteAllLines("$Out/$run-kernel.log", [string[]]$kernel)
        $log = [Text.Encoding]::UTF8.GetString([byte[]](& $Adb exec-out -Api -Device $which "logcat -d -v threadtime -T $began")) -split "`r?`n"; [IO.File]::WriteAllLines("$Out/$run-logcat.log", [string[]]$log)
        & $say '-- kernel'; $kept = @($kernel -match $words); foreach ($l in $kept | Select-Object -First 80) { & $say $l }; if ($kept.Count -gt 80) { & $say "... and $($kept.Count - 80) more in $run-kernel.log" }
        & $say "-- phone's log"; $kept = @($log -match 'fastrpc|adsprpc|cdsp|remote_mem_map|phone_reader'); foreach ($l in $kept | Select-Object -First 80) { & $say $l }; if ($kept.Count -gt 80) { & $say "... and $($kept.Count - 80) more in $run-logcat.log" }
        # What it comes to
        $pieces = [regex]::Matches($said, '(?m)^piece=\w+ bytes=(\d+) rc=0 errno=\d+ at=0x([0-9a-f]+)'); $mb = [long](& $value $said 'read_mb'); $places = @($pieces | ForEach-Object { , @([Convert]::ToInt64($_.Groups[2].Value, 16), [long]$_.Groups[1].Value) } | Sort-Object { $_[0] })
        $sums[$run] = @{ Done = $exit -eq '0' -and $said -match '(?m)^finished=yes'; MB = $mb; Refused = $said -match '(?m)^refused=yes'; Nomap = $said -match '(?m)^again=nomap rc=0'; Traded = $said -match '(?m)^trade_in rc=0'; Wrong = $said -match '(?m)^read=.*WRONG' }
        if ($run -match '^(turns|swap)' -and $sums[$run].Done) {
            $every = $kinds[$run][0]; $wanted = $kinds[$run][1]; $twice = [regex]::Matches($said, '(?m)^again=p\d+ from=(\d+)\.(\d+) to=(\d+)\.(\d+)'); $took = [double[]]@($twice | ForEach-Object { 1000 * ([long]$_.Groups[3].Value - [long]$_.Groups[1].Value) + ([long]$_.Groups[4].Value - [long]$_.Groups[2].Value) / 1e6 } | Sort-Object)
            $span = { param([string] $line) @([regex]::Matches($said, "(?m)^$line.*?from=(?<s>\d+)\.(?<t>\d+) to=(?<u>\d+)\.(?<v>\d+)") | ForEach-Object { , @((1000 * [long]$_.Groups['s'].Value + [long]$_.Groups['t'].Value / 1e6), (1000 * [long]$_.Groups['u'].Value + [long]$_.Groups['v'].Value / 1e6)) }) }
            $middle = { param($list) $x = [double[]]@($list | ForEach-Object { $_[1] - $_[0] } | Sort-Object); $x[$x.Count -shr 1] }; $long = @(& $span 'beside_read'); $swaps = @(& $span 'beside=p\d+ rc=0'); $fresh = @(& $span 'fresh=\d rc=0'); $beside = ''
            if ($long.Count) { $during = @($swaps | Where-Object { $_[0] -ge $long[0][0] -and $_[1] -le $long[0][1] }); $right = $said -match "(?m)^beside_read rc=0 sum=0x1$('{0:x8}' -f ((0x01010101L * $every * 8192) -band 0xffffffffL))\s*$"
                $beside = ' While the chip read one piece for {0:0} ms, {1} others went in, were read and went out{2}; {3}.' -f ($long[0][1] - $long[0][0]), $during.Count, ($during.Count ? ', {0:0.00} ms each to go in' -f (& $middle $during) : ''), ($right ? 'the long read came out right' : 'the long read came out WRONG') }
            if ($fresh.Count) { $beside += ' A new buffer over pages that were there took {0:0.00} ms with its mapping ({1} of 8 went in).' -f (& $middle $fresh), $fresh.Count }
            $sums[$run].Turns = "$run`: $($pieces.Count) pieces of $every MB went in one after the other, $($every * $pieces.Count) MB in all$($sums[$run].Wrong ? ', with WRONG numbers' : ', all read right')$(!$sums[$run].Refused ? $($said -match "(?m)^again=p$($wanted - 1) rc=0" ? ", and all of them a second time$($took.Count ? ', {0:0.00} ms each (median)' -f $took[$took.Count -shr 1] : '').$($sums[$run].Wrong ? '' : ' Unmapping gives the room back.')$beside" : ', but not all of them a second time.') : ". Then a new one was refused though none was in. A piece that was in before $($said -match '(?m)^again=p0 rc=0' ? 'still went in' : 'was refused too'), and after four earlier pieces were given back the refused one $($said -match '(?m)^again=left rc=0' ? 'went in: unmapping alone does not free the room' : 'was still refused').")"
        } elseif ($kinds[$run][2]) { $sums[$run].Turns = "$run`: did not run to its end, so it settles nothing." }
        if ($places.Count) { $end = $places[-1][0] + $places[-1][1]; $sums[$run].Text = '{0} pieces between 0x{1:x} and 0x{2:x}, {3} MB apart end to end, {4} MB of it in use' -f $places.Count, $places[0][0], $end, (($end - $places[0][0]) / 1MB), ([Linq.Enumerable]::Sum([long[]]@($places | ForEach-Object { $_[1] })) / 1MB) }
        if ($t = [regex]::Match($said, '(?m)^trade_read rc=0 fill=(\d+) mb=(\d+) sum=0x([0-9a-f]+)')) { if ($t.Success) { $sums[$run].TradeRead = (0x01010101L * [long]$t.Groups[1].Value * [long]$t.Groups[2].Value -band 0xffffffffL) -eq ([Convert]::ToInt64($t.Groups[3].Value, 16) -band 0xffffffffL) } }
    }
    & $say ''; & $say '== What it comes to'
    foreach ($run in $sums.Keys) { $x = $sums[$run]; if ($x.Turns) { & $say $x.Turns; continue }; if (!$x.Done) { & $say "$run`: did not run to its end, so it settles nothing."; continue }; & $say "$run`: the chip read $($x.MB) MB$($x.Wrong ? ', with WRONG numbers' : ', all right')$($x.Refused ? '; then a piece was refused' : '; nothing was refused')$($x.Refused ? ", and $($x.Nomap ? 'taken' : 'refused again') when it needed no address on the chip" : '')$($x.Refused ? "; with one piece out the refused one $($x.Traded ? "went in$($x.TradeRead ? ' and the chip read it right' : ', but the chip did not read it right')" : 'still did not go in')" : '').$($x.Text ? " $($x.Text)." : '')" }
    if ($sums['big'].Done -and $sums['small'].Done -and $sums['big'].Refused -and $sums['small'].Refused) {
        $same = [Math]::Abs($sums['big'].MB - $sums['small'].MB) -le 64
        & $say $($same ? "Pieces of 256 MB and of 64 MB stop at the same total, so it is an amount that runs out, not a number of pieces." : 'Pieces of 256 MB and of 64 MB stop at different totals, so it is not simply an amount that runs out.')
        & $say $($sums['big'].Nomap ? "The driver takes the refused piece when it needs no address on the chip. That points at the chip's own address range, not at the phone's memory or the driver." : "The driver refuses the piece even without an address on the chip. That points at the driver or the memory unit in front of the chip: see the kernel's lines.")
    }
} catch { & $say "STOP: $($_.Exception.Message)" } finally {
    try {
        if ($made2) { $null = & $ask "rm -r $folder"; & $say ''; & $say "Folder removed: $((& $ask "ls -d $folder 2>/dev/null") -eq ''). Memory free to use now: $([int](& $free)) MB." }
        if (!$wasRoot -and (& $ask 'id -u') -eq '0') { $null = & $Adb unroot -Api -Device $which; & $say "Debugging service back to an ordinary user: $((& $ask 'id -u') -ne '0')." }
    } catch { & $say "Not everything was put back: $($_.Exception.Message)$($made2 ? " The folder is $folder." : '')" }
    [IO.File]::WriteAllLines("$Out/phone-root-result.txt", $lines); Write-Host "`nWritten to $Out/phone-root-result.txt"
}
