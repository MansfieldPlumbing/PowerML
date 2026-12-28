#requires -Version 7.4
# Offline arithmetic and gate checks using synthetic results only.
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/Feed.BusyFixture.psm1" -Force
$fixture=New-FeedBusyFixture -Rounds 5
if($fixture.Tasks.Count -ne 150 -or $fixture.RingOffset -ne 8388608 -or
   $fixture.CaptureBytes -ne 7192576 -or $fixture.Layout.OutputBytes -ne 209715200){throw 'Unexpected fixture layout.'}
if(@($fixture.Tasks|Where-Object {$_.Stream -ne 1}).Count){throw 'Every task must stream.'}

function Get-PlainSum([int]$Size,[int]$Group,[int]$Block){
    $kind=if($Size -eq 4){@(0,1,2,3,3)[$Group]}else{$Size}
    $ones=0
    for($q=0;$q -lt 4;$q++){
        $word=[BitConverter]::ToUInt32($fixture.Weights,32768+16*($kind*64+$Block)+4*$q)
        $positive=@(0x01010101L,0x11111111L,0x55555555L,0L)[$kind]
        if($word -eq $positive){$ones++}
        elseif($word -ne [uint32]::MaxValue){throw 'Unexpected fixture word.'}
    }
    if($Size -eq 4){return [long]512*8*(2*$ones-4)}
    $bits=@(8,4,2,1)[$kind]
    [long](1048576/(128*$bits))*8*(2*$ones-4)
}
foreach($size in 0..4){
    foreach($group in 0..($size -eq 4 ? 4 : 0)){
        foreach($block in 0,1,17,63){
            [long]$want=Get-PlainSum $size $group $block
            [long[]]$columns=Get-FeedBusyExpected -Fixture $fixture -Size $size -Group $group -SourceBlock $block
            if($columns.Length -ne 32 -or @($columns|Where-Object {$_ -ne $want}).Count){
                throw "Wrong independent sum for size $size group $group block $block."
            }
            $tableAt=$fixture.ExpectedOffset+4*(($size*5+$group)*64+$block)
            if([BitConverter]::ToInt32($fixture.Weights,$tableAt) -ne $want){
                throw "Wrong device reference for size $size group $group block $block."
            }
        }
    }
}

$root=Join-Path ([IO.Path]::GetTempPath()) ('feed-busy-test-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $root
try{
    foreach($item in @(@('weights.bin',$fixture.Weights),@('activations.bin',$fixture.Activations),@('tables.bin',$fixture.Tables))){
        [IO.File]::WriteAllBytes((Join-Path $root $item[0]),[byte[]]$item[1])
    }
    [byte[]]$result=[byte[]]::new($fixture.CaptureBytes)
    function Put-Int([int]$At,[int]$Value){[BitConverter]::GetBytes($Value).CopyTo($result,$At)}
    function Put-Long([int]$At,[long]$Value){[BitConverter]::GetBytes($Value).CopyTo($result,$At)}
    function Put-Word([int]$At,[uint32]$Value){[BitConverter]::GetBytes($Value).CopyTo($result,$At)}
    Put-Int 44 1
    $tallies=@{}
    foreach($size in 0..4){
        [long]$tally=0
        [long[]]$sums=foreach($source in 0..63){Get-PlainSum $size ($size -eq 4 ? 4 : 0) $source}
        for($block=0;$block -lt 2048;$block++){
            [long]$sum=$sums[$block%64]
            $tally=($tally*3+(($sum -shr 11) -band 255)*0x01010101L) -band 0xFFFFFFFFL
        }
        $tallies[$size]=$tally
    }
    for($n=0;$n -lt $fixture.Tasks.Count;$n++){
        $task=$fixture.Tasks[$n]; $r=$fixture.VerifyOffset+64*$n; $s=$fixture.StatusOffset+128*$n
        [long]$ops=[long]$task.Tiles*$task.Blocks
        Put-Int $r 1; Put-Long ($r+8) 1920000; Put-Long ($r+16) 140200000
        Put-Long ($r+24) 20000000; Put-Word ($r+32) ([uint32]$tallies[$task.Size]); Put-Int ($r+36) $task.Blocks
        Put-Int $s 1; Put-Int ($s+4) $task.Mode; Put-Long ($s+64) $ops
        Put-Long ($s+80) (2048L*$task.GroupCount*$task.Blocks)
        if($task.Mode -in 1,4,5){foreach($w in 0..3){Put-Long ($s+32+8*$w) $ops}}
        if($task.Mode -ge 2){
            $factor=$task.Mode -in 3,5 ? 2 : 1
            Put-Long ($s+8) (149999616*$factor); Put-Long ($s+16) (149999616*$factor); Put-Long ($s+24) 1920000
        }
        for($group=0;$group -lt $task.GroupCount;$group++){
            [long]$sum=Get-PlainSum $task.Size $group 0
            $base=$fixture.ResultOffset+40960*$n+8192*$group
            for($row=0;$row -lt 64;$row++){for($o=0;$o -lt 32;$o++){
                $at=$base+128*[int][Math]::Floor($row/4)+4*$o+$row%4
                for($plane=0;$plane -lt 3;$plane++){$result[$at+2048*$plane]=[byte](($sum -shr (8*$plane)) -band 255)}
                $result[$at+6144]=[byte]((($sum -shr 24) -band 127) -shl 1)
            }}
        }
    }
    $resultPath=Join-Path $root 'result.bin'; [IO.File]::WriteAllBytes($resultPath,$result)
    $report=@(& "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $root -ResultPath $resultPath)
    if($report.Count -ne 30){throw 'Valid synthetic report did not produce 30 groups.'}
    $ratio=$report|Where-Object {$_.Mode -eq 'D3' -and $_.Size -eq 'sbit'}
    if($ratio.DOneToTwoBitRatio -le 0){throw 'Missing D ratio.'}
    foreach($fault in 'sum','pacing','overlap','count','tally','short'){
        [byte[]]$bad=$result.Clone()
        switch($fault){
            sum {$bad[$fixture.ResultOffset]=$bad[$fixture.ResultOffset] -bxor 1}
            pacing {$at=$fixture.StatusOffset+128*2; [BitConverter]::GetBytes([long]1).CopyTo($bad,$at+8)}
            overlap {$at=$fixture.StatusOffset+128*2; [BitConverter]::GetBytes([long]192000).CopyTo($bad,$at+24)
                [BitConverter]::GetBytes([long]14999552).CopyTo($bad,$at+8); [BitConverter]::GetBytes([long]14999552).CopyTo($bad,$at+16)}
            count {$at=$fixture.StatusOffset; [BitConverter]::GetBytes([long]1).CopyTo($bad,$at+80)}
            tally {$bad[$fixture.VerifyOffset+32]=$bad[$fixture.VerifyOffset+32] -bxor 1}
            short {$bad=$bad[0..($bad.Length-2)]}
        }
        [IO.File]::WriteAllBytes($resultPath,$bad)
        $failed=$false
        try{$null=& "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $root -ResultPath $resultPath}
        catch{$failed=$true}
        if(!$failed){throw "The $fault corruption was accepted."}
    }
    'Feed busy fixture and synthetic result gates passed.'
}finally{
    if((Split-Path -Leaf $root) -match '^feed-busy-test-[0-9a-f]{32}$' -and
       [IO.Path]::GetFullPath((Split-Path -Parent $root)) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)){
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
