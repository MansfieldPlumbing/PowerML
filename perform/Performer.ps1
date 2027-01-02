# Performer.ps1 - small cooperating policies that perform a passage: lengths, loudness, voicing, cadence, emphasis and articulation.
# Every policy reads the same field of the passage. Weights come from one file; nothing here knows its sizes beforehand.
#
#   -Mode Compile : compile PassageField and Performer to typed code with PSC, into Performer.dll beside this script
#   -Mode Read    : -Weights performer.kpf -Phones '...' [-Voice af_heart] gives Durations, Pitch and Energy
#   -Mode Test    : -Weights performer.kpf [-Phones '...|...'] [-Against folder] checks what must always hold, then any reference folder
#   -Mode Time    : -Weights performer.kpf [-Phones '...|...'] times the field and each policy, warm, on one thread
# From another script: $type = & ./Performer.ps1 -Mode Type; $me = $type::Open([IO.File]::ReadAllBytes($weights), 'af_heart'); $me.Read($phones)
param([string] $Mode = 'Read', [string] $Weights, [string] $Phones, [string] $Voice = 'af_heart', [string] $Against, [string] $Psc = "$PSScriptRoot/../../PSC/PSC.ps1", [int] $Runs = 400, [switch] $Script)
$ErrorActionPreference = 'Stop'

class PassageField {
    # What a passage's phones say about each of its words: where it stands, which marks surround it, what was said before and what
    # comes back later, what it is set against, and whether it pays off a setup. Read once for the whole passage, without strings:
    # words that sound the same share one number, and their pieces are numbers the word table is asked for.
    [int] $Count
    [int] $Sentences
    [int[]] $From
    [int[]] $To
    [int[]] $WordOf
    [int[]] $After
    [int[]] $SentenceOf
    [int[]] $Stress
    [int[]] $Nucleus
    [int[]] $Tail
    [float[]] $Facts
    [long[]] $Pieces
    hidden [byte[]] $Kinds
    hidden [int[]] $Quoted
    hidden [int[]] $PhraseOf
    hidden [int[]] $SentenceAt
    hidden [int[]] $PhraseAt
    hidden [int[]] $Same
    hidden [int[]] $Before
    hidden [int[]] $Later
    hidden [int[]] $Chain
    hidden [int[]] $Heads
    hidden [int[]] $PlainAt
    hidden [char[]] $Plain
    hidden [long[]] $Hashes
    hidden [bool[]] $Asks
    hidden [float[]] $Fade2
    hidden [float[]] $Fade3
    hidden [float[]] $Fade4
    hidden [float[]] $Fade20
    hidden [float[]] $Size

    PassageField() {
        # 1 vowel, 2 spoken, 4 main stress, 8 second stress, 16 dropped at a word's edges
        [byte[]] $k = [byte[]]::new(8448); [string] $vowels = 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'
        for ([int] $c = 0; $c -lt 8448; $c++) { if ([char]::IsLetter([char]$c)) { $k[$c] = 2 } }
        for ([int] $i = 0; $i -lt $vowels.Length; $i++) { $k[[int]$vowels[$i]] = 3 }
        $k[0x2C8] = 6; $k[0x2CC] = 10; $k[0x22] = 16; $k[0x201C] = 16; $k[0x201D] = 16; $k[0x28] = 16; $k[0x29] = 16
        $this.Kinds = $k; $this.Heads = [int[]]::new(1024); $this.Room(256)
    }

    hidden [void] Room([int] $t) {
        [int] $n = $t + 2
        $this.From = [int[]]::new($n); $this.To = [int[]]::new($n); $this.WordOf = [int[]]::new($n); $this.After = [int[]]::new($n); $this.SentenceOf = [int[]]::new($n)
        $this.Stress = [int[]]::new($n); $this.Nucleus = [int[]]::new($n); $this.Tail = [int[]]::new($n); $this.Quoted = [int[]]::new($n); $this.PhraseOf = [int[]]::new($n)
        $this.SentenceAt = [int[]]::new($n + 1); $this.PhraseAt = [int[]]::new($n + 1); $this.Same = [int[]]::new($n); $this.Before = [int[]]::new($n); $this.Later = [int[]]::new($n)
        $this.Chain = [int[]]::new($n); $this.PlainAt = [int[]]::new($n + 1); $this.Plain = [char[]]::new($n); $this.Hashes = [long[]]::new($n); $this.Asks = [bool[]]::new($n)
        # A word is a sound at least, and a space follows it.
        [int] $w = ($n -shr 1) + 2; $this.Facts = [float[]]::new(40 * $w); $this.Pieces = [long[]]::new(5 * $w)
        [float[]] $a = [float[]]::new($n); [float[]] $b = [float[]]::new($n); [float[]] $c = [float[]]::new($n); [float[]] $d = [float[]]::new($n); [float[]] $e = [float[]]::new($n)
        for ([int] $i = 0; $i -lt $n; $i++) {
            $a[$i] = [float][Math]::Exp(-$i / 2.0); $b[$i] = [float][Math]::Exp(-$i / 3.0); $c[$i] = [float][Math]::Exp(-$i / 4.0); $d[$i] = [float][Math]::Exp(-$i / 20.0)
            $e[$i] = [float]([Math]::Log(1.0 + $i) / 3.0)
        }
        $this.Fade2 = $a; $this.Fade3 = $b; $this.Fade4 = $c; $this.Fade20 = $d; $this.Size = $e
    }

    # The number of a piece: what it is (word, ending, beginning, shape), a colon, its sounds.
    static [long] Mix([long] $h, [long] $c) { return (($h -bxor $c) * 16777619L) -band 0xFFFFFFFFL }
    static [long] Mixed([long] $kind, [string] $p, [int] $a, [int] $b) {
        [long] $h = [PassageField]::Mix([PassageField]::Mix(2166136261L, $kind), 58L)
        for ([int] $i = $a; $i -lt $b; $i++) { $h = [PassageField]::Mix($h, [long][int]$p[$i]) }
        return $h
    }

    # A sentence that opens with one of these asks for something.
    static [bool] AsksWhat([string] $p, [int] $a, [int] $b) {
        [int] $n = $b - $a; if ($n -lt 2 -or $n -gt 4) { return $false }
        [string] $all = ' wˈʌt wˌʌt wʌt wˈɪʧ wˌɪʧ hˈu hˌu hu wˈɛɹ wˌɛɹ wˈɛn wˌɛn wɛn wˈI wˌI hˈW hˌW '
        for ([int] $at = 0; $at + $n + 1 -lt $all.Length; $at++) {
            if ($all[$at] -ne [char]' ' -or $all[$at + $n + 1] -ne [char]' ') { continue }
            [int] $k = 0; while ($k -lt $n -and $all[$at + 1 + $k] -eq $p[$a + $k]) { $k++ }
            if ($k -eq $n) { return $true }
        }
        return $false
    }

