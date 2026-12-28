#requires -Version 7.4
<#
.SYNOPSIS
Measures how long the matrix unit of a Hexagon V73 waits for weights of 8, 4 and 2 bits or 1: from fast memory, and streaming from main memory.

.DESCRIPTION
No model: constant pieces only. One thread does it all: it multiplies, and asks the copying engine for the next 1 MB of weights, always one block ahead.
A block of weights goes through the unit Passes times, each time for 64 more rows, before it is replaced: with more rows a block there is less to read for each multiply.
Every task runs twice: with two blocks that stay in fast memory, and with 64 blocks (64 MB) a size that lie in main memory and are read around and around.
Each block's sum enters a tally that depends on the order, so a block that came late or from the wrong place shows. The program counts the cycles it waits itself; that includes a few hundred a block for asking whether it is there.

.EXAMPLE
./New-FeedTest.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c
#>
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,[ValidateSet('c','sc','ubit','sbit')][string]$Load='c',[ValidateRange(1,5)][int]$Rounds=5,[switch]$BuildOnly,[string]$Again,[string]$Adb,[switch]$Busy,[string]$TwoBitFolder,[string]$SignedBitFolder)
$ErrorActionPreference='Stop'
if($Busy){
    if($Again -or $Load -ne 'c'){ throw '-Busy uses its own complete set of loads and cannot use -Again or -Load.' }
    & "$PSScriptRoot/New-FeedBusyProgram.ps1" -Out $Out -PowerML $PowerML -Rounds $Rounds -BuildOnly:$BuildOnly -Adb $Adb -TwoBitFolder $TwoBitFolder -SignedBitFolder $SignedBitFolder
    return
}
$ErrorActionPreference='Stop'; $PowerML=(Resolve-Path -LiteralPath $PowerML).Path; $null=New-Item -ItemType Directory -Force -Path $Out; $Out=(Resolve-Path -LiteralPath $Out).Path
. "$PSScriptRoot/LowBit.Common.ps1"
[int]$block=1048576; [int]$blocks=64; [int]$page=4194304; $at=@{Requests=512;Records=1024;Region=$block}; [int]$words=32768
$fast=@{Act=$page;Tables=$page+262144;Planes=$page+327680;Ring=$page+$block}
$layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=65536;ParameterBytes=4096;OutputBytes=[long]($at.Region+3*$blocks*$block);VtcmBytes=8388608L;PcmOffset=0;Samples=65536;ResidentPayloads=$true}
# The two words the pieces are made of, and the weights they mean
$made=@{b=@(0x01010101L,1,0xFFFFFFFFL,-1);n=@(0x11111111L,1,0xFFFFFFFFL,-1);c=@(0x55555555L,1,0xFFFFFFFFL,-1);sc=@(0x55555555L,1,0xFFFFFFFFL,-1);ubit=@(0xFFFFFFFFL,1,0L,0);sbit=@(0L,1,0xFFFFFFFFL,-1)}
$names='b','n',$Load

# ---- The tasks: 0 one more, 1 loop, 2 length, 3 multiplies a pass, 4 bytes a multiply, 5 passes, 6 blocks, 7 streaming, 8 first block of its size in main memory
$tasks=[Collections.Generic.List[object]]::new()
foreach($round in 1..$Rounds){ foreach($passes in 1,2,4,8){ foreach($s in 0..2){ foreach($stream in 0,1){ [int]$bytes=128*$bitsOf[$names[$s]]
    $tasks.Add([pscustomobject]@{Size=$s;Passes=$passes;Stream=$stream;Tiles=$block/$bytes;Blocks=2048/$passes;Words=[uint32[]]@(1,$s,($bytes-128),($block/$bytes),$bytes,$passes,(2048/$passes),$stream,($s*$blocks),0,0,0,0,0,0,0)}) } } } }
# Each block repeats four pieces of 256 bytes, each of one of the two weights: a load that took the wrong 256 bytes would change the sum
$random=[Random]::new(73); $pieces=[Collections.Generic.List[int[]]]::new(); while($pieces.Count -lt $blocks){ [int[]]$four=foreach($i in 0..3){ $random.Next(2) }; if(($four|Measure-Object -Sum).Sum -in 1..3){ $pieces.Add($four) } }

