#requires -Version 7.4
<#
Asks Bonsai something on the phone and prints what it says. The weights must already be in the app's files/bonsai folder.
The compiled layers and readers are the ones qwen/Qwen.ps1 makes on the PC (-Layers, -Readers). The runner and its
emission folder are the ones experiments/ring-stream/Invoke-RingStream.ps1 makes (build/ring-stream).
#>
param(
    [Parameter(Mandatory)][string]$Prompt,
    [Parameter(Mandatory)][string]$Runner,
    [Parameter(Mandatory)][string]$Emission,
    [Parameter(Mandatory)][string]$Layers,
    [Parameter(Mandatory)][string]$Readers,
    [Parameter(Mandatory)][string]$Merges,
    [Parameter(Mandatory)][string]$Adb,
    [string]$DeviceModel = 'CPH2451',
    [ValidateRange(1, 400)][int]$Most = 24,
    [ValidateRange(1, 8)][int]$Threads = 5,
    [ValidateRange(64, 4096)][int]$Room = 512,
    [ValidateRange(60, 540)][int]$Seconds = 480
)
$ErrorActionPreference = 'Stop'
$qwen = (Resolve-Path -LiteralPath "$PSScriptRoot/../../qwen/Qwen.ps1").Path
$stage = @{ 'bonsai/merges.txt' = $Merges }
$mine = @{ 'Bonsai.Phone.Host.ps1' = "$PSScriptRoot/Bonsai.Phone.Host.ps1"; 'Qwen.ps1' = $qwen; 'QwenLayers.dll' = $Layers }
foreach ($name in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') { $mine["$name.dll"] = "$Readers/$name.dll" }
foreach ($name in $mine.Keys) { $stage["kokoro/generator-tail/$name"] = (Resolve-Path -LiteralPath $mine[$name]).Path }
$arguments = "Prompt:$([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Prompt)));Most:$Most;Threads:$Threads;Room:$Room;Seconds:$Seconds"
$said = & $Runner -EmissionDirectory $Emission -FixtureDirectory $Emission -Soc SM8550 -DeviceModel $DeviceModel -Adb $Adb -Runs 1 -Silent -ResidentPayloads -SharedWorkspace -CapturePcm `
    -TimeoutSeconds 600 -HostScript Bonsai.Phone.Host.ps1 -HostArguments $arguments -StageFiles $stage
$said | Where-Object { $_ -match '^(StartupRestored|BackupRemoved|BackupKept|The runner|Exception|Error)' }
$out = [regex]::Match(($said -join "`n"), '(?m)^PcmPath=(.+?)\s*$')
if ($out.Success) { [IO.File]::ReadAllText($out.Groups[1].Value) } else { 'No answer came back. The app''s files/kokoro/generator-tail/ring-stream-progress.txt has how far it got.'; $said | Select-Object -Last 15 }
