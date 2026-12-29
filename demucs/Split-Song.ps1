<#
.SYNOPSIS
Splits songs into six stems (drums, bass, other, vocals, guitar, piano) and makes a mixer page to play, remix and save them.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 song.mp3
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Split-Song.ps1 one.flac two.m4a -OutDir D:\stems -Device Processor
.DESCRIPTION
Leaves a folder "<song> stems" beside each song: six WAV files (44.1 kHz stereo, 32-bit float) and Mixer.html, which opens in any
browser and needs no network. The page opens by itself as soon as the first seconds are split, and the rest keeps arriving while it plays.

The first run asks before it downloads the model's weights (55 MB, from their author's page), because they have terms of their own.
Everything downloaded is checked against a known SHA-256 and kept in the downloads folder beside this script. Nothing is installed.

On Windows it reads whatever Windows can play: MP3, M4A, FLAC, WMA, WAV, and the sound of most videos. Elsewhere, and for other files,
it uses ffmpeg if that is on the path. WAV files at 44.1 kHz need neither.
.PARAMETER Song
One or more songs.
.PARAMETER OutDir
Where the "<song> stems" folders go. Default: beside each song.
.PARAMETER Device
Graphics is any DirectX 12 card on Windows. Processor works everywhere. Auto, the default, takes the graphics card if there is one that
gives the right answers, and the processor otherwise.
.PARAMETER AdapterIndex
Which graphics card, counting from 0. Default: the one with the most memory.
.PARAMETER Weights
The author's 5c90dfd2.safetensors, if you already have it.
.PARAMETER AcceptWeightsTerms
Says that you have read the weights' terms, so that the first run doesn't stop to ask.
.PARAMETER NoMixer
Leaves only the six WAV files.
.PARAMETER NoOpen
Makes the mixer page but doesn't open it.
#>
#requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments)][string[]] $Song,
    [string] $OutDir,
    [ValidateSet('Auto', 'Graphics', 'Processor')][string] $Device = 'Auto',
    [int]    $AdapterIndex = -1,
    [string] $Weights,
    [switch] $AcceptWeightsTerms,
    [switch] $NoMixer,
    [switch] $NoOpen
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$StemNames = 'drums', 'bass', 'other', 'vocals', 'guitar', 'piano'
$Rate = 44100
$Chunk = 343980      # what the model takes at a time, 7.8 s
$Fade = 85995        # how far each chunk reaches into the next one, a quarter of it
$Downloads = Join-Path $PSScriptRoot 'downloads'
$WeightsFile = '5c90dfd2.safetensors'
$WeightsUrl = "https://huggingface.co/adefossez/HTDemucs-6s/resolve/3c5ee475be622df764938de97e4281a7b07ffa58/$WeightsFile"
$WeightsHash = 'D2A1745F0744721F6B8CA5BF469B67C651EA5ED1B52998CAB033B2158609D411'

# ---- the loops that go over every sample; several threads use them at once ----
[NoRunspaceAffinity()]
class StemLoops {
    # whole numbers to floats: 8, 16, 24 or 32 bits a sample
    static [void] FromWhole([byte[]] $raw, [int] $bits, [float[]] $x, [int] $count) {
        [int] $i = 0; [int] $p = 0
        if ($bits -eq 16) { [short[]] $h = [short[]]::new($count); [Buffer]::BlockCopy($raw, 0, $h, 0, 2 * $count); for ($i = 0; $i -lt $count; $i++) { $x[$i] = [float]($h[$i] / 32768.0) } }
        elseif ($bits -eq 32) { [int[]] $w = [int[]]::new($count); [Buffer]::BlockCopy($raw, 0, $w, 0, 4 * $count); for ($i = 0; $i -lt $count; $i++) { $x[$i] = [float]($w[$i] / 2147483648.0) } }
        elseif ($bits -eq 24) { for ($i = 0; $i -lt $count; $i++) { $x[$i] = [float]((([int]$raw[$p] -shl 8) -bor ([int]$raw[$p + 1] -shl 16) -bor ([int]$raw[$p + 2] -shl 24)) / 2147483648.0); $p += 3 } }
        else { for ($i = 0; $i -lt $count; $i++) { $x[$i] = [float](($raw[$i] - 128) / 128.0) } }
    }
    # one channel to two
    static [void] Double([float[]] $one, [float[]] $two, [int] $count) {
        [int] $o = 0; for ([int] $i = 0; $i -lt $count; $i++) { $two[$o] = $one[$i]; $two[$o + 1] = $one[$i]; $o += 2 }
    }
    # adds up what the loudness needs: the sum, the squares of both channels, and the squares of the two together
    static [void] Weigh([float[]] $x, [int] $frames, [double[]] $sums) {
        [double] $s = 0; [double] $q = 0; [double] $m = 0; [double] $l = 0; [double] $r = 0; [int] $p = 0
        for ([int] $i = 0; $i -lt $frames; $i++) { $l = $x[$p]; $r = $x[$p + 1]; $s += $l + $r; $q += $l * $l + $r * $r; $l += $r; $m += $l * $l; $p += 2 }
        $sums[0] += $s; $sums[1] += $q; $sums[2] += $m
    }
    # left and right one after the other, at mean 0 and spread 1; what the song doesn't reach stays silent
    static [void] Load([float[]] $x, [int] $frames, [double] $mean, [double] $dev, [float[]] $chunk) {
        [Array]::Clear($chunk); [int] $p = 0; [int] $r = $chunk.Length / 2; [double] $k = 1 / $dev
        for ([int] $i = 0; $i -lt $frames; $i++) { $chunk[$i] = [float](($x[$p] - $mean) * $k); $chunk[$r] = [float](($x[$p + 1] - $mean) * $k); $p += 2; $r++ }
    }
    # $frames of one stem from $new on, fading over from the chunk before for the first $fade of them (none if there is no chunk before)
    static [void] Finish([float[]] $before, [int] $old, [float[]] $now, [int] $new, [int] $size, [int] $frames, [int] $fade, [double] $dev, [double] $mean, [float[]] $out) {
        [int] $i = 0; [int] $o = 0; [int] $l = $new; [int] $r = $new + $size; [double] $k = 0
        if ($before) {
            [int] $a = $old; [int] $b = $old + $size
            for (; $i -lt $fade; $i++) {
                $k = $i / [double]$fade
                $out[$o] = [float](($before[$a] + ($now[$l] - $before[$a]) * $k) * $dev + $mean); $out[$o + 1] = [float](($before[$b] + ($now[$r] - $before[$b]) * $k) * $dev + $mean)
                $o += 2; $l++; $r++; $a++; $b++
            }
        }
        for (; $i -lt $frames; $i++) { $out[$o] = [float]($now[$l] * $dev + $mean); $out[$o + 1] = [float]($now[$r] * $dev + $mean); $o += 2; $l++; $r++ }
    }
    static [void] ToWhole([float[]] $x, [double] $k, [short[]] $out) { for ([int] $i = 0; $i -lt $x.Length; $i++) { $out[$i] = [short]($x[$i] * $k) } }
}