if(!$Again){
    . "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/PowerML.ResBlockRun.ps1"; . "$PowerML/src/jobs/PowerML.ResidentPayload.ps1"
    # ---- The program. The wrapper gives r18 fast memory, r20 the activations, r21 the tasks, r22 the tables, r23 what comes back.
    $masked={ param([int]$d,[int]$s,[int]$mask,[int]$shift) & $op @{Op='imm';d=$d;i=$mask}; & $op @{Op='and';d=$d;s=$s;t=$d}; & $op @{Op='asl-i';d=$d;s=$d;i=$shift} }
    # The stack: 48 cycles waited, 56 tally, 60 the last request, 64 the engine runs, 72 to 104 the task's words 0 to 8
    $word={ param([int]$n) 72+4*$n }
    # Sends one request of 1 MB: r1 its number, r2 from, r3 to. r4 and r5 are lost
    $count=@{Sent=0}
    $send={ $count.Sent++; [int]$n=$count.Sent; & $masked 4 1 3 6; & $op @{Op='add';d=4;s=4;t=23}; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $op @{Op='imm';d=5;i=0}; & $write 4 0 5; & $imm 5 (0x30000000L+$block); & $write 4 4 5; & $write 4 8 2; & $write 4 12 3; & $op @{Op='dccleana';s=4}; & $op @{Op='syncht'}; & $op @{Op='release-at';s=4}
        & $read 5 29 64; & $when 5 1 "feed_link_$n"; & $op @{Op='dmstart';s=4}; & $op @{Op='imm';d=5;i=1}; & $write 29 64 5; & $jump "feed_sent_$n"; & $label "feed_link_$n"; & $read 5 29 60; & $op @{Op='dmlink';s=5;t=4}; & $op @{Op='dmpoll';d=0}; & $label "feed_sent_$n"; & $write 29 60 4 }
    $idle={ & $op @{Op='dmwait';d=0}; & $op @{Op='imm';d=5;i=0}; & $write 29 64 5 }
    # Asks for block r1 of the task, into its half of the ring
    $ask={ & $masked 2 1 ($blocks-1) 0; & $read 3 29 (& $word 8); & $op @{Op='add';d=2;s=2;t=3}; & $op @{Op='asl-i';d=2;s=2;i=20}; & $op @{Op='add';d=2;s=2;t=23}; & $place 2 2 $at.Region; & $masked 3 1 1 20; & $op @{Op='add';d=3;s=3;t=18}; & $place 3 3 $fast.Ring; & $send }
    $clock={ & $op @{Op='hwticks';d=24}; & $op @{Op='upcycle';d=26} }

    & $label 'connected_job'; & $enter 128; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}; & $op @{Op='imm';d=5;i=0}; & $write 29 64 5
    & $place 0 18 $fast.Tables; & $op @{Op='addi';d=1;s=22;i=0}; & $imm 2 4096; & $copy; & $place 0 18 $fast.Act; & $op @{Op='addi';d=1;s=20;i=0}; & $imm 2 4096; & $copy
    # Main memory: each block is made in fast memory and copied out
    & $op @{Op='imm';d=19;i=0}; & $label 'feed_fill'; & $place 6 18 $fast.Ring; & $op @{Op='asl-i';d=7;s=19;i=4}; & $op @{Op='add';d=7;s=7;t=21}; & $place 7 7 $words; foreach($q in 0..3){ & $read (8+$q) 7 (4*$q) }; & $imm 12 ($block/1024)
    & $label 'feed_fill_kilobyte'; foreach($q in 0..3){ & $op @{Op='imm';d=13;i=64}; & $op @{Op='loop0-r';s=13;Label="feed_fill_$q"}; & $label "feed_fill_$q"; & $write 6 0 (8+$q); & $op @{Op='addi';d=6;s=6;i=4}; & $op @{Op='endloop0'} }
    & $op @{Op='addi';d=12;s=12;i=-1}; & $when 12 0 'feed_filled'; & $jump 'feed_fill_kilobyte'; & $label 'feed_filled'; & $op @{Op='syncht'}
    & $op @{Op='addi';d=1;s=19;i=0}; & $place 2 18 $fast.Ring; & $op @{Op='asl-i';d=3;s=19;i=20}; & $op @{Op='add';d=3;s=3;t=23}; & $place 3 3 $at.Region; & $send; & $idle
    & $op @{Op='addi';d=19;s=19;i=1}; & $when 19 (3*$blocks) 'feed_ready'; & $jump 'feed_fill'; & $label 'feed_ready'

    & $op @{Op='addi';d=16;s=21;i=0}; & $place 17 23 $at.Records
    & $label 'feed_task'; & $read 1 16 0; & $when 1 0 'feed_end'; foreach($n in 0..8){ & $read 1 16 (4*$n); & $write 29 (& $word $n) 1 }; & $read 20 16 24
    & $op @{Op='imm';d=4;i=0}; & $op @{Op='imm';d=5;i=0}; & $op @{Op='store-d';s=29;t=4;Offset=48}; & $write 29 56 4; & $op @{Op='imm';d=19;i=0}
    & $clock; & $op @{Op='imm';d=1;i=0}; & $ask; & $op @{Op='imm';d=1;i=1}; & $ask; & $read 1 29 (& $word 7); & $when 1 1 'feed_block'; & $idle; & $clock      # blocks that stay are there before the clock starts
    & $label 'feed_block'; & $read 1 29 (& $word 7); & $when 1 0 'feed_landed'
    & $op @{Op='upcycle';d=8}; & $masked 4 19 3 6; & $op @{Op='add';d=4;s=4;t=23}; & $op @{Op='addi';d=4;s=4;i=$at.Requests}; & $imm 7 4194304
    & $label 'feed_look'; & $op @{Op='dmpoll';d=0}; & $op @{Op='dcinva';s=4}; & $op @{Op='syncht'}; & $read 2 4 4; & $op @{Op='lsr-i';d=2;s=2;i=31}; & $when 2 1 'feed_here'; & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'feed_lost'; & $op @{Op='pause';i=8}; & $jump 'feed_look'
    & $label 'feed_here'; & $op @{Op='upcycle';d=2}; & $op @{Op='sub-d';d=8;s=8;t=2}; & $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='sub-d';d=2;s=2;t=8}; & $op @{Op='store-d';s=29;t=2;Offset=48}
    & $label 'feed_landed'; & $read 7 29 (& $word 5)
    & $label 'feed_pass'; & $masked 12 19 1 20; & $op @{Op='add';d=12;s=12;t=18}; & $place 12 12 $fast.Ring; & $place 10 18 $fast.Act; & $op @{Op='imm';d=11;i=31}; & $read 13 29 (& $word 2); & $read 4 29 (& $word 3); & $read 3 29 (& $word 4); & $read 5 29 (& $word 1)
    & $op @{Op='mxclracc'}; & $when 5 1 'feed_n'; & $when 5 2 'feed_third'
    $multiply={ param([string]$name,[string]$with) & $op @{Op='loop0-r';s=4;Label=$name}; & $label $name; & $op @{Op=$with;s=10;t=11;u=12;v=13}; & $op @{Op='add';d=12;s=12;t=3}; & $op @{Op='endloop0'} }
    & $multiply 'feed_b_one' 'mxmpy-w8a8-cm'; & $jump 'feed_sum'; & $label 'feed_n'; & $multiply 'feed_n_one' 'mxmpy-w4a8-cm'; & $jump 'feed_sum'; & $label 'feed_third'; & $multiply 'feed_third_one' 'mxmpy-w4a8-cm'
    & $label 'feed_sum'; & $op @{Op='imm';d=11;i=0}; & $place 6 18 $fast.Tables; & $place 9 18 $fast.Planes; & $op @{Op='bias-mxmem2';s=6}; & $op @{Op='mxmem-after-retain-ub';s=9;t=11}; & $read 5 9 0; & $op @{Op='syncht'}
    & $op @{Op='addi';d=7;s=7;i=-1}; & $when 7 0 'feed_passed'; & $jump 'feed_pass'
    & $label 'feed_passed'; & $read 1 29 56; & $op @{Op='asl-i';d=2;s=1;i=1}; & $op @{Op='add';d=1;s=1;t=2}; & $op @{Op='add';d=1;s=1;t=5}; & $write 29 56 1
    & $read 1 29 (& $word 7); & $when 1 0 'feed_asked'; & $op @{Op='addi';d=1;s=19;i=2}; & $op @{Op='gtu';d=0;s=20;t=1}; & $op @{Op='jump-p';u=0;Label='feed_ask'}; & $jump 'feed_asked'; & $label 'feed_ask'; & $ask; & $label 'feed_asked'
    & $op @{Op='addi';d=19;s=19;i=1}; & $op @{Op='gtu';d=0;s=20;t=19}; & $op @{Op='jump-p';u=0;Label='feed_block'}
    & $op @{Op='upcycle';d=2}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub-d';d=2;s=2;t=26}; & $op @{Op='sub-d';d=0;s=0;t=24}; & $op @{Op='store-d';s=17;t=0;Offset=8}; & $op @{Op='store-d';s=17;t=2;Offset=16}
    & $op @{Op='load-d';d=2;s=29;Offset=48}; & $op @{Op='store-d';s=17;t=2;Offset=24}; & $read 1 29 56; & $write 17 32 1; & $write 17 36 19; & $op @{Op='imm';d=1;i=1}; & $write 17 0 1
    & $read 1 29 64; & $when 1 0 'feed_next'; & $idle; & $label 'feed_next'; & $op @{Op='addi';d=16;s=16;i=64}; & $op @{Op='addi';d=17;s=17;i=64}; & $jump 'feed_task'
    & $label 'feed_lost'; & $op @{Op='imm';d=1;i=2}; & $write 17 0 1; & $write 17 36 19      # a block that never came: the rest is left out
    & $label 'feed_end'; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $write 23 44 0; & $leave

    $folder="$Out/feed-$Load-$(Get-Date -Format HHmmss)"; $null=New-Item -ItemType Directory -Force -Path $folder; Save-LowBitLibrary $j.ToArray() $layout $Load $folder; $folder
    [byte[]]$list=[byte[]]::new($layout.WeightBytes); for([int]$n=0;$n -lt $tasks.Count;$n++){ [Buffer]::BlockCopy($tasks[$n].Words,0,$list,64*$n,64) }
    foreach($s in 0..2){ $pair=$made[$names[$s]]; foreach($b in 0..($blocks-1)){ foreach($q in 0..3){ [BitConverter]::GetBytes([uint32]($pieces[$b][$q] ? $pair[0] : $pair[2])).CopyTo($list,$words+16*($s*$blocks+$b)+4*$q) } } }; [IO.File]::WriteAllBytes("$folder/weights.bin",$list)
    [byte[]]$acts=[byte[]]::new($layout.InputBytes); [Array]::Fill($acts,[byte]1); [IO.File]::WriteAllBytes("$folder/activations.bin",$acts)
    # The column table: 32 scales, half precision, that keep bits 11 and up of a sum, then 32 offsets of 0
    [byte[]]$tables=[byte[]]::new($layout.ParameterBytes); for([int]$column=0;$column -lt 32;$column++){ [BitConverter]::GetBytes([uint32](13 -shl 10)).CopyTo($tables,4*$column) }; [IO.File]::WriteAllBytes("$folder/tables.bin",$tables)
    if($BuildOnly){ return }
    [byte[]]$got=Invoke-LowBitRun $folder $PowerML $Adb }
