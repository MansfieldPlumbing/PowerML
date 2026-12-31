#requires -Version 7.4
$activityHost=Get-Variable -Name Activity -ValueOnly -ErrorAction Ignore
$files=if($null -ne $activityHost){$activityHost.FilesDir.AbsolutePath}else{$PSScriptRoot}
& (Join-Path $files 'bonsai-gate-resident/Test-BonsaiGateDevice.ps1')