# ---- reading a song ----

# A WAV file at 44.1 kHz with one or two channels, straight from its bytes. Hands back $false for anything else.
function Read-WavSong([string] $Path, [IO.Stream] $To) {
    $f = [IO.File]::OpenRead($Path)
    try {
        $r = [IO.BinaryReader]::new($f); $text = { [Text.Encoding]::ASCII.GetString($r.ReadBytes(4)) }
        if ($f.Length -lt 44 -or (& $text) -cne 'RIFF') { return $false }
        $null = $r.ReadUInt32(); if ((& $text) -cne 'WAVE') { return $false }
        $kind = 0; $channels = 0; $hz = 0; $bits = 0
        while ($f.Position + 8 -le $f.Length) {
            $id = & $text; [long]$size = $r.ReadUInt32(); $next = $f.Position + $size + $size % 2
            if ($id -ceq 'fmt ') {
                $b = $r.ReadBytes([int]$size); $kind = [BitConverter]::ToUInt16($b, 0); $channels = [BitConverter]::ToUInt16($b, 2); $hz = [BitConverter]::ToUInt32($b, 4); $bits = [BitConverter]::ToUInt16($b, 14)
                if ($kind -eq 0xFFFE -and $size -ge 26) { $kind = [BitConverter]::ToUInt16($b, 24) }
            } elseif ($id -ceq 'data') {
                if ($hz -ne $Rate -or $channels -notin 1, 2 -or -not (($kind -eq 1 -and $bits -in 8, 16, 24, 32) -or ($kind -eq 3 -and $bits -eq 32))) { return $false }
                [long]$left = [Math]::Min($size, $f.Length - $f.Position); if ($size -eq 0 -or $size -ge 4294967000) { $left = $f.Length - $f.Position }      # written by a program that couldn't go back to fill it in
                $frame = $channels * $bits / 8
                while ($left -ge $frame) {
                    $raw = $r.ReadBytes([int][Math]::Min(262144 * $frame, $left - $left % $frame)); if ($raw.Length -lt $frame) { break }
                    $left -= $raw.Length; $n = [int][Math]::Floor($raw.Length / $frame) * $channels
                    $x = [float[]]::new($n); if ($kind -eq 3) { [Buffer]::BlockCopy($raw, 0, $x, 0, 4 * $n) } else { [StemLoops]::FromWhole($raw, $bits, $x, $n) }
                    if ($channels -eq 1) { $one = $x; $x = [float[]]::new(2 * $n); [StemLoops]::Double($one, $x, $n) }
                    $out = [byte[]]::new(4 * $x.Length); [Buffer]::BlockCopy($x, 0, $out, 0, $out.Length); $To.Write($out, 0, $out.Length)
                }
                return $true
            }
            $f.Position = $next
        }
        return $false
    } finally { $f.Dispose() }
}

