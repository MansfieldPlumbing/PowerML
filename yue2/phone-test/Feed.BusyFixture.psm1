# Host-side fixture and independent arithmetic for the feed contention test.
Import-Module "$PSScriptRoot/Feed.Oracle.psm1" -Force

function New-FeedBusyFixture {
    param([ValidateRange(1,5)][int]$Rounds=5)
    $block=1048576; $resultOffset=$block; $ringOffset=8*$block
    $bytes=@(1024,512,256,128,0)
    $tiles=@(1024,2048,4096,8192,2560)
    $tasks=[Collections.Generic.List[object]]::new()
    foreach($size in 0..4){ foreach($mode in 0..5){ foreach($round in 1..$Rounds){
        $stream=1
        $passes=1; $blocks=2048
        [uint32[]]$words=@(1,$size,([Math]::Max(128,$bytes[$size])-128),$tiles[$size],$bytes[$size],$passes,$blocks,$stream,($size*64),$mode,(@(0,0,3,6,3,6)[$mode]),($size -eq 4 ? 5 : 1),0,0,0,0)
        $tasks.Add([pscustomobject]@{Round=$round;Size=$size;Mode=$mode;Passes=$passes;Blocks=$blocks;Stream=$stream;Tiles=$tiles[$size];Words=$words;GroupCount=($size -eq 4 ? 5 : 1)})
    } } }
    [byte[]]$weights=[byte[]]::new(65536)
    if(64*$tasks.Count -gt 32768){throw 'Task records overlap the weight fixture.'}
    for($n=0;$n -lt $tasks.Count;$n++){[Buffer]::BlockCopy($tasks[$n].Words,0,$weights,64*$n,64)}
    $positive=@(0x01010101L,0x11111111L,0x55555555L,0L)
    $random=[Random]::new(73)
    for($b=0;$b -lt 64;$b++){
        do { [int[]]$four=foreach($q in 0..3){$random.Next(2)} } while(($four|Measure-Object -Sum).Sum -in 0,4)
        foreach($size in 0..3){foreach($q in 0..3){
            [uint32]$word=if($four[$q]){[uint32]$positive[$size]}else{[uint32]::MaxValue}
            [BitConverter]::GetBytes($word).CopyTo($weights,32768+16*($size*64+$b)+4*$q)
        }}
    }
    [byte[]]$activations=[byte[]]::new(4096)
    # Two 2,048-byte planes of 16-bit activations, low byte one, high byte zero.
    [Array]::Fill($activations,[byte]1,0,2048)
    [byte[]]$tables=[byte[]]::new(4096)
    for($p=0;$p -lt 4;$p++){for($o=0;$o -lt 32;$o++){
        [BitConverter]::GetBytes([uint32](@(24,16,8,1)[$p] -shl 10)).CopyTo($tables,256*$p+4*$o)
    }}
    for($o=0;$o -lt 32;$o++){
        [BitConverter]::GetBytes([uint32](13 -shl 10)).CopyTo($tables,1024+4*$o)
    }
    $captureBytes=$resultOffset+$tasks.Count*40960
    if($captureBytes -gt $ringOffset){throw 'The captured results overlap the ring.'}
    $layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=65536;ParameterBytes=4096;OutputBytes=[long]($ringOffset+192*$block);VtcmBytes=8388608L;PcmOffset=0;Samples=[long]($captureBytes/2);ResidentPayloads=$true}
    $fixture=[pscustomobject]@{Tasks=$tasks.ToArray();Weights=$weights;Activations=$activations;Tables=$tables;Layout=$layout;VerifyOffset=1024;StatusOffset=65536;RingOffset=$ringOffset;ResultOffset=$resultOffset;CaptureBytes=$captureBytes;ExpectedOffset=49152;Rounds=$Rounds}
    # The DSP checks every element against this independently decoded sum.
    # All 64 rows and 32 columns are equal for the chosen fixture.
    foreach($size in 0..4){foreach($group in 0..($size -eq 4 ? 4 : 0)){for($source=0;$source -lt 64;$source++){
        [long[]]$columns=Get-FeedBusyExpected -Fixture $fixture -Size $size -Group $group -SourceBlock $source
        if(@($columns|Select-Object -Unique).Count -ne 1){throw 'The verification table requires equal columns.'}
        [BitConverter]::GetBytes([int]$columns[0]).CopyTo($weights,$fixture.ExpectedOffset+4*(($size*5+$group)*64+$source))
    }}}
    $fixture
}