else{ $folder=$Again; [byte[]]$got=[IO.File]::ReadAllBytes((Get-ChildItem "$Again/device-pcm*").FullName) }

# ---- What came back
Import-Module "$PSScriptRoot/Feed.Oracle.psm1" -Force
[byte[]]$fixtureWeights=$null
if(Test-Path -LiteralPath "$folder/weights.bin"){ $fixtureWeights=[IO.File]::ReadAllBytes("$folder/weights.bin") }
elseif(!$Again){ throw 'The generated weight fixture is missing.' }
else { Write-Warning 'Historical replay has no weights.bin; only the original seeded tally can be checked.' }
$kept=@{}; $rows=for([int]$n=0;$n -lt $tasks.Count;$n++){ $task=$tasks[$n]; [int]$r=$at.Records+64*$n; [string]$same="$($task.Size) $($task.Stream) $($task.Blocks)"
    if(!$kept.ContainsKey($same)){ $pair=$made[$names[$task.Size]]; [long]$tally=0; for([int]$b=0;$b -lt $task.Blocks;$b++){ [int[]]$four=$pieces[($task.Stream ? $b%$blocks : $b%2)]; [int]$ones=($four[0]+$four[1]+$four[2]+$four[3]); [long]$sum=$task.Tiles*8*($ones*$pair[1]+(4-$ones)*$pair[3]); $tally=($tally*3+(($sum -shr 11) -band 255)*0x01010101L) -band 0xFFFFFFFFL }
        if($null -ne $fixtureWeights){
            $decoded=Get-FeedExpectedTally -Load $Load -Weights $fixtureWeights -Size $task.Size -Tiles $task.Tiles -Blocks $task.Blocks -Stream ([bool]$task.Stream)
            if($decoded -ne $tally){ throw "Packed fixture disagrees with the historical tally for $same." }
        }; $kept[$same]=$tally }
    [double]$ticks=[BitConverter]::ToInt64($got,$r+8); [double]$cycles=[BitConverter]::ToInt64($got,$r+16); [double]$many=[double]$task.Tiles*$task.Passes*$task.Blocks; [double]$seconds=$ticks/19.2e6
    [pscustomobject]@{Key="$($task.Passes) $($task.Size) $($task.Stream)";Right=[BitConverter]::ToInt32($got,$r) -eq 1 -and [BitConverter]::ToInt32($got,$r+36) -eq $task.Blocks -and [BitConverter]::ToUInt32($got,$r+32) -eq $kept[$same];Blocks=$task.Blocks
        Rate=$many/$seconds/1e6;Cycles=$cycles/$many;Waited=100*[BitConverter]::ToInt64($got,$r+24)/$cycles;Read=$task.Stream*[double]$task.Blocks*$block/$seconds/1e9;Clock=$cycles/$seconds/1e6;Ms=1000*$seconds} }
