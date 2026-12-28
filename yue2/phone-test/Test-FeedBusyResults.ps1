#requires -Version 7.4
<#
.SYNOPSIS
Verifies a captured feed contention result against the deterministic host fixture.
.DESCRIPTION
Reads local files only. All signed sums, counters and pacing are checked before
any timing summary is returned. A five-round capture gives the intended report.
#>
param(
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$ResultPath,
    [ValidateRange(1,5)][int]$Rounds=5
)
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/Feed.BusyFixture.psm1" -Force
$fixture=New-FeedBusyFixture -Rounds $Rounds
$Folder=(Resolve-Path -LiteralPath $Folder).Path
$ResultPath=(Resolve-Path -LiteralPath $ResultPath).Path
foreach($item in @(
    @{Name='weights.bin';Bytes=$fixture.Weights},
    @{Name='activations.bin';Bytes=$fixture.Activations},
    @{Name='tables.bin';Bytes=$fixture.Tables}
)){
    $path=Join-Path $Folder $item.Name
    if(!(Test-Path -LiteralPath $path -PathType Leaf)){throw "Missing fixture file $path."}
    $actual=[IO.File]::ReadAllBytes($path)
    if($actual.Length -ne $item.Bytes.Length -or
       [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($actual)) -ne
       [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($item.Bytes))){
        throw "The $($item.Name) fixture does not match the declared rounds."
    }
}

# Each group contains 64 identical activation rows. Decode the packed weights
# independently for each output column, then construct all four output planes.
$expected=@{}
foreach($size in 0..4){foreach($group in 0..($size -eq 4 ? 4 : 0)){
    [long[]]$columns=Get-FeedBusyExpected -Fixture $fixture -Size $size -Group $group
    [byte[]]$planes=[byte[]]::new(8192)
    for($row=0;$row -lt 64;$row++){for($o=0;$o -lt 32;$o++){
        [long]$v=$columns[$o]
        if($v -lt -1073741824L -or $v -gt 1073741823L){throw 'Expected sum exceeds the signed 31-bit result range.'}
        $at=128*[int][Math]::Floor($row/4)+4*$o+$row%4
        for($p=0;$p -lt 3;$p++){$planes[$at+2048*$p]=[byte](($v -shr (8*$p)) -band 255)}
        $planes[$at+6144]=[byte]((($v -shr 24) -band 127) -shl 1)
    }}
    $expected["$size/$group"]=$planes
}}

