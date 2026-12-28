$ErrorActionPreference="Stop"
if(!(Test-Path /home/user/w/s/Vae.dll)){ Add-Type -TypeDefinition (Get-Content -Raw /home/user/w/s/Net2.cs) -CompilerOptions "-unsafe","-optimize+" -OutputType Library -OutputAssembly /home/user/w/s/Vae.dll }
Add-Type -Path /home/user/w/s/Vae.dll
$v=[Vae]::new('/home/user/w/vae16.gguf'); foreach($n in $args){ $w=$v.Decode([Vae]::Load("/home/user/w/lat-$n.bin"),$true); [Vae]::Save("/home/user/w/pcm-$n.f32",$w); $m=$w|measure -Min -Max; "$n $($w.Length/96000) s, $($m.Minimum) to $($m.Maximum)" }
