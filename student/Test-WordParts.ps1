#requires -Version 7.7
<#
.SYNOPSIS
Words built from known parts against the phonemizer's spelling guess, with each kind of failure named and each step timed.
.DESCRIPTION
Every dictionary word is built with its own entry withheld. Families are divided by their root, so no family counts on both sides;
only the Kept side scores. A dictionary reading is the reference, and it has mistakes of its own.
With -ReferencePath, a kernel from before December 24, 2026, it instead checks that both build every word alike: each dictionary word
passed over as if unknown, and made-up words. -Share 2 -Shares 4 does the third quarter, so that four can run at once.
#>
param([Parameter(Mandatory)][string] $PackagePath, [Parameter(Mandatory)][string] $KernelPath, [int] $Every = 6, [string] $MissesPath, [string] $ReferencePath, [int] $Share = 0, [int] $Shares = 1, [int] $MadeUp = 7440)
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
. "$PSScriptRoot/../PowerML.ps1"
$package = [Reflection.Assembly]::LoadFrom((Resolve-Path $PackagePath).Path); $kernel = [Reflection.Assembly]::LoadFrom((Resolve-Path $KernelPath).Path).GetType('StudentWordParts', $true)
$shipping = Open-StudentPronunciation $package; $driver = $shipping.Pronounce.Method.DeclaringType; $lexicon = $driver.Assembly.GetType('Lexicon', $true)
$readings = Open-StudentReadings $shipping (Read-StudentReadings ([Text.Encoding]::UTF8.GetString((Read-HeartResource $package 'HeartReadings.tsv'))))
$front = Open-StudentWordParts $readings $lexicon $kernel ([IO.File]::ReadAllLines("$PSScriptRoot/word-pieces.csv")) ([IO.File]::ReadAllLines("$PSScriptRoot/short-forms.csv")) ([IO.File]::ReadAllLines("$PSScriptRoot/word-stress.txt")); $words = $front.Words
$script:failed = 0; function Assert-Case([string] $Name, [bool] $Pass) { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Name" }
function Get-Parts($Word) { if (!$Word.Inner) { return $Word.Text }; $inner = Get-Parts $Word.Inner; if (!$Word.Piece) { return "($inner + $(Get-Parts $Word.Second))" }; $Word.Piece.Before ? "($($Word.Piece.Spelling)- $inner)" : "($inner -$($Word.Piece.Spelling))" }
function Measure-Best([scriptblock] $Act) { $best = 1e9; foreach ($i in 1..15) { $w = [Diagnostics.Stopwatch]::StartNew(); $null = & $Act; $best = [Math]::Min($best, $w.Elapsed.TotalMilliseconds) }; $best }

if ($ReferencePath) {
    $hidden = @{ Word = '' }; $pieces = @([IO.File]::ReadAllLines("$PSScriptRoot/word-pieces.csv").Where({ $_ -and $_[0] -cne '#' }))
    $place = [Func[string, int]]{ param($w) if ($w -ceq $hidden.Word) { return -1 }; $lexicon::Find($w) }.GetNewClosure()
    $old = [Reflection.Assembly]::LoadFile((Resolve-Path $ReferencePath).Path).GetType('StudentWordParts', $true)::new($pieces -join ';', $place, $lexicon.GetMethod('Capabilities').CreateDelegate([Func[int, int]]), $lexicon.GetMethod('Phones').CreateDelegate([Func[int, int, string]]))
    # Everything a word says of how it was built, its parts' parts too.
    function Get-All($Word) { if (!$Word) { return '-' }; "$($Word.Text) $($Word.Sound) $($Word.Pieces) $($Word.Known) $($Word.Rivals) $($Word.Piece ? "$($Word.Piece.Name):$($Word.Piece.Spelling)" : '')$($Word.Inner ? " [$(Get-All $Word.Inner)] [$(Get-All $Word.Second)]" : '')" }
    $known = [Collections.Generic.List[string]]::new(); $ids = [Collections.Generic.List[int]]::new(); for ($id = 0; $id -lt $lexicon::Count(); $id++) { $w = $lexicon::Form($id); if ($w -cmatch '^[a-z]{3,}$') { $known.Add($w); $ids.Add($id) } }
    # Known words with one to three pieces put on, by a fixed draw, their joins respelled or not.
    $draw = [Random]::new(11); $made = [Collections.Generic.List[string]]::new()
    while ($made.Count -lt $MadeUp) {
        $w = $known[$draw.Next($known.Count)]
        foreach ($n in 0..$draw.Next(3)) { $f = $pieces[$draw.Next($pieces.Count)].Split(','); if ($f[2] -ceq 'Before') { $w = $f[1] + $w; continue }; $stem = $f[3] -and $w.EndsWith($f[3]) ? $w.Substring(0, $w.Length - $f[3].Length) : ($w[-1] -ceq 'e' -and 'aeiouy'.Contains($f[1][0]) ? $w.Substring(0, $w.Length - 1) : $w); $w = $stem + $f[1] }
        if ($w.Length -le 60) { $made.Add($w) }
    }
    # And what no list of words has: marks, digits, other letters, nothing at all, and more letters than anything known.
    $odd = [string[]]('', 'a', 'un', 'ness', "o'clock", 're-entry', 'mp3s', 'naïvely', 'éclairs', 'cafés', 'un happy', 'zzzzness', 'aaaaaaaa', 'antidisestablishmentarianism', ('un' * 90 + 'happy'), ('happy' * 60))
    $counts = [ordered]@{ Words = 0; Built = 0; Tied = 0; Different = 0 }; $ticks = [long[]]::new(2); $shown = 0
    foreach ($list in $known, $made, $odd) {
        for ($i = $Share; $i -lt $list.Count; $i += $Shares) {
            $w = $list[$i]; if ($w.Length -lt 4 -and $list -isnot [string[]]) { continue }; $isKnown = [object]::ReferenceEquals($list, $known); $hidden.Word = $isKnown ? $w : ''; $words.Hidden = $isKnown ? $ids[$i] : -1; $old.Held.Clear()
            $t = [Diagnostics.Stopwatch]::GetTimestamp(); $a = $old.Compose($w, '01234', 0); $ticks[0] += [Diagnostics.Stopwatch]::GetTimestamp() - $t; $t = [Diagnostics.Stopwatch]::GetTimestamp(); $b = $words.Compose($w, '01234'); $ticks[1] += [Diagnostics.Stopwatch]::GetTimestamp() - $t
            $counts.Words++; if ($a) { $counts.Built++; if ($a.Rivals) { $counts.Tied++ } }
            if ((Get-All $a) -cne (Get-All $b)) { $counts.Different++; if ($shown++ -lt 20) { "$w`n  was $(Get-All $a)`n  now $(Get-All $b)" } }
        }
    }
    $words.Hidden = -1; ($counts.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', '
    'each word on this PC, mean, the call from here included: {0:n3} ms before, {1:n3} ms now' -f (1000.0 * $ticks[0] / [Diagnostics.Stopwatch]::Frequency / $counts.Words), (1000.0 * $ticks[1] / [Diagnostics.Stopwatch]::Frequency / $counts.Words)
    Assert-Case 'every word is built as the reference builds it' ($counts.Words -and !$counts.Different); exit $script:failed
}

# The witnesses, in a sentence, each through the whole frontend.
foreach ($word in 'kill', 'killed', 'killing', 'killer', 'killable', 'unkillable', 'unkillability', 'unkillably', 'unkillableness', 'blorptastic') {
    $sentence = "They said $word again."; $result = $front.Pronounce.Invoke($sentence); $token = @($result.Tokens | Where-Object Word -EQ $word)[0]; $was = @($shipping.Pronounce.Invoke($sentence).Tokens | Where-Object Word -EQ $word)[0]; $parse = $words.Compose($word, '01234')
    "{0,-15} was {1} ({2}), now {3} ({4}) {5}; build {6:n3} ms, sentence {7:n3} ms" -f $word, $was.Pron, $was.PronunciationSource, $token.Pron, $token.PronunciationSource, $(if ($parse) { Get-Parts $parse }), (Measure-Best { $words.Compose($word, '01234') }), (Measure-Best { $front.Pronounce.Invoke($sentence) })
}
Assert-Case 'killable is kill and -able' ((Get-Parts $words.Compose('killable', '01234')) -ceq '(kill -able)')
foreach ($pair in ('atomic', 'ətˈɑmɪk'), ('historic', 'hɪstˈɔɹɪk'), ('telegrapher', 'təlˈɛɡɹəfəɹ'), ('divinity', 'dɪvˈɪnɪti'), ('editorial', 'ˌɛdɪtˈOɹiəl'), ('algorithmic', 'ˌælɡəɹˈɪðmɪk')) { Assert-Case "$($pair[0]) pulls its stress" ($words.Compose($pair[0], '01234').Sound -ceq $pair[1]) }
Assert-Case 'unkillability keeps the sound of kill' (@($front.Pronounce.Invoke('They said unkillability again.').Tokens | Where-Object Word -EQ 'unkillability')[0].Pron.Contains('kˌɪl'))
$same = 0; $plain = 'The photographer left the door open.', 'She said, "Put the onions in first and let them cook until they''re soft."', 'The storm knocked out the power last night.'; foreach ($s in $plain) { $same += $front.Pronounce.Invoke($s).KokoroPhones -ceq $readings.Pronounce.Invoke($s).KokoroPhones }
# Chat's short forms: the table's, the rule's, and words that only look like them.
foreach ($pair in ('lol', 'lˈɑl'), ('LOL', 'ˌɛlˌOˈɛl'), ('Lol', 'lˈɑl'), ('jfc', 'ʤˌAˌɛfsˈi'), ('hmu', 'ˌAʧˌɛmjˈu'), ('bffs', 'bˌiˌɛfˈɛfs'), ('dms', 'dˌiˈɛmz'), ('hmm', 'hmm'), ('killable', 'kˈɪləbəl')) { Assert-Case "$($pair[0]) is said $($pair[1])" (@($front.Pronounce.Invoke("Yeah $($pair[0]) okay.").Tokens | Where-Object Word -CEQ $pair[0])[0].Pron -ceq $pair[1]) }
foreach ($pair in ('aberrate', 3), ('abnodation', 2), ('caravaneer', 1), ('abasement', 2)) { $t = @($front.Pronounce.Invoke("They said $($pair[0]) again.").Tokens | Where-Object Word -EQ $pair[0])[0]; Assert-Case "$($pair[0]) is stressed as Webster has it: $($t.Pron)" ((Measure-StudentStress $t.Pron)[0] -eq $pair[1]) }
# An s that is an ending, and one that is a letter.
foreach ($pair in ("dm's", 'dˌiˈɛmz'), ('DMs', 'dˌiˈɛmz'), ('cds', 'sˌidˈiz'), ("Shakespeare's", 'ʃˈAkspɛɛɹz'), ("NKVD's", 'ˌɛnkˌAvˌidˈiz'), ('IRS', 'ˌIˌɑɹˈɛs'), ('SMS', 'ˌɛsˌɛmˈɛs'), ("it's", 'ɪts')) { Assert-Case "$($pair[0]) is said $($pair[1])" (@($front.Pronounce.Invoke("Yeah $($pair[0]) okay.").Tokens | Where-Object Word -CEQ $pair[0])[0].Pron -ceq $pair[1]) }
Assert-Case 'a sentence the phonemizer cannot finish is returned as it is' (!$front.Pronounce.Invoke('They paid £10m for it.').Complete)
Assert-Case 'Btw may open a sentence' (@($front.Pronounce.Invoke('Btw it works.').Tokens)[0].PronunciationSource -ceq 'ShortForm')
Assert-Case 'sentences of known words are untouched' ($same -eq $plain.Count)

# Every dictionary word, its own entry withheld.
$weak = [regex]'(?<!ˈ)[ɪʌᵻɐɛə]'; function Get-Even([string] $S) { $weak.Replace(($S.Replace('tʃ', 'ʧ').Replace('dʒ', 'ʤ').Replace('iŋ', 'ɪŋ').Replace('ˌ', '') -creplace '([bdfɡhklmnpstvz])\1', '$1'), 'ə') }
function Get-Bones([string] $S) { (Get-Even $S) -creplace '[ˈAIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ]', '' }
function Get-Match([string] $Mine, [string[]] $Held) { $level = 0; foreach ($h in $Held) { $h = $kernel::Lone($h); if ($h -ceq $Mine) { return 2 }; if ((Get-Even $h) -ceq (Get-Even $Mine)) { $level = 1 } }; $level }
function Get-Root($Word) { while ($Word.Inner) { $Word = $Word.Inner }; $Word.Text }
function Get-Side([string] $Text) { $h = 7; foreach ($c in $Text.ToCharArray()) { $h = ($h * 31 + [int]$c) % 100003 }; $h % 2 }
$total = 0; $split = 0; $k = 0; $sum = [ordered]@{ Pieces = [int[]]::new(5); Joined = [int[]]::new(5) }; $clock = [double[]]::new(2); $watch = [Diagnostics.Stopwatch]::new(); $miss = [Collections.Generic.List[string]]::new(); $why = @{}
for ($id = 0; $id -lt $lexicon::Count(); $id++) {
    $w = $lexicon::Form($id); if ($w -cnotmatch '^[a-z]{3,}$') { continue }; $total++; if ($w.Length -lt 4) { continue }; $b = $words.Compose($w, '01234'); if (!$b) { continue }; $split++
    if ((Get-Side (Get-Root $b)) -ne 1 -or ($k++ % $Every)) { continue }
    $held = [string[]]@($(foreach ($r in 0..4) { $lexicon::Phones($id, $r).Split('|') }) | Where-Object { $_ } | Select-Object -Unique); if (!$held.Count) { continue }
    $watch.Restart(); $b = $words.Compose($w, '01234'); $clock[0] += $watch.Elapsed.TotalMilliseconds; $watch.Restart(); $guess = @($driver::SoundOut($w, $id)); $clock[1] += $watch.Elapsed.TotalMilliseconds
    $m = Get-Match $b.Sound $held; $g = $guess.Count ? (Get-Match ($kernel::Lone($guess[0])) $held) : 0; $z = $sum[$b.Piece ? 'Pieces' : 'Joined']; $z[0]++; $z[1] += $m -eq 2; $z[2] += $m -ge 1; $z[3] += $g -eq 2; $z[4] += $g -ge 1
    if (!$m) { $true1 = $kernel::Lone($held[0]); $kind = (Get-Bones $true1) -cne (Get-Bones $b.Sound) ? 'other consonants, so probably the wrong parts' : ((Get-Even $true1).Replace('ˈ', '') -ceq (Get-Even $b.Sound).Replace('ˈ', '') ? 'stress moves' : 'vowels or stress change'); $why[$kind]++; $miss.Add("$kind`t$w`t$(Get-Parts $b)`t$($b.Sound)`t$($held -join ' ')") }
}
"{0} entries of three letters or more; {1} split into known parts ({2:p0})" -f $total, $split, ($split / $total)
foreach ($n in $sum.Keys) { $z = $sum[$n]; "{0}, families kept apart, {1} words: parts exact {2:p0}, near {3:p0}; spelling guess exact {4:p0}, near {5:p0}" -f $n, $z[0], ($z[1] / $z[0]), ($z[2] / $z[0]), ($z[3] / $z[0]), ($z[4] / $z[0]) }
"misses: $(($why.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Name) $($_.Value)" }) -join '; ')"
"each word: parts {0:n3} ms from nothing held, spelling guess {1:n3} ms with the word withheld from its learning" -f ($clock[0] / $k * $Every), ($clock[1] / $k * $Every)
Assert-Case 'parts beat the guess on both kinds' (@($sum.Keys | Where-Object { $sum[$_][2] -le $sum[$_][4] }).Count -eq 0)
if ($MissesPath) { [IO.File]::WriteAllLines([IO.Path]::GetFullPath($MissesPath), $miss) }