    [void] Read([string] $p) {
        [int] $t = $p.Length; if ($t + 2 -gt $this.WordOf.Length) { $this.Room($t + $t) }
        [byte[]] $kind = $this.Kinds; [int[]] $starts = $this.From; [int[]] $ends = $this.To; [int[]] $owner = $this.WordOf; [int[]] $closes = $this.After; [int[]] $said = $this.Quoted
        [int] $n = 0; [int] $at = 0; [int] $open = 0
        while ($at -lt $t) {
            if ($p[$at] -eq [char]' ') { $owner[$at] = -1; $at++; continue }
            [int] $stop = $at; [int] $seen = 0
            while ($stop -lt $t -and $p[$stop] -ne [char]' ') {
                [int] $u = [int]$p[$stop]; if ($u -lt 8448) { $seen = $seen -bor [int]$kind[$u] } elseif ([char]::IsLetter($p[$stop])) { $seen = $seen -bor 2 }
                $stop++
            }
            if (($seen -band 2) -ne 0) {
                [char] $a = $p[$at]; [char] $z = $p[$stop - 1]
                if ($open -eq 0 -and ($a -eq [char]0x22 -or $a -eq [char]0x201C)) { $open = 1 }
                $said[$n] = $open
                if ($stop - $at -gt 1 -and ($z -eq [char]0x22 -or $z -eq [char]0x201D)) { $open = 0 }
                for ([int] $j = $at; $j -lt $stop; $j++) { $owner[$j] = $n }
                $starts[$n] = $at; $ends[$n] = $stop; $closes[$n] = 0; $n++
            }
            else {
                for ([int] $j = $at; $j -lt $stop; $j++) {
                    $owner[$j] = -1; if ($n -eq 0) { continue }
                    [char] $c = $p[$j]; [int] $mark = 0
                    if ($c -eq [char]'.' -or $c -eq [char]0x2026) { $mark = 2 } elseif ($c -eq [char]'?') { $mark = 3 } elseif ($c -eq [char]'!') { $mark = 4 }
                    elseif ($c -eq [char]',' -or $c -eq [char]'(' -or $c -eq [char]')') { $mark = 1 } elseif ($c -eq [char]';' -or $c -eq [char]':' -or $c -eq [char]0x2014) { $mark = 5 }
                    elseif ($c -eq [char]0x22 -or $c -eq [char]0x201C -or $c -eq [char]0x201D) { $open = 1 - $open }
                    if ($mark -gt $closes[$n - 1]) { $closes[$n - 1] = $mark }
                }
            }
            $at = $stop
        }
        $this.Count = $n; $this.Sentences = 0; if ($n -eq 0) { return }
        if ($closes[$n - 1] -eq 0) { $closes[$n - 1] = 2 }
        # Sentences and phrases: where each starts, and which one a word is in.
        [int[]] $sentence = $this.SentenceOf; [int[]] $phrase = $this.PhraseOf; [int[]] $opens = $this.SentenceAt; [int[]] $begins = $this.PhraseAt; [int] $s = 0; [int] $h = 0; $opens[0] = 0; $begins[0] = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            $sentence[$i] = $s; $phrase[$i] = $h
            if ($closes[$i] -ge 2 -and $closes[$i] -le 4) { $s++; $opens[$s] = $i + 1 }
            if ($closes[$i] -ne 0) { $h++; $begins[$h] = $i + 1 }
        }
        if ($opens[$s] -ne $n) { $s++; $opens[$s] = $n }
        $this.Sentences = $s; [float[]] $x = $this.Facts; [Array]::Clear($x, 0, 40 * $n); $this.Spell($p, $n, $x)
        [int[]] $word = $this.Same; [int[]] $last = $this.Before; [int[]] $next = $this.Later; [bool[]] $ask = $this.Asks
        [float[]] $e2 = $this.Fade2; [float[]] $e3 = $this.Fade3; [float[]] $e4 = $this.Fade4; [float[]] $e20 = $this.Fade20; [float[]] $log = $this.Size
        for ([int] $j = 0; $j -lt $s; $j++) {
            [int] $s0 = $opens[$j]; [int] $s1 = $opens[$j + 1]; [int] $many = $s1 - $s0; [int] $ending = 12 + [Math]::Max(1, $closes[$s1 - 1] - 1)
            [float] $rank = [float](1.0 / (1 + $j)); [float] $left = [float](1.0 / ($s - $j)); [float] $all = [float]($s / 6.0); [float] $long = [float]($t / 500.0)
            [bool] $asked = $ask[$s0]
            # A sentence of a word or two after a long one pays off what the long one set up.
            [bool] $pays = $many -le 2 -and $j -gt 0; if ($pays) { $pays = $s0 - $opens[$j - 1] -ge 5 }
            [bool] $sets = $j + 1 -lt $s; if ($sets) { $sets = $opens[$j + 2] - $s1 -le 2 }
            for ([int] $i = $s0; $i -lt $s1; $i++) {
                [int] $f = 40 * $i; [int] $p0 = $begins[$phrase[$i]]; [int] $p1 = $begins[$phrase[$i] + 1]
                $x[$f + 4] = $e2[$i - $p0]; $x[$f + 5] = $e2[$p1 - 1 - $i]; $x[$f + 6] = $e4[$i - $s0]; $x[$f + 7] = $e4[$s1 - 1 - $i]
                if ($closes[$i] -ne 0) { $x[$f + 7 + $closes[$i]] = 1 }
                $x[$f + $ending] = 1
                if ($i -eq 0) { $x[$f + 18] = 1 } elseif ($closes[$i - 1] -ne 0) { if ($closes[$i - 1] -eq 1 -or $closes[$i - 1] -eq 5) { $x[$f + 16] = 1 } else { $x[$f + 17] = 1 } }
                $x[$f + 19] = $rank; $x[$f + 20] = $left; $x[$f + 21] = $log[$many]; $x[$f + 22] = $log[$p1 - $p0]; $x[$f + 23] = $long
                # Given and coming back: how long ago the word was said, and whether it will be said again.
                if ($last[$i] -ge 0) { $x[$f + 24] = 1; $x[$f + 25] = $e20[$i - $last[$i]] }
                if ($next[$i] -ge 0) { $x[$f + 26] = 1 }
                if ($asked) { $x[$f + 27] = 1 }; $x[$f + 28] = $said[$i]
                if ($pays) { $x[$f + 29] = 1 }; if ($sets) { $x[$f + 30] = 1 }
                if ($many -gt 1) { $x[$f + 31] = [float](($i - $s0) / [double]($many - 1)) } else { $x[$f + 31] = 1; $x[$f + 33] = 1 }
                if ($i -eq $s0) { $x[$f + 32] = 1 }
                else {
                    # Set against: another place in the passage says a different word after the same neighbour, or between the same two.
                    # Only the places that neighbour is said at are visited.
                    for ([int] $q = $word[$i - 1]; $q -ge 0; $q = $next[$q]) {
                        [int] $m = $q + 1; if ($m -ge $n -or $m -eq $i) { continue }
                        if ($sentence[$m] -ne $sentence[$q] -or $word[$m] -eq $word[$i]) { continue }
                        [bool] $right = $i + 1 -lt $s1 -and $m + 1 -lt $n; if ($right) { $right = $word[$m + 1] -eq $word[$i + 1] -and $sentence[$m + 1] -eq $sentence[$m] }
                        [int] $way = 0; if ($m -gt $i) { $way = 1 }
                        if ($right) { $x[$f + 34 + $way] = 1 } elseif ($x[$f] -gt 0 -and $x[$f + 1] -gt 0) { $x[$f + 36 + $way] = 1 }
                    }
                }
                $x[$f + 38] = $e3[$n - 1 - $i]; $x[$f + 39] = $all
            }
        }
    }

    # Each word by itself: its beats and stress, the numbers of its pieces, and which earlier word it repeats.
    hidden [void] Spell([string] $p, [int] $n, [float[]] $x) {
        [byte[]] $kind = $this.Kinds; [int[]] $starts = $this.From; [int[]] $ends = $this.To; [char[]] $bare = $this.Plain; [int[]] $at = $this.PlainAt; [long[]] $sum = $this.Hashes; [long[]] $piece = $this.Pieces
        [int[]] $word = $this.Same; [int[]] $last = $this.Before; [int[]] $next = $this.Later; [int[]] $link = $this.Chain; [int[]] $head = $this.Heads; [bool[]] $ask = $this.Asks
        [int[]] $main = $this.Stress; [int[]] $heart = $this.Nucleus; [int[]] $final = $this.Tail; [Array]::Fill($head, -1); [int] $o = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $a = $starts[$i]; [int] $b = $ends[$i]; [int] $beats = 0; [int] $first = -1; [int] $second = -1; [int] $tailAt = -1; [int] $onset = -1; [int] $core = -1
            for ([int] $k = $a; $k -lt $b; $k++) {
                [int] $u = [int]$p[$k]; if ($u -ge 8448) { continue }; [int] $q = $kind[$u]
                if (($q -band 1) -ne 0) { $beats++; $tailAt = $k; if ($onset -lt 0) { $onset = $k } } elseif (($q -band 4) -ne 0) { if ($first -lt 0) { $first = $k } } elseif (($q -band 8) -ne 0) { if ($second -lt 0) { $second = $k } }
            }
            [int] $f = 40 * $i; $x[$f] = [float]($beats / 4.0); if ($first -ge 0) { $x[$f + 1] = 1 } elseif ($second -ge 0) { $x[$f + 2] = 1 }; $x[$f + 3] = [float](($b - $a) / 10.0)
            # The vowel the stress falls on, or the first; a word without vowels is stressed on its first sound.
            [int] $mark = $first; if ($mark -lt 0) { $mark = $second }
            if ($tailAt -lt 0) { $tailAt = $a; $onset = $a }
            if ($mark -lt 0) { $core = $onset } else { $core = $tailAt; for ([int] $k = $mark; $k -le $tailAt; $k++) { [int] $u = [int]$p[$k]; if ($u -lt 8448) { if (($kind[$u] -band 1) -ne 0) { $core = $k; break } } } }
            if ($mark -ge 0) { $main[$i] = $mark - $a } else { $main[$i] = -1 }; $heart[$i] = $core - $a; $final[$i] = $tailAt - $a
            # The word without the quotes and brackets around it.
            while ($a -lt $b) { [int] $u = [int]$p[$a]; if ($u -ge 8448) { break }; if ($kind[$u] -ne 16) { break }; $a++ }
            while ($b -gt $a) { [int] $u = [int]$p[$b - 1]; if ($u -ge 8448) { break }; if ($kind[$u] -ne 16) { break }; $b-- }
            $ask[$i] = [PassageField]::AsksWhat($p, $a, $b); $at[$i] = $o
            [long] $whole = [PassageField]::Mixed(119L, $p, $a, $b); [long] $shape = [PassageField]::Mixed(115L, $p, 0, 0); [long] $sounds = 2166136261L; [int] $marks = 0
            for ([int] $k = $a; $k -lt $b; $k++) {
                [int] $u = [int]$p[$k]; [int] $q = 0; if ($u -lt 8448) { $q = $kind[$u] }; [long] $say = 0L
                if ($q -eq 6) { $say = 83L } elseif ($q -eq 10) { $say = 115L } else { if ($q -eq 3) { $say = 118L }; $bare[$o] = $p[$k]; $o++; $sounds = [PassageField]::Mix($sounds, [long]$u) }
                if ($say -ne 0L -and $marks -lt 8) { $shape = [PassageField]::Mix($shape, $say); $marks++ }
            }
            $at[$i + 1] = $o; $sum[$i] = $sounds; [int] $w = $at[$i]; [int] $g = 5 * $i
            $piece[$g] = $whole; $piece[$g + 1] = $this.Part(101L, [Math]::Max($w, $o - 3), $o); $piece[$g + 2] = $this.Part(69L, [Math]::Max($w, $o - 2), $o); $piece[$g + 3] = $this.Part(98L, $w, [Math]::Min($o, $w + 3)); $piece[$g + 4] = $shape
            # The same sounds earlier in the passage, stress aside.
            [int] $slot = [int](($sounds -bxor ($sounds -shr 15)) -band 1023L); [int] $prior = $head[$slot]
            while ($prior -ge 0) {
                if ($sum[$prior] -eq $sounds -and $at[$prior + 1] - $at[$prior] -eq $o - $w) {
                    [int] $k = 0; while ($k -lt $o - $w -and $bare[$w + $k] -eq $bare[$at[$prior] + $k]) { $k++ }
                    if ($k -eq $o - $w) { break }
                }
                $prior = $link[$prior]
            }
            $next[$i] = -1; $last[$i] = $prior; if ($prior -ge 0) { $word[$i] = $word[$prior]; $next[$prior] = $i } else { $word[$i] = $i }
            $link[$i] = $head[$slot]; $head[$slot] = $i
        }
    }

    hidden [long] Part([long] $kind, [int] $a, [int] $b) {
        [char[]] $bare = $this.Plain; [long] $h = [PassageField]::Mix([PassageField]::Mix(2166136261L, $kind), 58L)
        for ([int] $i = $a; $i -lt $b; $i++) { $h = [PassageField]::Mix($h, [long][int]$bare[$i]) }
        return $h
    }
}

