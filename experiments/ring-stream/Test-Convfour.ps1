#requires -Version 7.4
<#
.SYNOPSIS
New-ConvfourLibrary.ps1's thread steps on the PC: the four threads run their whole code, step by step as it stands in the library, taking turns, and the output is held
word for word against the PC model's (Conv.Arithmetic.ps1). No phone.
.DESCRIPTION
Experiment only. The steps interpreted are the library's (the builder's -ThreadSteps), packets included, by Recallfour.Steps.ps1; only the operations the thread uses are
known, any other stops the run. The threads share one fast memory, spoiled first, and one output, and take turns: a thread runs until it pauses in a wait or reaches
SiluTimes. One stand-in: PSC's SiluTimes (unchanged, and run on the phone inside New-ConvLibrary.ps1) is not interpreted. At its place the check holds everything it
reads (the row of tap sums, the 2^30s, its record with E's unit and the tables) and where it writes against the model's, gives it the model's row, and spoils every
register it may use.
Five runs: the fixture as it is, and four more with one number of the input raised in one thread's channels, so that E is that thread's alone and it takes its turn last;
their expected words are the model's on that input. They are what shows that the threads meet.
Not checked: SiluTimes itself, the first thread's making and joining of the threads and its zeroing of the meeting words, the give-up of a wait, the real chip's handling
of the packets, of fast memory and of the order of memory between threads, and time.
.EXAMPLE
./experiments/ring-stream/Test-Convfour.ps1 -Fixture build/ring-stream/convfour -Steps build/ring-stream/convfour-thread.clixml -PscPath <PSC.ps1>
#>
param([Parameter(Mandatory)][string]$Fixture, [Parameter(Mandatory)][string]$Steps, [Parameter(Mandatory)][string]$PscPath)
$ErrorActionPreference = 'Stop'; $Fixture = (Resolve-Path -LiteralPath $Fixture).Path; $psc = (Resolve-Path -LiteralPath $PscPath).Path
$dll = "$Fixture/RecallfourSteps-$((Get-FileHash "$PSScriptRoot/Recallfour.Steps.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $dll)) { $null = & $psc -Mode Compile -SourcePath "$PSScriptRoot/Recallfour.Steps.ps1" -OutputPath $dll -Deterministic -ClassName RecallfourSteps }
$runner = [Reflection.Assembly]::LoadFrom($dll).GetType('RecallfourSteps', $true)
$model = "$Fixture/ConvPlain-$((Get-FileHash "$PSScriptRoot/Conv.Arithmetic.ps1").Hash.Substring(0, 8)).dll"
if (!(Test-Path -LiteralPath $model)) { throw 'The fixture has no PC model of this Conv.Arithmetic.ps1; make it again.' }
$plain = [Reflection.Assembly]::LoadFrom($model).GetType('ConvPlain', $true)

$st = @([Management.Automation.PSSerializer]::Deserialize([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Steps).Path)))
$labels = @{}; for ($k = 0; $k -lt $st.Count; $k++) { if ($st[$k].Op -ceq 'label') { $labels[$st[$k].Name] = $k } }
$codes = @{ 'label' = 0; 'lo' = 1; 'hi' = 2; 'imm' = 3; 'add' = 4; 'addi' = 5; 'sub' = 6; 'and' = 7; 'or' = 8; 'mpyi' = 9; 'asl-i' = 10; 'lsr-i' = 11; 'max' = 12; 'min' = 13
    'gtu' = 14; 'eq' = 15; 'jump-p' = 16; 'load' = 21; 'store' = 22; 'loop0-r' = 23; 'endloop0' = 24; 'allocframe' = 25; 'trap0' = 25; 'syncht' = 25; 'got-call' = 26; 'pause' = 29
    'vload' = 30; 'vstore' = 31; 'vsplat' = 32; 'vxor' = 33; 'vmax-w' = 35; 'vadd-w' = 36; 'vsub-w' = 37; 'vasl-w' = 38; 'vasr-w' = 39; 'vmpyo-w-h-rnd' = 40; 'valign-imm' = 42; 'valign' = 43
    'vand' = 44; 'vor' = 45; 'vasr-wv' = 46 }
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
foreach ($name in 'hook_silu', 'hook_silu_end') { if (!$labels.ContainsKey($name)) { throw "The steps have no $name." } }
$m.Code[$labels['hook_silu']] = 27

