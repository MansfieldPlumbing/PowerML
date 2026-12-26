#requires -Version 7.4
<#
.SYNOPSIS
Builds part 1 of the YuE2 phone test: the memory probe's library and its four lists of measurements, for regions of 1.5, 0.86, 1.75 and 2.15 GB.
.EXAMPLE
./New-ProbeLibrary.ps1 -Out ../YuE2-phone-test-3/library/probe -PowerML .. -PscKernels ../../PSC/transfer/hexagon-kernels
#>
param([Parameter(Mandatory)][string]$Out,[Parameter(Mandatory)][string]$PowerML,[Parameter(Mandatory)][string]$PscKernels)
$ErrorActionPreference='Stop'; $work=Join-Path ([IO.Path]::GetTempPath()) "probe-$PID"
& "$PSScriptRoot/New-MemoryProbe.ps1" -Out $work -PowerML $PowerML -PscKernels $PscKernels | Write-Host
$places=Get-Content -Raw "$work/places.json"|ConvertFrom-Json; $layout=Get-Content -Raw "$work/runner-layout.json"|ConvertFrom-Json
# A task is 8 words: kind (3 fill and check, 1 read a number of batches, 2 read for a time), batches in the region, bytes a copy, loads (1 vectors, 2 matrix unit), batches, ticks, flags (1 check every batch, 2 a candidate for the best copy size, 4 forget the best), round
function New-Tasks([int]$Batches,[int[][]]$Sizes){
    $t=[Collections.Generic.List[uint32[]]]::new()
    if(!$Sizes){ $t.Add([uint32[]]@(3,$Batches,65536,0,$Batches,0,1,0)) }
    else{ foreach($round in 0..2){ $t.Add([uint32[]]@(3,$Batches,65536,0,$Batches,0,1,$round))
        foreach($s in $Sizes){ foreach($load in 0..3){ foreach($piece in 4096,65536,524288,2097152){ [uint32]$flags=($s[0] -eq $Batches -and $load -eq 3 ? 2 : 0) -bor ($s[0] -eq $Batches -and $load -eq 3 -and $piece -eq 4096 ? 4 : 0); $t.Add([uint32[]]@(1,$s[0],$piece,$load,$s[1],0,$flags,$round)) } } }
        foreach($second in 0..29){ $t.Add([uint32[]]@(2,$Batches,0,3,0,19200000,0,$second)) } } }
    $b=[byte[]]::new(65536); [BitConverter]::GetBytes([uint32]$Batches).CopyTo($b,0); for([int]$n=0;$n -lt $t.Count;$n++){ [Buffer]::BlockCopy($t[$n],0,$b,256+32*$n,32) }; ,$b
}
$all=[ordered]@{'1500'=@(716,@(@(1,512),@(32,512),@(410,410),@(716,716)));'860'=@(410,@(@(1,512),@(32,512),@(410,410)));'1750'=@(834,$null);'2145'=@(1023,$null)}
foreach($name in $all.Keys){ [int]$batches=$all[$name][0]; $folder=Join-Path $Out $name; $null=New-Item -ItemType Directory -Force -Path $folder
    Copy-Item -LiteralPath "$work/libkokoro_generator_tail_skel.so" -Destination $folder; [IO.File]::WriteAllBytes("$folder/weights.bin",(New-Tasks $batches $all[$name][1])); foreach($empty in 'activations','tables'){ [IO.File]::WriteAllBytes("$folder/$empty.bin",[byte[]]::new(4096)) }
    $layout.OutputBytes=[long]$places.Region+[long]$batches*$places.Batch; [IO.File]::WriteAllText("$folder/runner-layout.json",($layout|ConvertTo-Json)) }
Remove-Item -Recurse -Force -LiteralPath $work; Get-ChildItem -Recurse -File $Out|ForEach-Object{ '{0}  {1}' -f (Get-FileHash $_.FullName).Hash.Substring(0,16),[IO.Path]::GetRelativePath($Out,$_.FullName) }
