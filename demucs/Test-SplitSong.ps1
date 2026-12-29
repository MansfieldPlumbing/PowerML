<#
.SYNOPSIS
Checks everything in Split-Song.ps1 but the model: reading songs, cutting them into chunks, joining the chunks, the WAV files and the mixer's files.
Needs no weights, no song and no graphics card. A stand-in model hands back six known shares of what it is given, so the right answer is known.
.PARAMETER Runtime
Also downloads ONNX Runtime the way Split-Song.ps1 does (7 to 14 MB), into its downloads folder, and runs a model of one sum with it.
.EXAMPLE
pwsh -ExecutionPolicy Bypass -File .\Test-SplitSong.ps1
#>
#requires -Version 7.4
param([switch] $Runtime)
$withRuntime = $Runtime
. (Join-Path $PSScriptRoot 'Split-Song.ps1')
$ErrorActionPreference = 'Stop'

class SplitCheck {
    # a few steady tones, left and right different, then as one WAV file's bytes
    static [float[]] Tones([int] $frames, [int] $hz, [double] $size) {
        [float[]] $x = [float[]]::new(2 * $frames); [double] $t = 0
        for ([int] $i = 0; $i -lt $frames; $i++) {
            $t = 6.283185307179586 * $i / $hz
            $x[2 * $i] = [float]($size * (0.5 * [Math]::Sin(220 * $t) + 0.3 * [Math]::Sin(1375.5 * $t))); $x[2 * $i + 1] = [float]($size * (0.5 * [Math]::Sin(220 * $t) + 0.3 * [Math]::Cos(702.25 * $t)))
        }
        return $x
    }
    static [byte[]] Whole([float[]] $x, [int] $bits) {
        [int] $w = $bits / 8; [byte[]] $b = [byte[]]::new($w * $x.Length); [double] $k = [Math]::Pow(2, $bits - 1)
        for ([int] $i = 0; $i -lt $x.Length; $i++) {
            [long] $v = [Math]::Clamp([Math]::Round($x[$i] * $k), -$k, $k - 1); if ($bits -eq 8) { $v += 128 }
            for ([int] $j = 0; $j -lt $w; $j++) { $b[$w * $i + $j] = [byte](($v -shr (8 * $j)) -band 255) }
        }
        return $b
    }
    # the largest difference between $x times $k plus $more and $y
    static [double] Apart([float[]] $x, [double] $k, [double] $more, [float[]] $y) {
        [double] $top = 0; [double] $d = 0
        for ([int] $i = 0; $i -lt $x.Length; $i++) { $d = $x[$i] * $k + $more - $y[$i]; if ($d -lt 0) { $d = -$d }; if ($d -gt $top -or $d -ne $d) { $top = $d } }
        return $top
    }
    static [void] Share([float[]] $mix, [float[]] $out) {
        [int] $o = 0; for ([int] $s = 1; $s -le 6; $s++) { [double] $k = $s / 21.0; for ([int] $i = 0; $i -lt $mix.Length; $i++) { $out[$o++] = [float]($mix[$i] * $k) } }
    }
}
$chunks = [System.Collections.Generic.List[double]]::new()      # the loudest number the model was given each time
$standIn = [pscustomobject]@{ Name = 'a stand-in'; Check = { $true }; Close = { }
    Run = { param($mix) $chunks.Add([Math]::Max([Linq.Enumerable]::Max($mix), -[Linq.Enumerable]::Min($mix))); $y = [float[]]::new(12 * $Chunk); [SplitCheck]::Share($mix, $y); , $y } }

