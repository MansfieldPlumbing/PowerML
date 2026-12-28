$ErrorActionPreference="Stop"
function prompt-of($n){ ,[int[]]((Get-Content "/home/user/w/prompt-$n.txt") -split ' ') }
function takes-of($n){ @(Get-Content "/home/user/w/songs-$n.txt")|%{ ,[int[]]($_ -split ' ') } }