$rows|Export-Csv -LiteralPath "$folder/rows.csv"
$hashes=@{}
foreach($file in 'rows.csv','weights.bin','activations.bin','tables.bin','libkokoro_generator_tail_skel.so'){
    $path=Join-Path $folder $file
    if(Test-Path -LiteralPath $path){ $hashes[$file]=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
}
[pscustomobject]@{
    Schema='PowerML.FeedResults/1'; Load=$Load; Rounds=$Rounds; Replay=[bool]$Again
    ScriptSha256=(Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
    OracleSha256=(Get-FileHash -LiteralPath "$PSScriptRoot/Feed.Oracle.psm1" -Algorithm SHA256).Hash
    ResultSha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($got))
    Files=$hashes
}|Export-Clixml -LiteralPath "$folder/feed-results.clixml"
"Tasks right: $(@($rows|Where-Object Right).Count) of $($rows.Count), $(($rows|Measure-Object Blocks -Sum).Sum) blocks, every block's sum in order. $Rounds rounds; a task took $([int]($rows|Measure-Object Ms -Minimum).Minimum) to $([int]($rows|Measure-Object Ms -Maximum).Maximum) ms"
'{0,-12} {1,5}  {2,-12} {3,-24} {4,7}  {5,-20} {6,5}  {7}' -f 'load','rows','weights from','million multiplies/s','cycles','waited, % of time','GB/s','MHz'
$middle={ param([double[]]$v) $v=$v|Sort-Object; $v[[int][Math]::Floor($v.Length/2)] }
foreach($g in $rows|Group-Object Key){ [int[]]$p=$g.Name -split ' '; '{0,-12} {1,5}  {2,-12} {3,-24} {4,7:0.00}  {5,-20} {6,5:0.0}  {7:0} to {8:0}' -f "weight.$($names[$p[1]])",(64*$p[0]),($p[2] ? 'main memory' : 'fast memory'),('{0:0.0} (slowest {1:0.0})' -f (& $middle $g.Group.Rate),($g.Group.Rate|Measure-Object -Minimum).Minimum),(& $middle $g.Group.Cycles),($p[2] ? ('{0:0.0} (most {1:0.0})' -f (& $middle $g.Group.Waited),($g.Group.Waited|Measure-Object -Maximum).Maximum) : '-'),(& $middle $g.Group.Read),($g.Group.Clock|Measure-Object -Minimum).Minimum,($g.Group.Clock|Measure-Object -Maximum).Maximum }
