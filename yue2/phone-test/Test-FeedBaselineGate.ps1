#requires -Version 7.4
# Offline tests of the gate using synthetic CSVs, never phone measurements.
$ErrorActionPreference='Stop'
$root=Join-Path ([IO.Path]::GetTempPath()) ('feed-gate-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $root
try {
    foreach($load in 'c','sbit'){
        $folder=Join-Path $root "feed-$load-synthetic"; $null=New-Item -ItemType Directory -Path $folder
        $rows=foreach($round in 1..5){ foreach($passes in 1,2,4,8){ foreach($size in 0..2){ foreach($stream in 0,1){
            $rate=if($size -eq 0){50} elseif($size -eq 1){100} elseif($load -eq 'c'){201} else {250}
            [pscustomobject]@{Key="$passes $size $stream";Right=$true;Blocks=2048/$passes;Rate=$rate}
        } } } }
        $rows | Export-Csv -NoTypeInformation -LiteralPath "$folder/rows.csv"
        foreach($file in 'weights.bin','activations.bin','tables.bin','libkokoro_generator_tail_skel.so'){ [IO.File]::WriteAllText("$folder/$file",'synthetic fixture') }
        $hashes=@{}; foreach($file in 'rows.csv','weights.bin','activations.bin','tables.bin','libkokoro_generator_tail_skel.so'){ $hashes[$file]=(Get-FileHash -LiteralPath "$folder/$file").Hash }
        [pscustomobject]@{Schema='PowerML.FeedResults/1';Load=$load;Rounds=5;Replay=$false;ScriptSha256=(Get-FileHash "$PSScriptRoot/New-FeedTest.ps1").Hash;OracleSha256=(Get-FileHash "$PSScriptRoot/Feed.Oracle.psm1").Hash;Files=$hashes} | Export-Clixml -LiteralPath "$folder/feed-results.clixml"
    }
    $c=Join-Path $root 'feed-c-synthetic'; $s=Join-Path $root 'feed-sbit-synthetic'
    $result=@(& "$PSScriptRoot/Test-FeedBaseline.ps1" -TwoBitFolder $c -SignedBitFolder $s)
    if($result.Count -ne 4 -or @($result | Where-Object { !$_.Passed }).Count){ throw 'Valid synthetic baseline did not pass.' }
    [IO.File]::AppendAllText("$c/weights.bin",'changed')
    try { & "$PSScriptRoot/Test-FeedBaseline.ps1" -TwoBitFolder $c -SignedBitFolder $s; throw 'Changed fixture was accepted.' }
    catch { if($_.Exception.Message -notlike 'Missing or changed file*'){ throw } }
    'Synthetic baseline gate checks passed.'
} finally {
    # This directory was created above with a new random identifier.
    if((Split-Path -Leaf $root) -match '^feed-gate-[0-9a-f]{32}$'){ Remove-Item -LiteralPath $root -Recurse -Force }
}
