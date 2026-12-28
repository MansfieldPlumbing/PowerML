# prompt-name song-name take(0..) steps
$ErrorActionPreference="Stop"; Add-Type -Path /home/user/w/s/Cal.dll
$net=[Cal]::new('/home/user/w/q8.gguf'); $k=[int]$args[2]; $sg=[int[]](@(Get-Content "/home/user/w/songs-$($args[1]).txt")[$k] -split ' '); [int[]]$ar=@((Get-Content "/home/user/w/prompt-$($args[0]).txt") -split ' ')+@($sg|%{ $_+151853 })+151852
[Cal]::Save("/home/user/w/lat-$($args[1])$k.bin",$net.Paint($ar,[Cal]::Noise($sg.Count*64,831001),[int]$args[3]))