class Performer {
    # What a reading gives: lengths in units of 25 ms, one for the silence before, each sound and the silence after; pitch in Hz
    # (0 where the voice stops) and energy, one of each every 12.5 ms.
    [int[]] $Durations
    [float[]] $Pitch
    [float[]] $Energy
    [float[]] $Wanted
    [PassageField] $Field
    [string] $Performs
    # No sound is shorter or longer than these. Stock keeps to 1 and 50, and parts of Kokoro refuse anything else.
    [int] $Least
    [int] $Most
    hidden [int] $Units
    hidden [int] $Lane
    # Sizes, from the weights file, rounded up to whole vectors where work is done on them.
    hidden [int] $Knots
    hidden [int] $Lex
    hidden [int] $InWide
    hidden [int] $Turn
    hidden [int] $Sense
    hidden [int] $Joint
    hidden [int] $Heard
    hidden [int] $Fused
    hidden [int[]] $Place
    hidden [int[]] $Breadth
    hidden [int[]] $Gives
    # The word table: one byte a number, a scale for each column, found by the pieces' numbers.
    hidden [sbyte[]] $Table
    hidden [float[]] $Scale
    hidden [long[]] $SlotKey
    hidden [int[]] $SlotRow
    hidden [int[]] $SoundOf
    hidden [int] $SoundCount
    # Weights, each turned so that one input's share of every output lies together. The voice is already added to the constants.
    hidden [float[]] $LexIn
    hidden [float[]] $FactIn
    hidden [float[]] $FactBias
    hidden [float[]] $Inward
    hidden [float[]] $InBias
    hidden [float[]] $Round
    hidden [float[]] $RoundBias
    hidden [float[]] $WordIn
    hidden [float[]] $WordBias
    hidden [float[]] $SoundIn
    hidden [float[]] $PlaceIn
    hidden [float[]] $LengthIn
    hidden [float[][]] $MidW
    hidden [float[][]] $MidC
    hidden [float[][]] $OutW
    hidden [float[][]] $OutB
    hidden [double] $Hz
    # Work space, kept between passages.
    hidden [float[]] $Ahead
    hidden [float[]] $Told
    hidden [float[]] $Shares
    hidden [float[]] $WordSums
    hidden [float[]] $Sums
    hidden [float[]] $Neighbours
    hidden [int[]] $Ears
    hidden [float[]] $Loud
    hidden [float[]] $Voiced
    hidden [float[]] $Bent
    hidden [float[]] $Marks
    hidden [float[]] $Lines
    hidden [float[]] $WorkA
    hidden [float[]] $WorkB
    hidden [float[]] $LogOf
    hidden [int] $Reader

    # ---- the weights file ----
    static [Performer] Open([byte[]] $bytes, [string] $voice) {
        [Performer] $me = [Performer]::new(); $me.Field = [PassageField]::new(); $me.Least = 1; $me.Most = 50; $me.Reader = 0; $me.Load($bytes, $voice); return $me
    }

