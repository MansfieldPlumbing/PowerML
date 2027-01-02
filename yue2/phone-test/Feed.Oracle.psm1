# PC reference for the packed weight tiles used by New-FeedTest.ps1.
function Get-FeedColumnSums {
    param(
        [Parameter(Mandatory)][ValidateSet('b','n','c','sc','ubit','sbit')][string]$Load,
        [Parameter(Mandatory)][byte[]]$Tile,
        [ValidateCount(32,32)][byte[]]$Activations = [byte[]](@(1)*32)
    )
    $bits = @{ b=8; n=4; c=2; sc=2; ubit=1; sbit=1 }[$Load]
    if ($Tile.Length -ne 128*$bits) { throw 'A tile must contain exactly 32 by 32 packed weights.' }
    [int[]]$sums = [int[]]::new(32)
    for ($output=0; $output -lt 32; $output++) {
        for ($column=0; $column -lt 32; $column++) {
            # The ordering is the one measured in New-LowBitCheck.ps1.
            $position = switch ($bits) {
                8 { 128*[int][Math]::Floor($column/4) + 4*$output + $column%4 }
                4 { 256*[int][Math]::Floor($column/8) + 8*$output + 2*($column%4) + [int][Math]::Floor(($column%8)/4) }
                2 { 512*[int][Math]::Floor($column/16) + 16*$output + 4*($column%4) + [int][Math]::Floor(($column%16)/4) }
                1 { 32*$output + 8*($column%4) + [int][Math]::Floor($column/4) }
            }
            $bit = $position*$bits
            $code = ($Tile[[int][Math]::Floor($bit/8)] -shr ($bit%8)) -band ((1 -shl $bits)-1)
            $value = switch ($Load) {
                b { if ($code -ge 128) { $code-256 } else { $code } }
                n { if ($code -ge 8) { $code-16 } else { $code } }
                c { if ($code -ge 2) { $code-4 } else { $code } }
                sc { @(2,1,-2,-1)[$code] }
                ubit { $code }
                sbit { 1-2*$code }
            }
            $sums[$output] += [int]$Activations[$column]*$value
        }
    }
    ,$sums
}

function Get-FeedExpectedTally {
    param(
        [Parameter(Mandatory)][ValidateSet('c','sc','ubit','sbit')][string]$Load,
        [Parameter(Mandatory)][byte[]]$Weights,
        [Parameter(Mandatory)][int]$Size,
        [Parameter(Mandatory)][int]$Tiles,
        [Parameter(Mandatory)][int]$Blocks,
        [Parameter(Mandatory)][bool]$Stream
    )
    if ($Size -notin 0,1,2 -or $Blocks -lt 1 -or $Blocks -gt 2048 -or $Tiles -lt 1) { throw 'Invalid feed task.' }
    $name = @('b','n',$Load)[$Size]
    $bits = @{ b=8; n=4; c=2; sc=2; ubit=1; sbit=1 }[$name]
    $tileBytes = 128*$bits
    if ($Tiles*$tileBytes -ne 1048576) { throw 'A feed block must be one MiB.' }
    # The host stores four words per source block. The DSP fills 256 bytes
    # with each word, then repeats that 1024-byte pattern through the MiB.
    [long]$tally = 0
    $cache = @{}
    for ($block=0; $block -lt $Blocks; $block++) {
        $source = if ($Stream) { $block%64 } else { $block%2 }
        $offset = 32768 + 16*($Size*64+$source)
        if ($offset+16 -gt $Weights.Length) { throw 'The feed fixture is truncated.' }
        $key = [Convert]::ToBase64String($Weights,$offset,16)
        if (!$cache.ContainsKey($key)) {
            [byte[]]$pattern = [byte[]]::new(1024)
            for ($p=0; $p -lt 1024; $p+=4) { [Buffer]::BlockCopy($Weights,$offset+4*[int][Math]::Floor($p/256),$pattern,$p,4) }
            [long[]]$columns = [long[]]::new(32)
            for ($p=0; $p -lt 1024; $p+=$tileBytes) {
                [byte[]]$tile = [byte[]]::new($tileBytes)
                [Buffer]::BlockCopy($pattern,$p,$tile,0,$tileBytes)
                [int[]]$part = Get-FeedColumnSums -Load $name -Tile $tile
                for ($o=0; $o -lt 32; $o++) { $columns[$o]+=$part[$o] }
            }
            if (@($columns | Select-Object -Unique).Count -ne 1) { throw 'The feed fixture has unequal columns.' }
            $cache[$key] = $columns[0]
        }
        [long]$sum = [long](1048576/1024) * $cache[$key]
        $tally = ($tally*3 + (($sum -shr 11) -band 255)*0x01010101L) -band 0xFFFFFFFFL
    }
    $tally
}

Export-ModuleMember -Function Get-FeedColumnSums,Get-FeedExpectedTally
