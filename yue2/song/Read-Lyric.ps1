<#
.SYNOPSIS
Read the meter and the sound of a lyric: syllables, beats, lines that don't match, rhymes, vowels to hold and words that trip a singer.
.DESCRIPTION
Plain rules on the sounds that Kokoro's own front end gives for each line. No model.

    ./Read-Lyric.ps1 (Get-Content -Raw words.txt)
    ./Read-Lyric.ps1 'I walked the river road alone', 'And every light was turned to stone'
    ./Read-Lyric.ps1 -Song $song -Place             # a song from Song.ps1, with a rhythm for every line
    ./Read-Lyric.ps1 (Get-Content -Raw words.txt) -Abc tune.abc
    ./Read-Lyric.ps1 -Practice

[Verse] and [Chorus] headings part the sections; without headings, blank lines do. It prints the report and returns an object.
-Quiet returns the object alone. Capitals mark the syllables that take a beat:

    3 A     8 syl  4 beats  i KEPT a CANdle IN the RAIN

1. Meter. The front end says which syllable of a word is stressed. In a line that isn't enough: "in" takes a beat above, though
   it is a small word, because three light syllables in a row would be a rush. So each syllable has a price for being strong
   and one for being weak, each gap between beats has a price, and the cheapest way through the line wins. A section moves in twos or in threes.
2. Partners. Rhyme decides who answers whom: couplets, every other line, or outer and inner. Partners must take the same beats
   with about as many light syllables between them. >> marks a line that doesn't, and a lone dot one that is close enough.
   One light syllable more or less before the first beat or after the last is free. A later verse is held against the first.
3. Rhymes come from the sounds, from the last strong syllable on. Near means the vowels agree and the consonants are kin.
4. Vowels to hold are those of each line's last beat: open ones (ah, aw, eye, ow) carry a long high note, ee, oo, ih and er are tight.
5. Hard fast: four and a half or more consonants between two vowels, a gliding one counted as half.
6. guessed: a word the dictionary lacks. Its sounds come from a rule, so check its syllables and stress yourself.
   Names go wrong most. Give the right sounds, with ˈ before the strong vowel: -Say @{ Anjali = 'ˈɑnʤəli' }
7. -Place gives each line a rhythm in the bars its section has: beats on beats, light syllables just before the next one.
   -Abc takes a score, lays the syllables on its Vocal notes and says where a light one lands harder than the strong one beside it.

What it can't know: how you mean the line. A stress for meaning ("I didn't say HE did") isn't in the sounds.
-Practice scores it on lines whose answers were written down before it was run.
Song.ps1 has Read-SongLyric for a song, and nothing here changes what a song says to YuE2.
#>
[CmdletBinding(DefaultParameterSetName = 'Words')]
param(
    [Parameter(Mandatory, Position = 0, ParameterSetName = 'Words')][string[]] $Lyric,
    [Parameter(Mandatory, ParameterSetName = 'Song')] $Song,
    [Parameter(Mandatory, ParameterSetName = 'Practice')][switch] $Practice,
    [Parameter(ParameterSetName = 'Practice')][ValidateSet('first', 'held', 'late', 'last')][string[]] $Sets,
    [string] $Abc,
    [switch] $Place,
    [switch] $Quiet,
    [hashtable] $Say = @{},
    $Kokoro,
    [string] $Assets
)
$ErrorActionPreference = 'Stop'

# What a sound is. Each vowel is one symbol, the gliding ones too: A as in day, I as in sky, O as in go, W as in now, Y as in boy
class LyricSound {
    static [string] $Vowels = 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'
    static [string] $Reduced = 'əɚɪᵻʌɐ'
    static [bool] IsVowel([char] $c) { return [LyricSound]::Vowels.IndexOf($c) -ge 0 }
    static [bool] IsStress([char] $c) { return [int]$c -eq 0x2C8 -or [int]$c -eq 0x2CC }
    # 2: the jaw is down and a long high note is easy. 1: usable. 0: tight up high
    static [int] Openness([char] $c) { if ('ɑɔɒaæIW'.IndexOf($c) -ge 0) { return 2 }; if ('OAYʌɐɛe'.IndexOf($c) -ge 0) { return 1 }; return 0 }
    static [string] Name([char] $c) {
        switch -CaseSensitive ([string]$c) {
            'A' { return 'ay' } 'I' { return 'eye' } 'O' { return 'oh' } 'W' { return 'ow' } 'Y' { return 'oy' } 'i' { return 'ee' } 'u' { return 'oo' } 'æ' { return 'a as in cat' }
            'ɑ' { return 'ah' } 'ɔ' { return 'aw' } 'ɛ' { return 'eh' } 'ɪ' { return 'ih' } 'ʊ' { return 'u as in good' } 'ɜ' { return 'er' } 'ʌ' { return 'uh' }
        }
        return 'uh'
    }
    # sounds made in the same place, voiced or not, count as one here; so do the three nasals
    static [char] Kin([char] $c) { [int] $at = 'pbtdɾkɡfvθðszʃʒʧʤmnŋ'.IndexOf($c); if ($at -lt 0) { return $c }; return 'PPTTTKKFFHHSSXXCCNNN'[$at] }
    static [bool] SameVowel([char] $a, [char] $b, [bool] $first) {
        if ($a -ceq $b) { return $true }
        if ('ɑɔ'.IndexOf($a) -ge 0 -and 'ɑɔ'.IndexOf($b) -ge 0) { return $true }
        if ('ɜəʌ'.IndexOf($a) -ge 0 -and 'ɜəʌ'.IndexOf($b) -ge 0) { return $true }
        return -not $first -and [LyricSound]::Reduced.IndexOf($a) -ge 0 -and [LyricSound]::Reduced.IndexOf($b) -ge 0
    }
    # Some singers say longer with a g and stronger without, and so does the dictionary, so ng and ngg are one here
    static [string] Kins([string] $run) { $run = $run.Replace('ŋɡ', 'ŋ'); [Text.StringBuilder] $out = [Text.StringBuilder]::new(); foreach ($c in $run.ToCharArray()) { $null = $out.Append([LyricSound]::Kin($c)) }; return $out.ToString() }
    # two runs of consonants: 2 alike, 1 close (kin, or one has a t, d, s or z more at its end), 0 different
    static [int] SameRun([string] $a, [string] $b) {
        if ($a -ceq $b) { return 2 }
        [string] $x = [LyricSound]::Kins($a); [string] $y = [LyricSound]::Kins($b); if ($x -ceq $y) { return 1 }
        if ($x.Length -lt $y.Length) { [string] $swap = $x; $x = $y; $y = $swap }
        if ($y.Length -gt 0 -and $x.Length -eq $y.Length + 1 -and $x.Substring(0, $y.Length) -ceq $y -and 'TS'.IndexOf($x[$x.Length - 1]) -ge 0) { return 1 }
        return 0
    }
    # two endings, each from its vowel on: 3 a full rhyme, 2 a near one, 1 the vowels alone, 0 none
    static [int] Rhyme([string] $a, [string] $b) {
        [int] $i = 0; [int] $j = 0; [int] $grade = 3; [bool] $first = $true
        while ($i -lt $a.Length -and $j -lt $b.Length) {
            if (-not [LyricSound]::SameVowel($a[$i], $b[$j], $first)) { return 0 }
            $first = $false; $i++; $j++; [int] $p = $i; [int] $q = $j
            while ($i -lt $a.Length -and -not [LyricSound]::IsVowel($a[$i])) { $i++ }
            while ($j -lt $b.Length -and -not [LyricSound]::IsVowel($b[$j])) { $j++ }
            [int] $run = [LyricSound]::SameRun($a.Substring($p, $i - $p), $b.Substring($q, $j - $q))
            if ($run -eq 1) { $grade = [Math]::Min($grade, 2) } elseif ($run -eq 0) { $grade = 1 }
        }
        if ($i -lt $a.Length -or $j -lt $b.Length) { return 0 }
        return $grade
    }
}

class LyricWord {
    [string] $Text
    [string] $Phones
    [int] $First          # its first syllable in the line
    [int] $Count
    [int] $From           # its first sound in the line
    [int] $To
    [bool] $Pause         # a comma or a stop follows
    [bool] $Guessed       # not in the dictionary: said by a rule
}

class LyricSyllable {
    [string] $Text
    [int] $Word
    [int] $At             # its vowel's place in the line's sounds
    [char] $Vowel
    [int] $Stress         # the dictionary's: 2 main, 1 lighter, 0 none
    [double] $Up          # what it costs to sing it strong
    [double] $Down        # what it costs to sing it weak
    [bool] $Maybe         # may be sung away: fire, wand'ring
    [bool] $Strong        # as sung in this line
}

