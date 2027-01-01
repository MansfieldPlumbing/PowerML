#requires -Version 7.4
<#
.SYNOPSIS
New-RecallfourLibrary.ps1's thread steps on the PC: each of the four threads runs its whole code, step by step as it stands in the library, and the output is held word
for word against the PC model's. No phone.
.DESCRIPTION
Experiment only. The steps interpreted are the library's (the builder's -ThreadSteps), packets included; only the operations the thread uses are known, any other stops
the run. One stand-in: PSC's SiluTimes (unchanged, and run on the phone inside New-RecallLibrary.ps1) is not interpreted; its place takes RecallPlain::Silu of the
fixture's compiled model, after a look at the registers it was given, and every register it may use is spoiled. The threads run one after another, each from spoiled fast
memory. Not checked: the first thread's making and joining of the threads, the real chip's handling of the packets and of fast memory, and time.
.EXAMPLE
./experiments/ring-stream/Test-Recallfour.ps1 -Fixture build/ring-stream/recallfour -Steps build/ring-stream/recallfour-thread.clixml -PscPath <PSC.ps1>
#>
param([Parameter(Mandatory)][string]$Fixture, [Parameter(Mandatory)][string]$Steps, [Parameter(Mandatory)][string]$PscPath)
$ErrorActionPreference = 'Stop'; $Fixture = (Resolve-Path -LiteralPath $Fixture).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$Fixture/RecallfourSteps-$((Get-FileHash "$PSScriptRoot/Recallfour.Steps.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Recallfour.Steps.ps1" -OutputPath $dll -Deterministic -ClassName RecallfourSteps }
$runner = [Reflection.Assembly]::LoadFrom($dll).GetType('RecallfourSteps', $true)
$model = "$Fixture/RecallPlain-$((Get-FileHash "$PSScriptRoot/Recall.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $model)) { throw 'The fixture has no PC model of this Recall.Arithmetic.ps1; make it again.' }
$plain = [Reflection.Assembly]::LoadFrom($model).GetType('RecallPlain', $true)

$st = @([Management.Automation.PSSerializer]::Deserialize([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Steps).Path)))
$labels = @{}; for ($k = 0; $k -lt $st.Count; $k++) { if ($st[$k].Op -ceq 'label') { $labels[$st[$k].Name] = $k } }
$codes = @{ 'label' = 0; 'lo' = 1; 'hi' = 2; 'imm' = 3; 'add' = 4; 'addi' = 5; 'sub' = 6; 'and' = 7; 'or' = 8; 'mpyi' = 9; 'asl-i' = 10; 'lsr-i' = 11; 'max' = 12; 'min' = 13
    'gtu' = 14; 'eq' = 15; 'jump-p' = 16; 'sfmpy' = 17; 'sfsub' = 18; 'conv-w2sf' = 19; 'conv-sf2w-chop' = 20; 'load' = 21; 'store' = 22; 'loop0-r' = 23; 'endloop0' = 24
    'allocframe' = 25; 'trap0' = 25; 'syncht' = 25; 'got-call' = 26
    'vload' = 30; 'vstore' = 31; 'vsplat' = 32; 'vxor' = 33; 'vabs-w' = 34; 'vmax-w' = 35; 'vadd-w' = 36; 'vsub-w' = 37; 'vasl-w' = 38; 'vasr-w' = 39; 'vmpyo-w-h-rnd' = 40; 'vmpye-w-uh' = 41; 'valign-imm' = 42; 'valign' = 43 }
$m = $runner::Create($st.Count)
for ($k = 0; $k -lt $st.Count; $k++) {
    $one = $st[$k]; $op = [string]$one.Op
    # the stand-in's steps are passed over, not decoded
    if ($labels.ContainsKey('hook_silu') -and $k -gt $labels['hook_silu'] -and $k -lt $labels['hook_silu_end']) { continue }
    if (!$codes.ContainsKey($op)) { throw "The PC check knows no $op." }
    if ($op -ceq 'got-call' -and $one.Import -cne 'qurt_thread_exit') { throw "A thread calls $($one.Import)." }
    $m.Code[$k] = $codes[$op]; $m.Into[$k] = [int]$one.d; $m.First[$k] = [int]$one.s; $m.Second[$k] = [int]$one.t; $m.Offset[$k] = [int]$one.Offset; $m.Pack[$k] = [int]$one.Pack
    $m.Num[$k] = [int]$one.i; $m.Extra[$k] = $op -ceq 'jump-p' ? [int]$one.u : $op -ceq 'valign' ? [int]$one.r : [int]$one.x
    if ($one.ContainsKey('Label')) { $m.Target[$k] = $labels[$one.Label] }
}
foreach ($name in 'hook_silu', 'hook_silu_end', 'hook_group_end') { if (!$labels.ContainsKey($name)) { throw "The steps have no $name." } }
$m.Code[$labels['hook_silu']] = 27; $m.Code[$labels['hook_group_end']] = 28

