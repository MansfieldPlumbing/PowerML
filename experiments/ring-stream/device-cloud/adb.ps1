#requires -Version 7.4
<#
.SYNOPSIS
What Invoke-RingStream.ps1 needs of an ADB client, for a phone in Qualcomm's Device Cloud.
.DESCRIPTION
platform-tools' adb.ps1 speaks to a phone itself, over USB or a socket. The Device Cloud does not hand out the phone: its SSH tunnel ends at an ADB server beside it (port 5037 there). This speaks that server's
protocol over the tunnel's local end, with no adb.exe: devices, shell, exec-out, push and install, with the same answers as platform-tools' -Api.
These phones keep /data at mode 777, which run-as refuses, and it does not stay changed (docs/results/newer-snapdragon-chips-20261223.md). So a command that uses run-as sets 771 first. Nothing else is changed.
-Port is the local port of the tunnel, 127.0.0.1 only.
#>
[CmdletBinding()]
param([Parameter(Mandatory, Position = 0)][ValidateSet('devices', 'shell', 'exec-out', 'push', 'install')][string]$Command, [Parameter(Position = 1, ValueFromRemainingArguments)][string[]]$CommandArgs = @(),
    [string]$Device, [switch]$Api, [ValidateRange(1, 65535)][int]$Port = 5037, [ValidateRange(5, 900)][int]$Seconds = 420)
$ErrorActionPreference = 'Stop'; $text = [Text.UTF8Encoding]::new($false)
function Read-Bytes($Stream, [int]$Count) { $b = [byte[]]::new($Count); $Stream.ReadExactly($b, 0, $Count); , $b }
function Send-Service($Stream, [string]$Service) {
    $body = $text.GetBytes($Service); $Stream.Write($text.GetBytes('{0:x4}' -f $body.Length)); $Stream.Write($body); $Stream.Flush(); $said = $text.GetString((Read-Bytes $Stream 4))
    if ($said -cne 'OKAY') { $why = $said; if ($said -ceq 'FAIL') { $why = $text.GetString((Read-Bytes $Stream ([Convert]::ToInt32($text.GetString((Read-Bytes $Stream 4)), 16)))) }; throw "The cloud's ADB server refused $($Service.Split(':')[0]): $why" }
}
function Open-Server { $tcp = [Net.Sockets.TcpClient]::new(); try { $tcp.Connect('127.0.0.1', $Port) } catch { throw "Nothing answers on 127.0.0.1:$Port. Is the session's SSH tunnel open?" }; $tcp.ReceiveTimeout = 1000 * $Seconds; $tcp.SendTimeout = 1000 * $Seconds; $tcp }
function Get-Phones {
    $tcp = Open-Server; try { $s = $tcp.GetStream(); Send-Service $s 'host:devices'; $n = [Convert]::ToInt32($text.GetString((Read-Bytes $s 4)), 16); $list = $n ? $text.GetString((Read-Bytes $s $n)) : '' } finally { $tcp.Dispose() }
    $i = 0; foreach ($line in $list.Split("`n", [StringSplitOptions]::RemoveEmptyEntries)) { $two = $line.Split("`t"); [pscustomobject]@{ Index = $i++; Serial = $two[0]; Connected = $two[1].Trim() -ceq 'device'; IsAccessible = $two[1].Trim() -ceq 'device' } }
}
function Open-Phone {
    $all = @(Get-Phones); $one = if ($Device) { $all.Where({ "$($_.Index)" -ceq $Device }) } else { $all }; if (@($one).Count -ne 1) { throw "Expected one phone, found $(@($one).Count) of $($all.Count)." }
    $tcp = Open-Server; try { Send-Service $tcp.GetStream() "host:transport:$(@($one)[0].Serial)"; $tcp } catch { $tcp.Dispose(); throw }
}
function Get-Line([string]$Line) { if ($Line -match '\brun-as\b') { "chmod 771 /data 2>/dev/null; $Line" } else { $Line } }
function Invoke-Shell([string]$Line) {
    $tcp = Open-Phone; $out = [IO.MemoryStream]::new(); $err = [IO.MemoryStream]::new()
    try {
        $s = $tcp.GetStream(); Send-Service $s "shell,v2,raw:$(Get-Line $Line)"; $s.Write([byte[]]@(3, 0, 0, 0, 0)); $code = -1
        while ($code -lt 0) { $head = Read-Bytes $s 5; $body = Read-Bytes $s ([BitConverter]::ToInt32($head, 1)); switch ($head[0]) { 1 { $out.Write($body) } 2 { $err.Write($body) } 3 { $code = [int]$body[0] } } }
    } finally { $tcp.Dispose() }
    [pscustomobject]@{ Stdout = $text.GetString($out.ToArray()); Stderr = $text.GetString($err.ToArray()); ExitCode = $code }
}
function Send-File([string]$Path, [string]$To) {
    $tcp = Open-Phone; $file = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).ProviderPath)
    try {
        $s = $tcp.GetStream(); Send-Service $s 'sync:'; $name = $text.GetBytes("$To,33188"); $s.Write($text.GetBytes('SEND')); $s.Write([BitConverter]::GetBytes([int]$name.Length)); $s.Write($name); $part = [byte[]]::new(65536)
        while (($n = $file.Read($part, 0, $part.Length)) -gt 0) { $s.Write($text.GetBytes('DATA')); $s.Write([BitConverter]::GetBytes([int]$n)); $s.Write($part, 0, $n) }
        $s.Write($text.GetBytes('DONE')); $s.Write([BitConverter]::GetBytes([int][DateTimeOffset]::UtcNow.ToUnixTimeSeconds())); $s.Flush(); $said = $text.GetString((Read-Bytes $s 4)); $n = [BitConverter]::ToInt32((Read-Bytes $s 4), 0)
        if ($said -cne 'OKAY') { throw "The phone refused $($To): $($text.GetString((Read-Bytes $s $n)))" }
    } finally { $file.Dispose(); $tcp.Dispose() }
}
switch ($Command) {
    'devices' { Get-Phones }
    'shell' { $r = Invoke-Shell ($CommandArgs -join ' '); $global:LASTEXITCODE = $r.ExitCode; if ($Api) { $r } else { $r.Stdout; if ($r.Stderr) { Write-Warning $r.Stderr } } }
    'exec-out' { $tcp = Open-Phone; $out = [IO.MemoryStream]::new(); try { $s = $tcp.GetStream(); Send-Service $s "exec:$(Get-Line ($CommandArgs -join ' '))"; $s.CopyTo($out) } finally { $tcp.Dispose() }; , $out.ToArray() }
    'push' { if ($CommandArgs.Count -ne 2) { throw 'push takes a file and a place on the phone.' }; Send-File $CommandArgs[0] $CommandArgs[1] }
    'install' { if ($CommandArgs.Count -ne 1) { throw 'install takes one APK.' }; $at = '/data/local/tmp/install.apk'; Send-File $CommandArgs[0] $at; try { $r = Invoke-Shell "pm install -r $at" } finally { $null = Invoke-Shell "rm -f $at" }; if ($r.Stdout -notmatch 'Success') { throw "pm install: $($r.Stdout) $($r.Stderr)" }; $r.Stdout.Trim() }
}
