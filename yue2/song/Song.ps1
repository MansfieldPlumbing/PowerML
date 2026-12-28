<#
.SYNOPSIS
Write a song as its form: what it is for, then one line a section.
.DESCRIPTION
Dot-source it, then write the song. A mistake stops it before anything is sung.

    . ./Song.ps1
    $song = Song 'the power goes out and she finds out she is the power' -Style 'dark trip hop, half-time beat, big clap, 808, sub' -Voice 'low smoky female voice' -Tempo 100 {
        Intro 4 Low
        Verse 8 Build     'Streetlight gave up on the corner of my block',
                          'Kitchen going quiet with a hand across the clock'
        Interlude 4 Low
        Chorus 8 Full     'Oh, the dark has a heartbeat'
        Bridge 8 Low      'Hush now'
        Chorus 12 Biggest 'Oh, the dark has a heartbeat'
    }
    $song.Show()

A section is its name, its bars and its energy: Low, Build, Full or Biggest. Its lyrics follow, one quoted line each.
No lyrics means nobody sings. -BandOut empties the band under the voice. Biggest happens once, last but for an Outro.
Ready-made forms: Song 'purpose' Classic -Words @{ Verse1 = 'line', 'line'; Chorus1 = 'hook' }. $Forms lists them.

PromptText() is what YuE2 reads. Prompt() is the same as token numbers, given YuE2's vocabulary from Read-YuE2Vocabulary.
Read-SongLyric $song reads the meter and the sound of its words: beats, lines that don't match, rhymes, words that trip a singer.
With -Place it also gives every line a rhythm, and with -Abc it checks the words against a score. See Read-Lyric.ps1.
Shape() is how full each bar should be, 0 to 1, for the guide track.
YuE2-3B by M-A-P is CC BY-NC 4.0: no commercial use, and keep the credit. No weights are here.
#>

enum SongEnergy { Low; Build; Full; Biggest }

class SongSection {
    [string] $Name
    [ValidateRange(1, 64)][int] $Bars
    [SongEnergy] $Energy
    [string[]] $Lines = @()
    [bool] $BandOut
    [int] $Start      # bars before it, filled in by Check
    [string] Label() { return $this.Name -replace '\d+$', '' }
}

# YuE2 splits words the way Qwen does. The vocabulary file has one piece a line: base64, a space, its number
class SongVocabulary {
    [System.Collections.Generic.Dictionary[string, int]] $Rank = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    static [regex] $Word = [regex]::new("(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+")
    SongVocabulary([string] $path) {
        $latin = [Text.Encoding]::Latin1
        foreach ($line in [IO.File]::ReadLines($path)) { $cut = $line.IndexOf(' '); if ($cut -gt 0) { $this.Rank[$latin.GetString([Convert]::FromBase64String($line.Substring(0, $cut)))] = [int]$line.Substring($cut + 1) } }
    }
    [int[]] Encode([string] $text) {
        $out = [System.Collections.Generic.List[int]]::new()
        foreach ($match in [SongVocabulary]::Word.Matches($text.Normalize([Text.NormalizationForm]::FormC))) {
            $piece = [System.Collections.Generic.List[string]]::new()
            foreach ($byte in [Text.Encoding]::UTF8.GetBytes($match.Value)) { $piece.Add([string][char]$byte) }
            while ($piece.Count -gt 1) {
                $best = [int]::MaxValue; $at = -1; $found = 0
                for ($i = 0; $i + 1 -lt $piece.Count; $i++) { if ($this.Rank.TryGetValue($piece[$i] + $piece[$i + 1], [ref]$found) -and $found -lt $best) { $best = $found; $at = $i } }
                if ($at -lt 0) { break }
                $piece[$at] += $piece[$at + 1]; $piece.RemoveAt($at + 1)
            }
            foreach ($p in $piece) { $out.Add($this.Rank[$p]) }
        }
        return $out.ToArray()
    }
}

class SongForm {
    static [int] $CodesPerSecond = 25
    [string] $Purpose
    [string] $Style
    [string] $Voice
    [ValidateRange(60, 200)][int] $Tempo
    [ValidateRange(2, 7)][int] $BeatsPerBar = 4
    [SongSection[]] $Sections

    [int] Bars() { return ($this.Sections | Measure-Object Bars -Sum).Sum }
    [double] Seconds([int] $bar) { return $bar * $this.BeatsPerBar * 60.0 / $this.Tempo }
    [int] CodeAt([int] $bar) { return [int][Math]::Round($this.Seconds($bar) * [SongForm]::CodesPerSecond) }

    [void] Check() {
        if (!$this.Sections) { throw 'The song has no sections' }
        $at = 0; foreach ($s in $this.Sections) { if ($s.Lines.Count -gt $s.Bars) { throw "$($s.Name) has $($s.Lines.Count) lines for $($s.Bars) bars" }; $s.Start = $at; $at += $s.Bars }
        $big = @($this.Sections | Where-Object Energy -EQ 'Biggest'); $last = @($this.Sections | Where-Object { $_.Label() -ne 'Outro' })[-1]
        if ($big.Count -gt 1 -or ($big -and $big[0] -ne $last)) { throw 'Biggest can only happen once, at the end' }
    }

