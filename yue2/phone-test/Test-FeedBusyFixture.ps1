#requires -Version 7.4
# Offline arithmetic and gate checks using synthetic captures only.
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/Feed.BusyFixture.psm1" -Force
function Get-PlainSum([int]$Size,[int]$Block){
    $ones=0
    for($q=0;$q -lt 4;$q++){
        $word=[BitConverter]::ToUInt32($fixture.Weights,32768+16*($Size*64+$Block)+4*$q)
        $positive=@(0x55555555L,0L)[$Size]
        if($word -eq $positive){$ones++}
        elseif($word -ne [uint32]::MaxValue){throw 'Unexpected fixture word.'}
    }
    [long]@(4096,8192)[$Size]*8*(2*$ones-4)
}
$root=Join-Path ([IO.Path]::GetTempPath()) ('feed-busy-test-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $root
try{
    foreach($rounds in 1,5){
        $folder=Join-Path $root "rounds-$rounds"; $null=New-Item -ItemType Directory -Path $folder
        $fixture=New-FeedBusyFixture -Rounds $rounds
        if($fixture.Tasks.Count -ne 6*$rounds -or $fixture.RingOffset -ne 8388608 -or
           $fixture.CaptureBytes -ne 1048576+40960*6*$rounds){throw 'Unexpected fixture layout.'}
        foreach($item in @(@('weights.bin',$fixture.Weights),@('activations.bin',$fixture.Activations),@('tables.bin',$fixture.Tables))){
            [IO.File]::WriteAllBytes((Join-Path $folder $item[0]),[byte[]]$item[1])
        }
        [IO.File]::WriteAllText((Join-Path $folder 'libkokoro_generator_tail_skel.so'),'synthetic')
        $hashes=@{}; foreach($name in 'weights.bin','activations.bin','tables.bin','libkokoro_generator_tail_skel.so'){
            $hashes[$name]=(Get-FileHash -LiteralPath (Join-Path $folder $name)).Hash
        }
        [pscustomobject]@{Rounds=$rounds;Files=$hashes;SourceSha256=(Get-FileHash -LiteralPath "$PSScriptRoot/New-FeedBusyProgram.ps1").Hash} |
            Export-Clixml -LiteralPath (Join-Path $folder 'build-receipt.clixml')
        [byte[]]$result=[byte[]]::new($fixture.CaptureBytes)
        function Put-Int([int]$At,[int]$Value){[BitConverter]::GetBytes($Value).CopyTo($result,$At)}
        function Put-Long([int]$At,[long]$Value){[BitConverter]::GetBytes($Value).CopyTo($result,$At)}
        function Put-Word([int]$At,[uint32]$Value){[BitConverter]::GetBytes($Value).CopyTo($result,$At)}
        Put-Int 44 1
        $tallies=@{}; $planes=@{}
        foreach($size in 0..1){
            [long]$tally=0
            [long[]]$sums=foreach($source in 0..63){
                [long]$want=Get-PlainSum $size $source
                [long[]]$columns=Get-FeedBusyExpected -Fixture $fixture -Size $size -SourceBlock $source
                if($columns.Length -ne 32 -or @($columns|Where-Object {$_ -ne $want}).Count -or
                   [BitConverter]::ToInt32($fixture.Weights,49152+4*($size*64+$source)) -ne $want){
                    throw "Independent sum failed for size $size block $source."
                }
                $want
            }
            for($block=0;$block -lt 2048;$block++){
                $tally=($tally*3+(($sums[$block%64] -shr 11) -band 255)*0x01010101L) -band 0xFFFFFFFFL
            }
            $tallies[$size]=$tally
            [byte[]]$plane=[byte[]]::new(8192); [long]$sum=$sums[0]
            for($row=0;$row -lt 64;$row++){for($o=0;$o -lt 32;$o++){
                $at=128*[int][Math]::Floor($row/4)+4*$o+$row%4
                for($p=0;$p -lt 3;$p++){$plane[$at+2048*$p]=[byte](($sum -shr (8*$p)) -band 255)}
                $plane[$at+6144]=[byte]((($sum -shr 24) -band 127) -shl 1)
            }}
            $planes[$size]=$plane
        }
        foreach($task in $fixture.Tasks){
            $n=$task.Index; $s=$fixture.StatusOffset+128*$n
            [long]$ticks=1920000+19200*($task.Round-1)
            Put-Int $s 1; Put-Int ($s+4) $task.Mode
            Put-Long ($s+32) $ticks; Put-Long ($s+40) 140200000; Put-Long ($s+48) 20000000
            Put-Word ($s+56) ([uint32]$tallies[$task.Size]); Put-Int ($s+60) 2048
            Put-Int ($s+64) ($task.Tiles*2048); Put-Long ($s+80) (64L*2048)
            if($task.Mode){
                $target=@(0,3,6)[$task.Mode]
                [long]$leg=[Math]::Floor(($target*1e9*($ticks/19.2e6)/2)/4096)*4096
                Put-Long ($s+8) $leg; Put-Long ($s+16) $leg; Put-Long ($s+24) $ticks
            }
            $planes[$task.Size].CopyTo($result,$fixture.ResultOffset+40960*$n)
        }
        $resultPath=Join-Path $folder 'capture.bin'; [IO.File]::WriteAllBytes($resultPath,$result)
        $report=@(& "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $folder -ResultPath $resultPath -Rounds $rounds)
        if($report.Count -ne 6 -or @($report|Where-Object {$_.OneToTwoBitRatio -gt 0}).Count -ne 3){
            throw 'Valid synthetic report did not produce six groups and three ratios.'
        }
        if($rounds -eq 1){continue}
        foreach($fault in 'sum','pacing','overlap','count','tally','mode','short','receipt'){
            [byte[]]$bad=$result.Clone()
            switch($fault){
                sum {$bad[$fixture.ResultOffset]=$bad[$fixture.ResultOffset] -bxor 1}
                pacing {$at=$fixture.StatusOffset+128; [BitConverter]::GetBytes([long]1).CopyTo($bad,$at+8)}
                overlap {$at=$fixture.StatusOffset+128; [BitConverter]::GetBytes([long]192000).CopyTo($bad,$at+24)
                    [BitConverter]::GetBytes([long]14999552).CopyTo($bad,$at+8); [BitConverter]::GetBytes([long]14999552).CopyTo($bad,$at+16)}
                count {[BitConverter]::GetBytes([long]1).CopyTo($bad,$fixture.StatusOffset+80)}
                tally {$bad[$fixture.StatusOffset+56]=$bad[$fixture.StatusOffset+56] -bxor 1}
                mode {$bad[$fixture.StatusOffset+4]=2}
                short {$bad=$bad[0..($bad.Length-2)]}
                receipt {[IO.File]::AppendAllText((Join-Path $folder 'weights.bin'),'changed')}
            }
            [IO.File]::WriteAllBytes($resultPath,$bad)
            $failed=$false
            try{$null=& "$PSScriptRoot/Test-FeedBusyResults.ps1" -Folder $folder -ResultPath $resultPath -Rounds $rounds}
            catch{$failed=$true}
            if(!$failed){throw "The $fault corruption was accepted."}
        }
    }
    'Feed busy fixture and synthetic result gates passed.'
}finally{
    if((Split-Path -Leaf $root) -match '^feed-busy-test-[0-9a-f]{32}$' -and
       [IO.Path]::GetFullPath((Split-Path -Parent $root)) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)){
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