# Anything Windows can play, through Media Foundation, which also brings it to 44.1 kHz stereo.
function Read-WindowsSong([string] $Path, [IO.Stream] $To) {
    $bind = (Get-Card).Binder::new(); $arena = (Get-Card).Arena; $mem = $arena::new()
    $tP = [IntPtr]; $tU = [uint]; $tI = [int]; $zero = [IntPtr]::Zero; $reader = $want = $got = $zero
    $com = { param($what, $on, $slot, $types, $values) $arena::CheckHr([int]$bind.CallCom($on, $slot, $tI, [Type[]]$types, [object[]]$values), $what) }
    $out = $mem.Alloc(8)
    try {
        $arena::CheckHr([int]$bind.CallExport('mfplat.dll', 'MFStartup', $tI, [Type[]]@($tU, $tU), [object[]]@([uint]0x00020070, [uint]0)), 'MFStartup')
        $url = [Runtime.InteropServices.Marshal]::StringToHGlobalUni($Path)
        try { $arena::CheckHr([int]$bind.CallExport('mfreadwrite.dll', 'MFCreateSourceReaderFromURL', $tI, [Type[]]@($tP, $tP, $tP), [object[]]@($url, $zero, $out)), 'opening the file') } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($url) }
        $reader = $arena::RP($out, 0)
        $arena::CheckHr([int]$bind.CallExport('mfplat.dll', 'MFCreateMediaType', $tI, [Type[]]@($tP), [object[]]@($out)), 'MFCreateMediaType'); $want = $arena::RP($out, 0)
        $kRate = $mem.Guid('5faeeae7-0290-4c31-9e8a-c534f68d9dba'); $kChannels = $mem.Guid('37e48bf5-645e-4c5b-89de-ada9e29b696a'); $kBits = $mem.Guid('f2deb57f-40fa-4764-aa33-ed4f2d1ff669')
        foreach ($g in @(@('48eba18e-f8c9-4687-bf11-0a74c9f96a8f', '73647561-0000-0010-8000-00aa00389b71'), @('f7e34c9a-42e8-4714-b74b-cb29d72c35e5', '00000003-0000-0010-8000-00aa00389b71'))) {      # sound, as 32-bit floats
            & $com 'IMFMediaType::SetGUID' $want 24 @($tP, $tP) @($mem.Guid($g[0]), $mem.Guid($g[1])) }
        foreach ($p in @(@($kRate, $Rate), @($kChannels, 2), @($kBits, 32))) { & $com 'IMFMediaType::SetUINT32' $want 21 @($tP, $tU) @($p[0], [uint]$p[1]) }
        $track = [uint]4294967293L      # the first sound track
        & $com 'asking for 44.1 kHz stereo' $reader 7 @($tU, $tP, $tP) @($track, $zero, $want)
        & $com 'IMFSourceReader::GetCurrentMediaType' $reader 6 @($tU, $tP) @($track, $out); $got = $arena::RP($out, 0); $num = $mem.Alloc(8)
        & $com 'reading the sample rate' $got 7 @($tP, $tP) @($kRate, $num); $hz = $arena::R32($num, 0)
        & $com 'reading the channel count' $got 7 @($tP, $tP) @($kChannels, $num); $channels = $arena::R32($num, 0)
        if ($hz -ne $Rate -or $channels -ne 2) { throw "Windows decoded it at $hz Hz with $channels channels." }
        $actual = $mem.Alloc(8); $flags = $mem.Alloc(8); $time = $mem.Alloc(8); $sOut = $mem.Alloc(8); $bOut = $mem.Alloc(8); $dOut = $mem.Alloc(8)
        do {
            & $com 'reading the song' $reader 9 @($tU, $tU, $tP, $tP, $tP, $tP) @($track, [uint]0, $actual, $flags, $time, $sOut)
            $sample = $arena::RP($sOut, 0)
            if ($sample -ne $zero) {
                & $com 'IMFSample::ConvertToContiguousBuffer' $sample 41 @(, $tP) @(, $bOut); $buffer = $arena::RP($bOut, 0)
                & $com 'IMFMediaBuffer::Lock' $buffer 3 @($tP, $tP, $tP) @($dOut, $zero, $num)
                $b = [byte[]]::new([int]$arena::R32($num, 0)); if ($b.Length) { [Runtime.InteropServices.Marshal]::Copy($arena::RP($dOut, 0), $b, 0, $b.Length); $To.Write($b, 0, $b.Length) }
                $null = $bind.CallCom($buffer, 4, $tI, [Type[]]@(), [object[]]@()); $null = $bind.ReleaseCom($buffer); $null = $bind.ReleaseCom($sample)
            }
        } while (-not ($arena::R32($flags, 0) -band 2))
    } finally { foreach ($o in $got, $want, $reader) { if ($o -ne $zero) { $null = $bind.ReleaseCom($o) } }; $mem.Dispose() }
}

# Writes the song to a file of plain 32-bit floats, left and right by turns, so that a long one never has to fit in memory.
function Read-Song([string] $Path, [string] $Raw) {
    $why = @(); $f = [IO.File]::Create($Raw)
    try {
        if (Read-WavSong $Path $f) { return }
        if ($IsWindows) { try { $f.SetLength(0); Read-WindowsSong $Path $f; if ($f.Length) { return }; $why += 'Windows found no sound in it.' } catch { $why += "Windows can't read it ($($_.Exception.Message))." } }
    } finally { $f.Dispose() }
    if (Get-Command ffmpeg -CommandType Application -ErrorAction Ignore) {
        $said = ffmpeg -nostdin -v error -i $Path -map 0:a:0 -f f32le -ac 2 -ar $Rate -y $Raw 2>&1
        if ($LASTEXITCODE -eq 0 -and (Get-Item -LiteralPath $Raw).Length) { return }
        $why += "ffmpeg can't read it ($("$said".Trim()))."
    } else { $why += 'Installing ffmpeg would add more kinds of files.' }
    throw "Could not read $(Split-Path $Path -Leaf). $($why -join ' ') A WAV file at 44.1 kHz always works."
}

# ---- the weights ----
function Get-Weights {
    if ($Weights) {
        $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Weights)
        if (-not (Test-Path -LiteralPath $path)) { throw "Weights not found: $path" }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $WeightsHash) { throw "$path is not the author's $WeightsFile (its SHA-256 is different)." }
        return $path
    }
    $path = Join-Path $Downloads $WeightsFile
    if (Test-Path -LiteralPath $path) { if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $WeightsHash) { return $path }; Remove-Item -LiteralPath $path }
    Write-Host ''
    Write-Host 'The model needs its weights: 55 MB, once, from huggingface.co/adefossez/HTDemucs-6s, the page of their author, Alexandre Défossez.'
    Write-Host 'They are not covered by this project''s licence. The author says that they were trained on data inside Meta, that this likely makes'
    Write-Host 'them CC BY-NC (no commercial use), and that they can''t make it clearer: https://github.com/adefossez/demucs#license'
    Write-Host ''
    if (-not $AcceptWeightsTerms) {
        $said = try { Read-Host 'Download them on those terms? (y/n)' } catch { '' }
        if ($said -notmatch '^\s*y(es)?\s*$') { throw 'Nothing was downloaded. Run it again and answer y, or add -AcceptWeightsTerms.' }
    }
    Write-Host 'Downloading the weights'
    $null = [IO.Directory]::CreateDirectory($Downloads); $part = "$path.$PID.part"; $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $WeightsUrl -OutFile $part
    if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $WeightsHash) { Remove-Item -LiteralPath $part; throw 'The weights did not arrive intact. Run this again.' }
    [IO.File]::Move($part, $path, $true)
    return $path
}

# ---- what runs the model: a graphics card or the processor ----

# directml/Demucs.ps1, loaded once in a module of its own: its parameters and helpers would get in the way of these.
function Get-Card {
    if (-not $script:Card) {
        $file = Join-Path $PSScriptRoot 'directml/Demucs.ps1'
        $script:Card = New-Module -ArgumentList $file { param($file) . $file; Export-ModuleMember }
        $script:Card | Add-Member -NotePropertyName Binder -NotePropertyValue (& $script:Card { [NativeBinder] })
        $script:Card | Add-Member -NotePropertyName Arena -NotePropertyValue (& $script:Card { [NativeArena] })
    }
    return $script:Card
}
$Card = $null