    hidden [int] Int([byte[]] $b) { [int] $v = [BitConverter]::ToInt32($b, $this.Reader); $this.Reader = $this.Reader + 4; return $v }
    hidden [float[]] Halves([byte[]] $b, [int] $n) {
        [float[]] $v = [float[]]::new($n); [int] $at = $this.Reader
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $h = [int]$b[$at + 2 * $i] -bor ([int]$b[$at + 2 * $i + 1] -shl 8); [int] $m = $h -band 0x7FFF; [float] $f = 0
            if ($m -ge 1024) { $f = [BitConverter]::Int32BitsToSingle(($m -shl 13) + 939524096) } else { $f = [float]($m / 16777216.0) }
            if ($h -ge 32768) { $f = -$f }; $v[$i] = $f
        }
        $this.Reader = $at + 2 * $n; return $v
    }
    hidden [int] Up([int] $n) { [int] $l = $this.Lane; [int] $r = $n % $l; if ($r -eq 0) { return $n }; return $n + $l - $r }
    # Rows of the file are outputs. Put one input's share together, at a place among the inputs and among the outputs.
    static [void] Lay([float[]] $w, [int] $outs, [int] $ins, [int] $first, [int] $many, [float[]] $to, [int] $wide, [int] $row, [int] $column) {
        for ([int] $o = 0; $o -lt $outs; $o++) { for ([int] $j = 0; $j -lt $many; $j++) { [int] $q = ($row + $j) * $wide + $column + $o; $to[$q] = $to[$q] + $w[$o * $ins + $first + $j] } }
    }
    static [void] Fold([float[]] $w, [int] $outs, [int] $ins, [int] $first, [float[]] $constant, [float[]] $to, [int] $column) {
        for ([int] $o = 0; $o -lt $outs; $o++) { [double] $v = $to[$column + $o]; for ([int] $j = 0; $j -lt $constant.Length; $j++) { $v = $v + [double]$w[$o * $ins + $first + $j] * $constant[$j] }; $to[$column + $o] = [float]$v }
    }

    hidden [void] Load([byte[]] $b, [string] $voice) {
        if ($this.Int($b) -ne 0x3146504B) { throw [ArgumentException]::new('Not a performer weights file.') }
        $this.Lane = [System.Numerics.Vector[float]]::Count
        [int] $words = $this.Int($b); [int] $lexical = $this.Int($b); [int] $sounds = $this.Int($b); [int] $snd = $this.Int($b); [int] $facts = $this.Int($b); [int] $inner = $this.Int($b); [int] $fld = $this.Int($b)
        [int] $voices = $this.Int($b); [int] $pv = $this.Int($b); [int] $knot = $this.Int($b); [int[]] $hidden = [int[]]::new(6); [int[]] $made = [int[]]::new(6)
        for ([int] $i = 0; $i -lt 6; $i++) { $hidden[$i] = $this.Int($b); $made[$i] = $this.Int($b) }
        if ($facts -ne 40 -or $made[0] -ne 1 -or $made[1] -ne $knot -or $made[2] -ne $knot -or $made[3] -ne $knot -or $made[4] -ne 5 -or $made[5] -ne 2) { throw [ArgumentException]::new('These weights belong to another shape of performer.') }
        # Voices: eight characters of name, then the pitch that knots are measured from.
        [int] $who = -1
        for ([int] $i = 0; $i -lt $voices; $i++) {
            [string] $name = [System.Text.Encoding]::ASCII.GetString($b, $this.Reader, 12).TrimEnd([char]0); $this.Reader = $this.Reader + 12
            [double] $median = [BitConverter]::ToSingle($b, $this.Reader); $this.Reader = $this.Reader + 4
            if ([string]::Equals($name, $voice, [StringComparison]::Ordinal)) { $who = $i; $this.Hz = $median }
        }
        if ($who -lt 0) { throw [ArgumentException]::new('The weights hold no voice named ' + $voice) }
        $this.Performs = $voice; [int[]] $of = [int[]]::new(8448); for ([int] $i = 0; $i -lt $sounds; $i++) { [int] $c = $this.Int($b); if ($c -gt 0) { $of[$c] = $i } }
        $this.SoundOf = $of; $this.SoundCount = $sounds; $this.Knots = $knot; $this.Lex = $lexical
        [int] $i2 = $this.Up($inner); [int] $g2 = $this.Up($fld); [int] $s = 2 * $fld + $inner; $this.InWide = $i2; $this.Turn = $g2; $this.Sense = $i2 + 2 * $g2
        # The six policies: 0 length, 1 loudness, 2 voicing, 3 articulation, 4 emphasis, 5 cadence. The first four read sounds, so
        # their first layers are worked as one; those that also hear the field lie together, emphasis with them.
        [int[]] $w2 = [int[]]::new(6); [int[]] $put = [int[]]::new(6); for ([int] $i = 0; $i -lt 6; $i++) { $w2[$i] = $this.Up($hidden[$i]) }
        $put[1] = $w2[0]; $put[2] = $put[1] + $w2[1]; $put[3] = $put[2] + $w2[2]; $put[4] = $put[3]; $put[5] = 0
        [int] $near = $put[3] + $w2[3]; [int] $far = $put[3] + $w2[4]; $this.Joint = $near; $this.Heard = $put[3]; $this.Fused = $far; $this.Breadth = $w2; $this.Place = $put; $this.Gives = $made
        [float[]] $perf = $this.Halves($b, $voices * $pv); [float[]] $me = [float[]]::new($pv); for ([int] $i = 0; $i -lt $pv; $i++) { $me[$i] = $perf[$who * $pv + $i] }
        [float[]] $sound = $this.Halves($b, $sounds * $snd)
        # Words in: the table's columns, then the facts, which also open the cadence for the word itself and both its neighbours.
        [int] $wideIn = $i2 + 3 * $w2[5]; $this.FactIn = [float[]]::new(40 * $wideIn); $this.FactBias = [float[]]::new($wideIn); $this.LexIn = [float[]]::new($lexical * $i2)
        [int] $ins = $lexical + $facts + $pv; [float[]] $w = $this.Halves($b, $inner * $ins); [float[]] $c0 = $this.Halves($b, $inner)
        [Performer]::Lay($w, $inner, $ins, 0, $lexical, $this.LexIn, $i2, 0, 0); [Performer]::Lay($w, $inner, $ins, $lexical, $facts, $this.FactIn, $wideIn, 0, 0)
        [Array]::Copy($c0, 0, $this.FactBias, 0, $inner); [Performer]::Fold($w, $inner, $ins, $lexical + $facts, $me, $this.FactBias, 0)
        # The field's two recurrences: reset, update and new, forward then backward.
        $this.Inward = [float[]]::new($i2 * 6 * $g2); $this.InBias = [float[]]::new(6 * $g2); $this.Round = [float[]]::new(2 * $g2 * 3 * $g2); $this.RoundBias = [float[]]::new(6 * $g2)
        for ([int] $way = 0; $way -lt 2; $way++) {
            [float[]] $ih = $this.Halves($b, 3 * $fld * $inner); [float[]] $hh = $this.Halves($b, 3 * $fld * $fld); [float[]] $bi = $this.Halves($b, 3 * $fld); [float[]] $bh = $this.Halves($b, 3 * $fld)
            [float[]] $mine = [float[]]::new($g2 * 3 * $g2)
            for ([int] $gate = 0; $gate -lt 3; $gate++) {
                [float[]] $part = [float[]]::new($fld * $inner); [Array]::Copy($ih, $gate * $fld * $inner, $part, 0, $part.Length); [Performer]::Lay($part, $fld, $inner, 0, $inner, $this.Inward, 6 * $g2, 0, (3 * $way + $gate) * $g2)
                $part = [float[]]::new($fld * $fld); [Array]::Copy($hh, $gate * $fld * $fld, $part, 0, $part.Length); [Performer]::Lay($part, $fld, $fld, 0, $fld, $mine, 3 * $g2, 0, $gate * $g2)
                [Array]::Copy($bi, $gate * $fld, $this.InBias, (3 * $way + $gate) * $g2, $fld); [Array]::Copy($bh, $gate * $fld, $this.RoundBias, (3 * $way + $gate) * $g2, $fld)
            }
            [Array]::Copy($mine, 0, $this.Round, $way * $mine.Length, $mine.Length)
        }
        $this.WordIn = [float[]]::new($this.Sense * 2 * $far); $this.WordBias = [float[]]::new([Math]::Max($near, $far) + $w2[3]); $this.SoundIn = [float[]]::new($sounds * 7 * $near); $this.PlaceIn = [float[]]::new(6 * $near); $this.LengthIn = [float[]]::new(3 * $near)
        $this.MidW = [float[][]]::new(6); $this.MidC = [float[][]]::new(6); $this.OutW = [float[][]]::new(6); $this.OutB = [float[][]]::new(6); [int] $window = 7 * $snd
        for ([int] $net = 0; $net -lt 6; $net++) {
            [int] $h = $hidden[$net]; [int] $hp = $w2[$net]; [int] $col = $put[$net]
            if ($net -eq 0) { $ins = $window + 6 + 2 * $s + $pv } elseif ($net -lt 3) { $ins = $window + 6 + 2 * $s + $pv + 3 } elseif ($net -eq 3) { $ins = $window + 6 + 3 + 3 + $pv } elseif ($net -eq 4) { $ins = 2 * $s + $pv } else { $ins = 3 * $facts + $pv }
            $w = $this.Halves($b, $h * $ins); $c0 = $this.Halves($b, $h)
            if ($net -lt 4) {
                # A sound at one of seven places around the one being read gives a fixed share, so the products are made here once.
                for ([int] $c = 0; $c -lt $sounds; $c++) { for ([int] $q = 0; $q -lt 7; $q++) { [int] $to = ($c * 7 + $q) * $near + $col
                    for ([int] $o = 0; $o -lt $h; $o++) { [double] $v = 0; for ([int] $j = 0; $j -lt $snd; $j++) { $v = $v + [double]$w[$o * $ins + $q * $snd + $j] * $sound[$c * $snd + $j] }; $this.SoundIn[$to + $o] = [float]$v } } }
                [Performer]::Lay($w, $h, $ins, $window, 6, $this.PlaceIn, $near, 0, $col)
            }
            if ($net -eq 3) {
                # Articulation is told of a silence three more times; it doesn't hear the field.
                for ([int] $j = 0; $j -lt 3; $j++) { [Performer]::Lay($w, $h, $ins, $window + 9 + $j, 1, $this.PlaceIn, $near, 5, $col) }
                [Performer]::Lay($w, $h, $ins, $window + 6, 3, $this.LengthIn, $near, 0, $col); [Array]::Copy($c0, 0, $this.WordBias, $far, $h); [Performer]::Fold($w, $h, $ins, $ins - $pv, $me, $this.WordBias, $far)
            }
            elseif ($net -lt 5) {
                [int] $hearAt = $window + 6; if ($net -eq 4) { $hearAt = 0 }
                for ([int] $side = 0; $side -lt 2; $side++) {
                    [int] $base = $hearAt + $side * $s; [int] $out = $side * $far + $col
                    [Performer]::Lay($w, $h, $ins, $base, $inner, $this.WordIn, 2 * $far, 0, $out); [Performer]::Lay($w, $h, $ins, $base + $inner, $fld, $this.WordIn, 2 * $far, $i2, $out); [Performer]::Lay($w, $h, $ins, $base + $inner + $fld, $fld, $this.WordIn, 2 * $far, $i2 + $g2, $out)
                }
                [Array]::Copy($c0, 0, $this.WordBias, $col, $h); [Performer]::Fold($w, $h, $ins, $hearAt + 2 * $s, $me, $this.WordBias, $col)
                if ($net -eq 1 -or $net -eq 2) { [Performer]::Lay($w, $h, $ins, $ins - 3, 3, $this.LengthIn, $near, 0, $col) }
            }
            else {
                for ([int] $j = 0; $j -lt 3; $j++) { [Performer]::Lay($w, $h, $ins, $j * $facts, $facts, $this.FactIn, $wideIn, 0, $i2 + $j * $hp) }
                [Array]::Copy($c0, 0, $this.FactBias, $i2, $h); [Performer]::Fold($w, $h, $ins, 3 * $facts, $me, $this.FactBias, $i2)
            }
            [float[]] $mid = [float[]]::new($hp * $hp); [float[]] $midb = [float[]]::new($hp); $w = $this.Halves($b, $h * $h); [Performer]::Lay($w, $h, $h, 0, $h, $mid, $hp, 0, 0); $c0 = $this.Halves($b, $h); [Array]::Copy($c0, $midb, $h)
            [int] $k = $made[$net]; [int] $kp = $this.Up($k); [float[]] $end = [float[]]::new($hp * $kp); [float[]] $endb = [float[]]::new($kp); $w = $this.Halves($b, $k * $h); [Performer]::Lay($w, $k, $h, 0, $h, $end, $kp, 0, 0); $c0 = $this.Halves($b, $k); [Array]::Copy($c0, $endb, $k)
            $this.MidW[$net] = $mid; $this.MidC[$net] = $midb; $this.OutW[$net] = $end; $this.OutB[$net] = $endb
        }
        # The word table, with an index from a piece's number to its row.
        [float[]] $scales = [float[]]::new($lexical); for ([int] $i = 0; $i -lt $lexical; $i++) { $scales[$i] = [BitConverter]::ToSingle($b, $this.Reader); $this.Reader = $this.Reader + 4 }
        [int] $size = 1024; while ($size -lt 2 * $words) { $size = $size + $size }
        [long[]] $keys = [long[]]::new($size); [int[]] $rows = [int[]]::new($size); [Array]::Fill($rows, -1); [long] $mask = [long]($size - 1)
        for ([int] $i = 0; $i -lt $words; $i++) {
            [long] $key = [long][BitConverter]::ToUInt32($b, $this.Reader); $this.Reader = $this.Reader + 4; [int] $slot = [int](($key -bxor ($key -shr 15)) -band $mask)
            while ($rows[$slot] -ge 0) { $slot = ($slot + 1) -band ($size - 1) }; $keys[$slot] = $key; $rows[$slot] = $i
        }
        [sbyte[]] $lex2 = [sbyte[]]::new($words * $lexical); [Buffer]::BlockCopy($b, $this.Reader, $lex2, 0, $lex2.Length); $this.Reader = $this.Reader + $lex2.Length
        if ($this.Reader -ne $b.Length) { throw [ArgumentException]::new('The weights file is longer or shorter than its header says.') }
        $this.Table = $lex2; $this.Scale = $scales; $this.SlotKey = $keys; $this.SlotRow = $rows
        [float[]] $logs = [float[]]::new(256); for ([int] $i = 0; $i -lt 256; $i++) { $logs[$i] = [float][Math]::Log($i + 0.3) }; $this.LogOf = $logs
        [int] $room2 = [Math]::Max($near, $far) + 6 * $g2 + $i2 + 16; $this.WorkA = [float[]]::new($room2); $this.WorkB = [float[]]::new($room2); $this.Room(128, 32)
    }

    hidden [void] Room([int] $t, [int] $n) {
        # Two silences around the sounds, and one row more of words than there are, for the silence before the first.
        [int] $k = $this.Knots
        $this.Ears = [int[]]::new($t + 8); $this.Sums = [float[]]::new($t * $this.Joint); $this.Neighbours = [float[]]::new(3 * $t); $this.Wanted = [float[]]::new($t)
        $this.Loud = [float[]]::new($t * $k + 16); $this.Voiced = [float[]]::new($t * $k + 16); $this.Bent = [float[]]::new($t * $k + 16)
        [int] $w = $n + 2; $this.Ahead = [float[]]::new($w * ($this.InWide + 3 * $this.Breadth[5])); $this.Told = [float[]]::new($w * $this.Sense); $this.Shares = [float[]]::new($w * 2 * $this.Fused); $this.WordSums = [float[]]::new($w * $this.Fused)
        $this.Marks = [float[]]::new(5 * $w); $this.Lines = [float[]]::new(5 * $w)
    }

    # ---- arithmetic ----
    # Constants plus each input's share. A layer's work, for outputs in whole vectors.
    static [void] Layer([float[]] $w, [int] $wAt, [int] $ins, [float[]] $x, [int] $xAt, [float[]] $c, [int] $cAt, [float[]] $y, [int] $yAt, [int] $outs) {
        [int] $l = [System.Numerics.Vector[float]]::Count; [int] $o = 0
        for (; $o + 6 * $l -le $outs; $o += 6 * $l) {
            [System.Numerics.Vector[float]] $a0 = [System.Numerics.Vector[float]]::new($c, $cAt + $o); [System.Numerics.Vector[float]] $a1 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + $l); [System.Numerics.Vector[float]] $a2 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + 2 * $l)
            [System.Numerics.Vector[float]] $a3 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + 3 * $l); [System.Numerics.Vector[float]] $a4 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + 4 * $l); [System.Numerics.Vector[float]] $a5 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + 5 * $l)
            [int] $q = $wAt + $o
            for ([int] $j = 0; $j -lt $ins; $j++) {
                [System.Numerics.Vector[float]] $g = [System.Numerics.Vector[float]]::new($x[$xAt + $j])
                $a0 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q), $a0); $a1 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + $l), $a1); $a2 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + 2 * $l), $a2)
                $a3 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + 3 * $l), $a3); $a4 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + 4 * $l), $a4); $a5 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + 5 * $l), $a5)
                $q += $outs
            }
            $a0.CopyTo($y, $yAt + $o); $a1.CopyTo($y, $yAt + $o + $l); $a2.CopyTo($y, $yAt + $o + 2 * $l); $a3.CopyTo($y, $yAt + $o + 3 * $l); $a4.CopyTo($y, $yAt + $o + 4 * $l); $a5.CopyTo($y, $yAt + $o + 5 * $l)
        }
        for (; $o + 3 * $l -le $outs; $o += 3 * $l) {
            [System.Numerics.Vector[float]] $a0 = [System.Numerics.Vector[float]]::new($c, $cAt + $o); [System.Numerics.Vector[float]] $a1 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + $l); [System.Numerics.Vector[float]] $a2 = [System.Numerics.Vector[float]]::new($c, $cAt + $o + 2 * $l); [int] $q = $wAt + $o
            for ([int] $j = 0; $j -lt $ins; $j++) {
                [System.Numerics.Vector[float]] $g = [System.Numerics.Vector[float]]::new($x[$xAt + $j])
                $a0 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q), $a0); $a1 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + $l), $a1); $a2 = [System.Numerics.Vector]::FusedMultiplyAdd($g, [System.Numerics.Vector[float]]::new($w, $q + 2 * $l), $a2); $q += $outs
            }
            $a0.CopyTo($y, $yAt + $o); $a1.CopyTo($y, $yAt + $o + $l); $a2.CopyTo($y, $yAt + $o + 2 * $l)
        }
        for (; $o -lt $outs; $o += $l) {
            [System.Numerics.Vector[float]] $a0 = [System.Numerics.Vector[float]]::new($c, $cAt + $o); [System.Numerics.Vector[float]] $a1 = [System.Numerics.Vector[float]]::Zero; [int] $q = $wAt + $o; [int] $j = 0
            for (; $j + 2 -le $ins; $j += 2) {
                $a0 = [System.Numerics.Vector]::FusedMultiplyAdd([System.Numerics.Vector[float]]::new($x[$xAt + $j]), [System.Numerics.Vector[float]]::new($w, $q), $a0); $a1 = [System.Numerics.Vector]::FusedMultiplyAdd([System.Numerics.Vector[float]]::new($x[$xAt + $j + 1]), [System.Numerics.Vector[float]]::new($w, $q + $outs), $a1); $q += 2 * $outs
            }
            if ($j -lt $ins) { $a0 = [System.Numerics.Vector]::FusedMultiplyAdd([System.Numerics.Vector[float]]::new($x[$xAt + $j]), [System.Numerics.Vector[float]]::new($w, $q), $a0) }
            ($a0 + $a1).CopyTo($y, $yAt + $o)
        }
    }
    static [void] Leak([float[]] $x, [int] $at, [float[]] $y, [int] $n) {
        [int] $l = [System.Numerics.Vector[float]]::Count; [System.Numerics.Vector[float]] $tenth = [System.Numerics.Vector[float]]::new([float]0.1)
        for ([int] $o = 0; $o -lt $n; $o += $l) { [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($x, $at + $o); [System.Numerics.Vector]::Max($v, $v * $tenth).CopyTo($y, $o) }
    }
    # A policy from its first layer's sums to what it gives. Gives whole vectors, so what it writes to has room at the end.
    hidden [void] Finish([int] $net, [float[]] $x, [int] $at, [float[]] $y, [int] $to) {
        [int] $h = $this.Breadth[$net]; [Performer]::Leak($x, $at, $this.WorkA, $h)
        [Performer]::Layer($this.MidW[$net], 0, $h, $this.WorkA, 0, $this.MidC[$net], 0, $this.WorkB, 0, $h); [Performer]::Leak($this.WorkB, 0, $this.WorkA, $h)
        [Performer]::Layer($this.OutW[$net], 0, $h, $this.WorkA, 0, $this.OutB[$net], 0, $y, $to, $this.OutB[$net].Length)
    }

    # ---- a reading, step by step ----
    [void] Read([string] $phones) {
        $this.Attend($phones); $this.Relate(); $this.Hear(); $this.Pace(); $this.Voicing(1, $this.Loud); $this.Voicing(2, $this.Voiced); $this.Voicing(3, $this.Bent); $this.Tune(); $this.Speak()
    }

    # The passage's facts and sounds.
    [void] Attend([string] $phones) {
        [PassageField] $f = $this.Field; $f.Read($phones); [int] $t = $phones.Length + 2; $this.Units = $t
        if ($t -gt $this.Wanted.Length -or $f.Count + 2 -gt $this.Marks.Length / 5) { $this.Room([Math]::Max(2 * $t, $this.Wanted.Length), [Math]::Max(2 * $f.Count, 32)) }
        [int[]] $c = $this.Ears; [int[]] $of = $this.SoundOf; for ([int] $i = 0; $i -lt 4; $i++) { $c[$i] = 0; $c[$t + 2 + $i] = 0 }
        for ([int] $i = 0; $i -lt $phones.Length; $i++) { [int] $u = [int]$phones[$i]; if ($u -lt 8448) { $c[$i + 4] = $of[$u] } else { $c[$i + 4] = 0 } }
    }

    # The shared field: each word's pieces and facts, then what stands before and after it, both ways through the passage.
    [void] Relate() {
        [PassageField] $f = $this.Field; [int] $n = $f.Count; if ($n -eq 0) { return }
        [int] $l = $this.Lane; [int] $in = $this.InWide; [int] $wide = $in + 3 * $this.Breadth[5]; [int] $dim = $this.Lex; [int] $h = $this.Turn; [int] $whole = $this.Sense
        [float[]] $out = $this.Ahead; [float[]] $x = $f.Facts; [float[]] $w = $this.FactIn; [float[]] $c = $this.FactBias; [long[]] $piece = $f.Pieces; [long[]] $key = $this.SlotKey; [int[]] $rowOf = $this.SlotRow; [sbyte[]] $lexicon = $this.Table
        [float[]] $s = $this.Told; [int[]] $sum = [int[]]::new($dim); [float[]] $bag = $this.WorkA; [int] $mask = $key.Length - 1
        [System.Numerics.Vector[float]] $two = [System.Numerics.Vector[float]]::new([float]2); [System.Numerics.Vector[float]] $unit = [System.Numerics.Vector[float]]::One
        for ([int] $i = 0; $i -lt $n; $i++) {
            # Facts are mostly nothing, so go by the ones that aren't.
            [int] $to = $i * $wide; [int] $used = 0; [int[]] $which = $this.Picks; [Array]::Copy($c, 0, $out, $to, $wide)
            for ([int] $j = 0; $j -lt 40; $j++) { if ($x[40 * $i + $j] -ne 0) { $which[$used] = $j; $used++ } }
            [int] $u = 0
            for (; $u + 4 -le $used; $u += 4) {
                [int] $j0 = $which[$u]; [int] $j1 = $which[$u + 1]; [int] $j2 = $which[$u + 2]; [int] $j3 = $which[$u + 3]
                [System.Numerics.Vector[float]] $g0 = [System.Numerics.Vector[float]]::new($x[40 * $i + $j0]); [System.Numerics.Vector[float]] $g1 = [System.Numerics.Vector[float]]::new($x[40 * $i + $j1]); [System.Numerics.Vector[float]] $g2 = [System.Numerics.Vector[float]]::new($x[40 * $i + $j2]); [System.Numerics.Vector[float]] $g3 = [System.Numerics.Vector[float]]::new($x[40 * $i + $j3])
                $j0 = $j0 * $wide; $j1 = $j1 * $wide; $j2 = $j2 * $wide; $j3 = $j3 * $wide
                for ([int] $o = 0; $o -lt $wide; $o += $l) {
                    [System.Numerics.Vector[float]] $v = [System.Numerics.Vector]::FusedMultiplyAdd($g0, [System.Numerics.Vector[float]]::new($w, $j0 + $o), [System.Numerics.Vector[float]]::new($out, $to + $o)); $v = [System.Numerics.Vector]::FusedMultiplyAdd($g1, [System.Numerics.Vector[float]]::new($w, $j1 + $o), $v)
                    $v = [System.Numerics.Vector]::FusedMultiplyAdd($g2, [System.Numerics.Vector[float]]::new($w, $j2 + $o), $v); [System.Numerics.Vector]::FusedMultiplyAdd($g3, [System.Numerics.Vector[float]]::new($w, $j3 + $o), $v).CopyTo($out, $to + $o)
                }
            }
            for (; $u -lt $used; $u++) {
                [int] $j0 = $which[$u]; [System.Numerics.Vector[float]] $g0 = [System.Numerics.Vector[float]]::new($x[40 * $i + $j0]); $j0 = $j0 * $wide
                for ([int] $o = 0; $o -lt $wide; $o += $l) { [System.Numerics.Vector]::FusedMultiplyAdd($g0, [System.Numerics.Vector[float]]::new($w, $j0 + $o), [System.Numerics.Vector[float]]::new($out, $to + $o)).CopyTo($out, $to + $o) }
            }
            for ([int] $j = 0; $j -lt $dim; $j++) { $sum[$j] = 0 }
            for ([int] $k = 5 * $i; $k -lt 5 * $i + 5; $k++) {
                [long] $want = $piece[$k]; [int] $slot = [int](($want -bxor ($want -shr 15)) -band [long]$mask); [int] $row = $rowOf[$slot]
                while ($row -ge 0) { if ($key[$slot] -eq $want) { break }; $slot = ($slot + 1) -band $mask; $row = $rowOf[$slot] }
                if ($row -ge 0) { $row = $row * $dim; for ([int] $j = 0; $j -lt $dim; $j++) { $sum[$j] = $sum[$j] + [int]$lexicon[$row + $j] } }
            }
            for ([int] $j = 0; $j -lt $dim; $j++) { $bag[$j] = $sum[$j] * $this.Scale[$j] }
            [Performer]::Layer($this.LexIn, 0, $dim, $bag, 0, $out, $to, $s, $i * $whole, $in)
            for ([int] $o = 0; $o -lt $in; $o += $l) { [int] $q = $i * $whole + $o; ($unit - $two / ($unit + [System.Numerics.Vector]::Exp($two * [System.Numerics.Vector[float]]::new($s, $q)))).CopyTo($s, $q) }
        }
        # Two recurrences, one each way. WorkA holds what the word brings and WorkB what the past does.
        [float[]] $a = $this.Shares; [int] $gates = 6 * $h
        for ([int] $i = 0; $i -lt $n; $i++) { [Performer]::Layer($this.Inward, 0, $in, $s, $i * $whole, $this.InBias, 0, $a, $i * $gates, $gates) }
        for ([int] $way = 0; $way -lt 2; $way++) {
            [int] $past = $n * $whole; [Array]::Clear($s, $past, $whole); [float[]] $b = $this.WorkB
            for ([int] $e = 0; $e -lt $n; $e++) {
                [int] $i = $e; if ($way -eq 1) { $i = $n - 1 - $e }; [int] $at = $i * $gates + $way * 3 * $h; [int] $now = $i * $whole + $in + $way * $h
                [Performer]::Layer($this.Round, $way * 3 * $h * $h, $h, $s, $past, $this.RoundBias, $way * 3 * $h, $b, 0, 3 * $h)
                for ([int] $o = 0; $o -lt $h; $o += $l) {
                    [System.Numerics.Vector[float]] $reset = $unit / ($unit + [System.Numerics.Vector]::Exp([System.Numerics.Vector[float]]::Zero - ([System.Numerics.Vector[float]]::new($a, $at + $o) + [System.Numerics.Vector[float]]::new($b, $o))))
                    [System.Numerics.Vector[float]] $keep = $unit / ($unit + [System.Numerics.Vector]::Exp([System.Numerics.Vector[float]]::Zero - ([System.Numerics.Vector[float]]::new($a, $at + $h + $o) + [System.Numerics.Vector[float]]::new($b, $h + $o))))
                    [System.Numerics.Vector[float]] $new = [System.Numerics.Vector]::FusedMultiplyAdd($reset, [System.Numerics.Vector[float]]::new($b, 2 * $h + $o), [System.Numerics.Vector[float]]::new($a, $at + 2 * $h + $o)); $new = $unit - $two / ($unit + [System.Numerics.Vector]::Exp($two * $new))
                    [System.Numerics.Vector]::FusedMultiplyAdd($keep, [System.Numerics.Vector[float]]::new($s, $past + $o) - $new, $new).CopyTo($s, $now + $o)
                }
                $past = $now
            }
        }
    }

    # What each word tells the policies that hear the field, and the four sound policies' first layers. A sound hears its own word
    # and the next; a silence hears the word before it and the word after.
    [void] Hear() {
        [PassageField] $f = $this.Field; [int] $n = $f.Count; [int] $l = $this.Lane; [int] $far = $this.Fused; [float[]] $a = $this.Shares; [float[]] $told2 = $this.WordSums; [float[]] $c = $this.WordBias
        [Array]::Clear($this.WorkA, 0, $this.WorkA.Length); [int] $two = 2 * $far
        for ([int] $i = 0; $i -lt $n; $i++) { [Performer]::Layer($this.WordIn, 0, $this.Sense, $this.Told, $i * $this.Sense, $this.Nothing, 0, $a, $i * $two, $two) }
        [Array]::Clear($a, $n * $two, $two)
        for ([int] $i = 0; $i -le $n; $i++) {
            # Row i belongs to word i - 1: its own share and what the next word gives; row n + 1 of the shares is empty.
            [int] $own = ($i - 1) * $two; if ($i -eq 0) { $own = $n * $two }; [int] $next = $i * $two + $far
            for ([int] $o = 0; $o -lt $far; $o += $l) { ([System.Numerics.Vector[float]]::new($c, $o) + [System.Numerics.Vector[float]]::new($a, $own + $o) + [System.Numerics.Vector[float]]::new($a, $next + $o)).CopyTo($told2, $i * $far + $o) }
        }
        [int] $wide = $this.Joint; [int] $hears = $this.Heard; [int[]] $z = $this.Ears; [float[]] $w = $this.SoundIn; [float[]] $y = $this.Sums; [float[]] $place2 = $this.PlaceIn; [float[]] $fade = $f.Fade2; [int[]] $owner = $f.WordOf; [int] $t = $this.Units; [int] $row = 0; [int] $seven = 7 * $wide
        for ([int] $u = 0; $u -lt $t; $u++) {
            [int] $word = -1; if ($u -gt 0 -and $u -lt $t - 1) { $word = $owner[$u - 1] }
            if ($word -ge 0) { $row = $word + 1 }
            [int] $k0 = $z[$u] * $seven; [int] $k1 = $z[$u + 1] * $seven + $wide; [int] $k2 = $z[$u + 2] * $seven + 2 * $wide; [int] $k3 = $z[$u + 3] * $seven + 3 * $wide; [int] $k4 = $z[$u + 4] * $seven + 4 * $wide; [int] $k5 = $z[$u + 5] * $seven + 5 * $wide; [int] $k6 = $z[$u + 6] * $seven + 6 * $wide
            [float] $p0 = 0; [float] $p1 = 0; [float] $p2 = 0; [float] $p3 = 0; [float] $p4 = 0; [int] $from2 = $row * $far; [int] $to = $u * $wide
            if ($word -ge 0) {
                [int] $k = $u - 1 - $f.From[$word]; [int] $main = $f.Stress[$word]; [int] $core = $f.Nucleus[$word]
                $p0 = $fade[$k]; $p1 = $fade[$f.To[$word] - $u]; if ($k -ge $f.Tail[$word]) { $p2 = 1 }; if ($main -ge 0 -and $main -le $k -and $k -le $core) { $p3 = 1 }; $p4 = [float](($k - $core) / 6.0)
            }
            [System.Numerics.Vector[float]] $g0 = [System.Numerics.Vector[float]]::new($p0); [System.Numerics.Vector[float]] $g1 = [System.Numerics.Vector[float]]::new($p1); [System.Numerics.Vector[float]] $g2 = [System.Numerics.Vector[float]]::new($p2); [System.Numerics.Vector[float]] $g3 = [System.Numerics.Vector[float]]::new($p3); [System.Numerics.Vector[float]] $g4 = [System.Numerics.Vector[float]]::new($p4)
            for ([int] $o = 0; $o -lt $wide; $o += $l) {
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($w, $k0 + $o) + [System.Numerics.Vector[float]]::new($w, $k1 + $o) + [System.Numerics.Vector[float]]::new($w, $k2 + $o)
                [System.Numerics.Vector[float]] $v2 = [System.Numerics.Vector[float]]::new($w, $k3 + $o) + [System.Numerics.Vector[float]]::new($w, $k4 + $o) + [System.Numerics.Vector[float]]::new($w, $k5 + $o) + [System.Numerics.Vector[float]]::new($w, $k6 + $o)
                if ($o -lt $hears) { $v = $v + [System.Numerics.Vector[float]]::new($told2, $from2 + $o) } else { $v = $v + [System.Numerics.Vector[float]]::new($c, $far + $o - $hears) }
                if ($word -ge 0) {
                    $v = [System.Numerics.Vector]::FusedMultiplyAdd($g0, [System.Numerics.Vector[float]]::new($place2, $o), $v); $v2 = [System.Numerics.Vector]::FusedMultiplyAdd($g1, [System.Numerics.Vector[float]]::new($place2, $wide + $o), $v2)
                    $v = [System.Numerics.Vector]::FusedMultiplyAdd($g2, [System.Numerics.Vector[float]]::new($place2, 2 * $wide + $o), $v); $v2 = [System.Numerics.Vector]::FusedMultiplyAdd($g3, [System.Numerics.Vector[float]]::new($place2, 3 * $wide + $o), $v2)
                    $v = [System.Numerics.Vector]::FusedMultiplyAdd($g4, [System.Numerics.Vector[float]]::new($place2, 4 * $wide + $o), $v)
                }
                else { $v = $v + [System.Numerics.Vector[float]]::new($place2, 5 * $wide + $o) }
                ($v + $v2).CopyTo($y, $to + $o)
            }
        }
    }

    # Lengths. Rounding carries over from sound to sound, so the total stays true.
    [void] Pace() {
        [int] $t = $this.Units; [int[]] $d = [int[]]::new($t); [float[]] $want = $this.Wanted; [float[]] $log = $this.Neighbours; [float[]] $logs = $this.LogOf; [double] $carry = 0; [float[]] $got = $this.Few; [int] $wide = $this.Joint; [int] $floor = $this.Least; [int] $roof = $this.Most
        for ([int] $u = 0; $u -lt $t; $u++) {
            $this.Finish(0, $this.Sums, $u * $wide, $got, 0); [double] $x = [Math]::Exp($got[0]) - 0.3; $want[$u] = [float]$x
            $x = $x + $carry; [int] $n = [int][Math]::Floor($x + 0.5); if ($n -lt $floor) { $n = $floor }; if ($n -gt $roof) { $n = $roof; $x = $n }; $carry = $x - $n; $d[$u] = $n
        }
        # The other sound policies are told the length just given, and the neighbours'.
        for ([int] $u = 0; $u -lt $t; $u++) { [float] $v = 0; if ($d[$u] -lt 256) { $v = $logs[$d[$u]] } else { $v = [float][Math]::Log($d[$u] + 0.3) }; $log[3 * $u] = $v; if ($u + 1 -lt $t) { $log[3 * $u + 4] = $v } else { $log[3 * $u + 2] = 0 }; if ($u -gt 0) { $log[3 * $u - 1] = $v } else { $log[1] = 0 } }
        $this.Durations = $d
    }

    # Loudness (1), voicing (2) or articulation (3): four knots to each sound.
    [void] Voicing([int] $net, [float[]] $to) {
        [int] $t = $this.Units; [int] $wide = $this.Joint; [int] $h = $this.Breadth[$net]; [int] $col = $this.Place[$net]; [int] $l = $this.Lane; [float[]] $y = $this.Sums; [float[]] $w = $this.LengthIn; [float[]] $log = $this.Neighbours; [int] $k = $this.Knots
        for ([int] $u = 0; $u -lt $t; $u++) {
            [System.Numerics.Vector[float]] $g0 = [System.Numerics.Vector[float]]::new($log[3 * $u]); [System.Numerics.Vector[float]] $g1 = [System.Numerics.Vector[float]]::new($log[3 * $u + 1]); [System.Numerics.Vector[float]] $g2 = [System.Numerics.Vector[float]]::new($log[3 * $u + 2])
            for ([int] $o = $col; $o -lt $col + $h; $o += $l) {
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector]::FusedMultiplyAdd($g0, [System.Numerics.Vector[float]]::new($w, $o), [System.Numerics.Vector[float]]::new($y, $u * $wide + $o))
                $v = [System.Numerics.Vector]::FusedMultiplyAdd($g1, [System.Numerics.Vector[float]]::new($w, $wide + $o), $v); [System.Numerics.Vector]::FusedMultiplyAdd($g2, [System.Numerics.Vector[float]]::new($w, 2 * $wide + $o), $v).CopyTo($y, $u * $wide + $o)
            }
            $this.Finish($net, $y, $u * $wide + $col, $to, $u * $k)
        }
    }

    # Cadence and emphasis: one line through five moments of each word (its start, its stressed vowel's start, middle and end, its end),
    # added to what the mouth does.
    [void] Tune() {
        [PassageField] $f = $this.Field; [int] $n = $f.Count; if ($n -eq 0) { return }
        [int] $l = $this.Lane; [int] $in = $this.InWide; [int] $h = $this.Breadth[5]; [int] $wide = $in + 3 * $h; [float[]] $a = $this.Ahead; [float[]] $b = $this.Shares; [float[]] $got = $this.Few; [float[]] $line = $this.Lines; [int] $far = $this.Fused; [int] $col = $this.Place[4]
        for ([int] $i = 0; $i -lt $n; $i++) {
            # The word before gives by its place before, the word itself by its own, the word after by its place after.
            for ([int] $o = 0; $o -lt $h; $o += $l) {
                [System.Numerics.Vector[float]] $v = [System.Numerics.Vector[float]]::new($a, $i * $wide + $in + $h + $o) + [System.Numerics.Vector[float]]::new($this.FactBias, $in + $o)
                if ($i -gt 0) { $v = $v + [System.Numerics.Vector[float]]::new($a, ($i - 1) * $wide + $in + $o) - [System.Numerics.Vector[float]]::new($this.FactBias, $in + $o) }
                if ($i + 1 -lt $n) { $v = $v + [System.Numerics.Vector[float]]::new($a, ($i + 1) * $wide + $in + 2 * $h + $o) }
                $v.CopyTo($b, $o)
            }
            $this.Finish(5, $b, 0, $got, 0); [float] $c0 = $got[0]; [float] $c1 = $got[1]
            $this.Finish(4, $this.WordSums, ($i + 1) * $far + $col, $got, 0)
            for ([int] $j = 0; $j -lt 5; $j++) { [float] $q = [float]($j * 0.25); $line[5 * $i + $j] = $c0 * (1 - $q) + $c1 * $q + $got[$j] }
        }
        # When those moments come. A sound counts for six units of its length at most, so a line isn't held through a pause.
        [int[]] $d = $this.Durations; [int] $t = $this.Units; [int[]] $owner = $f.WordOf; [float[]] $when = $this.Marks; [int] $k = $this.Knots; [int] $at = $d[0]; [int] $u = 1
        for ([int] $i = 0; $i -lt $n; $i++) {
            while ($owner[$u - 1] -ne $i) { $at += $d[$u]; $u++ }
            [int] $first = $u; [int] $core = $f.Nucleus[$i]; [int] $open = $core; if ($f.Stress[$i] -ge 0) { $open = [Math]::Min($f.Stress[$i], $core) }
            [int] $a0 = $at; [int] $a1 = 0; [int] $a3 = -1000000; [int] $a4 = -1000000
            while ($u -lt $t - 1) {
                if ($owner[$u - 1] -ne $i) { break }
                [int] $e = $at + [Math]::Min($d[$u], 6); if ($e -gt $a4) { $a4 = $e }
                [int] $r = $u - $first; if ($r -eq $open) { $a1 = $at }; if ($r -ge $open -and $r -le $core -and $e -gt $a3) { $a3 = $e }
                $at += $d[$u]; $u++
            }
            $when[5 * $i] = $a0; $when[5 * $i + 1] = $a1; $when[5 * $i + 2] = [float](($a1 + $a3) / 2.0); $when[5 * $i + 3] = $a3; $when[5 * $i + 4] = $a4
        }
        [float] $latest = -1000000; for ([int] $i = 0; $i -lt 5 * $n; $i++) { [float] $moment = $when[$i] + [float]($i * 0.001); if ($moment -gt $latest) { $latest = $moment }; $when[$i] = $latest }
        # Pitch is heard two and a half units before its place.
        [int] $s = 1; [int] $end = 5 * $n - 1; $at = 0; [float[]] $bend2 = $this.Bent
        for ([int] $x = 0; $x -lt $t; $x++) {
            for ([int] $j = 0; $j -lt $k; $j++) {
                [float] $time = [float]($at + ($j + 0.5) / $k * $d[$x] + 2.5); while ($s -lt $end -and $when[$s] -lt $time) { $s++ }
                [float] $x0 = $when[$s - 1]; [float] $gap = [Math]::Max($when[$s] - $x0, [float]0.001); [float] $share = ($time - $x0) / $gap; if ($share -lt 0) { $share = 0 }; if ($share -gt 1) { $share = 1 }
                $bend2[$x * $k + $j] = $bend2[$x * $k + $j] + $line[$s - 1] + ($line[$s] - $line[$s - 1]) * $share
            }
            $at += $d[$x]
        }
    }

    # Knots to ticks, and where the voice stops. Switching pitch on and off inside words is heard as a wrinkled tape, so neither
    # state lasts less than four ticks: a short stop is spoken through, and a short start is given four.
    [void] Speak() {
        [int] $t = $this.Units; [int] $k = $this.Knots; [int[]] $d = $this.Durations; [int] $ticks = 0; for ([int] $u = 0; $u -lt $t; $u++) { $ticks += 2 * $d[$u] }
        [float[]] $f0 = [float[]]::new($ticks); [float[]] $n = [float[]]::new($ticks); if ($this.On.Length -lt $ticks + 16) { $this.On = [float[]]::new($ticks + $ticks + 16); $this.High = [float[]]::new($ticks + $ticks + 16) }
        [float[]] $on2 = $this.On; [float[]] $semi = $this.High; [float[]] $a = $this.Loud; [float[]] $b = $this.Voiced; [float[]] $c = $this.Bent
        [int] $x = 0; [int] $start = 0; [double] $before2 = -1000000; [int] $was = 0; [bool] $any = $false
        for ([int] $u = 0; $u -lt $t; $u++) {
            if ($d[$u] -eq 0) { continue }
            [double] $step = 2.0 * $d[$u] / $k
            for ([int] $j = 0; $j -lt $k; $j++) {
                [int] $now = $u * $k + $j; [double] $here = $start + ($j + 0.5) * $step - 0.5; if (!$any) { $was = $now; $any = $true }
                [double] $slope = 1.0 / ($here - $before2); [float] $da = $a[$now] - $a[$was]; [float] $db = $b[$now] - $b[$was]; [float] $dc = $c[$now] - $c[$was]
                while ($x -lt $ticks -and $x -le $here) { [float] $q = [float](($x - $before2) * $slope); $n[$x] = $a[$was] + $da * $q; $on2[$x] = $b[$was] + $db * $q; $semi[$x] = $c[$was] + $dc * $q; $x++ }
                $before2 = $here; $was = $now
            }
            $start += 2 * $d[$u]
        }
        while ($x -lt $ticks) { $n[$x] = $a[$was]; $on2[$x] = $b[$was]; $semi[$x] = $c[$was]; $x++ }
        [Performer]::Bridge($on2, $ticks); $x = 0
        while ($x -lt $ticks) {
            if ($on2[$x] -le 0) { $x++; continue }
            [int] $e = $x; while ($e -lt $ticks) { if ($on2[$e] -le 0) { break }; $e++ }
            [int] $more = 4 - $e + $x
            if ($more -gt 0) { [int] $lo = [Math]::Max(0, $x - ($more -shr 1)); [int] $hi = [Math]::Min($ticks, $lo + 4); $lo = [Math]::Max(0, $hi - 4); for ([int] $i = $lo; $i -lt $hi; $i++) { $on2[$i] = 1 }; $e = $hi }
            $x = $e
        }
        [Performer]::Bridge($on2, $ticks)
        [int] $l = $this.Lane; [System.Numerics.Vector[float]] $rate = [System.Numerics.Vector[float]]::new([float]([Math]::Log(2.0) / 12.0)); [System.Numerics.Vector[float]] $middle = [System.Numerics.Vector[float]]::new([float]$this.Hz)
        for ([int] $i = 0; $i -lt $ticks; $i += $l) { ($middle * [System.Numerics.Vector]::Exp($rate * [System.Numerics.Vector[float]]::new($semi, $i))).CopyTo($semi, $i) }
        for ([int] $i = 0; $i -lt $ticks; $i++) { if ($on2[$i] -gt 0) { $f0[$i] = $semi[$i] } }
        $this.Pitch = $f0; $this.Energy = $n
    }
    static [void] Bridge([float[]] $state, [int] $ticks) {
        [int] $x = 0
        while ($x -lt $ticks) {
            if ($state[$x] -gt 0) { $x++; continue }
            [int] $e = $x; while ($e -lt $ticks) { if ($state[$e] -gt 0) { break }; $e++ }
            if ($e - $x -lt 4) { for ([int] $i = $x; $i -lt $e; $i++) { $state[$i] = 1 } }; $x = $e
        }
    }
    hidden [float[]] $On = [float[]]::new(0)
    hidden [float[]] $High = [float[]]::new(0)
    hidden [float[]] $Few = [float[]]::new(64)
    hidden [float[]] $Nothing = [float[]]::new(4096)
    hidden [int[]] $Picks = [int[]]::new(40)
}