# Whether the rest of the voice can say what the parts make.
$kernelA = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentProsody.dll')).GetType('StudentAcousticField', $true); $clockA = [Reflection.Assembly]::Load((Read-HeartResource $package 'StudentTiming.dll')).GetType('StudentTiming', $true); $model = Open-StudentHeart $package; $table = Read-StudentTimingTable (Read-HeartResource $package 'TimingContext')
$said = 0; $tries = 'That rumor is unkillable, and so is its unkillability.', 'The plan was unworkably vague.', 'Is this file downloadable?', 'She is an overthinker.', 'We relabeled the misfiled folders.', 'His rewatchability score was low.', 'It was a jawdroppingly slow download.'
foreach ($s in $tries) { $r = $front.Pronounce.Invoke($s); $built = @($r.WordParts | ForEach-Object { "$($_.Word) was $($_.Was) now $($_.Spoken)" }) -join ', '; try { $null = Invoke-StudentTimingCandidate $kernelA $clockA $model $table $front $s; $said++; "SAID $s [$built]" } catch { "REFUSED $s [$built] $($_.Exception.Message)" } }
"$said of $($tries.Count) sentences reached the generator's inputs"

# New words: forms of kept-apart verbs that the dictionary lacks, said in one sentence. Each is put in the first class it fails.
# No pronunciation exists to judge these by, so a wrong sound can only be counted on the withheld words above.
function Get-Median($Values) { $s = @($Values | Sort-Object); $s[[int][Math]::Floor($s.Count / 2)] }
$verbs = @(for ($id = 0; $id -lt $lexicon::Count(); $id++) { $w = $lexicon::Form($id); if ($w -cmatch '^[a-z]{4,7}$' -and ($lexicon::Capabilities($id) -band 31) -band 2 -and (Get-Side $w) -eq 1) { $w } })
$new = [Collections.Generic.List[object]]::new(); $step = [Math]::Max(1, [int][Math]::Floor($verbs.Count / 60)); $bare = { param($v) $v -cmatch '[^e]e$' ? $v.Substring(0, $v.Length - 1) : $v }
for ($i = 0; $i -lt $verbs.Count; $i += $step) { $v = $verbs[$i]; $s = & $bare $v; foreach ($f in "${s}able", "un${s}able", "${s}ability", "re$v", "${s}er", "${s}ingly") { if ($lexicon::Find($f) -lt 0) { $new.Add([pscustomobject]@{ Word = $f; Root = $v }) } } }
$class = [ordered]@{ 'not split into known parts' = 0; 'split two ways that sound different' = 0; 'refused: no evidence for a sound' = 0; 'said, but a sound sequence was never measured' = 0; 'said, every sequence measured' = 0 }; $thinNew = 0; $soundsNew = 0; $thinOld = 0; $soundsOld = 0; $time = @{}; foreach ($n in 'find', 'build', 'guess', 'sentence', 'timing', 'rest') { $time[$n] = [Collections.Generic.List[double]]::new() }
function Add-Time([string] $Name, [scriptblock] $Act) { $w = [Diagnostics.Stopwatch]::StartNew(); $r = & $Act; $time[$Name].Add($w.Elapsed.TotalMilliseconds); , $r }
# How many of a word's own sounds stand in a sequence (the sound before, itself, the sound after) the voice never measured.
function Get-Thin([string] $Word) { $r = $front.Pronounce.Invoke("They said $Word again."); $t = @($r.Tokens | Where-Object Word -EQ $Word)[0]; $o = Invoke-StudentTimingCandidate $kernelA $clockA $model $table $front "They said $Word again."; $from = $t.EmissionStart + 1; $to = $from + ([string]$t.Pron).Length; @(@($o.Unsupported | Where-Object { $_ -ge $from -and $_ -lt $to }).Count, ($to - $from)) }
$null = foreach ($n in $new | Select-Object -First 40) { $words.Compose($n.Word, '01234'); $driver::SoundOut($n.Word, -1); $lexicon::Find($n.Word); $front.Pronounce.Invoke("They said $($n.Word) again.") }
foreach ($n in $new) {
    $null = Add-Time find { $lexicon::Find($n.Word) }; $b = Add-Time build { $words.Compose($n.Word, '01234') }; $null = Add-Time guess { $driver::SoundOut($n.Word, -1) }
    if ($null -eq $b -or $b -isnot $kernel.Assembly.GetType('StudentWord')) { $class['not split into known parts']++; continue }; if ($b.Rivals) { $class['split two ways that sound different']++; continue }
    $r = Add-Time sentence { $front.Pronounce.Invoke("They said $($n.Word) again.") }; $null = Add-Time timing { Get-StudentTiming $clockA $table ([string]$r.KokoroPhones) }
    try { $q = Get-Thin $n.Word; $null = Add-Time rest { Invoke-StudentTimingCandidate $kernelA $clockA $model $table $front "They said $($n.Word) again." }; $o = Get-Thin $n.Root } catch { $class['refused: no evidence for a sound']++; continue }
    $thinNew += $q[0]; $soundsNew += $q[1]; $thinOld += $o[0]; $soundsOld += $o[1]; $class[$q[0] ? 'said, but a sound sequence was never measured' : 'said, every sequence measured']++
}
"$($new.Count) new words from $([Math]::Ceiling($verbs.Count / $step)) verbs: $(($class.GetEnumerator() | ForEach-Object { "$($_.Name) $($_.Value)" }) -join '; ')"
"sounds in a sequence never measured: new words {0:p1} of {1}, the dictionary verbs they came from {2:p1} of {3}" -f ($thinNew / $soundsNew), $soundsNew, ($thinOld / $soundsOld), $soundsOld
"median ms: find in the dictionary {0:n4}; build from parts {1:n3}; guess from spelling {2:n3}; whole sentence to phones {3:n2}; its timing {4:n2}; all the way to the generator's inputs {5:n2}" -f (Get-Median $time.find), (Get-Median $time.build), (Get-Median $time.guess), (Get-Median $time.sentence), (Get-Median $time.timing), (Get-Median $time.rest)
Assert-Case 'building a word costs less than guessing it' ((Get-Median $time.build) -lt (Get-Median $time.guess))
"$script:failed failed"; if ($script:failed) { exit 1 }
