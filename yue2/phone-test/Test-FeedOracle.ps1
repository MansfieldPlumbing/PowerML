#requires -Version 7.4
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/Feed.Oracle.psm1" -Force
foreach($load in 'b','n','c','sc','ubit','sbit'){
    $bits=@{b=8;n=4;c=2;sc=2;ubit=1;sbit=1}[$load]
    # Input 1, output 2 has a known location in each packed layout.
    $position=@{8=9;4=18;2=36;1=72}[$bits]; $bit=$position*$bits
    [byte[]]$tile=[byte[]]::new(128*$bits); $tile[[int][Math]::Floor($bit/8)]=1 -shl ($bit%8)
    [byte[]]$acts=[byte[]]::new(32); $acts[1]=3
    [int[]]$sums=Get-FeedColumnSums -Load $load -Tile $tile -Activations $acts
    for($o=0;$o -lt 32;$o++){
        $expected=if($o -ne 2){$load -eq 'sc' ? 6 : $load -eq 'sbit' ? 3 : 0} elseif($load -eq 'sbit'){-3} else {3}
        if($sums[$o] -ne $expected){ throw "$load asymmetric output $o is $($sums[$o]), expected $expected." }
    }
    [Array]::Fill($tile,[byte]255); [Array]::Fill($acts,[byte]1)
    $expected=if($load -eq 'ubit'){32} else {-32}
    [int[]]$sums=Get-FeedColumnSums -Load $load -Tile $tile -Activations $acts
    if($sums.Length -ne 32){ throw "$load returned the wrong number of columns." }
    foreach($sum in $sums){ if($sum -ne $expected){ throw "$load signed decoding failed." } }
}
foreach($load in 'c','sc','ubit','sbit'){
    [byte[]]$fixture=[byte[]]::new(32768+3*64*16)
    $pair=@{c=0x55555555L;sc=0x55555555L;ubit=0xFFFFFFFFL;sbit=0L}[$load]
    foreach($b in 0..63){ foreach($q in 0..3){
        $v=if(($b -shr $q) -band 1){[uint32]$pair} elseif($load -eq 'ubit'){[uint32]0} else {[uint32]::MaxValue}
        [BitConverter]::GetBytes($v).CopyTo($fixture,(32768+16*(128+$b)+4*$q))
    } }
    $bits=@{c=2;sc=2;ubit=1;sbit=1}[$load]; $tiles=1048576/(128*$bits)
    foreach($stream in $false,$true){
        [long]$want=0
        for($b=0;$b -lt 64;$b++){
            $pattern=$stream ? $b : ($b%2); $ones=0
            foreach($q in 0..3){ $ones+=($pattern -shr $q) -band 1 }
            $positive=1; $negative=if($load -eq 'ubit'){0} else {-1}
            [long]$sum=$tiles*8*($ones*$positive+(4-$ones)*$negative)
            $want=($want*3+(($sum -shr 11) -band 255)*0x01010101L) -band 0xFFFFFFFFL
        }
        $got=Get-FeedExpectedTally -Load $load -Weights $fixture -Size 2 -Tiles $tiles -Blocks 64 -Stream $stream
        if($got -ne $want){ throw "$load stream=$stream tally $got differs from $want." }
    }
}
foreach($size in 0,1){
    [byte[]]$fixture=[byte[]]::new(32768+3*64*16)
    $bits=$size -eq 0 ? 8 : 4; $positive=$size -eq 0 ? 0x01010101L : 0x11111111L
    foreach($b in 0,1){ foreach($q in 0..3){
        [uint32]$word=($b -eq $q ? $positive : 0xFFFFFFFFL)
        [BitConverter]::GetBytes($word).CopyTo($fixture,(32768+16*($size*64+$b)+4*$q))
    } }
    [long]$want=0; $tiles=1048576/(128*$bits)
    foreach($b in 0,1){
        [long]$sum=$tiles*8*(1-3)
        $want=($want*3+(($sum -shr 11) -band 255)*0x01010101L) -band 0xFFFFFFFFL
    }
    $got=Get-FeedExpectedTally -Load c -Weights $fixture -Size $size -Tiles $tiles -Blocks 2 -Stream $false
    if($got -ne $want){ throw "Control size $size tally $got differs from $want." }
}
try { Get-FeedColumnSums -Load c -Tile ([byte[]]::new(255)); throw 'A truncated tile was accepted.' }
catch { if($_.Exception.Message -notlike 'A tile must contain*'){ throw } }
"Packed tile and feed tally checks passed."