# Each of these has a Name, Run (one chunk in, six stems out), Check (is it still right?) and Close.
function Open-Graphics([string] $Path, [string[]] $CutAfter) {
    $name = & (Get-Card) { param($path, $index, $cut)
        $script:gpu = [D3D12Context]::new($index)
        if ($index -lt 0 -and $script:gpu.AdapterInfo.VendorId -eq 0x1414) { throw 'Windows only has its software renderer' }
        if (-not (Get-Variable table -Scope Script -ErrorAction Ignore)) { $script:table = Get-DemucsData (Import-DemucsWeights $path) }
        $script:chain = [DemucsChain]::new($script:gpu, $script:table, [DemucsModel]::BranchSteps(), [string[]]@(if ($cut) { [DemucsModel]::BranchSteps() | ForEach-Object { $_[0] } }), [string[]]@(), [uint]0)
        $script:gpu.AdapterInfo.Name
    } $Path $AdapterIndex $CutAfter
    return [pscustomobject]@{ Name = "$name"
        Run   = { param($mix) , (& (Get-Card) { param($mix) $script:chain.Run(@{ mix = (ConvertTo-Bytes $mix) }); , (ConvertTo-Floats $script:chain.Read('stems')) } $mix) }
        Check = { & (Get-Card) {      # made-up music with a known answer: a card at too high a clock gives other numbers, now and then or always
                $script:chain.Run(@{ mix = (ConvertTo-Bytes ([DemucsLoops]::TestMusic([DemucsModel]::Length))) })
                (Get-Match (Get-SavedAnswers)['stems'] (Get-Sample $script:chain.Read('stems'))) -ge 45 } }
        Close = { & (Get-Card) { if ($script:chain) { $script:chain.Dispose(); $script:chain = $null }; if ($script:gpu) { $script:gpu.Dispose(); $script:gpu = $null } } } }
}
function Open-Processor([string] $Path) {      # in a module of its own too
    if (-not $script:Processor) { $script:Processor = New-Module -ArgumentList (Join-Path $PSScriptRoot 'processor/Demucs-Processor.ps1') { param($file) . $file; Export-ModuleMember } }
    & $script:Processor { param($path, $folder) $script:m = Open-DemucsProcessor $path $folder } $Path $Downloads
    return [pscustomobject]@{ Name = "the processor, $([Environment]::ProcessorCount) threads"
        Run = { param($mix) , (& $script:Processor { param($mix) , (Invoke-DemucsProcessor $mix) } $mix) }; Check = { $true }; Close = { & $script:Processor { $script:m = $null; [Grid]::Spare.Clear() } } }
}
$Processor = $null
function Open-Engine([string] $Path) {
    if ($Device -ne 'Processor') {
        if (-not $IsWindows) { if ($Device -eq 'Graphics') { throw 'The graphics card is only used on Windows. Leave out -Device Graphics.' } }
        else {
            $why = ''; $slow = $false
            foreach ($cut in $false, $true) {      # one graph is fastest; a small or slow card may only manage it in pieces
                if ($slow) { break }
                try {
                    $e = Open-Graphics $Path $cut; $clock = [Diagnostics.Stopwatch]::StartNew(); $right = & $e.Check; $took = $clock.Elapsed.TotalSeconds
                    if (-not $right) { $why = "$($e.Name) gives wrong answers" } elseif ($took -gt 7.8 -and $Device -eq 'Auto') { $why = "$($e.Name) is slower than the music"; $slow = $true } else { return $e }
                } catch { $why = $_.Exception.Message }
                try { & (Get-Card) { if ($script:chain) { $script:chain.Dispose() }; if ($script:gpu) { $script:gpu.Dispose() } } } catch { }
                & (Get-Card) { $script:chain = $null; $script:gpu = $null }
            }
            if ($Device -eq 'Graphics') { throw "The graphics card can't be used: $why" }
            Write-Host "No graphics card to use ($why), so this runs on the processor."
        }
    }
    return Open-Processor $Path
}

# ---- splitting ----

# One stem of one part, on a thread of its own: joins it to the part before, adds it to the WAV file and packs it for the page.
$FinishStem = {
    param($Loops, $before, $old, $now, $new, $size, $frames, $fade, $dev, $mean, $file, $page)
    $x = [float[]]::new(2 * $frames); $Loops::Finish($before, $old, $now, $new, $size, $frames, $fade, $dev, $mean, $x)
    $raw = [byte[]]::new(4 * $x.Length); [Buffer]::BlockCopy($x, 0, $raw, 0, $raw.Length); $file.Write($raw, 0, $raw.Length)
    if (-not $page) { return }
    $top = [Math]::Max(1.0, [Math]::Max([double][Linq.Enumerable]::Max($x), -[double][Linq.Enumerable]::Min($x)))      # louder than full scale is scaled, not clipped
    $h = [short[]]::new($x.Length); $Loops::ToWhole($x, 32767 / $top, $h); $raw = [byte[]]::new(2 * $h.Length); [Buffer]::BlockCopy($h, 0, $raw, 0, $raw.Length)
    $m = [IO.MemoryStream]::new(); $z = [IO.Compression.GZipStream]::new($m, [IO.Compression.CompressionLevel]::Fastest, $true); $z.Write($raw, 0, $raw.Length); $z.Dispose()
    $top.ToString('R', [cultureinfo]::InvariantCulture); [Convert]::ToBase64String($m.GetBuffer(), 0, [int]$m.Position)
}

