#requires -Version 7.4
<#
.SYNOPSIS
Checks the matrix unit's small-weight loads with random numbers: random weights, random activations from 0 to 255, every output compared with plain arithmetic on the PC.

.DESCRIPTION
One case is 64 rows of 32 x Depth inputs times 32 outputs: Depth multiplies add up in the unit, and the 2,048 sums come back whole, as four bytes that hold their lowest 31 bits.
Each case takes its own stretch of random bytes. weight.b and weight.n run beside the load under test in the same program.
The last cases add up the largest numbers there are, again and again, past 2^31: what the unit gives there is printed, not judged.
-Hot keeps the matrix unit busy for that many seconds before the cases, so that the chip has slowed down; its clock is printed for the cases.

.EXAMPLE
./New-LowBitCheck.ps1 -Out ../../build/low-bit -PowerML ../.. -Load c -Seed 1
#>
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,[ValidateSet('c','sc','ubit','sbit')][string]$Load='c',[int]$Seed=1,[ValidateRange(0,30)][int]$Hot=0,[switch]$BuildOnly,[string]$Again,[string]$Adb)
$ErrorActionPreference='Stop'; $PowerML=(Resolve-Path -LiteralPath $PowerML).Path; $null=New-Item -ItemType Directory -Force -Path $Out; $Out=(Resolve-Path -LiteralPath $Out).Path
[int]$page=4194304; [int]$most=200; [int]$planes=4; [int]$each=2048*$planes; $at=@{Records=1024;Sums=16384}; [int]$actTiles=512; [int]$weightAt=16384; [int]$weightBytes=524288
$fast=@{Act=$page;Weights=$page+1572864;Tables=$page+2621440;Planes=$page+2686976}
$layout=[ordered]@{Tiles=1;InputBytes=2048*($actTiles+1);WeightBytes=$weightAt+$weightBytes+2048;ParameterBytes=4096;OutputBytes=[long]($at.Sums+$most*$each);VtcmBytes=8388608L;PcmOffset=0;Samples=($at.Sums+$most*$each)/2;ResidentPayloads=$true}
$names='b','n',$Load
. "$PSScriptRoot/LowBit.Common.ps1"; $lengths=foreach($n in $names){ 128*$bitsOf[$n]-128 }

# ---- The numbers: 512 blocks of random activations and one of 255s; 512 KB of random weights, then 1 KB each of the largest and the smallest 8-bit weight
$random=[Random]::new($Seed); [byte[]]$acts=[byte[]]::new($layout.InputBytes); $random.NextBytes($acts); for([int]$i=2048*$actTiles;$i -lt $acts.Length;$i++){ $acts[$i]=255 }
[byte[]]$weights=[byte[]]::new($weightBytes+2048); $random.NextBytes($weights); for([int]$i=0;$i -lt 1024;$i++){ $weights[$weightBytes+$i]=127; $weights[$weightBytes+1024+$i]=128 }

# ---- The cases, 16 words each: 0 one more, 1 loop (0 weight.b, 1 weight.n, 2 the third), 2 length, 3 depth, 4 and 5 where, 6 and 7 steps from one multiply to the next, 8 0 or seconds to keep busy instead
$cases=[Collections.Generic.List[object]]::new()
$case={ param([int]$Which,[int]$Depth,[int]$Act,[int]$Weight,[int]$ActStep,[int]$WeightStep,[int]$Busy=0) $cases.Add([pscustomobject]@{Which=$Which;Depth=$Depth;Act=$Act;Weight=$Weight;Limit=$ActStep -eq 0;Busy=$Busy;Words=[uint32[]]@(1,$Which,$lengths[$Which],$Depth,$Act,$Weight,$ActStep,$WeightStep,$Busy,0,0,0,0,0,0,0)}) }
$some={ param([int]$Which,[int]$Depth) [int]$bytes=128*$bitsOf[$names[$Which]]; & $case $Which $Depth (2048*$random.Next($actTiles-$Depth+1)) ($bytes*$random.Next([int][Math]::Floor($weightBytes/$bytes)-$Depth+1)) 2048 $bytes }
if($Hot){ & $case 0 1000 0 0 0 0 $Hot }
foreach($depth in 1,2,4,8,16,32,64,128,256,512){ foreach($n in 1..12){ & $some 2 $depth } }
foreach($depth in 1,8,64,512){ foreach($n in 1..4){ & $some 0 $depth; & $some 1 $depth } }
# 32 x 127 x 255 = 1,036,320 a multiply: 2,072 stay below 2^31, 2,073 do not. 32 x -128 x 255: 2,056 stay above -2^31, 2,057 do not
foreach($times in 1000,2072,2073,4200){ & $case 0 $times (2048*$actTiles) $weightBytes 0 0 }; foreach($times in 1000,2056,2057,4200){ & $case 0 $times (2048*$actTiles) ($weightBytes+1024) 0 0 }
if($cases.Count -ge $most){ throw "Too many cases: $($cases.Count)." }