$m.In = [IO.File]::ReadAllBytes("$Fixture/check-in.bin"); $m.Tables = [IO.File]::ReadAllBytes("$Fixture/check-tables.bin"); $expected = [IO.File]::ReadAllBytes("$Fixture/check-expected.bin")
$silu = [byte[]]::new(384); [Array]::Copy($m.Tables, 1024, $silu, 0, 384)
$outBytes = [int][IO.File]::ReadAllText("$Fixture/check-run.txt").Split(' ')[3]
$m.Out = [byte[]]::new($outBytes)
# each thread's stack bottom holds its 1,280 bytes of words; they start spoiled
$stacks = 4722688; $cached = 1280; foreach ($w in 0..3) { [Array]::Fill($m.Out, [byte]0xA5, $stacks + 8192 * $w, $cached) }
$m.Arguments = [byte[]]::new(64)
# the words of the fast memory a thread may touch: its tables and its work room
$tablesBytes = 196608; $roomsAt = 4 * $tablesBytes; $room = 16384; $vtcmBytes = $roomsAt + 4 * $room
$spoiled = [byte[]]::new($vtcmBytes); [Array]::Fill($spoiled, [byte]0xA5)
function Get-Same([byte[]]$a, [int]$from, [int]$count, [byte[]]$b, [int]$at) { [Linq.Enumerable]::SequenceEqual[byte]([ArraySegment[byte]]::new($a, $from, $count), [ArraySegment[byte]]::new($b, $at, $count)) }
$groups = 0; $silus = 0
foreach ($w in 0..3) {
    $m.Vtcm = [byte[]]$spoiled.Clone()
    $k = 0; foreach ($word in 0x10000000, 0x40000000, $w, 0x30000000, 0x20000000) { [Array]::Copy([BitConverter]::GetBytes([int]$word), 0, $m.Arguments, $k, 4); $k += 4 }
    [Array]::Fill($m.Reg, [int]0x5A5A5A5A); [Array]::Fill($m.Vec, [int]0x5A5A5A5A); $m.Reg[0] = 0x50000000; $m.At = 0; $m.Loops = 0
    while ($true) {
        $why = $m.Run()
        if ($why -eq 0) { break }
        if ($why -eq 2) { $groups++; continue }
        # SiluTimes: r0 g, r1 the 2^30s, r2 its record (sets, the value of 1, SiluTable at 256), r3 where
        $g = $m.Reg[0] -band 0x0FFFFFFF; $u = $m.Reg[1] -band 0x0FFFFFFF; $record = $m.Reg[2] -band 0x0FFFFFFF; $h = $m.Reg[3] -band 0x0FFFFFFF
        if (($m.Reg[0] -shr 28) -ne 2 -or ($m.Reg[1] -shr 28) -ne 1 -or ($m.Reg[2] -shr 28) -ne 1 -or ($m.Reg[3] -shr 28) -ne 1 -or (($g -bor $u -bor $record -bor $h) -band 127)) { throw 'SiluTimes is given wrong places.' }
        if ([BitConverter]::ToInt32($m.Vtcm, $record) -ne 3 -or [BitConverter]::ToInt32($m.Vtcm, $record + 4) -ne (104 -shl 23) -or !(Get-Same $m.Vtcm ($record + 256) 384 $silu 0)) { throw 'SiluTimes is given a wrong record.' }
        for ($i = 0; $i -lt 384; $i++) {
            if ([BitConverter]::ToInt32($m.Vtcm, $u + 4 * $i) -ne 0x40000000) { throw 'SiluTimes is given a wrong second factor.' }
            [Array]::Copy([BitConverter]::GetBytes([int]$plain::Silu([BitConverter]::ToInt32($m.In, $g + 4 * $i), $silu, $i % 128)), 0, $m.Vtcm, $h + 4 * $i, 4)
        }
        foreach ($i in 0, 1, 2, 3, 4, 5, 6, 7, 9, 12, 13, 15) { $m.Reg[$i] = 0x5A5A5A5A }; [Array]::Fill($m.Vec, [int]0x5A5A5A5A)
        $m.At = $labels['hook_silu_end']; $silus++
    }
    # nothing outside this thread's tables and work room was written
    $mine = @(@(($tablesBytes * $w), $tablesBytes), @(($roomsAt + $room * $w), $room)); $from = 0
    foreach ($part in @($mine) + @(, @($vtcmBytes, 0))) { if (!(Get-Same $m.Vtcm $from ($part[0] - $from) $spoiled $from)) { throw "Thread $w wrote outside its fast memory." }; $from = $part[0] + $part[1] }
    "thread $w`: $($m.Ran) steps so far"
}
if ($groups -ne 16 -or $silus -ne 1024) { throw "The threads ran $groups groups and $silus rows of groups, not 16 and 1024." }
# the whole output: the model's words from byte 4,096, zero before and after
$image = [byte[]]::new($outBytes); [Array]::Copy($expected, 0, $image, 4096, $expected.Length)
foreach ($w in 0..3) { [Array]::Clear($m.Out, $stacks + 8192 * $w, $cached) }
if (!(Get-Same $m.Out 0 $outBytes $image 0)) {
    $wrong = 0; for ($i = 0; $i -lt $outBytes; $i += 4) { $got = [BitConverter]::ToInt32($m.Out, $i); $want = [BitConverter]::ToInt32($image, $i); if ($got -ne $want) { if ($wrong -lt 5) { "byte $i`: got $got, want $want" }; $wrong++ } }
    throw "$wrong words are wrong."
}
"recallfour threads: $($expected.Length / 4) of $($expected.Length / 4) words equal to the model's, nothing else written but $cached bytes at the bottom of each stack"