# ---- what a person or another script asks of this file ----
$dll = Join-Path $PSScriptRoot 'Performer.dll'
if ($Mode -ceq 'Compile') {
    $t = $null; $e = $null; $ast = [Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$t, [ref]$e); if ($e.Count) { throw $e[0] }
    $types = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.TypeDefinitionAst] }, $false).Extent.Text -join "`n"
    $ast = [Management.Automation.Language.Parser]::ParseInput($types, [ref]$t, [ref]$e); if ($e.Count) { throw $e[0] }
    & $Psc -SourceAst $ast -ClassName Performer -ClassNames PassageField, Performer -DeclarationsOnly -OutputPath $dll -Deterministic
    "PSC commit $(git -C (Split-Path $Psc) rev-parse --short HEAD), $((Get-Item $dll).Length) bytes"; return
}
$type = !$Script -and (Test-Path $dll) ? [Reflection.Assembly]::LoadFrom($dll).GetType('Performer', $true) : [Performer]
if ($Mode -ceq 'Type') { return $type }
if (!$Weights) { throw 'Name the weights file with -Weights.' }
$performer = $type::Open([IO.File]::ReadAllBytes((Resolve-Path $Weights).Path), $Voice)
$passages = $Phones ? $Phones.Split('|') : @('I wˈɑnt ðə blˈu wʌn . I wˈɑnt ðə ɹˈɛd wʌn , nˈɑt ðˈæt .', 'Im ɹˈʌnɪŋ əbˈWt tˌɛn mˈɪnɪts lˈAt . ɡˈO əhˈɛd æn ˈɔɹdəɹ wɪðˈWt mˈi .', 'ðə nˈObəlmən , hˈu wəz mˈʌʧ ˈɪntɹəstɪd bˈOθ bI ðə stˈɔɹi ʌv ðiz ˈɔɹfənz , sˈɛnt ɪmˈidiɪtli fəɹ ðə pˈɜɹsən fɹɑm hˈum hi hæd pˈɜɹʧəst ðə kˈYnz .')