$script:columnCache=@{}
function Get-FeedBusyExpected {
    param([Parameter(Mandatory)]$Fixture,[Parameter(Mandatory)][int]$Size,[Parameter(Mandatory)][int]$Group,
          [ValidateRange(0,63)][int]$SourceBlock=0)
    $sizeMap=if($Size -eq 4){@(0,1,2,3,3)}else{@($Size)}
    if($Size -notin 0..4 -or $Group -lt 0 -or $Group -ge $sizeMap.Count){throw 'Invalid verification group.'}
    $kind=$sizeMap[$Group]; $bits=@(8,4,2,1)[$kind]; $load=@('b','n','c','sbit')[$kind]
    $tiles=if($Size -eq 4){512}else{1048576/(128*$bits)}
    $tileBytes=128*$bits
    # Each MiB, and each mixed segment, repeats the same 1 KiB pattern.
    [byte[]]$pattern=[byte[]]::new(1024)
    for($p=0;$p -lt 1024;$p+=4){
        $offset=32768+16*($kind*64+$SourceBlock)+4*[int][Math]::Floor($p/256)
        [Buffer]::BlockCopy($Fixture.Weights,$offset,$pattern,$p,4)
    }
    $key="$kind/$tiles/"+[Convert]::ToBase64String($pattern)
    if($script:columnCache.ContainsKey($key)){return ,$script:columnCache[$key]}
    [long[]]$columns=[long[]]::new(32)
    for($at=0;$at -lt 1024;$at+=$tileBytes){
        [byte[]]$tile=[byte[]]::new($tileBytes)
        [Buffer]::BlockCopy($pattern,$at,$tile,0,$tileBytes)
        $sum=Get-FeedColumnSums -Load $load -Tile $tile
        for($o=0;$o -lt 32;$o++){$columns[$o]+=[long]$sum[$o]}
    }
    [long]$repeats=([long]$tiles*$tileBytes)/1024
    for($o=0;$o -lt 32;$o++){$columns[$o]*=$repeats}
    $script:columnCache[$key]=$columns
    # The fixture's 64 activation rows are identical. Each output still has its own column.
    ,$columns
}

function Get-FeedBusyTally {
    param([Parameter(Mandatory)]$Fixture,[Parameter(Mandatory)][int]$Size,
          [Parameter(Mandatory)][int]$Blocks,[Parameter(Mandatory)][bool]$Stream)
    if($Blocks -lt 1 -or $Blocks -gt 2048){throw 'Invalid block count.'}
    $group=$Size -eq 4 ? 4 : 0
    [long[]]$bytes=[long[]]::new(64)
    for($b=0;$b -lt 64;$b++){
        [long[]]$columns=Get-FeedBusyExpected -Fixture $Fixture -Size $Size -Group $group -SourceBlock $b
        if(@($columns | Select-Object -Unique).Count -ne 1){throw 'The timed fixture has unequal output columns.'}
        $bytes[$b]=($columns[0] -shr 11) -band 255
    }
    [long]$tally=0
    for($b=0;$b -lt $Blocks;$b++){
        $source=$Stream ? $b%64 : $b%2
        $tally=($tally*3+$bytes[$source]*0x01010101L) -band 0xFFFFFFFFL
    }
    $tally
}

Export-ModuleMember -Function New-FeedBusyFixture,Get-FeedBusyExpected,Get-FeedBusyTally
