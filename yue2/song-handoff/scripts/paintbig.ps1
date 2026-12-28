$ErrorActionPreference="Stop"; Add-Type -TypeDefinition (Get-Content -Raw /home/user/w/s/CalBig.cs) -CompilerOptions "-unsafe","-optimize+"
$net=[CalBig]::new('/home/user/w/q8.gguf'); $sg=[int[]]((Get-Content "/home/user/w/songs-$($args[1]).txt") -split ' '); [int[]]$ar=@((Get-Content "/home/user/w/prompt-$($args[0]).txt") -split ' ')+@($sg|%{ $_+151853 })+151852
[CalBig]::Save("/home/user/w/lat-$($args[1])0.bin",$net.Paint($ar,[CalBig]::Noise($sg.Count*64,831001),[int]$args[2]))