if(!$Again){
    . "$PowerML/Invoke-HexagonDevelopment.ps1"; . "$PowerML/src/jobs/Kokoro.ResBlockRun.ps1"; . "$PowerML/src/jobs/Kokoro.ResidentPayload.ps1"
    # ---- The program. The wrapper gives r18 fast memory, r20 the activations, r21 the cases and weights, r22 the tables, r23 what comes back.
    & $label 'connected_job'; & $enter 0; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=0}
    & $place 0 18 $fast.Tables; & $op @{Op='addi';d=1;s=22;i=0}; & $imm 2 4096; & $copy
    & $place 0 18 $fast.Act; & $op @{Op='addi';d=1;s=20;i=0}; & $imm 2 $layout.InputBytes; & $copy; & $place 0 18 $fast.Weights; & $place 1 21 $weightAt; & $imm 2 ($weightBytes+2048); & $copy
    & $op @{Op='addi';d=16;s=21;i=0}; & $place 17 23 $at.Records; & $place 19 23 $at.Sums; & $op @{Op='syncht'}
    & $label 'check_next'; & $read 1 16 0; & $when 1 0 'check_end'; & $op @{Op='hwticks';d=24}; & $op @{Op='upcycle';d=26}; & $op @{Op='mxclracc'}
    & $label 'check_again'; & $read 1 16 16; & $place 10 18 $fast.Act; & $op @{Op='add';d=10;s=10;t=1}; & $read 1 16 20; & $place 12 18 $fast.Weights; & $op @{Op='add';d=12;s=12;t=1}
    & $op @{Op='imm';d=11;i=31}; & $read 13 16 8; & $read 4 16 12; & $read 2 16 24; & $read 3 16 28; & $read 5 16 4; & $when 5 1 'check_n'; & $when 5 2 'check_third'
    $multiply={ param([string]$name,[string]$with) & $op @{Op='loop0-r';s=4;Label=$name}; & $label $name; & $op @{Op=$with;s=10;t=11;u=12;v=13}; & $op @{Op='add';d=10;s=10;t=2}; & $op @{Op='add';d=12;s=12;t=3}; & $op @{Op='endloop0'} }
    & $multiply 'check_b_one' 'mxmpy-w8a8-cm'; & $jump 'check_sums'; & $label 'check_n'; & $multiply 'check_n_one' 'mxmpy-w4a8-cm'; & $jump 'check_sums'; & $label 'check_third'; & $multiply 'check_third_one' 'mxmpy-w4a8-cm'
    & $label 'check_sums'; & $op @{Op='imm';d=11;i=0}; & $place 8 18 $fast.Tables; & $place 9 18 $fast.Planes
    foreach($p in 0..($planes-1)){ & $op @{Op='addi';d=6;s=8;i=(256*$p)}; & $op @{Op='bias-mxmem2';s=6}; & $op @{Op='addi';d=7;s=9;i=(2048*$p)}; & $op @{Op='mxmem-after-retain-ub';s=7;t=11} }
    & $read 5 7 2044; & $op @{Op='syncht'}
    & $read 1 16 32; & $when 1 0 'check_over'; & $imm 2 19200000; & $op @{Op='mpyi';d=1;s=1;t=2}; & $op @{Op='hwticks';d=2}; & $op @{Op='sub';d=2;s=2;t=24}; & $op @{Op='gtu';d=0;s=1;t=2}; & $op @{Op='jump-p';u=0;Label='check_again'}
    & $label 'check_over'; & $op @{Op='upcycle';d=2}; & $op @{Op='hwticks';d=0}; & $op @{Op='sub-d';d=2;s=2;t=26}; & $op @{Op='sub-d';d=0;s=0;t=24}; & $op @{Op='store-d';s=17;t=0;Offset=8}; & $op @{Op='store-d';s=17;t=2;Offset=16}; & $op @{Op='imm';d=1;i=1}; & $write 17 0 1
    & $op @{Op='addi';d=0;s=19;i=0}; & $place 1 18 $fast.Planes; & $imm 2 $each; & $copy
    & $op @{Op='addi';d=16;s=16;i=64}; & $op @{Op='addi';d=17;s=17;i=64}; & $place 19 19 $each; & $jump 'check_next'
    & $label 'check_end'; & $op @{Op='hwticks';d=0}; & $op @{Op='store-d';s=23;t=0;Offset=8}; & $op @{Op='imm';d=0;i=1}; & $write 23 44 0; & $leave
    $folder="$Out/check-$Load-$Seed$($Hot ? '-hot' : '')-$(Get-Date -Format HHmmss)"; $null=New-Item -ItemType Directory -Force -Path $folder
    Save-LowBitLibrary $j.ToArray() $layout $Load $folder; $folder
    [byte[]]$list=[byte[]]::new($layout.WeightBytes); for([int]$n=0;$n -lt $cases.Count;$n++){ [Buffer]::BlockCopy($cases[$n].Words,0,$list,64*$n,64) }; $weights.CopyTo($list,$weightAt); [IO.File]::WriteAllBytes("$folder/weights.bin",$list); [IO.File]::WriteAllBytes("$folder/activations.bin",$acts)
    # A column table a plane: 32 scales, half precision, that keep bits 0, 8, 16 or 23 and up, then 32 offsets of 0
    [byte[]]$tables=[byte[]]::new($layout.ParameterBytes); [int]$p=0; foreach($e in 24,16,8,1){ for([int]$column=0;$column -lt 32;$column++){ [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($tables,256*$p+4*$column) }; $p++ }; [IO.File]::WriteAllBytes("$folder/tables.bin",$tables)
    if($BuildOnly){ return }
    [byte[]]$got=Invoke-LowBitRun $folder $PowerML $Adb }