$tallies=@{}
foreach($size in 0..4){
    $tallies[$size]=Get-FeedBusyTally -Fixture $fixture -Size $size -Blocks 2048 -Stream $true
}
$file=[IO.File]::OpenRead($ResultPath)
try{
    if($file.Length -ne $fixture.CaptureBytes){throw "Result has $($file.Length) bytes, expected $($fixture.CaptureBytes)."}
    [byte[]]$header=[byte[]]::new($fixture.StatusOffset+128*$fixture.Tasks.Count)
    $file.ReadExactly($header)
    if([BitConverter]::ToInt32($header,44) -ne 1){throw 'The result did not reach its completion marker.'}
    $rows=[Collections.Generic.List[object]]::new()
    for($n=0;$n -lt $fixture.Tasks.Count;$n++){
        $task=$fixture.Tasks[$n]; $r=$fixture.VerifyOffset+64*$n; $s=$fixture.StatusOffset+128*$n
        if([BitConverter]::ToInt32($header,$r) -ne 1 -or
           [BitConverter]::ToUInt32($header,$r+32) -ne $tallies[$task.Size] -or
           [BitConverter]::ToInt32($header,$r+36) -ne $task.Blocks -or
           [BitConverter]::ToInt32($header,$s) -ne 1 -or
           [BitConverter]::ToInt32($header,$s+4) -ne $task.Mode -or
           [BitConverter]::ToUInt64($header,$s+72) -ne 0 -or
           [BitConverter]::ToUInt64($header,$s+80) -ne 2048L*$task.GroupCount*$task.Blocks){throw "Task $n did not verify every sum."}
        [double]$ticks=[BitConverter]::ToInt64($header,$r+8)
        [double]$cycles=[BitConverter]::ToInt64($header,$r+16)
        [double]$wait=[BitConverter]::ToInt64($header,$r+24)
        [double]$ops=[double]$task.Tiles*$task.Blocks
        if($ticks -le 0 -or $cycles -le 0 -or $wait -lt 0 -or $wait -gt $cycles -or
           [BitConverter]::ToUInt64($header,$s+64) -ne $ops){throw "Task $n has invalid timing or HMX count."}
        for($worker=0;$worker -lt 4;$worker++){
            [double]$made=[BitConverter]::ToUInt64($header,$s+32+8*$worker)
            $want=if($task.Mode -in 1,4,5){$ops}else{0}
            if($made -ne $want){throw "Task $n worker $worker produced $made tiles, expected $want."}
        }
        [double]$read=[BitConverter]::ToUInt64($header,$s+8)
        [double]$write=[BitConverter]::ToUInt64($header,$s+16)
        [double]$copyTicks=[BitConverter]::ToUInt64($header,$s+24)
        $target=@(0,0,3,6,3,6)[$task.Mode]; [double]$ddr=0; [double]$activeDdr=0
        if($target){
            if($read -le 0 -or $read -ne $write -or $read%4096 -ne 0 -or $copyTicks -le 0){throw "Task $n has invalid copy counters."}
            $activeDdr=($read+$write)/($copyTicks/19.2e6)/1e9
            $ddr=($read+$write)/($ticks/19.2e6)/1e9
            if($copyTicks -lt 0.90*$ticks -or $copyTicks -gt 1.10*$ticks -or
               [Math]::Abs($activeDdr-$target) -gt 0.05*$target -or
               [Math]::Abs($ddr-$target) -gt 0.10*$target){
                throw "Task $n achieved $ddr GB/s over the HMX interval and $activeDdr GB/s while active."
            }
        }elseif($read -ne 0 -or $write -ne 0 -or $copyTicks -ne 0){throw "Task $n has unexpected DDR traffic."}
        for($group=0;$group -lt $task.GroupCount;$group++){
            $null=$file.Seek($fixture.ResultOffset+40960L*$n+8192L*$group,[IO.SeekOrigin]::Begin)
            [byte[]]$got=[byte[]]::new(8192); $file.ReadExactly($got)
            # The low bit of the fourth plane is discarded by the hardware format.
            for($i=6144;$i -lt 8192;$i++){$got[$i]=$got[$i] -band 254}
            if(![Linq.Enumerable]::SequenceEqual[byte]($got,[byte[]]$expected["$($task.Size)/$group"])){
                throw "Task $n group $group has an incorrect signed sum."
            }
        }
        $seconds=$ticks/19.2e6
        $rows.Add([pscustomobject]@{
            Size=@('b','n','c','sbit','mixed')[$task.Size]; Mode=@('A','B','C3','C6','D3','D6')[$task.Mode]
            Round=$task.Round; RateMops=$ops/$seconds/1e6; WaitPercent=100*$wait/$cycles
            DdrGB=($read+$write)/1e9; DdrGBs=$ddr; ActiveDdrGBs=$activeDdr
            WeightGBs=($task.Stream ? $task.Blocks*1048576.0/$seconds/1e9 : 0)
            MHz=$cycles/$seconds/1e6; Ms=1000*$seconds
        })
    }
}finally{$file.Dispose()}

function Get-Median([double[]]$Values){
    [array]::Sort($Values); $n=$Values.Length
    if($n%2){return $Values[[int][Math]::Floor($n/2)]}
    ($Values[$n/2-1]+$Values[$n/2])/2
}
$summary=foreach($group in $rows|Group-Object Size,Mode){
    $g=$group.Group
    if($g.Count -ne $Rounds){throw 'Incomplete timing group.'}
    $ordered=@($g|Sort-Object RateMops)
    $slow=$ordered[0]; $middle=$ordered[[int][Math]::Floor($ordered.Count/2)]
    [pscustomobject]@{Size=$g[0].Size;Mode=$g[0].Mode;Rounds=$g.Count
        MedianMops=Get-Median ([double[]]$g.RateMops);SlowestMops=($g.RateMops|Measure-Object -Minimum).Minimum
        MedianWaitPercent=Get-Median ([double[]]$g.WaitPercent)
        MedianDdrGB=Get-Median ([double[]]$g.DdrGB);MedianDdrGBs=Get-Median ([double[]]$g.DdrGBs)
        MedianWeightGBs=Get-Median ([double[]]$g.WeightGBs)
        MinMHz=($g.MHz|Measure-Object -Minimum).Minimum;MaxMHz=($g.MHz|Measure-Object -Maximum).Maximum
        MedianRound=$middle.Round;MedianRoundWaitPercent=$middle.WaitPercent
        MedianRoundDdrGBs=$middle.DdrGBs;MedianRoundWeightGBs=$middle.WeightGBs;MedianRoundMHz=$middle.MHz
        SlowestRound=$slow.Round;SlowestWaitPercent=$slow.WaitPercent
        SlowestDdrGBs=$slow.DdrGBs;SlowestWeightGBs=$slow.WeightGBs;SlowestMHz=$slow.MHz
        DOneToTwoBitRatio=$null
    }
}
foreach($mode in 'D3','D6'){
    $one=$summary|Where-Object {$_.Mode -eq $mode -and $_.Size -eq 'sbit'}
    $two=$summary|Where-Object {$_.Mode -eq $mode -and $_.Size -eq 'c'}
    if($two.MedianMops -le 0){throw 'Invalid two-bit denominator.'}
    $one.DOneToTwoBitRatio=$one.MedianMops/$two.MedianMops
}
$summary