if ($Mode -ceq 'Read') { foreach ($p in $passages) { $performer.Read($p); [pscustomobject]@{ Phones = $p; Durations = $performer.Durations; Pitch = $performer.Pitch; Energy = $performer.Energy } }; return }

if ($Mode -ceq 'Test') {
    $bad = 0; $say = { param($ok, $what) if (!$ok) { $script:bad++ }; "$($ok ? 'ok  ' : 'FAIL') $what" }
    foreach ($p in $passages + '' + '.' + 'ˈ' + ('ə ' * 3000).Trim() + $passages[0]) {
        $performer.Read($p); $d = $performer.Durations; $f = $performer.Pitch; $n = $performer.Energy; $sum = 0; foreach ($x in $d) { $sum += $x }
        $want = 0.0; for ($i = 0; $i -lt $d.Length; $i++) { $want += $performer.Wanted[$i] }; $least = [int]::MaxValue; $run = 0; $sane = $true
        for ($i = 0; $i -lt $f.Length; $i++) { $run++; if (![float]::IsFinite($f[$i]) -or ![float]::IsFinite($n[$i])) { $sane = $false }; if ($i + 1 -eq $f.Length -or ($f[$i] -gt 0) -ne ($f[$i + 1] -gt 0)) { if ($run -lt $f.Length) { $least = [Math]::Min($least, $run) }; $run = 0 } }
        & $say ($d.Length -eq $p.Length + 2 -and $f.Length -eq 2 * $sum -and $n.Length -eq 2 * $sum -and $sane -and $least -ge 4) "$($p.Length) sounds, $($performer.Field.Count) words, $($f.Length) ticks (wanted $([Math]::Round(2 * $want, 1))), shortest run of voice or silence $($least -eq [int]::MaxValue ? 'all' : $least)"
    }
    $performer.Read($passages[0]); $a = "$($performer.Pitch)"; $performer.Read($passages[1]); $performer.Read($passages[0]); & $say ($a -ceq "$($performer.Pitch)") 'a passage reads the same after another'
    if ($Against) {
        # cases.tsv holds phones; cases.bin holds, for each, what the reference made of them (see export.py).
        $lines = [IO.File]::ReadAllLines((Join-Path $Against 'cases.tsv')); $r = [IO.BinaryReader]::new([IO.File]::OpenRead((Join-Path $Against 'cases.bin')))
        $floats = { param($k) $v = [float[]]::new($k); $b = $r.ReadBytes(4 * $k); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , $v }; $ints = { param($k) $v = [int[]]::new($k); $b = $r.ReadBytes(4 * $k); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , $v }
        $most = [ordered]@{ Facts = 0.0; Lengths = 0.0; Semitones = 0.0; Energy = 0.0 }; $full = 0; $wrong = [ordered]@{ Words = 0; Pieces = 0; Durations = 0; VoicedTicks = 0 }; $gap = { param($k, $a, $b, $c) $m = 0.0; for ($i = 0; $i -lt $c; $i++) { $m = [Math]::Max($m, [Math]::Abs([double]$a[$i] - $b[$i])) }; if ($m -gt $most[$k]) { $most[$k] = $m } }
        foreach ($p in $lines) {
            $k = $r.ReadInt32(); $kind = $r.ReadInt32(); $x = & $floats (40 * $k); $u = & $ints $p.Length; $pieces = $r.ReadBytes(20 * $k)
            if ($kind) { $performer.Read($p) } else { $performer.Field.Read($p) }; $own = $performer.Field
            $same = $own.Count -eq $k; for ($i = 0; $i -lt $p.Length; $i++) { if ($own.WordOf[$i] -ne $u[$i]) { $same = $false } }; if (!$same) { $wrong.Words++ } else { & $gap 'Facts' $x $own.Facts (40 * $k) }
            for ($i = 0; $i -lt 5 * $k; $i++) { if ([BitConverter]::ToUInt32($pieces, 4 * $i) -ne $own.Pieces[$i]) { $wrong.Pieces++ } }
            if ($kind) {
                $full++; $raw = & $floats ($p.Length + 2); $d = & $ints ($p.Length + 2); $ticks = $r.ReadInt32(); $f0 = & $floats $ticks; $n = & $floats $ticks; & $gap 'Lengths' $raw $performer.Wanted $raw.Length
                if (![Linq.Enumerable]::SequenceEqual([int[]]$d, [int[]]$performer.Durations)) { $wrong.Durations++; continue }
                & $gap 'Energy' $n $performer.Energy $ticks
                for ($i = 0; $i -lt $ticks; $i++) { $a = $f0[$i]; $b = $performer.Pitch[$i]; if (($a -gt 0) -ne ($b -gt 0)) { $wrong.VoicedTicks++ } elseif ($a -gt 0) { $most.Semitones = [Math]::Max($most.Semitones, [Math]::Abs(12 * [Math]::Log2($a / $b))) } }
            }
        }
        $r.Dispose(); & $say ($wrong.Words -eq 0 -and $wrong.Pieces -eq 0 -and $most.Facts -le 1e-6) "$($lines.Length) passages of facts: largest difference $($most.Facts.ToString('g3')), $($wrong.Words) with other words, $($wrong.Pieces) other pieces"
        & $say ($wrong.Durations -eq 0 -and $most.Semitones -lt 0.01) "$full readings: largest difference in wanted length $($most.Lengths.ToString('g3')) units, pitch $($most.Semitones.ToString('g3')) semitones, energy $($most.Energy.ToString('g3')); $($wrong.Durations) with other durations, $($wrong.VoicedTicks) ticks voiced otherwise"
    }
    "$($type.Assembly.Location ? 'compiled' : 'script'): $($bad ? "$bad failed" : 'all passed')"; if ($bad) { exit 1 }; return
}