else{ $folder=$Again; [byte[]]$got=[IO.File]::ReadAllBytes((Get-ChildItem "$Again/device-pcm*").FullName) }

# ---- Plain arithmetic, from what the codes mean and the order they lie in
if(!('LowBitPlain' -as [type])){ Add-Type -TypeDefinition @'
public static class LowBitPlain {
    // Where the code for input i of output o lies in one block of 32 x 32, counted in codes
    static int Place(int bits,int o,int i){ switch(bits){
        case 8: return 128*(i/4)+4*o+i%4;
        case 4: return 256*(i/8)+8*o+2*(i%4)+(i%8)/4;
        case 2: return 512*(i/16)+16*o+4*(i%4)+(i%16)/4;
        default: return 32*o+8*(i%4)+i/4; } }
    static int Value(string load,int code){ switch(load){
        case "b": return (sbyte)code; case "n": return code>7?code-16:code; case "c": return code>1?code-4:code;
        case "sc": return new[]{2,1,-2,-1}[code]; case "ubit": return code; case "sbit": return 1-2*code; } throw new System.Exception(load); }
    // The sums of one case, 32 for each of 64 rows; row r, input i of a block of activations at 32 r + i
    public static long[] Sums(string load,int bits,byte[] acts,int act,int actStep,byte[] weights,int weight,int weightStep,int depth){
        long[] sums=new long[2048]; int[] w=new int[1024]; int mask=(1<<bits)-1;
        for(int d=0;d<depth;d++){ int from=weight+d*weightStep, a=act+d*actStep;
            for(int o=0;o<32;o++) for(int i=0;i<32;i++){ int bit=Place(bits,o,i)*bits; w[32*o+i]=Value(load,(weights[from+bit/8]>>(bit%8))&mask); }
            for(int r=0;r<64;r++) for(int o=0;o<32;o++){ int s=0; for(int i=0;i<32;i++) s+=acts[a+32*r+i]*w[32*o+i]; sums[32*r+o]+=s; } }
        return sums; }
    // What came back for one case: output o of row r at 128 (r/4) + 4 o + r%4 of each plane, bits 0 to 30 with a sign
    public static long[] Got(byte[] got,int from){ long[] s=new long[2048]; for(int r=0;r<64;r++) for(int o=0;o<32;o++){ int k=from+128*(r/4)+4*o+r%4;
        long v=got[k]|((long)got[k+2048]<<8)|((long)got[k+4096]<<16)|((long)(got[k+6144]>>1)<<24); if((v&0x40000000)!=0) v-=0x80000000L; s[32*r+o]=v; } return s; } }
'@ }
$rows=for([int]$n=0;$n -lt $cases.Count;$n++){ $c=$cases[$n]; if($c.Busy){ continue }; [string]$name=$names[$c.Which]; [int]$bits=$bitsOf[$name]; [int]$r=$at.Records+64*$n
    [long[]]$want=[LowBitPlain]::Sums($name,$bits,$acts,$c.Act,[int]$c.Words[6],$weights,$c.Weight,[int]$c.Words[7],$c.Depth); [long[]]$have=[LowBitPlain]::Got($got,$at.Sums+$n*$each); [int]$wrong=0; [int]$apart=0; [long]$largest=0
    for([int]$i=0;$i -lt 2048;$i++){ if($want[$i] -ne $have[$i]){ $wrong++ }; $largest=[Math]::Max($largest,[Math]::Abs($want[$i])); if(($want[$i]-$have[$i])%2147483648L){ $apart++ } }
    [pscustomobject]@{Load=$name;Depth=$c.Depth;Limit=$c.Limit;Ran=[BitConverter]::ToInt32($got,$r) -eq 1;Wrong=$wrong;Apart=$apart;Largest=$largest;Want=$want[0];Have=$have[0];MHz=[BitConverter]::ToInt64($got,$r+16)/([BitConverter]::ToInt64($got,$r+8)/19.2)} }
$rows|ConvertTo-Json|Set-Content "$folder/checked.json"; $plain=@($rows|Where-Object{ !$_.Limit })
"Seed $Seed$($Hot ? ", after $Hot seconds of matrix work" : ''), clock for the larger cases: $([int]($plain|Where-Object Depth -ge 128|Measure-Object MHz -Minimum).Minimum) to $([int]($plain|Where-Object Depth -ge 128|Measure-Object MHz -Maximum).Maximum) MHz. Cases that ran: $(@($rows|Where-Object Ran).Count) of $($rows.Count)"
foreach($g in $plain|Group-Object Load){ "weight.{0,-5} {1,4} cases, depths {2}: {3,7} outputs compared, {4} wrong, largest sum {5}" -f $g.Name,$g.Count,(($g.Group.Depth|Sort-Object -Unique) -join ' '),(2048*$g.Count),($g.Group|Measure-Object Wrong -Sum).Sum,($g.Group|Measure-Object Largest -Maximum).Maximum }
foreach($g in $plain|Where-Object Wrong|Group-Object Load,Depth){ "  wrong at $($g.Name): $(($g.Group|Measure-Object Wrong -Sum).Sum) of $(2048*$g.Count), for instance $($g.Group[0].Have) for $($g.Group[0].Want)" }
foreach($l in $rows|Where-Object Limit){ "limit: weight.$($l.Load), $($l.Depth) multiplies: true sum $($l.Want), came back $($l.Have), $($l.Wrong) of 2048 differ, $($l.Apart) by something else than whole 2^31" }
