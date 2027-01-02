#requires -Version 7.4
<#
.SYNOPSIS
Checks the historical 64-row streamed baseline before interpreting busy runs.
.DESCRIPTION
Supply the two folders produced by New-FeedTest.ps1 with -Load c and -Load sbit.
Every task must have passed and each group must have five rounds. The 5 percent
gate applies to the median 64-row streamed rates, in million HMX matrix operations
per second. One operation multiplies 64 by 32 activations by 32 by 32 weights.
#>
param([Parameter(Mandatory)][string]$TwoBitFolder,[Parameter(Mandatory)][string]$SignedBitFolder)
$ErrorActionPreference='Stop'
$groups=@(
    @{Folder=$TwoBitFolder;Load='c';Expected=@{0=50;1=100;2=201}},
    @{Folder=$SignedBitFolder;Load='sbit';Expected=@{2=250}}
)
$results=foreach($group in $groups){
    $folder=Get-Item -LiteralPath $group.Folder
    if(!$folder.PSIsContainer -or $folder.Name -notlike "feed-$($group.Load)-*"){ throw "Expected a feed-$($group.Load)-* folder: $folder" }
    $manifest=Import-Clixml -LiteralPath (Join-Path $folder.FullName 'feed-results.clixml')
    if($manifest.Schema -ne 'PowerML.FeedResults/1' -or $manifest.Load -ne $group.Load -or $manifest.Rounds -ne 5 -or $manifest.Replay){ throw 'The gate requires a fresh five-round run with the matching load.' }
    foreach($file in 'rows.csv','weights.bin','activations.bin','tables.bin','libkokoro_generator_tail_skel.so'){
        if(!$manifest.Files[$file] -or (Get-FileHash -LiteralPath (Join-Path $folder.FullName $file) -Algorithm SHA256).Hash -ne $manifest.Files[$file]){ throw "Missing or changed file $file in $($folder.Name)." }
    }
    if($manifest.ScriptSha256 -ne (Get-FileHash -LiteralPath "$PSScriptRoot/New-FeedTest.ps1").Hash -or $manifest.OracleSha256 -ne (Get-FileHash -LiteralPath "$PSScriptRoot/Feed.Oracle.psm1").Hash){ throw 'The baseline was produced with different source files.' }
    $rows=@(Import-Csv -LiteralPath (Join-Path $folder.FullName 'rows.csv'))
    if($rows.Count -ne 120){ throw "$($folder.Name) has $($rows.Count) rows, expected 120 from five rounds." }
    $byKey=@{}
    foreach($row in $rows){
        if($row.Right -cne 'True'){ throw "A task failed in $($folder.Name): $($row.Key)." }
        if($row.Key -notmatch '^(1|2|4|8) ([012]) ([01])$'){ throw "Invalid task key $($row.Key)." }
        if([int]$row.Blocks -ne 2048/[int]$Matches[1]){ throw "Invalid block count for $($row.Key)." }
        [double]$rate=0
        if(![double]::TryParse($row.Rate,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$rate) -or ![double]::IsFinite($rate) -or $rate -le 0){ throw "Invalid rate for $($row.Key)." }
        if(!$byKey.ContainsKey($row.Key)){ $byKey[$row.Key]=[Collections.Generic.List[double]]::new() }
        $byKey[$row.Key].Add($rate)
    }
    foreach($passes in 1,2,4,8){ foreach($size in 0..2){ foreach($stream in 0,1){
        $key="$passes $size $stream"
        if(!$byKey.ContainsKey($key) -or $byKey[$key].Count -ne 5){ throw "Expected five rounds for $key." }
    } } }
    foreach($size in $group.Expected.Keys | Sort-Object){
        $key="1 $size 1"; [double[]]$rates=$byKey[$key].ToArray(); [Array]::Sort($rates)
        [double]$median=$rates[2]; [double]$expected=$group.Expected[$size]
        [double]$difference=100*[Math]::Abs($median-$expected)/$expected
        [pscustomobject]@{Load=($size -eq 0 ? 'b' : $size -eq 1 ? 'n' : $group.Load);Rows=64;ExpectedMops=$expected;MedianMops=$median;DifferencePercent=$difference;Passed=$difference -le 5}
    }
}
$results
if(@($results | Where-Object { !$_.Passed }).Count){ throw 'The streamed baseline is outside the 5 percent tolerance. Stop before busy measurements.' }
