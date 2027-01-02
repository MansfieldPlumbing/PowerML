#requires -Version 7.7
<#
.SYNOPSIS
Speaks on a phone plugged in over USB. Builds and installs whatever is missing first.
.DESCRIPTION
Needs Windows and a phone with a Snapdragon 8 Gen 2 (SM8550), unlocked, with USB debugging on. The sound plays on the phone and is saved as Heart.wav in the output folder.
-Benchmark renders about ten minutes of speech five times without playing it, on the fastest path, and prints how much faster than real time each pass was.
.EXAMPLE
./Speak-OnPhone.ps1
.EXAMPLE
./Speak-OnPhone.ps1 -Text 'Any sentence you like.'
.EXAMPLE
./Speak-OnPhone.ps1 -Benchmark
#>
[CmdletBinding(DefaultParameterSetName = 'Say')]
param(
    [Parameter(ParameterSetName = 'Say', Position = 0)][ValidateNotNullOrWhiteSpace()][string] $Text = 'Hello. This is Kokoro, speaking from the phone itself.',
    [Parameter(ParameterSetName = 'Benchmark', Mandatory)][switch] $Benchmark,
    # One passage of at most about 11 seconds a line.
    [Parameter(ParameterSetName = 'Benchmark')][string] $TextFile = "$PSScriptRoot/student/phone-benchmark.txt",
    # How often the text is said over in one pass. A short pass ends before the phone has warmed up.
    [Parameter(ParameterSetName = 'Benchmark')][ValidateRange(1, 20)][int] $Repeat = 4,
    [string] $OutputDirectory = "$PSScriptRoot/build/phone-runs/$(Get-Date -Format yyyyMMdd-HHmmss)"
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'The phone part needs Windows: it talks to the phone through the Windows USB driver.' }
$say = { param([string] $Line) Write-Host $Line -ForegroundColor Cyan }
$package = 'dev.mansfieldplumbing.kokoro'

& $say 'Checking the files.'
$null = & "$PSScriptRoot/Restore-PowerMLAssets.ps1"
$assets = $env:POWERML_ASSETS ? $env:POWERML_ASSETS : $env:KOKOROKU_ASSETS ? $env:KOKOROKU_ASSETS : "$PSScriptRoot/../Kokoroku-Heart-release-assets"
$resources = (Import-PowerShellDataFile "$PSScriptRoot/PowerML.psd1").Resources; $file = { param([string] $Name) "$assets/$($resources[$Name].File)" }
# The pair is kept while the checkout is as it was when the pair was built.
$pair = "$PSScriptRoot/build/Kokoro-pair"; $stamp = "$pair/built-from.txt"
$from = (Get-FileHash -LiteralPath "$PSScriptRoot/PowerML.ps1", "$PSScriptRoot/PowerML.psd1", "$PSScriptRoot/Build-PowerML.ps1").Hash -join "`n"
if (![IO.File]::Exists($stamp) -or [IO.File]::ReadAllText($stamp) -cne $from) { $null = & "$PSScriptRoot/Build-PowerML.ps1" -OutputDirectory $pair; [IO.File]::WriteAllText($stamp, $from) }

& $say 'Looking for the phone.'
$adb = & $file 'Adb'
$phones = @(& $adb devices -Api)
if (!$phones.Count) { throw 'No phone found. Plug it in, unlock it, and turn on USB debugging: Settings, About phone, tap Build number seven times, then Developer options, USB debugging.' }
$ready = @($phones | Where-Object { $_.IsAccessible -or $_.Connected })
if (!$ready.Count) { throw "The phone is there but cannot be opened: $($phones[0].AccessError) If another program is using it, such as Android Studio or adb, close that program and try again." }
$ask = { param($Phone, [string] $Command) & $adb shell -Api -Device ([string]$Phone.Index) $Command }
$chips = @(foreach ($p in $ready) { [pscustomobject]@{ Phone = $p; Chip = ([string](& $ask $p 'getprop ro.soc.model').Stdout).Trim() } })
$fits = @($chips | Where-Object Chip -CEQ 'SM8550')
if (!$fits.Count) { throw "This needs a Snapdragon 8 Gen 2 (SM8550). Found: $($chips.Chip -join ', '). If the phone is asking whether to allow USB debugging, allow it and try again." }
if ($fits.Count -gt 1) { throw 'More than one phone fits. Leave only one plugged in.' }
$phone = $fits[0].Phone

if (([string](& $ask $phone "pm path $package").Stdout).Trim()) {
    if ([int](& $ask $phone "run-as $package true").ExitCode) { throw "The $package app on the phone is not a development build, so nothing can be sent to it. Remove it from the phone and run this again to install the right one." }
} else {
    $apk = & "$PSScriptRoot/Build-PhoneApp.ps1"
    & $say 'Installing the app on the phone. Allow it there if the phone asks.'
    $null = & $adb install -Api -Device ([string]$phone.Index) $apk.FullName
}

$run = @{
    HeartDirectory = $pair; CpuPackage = "$pair/Kokoroku.dll"; Composition = 'Preferred'; Adb = $adb; OutputDirectory = $OutputDirectory
    ScalesPath = & $file 'AndroidScales'; PackingPath = & $file 'AndroidPacking'; GeneratorAssembly = & $file 'AndroidGenerator'
}
if ($Benchmark) {
    $once = [string[]]@([IO.File]::ReadAllLines((Resolve-Path -LiteralPath $TextFile).Path).Where({ $_.Trim() }))
    $run += @{ Text = [string[]]@(foreach ($i in 1..$Repeat) { $once }); Document = 5; StreamDocument = $true; Workers = 3; Silent = $true; TimeoutSeconds = 420 }
    & $say 'Rendering the text five times on the phone. This takes a minute or two and plays nothing.'
} else { $run.Text = $Text; & $say 'Speaking.' }
$null = & "$PSScriptRoot/student/Invoke-HeartUtterance.ps1" @run

if ($Benchmark) {
    $receipt = [IO.File]::ReadAllText("$OutputDirectory/phone.log"); $number = { param($t) [double]::Parse($t, [cultureinfo]::InvariantCulture) }
    $passes = @(foreach ($m in [regex]::Matches($receipt, '(?m)^DocumentPass=(\d+) .*?\bMs=([\d.]+) Seconds=([\d.]+)')) { [pscustomobject]@{ Pass = [int]$m.Groups[1].Value; Ms = & $number $m.Groups[2].Value; Seconds = & $number $m.Groups[3].Value } })
    if ($passes.Count -lt 2) { throw "The phone reported no timed passes. See $OutputDirectory/phone.log" }
    foreach ($p in $passes) { '{0,-12} {1:n1} s of speech in {2:n0} ms: {3:n0} times real time' -f ($p.Pass ? "Pass $($p.Pass)" : 'First, cold'), $p.Seconds, $p.Ms, (1000 * $p.Seconds / $p.Ms) }
    $warm = @($passes | Where-Object Pass); $speeds = @($warm.ForEach({ 1000 * $_.Seconds / $_.Ms }) | Sort-Object)
    'From text to sound, warm: {0:n0} to {1:n0} times real time. Every pass made the same sound, byte for byte.' -f $speeds[0], $speeds[-1]
}
"Sound: $OutputDirectory/Heart.wav"