if ($Mode -ceq 'Time') {
    if ($Against) { $passages = [IO.File]::ReadAllLines((Join-Path $Against 'cases.tsv')) | Where-Object { $_.Length -gt 60 } | Select-Object -First 40 }
    $steps = 'field', 'relate', 'hear', 'lengths', 'loudness', 'voicing', 'articulation', 'cadence and emphasis', 'ticks'; $sum = [double[]]::new(9); $words = 0; $seconds = 0.0; $whole = 0.0; $bytes = 0L
    foreach ($warm in 1..60) { foreach ($p in $passages) { $performer.Read($p) } }; Start-Sleep -Milliseconds 400; foreach ($warm in 1..60) { foreach ($p in $passages) { $performer.Read($p) } }
    foreach ($p in $passages) {
        $one = [double[]]::new(9); $all = [double]::MaxValue; [Array]::Fill($one, [double]::MaxValue); $performer.Read($p); $words += $performer.Field.Count; $seconds += $performer.Pitch.Length * 0.0125
        for ($q = 0; $q -lt $Runs; $q++) {
            $c = [long[]]::new(10); $c[0] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Attend($p); $c[1] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Relate(); $c[2] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Hear(); $c[3] = [Diagnostics.Stopwatch]::GetTimestamp()
            $performer.Pace(); $c[4] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Voicing(1, $performer.Loud); $c[5] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Voicing(2, $performer.Voiced); $c[6] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Voicing(3, $performer.Bent); $c[7] = [Diagnostics.Stopwatch]::GetTimestamp()
            $performer.Tune(); $c[8] = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Speak(); $c[9] = [Diagnostics.Stopwatch]::GetTimestamp(); for ($i = 0; $i -lt 9; $i++) { $one[$i] = [Math]::Min($one[$i], $c[$i + 1] - $c[$i]) }
        }
        # Medians would do as well; the least of many runs is what the work itself takes on a shared machine. The whole is also timed in one call.
        $took = [double[]]::new($Runs); for ($q = 0; $q -lt $Runs; $q++) { $a = [Diagnostics.Stopwatch]::GetTimestamp(); $performer.Read($p); $took[$q] = [Diagnostics.Stopwatch]::GetTimestamp() - $a }; [Array]::Sort($took); $whole += $took[$Runs -shr 1]
        $a = [GC]::GetAllocatedBytesForCurrentThread(); $performer.Read($p); $bytes += [GC]::GetAllocatedBytesForCurrentThread() - $a; for ($i = 0; $i -lt 9; $i++) { $sum[$i] += $one[$i] }
    }
    $ms = 1000.0 / [Diagnostics.Stopwatch]::Frequency; "$(@($passages).Count) passages, $words words, $([Math]::Round($seconds, 1)) s of speech, $($type.Assembly.Location ? 'compiled' : 'script'), one thread, vectors of $($performer.Lane)"
    for ($i = 0; $i -lt 9; $i++) { '{0,-22} {1,8:n3} us per word' -f $steps[$i], (1000 * $ms * $sum[$i] / $words) }
    '{0,-22} {1,8:n3} us per word (median of whole readings), {2:n0} times real time, {3:n0} bytes allocated per word' -f 'whole', (1000 * $ms * $whole / $words), ($seconds * 1000 / ($whole * $ms)), ($bytes / $words); return
}
throw "Unknown mode $Mode"
