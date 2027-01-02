#requires -Version 7.4
<#
.SYNOPSIS
Checks a captured two-load feed experiment and reports verified timings.
.DESCRIPTION
Reads local files only. The device verifies all 64 source blocks separately
before timing 2048 blocks. The host checks the captured planes, counters,
ordered checksum, fixture identity and pacing before returning any rates.
#>
param(
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$ResultPath,
    [ValidateSet(1,5)][int]$Rounds=5
)
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/Feed.BusyFixture.psm1" -Force
$fixture=New-FeedBusyFixture -Rounds $Rounds
$Folder=(Resolve-Path -LiteralPath $Folder).Path
$ResultPath=(Resolve-Path -LiteralPath $ResultPath).Path
$receipt=Import-Clixml -LiteralPath (Join-Path $Folder 'build-receipt.clixml')
if($receipt.Rounds -ne $Rounds -or
   $receipt.SourceSha256 -ne (Get-FileHash -LiteralPath "$PSScriptRoot/New-FeedBusyProgram.ps1").Hash){
    throw 'The build receipt has different rounds or source.'
}
foreach($name in 'libkokoro_generator_tail_skel.so','weights.bin','activations.bin','tables.bin'){
    $path=Join-Path $Folder $name
    if(!$receipt.Files[$name] -or !(Test-Path -LiteralPath $path -PathType Leaf) -or
       (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $receipt.Files[$name]){
        throw "Missing or changed build file $name."
    }
}
foreach($item in @(
    @{Name='weights.bin';Bytes=$fixture.Weights},
    @{Name='activations.bin';Bytes=$fixture.Activations},
    @{Name='tables.bin';Bytes=$fixture.Tables}
)){
    $actual=[IO.File]::ReadAllBytes((Join-Path $Folder $item.Name))
    if($actual.Length -ne $item.Bytes.Length -or
       [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($actual)) -ne
       [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($item.Bytes))){
        throw "The $($item.Name) fixture does not match the declared rounds."
    }
}
$expected=@{}; $tallies=@{}
foreach($size in 0..1){
    [long[]]$columns=Get-FeedBusyExpected -Fixture $fixture -Size $size
    [byte[]]$planes=[byte[]]::new(8192)
    for($row=0;$row -lt 64;$row++){for($o=0;$o -lt 32;$o++){
        [long]$v=$columns[$o]
        if($v -lt -1073741824L -or $v -gt 1073741823L){throw 'Expected sum exceeds signed 31 bits.'}
        $at=128*[int][Math]::Floor($row/4)+4*$o+$row%4
        for($p=0;$p -lt 3;$p++){$planes[$at+2048*$p]=[byte](($v -shr (8*$p)) -band 255)}
        $planes[$at+6144]=[byte]((($v -shr 24) -band 127) -shl 1)
    }}
    $expected[$size]=$planes
    $tallies[$size]=Get-FeedBusyTally -Fixture $fixture -Size $size
}

$file=[IO.File]::OpenRead($ResultPath)
try{
    if($file.Length -ne $fixture.CaptureBytes){throw "Capture has $($file.Length) bytes, expected $($fixture.CaptureBytes)."}
    [byte[]]$header=[byte[]]::new($fixture.StatusOffset+128*$fixture.Tasks.Count)
    $file.ReadExactly($header)
    if([BitConverter]::ToInt32($header,44) -ne 1){throw 'The capture did not reach completion.'}
    $rows=[Collections.Generic.List[object]]::new()
    foreach($task in $fixture.Tasks){
        $n=$task.Index; $s=$fixture.StatusOffset+128*$n
        $where="Task $n, size $($task.Size), mode $($task.Mode), round $($task.Round)"
        if([BitConverter]::ToInt32($header,$s) -ne 1 -or
           [BitConverter]::ToInt32($header,$s+4) -ne $task.Mode -or
           [BitConverter]::ToUInt32($header,$s+56) -ne $tallies[$task.Size] -or
           [BitConverter]::ToInt32($header,$s+60) -ne $task.Blocks -or
           [BitConverter]::ToUInt32($header,$s+64) -ne $task.Tiles*$task.Blocks -or
           [BitConverter]::ToUInt64($header,$s+72) -ne 0 -or
           [BitConverter]::ToUInt64($header,$s+80) -ne 64L*2048){
            throw "$where failed completion, checksum or exact verification."
        }
        [double]$ticks=[BitConverter]::ToUInt64($header,$s+32)
        [double]$cycles=[BitConverter]::ToUInt64($header,$s+40)
        [double]$wait=[BitConverter]::ToUInt64($header,$s+48)
        if($ticks -le 0 -or $cycles -le 0 -or $wait -gt $cycles){throw "$where has invalid timing."}
        [double]$read=[BitConverter]::ToUInt64($header,$s+8)
        [double]$write=[BitConverter]::ToUInt64($header,$s+16)
        [double]$copyTicks=[BitConverter]::ToUInt64($header,$s+24)
        $target=@(0,3,6)[$task.Mode]; [double]$ddr=0; [double]$activeDdr=0
        if($target){
            if($read -le 0 -or $read -ne $write -or $read%4096 -ne 0 -or $copyTicks -le 0){
                throw "$where has invalid copy counters."
            }
            $activeDdr=($read+$write)/($copyTicks/19.2e6)/1e9
            $ddr=($read+$write)/($ticks/19.2e6)/1e9
            if($copyTicks -lt 0.90*$ticks -or $copyTicks -gt 1.10*$ticks -or
               [Math]::Abs($activeDdr-$target) -gt 0.05*$target -or
               [Math]::Abs($ddr-$target) -gt 0.10*$target){
                throw "$where achieved $ddr GB/s over the HMX interval and $activeDdr GB/s while active."
            }
        }elseif($read -ne 0 -or $write -ne 0 -or $copyTicks -ne 0){throw "$where has unexpected DDR traffic."}
        $null=$file.Seek($fixture.ResultOffset+40960L*$n,[IO.SeekOrigin]::Begin)
        [byte[]]$got=[byte[]]::new(8192); $file.ReadExactly($got)
        for($i=6144;$i -lt 8192;$i++){$got[$i]=$got[$i] -band 254}
        if(![Linq.Enumerable]::SequenceEqual[byte]($got,[byte[]]$expected[$task.Size])){
            throw "$where has an incorrect captured signed sum."
        }
        $seconds=$ticks/19.2e6
        $rows.Add([pscustomobject]@{Size=@('c','sbit')[$task.Size];Mode=@('A','C3','C6')[$task.Mode]
            Round=$task.Round;RateMops=([double]$task.Tiles*$task.Blocks)/$seconds/1e6
            WaitPercent=100*$wait/$cycles;DdrGBs=$ddr;ActiveDdrGBs=$activeDdr
            WeightGBs=$task.Blocks*1048576.0/$seconds/1e9;MHz=$cycles/$seconds/1e6})
    }
}finally{$file.Dispose()}

function Get-Median([double[]]$Values){
    [array]::Sort($Values)
    $Values[[int][Math]::Floor($Values.Length/2)]
}
$summary=foreach($group in $rows|Group-Object Size,Mode){
    $g=$group.Group
    if($g.Count -ne $Rounds){throw 'Incomplete timing group.'}
    $ordered=@($g|Sort-Object RateMops); $slow=$ordered[0]
    $middle=$ordered[[int][Math]::Floor($ordered.Count/2)]
    [pscustomobject]@{Size=$g[0].Size;Mode=$g[0].Mode;Rounds=$g.Count
        MedianMops=$middle.RateMops;SlowestMops=$slow.RateMops
        MedianRound=$middle.Round;MedianWaitPercent=$middle.WaitPercent
        MedianWeightGBs=$middle.WeightGBs;MedianDdrGBs=$middle.DdrGBs;MedianMHz=$middle.MHz
        SlowestRound=$slow.Round;SlowestWaitPercent=$slow.WaitPercent
        SlowestWeightGBs=$slow.WeightGBs;SlowestDdrGBs=$slow.DdrGBs;SlowestMHz=$slow.MHz
        OneToTwoBitRatio=$null}
}
foreach($mode in 'A','C3','C6'){
    $one=$summary|Where-Object {$_.Mode -eq $mode -and $_.Size -eq 'sbit'}
    $two=$summary|Where-Object {$_.Mode -eq $mode -and $_.Size -eq 'c'}
    if(!$one -or !$two -or $two.MedianMops -le 0){throw "Missing $mode ratio."}
    $one.OneToTwoBitRatio=$one.MedianMops/$two.MedianMops
}
$summary