class LyricLine {
    [string] $Text
    [string] $Sounds = ''
    [LyricWord[]] $Words
    [LyricSyllable[]] $Syllables
    [double[]] $Cost      # Cost[k]: the least it takes to sing the line with k beats
    [int[]] $Way
    [int[]] $Ends
    [int] $Best
    [int] $Beats
    [bool] $Threes
    [string] $Letter
    [string] $Flag = ''
    [string] $Note = ''

    LyricLine([string] $written, [string[]] $names, [string[]] $phones, [bool[]] $pauses, [bool[]] $guessed) {
        $this.Text = $written
        [System.Collections.Generic.List[LyricSyllable]] $all = [System.Collections.Generic.List[LyricSyllable]]::new(); [Text.StringBuilder] $flat = [Text.StringBuilder]::new()
        $this.Words = [LyricWord[]]::new($names.Length)
        for ([int] $w = 0; $w -lt $names.Length; $w++) {
            [LyricWord] $word = [LyricWord]::new(); $word.Text = $names[$w]; $word.Phones = $phones[$w]; $word.Pause = $pauses[$w]; $word.Guessed = $guessed[$w]; $word.First = $all.Count; $word.From = $flat.Length; $this.Words[$w] = $word; [int] $mark = 0
            foreach ($c in $phones[$w].ToCharArray()) {
                if ([int]$c -eq 0x2C8) { $mark = 2; continue }; if ([int]$c -eq 0x2CC) { $mark = 1; continue }; if (-not [char]::IsLetter($c)) { continue }
                [char] $sound = $c; if ($c -ceq [char]'ɚ') { $sound = [char]'ə' }; $null = $flat.Append($sound)
                if ([LyricSound]::IsVowel($sound)) { [LyricSyllable] $s = [LyricSyllable]::new(); $s.Word = $w; $s.At = $flat.Length - 1; $s.Vowel = $sound; $s.Stress = $mark; $mark = 0; $all.Add($s) }
                if ($c -ceq [char]'ɚ') { $null = $flat.Append([char]'ɹ') }
            }
            $word.Count = $all.Count - $word.First; $word.To = $flat.Length
        }
        $this.Sounds = $flat.ToString(); $this.Syllables = $all.ToArray(); $this.Weigh(); $this.Search($false)
    }

    # How willing each syllable is. A dictionary stress in a long word is nearly fixed. A one-syllable word can go either way:
    # a noun or a verb leans strong, a small word leans weak and an article hardly ever takes a beat
    [void] Weigh() {
        foreach ($word in $this.Words) {
            [string[]] $cut = [LyricLine]::Cut($word.Text, $word.Count); [int] $main = -1
            # a short strong vowel keeps the consonant after it: RIV-er, but LO-cal
            for ([int] $k = 0; $k + 1 -lt $word.Count; $k++) {
                [LyricSyllable] $short = $this.Syllables[$word.First + $k]; [string] $piece = $cut[$k]; [string] $next = $cut[$k + 1]
                if ($short.Stress -eq 0 -or 'æɛɪʌʊɑ'.IndexOf($short.Vowel) -lt 0 -or $piece.Length -eq 0 -or $next.Length -lt 2 -or 'aeiouy'.IndexOf([char]::ToLowerInvariant($piece[$piece.Length - 1])) -lt 0 -or 'aeiouy'.IndexOf([char]::ToLowerInvariant($next[0])) -ge 0) { continue }
                [int] $take = 1; if ([Array]::IndexOf([string[]]@('ch', 'sh', 'th', 'ph'), $next.Substring(0, 2).ToLowerInvariant()) -ge 0) { $take = 2 }; if ($next.Length -gt $take) { $cut[$k] = $piece + $next.Substring(0, $take); $cut[$k + 1] = $next.Substring($take) }
            }
            for ([int] $k = 0; $k -lt $word.Count; $k++) { if ($this.Syllables[$word.First + $k].Stress -eq 2) { $main = $k } }
            for ([int] $k = 0; $k -lt $word.Count; $k++) {
                [LyricSyllable] $s = $this.Syllables[$word.First + $k]; $s.Text = $cut[$k]; [bool] $dull = [LyricSound]::Reduced.IndexOf($s.Vowel) -ge 0
                if ($word.Count -eq 1) {
                    if ($s.Stress -gt 0) { $s.Up = 0; $s.Down = 1 }
                    elseif ([Array]::IndexOf([string[]]@('a', 'an', 'the'), $word.Text.ToLowerInvariant()) -ge 0) { $s.Up = 2.2 }
                    elseif ($dull) { $s.Up = 1.1 } else { $s.Up = 0.8 }
                    # a small word that ends the line takes the weight, as in "comes up" or "where you're from", unless it is a pronoun
                    if ($s.Stress -eq 0 -and $word.First -eq $this.Syllables.Length - 1 -and [Array]::IndexOf([string[]]@('me', 'you', 'it', 'him', 'her', 'us', 'them', 'ya', 'a', 'an', 'the'), $word.Text.ToLowerInvariant()) -lt 0) { $s.Up = 0; $s.Down = 1 }
                }
                elseif ($s.Stress -eq 2) { $s.Down = 3 }
                elseif ($s.Stress -eq 1) { $s.Up = 0.4; $s.Down = 0.3 }
                elseif ($main -lt 0) { $s.Up = 0.8; if ($dull) { $s.Up = 1.2 } }
                elseif ([Math]::Abs($k - $main) -ge 2) { $s.Up = 1.2 }      # wandering: the ing may take a beat, the der may not
                else { $s.Up = 3 }
                # fire, hour, wandering, different: a uh that singers leave out
                if ($s.Stress -eq 0 -and $s.Vowel -ceq [char]'ə' -and $k -gt 0 -and $s.At + 1 -lt $word.To) {
                    [char] $before = $this.Sounds[$s.At - 1]; [char] $after = $this.Sounds[$s.At + 1]; [bool] $soft = 'ɹln'.IndexOf($after) -ge 0
                    if (($before -ceq [char]'I' -or $before -ceq [char]'W') -and $soft -and $after -cne [char]'n') { $s.Maybe = $true }
                    elseif ($soft -and -not [LyricSound]::IsVowel($before) -and $s.At + 2 -lt $word.To -and [LyricSound]::IsVowel($this.Sounds[$s.At + 2]) -and $this.Syllables[$word.First + $k + 1].Stress -eq 0) { $s.Maybe = $true }
                    if ($s.Maybe) { $s.Up = 4 }
                }
            }
        }
    }

    # What $n weak syllables in a row cost. A section moves in twos (one light between beats) or in threes (two light), and the other
    # kind is a small stumble in it. None is a clash, three or more is a rush. At a comma the band fills in
    static [double] Rush([int] $n, [int] $where, [bool] $pause, [bool] $inThrees) {
        [double] $c = 5
        if ($where -eq 1) { if ($n -eq 0) { $c = 1.8 } elseif ($n -eq 1) { $c = 0; if ($inThrees) { $c = 0.5 } } elseif ($n -eq 2) { $c = 0.7; if ($inThrees) { $c = 0 } } elseif ($n -eq 3) { $c = 1.8 } elseif ($n -eq 4) { $c = 3.2 } }
        elseif ($n -le 1) { $c = 0.1 * $n * $where / 2 } elseif ($n -eq 2) { $c = 0.5; if ($inThrees) { $c = 0 } } elseif ($n -eq 3) { $c = 1.6 } elseif ($n -eq 4) { $c = 3.2 }
        if ($pause -and $c -gt 0.3) { $c = $c * 0.4 }
        return $c
    }
    # the weak syllables from $a up to $b, both left out: their cost. $where: 0 before the first beat, 1 between two, 2 after the last
    [double] Between([int] $a, [int] $b, [int] $where) {
        [double] $sum = 0; [int] $n = 0; [int] $less = 0; [bool] $pause = $false
        for ([int] $i = $a + 1; $i -lt $b; $i++) { $sum += $this.Syllables[$i].Down; $n++; if ($this.Syllables[$i].Maybe) { $less++ } }
        if ($a -ge 0 -and $b -lt $this.Syllables.Length) { for ([int] $w = $this.Syllables[$a].Word; $w -lt $this.Syllables[$b].Word; $w++) { if ($this.Words[$w].Pause) { $pause = $true } } }
        [double] $rush = [LyricLine]::Rush($n, $where, $pause, $this.Threes); for ([int] $k = 1; $k -le $less; $k++) { $rush = [Math]::Min($rush, [LyricLine]::Rush($n - $k, $where, $pause, $this.Threes)) }
        return $sum + $rush
    }
    # the cheapest way to sing the line, for every number of beats at once
    [void] Search([bool] $inThrees) {
        [int] $n = $this.Syllables.Length; $this.Threes = $inThrees; $this.Cost = [double[]]::new($n + 1); [Array]::Fill[double]($this.Cost, 1e9); if ($n -eq 0) { return }
        [double[]] $sum = [double[]]::new($n * $n); [Array]::Fill[double]($sum, 1e9); $this.Way = [int[]]::new($n * $n)
        for ([int] $i = 0; $i -lt $n; $i++) {
            $sum[$i] = $this.Syllables[$i].Up + $this.Between(-1, $i, 0)
            for ([int] $j = 0; $j -lt $i; $j++) {
                [double] $step = $this.Syllables[$i].Up + $this.Between($j, $i, 1)
                for ([int] $k = 1; $k -le $j + 1; $k++) { [double] $c = $sum[($k - 1) * $n + $j] + $step; if ($c -lt $sum[$k * $n + $i]) { $sum[$k * $n + $i] = $c; $this.Way[$k * $n + $i] = $j } }
            }
        }
        $this.Ends = [int[]]::new($n + 1)
        for ([int] $i = 0; $i -lt $n; $i++) { [double] $tail = $this.Between($i, $n, 2); for ([int] $k = 0; $k -le $i; $k++) { [double] $c = $sum[$k * $n + $i] + $tail; if ($c -lt $this.Cost[$k + 1]) { $this.Cost[$k + 1] = $c; $this.Ends[$k + 1] = $i } } }
        $this.Best = 1; for ([int] $k = 2; $k -le $n; $k++) { if ($this.Cost[$k] -lt $this.Cost[$this.Best]) { $this.Best = $k } }
        $this.Sing($this.Best)
    }
    [int[]] Trace([int] $k) {
        [int[]] $at = [int[]]::new($k); [int] $n = $this.Syllables.Length; [int] $i = $this.Ends[$k]
        for ([int] $b = $k - 1; $b -ge 0; $b--) { $at[$b] = $i; $i = $this.Way[$b * $n + $i] }
        return $at
    }
    [void] Sing([int] $k) { foreach ($s in $this.Syllables) { $s.Strong = $false }; foreach ($i in $this.Trace($k)) { $this.Syllables[$i].Strong = $true }; $this.Beats = $k }
    [string] Pattern() { [char[]] $out = [char[]]::new($this.Syllables.Length); for ([int] $i = 0; $i -lt $out.Length; $i++) { $out[$i] = [char]46; if ($this.Syllables[$i].Strong) { $out[$i] = [char]47 } }; return [string]::new($out) }
    [int] Fewest() { [int] $n = $this.Syllables.Length; foreach ($s in $this.Syllables) { if ($s.Maybe) { $n-- } }; return $n }
    [int] Last() { for ([int] $i = $this.Syllables.Length - 1; $i -ge 0; $i--) { if ($this.Syllables[$i].Strong) { return $i } }; return 0 }