$fixtureRows = [IO.File]::ReadAllBytes("$Fixture/check-in.bin"); $tables = [IO.File]::ReadAllBytes("$Fixture/check-tables.bin"); $fixtureWords = [IO.File]::ReadAllBytes("$Fixture/check-expected.bin")
$silu = [byte[]]::new(384); [Array]::Copy($tables, 163840, $silu, 0, 384); $gain = [BitConverter]::ToInt32($tables, 164288)
$outBytes = [int][IO.File]::ReadAllText("$Fixture/check-run.txt").Split(' ')[3]
# New-ConvfourLibrary.ps1's places
$room = 131072; $sumsAt = 81920; $onesAt = 92160; $recordAt = 102400; $share = 10240; $bentOut = 2625536
$ones = [byte[]]::new($share); for ($i = 3; $i -lt $share; $i += 4) { $ones[$i] = 0x40 }
function Get-Same([byte[]]$a, [int]$from, [int]$count, [byte[]]$b, [int]$at) { [Linq.Enumerable]::SequenceEqual[byte]([ArraySegment[byte]]::new($a, $from, $count), [ArraySegment[byte]]::new($b, $at, $count)) }
# each thread's largest exponent field over its channels of the 67 rows
function Get-Largest([byte[]]$rows) {
    $most = [int[]]::new(4)
    foreach ($w in 0..3) {
        for ($row = 0; $row -lt 67; $row++) {
            $from = 40960 * $row + $share * $w
            for ($i = 0; $i -lt $share; $i += 4) { $e = ([BitConverter]::ToUInt32($rows, $from + $i) -shr 23) -band 255; if ($e -gt $most[$w]) { $most[$w] = $e } }
        }
    }
    , $most
}