    # how full each bar should be; every section leans up a little toward its end
    [double[]] Shape() {
        $level = @{ Low = 0.15; Build = 0.45; Full = 0.8; Biggest = 1.0 }
        $bars = foreach ($s in $this.Sections) { $from = if ($s.BandOut) { 0.05 } else { $level["$($s.Energy)"] }; for ($b = 0; $b -lt $s.Bars; $b++) { [Math]::Min(1.0, $from + 0.1 * $b / $s.Bars) } }
        return [double[]]$bars
    }

    [string] Lyrics() { return ($this.Sections | ForEach-Object { (@("[$($_.Label())]") + $_.Lines) -join "`n" }) -join "`n" }
    [string] PromptText([bool] $withLyrics) {
        $line = (@('English', $this.Style, "$($this.Tempo) BPM", $this.Voice, $this.Purpose) | Where-Object { $_ }) -join ', '
        $words = if ($withLyrics) { $this.Lyrics() + "`n" } else { '' }
        return "Generate music with codec tokens from the given conditions.`n[Tags]`n$line`n[Lyrics]`n$words`n"
    }
    # without lyrics: the other half of lyric guidance, which pushes the odds toward what the words add
    [int[]] Prompt([SongVocabulary] $vocabulary, [bool] $withLyrics) { return [int[]](@(151643) + $vocabulary.Encode($this.PromptText($withLyrics)) + @(151847, 151848, 151851)) }

    [string] Show() {
        $n = $this.Bars(); $rows = foreach ($s in $this.Sections) { '{0,-11} bar {1,3} {2,6:n1} s {3,5:p0}  {4,-8}{5}{6}' -f $s.Name, ($s.Start + 1), $this.Seconds($s.Start), ($s.Start / $n), $s.Energy, $(if ($s.Lines) { "$($s.Lines.Count) lines" } else { 'nobody sings' }), $(if ($s.BandOut) { ', band out' }) }
        return (@("$($this.Purpose): $n bars, $([int]$this.Seconds($n)) s") + $rows) -join "`n"
    }
}

function New-SongSection([string] $Name, [int] $Bars, [SongEnergy] $Energy, [string[]] $Lines, [bool] $BandOut) { [SongSection]@{ Name = $Name; Bars = $Bars; Energy = $Energy; Lines = @($Lines | Where-Object { $_ }); BandOut = $BandOut } }
foreach ($kind in 'Intro', 'Verse', 'Prechorus', 'Interlude', 'Chorus', 'Bridge', 'Outro') {
    Set-Item "function:$kind" ([scriptblock]::Create("param([Parameter(Mandatory)][int]`$Bars, [Parameter(Mandatory)][SongEnergy]`$Energy, [string[]]`$Lines = @(), [switch]`$BandOut) New-SongSection $kind `$Bars `$Energy `$Lines `$BandOut"))
}

$Forms = [ordered]@{
    Classic   = { Verse 8 Build; Chorus 8 Full; Verse 8 Build; Chorus 8 Full; Bridge 8 Low; Chorus 12 Biggest }
    SlowBurn  = { Intro 4 Low; Verse 8 Build; Interlude 4 Low; Verse 8 Build; Chorus 8 Full; Bridge 8 Low; Chorus 12 Biggest }
    BigPop    = { Intro 4 Low; Verse 8 Build; Interlude 4 Low; Verse 8 Build; Chorus 8 Full; Verse 8 Build; Chorus 8 Full; Bridge 8 Low; Chorus 8 Full -BandOut; Chorus 8 Biggest; Outro 4 Low }
    HookFirst = { Chorus 4 Full; Verse 8 Build; Chorus 8 Full; Verse 8 Build; Bridge 8 Low; Chorus 12 Biggest }
}

function Song {
    param(
        [Parameter(Mandatory, Position = 0)][string] $Purpose,
        [Parameter(Mandatory, Position = 1)] $Form,
        [hashtable] $Words = @{},
        [string] $Style = '',
        [string] $Voice = '',
        [int] $Tempo = 100,
        [int] $BeatsPerBar = 4
    )
    if ($Form -isnot [scriptblock]) { if (!$Forms["$Form"]) { throw "No form named '$Form'. There is: $($Forms.Keys -join ', ')" }; $Form = $Forms["$Form"] }
    $parts = @(& $Form); if ($bad = $parts | Where-Object { $_ -isnot [SongSection] }) { throw "Not a section: $bad" }
    foreach ($group in $parts | Group-Object Name | Where-Object Count -GT 1) { $i = 0; foreach ($s in $group.Group) { $s.Name += ++$i } }
    foreach ($key in $Words.Keys) { $s = $parts | Where-Object Name -EQ $key; if (!$s) { throw "No section named $key. There is: $($parts.Name -join ', ')" }; $s.Lines = @($Words[$key]) }
    $song = [SongForm]@{ Purpose = $Purpose; Style = $Style; Voice = $Voice; Tempo = $Tempo; BeatsPerBar = $BeatsPerBar; Sections = $parts }
    $song.Check(); $song
}

function Read-YuE2Vocabulary([Parameter(Mandatory)][string] $Path) { [SongVocabulary]::new((Resolve-Path -LiteralPath $Path).Path) }
function Read-SongLyric([SongForm] $Song) { & "$PSScriptRoot/Read-Lyric.ps1" -Song $Song @args }