function Write-WavHead([IO.Stream] $f, [long] $frames) {
    $f.Position = 0; $w = [IO.BinaryWriter]::new($f, [Text.Encoding]::ASCII, $true); $bytes = 8 * $frames
    $w.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $w.Write([uint]($bytes + 50)); $w.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $w.Write([uint]18)
    $w.Write([ushort]3); $w.Write([ushort]2); $w.Write([uint]$Rate); $w.Write([uint](8 * $Rate)); $w.Write([ushort]8); $w.Write([ushort]32); $w.Write([ushort]0)
    $w.Write([Text.Encoding]::ASCII.GetBytes('fact')); $w.Write([uint]4); $w.Write([uint]$frames); $w.Write([Text.Encoding]::ASCII.GetBytes('data')); $w.Write([uint]$bytes); $w.Flush()
}

function Write-Mixer([string] $Path, [string] $Title, [string] $Folder, [long] $Count, [long[]] $Starts) {
    # the only words from outside are the song's name: everything but plain letters, digits and spaces goes in as a code
    $safe = -join $(foreach ($c in $Title.ToCharArray()) { if ($c -cmatch '[A-Za-z0-9 ]') { $c } else { '\u{0:x4}' -f [int]$c } })
    $about = "{ title: '$safe', folder: '$Folder', count: $Count, starts: [$($Starts -join ',')], stems: [$(($StemNames | ForEach-Object { "'$_'" }) -join ',')] }"
    [IO.File]::WriteAllText($Path, $MixerPage.Replace('/*SONG*/null', $about))
}

function Split-Song([string] $Path, $Engine) {
    $title = [IO.Path]::GetFileNameWithoutExtension($Path)
    $dir = Join-Path $(if ($OutDir) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir) } else { Split-Path $Path }) "$title stems"
    $null = [IO.Directory]::CreateDirectory($dir); $raw = Join-Path $dir 'song.part'; $page = Join-Path $dir 'Mixer.html'; $folder = 'mixer-parts'
    $files = @(); $song = $null; $pool = $null;
    try {
        Write-Host "Reading $(Split-Path $Path -Leaf)"
        Read-Song $Path $raw
        $song = [IO.File]::OpenRead($raw); [long]$count = [Math]::Floor($song.Length / 8)
        if ($count -lt 1) { throw "There is no sound in $(Split-Path $Path -Leaf)." }
        if ($count -gt 500000000) { throw 'This is longer than three hours, which a WAV file can''t hold. Cut it into pieces.' }
        $read = { param([long]$from, [int]$n) $song.Position = 8 * $from; $b = [byte[]]::new(8 * $n); $song.ReadExactly($b, 0, $b.Length); $x = [float[]]::new(2 * $n); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); , $x }

        # the model wants every song equally loud; a song whose two sides cancel out is measured on both sides instead
        $sums = [double[]]::new(3)      # beware: [Math]::Max(0, 0.4) is 0 here, because the 0 makes it whole numbers
        for ([long]$p = 0; $p -lt $count; $p += 1048576) { $n = [int][Math]::Min(1048576, $count - $p); [StemLoops]::Weigh((& $read $p $n), $n, $sums) }
        $mean = $sums[0] / (2 * $count); $both = [Math]::Sqrt([Math]::Max(0.0, $sums[1] / (2 * $count) - $mean * $mean)); $middle = [Math]::Sqrt([Math]::Max(0.0, $sums[2] / (4 * $count) - $mean * $mean))
        $dev = [Math]::Max($middle, 0.1 * $both) + 1e-8

        # where chunks start: the last one ends where the song does, so that it hears as much of it as the others
        $at = [System.Collections.Generic.List[long]]::new(); $at.Add(0); $hop = $Chunk - $Fade
        while ($at[-1] + $Chunk -lt $count) { $at.Add([Math]::Min($at[-1] + $hop, $count - $Chunk)) }
        # where parts start: at the last quarter of the chunk before, where the fade is
        $starts = [long[]]@(for ($i = 0; $i -lt $at.Count; $i++) { if ($i) { $at[$i - 1] + $hop } else { 0 } })

        if (-not $NoMixer) {
            $parts = Join-Path $dir $folder; $null = [IO.Directory]::CreateDirectory($parts); Get-ChildItem -LiteralPath $parts -Filter '*.js' | Where-Object Name -Match '^\d{4,}\.js$' | Remove-Item
            Write-Mixer $page $title $folder $count $starts
        }
        $files = @(foreach ($n in $StemNames) { $f = [IO.File]::Create((Join-Path $dir "$n.wav")); $files += $f; Write-WavHead $f $count; $f })
        $pool = [runspacefactory]::CreateRunspacePool(1, [Math]::Clamp([Environment]::ProcessorCount, 1, 6)); $pool.Open(); $jobs = @()
        $finish = {      # waits for the six threads of the part before, and writes its page file
            if ($jobs) {
                $said = @(foreach ($j in $jobs) { , @($j.Shell.EndInvoke($j.Wait)); if ($j.Shell.HadErrors) { throw $j.Shell.Streams.Error[0].Exception }; $j.Shell.Dispose() })
                if (-not $NoMixer) {
                    $name = Join-Path $parts ('{0:d4}.js' -f $jobs[0].Part)
                    [IO.File]::WriteAllText("$name.part", "part($($jobs[0].Part), [$(($said | ForEach-Object { $_[0] }) -join ',')], [$(($said | ForEach-Object { "'" + $_[1] + "'" }) -join ',')])"); [IO.File]::Move("$name.part", $name, $true)
                    if ($jobs[0].Part -eq 0 -and -not $NoOpen) { try { Start-Process $page } catch { Write-Host "Open $page to play it." } }
                }
            }
        }
        $clock = [Diagnostics.Stopwatch]::StartNew(); $mix = [float[]]::new(2 * $Chunk); $before = $null
        for ($i = 0; $i -lt $at.Count; $i++) {
            $n = [int][Math]::Min($Chunk, $count - $at[$i]); [StemLoops]::Load((& $read $at[$i] $n), $n, $mean, $dev, $mix)
            $now = [float[]](& $Engine.Run $mix)
            . $finish
            $frames = [int]($(if ($i + 1 -lt $at.Count) { $starts[$i + 1] } else { $count }) - $starts[$i]); $new = [int]($starts[$i] - $at[$i])
            $jobs = @(for ($s = 0; $s -lt 6; $s++) {
                    $shell = [powershell]::Create(); $shell.RunspacePool = $pool; $o = 2 * $s * $Chunk
                    $null = $shell.AddScript($FinishStem).AddArgument([StemLoops]).AddArgument($before).AddArgument($o + $hop).AddArgument($now).AddArgument($o + $new).AddArgument($Chunk).AddArgument($frames).AddArgument($Fade).AddArgument($dev).AddArgument($mean / 6).AddArgument($files[$s]).AddArgument(-not $NoMixer)
                    [pscustomobject]@{ Shell = $shell; Wait = $shell.BeginInvoke(); Part = $i }
                })
            $before = $now
            [GC]::Collect()      # what each part leaves behind is big, and .NET would let gigabytes of it pile up
            Write-Progress 'Splitting' "$([int](100 * ($i + 1) / $at.Count))%" -PercentComplete (100 * ($i + 1) / $at.Count)
        }
        . $finish
        $took = $clock.Elapsed.TotalSeconds; Write-Progress 'Splitting' -Completed
        if (-not (& $Engine.Check)) { throw "$($Engine.Name) started giving wrong answers during this song, so don't trust these stems. Run it again with -Device Processor. A card does this when its clock is set too high." }
        Write-Host ('Six stems{0} are in {1}' -f $(if ($NoMixer) { '' } else { ' and Mixer.html' }), $dir)
        Write-Host ('{0}:{1:d2} of music in {2:n1} s, {3:n1} times real time, on {4}' -f [Math]::Floor($count / $Rate / 60), [int][Math]::Floor($count / $Rate % 60), $took, ($count / $Rate / $took), $Engine.Name)
    } finally {
        if ($pool) { $pool.Dispose() }; if ($song) { $song.Dispose() }; foreach ($f in $files) { $f.Dispose() }
        if (Test-Path -LiteralPath $raw) { Remove-Item -LiteralPath $raw }
    }
}