$work = Join-Path ([IO.Path]::GetTempPath()) "split-song-test-$PID"; $null = [IO.Directory]::CreateDirectory($work)
$NoOpen = $true; $OutDir = $work; $bad = 0
function Write-Wav([string] $name, [byte[]] $data, [int] $kind, [int] $channels, [int] $bits, [int] $hz = 44100, [switch] $NoLength) {
    $path = Join-Path $work $name; $w = [IO.BinaryWriter]::new([IO.File]::Create($path)); $say = { param($t) $w.Write([Text.Encoding]::ASCII.GetBytes($t)) }
    & $say 'RIFF'; $w.Write([uint](36 + $data.Length)); & $say 'WAVEfmt '; $w.Write([uint]16); $w.Write([ushort]$kind); $w.Write([ushort]$channels); $w.Write([uint]$hz); $w.Write([uint]($hz * $channels * $bits / 8)); $w.Write([ushort]($channels * $bits / 8)); $w.Write([ushort]$bits)
    & $say 'junk'; $w.Write([uint]3); $w.Write([byte[]](1, 2, 3, 0)); & $say 'data'; $w.Write([uint]$(if ($NoLength) { [uint]::MaxValue } else { $data.Length })); $w.Write($data); $w.Dispose(); return $path
}
function Get-Bytes([float[]] $x) { $b = [byte[]]::new(4 * $x.Length); [Buffer]::BlockCopy($x, 0, $b, 0, $b.Length); return , $b }
function Read-Stem([string] $dir, [string] $name) {
    $b = [IO.File]::ReadAllBytes((Join-Path $dir "$name.wav")); $n = [BitConverter]::ToUInt32($b, 54); if ($n -ne $b.Length - 58) { throw "$name.wav says $n bytes and has $($b.Length - 58)" }
    $x = [float[]]::new($n / 4); [Buffer]::BlockCopy($b, 58, $x, 0, $n); return , $x
}
# the page's files, put back together the way the page does it
function Read-Page([string] $dir, [int] $stem) {
    $all = [System.Collections.Generic.List[float]]::new()
    foreach ($f in Get-ChildItem -LiteralPath (Join-Path $dir 'mixer-parts') | Sort-Object Name) {
        if ([IO.File]::ReadAllText($f.FullName) -notmatch '^part\((\d+), \[([^\]]+)\], \[([^\]]+)\]\)$') { throw "$($f.Name) is not in the page's form" }
        $k = [double]::Parse($Matches[2].Split(',')[$stem], [cultureinfo]::InvariantCulture) / 32767; $b = [Convert]::FromBase64String($Matches[3].Split(',')[$stem].Trim("'"))
        $m = [IO.MemoryStream]::new(); $z = [IO.Compression.GZipStream]::new([IO.MemoryStream]::new($b), [IO.Compression.CompressionMode]::Decompress); $z.CopyTo($m); $z.Dispose()
        $h = [short[]]::new($m.Length / 2); [Buffer]::BlockCopy($m.ToArray(), 0, $h, 0, $m.Length); $x = [float[]]::new($h.Length); for ($i = 0; $i -lt $h.Length; $i++) { $x[$i] = $h[$i] * $k }; $all.AddRange($x)
    }
    return , $all.ToArray()
}
function Test-Song([string] $what, [string] $path, [float[]] $want, [double] $near = 1e-6, [switch] $Page, [int] $Parts = 0) {
    $why = @(); $chunks.Clear(); $mean = [Linq.Enumerable]::Average($want)      # a song's offset from zero is dealt out evenly, whatever the model says
    try {
        Split-Song $path $standIn 6>$null; $dir = Join-Path $work "$([IO.Path]::GetFileNameWithoutExtension($path)) stems"
        for ($s = 0; $s -lt 6; $s++) {
            $got = Read-Stem $dir $StemNames[$s]
            if ($got.Length -ne $want.Length) { $why += "$($StemNames[$s]) has $($got.Length / 2) samples, not $($want.Length / 2)"; break }
            $k = ($s + 1) / 21; $d = [SplitCheck]::Apart($want, $k, $mean * (1 / 6 - $k), $got); if (-not ($d -le $near)) { $why += "$($StemNames[$s]) is off by $d" }
            if ($Page -and $s -in 0, 5) { $d = [SplitCheck]::Apart($got, 1, 0, (Read-Page $dir $s)); if (-not ($d -le 6e-5)) { $why += "the page's $($StemNames[$s]) is off by $d" } }
        }
        if ($Parts -and $chunks.Count -ne $Parts) { $why += "$($chunks.Count) chunks, not $Parts" }
        if (Test-Path -LiteralPath (Join-Path $dir 'song.part')) { $why += 'a working file was left behind' }
    } catch { $why += $_.Exception.Message }
    if ($why) { $script:bad++; "  WRONG   ${what}: $($why -join '; ')" } else { "  ok      $what" }
}

