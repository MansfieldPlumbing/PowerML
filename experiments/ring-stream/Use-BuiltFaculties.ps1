#requires -Version 7.4
<#
.SYNOPSIS
Builds the PSC faculties that phone builds need once for a PSC.ps1 and puts them where the builds look for them, so that no library and no fixture builds them again. No phone.
.DESCRIPTION
Experiment only. Nearly all of a phone build's time was PSC compiling its own faculties: HexagonExecution for every library folder and again for the fixtures, and the readers of the weights for every checkout. Now each is
built once for a PSC.ps1, by its SHA-256, and kept in -Store.
Run it once after a checkout of PowerML or PSC has changed, before the fixtures and Invoke-RingStream.ps1. It works for older commits too: give their folders as -Checkout. What a checkout has already built is taken over
and not built again, and a file that is there is never replaced, so it may run beside a build.
.EXAMPLE
./experiments/ring-stream/Use-BuiltFaculties.ps1 -Psc ../PSC/PSC.ps1 -Checkout ../PowerML-run
#>
param([Parameter(Mandatory)][string]$Psc, [string[]]$Checkout = @("$PSScriptRoot/../.."), [string]$Store = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData', 'Create')) 'PowerML/faculties'))
$ErrorActionPreference = 'Stop'; $clock = [Diagnostics.Stopwatch]::StartNew()
$tool = (Resolve-Path -LiteralPath $Psc).Path; [string]$hash = (Get-FileHash -LiteralPath $tool).Hash
# What each faculty needs, all the way down, as PSC's README lists it. The first five are for kernels, the others read weights (qwen/Qwen.ps1)
$needs = [ordered]@{ NativeEncoding = @(); ElfEncoding = @(); Hexagon = @('NativeEncoding', 'ElfEncoding'); HexagonExecution = @('NativeEncoding', 'ElfEncoding', 'Hexagon'); PacketIssue = @()
    HandleTable = @(); Sha256 = @(); ScriptType = @('HandleTable'); ByteSource = @('Sha256'); Json = @('Sha256', 'ByteSource'); Tensor = @('HandleTable', 'ScriptType', 'Sha256', 'ByteSource'); Safetensors = @('HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json') }
[string[]]$kernels = @($needs.Keys)[0..4]; [string[]]$readers = @($needs.Keys)[5..11]; [string[]]$names = $kernels + $readers; [int]$most = [Math]::Clamp([Environment]::ProcessorCount, 2, 6)
$null = New-Item -ItemType Directory -Force -Path $Store; $Store = (Resolve-Path -LiteralPath $Store).Path; $folder = Join-Path $Store $hash; $null = New-Item -ItemType Directory -Force -Path $folder
# pwsh -File gives several folders as one text
[string[]]$roots = foreach ($one in $Checkout.Split(',')) { (Resolve-Path -LiteralPath $one).Path }

# A file that is there is whole: each is written under another name first
function Add-File([string]$From, [string]$To) {
    if (Test-Path -LiteralPath $To) { return 0 }
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $To); Copy-Item -LiteralPath $From -Destination "$To.$PID"
    try { [IO.File]::Move("$To.$PID", $To) } catch [IO.IOException] { Remove-Item -LiteralPath "$To.$PID"; return 0 }
    1
}
# Where a checkout's scripts look for the kernels' faculties: src/hexagon/PowerML.Psc.ps1, PSC's Test-Kernels.ps1 as the fixtures load it, and RingStream.Faculty.ps1 for each library
function Get-Place([string]$Root) {
    "$Root/build/ring-stream/base/build/psc/$hash"; "$Root/build/bonsai-attention/$($hash.Substring(0, 16))"
    foreach ($one in @('library') + @(Get-ChildItem "$Root/experiments/ring-stream/New-*Library.ps1" | ForEach-Object { $_.BaseName.Substring(4, $_.BaseName.Length - 11).ToLowerInvariant() + 'lib' })) { "$Root/build/ring-stream/$one/HexagonExecution-$($hash.Substring(0, 8))" }
}
$places = [ordered]@{}; foreach ($tree in $roots) { foreach ($place in Get-Place $tree) { $places[$place] = $kernels }; $places["$tree/build/qwen/readers-$($hash.Substring(0, 16))"] = $readers }

$taken = 0
foreach ($name in $names) {
    foreach ($place in $places.Keys) {
        $file = "$place/$name.dll"; if ((Test-Path -LiteralPath "$folder/$name.dll") -or !(Test-Path -LiteralPath $file)) { continue }
        # one that a build is still writing doesn't open
        try { $null = [Reflection.AssemblyName]::GetAssemblyName((Resolve-Path -LiteralPath $file).Path) } catch { continue }
        $taken += Add-File $file "$folder/$name.dll"
    }
}
$waiting = [Collections.Generic.List[string]]::new([string[]]@($names | Where-Object { !(Test-Path -LiteralPath "$folder/$_.dll") })); $built = $waiting.Count; $running = @{}
try {
    while ($waiting.Count -or $running.Count) {
        foreach ($name in $waiting.ToArray()) {
            if ($running.Count -ge $most) { break }
            if (@($needs[$name] | Where-Object { !(Test-Path -LiteralPath "$folder/$_.dll") }).Count) { continue }
            # in a folder of its own, so that a build that stops halfway leaves nothing behind
            $making = Join-Path $folder "making-$name-$PID"; $null = New-Item -ItemType Directory -Force -Path $making; foreach ($one in $needs[$name]) { Copy-Item -LiteralPath "$folder/$one.dll" -Destination $making }
            $running[$name] = Start-Process -FilePath ([Environment]::ProcessPath) -PassThru -NoNewWindow -RedirectStandardOutput "$making/said.log" -RedirectStandardError "$making/wrong.log" -ArgumentList @('-NoProfile', '-File', "`"$tool`"", '-Mode', 'BuildFaculty', '-Faculty', $name, '-RuntimeDirectory', "`"$making`"")
            $null = $running[$name].Handle; $null = $waiting.Remove($name)
        }
        if (!$running.Count) { throw 'A faculty is missing that the others need.' }
        foreach ($name in @($running.Keys)) {
            if (!$running[$name].WaitForExit(100)) { continue }
            $making = Join-Path $folder "making-$name-$PID"; if (!(Test-Path -LiteralPath "$making/$name.dll")) { throw "PSC could not build ${name}: $(Get-Content -Raw -LiteralPath "$making/wrong.log")" }
            $null = Add-File "$making/$name.dll" "$folder/$name.dll"; $running.Remove($name); Remove-Item -LiteralPath $making -Recurse
        }
    }
} finally { foreach ($one in $running.Values) { if (!$one.HasExited) { $one.Kill($true) } } }

$put = 0; foreach ($place in $places.Keys) { foreach ($name in $places[$place]) { $put += Add-File "$folder/$name.dll" "$place/$name.dll" } }
foreach ($name in $names) { "$name SHA256=$((Get-FileHash -LiteralPath "$folder/$name.dll").Hash)" }
[string]::Format([Globalization.CultureInfo]::InvariantCulture, 'PSC.ps1 {0}: {1} faculties built, {2} taken over, {3} files put into {4} folders of {5} checkouts, {6:0.0} s', $hash, $built, $taken, $put, $places.Count, $roots.Length, $clock.Elapsed.TotalSeconds)
