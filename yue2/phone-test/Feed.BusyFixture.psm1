# Host fixture and independent arithmetic for the two-load feed experiment.
Import-Module "$PSScriptRoot/Feed.Oracle.psm1" -Force

function New-FeedBusyFixture {
    param([ValidateSet(1,5)][int]$Rounds=5)
    $tasks=[Collections.Generic.List[object]]::new()
    foreach($size in 0..1){foreach($mode in 0..2){foreach($round in 1..$Rounds){
        $bytes=@(256,128)[$size]; $tiles=1048576/$bytes
        [uint32[]]$words=@(1,$size,($bytes-128),$tiles,$bytes,1,2048,1,($size*64),$mode,(@(0,3,6)[$mode]),1,0,0,0,0)
        $tasks.Add([pscustomobject]@{Index=$tasks.Count;Round=$round;Size=$size;Mode=$mode;Blocks=2048;VerifyBlocks=64;Tiles=$tiles;Words=$words})
    }}}
    [byte[]]$weights=[byte[]]::new(65536)
    $random=[Random]::new(73)
    for($b=0;$b -lt 64;$b++){
        do{[int[]]$four=foreach($q in 0..3){$random.Next(2)}}while(($four|Measure-Object -Sum).Sum -in 0,4)
        foreach($size in 0..1){foreach($q in 0..3){
            [uint32]$word=if($four[$q]){[uint32](@(0x55555555L,0L)[$size])}else{[uint32]::MaxValue}
            [BitConverter]::GetBytes($word).CopyTo($weights,32768+16*($size*64+$b)+4*$q)
        }}
    }
    [byte[]]$activations=[byte[]]::new(4096)
    [Array]::Fill($activations,[byte]1,0,2048)
    [byte[]]$tables=[byte[]]::new(4096)
    for($p=0;$p -lt 4;$p++){for($o=0;$o -lt 32;$o++){
        [BitConverter]::GetBytes([uint32](@(24,16,8,1)[$p] -shl 10)).CopyTo($tables,256*$p+4*$o)
    }}
    for($o=0;$o -lt 32;$o++){
        [BitConverter]::GetBytes([uint32](13 -shl 10)).CopyTo($tables,1024+4*$o)
    }
    $layout=[ordered]@{Tiles=1;InputBytes=4096;WeightBytes=65536;ParameterBytes=4096;OutputBytes=209715200L;VtcmBytes=8388608L;PcmOffset=0;Samples=[long]((1048576+$tasks.Count*40960)/2);ResidentPayloads=$true}
    $fixture=[pscustomobject]@{Tasks=$tasks.ToArray();Weights=$weights;Activations=$activations;Tables=$tables;Layout=$layout
        StatusOffset=65536;RingOffset=8388608;ResultOffset=1048576;CaptureBytes=1048576+$tasks.Count*40960;ExpectedOffset=49152;Rounds=$Rounds}
    foreach($size in 0..1){for($source=0;$source -lt 64;$source++){
        [long[]]$columns=Get-FeedBusyExpected -Fixture $fixture -Size $size -SourceBlock $source
        if(@($columns|Select-Object -Unique).Count -ne 1){throw 'The verification table requires equal columns.'}
        [BitConverter]::GetBytes([int]$columns[0]).CopyTo($weights,$fixture.ExpectedOffset+4*($size*64+$source))
    }}
    for($n=0;$n -lt $tasks.Count;$n++){[Buffer]::BlockCopy($tasks[$n].Words,0,$weights,64*$n,64)}
    $fixture
}

$script:columnCache=@{}
function Get-FeedBusyExpected {
    param([Parameter(Mandatory)]$Fixture,[ValidateSet(0,1)][int]$Size,[ValidateRange(0,63)][int]$SourceBlock=0)
    $bits=@(2,1)[$Size]; $load=@('c','sbit')[$Size]; $tiles=1048576/(128*$bits); $tileBytes=128*$bits
    [byte[]]$pattern=[byte[]]::new(1024)
    for($p=0;$p -lt 1024;$p+=4){
        [Buffer]::BlockCopy($Fixture.Weights,(32768+16*($Size*64+$SourceBlock)+4*[int][Math]::Floor($p/256)),$pattern,$p,4)
    }
    $key="$Size/"+[Convert]::ToBase64String($pattern)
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
    ,$columns
}

function Get-FeedBusyTally {
    param([Parameter(Mandatory)]$Fixture,[ValidateSet(0,1)][int]$Size)
    [long[]]$bytes=[long[]]::new(64)
    for($b=0;$b -lt 64;$b++){
        [long[]]$columns=Get-FeedBusyExpected -Fixture $Fixture -Size $Size -SourceBlock $b
        if(@($columns|Select-Object -Unique).Count -ne 1){throw 'The timed fixture has unequal columns.'}
        $bytes[$b]=($columns[0] -shr 11) -band 255
    }
    [long]$tally=0
    for($b=0;$b -lt 2048;$b++){$tally=($tally*3+$bytes[$b%64]*0x01010101L) -band 0xFFFFFFFFL}
    $tally
}

Export-ModuleMember -Function New-FeedBusyFixture,Get-FeedBusyExpected,Get-FeedBusyTally
