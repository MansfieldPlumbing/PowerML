#requires -Version 7.4
<#
.SYNOPSIS
The one new piece of chip code of New-MlphalfLibrary.ps1 -Projections, on the PC: the emitted row stage (N to fixed point), run step by step on the model's N, word
for word against the model's words. Every row and slice of block 0. No phone.
.DESCRIPTION
Experiment only. The folds that give N, the row step that gives the codes and f, E, P, and the two roles are not run here: the folds' tables are checked against the
model's N by New-RecurrentModel.ps1 -Fixture, the others are built and have run on the phone. The steps interpreted are the ones in the library (the builder's
-RowSteps), packets included; only the operations this stage uses are known, any other stops the run.
.EXAMPLE
./experiments/ring-stream/Test-Projections.ps1 -Fixture build/ring-stream/recurrent-fixture/projections -Steps build/ring-stream/project-row.clixml
#>
param([Parameter(Mandatory)][string]$Fixture, [Parameter(Mandatory)][string]$Steps,
    # every this many rows (1: all 64)
    [int]$Stride = 1,
    # the fixture and steps of -OutProj: 5 slices of 1,024 columns, f, E and P from the parameters
    [switch]$OutProj)
$ErrorActionPreference = 'Stop'; $Fixture = (Resolve-Path -LiteralPath $Fixture).Path
$st = @([Management.Automation.PSSerializer]::Deserialize([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Steps).Path)))
$labels = @{}; for ($k = 0; $k -lt $st.Count; $k++) { if ($st[$k].Op -eq 'label') { $labels[$st[$k].Name] = $k } }
$n = [IO.File]::ReadAllBytes("$Fixture/n.bin"); $row = $null; if (!$OutProj) { $row = [IO.File]::ReadAllBytes("$Fixture/row.bin") }
$slices = $OutProj ? 5 : 8; $tiles = $OutProj ? 32 : 64; $line_ = $OutProj ? 20480 : 65536; $slab = 128 * $tiles
$tables = [IO.File]::ReadAllBytes("$Fixture/check-tables.bin"); $expected = [IO.File]::ReadAllBytes("$Fixture/check-expected.bin")
# registers that New-MlphalfLibrary.ps1 sets: where the parameters, N, the output and f and E, P stand here (the top 4 bits pick the memory)
$mem = @{ 1 = [byte[]]::new(524288); 2 = [byte[]]::new(210176); 3 = [byte[]]::new(7229824) }
[Array]::Copy($tables, 0, $mem[2], 0, 210176)
# f at 2625536 and E, P at 2957568 from the output's start, as the row step leaves them; the result from 3035520
if (!$OutProj) { [Array]::Copy($row, 0, $mem[3], 2625536, 256); [Array]::Copy($row, 256, $mem[3], 2957568, 512) }
function S32([long]$v) { $v = $v -band 0xFFFFFFFFL; if ($v -ge 2147483648L) { $v - 4294967296L } else { $v } }
function F([long]$v) { [BitConverter]::Int32BitsToSingle([int](S32 $v)) }
function Bits([float]$f) { [long][BitConverter]::SingleToInt32Bits($f) -band 0xFFFFFFFFL }
$r = [long[]]::new(32); $v = [object[]]::new(32); foreach ($i in 0..31) { $v[$i] = [int[]]::new(32) }; $p = [bool[]]::new(4)
$done = 0; $wrong = 0
for ($slice = 0; $slice -lt $slices; $slice++) {
    # the slice's N as the folds leave it: tile after tile of 32 columns, 64 rows of 128 bytes
    for ($i = 0; $i -lt 64; $i++) { for ($j = 0; $j -lt $tiles; $j++) {
        $at = $OutProj ? 20480 * $i + 4096 * $slice + 128 * $j : ($slice -lt 5 ? 40960 * $i + 8192 * $slice + 128 * $j : 2621440 + 24576 * $i + 8192 * ($slice - 5) + 128 * $j)
        [Array]::Copy($n, $at, $mem[1], 8192 * $j + 128 * $i, 128) } }
    for ($line = 0; $line -lt 64; $line += $Stride) {
        $r[16] = $line; $r[17] = $slice; $r[18] = 0x20000000L; $r[21] = 0x30000000L; $r[22] = 0x10000000L
        $pc = 0; $loops = 0; $start = 0
        while ($pc -lt $st.Count) {
            $rw = [Collections.Generic.List[object]]::new(); $vw = [Collections.Generic.List[object]]::new(); $jump = -1; $end = $false; $stored = $null
            do {
                $s = $st[$pc]; $pc++; $d = [int]$s.d; $a = [int]$s.s; $b = [int]$s.t
                switch -CaseSensitive ($s.Op) {
                    'label' { }
                    'imm' { $rw.Add(@($d, ([long]$s.i -band 0xFFFFFFFFL))) }
                    'lo' { $x = [int]$s.x; $rw.Add(@($x, (($r[$x] -band 0xFFFF0000L) -bor [long]$s.i))) }
                    'hi' { $x = [int]$s.x; $rw.Add(@($x, (($r[$x] -band 0xFFFFL) -bor ([long]$s.i -shl 16)))) }
                    'add' { $rw.Add(@($d, (($r[$a] + $r[$b]) -band 0xFFFFFFFFL))) }
                    'addi' { $rw.Add(@($d, (($r[$a] + [long]$s.i) -band 0xFFFFFFFFL))) }
                    'sub' { $rw.Add(@($d, (($r[$a] - $r[$b]) -band 0xFFFFFFFFL))) }
                    'mpyi' { $rw.Add(@($d, (((S32 $r[$a]) * (S32 $r[$b])) -band 0xFFFFFFFFL))) }
                    'and' { $rw.Add(@($d, ($r[$a] -band $r[$b]))) }
                    'or' { $rw.Add(@($d, ($r[$a] -bor $r[$b]))) }
                    'asl-i' { $rw.Add(@($d, (($r[$a] -shl [int]$s.i) -band 0xFFFFFFFFL))) }
                    'lsr-i' { $rw.Add(@($d, ($r[$a] -shr [int]$s.i))) }
                    'max' { $rw.Add(@($d, ([Math]::Max([long](S32 $r[$a]), [long](S32 $r[$b])) -band 0xFFFFFFFFL))) }
                    'gtu' { $p[$d] = $r[$a] -gt $r[$b] }
                    'eq' { $p[$d] = $r[$a] -eq $r[$b] }
                    'jump-p' { if ($p[[int]$s.u]) { $jump = $labels[$s.Label] } }
                    'jump' { $jump = $labels[$s.Label] }
                    'sfmpy' { $rw.Add(@($d, (Bits ([float]([double](F $r[$a]) * [double](F $r[$b])))))) }
                    'conv-w2sf' { $rw.Add(@($d, (Bits ([float](S32 $r[$a]))))) }
                    'load' { $at = $r[$a] + [long]$s.Offset; $rw.Add(@($d, [long][BitConverter]::ToUInt32($mem[[int]($at -shr 28)], [int]($at -band 0x0FFFFFFF)))) }
                    'vload' { $at = $r[$a] + [long]$s.Offset; if ($at -band 127) { throw 'unaligned vload' }; $x = [int[]]::new(32); [Buffer]::BlockCopy($mem[[int]($at -shr 28)], [int]($at -band 0x0FFFFFFF), $x, 0, 128); $vw.Add(@($d, $x)) }
                    'vstore' { $at = $r[$a] + [long]$s.Offset; if ($at -band 127) { throw 'unaligned vstore' }; $stored = @($at, $b) }
                    'vsplat' { $x = [int[]]::new(32); [Array]::Fill($x, [int](S32 $r[$a])); $vw.Add(@($d, $x)) }
                    'vand' { $x = [int[]]::new(32); $y = $v[$a]; $z = $v[$b]; for ($l = 0; $l -lt 32; $l++) { $x[$l] = $y[$l] -band $z[$l] }; $vw.Add(@($d, $x)) }
                    'vadd-w' { $x = [int[]]::new(32); $y = $v[$a]; $z = $v[$b]; for ($l = 0; $l -lt 32; $l++) { $x[$l] = [int](S32 ([long]$y[$l] + $z[$l])) }; $vw.Add(@($d, $x)) }
                    'vsub-w' { $x = [int[]]::new(32); $y = $v[$a]; $z = $v[$b]; for ($l = 0; $l -lt 32; $l++) { $x[$l] = [int](S32 ([long]$y[$l] - $z[$l])) }; $vw.Add(@($d, $x)) }
                    'vasl-w' { $x = [int[]]::new(32); $y = $v[$a]; $by = [int]($r[$b] -band 31); for ($l = 0; $l -lt 32; $l++) { $x[$l] = $y[$l] -shl $by }; $vw.Add(@($d, $x)) }
                    # by a signed number of places in each lane; a negative number shifts the other way
                    'vasr-wv' { $x = [int[]]::new(32); $y = $v[$a]; $z = $v[$b]; for ($l = 0; $l -lt 32; $l++) { $by = (($z[$l] -band 63) -bxor 32) - 32; $x[$l] = $by -ge 0 ? $(if ($by -ge 32) { $y[$l] -shr 31 } else { $y[$l] -shr $by }) : $(if ($by -le -32) { 0 } else { $y[$l] -shl (-$by) }) }; $vw.Add(@($d, $x)) }
                    'vmpyo-w-h-rnd' { $x = [int[]]::new(32); $y = $v[$a]; $z = $v[$b]; for ($l = 0; $l -lt 32; $l++) { $x[$l] = [int][Math]::Min(2147483647L, (([long]$y[$l] * ($z[$l] -shr 16)) + 16384L) -shr 15) }; $vw.Add(@($d, $x)) }
                    'loop0-r' { $loops = $r[$a]; $start = $labels[$s.Label] }
                    'endloop0' { $end = $true }
                    default { throw "The PC check knows no $($s.Op)." }
                }
            } while ($s.Pack -eq 1)
            # a packet reads before it writes: a store takes the register as it was when the packet began
            if ($stored) { $x = [byte[]]::new(128); [Buffer]::BlockCopy($v[$stored[1]], 0, $x, 0, 128); [Array]::Copy($x, 0, $mem[[int]($stored[0] -shr 28)], [int]($stored[0] -band 0x0FFFFFFF), 128) }
            foreach ($one in $rw) { $r[$one[0]] = $one[1] }
            foreach ($one in $vw) { $v[$one[0]] = $one[1] }
            if ($jump -ge 0) { $pc = $jump } elseif ($end -and $loops -gt 1) { $loops--; $pc = $start }
        }
        for ($j = 0; $j -lt $slab; $j += 4) {
            $got = [BitConverter]::ToInt32($mem[3], 3035520 + $line_ * $line + $slab * $slice + $j); $want = [BitConverter]::ToInt32($expected, $line_ * $line + $slab * $slice + $j)
            if ($got -ne $want) { if ($wrong -lt 5) { "row $line slice $slice column $($j / 4): got $got, want $want" }; $wrong++ }
        }
        $done += $slab / 4
    }
    "slice $slice`: $done words so far, $wrong wrong"
}
if ($wrong) { throw "$wrong of $done words are wrong." }
"$($OutProj ? 'outproj' : 'projections') row stage: $done of $done words equal to the model's"
