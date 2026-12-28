$ErrorActionPreference="Stop"
if(!(Test-Path /home/user/w/s/Cal2.dll)){ Add-Type -TypeDefinition (Get-Content -Raw /home/user/w/s/Cal2.cs) -CompilerOptions "-unsafe","-optimize+" -OutputType Library -OutputAssembly /home/user/w/s/Cal2.dll }
Add-Type -Path /home/user/w/s/Cal2.dll
function prompt-of($n){ ,[int[]]((Get-Content "/home/user/w/prompt-$n.txt") -split ' ') }
function takes-of($n){ @(Get-Content "/home/user/w/songs-$n.txt")|%{ ,[int[]]($_ -split ' ') } }