# ---- the mixer page: one file, no libraries, no network ----
$MixerPage = @'
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Mixer</title>
<style>
:root { color-scheme: light dark; --ink: light-dark(#1b1d21, #ecedf0); --soft: light-dark(#666b75, #9aa0ab); --page: light-dark(#f4f4f2, #131417); --panel: light-dark(#fff, #1d1f24); --line: light-dark(#dcdcd8, #32353c); --accent: light-dark(#1f5fd1, #7fb0ff) }
* { box-sizing: border-box }
body { margin: 0; background: var(--page); color: var(--ink); font: 16px/1.4 system-ui, sans-serif }
main { max-width: 1000px; margin: 0 auto; padding: 24px 16px 48px }
h1 { font-size: 22px; margin: 0 0 16px; overflow-wrap: anywhere }
button { font: inherit; color: inherit; background: var(--panel); border: 1px solid var(--line); border-radius: 8px; padding: 8px 14px; cursor: pointer }
button:hover { border-color: var(--soft) }
button:disabled { opacity: .5; cursor: default }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px }
#play, #save { background: var(--accent); border-color: var(--accent); color: light-dark(#fff, #10131a); font-weight: 600; min-width: 92px }
.bar { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; margin-bottom: 14px }
.bar .gap { flex: 1 }
#time { font-variant-numeric: tabular-nums; color: var(--soft) }
.stem { display: grid; grid-template-columns: 76px 1fr 200px auto; gap: 12px; align-items: center; background: var(--panel); border: 1px solid var(--line); border-radius: 10px; padding: 8px 12px; margin-bottom: 8px }
.stem.off canvas { opacity: .25 }
.name { font-weight: 600; text-transform: capitalize }
canvas { width: 100%; height: 52px; display: block; cursor: pointer; touch-action: manipulation }
.level { display: flex; align-items: center; gap: 8px }
.level input { flex: 1; min-width: 0; accent-color: var(--stem) }
.level output { width: 46px; text-align: right; font-variant-numeric: tabular-nums; color: var(--soft); font-size: 14px }
.keys { display: flex; gap: 6px }
.keys button { padding: 6px 10px; font-size: 14px }
.keys button[aria-pressed=true] { background: var(--stem); border-color: var(--stem); color: #10131a; font-weight: 600 }
#say { min-height: 1.4em; color: var(--soft); font-size: 14px }
@media (max-width: 700px) {
  .stem { grid-template-columns: 1fr auto; gap: 6px 12px }
  .stem canvas { grid-column: 1 / -1; grid-row: 2 }
  .level { grid-column: 1 / -1; grid-row: 3 }
}
</style>
<main>
  <h1 id="title"></h1>
  <div class="bar">
    <button id="play">Play</button><button id="start">To the start</button><span id="time"></span>
    <span class="gap"></span>
    <button id="reset">Reset</button><button id="save">Save mix</button>
  </div>
  <div id="stems"></div>
  <p id="say" role="status"></p>
</main>
<script>
'use strict'
const song = /*SONG*/null
const rate = 44100, count = song.count, starts = song.starts, parts = starts.length, $ = id => document.getElementById(id)
const length = i => (i + 1 < parts ? starts[i + 1] : count) - starts[i]
const partAt = p => { let i = 0; while (i + 1 < parts && starts[i + 1] <= p) i++; return i }
const clock = p => { const s = Math.floor(p / rate); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0') }
const say = text => { $('say').textContent = text }
document.title = song.title + ' mixer'; $('title').textContent = song.title

// ---- reading the parts: each is a script beside this page, because a page opened from a folder may not read other files ----
const asked = new Map(), kept = new Map()
window.part = (i, scales, packed) => { const a = asked.get(i); if (a) a.yes({ scales, packed }) }
const pause = ms => new Promise(r => setTimeout(r, ms))
function fetchPart(i) {
  if (!asked.has(i)) {
    const a = {}; a.got = new Promise((yes, no) => { a.yes = yes; a.no = no }).finally(() => asked.delete(i)); asked.set(i, a)
    const s = document.createElement('script'); s.src = song.folder + '/' + String(i).padStart(4, '0') + '.js'
    s.onload = s.onerror = () => { s.remove(); a.no() }      // after part() has been called, this no is ignored
    document.head.append(s)
  }
  return asked.get(i).got
}
async function unpack(text) {
  const b = Uint8Array.fromBase64 ? Uint8Array.fromBase64(text) : Uint8Array.from(atob(text), c => c.charCodeAt(0))
  return new Int16Array(await new Response(new Blob([b]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer())
}
let ready = 0      // parts that are known to be there
async function readPart(i) {
  for (;;) {
    let got; try { got = await fetchPart(i) } catch { got = null }
    if (got) { ready = Math.max(ready, i + 1); return { scales: got.scales, data: await Promise.all(got.packed.map(unpack)) } }
    if (!playing) say(`The song is still being split: ${ready} of ${parts} parts are here.`)
    await pause(1000)
  }
}
function getPart(i) {      // a few parts stay in memory, so a long song takes no more room than a short one
  let p = kept.get(i); if (p) kept.delete(i); else p = readPart(i)
  kept.set(i, p); while (kept.size > 6) kept.delete(kept.keys().next().value)
  return p
}

// ---- the stems ----
const colors = { drums: '#f2a33a', bass: '#e5709b', other: '#9aa5b5', vocals: '#5aa9f0', guitar: '#5fc08a', piano: '#b48cf0' }
const bins = 24      // columns of the drawing for each part
const stems = song.stems.map(name => {
  const row = document.createElement('div'); row.className = 'stem'; row.style.setProperty('--stem', colors[name] || '#9aa5b5')
  row.innerHTML = '<span class="name"></span><canvas></canvas><div class="level"><input type="range" min="0" max="150" value="100"><output>100%</output></div><div class="keys"><button aria-pressed="false">Mute</button><button aria-pressed="false">Solo</button></div>'
  $('stems').append(row)
  const [mute, solo] = row.querySelectorAll('button'), slider = row.querySelector('input'), canvas = row.querySelector('canvas')
  const s = { name, row, canvas, slider, out: row.querySelector('output'), mute, solo, gain: null, peaks: new Float32Array(parts * bins) }
  row.querySelector('.name').textContent = name; slider.setAttribute('aria-label', name + ' level')
  mute.setAttribute('aria-label', 'Mute ' + name); solo.setAttribute('aria-label', 'Solo ' + name)
  slider.oninput = change; slider.ondblclick = () => { slider.value = 100; change() }
  for (const b of [mute, solo]) b.onclick = () => { b.setAttribute('aria-pressed', b.getAttribute('aria-pressed') !== 'true'); change() }
  canvas.onclick = e => { const r = canvas.getBoundingClientRect(); seek((e.clientX - r.left) / r.width * count) }
  return s
})
const on = b => b.getAttribute('aria-pressed') === 'true'
function levels() { const any = stems.some(s => on(s.solo)); return stems.map(s => on(s.mute) || any && !on(s.solo) ? 0 : s.slider.value / 100) }
function change() {
  levels().forEach((v, n) => {
    const s = stems[n]; s.out.textContent = s.slider.value + '%'; s.row.classList.toggle('off', v === 0)
    if (s.gain) s.gain.gain.setTargetAtTime(v, sound.currentTime, 0.015)
  })
}

// ---- playing: every part of every stem is handed over early with its exact start, so they stay together to the sample ----
let sound = null, playing = false, turn = 0, at = 0, zero = 0, from = 0, live = []
const now = () => playing ? Math.max(from, Math.min(count, from + (sound.currentTime - zero) * rate)) : at
function hush() { turn++; for (const n of live) { n.onended = null; n.stop(); n.disconnect() } live = [] }
async function play() {
  if (!sound) {
    sound = new AudioContext({ sampleRate: rate })
    for (const s of stems) { s.gain = sound.createGain(); s.gain.connect(sound.destination) }
    levels().forEach((v, n) => { stems[n].gain.gain.value = v })
  }
  await sound.resume(); if (at >= count) at = 0
  hush(); const mine = turn; from = Math.floor(at); let i = partAt(from)
  $('play').textContent = 'Pause'; const first = await getPart(i); if (mine !== turn) return
  zero = Math.ceil((sound.currentTime + 0.1) * rate) / rate; playing = true; say(''); let have = first
  for (; i < parts; i++) {
    have = have || await getPart(i); if (mine !== turn) return
    let skip = Math.max(0, from - starts[i]), when = zero + (starts[i] + skip - from) / rate
    if (when < sound.currentTime + 0.02) {      // the song isn't split this far yet: wait, then carry on from here
      from = starts[i] + skip; zero = Math.ceil((sound.currentTime + 0.1) * rate) / rate; when = zero
    }
    stems.forEach((s, n) => {
      const x = have.data[n], size = length(i), b = sound.createBuffer(2, size, rate), l = b.getChannelData(0), r = b.getChannelData(1), k = have.scales[n] / 32767
      for (let j = 0; j < size; j++) { l[j] = x[2 * j] * k; r[j] = x[2 * j + 1] * k }
      const node = sound.createBufferSource(); node.buffer = b; node.connect(s.gain); node.start(when, skip / rate); live.push(node)
      node.onended = () => { node.disconnect(); live = live.filter(q => q !== node) }
    })
    have = null
    while (mine === turn && i + 1 < parts && starts[i + 1] - now() > 6 * rate) await pause(200)
    if (mine !== turn) return
  }
}
function halt() { at = now(); playing = false; hush(); $('play').textContent = 'Play' }
function seek(p) { const go = playing; if (go) halt(); at = Math.max(0, Math.min(count - 1, p)); if (go) play(); draw() }
$('play').onclick = () => { if ($('play').textContent === 'Pause') halt(); else play() }
$('start').onclick = () => seek(0)
$('reset').onclick = () => { for (const s of stems) { s.slider.value = 100; s.mute.setAttribute('aria-pressed', false); s.solo.setAttribute('aria-pressed', false) } change() }
document.onkeydown = e => {
  if (e.target.tagName === 'BUTTON' && e.key === ' ' || e.ctrlKey || e.metaKey || e.altKey) return
  if (e.key === ' ') { e.preventDefault(); $('play').click() }
  if (e.target.type !== 'range' && (e.key === 'ArrowLeft' || e.key === 'ArrowRight')) seek(now() + (e.key === 'ArrowLeft' ? -5 : 5) * rate)
}

// ---- drawing ----
function draw() {
  const p = now(); $('time').textContent = clock(p) + ' / ' + clock(count)
  if (playing && p >= count) { halt(); at = 0 }
  for (const s of stems) {
    const w = Math.round(s.canvas.clientWidth * devicePixelRatio), h = Math.round(s.canvas.clientHeight * devicePixelRatio)
    if (s.canvas.width !== w || s.canvas.height !== h) { s.canvas.width = w; s.canvas.height = h }
    const c = s.canvas.getContext('2d'); c.clearRect(0, 0, w, h); const step = 3 * devicePixelRatio, x0 = p / count * w
    for (let x = 0; x < w; x += step) {
      const a = (x / w) * count, i = partAt(a), j = Math.min(bins - 1, Math.floor((a - starts[i]) / length(i) * bins)), v = Math.min(1, Math.sqrt(s.peaks[i * bins + j]))
      c.globalAlpha = x <= x0 ? 1 : 0.4; c.fillStyle = colors[s.name] || '#9aa5b5'; const tall = Math.max(devicePixelRatio, v * h); c.fillRect(x, (h - tall) / 2, step * 0.66, tall)
    }
    c.globalAlpha = 1; c.fillStyle = getComputedStyle(document.body).color; c.fillRect(x0, 0, devicePixelRatio, h)
  }
}
async function measure() {
  for (let i = 0; i < parts; i++) {
    const p = kept.has(i) ? await kept.get(i) : await readPart(i), size = length(i)
    stems.forEach((s, n) => {
      const x = p.data[n]
      for (let j = 0; j < bins; j++) { let top = 0; const z = 2 * Math.floor((j + 1) * size / bins); for (let q = 2 * Math.floor(j * size / bins); q < z; q += 7) { const v = Math.abs(x[q]); if (v > top) top = v } s.peaks[i * bins + j] = top / 32767 * p.scales[n] }
    })
    draw(); await pause(0)
  }
  if (!saving) say('')
}
setInterval(() => { if (playing) draw() }, 50); window.onresize = draw

// ---- saving: the same sum in whole numbers, read once for its loudest point and once to write it ----
let saving = false
async function mixPart(i, v) {
  const p = await readPart(i), size = 2 * length(i), y = new Float32Array(size)
  stems.forEach((s, n) => { const x = p.data[n], k = v[n] * p.scales[n] / 32767; if (k) for (let j = 0; j < size; j++) y[j] += x[j] * k })
  return y
}
async function makeMix(v, step) {
  let top = 0
  for (let i = 0; i < parts; i++) { step(i / parts / 2); for (const q of await mixPart(i, v)) { const a = Math.abs(q); if (a > top) top = a } }
  const turned = top > 1 ? 1 / top : 1, head = new DataView(new ArrayBuffer(44)), out = [head.buffer], bytes = 4 * count
  const word = (o, t) => { for (let j = 0; j < 4; j++) head.setUint8(o + j, t.charCodeAt(j)) }
  word(0, 'RIFF'); head.setUint32(4, 36 + bytes, true); word(8, 'WAVE'); word(12, 'fmt '); head.setUint32(16, 16, true); head.setUint16(20, 1, true); head.setUint16(22, 2, true)
  head.setUint32(24, rate, true); head.setUint32(28, 4 * rate, true); head.setUint16(32, 4, true); head.setUint16(34, 16, true); word(36, 'data'); head.setUint32(40, bytes, true)
  for (let i = 0; i < parts; i++) {
    step(0.5 + i / parts / 2); const y = await mixPart(i, v), w = new Int16Array(y.length)
    for (let j = 0; j < y.length; j++) w[j] = Math.round(y[j] * turned * 32767)
    out.push(new Blob([w]))
  }
  return { file: new Blob(out, { type: 'audio/wav' }), turned }
}
$('save').onclick = async () => {
  const v = levels(); if (!v.some(q => q)) { say('Every stem is off, so there is nothing to save.'); return }
  saving = true; $('save').disabled = true
  const made = await makeMix(v, d => say(`Saving the mix: ${Math.round(100 * d)}%`)), a = document.createElement('a')
  a.href = URL.createObjectURL(made.file); a.download = song.title + ' mix.wav'; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 60000)
  say('Saved as "' + a.download + '" where your browser keeps downloads.' + (made.turned < 1 ? ` Turned down ${(-20 * Math.log10(made.turned)).toFixed(1)} dB so that nothing clips.` : ''))
  saving = false; $('save').disabled = false
}
draw(); measure()
</script>
</html>
'@

# ---- running it ----
if ($MyInvocation.InvocationName -eq '.') { return }      # loaded for its functions
try {
    if (-not $Song) { Write-Host 'Drag a song into this window and press Enter.'; $Song = @((Read-Host 'Song').Trim().Trim('"', "'")) }
    $paths = @(foreach ($s in $Song) {
            $p = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($s)
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "Song not found: $p" }; $p })
    $weightPath = Get-Weights
    Write-Host 'Getting the model ready'
    $Engine = Open-Engine $weightPath; Write-Host "Running on $($Engine.Name)"; $failed = 0
    try { foreach ($p in $paths) { try { Split-Song $p $Engine } catch { $failed++; Write-Host $_.Exception.Message -ForegroundColor Red } } } finally { & $Engine.Close }
    if ($failed) { exit 1 }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Verbose ($_ | Out-String)      # where it happened, with -Verbose
    exit 1
}