function Test-Threads([byte[]]$rows, [byte[]]$words, [int[]]$order, [string]$what) {
    $largest = Get-Largest $rows; $exponent = [BitConverter]::ToInt32($words, 5242880)
    if (($largest | Measure-Object -Maximum).Maximum -ne $exponent) { throw "$what`: the model's E is $exponent, the input's largest is not." }
    $m.In = $rows; $m.Tables = $tables; $m.Out = [byte[]]::new($outBytes); $m.Arguments = [byte[]]::new(256); $m.Ran = 0
    $m.Vtcm = [byte[]]::new(4 * $room); [Array]::Fill($m.Vtcm, [byte]0xA5)
    $threads = foreach ($w in 0..3) {
        $k = 64 * $w; foreach ($word in 0x10000000, 0x40000000, $w, 0x30000000, 0x20000000) { [Array]::Copy([BitConverter]::GetBytes([int]$word), 0, $m.Arguments, $k, 4); $k += 4 }
        $reg = [int[]]::new(32); [Array]::Fill($reg, [int]0x5A5A5A5A); $vec = [int[]]::new(1024); [Array]::Fill($vec, [int]0x5A5A5A5A); $reg[0] = 0x50000000 + 64 * $w
        @{ W = $w; Reg = $reg; Vec = $vec; Pred = [int[]]::new(4); At = 0; Loops = 0; Start = 0; Row = 0; Done = $false }
    }
    $turns = 0; $pauses = 0
    while (@($threads.Where({ !$_.Done })).Count) {
        foreach ($w in $order) {
            $t = $threads[$w]; if ($t.Done) { continue }
            if (++$turns -gt 10000) { throw "$what`: the threads do not finish." }
            $m.Reg = $t.Reg; $m.Vec = $t.Vec; $m.Pred = $t.Pred; $m.At = $t.At; $m.Loops = $t.Loops; $m.Start = $t.Start
            $before = [byte[]]$m.Vtcm.Clone()
            $why = $m.Run()
            if ($why -eq 0) { $t.Done = $true }
            elseif ($why -eq 3) { $pauses++ }
            else {
                # SiluTimes: r0 the tap sums, r1 the 2^30s, r2 its record (sets, the value of 1, SiluTable at 256), r3 where
                $row = $t.Row; $mine = $room * $w; $r = $m.Reg
                if ($row -ge 64) { throw "$what`: thread $w calls SiluTimes more than 64 times." }
                if ($r[0] -ne 0x10000000 + $mine + $sumsAt -or $r[1] -ne 0x10000000 + $mine + $onesAt -or $r[2] -ne 0x10000000 + $mine + $recordAt) { throw "$what`: thread $w gives SiluTimes wrong places." }
                if ($r[3] -ne 0x40000000 + $bentOut + 40960 * $row + $share * $w) { throw "$what`: thread $w, row $row`: SiluTimes would write elsewhere." }
                if ([BitConverter]::ToInt32($m.Vtcm, $mine + $recordAt) -ne 20 -or [BitConverter]::ToInt32($m.Vtcm, $mine + $recordAt + 4) -ne (($gain + $exponent - 27) -shl 23) -or !(Get-Same $m.Vtcm ($mine + $recordAt + 256) 384 $silu 0)) { throw "$what`: thread $w gives SiluTimes a wrong record." }
                if (!(Get-Same $m.Vtcm ($mine + $onesAt) $share $ones 0)) { throw "$what`: thread $w gives SiluTimes a wrong second factor." }
                if (!(Get-Same $m.Vtcm ($mine + $sumsAt) $share $words (40960 * $row + $share * $w))) { throw "$what`: thread $w, row $row`: the tap sums are not the model's." }
                [Array]::Copy($words, 2621440 + 40960 * $row + $share * $w, $m.Out, $bentOut + 40960 * $row + $share * $w, $share)
                foreach ($i in 0, 1, 2, 3, 4, 5, 6, 7, 9, 12, 13, 15) { $r[$i] = 0x5A5A5A5A }; [Array]::Fill($m.Vec, [int]0x5A5A5A5A)
                $m.At = $labels['hook_silu_end']; $t.Row = $row + 1
            }
            $t.At = $m.At; $t.Loops = $m.Loops; $t.Start = $m.Start
            # nothing outside this thread's part of fast memory was written
            foreach ($other in 0..3) { if ($other -ne $w -and !(Get-Same $m.Vtcm ($room * $other) $room $before ($room * $other))) { throw "$what`: thread $w wrote into thread $other's fast memory." } }
        }
    }
    foreach ($t in $threads) { if ($t.Row -ne 64) { throw "$what`: thread $($t.W) did $($t.Row) rows, not 64." } }
    # the whole output: each thread's word of the meeting, the model's words from byte 4,096, zero elsewhere (so no thread gave up: byte 176)
    $image = [byte[]]::new($outBytes); [Array]::Copy($words, 0, $image, 4096, $words.Length)
    foreach ($w in 0..3) { [Array]::Copy([BitConverter]::GetBytes([int]($largest[$w] + 1)), 0, $image, 1280 + 128 * $w, 4) }
    if (!(Get-Same $m.Out 0 $outBytes $image 0)) {
        $wrong = 0; for ($i = 0; $i -lt $outBytes; $i += 4) { $got = [BitConverter]::ToInt32($m.Out, $i); $want = [BitConverter]::ToInt32($image, $i); if ($got -ne $want) { if ($wrong -lt 5) { "byte $i`: got $got, want $want" }; $wrong++ } }
        throw "$what`: $wrong words are wrong."
    }
    "$what`: E=$exponent, threads' largest $($largest -join ','), $pauses pauses in the meeting, $($m.Ran) steps, $($words.Length / 4) of $($words.Length / 4) words equal to the model's, nothing else written"
}

Test-Threads $fixtureRows $fixtureWords @(0, 1, 2, 3) 'fixture'
$x = [float[]]::new(686080); $taps = [int[]]::new(655360); $bent = [int[]]::new(655360)
$top = ((Get-Largest $fixtureRows) | Measure-Object -Maximum).Maximum
foreach ($peak in 0..3) {
    $rows = [byte[]]$fixtureRows.Clone()
    # row 40 of the 67, the sixth channel of the thread's last 32: eight times the fixture's largest power of two
    [Array]::Copy([BitConverter]::GetBytes([uint32](($top + 3) -shl 23)), 0, $rows, 40960 * 40 + $share * $peak + $share - 108, 4)
    [Buffer]::BlockCopy($rows, 0, $x, 0, 2744320)
    $exponent = $plain::Run($x, $tables, $taps, $bent)
    $words = [byte[]]::new(5243008); [Buffer]::BlockCopy($taps, 0, $words, 0, 2621440); [Buffer]::BlockCopy($bent, 0, $words, 2621440, 2621440); [Array]::Copy([BitConverter]::GetBytes([int]$exponent), 0, $words, 5242880, 4)
    Test-Threads $rows $words ([int[]]@((($peak + 1) % 4), (($peak + 2) % 4), (($peak + 3) % 4), $peak)) "largest in thread $peak"
}
"convfour threads: all five runs equal to the model's"
