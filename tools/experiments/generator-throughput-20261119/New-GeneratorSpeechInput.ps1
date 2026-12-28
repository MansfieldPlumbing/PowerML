# Write the generator's looped-span input (field, Q16 pitch, noise seeds) for real text, as one unbroken run of passages.
# Dot-source it from the top level: the packed front end's closures look their functions up there.
param(
    [Parameter(Mandatory)][string[]] $Text,
    [Parameter(Mandatory)][string] $HeartDirectory,
    [Parameter(Mandatory)][string] $ScalesPath,
    [Parameter(Mandatory)][string] $OutputPath,
    # 942 pitch frames a window: 3 windows is 2826.
    [ValidateRange(1, 64)][int] $Windows = 3,
    [string] $Composition = 'Preferred'
)
$ErrorActionPreference = 'Stop'
$script = (Resolve-Path "$HeartDirectory/PowerML.ps1","$HeartDirectory/Kokoroku.ps1" -ErrorAction Ignore)[0].Path
. $script
$system = Open-Kokoro $script '' $Composition
$kernel = Open-PowerMLKernel $system 'StudentProsody' 'StudentAcousticField'
$scaleBytes = [IO.File]::ReadAllBytes((Resolve-Path $ScalesPath).Path); $scales = [double[]]::new(512); [Buffer]::BlockCopy($scaleBytes, 0, $scales, 0, 4096)
$frames = 942 * $Windows; $tileBytes = 32768; $tiles = [int][Math]::Ceiling($frames / 32)
$fieldBytes = $tiles * $tileBytes; $pitchBytes = [int][Math]::Ceiling($frames * 4 / 128) * 128; $noiseBytes = [int][Math]::Ceiling($frames * 600 / 128) * 128
$out = [byte[]]::new($fieldBytes + $pitchBytes + $noiseBytes)
$neutral = [uint16[]]::new($fieldBytes / 2); [Array]::Fill[uint16]($neutral, 32768); [Buffer]::BlockCopy($neutral, 0, $out, 0, $fieldBytes)
[Buffer]::BlockCopy([int[]]@(1, 5417), 0, $out, $fieldBytes + $pitchBytes, 8)
$at = 0; $said = @()
foreach ($passage in $Text) {
    if ($at -ge $frames) { break }
    $made = Invoke-KokoroStages $system $passage; $length = $made.F0.Length; $lead = $at % 32
    if ($lead + $length -gt 942) { throw "Passage of $length ticks does not fit after $lead." }
    # Pack into an empty window at the same place in its tile, then copy the whole tiles; a shared tile is merged by row.
    $one = New-HeartGeneratorInput; $kernel::PackHeart($made.Field, $made.F0, $scales, $one, $lead)
    $first = [int](($at - $lead) / 32); $count = [Math]::Min([int][Math]::Ceiling(($lead + $length) / 32), $tiles - $first)
    if ($lead) {
        $old = [uint16[]]::new(16384); $new = [uint16[]]::new(16384); [Buffer]::BlockCopy($out, $first * $tileBytes, $old, 0, $tileBytes); [Buffer]::BlockCopy($one, 0, $new, 0, $tileBytes)
        for ($i = 0; $i -lt 16384; $i++) { if ($new[$i] -eq 32768) { $new[$i] = $old[$i] } elseif ($old[$i] -ne 32768) { throw 'Two passages share a row.' } }
        [Buffer]::BlockCopy($new, 0, $one, 0, $tileBytes)
    }
    [Buffer]::BlockCopy($one, 0, $out, $first * $tileBytes, $count * $tileBytes)
    [Buffer]::BlockCopy($one, 983040 + 4 * $lead, $out, $fieldBytes + 4 * $at, 4 * [Math]::Min($length, $frames - $at))
    $said += "Ticks=$at+$length $passage"; $at += $length
}
if ($at -lt $frames) { throw "The text fills $at of $frames frames." }
$null = New-Item -ItemType Directory -Force (Split-Path $OutputPath); [IO.File]::WriteAllBytes($OutputPath, $out); $said
"Bytes=$($out.Length) FieldBytes=$fieldBytes PitchBytes=$pitchBytes SHA256=$((Get-FileHash $OutputPath).Hash)"
