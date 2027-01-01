#requires -Version 7.4
<#
.SYNOPSIS
Runs the handover between arenas (New-Handover.ps1) in QEMU as three processes at once that do not see each other's caches, and says whether every turn is right. No phone.
.DESCRIPTION
The steps are the ones that New-Handover.ps1 puts into its library, not copies. QEMU has no caches, so they are modelled, at their worst: a process reads and writes the baton through a copy of its own, taken at the start, that never
changes by itself. dcinva brings 128 bytes of the shared file into it, dccleana writes 128 back, DMA goes past it, and the processor of form 0 looks at the file. What works here needs no luck with lines that happen to be dropped; it is
a model of the phone's caches and not a measurement of them.
Stand-ins: DMA is a vector loop, whatever takes or gives back fast memory and units says yes, and a tick is a packet, so no time here means anything.
Right: forms 0, 1 and 2 give every turn and every number; form 3, the control, stops after turns 1,0,0, as form 2 did on the phone on 2027-01-01 when nobody dropped a line.
-Script runs another New-Handover.ps1 the same way: with the one of 1c186ea all three forms stop.
.EXAMPLE
./experiments/ring-stream/Test-Handover.ps1 -Base build/ring-stream/base -PscPath ../PSC/PSC.ps1 -Out build/ring-stream/hand-steps
#>
param([Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$PscPath, [string]$Script, [string]$Forms = '2013', [int]$Turns = 200, [int]$Arenas = 3, [string]$Qemu = 'qemu-hexagon')
$ErrorActionPreference = 'Stop'; $old = [bool]$Script; if (!$old) { $Script = "$PSScriptRoot/New-Handover.ps1" }
$text = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Script).Path).Replace("`r`n", "`n").Replace('$PSScriptRoot', "'$PSScriptRoot'".Trim("'")); $end = $text.IndexOf("foreach (`$one in @('hand', 8388608L)"); if ($end -lt 0) { throw 'The library script has changed.' }
. ([scriptblock]::Create($text.Substring(0, $end))) -Out $Out -Base $Base -PscPath $PscPath
[int]$size = 4194304; [int]$bytes = 1310720; [long]$codeAt = 0x100000; [long]$fast = 0x10000000; [long]$inAt = 0x20000000; [long]$outAt = 0x30000000; [long]$mine = 0x40000000; [long]$shared = 0x50000000; $counts = $baton.Words + $baton.Counts; $apart = $old ? 64 : 128
# ---- The program: what stands around the job, then the job with its stand-ins
$all = [Collections.Generic.List[hashtable]]::new(); $add = { param([hashtable]$one) $all.Add($one) }; $set = { param([int]$r, [long]$v) $u = $v -band 0xFFFFFFFFL; $all.Add(@{ Op = 'lo'; x = $r; i = $u -band 65535 }); $all.Add(@{ Op = 'hi'; x = $r; i = $u -shr 16 }) }
$system = { param([int]$number, [long[]]$with) for ($r = 0; $r -lt $with.Length; $r++) { & $set $r $with[$r] }; & $set 6 $number; & $add @{ Op = 'trap0'; i = 1 } }; $mark = { param([string]$n) & $add @{ Op = 'label'; Name = $n } }
$if = { param([int]$r, [long]$is, [string]$to) & $set 7 $is; & $add @{ Op = 'eq'; d = 0; s = $r; t = 7 }; & $add @{ Op = 'jump-p'; u = 0; Label = $to } }; $go = { param([string]$to) & $add @{ Op = 'eq'; d = 0; s = 7; t = 7 }; & $add @{ Op = 'jump-p'; u = 0; Label = $to } }
# the file is mapped for all to share, and read into this process's own copy
& $system 56 @(-100, ($inAt + 256), 2, 0); & $add @{ Op = 'addi'; d = 19; s = 0; i = 0 }; & $add @{ Op = 'addi'; d = 4; s = 19; i = 0 }; foreach ($pair in @(0, $shared), @(1, $size), @(2, 3), @(3, 17), @(5, 0), @(6, 222)) { & $set $pair[0] $pair[1] }; & $add @{ Op = 'trap0'; i = 1 }
& $add @{ Op = 'addi'; d = 0; s = 19; i = 0 }; foreach ($pair in @(1, $mine), @(2, $size), @(6, 63)) { & $set $pair[0] $pair[1] }; & $add @{ Op = 'trap0'; i = 1 }
& $set 29 ($outAt + 131072); & $set 20 $inAt; & $add @{ Op = 'load'; d = 24; s = 20; Offset = 8 }; & $add @{ Op = 'load'; d = 25; s = 20; Offset = 12 }; & $set 26 0
& $mark 'again'; & $if 25 0 'by_turns'; & $go 'now_call'
# form 0: the processor looks at the file, not at a copy, and calls for one turn
& $mark 'by_turns'; & $set 1 1; & $add @{ Op = 'store'; s = 20; t = 1; Offset = 8 }; & $add @{ Op = 'load'; d = 2; s = 20; Offset = 0 }; & $add @{ Op = 'asl-i'; d = 2; s = 2; i = 7 }; & $set 3 ($shared + $baton.Words); & $add @{ Op = 'add'; d = 2; s = 2; t = 3 }; & $set 8 30000000
& $mark 'processor'; & $add @{ Op = 'load'; d = 1; s = 2; Offset = 0 }; & $add @{ Op = 'gtu'; d = 0; s = 1; t = ($old ? 27 : 26) }; & $add @{ Op = 'jump-p'; u = 0; Label = 'now_call' }; & $add @{ Op = 'addi'; d = 8; s = 8; i = -1 }; & $if 8 0 'finish'; & $go 'processor'
& $mark 'now_call'; foreach ($pair in @(17, 1), @(18, $fast), @(20, $inAt), @(21, $mine), @(23, $outAt), @(27, 0)) { & $set $pair[0] $pair[1] }; & $add @{ Op = 'addi'; d = 29; s = 29; i = -1024 }; & $add @{ Op = 'call-direct'; Label = 'connected_job' }; & $add @{ Op = 'addi'; d = 29; s = 29; i = 1024 }; & $set 27 0
& $add @{ Op = 'load'; d = 1; s = 23; Offset = 176 }; & $if 1 1 'went_well'; & $go 'finish'; & $mark 'went_well'; & $add @{ Op = 'addi'; d = 26; s = 26; i = 1 }; & $if 25 0 'more_turns'; & $go 'finish'
& $mark 'more_turns'; & $add @{ Op = 'eq'; d = 0; s = 26; t = 24 }; & $add @{ Op = 'jump-p'; u = 0; Label = 'finish' }; & $go 'again'
& $mark 'finish'; & $system 64 @(1, $outAt, 4096); & $system 94 @(0)
# 128 bytes from the file to the copy and back: r28 says where in the copy
$delta = $shared - $mine
foreach ($one in @('line_drop', 1), @('line_clean', 0)) {
    & $mark $one[0]; & $add @{ Op = 'allocframe'; Bytes = 24 }; foreach ($n in 0..2) { & $add @{ Op = 'store-d'; s = 29; t = (2 * $n); Offset = (8 * $n) } }; & $set 1 -128; & $add @{ Op = 'and'; d = 1; s = 28; t = 1 }; & $set 2 $delta; & $add @{ Op = 'add'; d = 2; s = 1; t = 2 }
    # the baton's lines alone are shared
    & $add @{ Op = 'vload'; d = 31; s = ($one[1] ? 2 : 1); Offset = 0 }; & $add @{ Op = 'vstore'; s = ($one[1] ? 1 : 2); t = 31; Offset = 0 }; foreach ($n in 0..2) { & $add @{ Op = 'load-d'; d = (2 * $n); s = 29; Offset = (8 * $n) } }; & $add @{ Op = 'dealloc-return' }
}
# what the chip's system functions may do to a caller's registers, they do here
$spoil = { foreach ($r in 1..15) { & $set $r (0x5A5A0000L + $r) } }
& $mark 'yes'; & $spoil; & $set 0 1; & $add @{ Op = 'return' }; & $mark 'where_fast'; & $set 3 $fast; & $add @{ Op = 'store'; s = 1; t = 3; Offset = 0 }; & $spoil; & $set 0 0; & $add @{ Op = 'return' }
foreach ($one in $j) {
    if ($one.Op -eq 'dcinva' -or $one.Op -eq 'dccleana') { & $add @{ Op = 'addi'; d = 28; s = $one.s; i = 0 }; & $add @{ Op = 'call-direct'; Label = ($one.Op -eq 'dcinva' ? 'line_drop' : 'line_clean') } }
    elseif ($one.Op -eq 'got-call') { & $add @{ Op = 'call-direct'; Label = ($one.Import -eq 'compute_resource_attr_get_vtcm_ptr_v2' ? 'where_fast' : 'yes') } }
    elseif ($one.Op -eq 'label' -and $one.Name -eq 'dma_copy') {
        # the job's last steps are the copy's: DMA reads and writes the shared file itself
        & $add $one; & $set 4 $delta; foreach ($r in 1, 2) { & $add @{ Op = 'eq'; d = 0; s = $r; t = 21 }; & $add @{ Op = 'jump-p'; u = 0; Label = "past_$r" }; & $go "near_$r"; & $mark "past_$r"; & $add @{ Op = 'add'; d = $r; s = $r; t = 4 }; & $mark "near_$r" }
        & $add @{ Op = 'lsr-i'; d = 3; s = 3; i = 7 }; & $mark 'copying'; & $add @{ Op = 'vload'; d = 0; s = 1; Offset = 0 }; & $add @{ Op = 'vstore'; s = 2; t = 0; Offset = 0 }; foreach ($r in 1, 2) { & $add @{ Op = 'addi'; d = $r; s = $r; i = 128 } }; & $add @{ Op = 'addi'; d = 3; s = 3; i = -1 }; & $if 3 0 'copied'; & $go 'copying'; & $mark 'copied'; & $add @{ Op = 'syncht' }; & $set 0 0; & $add @{ Op = 'return' }; break
    }
    else { & $add $one }
}
$put = { $typed = [Collections.Generic.List[HexagonStep]]::new(); $typed.AddRange([HexagonStep]::FromTables($script:Hexagon, [object[]]$all.ToArray())); $typed.AddRange([HexagonStep[]]$kernel); , $typed.ToArray() }
foreach ($f in $far) { $f.Low.i = 0; $f.High.i = 0 }; [int]$n = 0; foreach ($f in $far) { $all.Insert($all.IndexOf($f.Pc), @{ Op = 'label'; Name = "asks_$n" }); $n++ }; $layout = [HexagonLayout]::Create($script:Hexagon, (& $put))
[int]$n = 0; foreach ($f in $far) { [long]$d = ($layout.Labels[$f.To] - $layout.Labels["asks_$n"]) -band 0xFFFFFFFFL; $f.Low.i = $d -band 65535; $f.High.i = $d -shr 16; $n++ }
$list = & $put; $layout = [HexagonLayout]::Create($script:Hexagon, $list); $code = [byte[]]::new($layout.Size); [HexagonEncoder]::Encode([HexagonEncoder]::Create($script:Hexagon), $list, $layout, 0L, [Collections.Generic.Dictionary[string, long]]::new(), $code, 0)
# the chip's clock stands still in QEMU: its packet counter instead, and its count of instructions in the second register of the pair, which a clock overwrites too
[int]$clocks = 0; for ([int]$i = 0; $i -lt $code.Length; $i += 4) { $word = [BitConverter]::ToUInt32($code, $i); if (($word -band 0xFFFFFFE0L) -eq 0x681EC000L) { [BitConverter]::GetBytes([uint32](0x6814C000L -bor ($word -band 31))).CopyTo($code, $i); $clocks++ } }; if ($clocks -lt 5) { throw "$clocks clocks" }
# ELF, 32 bits, for machine 164: code, fast memory, input, output and stack, the copy of the baton
function Write-Program([string]$file, [byte[]]$in) {
    $head = [byte[]]::new(65536); ([byte[]](0x7F, 0x45, 0x4C, 0x46, 1, 1, 1)).CopyTo($head, 0); foreach ($pair in @(16, 2), @(18, 164), @(40, 52), @(42, 32), @(44, 5)) { [BitConverter]::GetBytes([uint16]$pair[1]).CopyTo($head, $pair[0]) }; foreach ($pair in @(20, 1), @(24, $codeAt), @(28, 52), @(36, 0x73)) { [BitConverter]::GetBytes([uint32]$pair[1]).CopyTo($head, $pair[0]) }
    $part = 52; [long]$at = 65536; $stream = [IO.File]::Create($file)
    try {
        foreach ($one in @($codeAt, $code, 0, 5), @($fast, [byte[]]::new(0), 2097152, 6), @($inAt, $in, 0, 6), @($outAt, [byte[]]::new(0), 196608, 6), @($mine, [byte[]]::new(0), $size, 6)) {
            $stream.Position = $at; $stream.Write($one[1], 0, $one[1].Length); foreach ($value in 1, $at, $one[0], $one[0], $one[1].Length, ($one[1].Length + $one[2]), $one[3], 65536) { [BitConverter]::GetBytes([uint32]$value).CopyTo($head, $part); $part += 4 }; $at = ($at + $one[1].Length + 65535) -band -65536
        }
        $stream.Position = 0; $stream.Write($head, 0, $head.Length)
    } finally { $stream.Dispose() }
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($file, 'UserRead,UserWrite,UserExecute') }
}
$failed = 0; $folder = (Resolve-Path -LiteralPath $Out).Path
foreach ($form in $Forms.ToCharArray().ForEach({ [int]"$_" })) {
    [int]$plain = $form -eq 3; $file = "$folder/baton-$PID"; $given = [int[]]::new($bytes / 4); $random = [Random]::new(1 + $form); for ($i = 0; $i -lt $given.Length; $i++) { $given[$i] = $random.Next() }; $whole = [byte[]]::new($size); [Buffer]::BlockCopy($given, 0, $whole, 0, $bytes); $whole[$baton.Words] = 1; [IO.File]::WriteAllBytes($file, $whole)
    $running = @(for ($a = 0; $a -lt $Arenas; $a++) {
            $in = [byte[]]::new(4096); $k = 0; foreach ($value in $a, $Arenas, $Turns, ($plain ? 2 : $form), $mine, $bytes, ($plain ? 3000000 : 60000000), $plain) { [BitConverter]::GetBytes([uint32]$value).CopyTo($in, 4 * $k++) }; [Text.Encoding]::UTF8.GetBytes($file).CopyTo($in, 256); Write-Program "$folder/arena-$PID-$a" $in
            $info = [Diagnostics.ProcessStartInfo]::new($Qemu, [string[]]@('-cpu', 'v73', "$folder/arena-$PID-$a")); $info.RedirectStandardOutput = $true; $process = [Diagnostics.Process]::Start($info); $said = [IO.MemoryStream]::new(); @{ Process = $process; Said = $said; Copying = $process.StandardOutput.BaseStream.CopyToAsync($said) }
        })
    $how = @(foreach ($one in $running) { if (!$one.Process.WaitForExit(60000)) { $one.Process.Kill($true); 'did not end' } elseif ($one.Process.ExitCode) { "exit $($one.Process.ExitCode)" } else { $one.Copying.Wait(); $r = $one.Said.ToArray(); "$([BitConverter]::ToInt32($r, 176))" } })
    $whole = [IO.File]::ReadAllBytes($file); $had = @(for ($a = 0; $a -lt $Arenas; $a++) { [BitConverter]::ToInt32($whole, $counts + 128 * $a) }); [int]$sum_ = ($had | Measure-Object -Sum).Sum
    [long]$times = 1; [long]$more = 0; for ($n = 0; $n -lt $sum_; $n++) { $times = 3 * $times -band 0xFFFFFFFFL; $more = (3 * $more + 65537 * ($n % $Arenas + 1)) -band 0xFFFFFFFFL }
    [int]$wrong = 0; for ($i = 0; $i -lt $given.Length; $i++) { if ([long][BitConverter]::ToUInt32($whole, 4 * $i) -ne (($times * $given[$i] + $more) -band 0xFFFFFFFFL)) { $wrong++ } }
    # every turn's six ticks, which are its own process's, go up, and it names its arena
    [int]$crooked = 0; for ($n = 0; $n -lt $sum_; $n++) { $at = $baton.Turns + $apart * $n; $t = @(foreach ($o in 0, 4, 8, 12, 16, 20) { [BitConverter]::ToUInt32($whole, $at + $o) }); $up = $t[0] -gt 0; foreach ($q in 1..5) { $up = $up -and $t[$q] -ge $t[$q - 1] }; if (!$up -or [BitConverter]::ToInt32($whole, $at + 24) -ne $n % $Arenas) { $crooked++ } }
    $right = $wrong -eq 0 -and $crooked -eq 0 -and ($plain ? "$had" -ceq "$(@(1) + @(0) * ($Arenas - 1))" : ($sum_ -eq $Arenas * $Turns -and !@($how -ne '1'))); if (!$right) { $failed++ }
    "$($right ? 'PASS' : 'FAIL') form=$form turns=$($had -join ',') of=$Turns wrong=$wrong of=$($given.Length) ticks out of order=$crooked how=$($how -join ',')"
    Remove-Item -LiteralPath (@($file) + @(for ($a = 0; $a -lt $Arenas; $a++) { "$folder/arena-$PID-$a" })) -ErrorAction Ignore
}
if ($failed) { throw "$failed forms are not right." }