    # A word's letters, one piece a syllable, for reading only. It is a guess from the spelling; the count comes from the sounds
    static [string[]] Cut([string] $word, [int] $count) {
        [string[]] $out = [string[]]::new([Math]::Max(1, $count)); [Array]::Fill[string]($out, ''); if ($count -le 1) { $out[0] = $word; return $out }
        [string] $low = $word.ToLowerInvariant(); if ($count -eq 2 -and $low.Length -gt 5 -and $low.StartsWith('some')) { $out[0] = $word.Substring(0, 4); $out[1] = $word.Substring(4); return $out }
        [System.Collections.Generic.List[int]] $from = [System.Collections.Generic.List[int]]::new(); [System.Collections.Generic.List[int]] $to = [System.Collections.Generic.List[int]]::new()
        for ([int] $i = 0; $i -lt $low.Length; $i++) {
            [bool] $v = 'aeiou'.IndexOf($low[$i]) -ge 0 -or ($i -gt 0 -and $low[$i] -ceq [char]'y'); if ($low[$i] -ceq [char]'u' -and $i -gt 0 -and $low[$i - 1] -ceq [char]'q') { $v = $false }
            if (-not $v) { continue }; if ($from.Count -gt 0 -and $to[$to.Count - 1] -eq $i) { $to[$to.Count - 1] = $i + 1 } else { $from.Add($i); $to.Add($i + 1) }
        }
        # a silent e goes first, from the end; then a pair of vowels is parted, from the end
        while ($from.Count -gt $count) { [int] $drop = $from.Count - 1; for ([int] $g = $from.Count - 1; $g -gt 0; $g--) { if ($to[$g] - $from[$g] -eq 1 -and $low[$from[$g]] -ceq [char]'e') { $drop = $g; break } }; $from.RemoveAt($drop); $to.RemoveAt($drop) }
        for ([int] $g = $from.Count - 1; $g -ge 0 -and $from.Count -lt $count; $g--) { if ($to[$g] - $from[$g] -gt 1) { $from.Insert($g + 1, $to[$g] - 1); $to.Insert($g + 1, $to[$g]); $to[$g] = $to[$g] - 1 } }
        # wouldn't, rhythm: a syllable with no vowel letter
        if ($from.Count -eq $count - 1) { [int] $end = $low.Length; [int] $stem = [Math]::Max(1, $end - 3); if ($low.EndsWith("n't")) { $out[$count - 1] = $word.Substring($stem); [string[]] $rest = [LyricLine]::Cut($word.Substring(0, $stem), $count - 1); [Array]::Copy($rest, $out, $rest.Length); return $out } }
        if ($from.Count -ne $count) { for ([int] $k = 0; $k -lt $count; $k++) { [int] $a = $word.Length * $k / $count; [int] $b = $word.Length * ($k + 1) / $count; $out[$k] = $word.Substring($a, $b - $a) }; return $out }
        [int] $start = 0
        for ([int] $k = 0; $k -lt $count; $k++) {
            [int] $stop = $word.Length
            if ($k -lt $count - 1) {
                # the next syllable takes one consonant, or two that can start a word
                [int] $gap = $from[$k + 1] - $to[$k]; $stop = $from[$k + 1] - [Math]::Min(1, $gap)
                if ($gap -ge 2) {
                    [string] $pair = $low.Substring($from[$k + 1] - 2, 2); if ($pair -ceq 'ck' -or $pair -ceq 'gh') { $stop++ }
                    elseif ([Array]::IndexOf([string[]]@('bl', 'br', 'ch', 'cl', 'cr', 'dr', 'fl', 'fr', 'gl', 'gr', 'ph', 'pl', 'pr', 'sh', 'sk', 'sl', 'sm', 'sn', 'sp', 'st', 'th', 'tr', 'tw', 'wh'), $pair) -ge 0 -or ($pair[1] -ceq [char]'l' -and ($low.EndsWith('le') -or $low.EndsWith('les')) -and $k -eq $count - 2)) { $stop-- }
                }
            }
            $out[$k] = $word.Substring($start, $stop - $start); $start = $stop
        }
        return $out
    }
    # the line with its strong syllables in capitals
    [string] Sung() {
        [Text.StringBuilder] $out = [Text.StringBuilder]::new()
        for ([int] $w = 0; $w -lt $this.Words.Length; $w++) {
            [LyricWord] $word = $this.Words[$w]; if ($w -gt 0) { $null = $out.Append(' ') }; if ($word.Count -eq 0) { $null = $out.Append($word.Text) }
            for ([int] $k = 0; $k -lt $word.Count; $k++) { [LyricSyllable] $s = $this.Syllables[$word.First + $k]; if ($s.Strong) { $null = $out.Append($s.Text.ToUpperInvariant()) } else { $null = $out.Append($s.Text.ToLowerInvariant()) } }
            if ($word.Pause -and $w -lt $this.Words.Length - 1) { $null = $out.Append(',') }
        }
        return $out.ToString()
    }
    # which gap, in the line's own words
    [string] Where([int[]] $at, [int] $gap) {
        if ($gap -eq 0) { return "before `"$($this.Words[$this.Syllables[$at[0]].Word].Text)`"" }; if ($gap -eq $at.Length) { return "after `"$($this.Words[$this.Syllables[$at[$gap - 1]].Word].Text)`"" }
        [string] $out = ''; for ([int] $w = $this.Syllables[$at[$gap - 1]].Word; $w -le $this.Syllables[$at[$gap]].Word; $w++) { if ($out) { $out += ' ' }; $out += $this.Words[$w].Text }; return "in `"$out`""
    }
    [string] Tail([int] $syllable, [int] $to) { return $this.Sounds.Substring($this.Syllables[$syllable].At, $to - $this.Syllables[$syllable].At) }
    # a word that carries meaning, by its stress: the syllable that has it, or -1
    [int] Main([int] $word) { [int] $at = -1; for ([int] $k = 0; $k -lt $this.Words[$word].Count; $k++) { if ($this.Syllables[$this.Words[$word].First + $k].Stress -eq 2) { $at = $this.Words[$word].First + $k } }; return $at }
}

class LyricPair {
    [int] $Beats          # both lines can be sung with this many
    [int] $Kind           # 0 alike, 1 close enough to sing, 2 off
    [int] $Gap = -1       # where most of the difference is: before beat 1 is 0
    [int] $More           # how many more weak syllables the second line has there
    [int[]] $First
    [int[]] $Second

    static [int[]] Gaps([LyricLine] $line, [int[]] $at, [bool] $least) {
        [int[]] $out = [int[]]::new($at.Length + 1); [int] $g = 0
        for ([int] $i = 0; $i -lt $line.Syllables.Length; $i++) { if ($g -lt $at.Length -and $at[$g] -eq $i) { $g++ } elseif (-not ($least -and $line.Syllables[$i].Maybe)) { $out[$g]++ } }
        return $out
    }
    # Can both lines ride one tune? They need the same beats, and about as many light syllables between them
    LyricPair([LyricLine] $a, [LyricLine] $b) {
        [double] $low = 1e9; for ([int] $k = 1; $k -lt $a.Cost.Length -and $k -lt $b.Cost.Length; $k++) { [double] $c = $a.Cost[$k] + $b.Cost[$k]; if ($c -lt $low) { $low = $c; $this.Beats = $k } }
        if ($low -gt $a.Cost[$a.Best] + $b.Cost[$b.Best] + 1.3) { $this.Kind = 2; $this.Beats = 0; return }
        $this.First = $a.Trace($this.Beats); $this.Second = $b.Trace($this.Beats)
        [int[]] $aMost = [LyricPair]::Gaps($a, $this.First, $false); [int[]] $aLeast = [LyricPair]::Gaps($a, $this.First, $true); [int[]] $bMost = [LyricPair]::Gaps($b, $this.Second, $false); [int[]] $bLeast = [LyricPair]::Gaps($b, $this.Second, $true)
        [int] $total = 0; [int] $worst = 0
        for ([int] $g = 0; $g -lt $aMost.Length; $g++) {
            [int] $extra = 0; if ($bLeast[$g] -gt $aMost[$g]) { $extra = $bLeast[$g] - $aMost[$g] } elseif ($aLeast[$g] -gt $bMost[$g]) { $extra = $bMost[$g] - $aLeast[$g] }
            [int] $size = [Math]::Abs($extra); if ($size -gt $worst) { $worst = $size; $this.Gap = $g; $this.More = $extra }
            if ($g -gt 0 -and $g -lt $aMost.Length - 1) { $total += $size } elseif ($size -gt 0) { $total += $size - 1; $this.Kind = 1 }     # one more or less before the first beat or after the last is free
        }
        if ($total -gt 0) { $this.Kind = 1 }; if ($total -ge 3 -or $worst -ge 2) { $this.Kind = 2 }
    }
}

class LyricSection {
    [string] $Name
    [LyricLine[]] $Lines
    [int[]] $Partner
    [bool] $Threes
    [int] $Bars
    [string] $Energy = ''
    [System.Collections.Generic.List[string]] $Rhymes = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[string]] $Inner = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[string]] $Repeats = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[string]] $Holds = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[string]] $Tight = [System.Collections.Generic.List[string]]::new()
    [System.Collections.Generic.List[string]] $Hard = [System.Collections.Generic.List[string]]::new()

    LyricSection([string] $title, [LyricLine[]] $rows) { $this.Name = $title; $this.Lines = $rows; $this.Partner = [int[]]::new($rows.Length); [Array]::Fill[int]($this.Partner, -1); $this.Move(); $this.Pair(); $this.Rhyme(); $this.Judge(); $this.Listen() }

    # twos or threes: whichever the lines take more easily, all together
    [void] Move() {
        [double] $two = 0; [double] $three = 0.1; foreach ($line in $this.Lines) { $two += $line.Cost[$line.Best]; $line.Search($true); $three += $line.Cost[$line.Best] }
        $this.Threes = $three -lt $two; if (-not $this.Threes) { foreach ($line in $this.Lines) { $line.Search($false) } }
    }
    # how well two lines rhyme. The rhyme starts at a strong syllable, one of the last three
    static [int] Ends([LyricLine] $a, [LyricLine] $b) {
        [int] $best = 0; [int] $n = $a.Syllables.Length; [int] $m = $b.Syllables.Length
        for ([int] $back = 1; $back -le 3 -and $back -le $n -and $back -le $m; $back++) {
            [LyricSyllable] $s = $a.Syllables[$n - $back]; [LyricSyllable] $t = $b.Syllables[$m - $back]; [bool] $one = $s.Strong -or $s.Stress -gt 0; [bool] $two = $t.Strong -or $t.Stress -gt 0
            if (-not $one -and -not $two) { continue }; [int] $grade = [LyricSound]::Rhyme($a.Tail($n - $back, $a.Sounds.Length), $b.Tail($m - $back, $b.Sounds.Length)); if (-not ($one -and $two)) { $grade = [Math]::Min($grade, 2) }
            $best = [Math]::Max($best, $grade)
        }
        return $best
    }
    # Who answers whom: couplets, every other line, or the outer two and the inner two. Rhyme decides, then the better fit
    [void] Pair() {
        [int] $n = $this.Lines.Length
        for ([int] $at = 0; $at + 1 -lt $n; $at += 4) {
            if ($at + 3 -ge $n) { $this.Partner[$at] = $at + 1; $this.Partner[$at + 1] = $at; continue }
            [int[]] $ways = @(0, 1, 2, 3, 0, 2, 1, 3, 0, 3, 1, 2); [double] $top = -1e9; [int] $pick = 0
            for ([int] $w = 0; $w -lt 3; $w++) {
                [double] $score = -0.1 * $w
                for ([int] $p = 0; $p -lt 4; $p += 2) { [LyricLine] $a = $this.Lines[$at + $ways[4 * $w + $p]]; [LyricLine] $b = $this.Lines[$at + $ways[4 * $w + $p + 1]]; [int] $grade = [LyricSection]::Ends($a, $b); if ($grade -ge 2) { $score += $grade }; $score -= 0.9 * [LyricPair]::new($a, $b).Kind }
                if ($score -gt $top) { $top = $score; $pick = $w }
            }
            for ([int] $p = 0; $p -lt 4; $p += 2) { [int] $one = $at + $ways[4 * $pick + $p]; [int] $two = $at + $ways[4 * $pick + $p + 1]; $this.Partner[$one] = $two; $this.Partner[$two] = $one }
        }
    }
    [void] Rhyme() {
        [int] $next = 65
        for ([int] $i = 0; $i -lt $this.Lines.Length; $i++) {
            [int] $best = 1; [int] $with = -1; for ([int] $j = $i - 1; $j -ge 0 -and $j -ge $i - 4; $j--) { [int] $g = [LyricSection]::Ends($this.Lines[$j], $this.Lines[$i]); if ($g -gt $best) { $best = $g; $with = $j } }
            if ($with -lt 0) { $this.Lines[$i].Letter = [string][char]$next; $next++; continue }
            $this.Lines[$i].Letter = $this.Lines[$with].Letter; [string] $x = [LyricSection]::EndWord($this.Lines[$with]); [string] $y = [LyricSection]::EndWord($this.Lines[$i])
            if ($x -ceq $y) { $this.Rhymes.Add("$x with itself") } elseif ($best -eq 2) { $this.Rhymes.Add("$x / $y (near)") } else { $this.Rhymes.Add("$x / $y") }
        }
    }
    static [string] EndWord([LyricLine] $line) { return $line.Words[$line.Words.Length - 1].Text.ToLowerInvariant() }
    [int] Middle() { [int[]] $n = [int[]]::new($this.Lines.Length); for ([int] $i = 0; $i -lt $n.Length; $i++) { $n[$i] = $this.Lines[$i].Syllables.Length }; [Array]::Sort($n); return $n[$n.Length -shr 1] }

    [void] Judge() {
        [int] $middle = 0; if ($this.Lines.Length -gt 0) { $middle = $this.Middle() }
        for ([int] $i = 0; $i -lt $this.Lines.Length; $i++) {
            [int] $j = $this.Partner[$i]; if ($j -lt $i) { continue }
            [LyricLine] $a = $this.Lines[$i]; [LyricLine] $b = $this.Lines[$j]; [LyricPair] $pair = [LyricPair]::new($a, $b); if ($pair.Beats -gt 0) { $a.Sing($pair.Beats); $b.Sing($pair.Beats) }
            if ($pair.Kind -eq 0) { continue }
            # the odd one out is the one further from the section's usual length
            [bool] $early = [Math]::Abs($a.Syllables.Length - $middle) -gt [Math]::Abs($b.Syllables.Length - $middle); [LyricLine] $odd = $b; [LyricLine] $other = $a; [int] $line = $i; [int] $more = $pair.More; [int[]] $mine = $pair.Second
            if ($early) { $odd = $a; $other = $b; $line = $j; $more = -$more; $mine = $pair.First }
            if ($pair.Kind -eq 2 -and $pair.Beats -eq 0) { $odd.Flag = "$($odd.Syllables.Length) syllables and $($odd.Beats) beats; line $($line + 1), its partner, has $($other.Syllables.Length) and $($other.Beats)"; continue }
            [string] $what = 'fewer'; if ($more -gt 0) { $what = 'more' }; [string] $say = "$([Math]::Abs($more)) $what light $($odd.Where($mine, $pair.Gap)) than line $($line + 1)"
            if ($pair.Kind -eq 2) { $odd.Flag = $say } else { $odd.Note = $say }
        }
    }

    [void] Listen() {
        foreach ($line in $this.Lines) {
            [LyricWord[]] $w = $line.Words; [System.Collections.Generic.List[int]] $full = [System.Collections.Generic.List[int]]::new(); for ([int] $i = 0; $i -lt $w.Length; $i++) { if ($line.Main($i) -ge 0) { $full.Add($i) } }
            for ([int] $i = 0; $i -lt $full.Count; $i++) { for ([int] $j = $i + 1; $j -lt $full.Count; $j++) {
                [string] $x = $w[$full[$i]].Text.ToLowerInvariant(); [string] $y = $w[$full[$j]].Text.ToLowerInvariant(); if ($x -ceq $y) { continue }
                if ([LyricSound]::Rhyme($line.Tail($line.Main($full[$i]), $w[$full[$i]].To), $line.Tail($line.Main($full[$j]), $w[$full[$j]].To)) -eq 3) { $this.Inner.Add("$x / $y") } } }
            # the same first sound on neighbours, or on three words anywhere in the line. st, sp and sk are sounds of their own
            [System.Collections.Generic.List[string]] $done = [System.Collections.Generic.List[string]]::new()
            for ([int] $i = 0; $i -lt $full.Count; $i++) {
                [string] $head = [LyricSection]::Head($line, $w[$full[$i]]); if (-not $head -or $done.Contains($head)) { continue }; [string] $said = $w[$full[$i]].Text.ToLowerInvariant(); [string] $before = $said; [int] $n = 1; [bool] $near = $false; [int] $last = $i
                for ([int] $j = $i + 1; $j -lt $full.Count; $j++) { [string] $also = $w[$full[$j]].Text.ToLowerInvariant(); if ([LyricSection]::Head($line, $w[$full[$j]]) -ceq $head -and $also -cne $before) { $said += " / $also"; $before = $also; $n++; if ($j -eq $last + 1) { $near = $true }; $last = $j } }
                if ($n -ge 3 -or ($n -eq 2 -and $near)) { $this.Repeats.Add($said); $done.Add($head) }
            }
            if ($line.Syllables.Length -gt 0) {
                [LyricSyllable] $end = $line.Syllables[$line.Last()]; [string] $held = "$($w[$end.Word].Text.ToLowerInvariant()) ($([LyricSound]::Name($end.Vowel)))"
                if ([LyricSound]::Openness($end.Vowel) -eq 2) { $this.Holds.Add($held) } elseif ([LyricSound]::Openness($end.Vowel) -eq 0) { $this.Tight.Add($held) }
            }
            # consonants between two vowels, across words but not across a comma
            for ([int] $i = 0; $i + 1 -lt $line.Syllables.Length; $i++) {
                [LyricSyllable] $s = $line.Syllables[$i]; [LyricSyllable] $t = $line.Syllables[$i + 1]; [bool] $rest = $false; for ([int] $k = $s.Word; $k -lt $t.Word; $k++) { if ($w[$k].Pause) { $rest = $true } }
                if ($rest) { continue }; if ([LyricSection]::Effort($line.Sounds.Substring($s.At + 1, $t.At - $s.At - 1)) -ge 4.5) { [string] $say = $w[$s.Word].Text; for ([int] $k = $s.Word + 1; $k -le $t.Word; $k++) { $say += ' ' + $w[$k].Text }; $this.Hard.Add($say.ToLowerInvariant()) }
            }
        }
    }
    static [string] Head([LyricLine] $line, [LyricWord] $word) {
        if ($word.To -le $word.From) { return '' }; [char] $c = $line.Sounds[$word.From]; if ([LyricSound]::IsVowel($c)) { return '' }
        if ($c -ceq [char]'s' -and $word.From + 1 -lt $word.To -and 'tpk'.IndexOf($line.Sounds[$word.From + 1]) -ge 0) { return $line.Sounds.Substring($word.From, 2) }; return [string]$c
    }
    # The work in a run of consonants: 1 each, half for the gliding ones, half more where two hisses touch, and one held over from word to word is one
    static [double] Effort([string] $run) {
        [double] $sum = 0; for ([int] $i = 0; $i -lt $run.Length; $i++) { if ($i -gt 0 -and $run[$i] -ceq $run[$i - 1]) { continue }; if ('jwɹlh'.IndexOf($run[$i]) -ge 0) { $sum += 0.5 } elseif ('ʧʤ'.IndexOf($run[$i]) -ge 0) { $sum += 1.5 } else { $sum += 1 }
            if ($i -gt 0 -and 'szʃʒθðʧʤ'.IndexOf($run[$i]) -ge 0 -and 'szʃʒθðʧʤ'.IndexOf($run[$i - 1]) -ge 0) { $sum += 0.5 } }; return $sum
    }
}

# Words on notes. Time is counted in sixteenths, as in Read-Stem.ps1
class LyricNotes {
    # how strong a spot in the bar is: 4 the one, 3 half way, 2 any other beat, 1 between beats, 0 the rest
    static [double] Pull([int] $at, [int] $beats) { [int] $bar = 4 * $beats; [int] $p = (($at % $bar) + $bar) % $bar; if ($p -eq 0) { return 4 }; if ($beats % 2 -eq 0 -and $p -eq $bar / 2) { return 3 }; if ($p % 4 -eq 0) { return 2 }; if ($p % 2 -eq 0) { return 1 }; return 0 }
    # A note that starts early and holds over a beat takes nearly all of that beat's strength. That is what a syncopation is.
    # A note at least twice as long as the one before or after it counts for a little more
    static [double] Weight([int[]] $from, [int[]] $long, [int] $n, [int] $beats) {
        [double] $best = [LyricNotes]::Pull($from[$n], $beats); for ([int] $k = 1; $k -lt $long[$n]; $k++) { $best = [Math]::Max($best, [LyricNotes]::Pull($from[$n] + $k, $beats) - 0.5) }
        if (($n -gt 0 -and $long[$n] -ge 2 * $long[$n - 1]) -or ($n + 1 -lt $long.Length -and $long[$n] -ge 2 * $long[$n + 1])) { $best += 0.5 }; return $best
    }
    # Give a line a rhythm: beats two apart if they fit in its bars, else one apart, light syllables just before the next beat.
    # Returns where each syllable starts, from the line's first bar line; the ones before it are below zero. Nothing if it can't fit
    static [int[]] Place([LyricLine] $line, [int] $bars, [int] $beats) {
        [int[]] $at = $line.Trace($line.Beats); [int] $n = $line.Syllables.Length; [int] $room = 4 * $beats * $bars - 4; [int] $most = $n - 1 - $at[$at.Length - 1]; for ([int] $b = 1; $b -lt $at.Length; $b++) { $most = [Math]::Max($most, $at[$b] - $at[$b - 1] - 1) }
        foreach ($step in [int[]]@(8, 4)) {
            if ($step -eq 8 -and $beats % 2 -eq 1) { continue }; if (($at.Length - 1) * $step -gt $room -or $most + 1 -gt $step) { continue }
            [int[]] $out = [int[]]::new($n); [int] $lead = 2; if ($at[0] -gt 3) { $lead = 1 }; for ([int] $i = 0; $i -lt $at[0]; $i++) { $out[$i] = -$lead * ($at[0] - $i) }
            for ([int] $b = 0; $b -lt $at.Length; $b++) {
                [int] $stop = $n; if ($b + 1 -lt $at.Length) { $stop = $at[$b + 1] }; [int] $weak = $stop - $at[$b] - 1; [int] $unit = 4; while (($weak + 1) * $unit -gt $step) { $unit = $unit -shr 1 }
                $out[$at[$b]] = $b * $step; for ([int] $k = 1; $k -le $weak; $k++) { $out[$at[$b] + $k] = ($b + 1) * $step - ($weak + 1 - $k) * $unit }
            }
            return $out
        }
        return $null
    }
    # The sung notes of a score, as start, length and the number of its section, three to a note. Sections are its % lines
    static [int[]] Read([string] $abc, [string] $voice, [System.Collections.Generic.List[string]] $names) {
        [System.Collections.Generic.List[int]] $out = [System.Collections.Generic.List[int]]::new(); [string] $now = ''; [int] $at = 0; [bool] $tied = $false; [int] $unit = 1; $names.Add('')
        foreach ($raw in $abc.Split("`n")) {
            [string] $line = $raw.Trim(); if ($line.StartsWith('L:1/')) { $unit = 16 / [int]$line.Substring(4); continue }
            if ($line.StartsWith('%')) { $names.Add($line.TrimStart([char]37).Trim()); continue }; if ($line.StartsWith('V:')) { $now = $line.Substring(2).Trim().Split(' ')[0]; continue }
            if ($now -cne $voice -or ($line.Length -gt 1 -and $line[1] -ceq [char]':')) { continue }
            foreach ($m in [regex]::Matches([regex]::Replace($line, '"[^"]*"', ''), "([\^=_]?)([A-Ga-gz])([,']*)(\d*)(-?)")) {
                [int] $long = $unit; if ($m.Groups[4].Value) { $long = $unit * [int]$m.Groups[4].Value }
                if ($m.Groups[2].Value -cne 'z') { if ($tied) { $out[$out.Count - 2] += $long } else { $out.Add($at); $out.Add($long); $out.Add($names.Count - 1) } }; $tied = $m.Groups[5].Value -ceq '-'; $at += $long
            }
        }
        return $out.ToArray()
    }
    # Which note each syllable starts on; a syllable may hold several. Strong ones look for strong notes. Nothing if there are too few notes
    static [int[]] Fit([LyricLine] $line, [int[]] $from, [int[]] $long, [int] $beats) {
        [int] $n = $line.Syllables.Length; [int] $m = $from.Length; if ($n -gt $m -or $n -eq 0) { return $null }
        [double[]] $sum = [double[]]::new($n * $m); [Array]::Fill[double]($sum, 1e9); [int[]] $way = [int[]]::new($n * $m); $sum[0] = 0
        for ([int] $i = 1; $i -lt $n; $i++) { for ([int] $j = $i; $j -lt $m; $j++) {
            [double] $w = [LyricNotes]::Weight($from, $long, $j, $beats); [double] $cost = 0.4 * $w; if ($line.Syllables[$i].Strong) { $cost = 4.5 - $w }
            for ([int] $k = $i - 1; $k -lt $j; $k++) { [double] $c = $sum[($i - 1) * $m + $k] + $cost + 0.8 * ($j - $k - 1); if ($c -lt $sum[$i * $m + $j]) { $sum[$i * $m + $j] = $c; $way[$i * $m + $j] = $k } } } }
        [int] $end = $n - 1; [double] $low = 1e9; for ([int] $j = $n - 1; $j -lt $m; $j++) { [double] $c = $sum[($n - 1) * $m + $j] + 0.8 * ($m - 1 - $j); if ($c -lt $low) { $low = $c; $end = $j } }
        [int[]] $out = [int[]]::new($n); for ([int] $i = $n - 1; $i -ge 0; $i--) { $out[$i] = $end; $end = $way[$i * $m + $end] }; return $out
    }
    # light syllables that pull harder than the strong one beside them
    static [string[]] Wrong([LyricLine] $line, [int[]] $fit, [int[]] $from, [int[]] $long, [int] $beats) {
        [System.Collections.Generic.List[string]] $out = [System.Collections.Generic.List[string]]::new(); [int] $n = $line.Syllables.Length
        for ([int] $i = 0; $i -lt $n; $i++) {
            [LyricSyllable] $s = $line.Syllables[$i]; if (-not $s.Strong -or $s.Stress -ne 2) { continue }; [double] $mine = [LyricNotes]::Weight($from, $long, $fit[$i], $beats)
            foreach ($j in [int[]]@(($i - 1), ($i + 1))) { if ($j -lt 0 -or $j -ge $n -or $line.Syllables[$j].Stress -gt 0 -or $line.Syllables[$j].Strong) { continue }; if ([LyricNotes]::Weight($from, $long, $fit[$j], $beats) - $mine -ge 1) { $out.Add("`"$($line.Syllables[$j].Text.ToLowerInvariant())`" lands harder than `"$($s.Text.ToUpperInvariant())`""); break } }
        }
        return $out.ToArray()
    }
    # phrases, parted by rests, shared out over the lines: each line takes one or more in a row, as near its syllables as they come
    static [int[]] Share([int[]] $notes, [int[]] $syllables) {
        [int] $p = $notes.Length; [int] $n = $syllables.Length; if ($p -lt $n) { return $null }; [double[]] $sum = [double[]]::new(($n + 1) * ($p + 1)); [Array]::Fill[double]($sum, 1e9); [int[]] $way = [int[]]::new(($n + 1) * ($p + 1)); $sum[0] = 0
        for ([int] $i = 1; $i -le $n; $i++) { for ([int] $j = $i; $j -le $p; $j++) { [int] $have = 0; for ([int] $k = $j - 1; $k -ge $i - 1; $k--) { $have += $notes[$k]; [double] $off = $have - $syllables[$i - 1]; if ($off -lt 0) { $off = -2 * $off }; [double] $c = $sum[($i - 1) * ($p + 1) + $k] + $off; if ($c -lt $sum[$i * ($p + 1) + $j]) { $sum[$i * ($p + 1) + $j] = $c; $way[$i * ($p + 1) + $j] = $k } } } }
        [int[]] $out = [int[]]::new($n + 1); [int] $at = $p; for ([int] $i = $n; $i -ge 0; $i--) { $out[$i] = $at; $at = $way[$i * ($p + 1) + $at] }; return $out
    }
}

# Words a singer says another way than Kokoro's front end does today. It reads y'all as "I all", uh as "oo" and la as "law"
$SungWords = @{ "y'all" = 'jˈɔl'; 'uh' = 'ˈʌ'; 'la' = 'lˈɑ' }; foreach ($word in $Say.Keys) { $SungWords[$word] = $Say[$word] }

function ConvertTo-LyricLine($Read) {
    $names = [System.Collections.Generic.List[string]]::new(); $phones = [System.Collections.Generic.List[string]]::new(); $pauses = [System.Collections.Generic.List[bool]]::new(); $guessed = [System.Collections.Generic.List[bool]]::new()
    $all = [string]$Read.KokoroPhones; $written = [string]$Read.Written
    foreach ($token in $Read.Tokens) {
        if ($null -eq $token.EmissionStart) { continue }; $said = $all.Substring($token.EmissionStart, $token.EmissionEnd - $token.EmissionStart).Trim()
        if (!$said -or ',.;:!?—…'.IndexOf($said[0]) -ge 0) { if ($said -and $pauses.Count) { $pauses[$pauses.Count - 1] = $true }; continue }
        $name = $written.Substring($token.SourceStart, $token.SourceEnd - $token.SourceStart); $also = $SungWords[$name.ToLowerInvariant().Replace([char]0x2019, [char]39)]; if ($also) { $said = $also }
        $rule = $token.PronunciationSource -cin 'Phonics', 'Rules', 'Spelled'
        foreach ($part in $said.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) { $names.Add($name); $phones.Add($part); $pauses.Add($false); $guessed.Add($rule -and !$also); $name = '' }
    }
    [LyricLine]::new($written, $names.ToArray(), $phones.ToArray(), $pauses.ToArray(), $guessed.ToArray())
}

# [Verse] headings part the sections, or blank lines where there are none
function Split-Lyric([string[]] $text) {
    $rows = @($text -split '\r?\n').ForEach({ $_.Trim() }); $marked = [bool]($rows -match '^\[.+\]$'); $now = $null; $n = 0
    foreach ($row in $rows) {
        if ($row -match '^\[(.+)\]$') { if ($now -and $now.Lines) { $now }; $now = @{ Name = $Matches[1]; Lines = @(); Bars = 0; Energy = '' }; continue }
        if (!$row) { if (!$marked -and $now -and $now.Lines) { $now; $now = $null }; continue }
        if (!$now) { $n++; $now = @{ Name = "Part $n"; Lines = @(); Bars = 0; Energy = '' } }; $now.Lines += $row
    }
    if ($now -and $now.Lines) { $now }
}

function Get-LyricSections($Voice, $parts) {
    foreach ($part in $parts) {
        $said = @($Voice.Read([string[]]$part.Lines)); if ($lost = $said.Where({ !$_.Complete })) { throw "Kokoro's front end can't say all of: $($lost[0].Written)" }
        $lines = [LyricLine[]]@($said.ForEach({ ConvertTo-LyricLine $_ })); if ($empty = $lines.Where({ !$_.Syllables.Length })) { throw "No syllables in: $($empty[0].Text)" }
        $made = [LyricSection]::new($part.Name, $lines); $made.Bars = $part.Bars; $made.Energy = $part.Energy; $made
    }
}

# a rhythm as text: a cell for each beat, the bars parted by ||
function Format-LyricGrid([LyricLine] $Line, [int[]] $At, [int] $beats) {
    $cells = [ordered]@{}; for ($i = 0; $i -lt $At.Length; $i++) { $beat = [int][Math]::Floor($At[$i] / 4); if (!$cells.Contains("$beat")) { $cells["$beat"] = @() }; $s = $Line.Syllables[$i]; $cells["$beat"] += $s.Strong ? $s.Text.ToUpperInvariant() : $s.Text.ToLowerInvariant() }
    $first = [Math]::Min(0, [int][Math]::Floor($At[0] / 4)); $last = [int][Math]::Floor($At[-1] / 4); $out = ''
    for ($b = $first; $b -le $last; $b++) { $out += ($b % $beats -eq 0 ? ' || ' : $b -eq $first ? '' : ' | ') + ($cells["$b"] ? $cells["$b"] -join ' ' : '-') }; $out.Trim()
}

function Format-Lyric($sections, [int] $beats, [int] $tempo, [bool] $Grid) {
    $list = { param($name, $items) $items = @($items | Select-Object -Unique); if ($items) { '  {0,-14}{1}' -f $name, ($items -join ', ') } }
    $shown = @{}; foreach ($s in $sections) {
        $words = $s.Lines.Text -join "`n"; if ($shown[$words]) { "$($s.Name)  the same words as $($shown[$words])"; ''; continue }; $shown[$words] = $s.Name
        "$($s.Name)  ($($s.Lines.Letter -join ''), in $($s.Threes ? 'threes' : 'twos'))"
        for ($i = 0; $i -lt $s.Lines.Length; $i++) {
            $l = $s.Lines[$i]; $count = $l.Fewest() -lt $l.Syllables.Length ? "$($l.Fewest())-$($l.Syllables.Length)" : "$($l.Syllables.Length)"
            '  {0,2} {1} {2,5} syl {3,2} beats  {4}' -f ($i + 1), $l.Letter, $count, $l.Beats, $l.Sung(); if ($l.Flag) { "     >> $($l.Flag)" } elseif ($l.Note) { "      . $($l.Note)" }
            if ($Grid -and $s.Bars) { $bars = [int][Math]::Floor($s.Bars / $s.Lines.Length); $at = [LyricNotes]::Place($l, $bars, $beats); $at ? "      $(Format-LyricGrid $l $at $beats)" : "     >> does not fit in $bars bars" }
        }
        & $list 'rhymes' $s.Rhymes; & $list 'inner rhymes' $s.Inner; & $list 'same start' $s.Repeats; & $list 'open to hold' $s.Holds; & $list 'tight to hold' $s.Tight; & $list 'hard fast' $s.Hard
        & $list 'guessed' @($s.Lines.Words.Where({ $_.Guessed -and $_.Text }).ForEach({ "$($_.Text) $($_.Phones)" })); ''
    }
}

# Each phrase of the score against the line it carries
function Test-LyricScore($sections, [string] $text, [int] $beats) {
    $names = [System.Collections.Generic.List[string]]::new(); $notes = [LyricNotes]::Read($text, 'Vocal', $names); $sung = [ordered]@{}
    for ($i = 0; $i -lt $notes.Length; $i += 3) { $key = "$($notes[$i + 2])"; if (!$sung.Contains($key)) { $sung[$key] = [System.Collections.Generic.List[int[]]]::new() }; $sung[$key].Add($notes[$i..($i + 1)]) }
    $keys = @($sung.Keys); if ($keys.Count -ne @($sections).Count) { "The score sings in $($keys.Count) sections and the lyric has $(@($sections).Count), so they are matched in order" }
    for ($k = 0; $k -lt [Math]::Min($keys.Count, @($sections).Count); $k++) {
        $s = @($sections)[$k]; $all = $sung[$keys[$k]]; $cuts = [System.Collections.Generic.List[int]]::new(); $cuts.Add(0); for ($i = 1; $i -lt $all.Count; $i++) { if ($all[$i][0] -gt $all[$i - 1][0] + $all[$i - 1][1]) { $cuts.Add($i) } }; $cuts.Add($all.Count)
        $sizes = [int[]]@(for ($c = 1; $c -lt $cuts.Count; $c++) { $cuts[$c] - $cuts[$c - 1] }); $share = [LyricNotes]::Share($sizes, [int[]]$s.Lines.ForEach({ $_.Syllables.Length })); if (!$share) { "$($s.Name): $($sizes.Length) phrases for $($s.Lines.Length) lines"; continue }
        for ($i = 0; $i -lt $s.Lines.Length; $i++) {
            $mine = $all.GetRange($cuts[$share[$i]], $cuts[$share[$i + 1]] - $cuts[$share[$i]]).ToArray(); $from = [int[]]$mine.ForEach({ $_[0] }); $long = [int[]]$mine.ForEach({ $_[1] }); $fit = [LyricNotes]::Fit($s.Lines[$i], $from, $long, $beats)
            $wrong = $fit ? [LyricNotes]::Wrong($s.Lines[$i], $fit, $from, $long, $beats) : @("$($s.Lines[$i].Syllables.Length) syllables, only $($from.Length) notes")
            [pscustomobject]@{ Section = $s.Name; Line = $i + 1; Notes = $from.Length; Syllables = $s.Lines[$i].Syllables.Length; Says = $wrong ? $wrong -join '; ' : 'ok'; Text = $s.Lines[$i].Text; Wrong = @($wrong).Count }
        }
    }
}

function Read-LyricText($Voice, $parts, [int] $beats, [int] $tempo) {
    $sections = @(Get-LyricSections $Voice $parts)
    # the second verse goes to the first verse's tune, so its lines answer the same ones there
    $seen = @{}; foreach ($s in $sections) {
        $base = $s.Name -replace '\W*\d+$', ''; $old = $seen[$base]; if (!$old -or $base -ceq 'Part') { $seen[$base] = $s; continue }
        for ($i = 0; $i -lt [Math]::Min($old.Lines.Length, $s.Lines.Length); $i++) { $l = $s.Lines[$i]; if ($l.Flag -or $old.Lines[$i].Flag -or $l.Text -ceq $old.Lines[$i].Text) { continue }; if ([LyricPair]::new($old.Lines[$i], $l).Kind -eq 2) { $l.Note = "won't go to the tune of line $($i + 1) in the first $($base.ToLowerInvariant()), which has $($old.Lines[$i].Syllables.Length) syllables and $($old.Lines[$i].Beats) beats" } }
    }
    , $sections
}


# set, section, rhyme letters, lines that must be flagged, words that are hard fast, inner rhymes; then a line each: syllables,
# beats as / and light syllables as . (? where only the count is judged), and the words. The rules were set on First. Held was
# written with it and run once, on commit 3628f14; Late was written after that, before the rule for a
# small last word, and run once on a361358; Last was written after that, before sections had twos and threes
$Answers = @'
@ first Verse AABB - - -
8 ././././ I walked the river road alone
8 ././././ And every light was turned to stone
8 ././././ I kept a candle in the rain
8 ././././ And waited for the morning train
@ first Verse ABCB - - -
8 ././././ The kitchen radio was on
6 ./././ A song I half forgot
8 ././././ You danced across the checkered floor
6 ./././ And let the coffee rot
@ first Verse AABB 2 - -
7 /./././ Tell me what the river said
12 ? Tell me everything that the old river has said
7 /./././ Every stone it carried down
7 /./././ Every word it ever drowned
@ first Chorus AABB - - -
8 /./././. Hold me closer, hold me longer
8 /./././. Every night we're getting stronger
7 /./././ Hold me till the morning comes
7 /./././ Listen to the distant drums
@ first Verse AA - - -
12 ../../../../ At the end of the road there's a house on the hill
12 ../../../../ And the lamp in the window is burning there still
@ first Verse AABB - - -
8 ././././ I'm gonna call Maria back
8 ././././ She ain't about to cut me slack
8 ././././ Y'all wanna talk about the past
8 ././././ It never was about to last
@ held Verse ABAB - - -
8 ././././ The neighbor's dog is barking low
6 ./././ The moon is on the wire
8 ././././ I pack my bag and turn to go
6 ./././ My heart is still on fire
@ held Verse AABB 4 - -
7 /./././ Monday morning, empty street
7 /./././ Broken bottles at my feet
7 /./././ Nothing left for me to lose
14 ? I already sold the car and my guitar and my shoes
@ held Chorus AABB - - -
8 /./././. Burn it down and build it higher
8 /./././. Feed the night into the fire
7 /./././ Give me something I can keep
7 /./././ Give me rivers, give me sleep
@ held Verse AA - strength+stripped,sixth+street -
8 ././././ Her strength stripped bare, she asked for light
8 ././././ The sixth street lamps went out last night
@ held Verse AABB - - -
8 ././././ I should've known you'd never call
8 ././././ I couldn't hear it through the wall
8 ././././ Lakeisha left for Tennessee
8 ././././ And never said a word to me
@ held Verse AABB 2 - -
8 ././././ I left my coat beside the door
10 /./././../ Underneath the yellow light on the floor
8 ././././ You never called, you never wrote
8 ././././ I found the ticket in your coat
@ held Chorus AA - - night+light,lies+surprise
8 ././././ All night the light was in your eyes
8 ././././ And all my lies were no surprise
@ held Verse AABB - - -
8 ././././ We're tryna make it out of here
8 ././././ I ain't been sleepin' right all year
7 /./././ Lemme hear you, lemme go
7 /./././ Yeah, you know I told you so
@ held Verse AA - - -
8 ././././ Dimitri lost his phone in Queens
8 /../././ Anjali sleeps behind the screens
@ held Verse AABB 3 - -
8 ././././ I count the cars along the bay
8 ././././ I watch the water turn to gray
2 ./ You're gone
10 ./././././ And nothing that I do will bring it on
@ late Verse AABB - - -
8 ././././ I never knew what I was on
8 ././././ I never asked you where you're from
7 /./././ Pick the broken pieces up
7 /./././ Pour the coffee in the cup
@ late Verse ABAB 3 - -
8 ././././ The bus pulled in at half past nine
6 ./././ I had no place to go
17 ? So I just sat there on the curb for a while and counted every sign
6 ./././ And listened to the snow
@ late Chorus AABB - - -
7 /./././ Love me like a summer storm
7 /./././ Keep me close and keep me warm
8 /./././. When the winter wind is calling
8 /./././. Hold my hand when I am falling
@ late Verse AA - next+stage -
8 ././././ The guests slept late, the next stage closed
8 ././././ My phone stayed off, my front door froze
@ late Verse AA - - -
7 /./././ Marcus and Elena danced
7 /./././ Every time they got the chance
@ last Verse AABB 4 - -
8 ././././ The kettle sang before the dawn
8 ././././ The porch light hummed and you were gone
8 ././././ I drove until the gas ran out
16 ? With nothing but the radio to keep me company and shout
@ last Verse ABCB - - -
8 ././././ There's sugar on the windowsill
6 ./././ And cinders in the grate
8 ././././ My brother wouldn't say a word
6 ./././ He only said it's late
@ last Verse AABB - - -
12 ../../../../ We were dancing all night in the back of the hall
12 ../../../../ And the moon was a coin on the top of the wall
12 ../../../../ You were laughing so hard that you fell in the snow
12 ../../../../ And I never have wanted to let someone go
@ last Chorus AABB 2 - -
7 /./././ Turn it up and let it ring
5 /././ Everybody sing
7 /./././ Take it slow and take it home
7 /./././ Take me anywhere you roam
@ last Verse AA - - -
9 ./../././ Ain't nobody gonna stop me now
8 ././././ And Carlos never showed me how
@ last Verse AA - asked+strange -
8 ././././ She asked strange questions all day long
8 ././././ And hummed the chorus of my song
'@
function Test-LyricPractice($Voice, [string[]] $Sets) {
    $placed = [System.Collections.Generic.List[object]]::new(); $tally = [ordered]@{}; $count = { param($set, $what, $right, $of, $say) $key = "$set, $what"; if (!$tally.Contains($key)) { $tally[$key] = [int[]]::new(2) }; $tally[$key][0] += $right; $tally[$key][1] += $of; if ($right -lt $of) { "  $set, ${what}: $say" } }
    foreach ($block in ("`n" + $Answers.Replace("`r", '')) -split "`n@ " | Where-Object { $_.Trim() }) {
        $rows = @($block.Trim() -split "`n"); $set, $name, $letters, $bad, $hard, $inner = $rows[0].Split(' '); if ($Sets -and $set -cnotin $Sets) { continue }; $want = @($rows[1..($rows.Count - 1)].ForEach({ , $_.Split(' ', 3) }))
        $s = @(Get-LyricSections $Voice @(@{ Name = $name; Lines = @($want.ForEach({ $_[2] })); Bars = 0; Energy = '' }))[0]
        foreach ($l in $s.Lines) { $placed.Add($l) }
        for ($i = 0; $i -lt $want.Count; $i++) {
            $l = $s.Lines[$i]; $n = [int]$want[$i][0]; & $count $set 'syllables' ([int]($n -ge $l.Fewest() -and $n -le $l.Syllables.Length)) 1 "$($l.Text): $n, not $($l.Syllables.Length)"
            if ($want[$i][1] -cne '?') { & $count $set 'pattern as sung' ([int]($l.Pattern() -ceq $want[$i][1] -or ($l.Fewest() -lt $l.Syllables.Length -and $l.Pattern().TrimEnd('.') -ceq $want[$i][1].TrimEnd('.')))) 1 "$($l.Sung()), not $($want[$i][1])" }
        }
        $got = @(for ($i = 0; $i -lt $s.Lines.Length; $i++) { if ($s.Lines[$i].Flag) { "$($i + 1)" } }) -join ','; & $count $set 'lines that need a flag' ([int]($bad -cne '-' -and $got -split ',' -ccontains $bad)) ([int]($bad -cne '-')) "$($rows[1]): line $bad"
        $false1 = @(@($got -split ',').Where({ $_ -and $_ -cne $bad })); & $count $set 'lines that need none' ($want.Count - [int]($bad -cne '-') - $false1.Count) ($want.Count - [int]($bad -cne '-')) "$($rows[1]): flagged $($false1 -join ', '), $($s.Lines.Flag -join ' ')"
        & $count $set 'rhyme letters' ([int](($s.Lines.Letter -join '') -ceq $letters)) 1 "$letters, not $($s.Lines.Letter -join '') $($s.Lines.ForEach({ [LyricSection]::EndWord($_) }) -join ' ')"
        foreach ($pair in @('hard fast', $hard, @($s.Hard).ForEach({ $_.Replace(' ', '+') })), @('inner rhymes', $inner, @($s.Inner).ForEach({ $_.Replace(' / ', '+') }))) {
            $asked = @($pair[1].Split(',').Where({ $_ -cne '-' })); $found = @($pair[2] | Select-Object -Unique); $hit = @($asked.Where({ $_ -cin $found })).Count; $extra = @($found.Where({ $_ -cnotin $asked }))
            & $count $set $pair[0] $hit $asked.Count "missed $(@($asked.Where({ $_ -cnotin $found })) -join ', ')"; if ($extra) { & $count $set "$($pair[0]), nothing extra" 0 $extra.Count "$($extra -join ', ')" }
        }
    }
    # each line on its own rhythm must pass, and the same rhythm moved by a beat must not
    if (!$Sets) {
        $sums = [int[]]::new(3); foreach ($l in $placed) {
            $at = [LyricNotes]::Place($l, 2, 4); if (!$at) { continue }; $sums[0]++; $long = [int[]]@(for ($i = 0; $i -lt $at.Length; $i++) { $i + 1 -lt $at.Length ? $at[$i + 1] - $at[$i] : 4 })
            $k = 1; foreach ($by in 0, 4) { $from = [int[]]$at.ForEach({ $_ + $by }); if ([bool][LyricNotes]::Wrong($l, [LyricNotes]::Fit($l, $from, $long, 4), $from, $long, 4) -eq [bool]$by) { $sums[$k]++ }; $k++ }
        }
        $tally['a rhythm for the line, passes'] = [int[]]@($sums[1], $sums[0]); $tally['moved by a beat, caught'] = [int[]]@($sums[2], $sums[0])
    }
    foreach ($key in $tally.Keys) { if ($tally[$key][1]) { '{0,-40}{1,3} of {2}' -f $key, $tally[$key][0], $tally[$key][1] } }
}

if (!$Kokoro) { $Kokoro = & "$PSScriptRoot/../../PowerML.ps1" -Mode Api -Assets $Assets }
if ($Practice) { Test-LyricPractice $Kokoro $Sets; return }
$clock = [Diagnostics.Stopwatch]::StartNew(); $beats = 4; $tempo = 0
if ($Song) { $beats = $Song.BeatsPerBar; $tempo = $Song.Tempo; $parts = @($Song.Sections.Where({ $_.Lines }).ForEach({ @{ Name = $_.Name; Lines = $_.Lines; Bars = $_.Bars; Energy = "$($_.Energy)" } })) } else { $parts = @(Split-Lyric $Lyric) }
if (!$parts) { throw 'There are no lyrics to read' }
$sections = Read-LyricText $Kokoro $parts $beats $tempo
$score = if ($Abc) { @(Test-LyricScore $sections ([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Abc).Path)) $beats) }
$text = @(Format-Lyric $sections $beats $tempo $Place) + @(if ($Abc) { 'Words on the score'; foreach ($row in $score) { $row -is [string] ? "  $row" : ('  {0,-9}{1,2} {2,3} notes {3,3} syl  {4}' -f $row.Section, $row.Line, $row.Notes, $row.Syllables, $row.Says) }; '' })
$lines = @($sections.Lines); $flags = @($lines.Where({ $_.Flag }).Text | Select-Object -Unique).Count
$text += "$($lines.Count) lines, $flags to fix, $([Math]::Round($clock.Elapsed.TotalSeconds, 1)) s"
if (!$Quiet) { Write-Host ($text -join "`n") }
[pscustomobject]@{ Sections = $sections; Flagged = $flags; Score = $score; Report = $text -join "`n"; Seconds = $clock.Elapsed.TotalSeconds }