try {
    "PowerShell $($PSVersionTable.PSVersion), $([Environment]::OSVersion.VersionString)"
    $hop = $Chunk - $Fade
    foreach ($t in @(@(1, 1), @(1000, 1), @(($Chunk - 1), 1), @($Chunk, 1), @(($Chunk + 1), 2), @(($Chunk + $hop), 2), @(($Chunk + $hop + 1), 3), @((3 * $hop + 77777), 3), @(1323000, 5))) {
        $x = [SplitCheck]::Tones($t[0], 44100, 1); Test-Song ('{0:n0} samples, {1} chunk{2}' -f $t[0], $t[1], $(if ($t[1] -gt 1) { 's' })) (Write-Wav "long $($t[0]).wav" (Get-Bytes $x) 3 2 32) $x -Page -Parts $t[1]
    }
    $x = [SplitCheck]::Tones(400000, 44100, 1); $one = [float[]]::new(400000); for ($i = 0; $i -lt 400000; $i++) { $one[$i] = $x[2 * $i] }; $twice = [float[]]::new(800000); [StemLoops]::Double($one, $twice, 400000)
    foreach ($b in 8, 16, 24, 32) { Test-Song "$b bits" (Write-Wav "bits $b.wav" ([SplitCheck]::Whole($x, $b)) 1 2 $b) $x ([Math]::Pow(2, - $b) * 1.01 + 1e-6) }
    Test-Song 'one channel, 16 bits' (Write-Wav 'mono.wav' ([SplitCheck]::Whole($one, 16)) 1 1 16) $twice 2e-5
    Test-Song 'one channel, floats' (Write-Wav 'mono float.wav' (Get-Bytes $one) 3 1 32) $twice
    Test-Song 'a file that never got its length' (Write-Wav 'no length.wav' (Get-Bytes $x) 3 2 32 -NoLength) $x
    Test-Song 'silence' (Write-Wav 'silence.wav' ([byte[]]::new(3200000)) 3 2 32) ([float[]]::new(800000)) 0 -Page
    $loud = [SplitCheck]::Tones(400000, 44100, 6); Test-Song 'four times too loud, and nothing clips' (Write-Wav 'loud.wav' (Get-Bytes $loud) 3 2 32) $loud 5e-6 -Page
    $faint = [SplitCheck]::Tones(400000, 44100, 1e-4); Test-Song 'very quiet' (Write-Wav 'faint.wav' (Get-Bytes $faint) 3 2 32) $faint 1e-9
    $away = [float[]]$twice.Clone(); for ($i = 1; $i -lt $away.Length; $i += 2) { $away[$i] = - $away[$i] }; Test-Song 'two sides that cancel out' (Write-Wav 'away.wav' (Get-Bytes $away) 3 2 32) $away
    if ($chunks[0] -gt 30) { $bad++; "  WRONG   the model was given numbers up to $($chunks[0]) for it" }
    $odd = "it's [50%] #1 & caf$([char]0xe9) $([char]0x97f3)"; Test-Song "a name like $odd" (Write-Wav "$odd.wav" (Get-Bytes $x) 3 2 32) $x -Page
    if ([IO.File]::ReadAllText((Join-Path $work "$odd stems/Mixer.html")) -notmatch "title: 'it\\u0027s \\u005b50\\u0025\\u005d \\u00231 \\u0026 caf\\u00e9 \\u97f3'") { $bad++; '  WRONG   the name in Mixer.html' }

    # a rate that has to be changed: Windows does it, or ffmpeg elsewhere; the ends ring a little, so only the middle counts
    if ($IsWindows -or (Get-Command ffmpeg -ErrorAction Ignore)) {
        $path = Write-Wav 'rate.wav' ([SplitCheck]::Whole([SplitCheck]::Tones(480000, 48000, 1), 16)) 1 2 16 48000; $raw = Join-Path $work 'rate.f32'
        try {
            Read-Song $path $raw; $b = [IO.File]::ReadAllBytes($raw); $x = [SplitCheck]::Tones(441000, 44100, 1); $n = [int]($b.Length / 8); $got = [float[]]::new(200000); $want = [float[]]::new(200000)
            [Buffer]::BlockCopy($b, 800000, $got, 0, 800000); [Array]::Copy($x, 200000, $want, 0, 200000); $d = [SplitCheck]::Apart($want, 1, 0, $got)
            if ([Math]::Abs($n - 441000) -gt 100 -or $d -gt 0.01) { $bad++; "  WRONG   48 kHz to 44.1 kHz: $n samples, off by $d" } else { '  ok      48 kHz to 44.1 kHz, off by {0:n5} at most, {1} samples' -f $d, $n }
        } catch { $bad++; "  WRONG   48 kHz to 44.1 kHz: $($_.Exception.Message)" }
    }
    [IO.File]::WriteAllText((Join-Path $work 'not a song.mp3'), 'words'); $said = try { Split-Song (Join-Path $work 'not a song.mp3') $standIn 6>$null; '' } catch { $_.Exception.Message }
    if ($said -notlike 'Could not read not a song.mp3.*') { $bad++; "  WRONG   a file with no sound: $said" } else { "  ok      a file with no sound is refused: $said" }
    if ($withRuntime) {
        try {
            . (Join-Path $PSScriptRoot 'directml/Demucs-Cpu.ps1'); Import-Runtime $Downloads
            $g = [OnnxGraph]::new(); $n = [OnnxNode]::new(); $n.Name = 'twice'; $n.Op = 'Add'; $n.In = 'mix', 'mix'; $n.Out = , 'stems'; $g.Nodes.Add($n)
            foreach ($p in @($g.Inputs, 'mix'), @($g.Outputs, 'stems')) { $v = [OnnxValue]::new(); $v.Name = $p[1]; $v.Type = 1; $v.Dims = 1, 2, 3; $p[0].Add($v) }
            Write-Onnx $g (Join-Path $work 'twice.onnx'); $made = New-Session (Join-Path $work 'twice.onnx') 1; $got = Invoke-DemucsProcessor $made ([float[]](1, 2, 3, 4, 5, 6)) 3; Close-DemucsProcessor $made
            if ("$got" -ne '2 4 6 8 10 12') { $bad++; "  WRONG   ONNX Runtime: $got" } else { '  ok      ONNX Runtime comes, is what it should be, and adds' }
        } catch { $bad++; "  WRONG   ONNX Runtime: $($_.Exception.Message)" }
    }
    ''; if ($bad) { "$bad WRONG" } else { 'ALL RIGHT' }
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
if ($bad) { exit 1 }
