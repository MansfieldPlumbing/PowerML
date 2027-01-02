# Perform.ps1 - a front end that performs speech on Kokoro's instrument, built apart from Kokoro's own front end.
# Phones come from Kokoro's pronunciation; durations, pitch and energy come from overlapping gestures here; the field step and
# the generator render them unchanged. Stock Heart's readings are used only as evidence for neutral lengths, loudness and voicing.
#
#   -Mode Evidence  : measure neutral sound lengths, loudness and voicing from stock readings (refs-train.clixml) into evidence.clixml
#   -Mode Compile   : compile class Performance to typed code with PSC (latest main)
#   -Mode Render    : -Text '...' -Which Perform|Stock|Today -Out x.wav
#   -Mode Time      : time the synthesis per word on the passages given in -Text (separated by |)
param([string] $Mode = 'Render', [string] $Text, [string] $Which = 'Perform', [string] $Out, [string] $Voice = 'Heart', [switch] $Script, [double] $Tempo = 0.95, [double] $BendScale = 0.6)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot; $work = "$PSScriptRoot/../build/perform"; $null = New-Item -ItemType Directory -Force $work
$powerml = Split-Path $PSScriptRoot; $assets = $env:POWERML_ASSETS; $psc = "$powerml/../PSC/PSC.ps1"

# The instrument's player. Every gesture is a span of sounds with an amount; gestures overlap and are resolved together into one
# contour, so no word is drawn on its own. Kinds: 0 stretch the sounds, 1 add a pause to a sound, 2 phrase line from Amount (top)
# to Shape (bottom) in semitones, 3 accent peaking on sound From inside the word ending at To, Amount semitones high and Shape wide,
# 4 boundary over the rhyme From..To ending Amount semitones away along Shape of its span, 5 loudness offset over From..To.
class Performance {
    [int[]] $Durations
    [float[]] $Pitch
    [float[]] $Energy
    [int[]] $Starts
    [int[]] $Lengths

    static [Performance] Play([string] $phones, [float[]] $length, [float[]] $loud, [float[]] $bend, [float[]] $voiced, [int] $lead, [int] $trail, [double] $hz, [int[]] $kind, [int[]] $from, [int[]] $to, [double[]] $amount, [double[]] $shape, [double] $range) {
        $p = $phones.Length; $g = $kind.Length; $me = [Performance]::new()
        # Timing: stretches and pauses act on the neutral lengths; rounding carries over so the total stays true.
        $want = [double[]]::new($p)
        for ($i = 0; $i -lt $p; $i++) { $want[$i] = $length[$i] }
        for ($k = 0; $k -lt $g; $k++) {
            if ($kind[$k] -eq 0) { for ($i = $from[$k]; $i -le $to[$k]; $i++) { $want[$i] = $want[$i] * (1.0 + $amount[$k]) } }
            if ($kind[$k] -eq 1) { $want[$from[$k]] = $want[$from[$k]] + $amount[$k] }
        }
        $d = [int[]]::new($p + 2); $d[0] = $lead; $d[$p + 1] = $trail; $carry = 0.0
        for ($i = 0; $i -lt $p; $i++) { $x = $want[$i] + $carry; $n = [int][Math]::Floor($x + 0.5); if ($n -lt 0) { $n = 0 }; $carry = $x - $n; $d[$i + 1] = $n }
        $start = [int[]]::new($p); $len = [int[]]::new($p); $t = 2 * $lead
        for ($i = 0; $i -lt $p; $i++) { $start[$i] = $t; $len[$i] = 2 * $d[$i + 1]; $t = $t + $len[$i] }
        $ticks = $t + 2 * $trail
        # Phrase lines blend into each other at their edges, so a reset glides rather than jumps.
        $line = [double[]]::new($ticks); $weight = [double[]]::new($ticks)
        for ($k = 0; $k -lt $g; $k++) {
            if ($kind[$k] -ne 2) { continue }
            $t0 = $start[$from[$k]]; $t1 = $start[$to[$k]] + $len[$to[$k]]; $span = [Math]::Max(1, $t1 - $t0); $edge = 6
            for ($u = [Math]::Max(0, $t0 - $edge); $u -lt [Math]::Min($ticks, $t1 + $edge); $u++) {
                $w = 1.0; if ($u -lt $t0) { $w = 0.5 + 0.5 * [Math]::Cos([Math]::PI * ($t0 - $u) / $edge) }; if ($u -ge $t1) { $w = 0.5 + 0.5 * [Math]::Cos([Math]::PI * ($u - $t1 + 1) / $edge) }
                $f = ($u - $t0) / $span; if ($f -lt 0) { $f = 0 }; if ($f -gt 1) { $f = 1 }
                $line[$u] = $line[$u] + $w * ($amount[$k] + ($shape[$k] - $amount[$k]) * $f); $weight[$u] = $weight[$u] + $w
            }
        }
        $semi = [double[]]::new($ticks); $lift = [double[]]::new($ticks)
        for ($u = 0; $u -lt $ticks; $u++) { if ($weight[$u] -gt 0) { $semi[$u] = $line[$u] / $weight[$u] } }
        # Accents: a peak late in the stressed vowel. An accent that sits close behind another gives way to it, and one inside a
        # falling boundary peaks earlier, so the fall carries it down instead of colliding with it.
        $centre = [double[]]::new($g); $wide = [double[]]::new($g); $high = [double[]]::new($g)
        for ($k = 0; $k -lt $g; $k++) {
            if ($kind[$k] -ne 3) { continue }
            $v = $from[$k]; $centre[$k] = $start[$v] + 0.6 * $len[$v]; $wide[$k] = $shape[$k] * (4.0 + 0.8 * $len[$v]); $high[$k] = $amount[$k]
            for ($b = 0; $b -lt $g; $b++) { if ($kind[$b] -eq 4 -and $amount[$b] -lt 0 -and $v -ge $from[$b] -and $v -le $to[$b]) { $centre[$k] = $start[$v] + 0.25 * $len[$v] } }
        }
        for ($k = 0; $k -lt $g; $k++) {
            if ($kind[$k] -ne 3) { continue }
            for ($j = 0; $j -lt $k; $j++) {
                if ($kind[$j] -ne 3) { continue }
                $gap = $centre[$k] - $centre[$j]; $s2 = $wide[$k] * $wide[$k] + $wide[$j] * $wide[$j]
                $high[$k] = $high[$k] * (1.0 - 0.5 * [Math]::Exp(-$gap * $gap / $s2))
            }
        }
        for ($k = 0; $k -lt $g; $k++) {
            if ($kind[$k] -ne 3) { continue }
            $lo = [int][Math]::Max(0, $centre[$k] - 3 * $wide[$k]); $hi = [int][Math]::Min($ticks - 1, $centre[$k] + 3 * $wide[$k])
            for ($u = $lo; $u -le $hi; $u++) { $z = ($u - $centre[$k]) / $wide[$k]; $e = $high[$k] * [Math]::Exp(-0.5 * $z * $z); $semi[$u] = $semi[$u] + $e; $lift[$u] = $lift[$u] + $e }
        }
        # Boundaries: a smooth turn over the last rhyme of a phrase, held into the silence after it.
        for ($k = 0; $k -lt $g; $k++) {
            if ($kind[$k] -ne 4) { continue }
            $t1 = $start[$to[$k]] + $len[$to[$k]]; $t0 = $start[$from[$k]] + (1.0 - $shape[$k]) * ($t1 - $start[$from[$k]]); $span = [Math]::Max(1.0, $t1 - $t0)
            for ($u = [int][Math]::Max(0, $t0); $u -lt [Math]::Min($ticks, $t1 + 8); $u++) { $f = ($u - $t0) / $span; if ($f -gt 1) { $f = 1 }; $semi[$u] = $semi[$u] + $amount[$k] * (0.5 - 0.5 * [Math]::Cos([Math]::PI * $f)) }
        }
        # Each sound bends pitch a little as the mouth moves through it, eased across its edges.
        for ($i = 0; $i -lt $p; $i++) { for ($u = $start[$i]; $u -lt $start[$i] + $len[$i]; $u++) { $semi[$u] = $semi[$u] + $bend[$i] * [Math]::Sin([Math]::PI * ($u - $start[$i] + 0.5) / $len[$i]) } }
        # The contour stays inside the voice's range however the gestures stack, and is only heard where the sound is voiced.
        $f0 = [float[]]::new($ticks); $loudness = [float[]]::new($ticks)
        for ($u = 0; $u -lt $ticks; $u++) { $s = $range * [Math]::Tanh($semi[$u] / $range); $f0[$u] = [float]($hz * [Math]::Pow(2.0, $s / 12.0)) }
        for ($u = 0; $u -lt $ticks; $u++) { $loudness[$u] = -9.5 }
        # Pitch stops only where the voice stops: at silences (sounds stock never voices). Switching it off inside words is heard
        # as a wrinkled tape, so voiceless sounds inside a word keep the line and the field step makes them voiceless.
        for ($i = 0; $i -lt $p; $i++) { for ($u = $start[$i]; $u -lt $start[$i] + $len[$i]; $u++) { $loudness[$u] = $loud[$i]; if ($voiced[$i] -lt 0.05) { $f0[$u] = 0 } } }
        for ($u = 0; $u -lt 2 * $lead; $u++) { $f0[$u] = 0 }; for ($u = $ticks - 2 * $trail; $u -lt $ticks; $u++) { $f0[$u] = 0 }
        for ($k = 0; $k -lt $g; $k++) { if ($kind[$k] -eq 5) { for ($u = $start[$from[$k]]; $u -lt $start[$to[$k]] + $len[$to[$k]]; $u++) { $loudness[$u] = [float]($loudness[$u] + $amount[$k]) } } }
        # Accents carry some loudness, and the phrase line carries a little: a falling line also fades.
        for ($u = 0; $u -lt $ticks; $u++) { if ($loudness[$u] -gt -5) { $loudness[$u] = [float]($loudness[$u] + 0.25 * $lift[$u] + 0.15 * $semi[$u]) } }
        # A silence is silent: no pitch where the loudness has gone.
        for ($u = 0; $u -lt $ticks; $u++) { if ($loudness[$u] -lt -6) { $f0[$u] = 0; $loudness[$u] = [float][Math]::Max($loudness[$u], -9.5) } }
        # Loudness moves smoothly between sounds, as a mouth does.
        $smooth = [float[]]::new($ticks)
        for ($u = 0; $u -lt $ticks; $u++) { $sum = 0.0; $n = 0.0; for ($j = -2; $j -le 2; $j++) { $x = $u + $j; if ($x -ge 0 -and $x -lt $ticks) { $w = 3.0 - [Math]::Abs($j); $sum = $sum + $w * $loudness[$x]; $n = $n + $w } }; $smooth[$u] = [float]($sum / $n) }
        $me.Durations = $d; $me.Pitch = $f0; $me.Energy = $smooth; $me.Starts = $start; $me.Lengths = $len
        return $me
    }
}

function Get-PerformanceType {
    $dll = Join-Path $here 'Performance.dll'
    if (!$Script -and (Test-Path $dll)) { return [Reflection.Assembly]::LoadFrom($dll).GetType('Performance', $true) }
    [Performance]
}

if ($Mode -ceq 'Compile') {
    $t = $null; $e = $null; $file = [Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$t, [ref]$e)
    $src = $file.Find({ param($n) $n -is [Management.Automation.Language.TypeDefinitionAst] -and $n.Name -ceq 'Performance' }, $true).Extent.Text
    $ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$t, [ref]$e); if ($e.Count) { throw $e[0] }
    & $psc -SourceAst $ast -ClassName Performance -DeclarationsOnly -OutputPath (Join-Path $here 'Performance.dll') -Deterministic
    "PSC commit $(git -C (Split-Path $psc) rev-parse --short HEAD)"; return
}

if ($Mode -ceq 'Evidence') {
    $rows = Import-Clixml (Join-Path $work 'refs-train.clixml')
    $lens = @{}; $louds = @{}; $voices = @{}; $bends = @{}; $leads = 0.0; $trails = 0.0; $hzs = [Collections.Generic.List[double]]::new()
    foreach ($r in $rows) {
        $dd = [int[]]$r.Stock.D; $ff = [float[]]$r.Stock.F0; $nn = [float[]]$r.Stock.N; $ph = $r.Phones; $leads += $dd[0]; $trails += $dd[-1]; $at = 2 * $dd[0]
        # How far each sound pulls pitch away from the line around it (±10 ticks), in semitones: the mouth's own small bends.
        $trend = [double[]]::new($ff.Length)
        for ($u = 0; $u -lt $ff.Length; $u++) { $sum = 0.0; $cnt = 0; for ($j = [Math]::Max(0, $u - 10); $j -le [Math]::Min($ff.Length - 1, $u + 10); $j++) { if ($ff[$j] -gt 40) { $sum += 12 * [Math]::Log($ff[$j] / 200.0, 2); $cnt++ } }; $trend[$u] = $cnt ? $sum / $cnt : 0 }
        for ($i = 0; $i -lt $ph.Length; $i++) {
            $c = [string]$ph[$i]; if (!$lens.ContainsKey($c)) { $lens[$c] = [Collections.Generic.List[double]]::new(); $louds[$c] = [Collections.Generic.List[double]]::new(); $voices[$c] = [Collections.Generic.List[double]]::new() }
            if (!$bends.ContainsKey($c)) { $bends[$c] = [Collections.Generic.List[double]]::new() }
            $lens[$c].Add($dd[$i + 1]); $k = 2 * $dd[$i + 1]
            for ($j = $at; $j -lt $at + $k; $j++) { $louds[$c].Add($nn[$j]); $voices[$c].Add([double]($ff[$j] -gt 40)); if ($ff[$j] -gt 40) { $hzs.Add($ff[$j]); $bends[$c].Add(12 * [Math]::Log($ff[$j] / 200.0, 2) - $trend[$j]) } }
            $at += $k
        }
    }
    $sorted = $hzs.ToArray(); [Array]::Sort($sorted)
    $sounds = [ordered]@{}
    foreach ($c in ($lens.Keys | Sort-Object)) {
        # Middle halves, not means: a sound's pauses and silences belong to the gestures, not to the sound itself.
        $l = $lens[$c].ToArray(); [Array]::Sort($l); $mid = $l[[int]($l.Length / 4)..[int](3 * ($l.Length - 1) / 4)]
        $q = $louds[$c].ToArray(); [Array]::Sort($q)
        $sounds[$c] = [ordered]@{ Count = $l.Length; Length = [Math]::Round(($mid | Measure-Object -Average).Average, 3); Loud = $q.Length ? [Math]::Round($q[[int]($q.Length / 2)], 3) : -9.5; Voiced = $voices[$c].Count ? [Math]::Round(($voices[$c] | Measure-Object -Average).Average, 3) : 0; Bend = $bends[$c].Count ? [Math]::Round(($bends[$c] | Measure-Object -Average).Average, 3) : 0 }
    }
    $evidence = [ordered]@{ From = 'stock Heart readings of refs-train.clixml'; Lead = [Math]::Round($leads / $rows.Count); Trail = [Math]::Round($trails / $rows.Count); Hz = $sorted[[int]($sorted.Length / 2)]; Low = $sorted[[int]($sorted.Length * 0.1)]; High = $sorted[[int]($sorted.Length * 0.9)]; Sounds = $sounds }
    $evidence | Export-Clixml -Depth 5 (Join-Path $here 'evidence.clixml')
    "lead $($evidence.Lead) trail $($evidence.Trail) hz $($evidence.Hz) ($($evidence.Low) to $($evidence.High)), $($sounds.Count) sounds"; return
}

# ---------------------------------------------------------------------------------------------------------------------------
# The relational field and the hand-set policies. For this first experiment the policies are a few readable rules; evolved
# NEAT policies take their place later and read the same field.
$functionWords = [Collections.Generic.HashSet[string]]::new([string[]]('a an the and or but nor so yet of to in on at by for with from up down out over into onto than as if then that this these those it its is was are were be been being am do does did have has had i you he she we they me him her us them my your his our their mine yours hers ours theirs who whom whose which what when where why how there here not no can could will would shall should may might must just very too also every each some any all both either neither one'.Split(' ')), [StringComparer]::OrdinalIgnoreCase)
$contrastWords = [Collections.Generic.HashSet[string]]::new([string[]]('not never no nothing nobody none only even still'.Split(' ')), [StringComparer]::OrdinalIgnoreCase)
$vowels = 'AIOWYaeiouæɑɐɒɔəɚɛɜɪʊʌᵻ'

function Read-Field([string] $spoken, [string] $phones) {
    # Words of the text and words of the phones, in order. Marks are their own tokens in the phones.
    $said = [regex]::Matches($spoken, "[A-Za-z0-9']+") | ForEach-Object Value
    $tokens = [Collections.Generic.List[object]]::new(); $at = 0
    foreach ($piece in $phones.Split(' ')) {
        if ($piece.Length) { $tokens.Add([pscustomobject]@{ From = $at; To = $at + $piece.Length - 1; Phones = $piece; Mark = ($piece.Length -eq 1 -and '.,?!;:'.Contains($piece)) }) }
        $at += $piece.Length + 1
    }
    $words = @($tokens | Where-Object { !$_.Mark }); if ($words.Count -ne $said.Count) { throw "Words do not line up: $($words.Count) sounded, $($said.Count) written" }
    $seen = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase); $w = 0; $sentence = 0; $phrase = 0
    foreach ($t in $tokens) {
        if ($t.Mark) { $t | Add-Member Sentence $sentence; if ('.?!'.Contains($t.Phones)) { $sentence++ }; $phrase++; continue }
        $word = $said[$w]; $w++
        $stress = $t.Phones.IndexOf([char]0x2C8); $vowel = -1
        for ($i = [Math]::Max(0, $stress); $i -lt $t.Phones.Length; $i++) { if ($vowels.IndexOf($t.Phones[$i]) -ge 0) { $vowel = $t.From + $i; break } }
        if ($vowel -lt 0) { for ($i = 0; $i -lt $t.Phones.Length; $i++) { if ($vowels.IndexOf($t.Phones[$i]) -ge 0) { $vowel = $t.From + $i; break } } }
        # The field keeps what the whole passage has said: a word heard before is given, not new, however far back it was.
        $before = 0; $null = $seen.TryGetValue($word, [ref]$before); $seen[$word] = $before + 1
        $t | Add-Member Word $word; $t | Add-Member Vowel $vowel; $t | Add-Member Stressed ($stress -ge 0); $t | Add-Member Content (!$functionWords.Contains($word) -or $contrastWords.Contains($word)); $t | Add-Member Given ($before -gt 0); $t | Add-Member Contrast $contrastWords.Contains($word); $t | Add-Member Sentence $sentence; $t | Add-Member Phrase $phrase
    }
    # Phrases end at marks; a sentence of one word that follows a longer setup is a payoff the field has been carrying.
    $phrases = [Collections.Generic.List[object]]::new(); $cur = [Collections.Generic.List[object]]::new()
    foreach ($t in $tokens) { if ($t.Mark) { if ($cur.Count) { $phrases.Add([pscustomobject]@{ Words = $cur.ToArray(); End = $t }) }; $cur = [Collections.Generic.List[object]]::new() } else { $cur.Add($t) } }
    if ($cur.Count) { $phrases.Add([pscustomobject]@{ Words = $cur.ToArray(); End = $null }) }
    $sentences = $tokens | Where-Object { !$_.Mark } | Group-Object Sentence
    foreach ($p in $phrases) {
        $s = $p.Words[0].Sentence; $inSentence = @($tokens | Where-Object { !$_.Mark -and $_.Sentence -eq $s }).Count
        $p | Add-Member Payoff ($inSentence -le 2 -and $s -ge 2 -and $p.Words.Count -le 2)
        $p | Add-Member Final ($null -eq $p.End -or '.?!'.Contains($p.End.Phones))
        $p | Add-Member FirstInSentence (($tokens.IndexOf($p.Words[0]) -eq 0) -or ($tokens[$tokens.IndexOf($p.Words[0]) - 1].Mark -and '.?!'.Contains($tokens[$tokens.IndexOf($p.Words[0]) - 1].Phones)))
    }
    for ($i = 0; $i -lt $phrases.Count - 1; $i++) { $phrases[$i] | Add-Member SetsUp $phrases[$i + 1].Payoff }; $phrases[-1] | Add-Member SetsUp $false
    [pscustomobject]@{ Tokens = $tokens; Phrases = $phrases; Sentences = @($sentences).Count }
}

function Get-Gestures($field) {
    $list = [Collections.Generic.List[object]]::new(); $add = { param($k, $f, $t, $a, $s) $list.Add([pscustomobject]@{ Kind = $k; From = $f; To = $t; Amount = $a; Shape = $s }) }
    # Downstep runs across the whole sentence, not phrase by phrase, so a sentence keeps one arc through its commas.
    $step = 0; $lastSentence = -1
    foreach ($p in $field.Phrases) {
        $first = $p.Words[0]; $last = $p.Words[-1]; $s = $first.Sentence
        if ($s -ne $lastSentence) { $step = 0; $lastSentence = $s }
        # Cadence: each sentence starts a little lower than the one before; a phrase inside a sentence starts where the arc has got to.
        $top = $p.FirstInSentence ? (3.0 - 0.3 * [Math]::Min($s, 4)) : (1.8 - 0.4 * $step); $bottom = $p.Final ? -3.0 : (0.3 - 0.4 * $step)
        if ($p.Payoff) { $top = 3.5; $bottom = -3.0 }
        & $add 2 $first.From $last.To $top $bottom
        # Emphasis: in each phrase the first new content word opens the arc and the last one is the nucleus; words between them are
        # lighter, so accents are not evenly spaced bumps. Contrast words carry more, given words little, and each accent in the
        # sentence sits a little lower than the one before.
        $content = @($p.Words | Where-Object { $_.Content -and $_.Vowel -ge 0 })
        for ($c = 0; $c -lt $content.Count; $c++) {
            $w = $content[$c]; $edge = $c -eq 0 -or $c -eq $content.Count - 1
            $height = 5.5 * [Math]::Pow(0.82, $step) * ($edge ? 1.0 : 0.35)
            if ($w.Contrast) { $height += 1.5 }; if ($w.Given -and !$w.Contrast) { $height *= 0.45 }; if ($p.Payoff) { $height = 5.0 }
            & $add 3 $w.Vowel $w.To $height ($p.Payoff ? 1.3 : ($edge ? 0.8 : 0.6))
            & $add 0 $w.Vowel $w.Vowel (0.12 * $height / 3.0) 0
            if ($height -gt 2.5) { & $add 5 $w.From $w.To 0.4 0 }
            if ($edge) { $step++ }
        }
        # Boundary and the lengthening of the phrase's last rhyme.
        $rhyme = $last.Vowel -ge 0 ? $last.Vowel : $last.From
        $mark = $p.End ? $p.End.Phones : '.'
        $turn = switch ($mark) { ',' { 1.5 } '?' { $first.Word -match '^(who|what|when|where|why|how|which)$' ? -3.0 : 5.0 } default { -4.0 } }
        if ($p.SetsUp) { $turn = -2.0 }
        & $add 4 $rhyme $last.To $turn 0.7
        & $add 0 $rhyme $last.To ($p.Final ? 0.35 : 0.2) 0
        # Anticipation: before a payoff the voice holds back, with a longer silence.
        # Silences between phrases: a breath's worth after a sentence, a short one after a comma, longer still before a payoff.
        if ($p.End) { & $add 1 $p.End.From $p.End.From ($p.SetsUp ? 26 : ($p.Final ? 14 : 4)) 0; & $add 5 $p.End.From $p.End.From -14 0 }
        if ($p.Payoff) { & $add 0 $first.From $last.To 0.25 0; & $add 5 $first.From $last.To 0.3 0 }
    }
    if ($field.Phrases.Count) { $l = $field.Phrases[-1].Words[-1]; & $add 5 $l.From $l.To -0.4 0 }
    $list
}

function Invoke-Performance([string] $phones, $evidence, $gestures, $type) {
    $p = $phones.Length; $length = [float[]]::new($p); $loud = [float[]]::new($p); $bend = [float[]]::new($p); $voiced = [float[]]::new($p)
    for ($i = 0; $i -lt $p; $i++) {
        $e = $evidence.Sounds.([string]$phones[$i]); if (!$e) { $length[$i] = 2; $loud[$i] = 4; $voiced[$i] = 1.0; continue }
        $length[$i] = $Tempo * $e.Length; $loud[$i] = $e.Loud; $bend[$i] = $BendScale * $e.Bend; $voiced[$i] = $e.Voiced
    }
    $type::Play($phones, $length, $loud, $bend, $voiced, [int]$evidence.Lead, [int]$evidence.Trail, [double]$evidence.Hz, [int[]]$gestures.Kind, [int[]]$gestures.From, [int[]]$gestures.To, [double[]]$gestures.Amount, [double[]]$gestures.Shape, 8.0)
}

# The parts of Kokoro this needs, and nothing else: its pronunciation, the field step, the generator and the voice rows.
function Open-Instrument {
    . "$powerml/PowerML.ps1"
    $sys = Open-Kokoro "$powerml/PowerML.ps1" $assets 'Preferred'
    [pscustomobject]@{ System = $sys; Front = (Open-KokoroPronunciation $sys 'Objects'); Decoder = (Open-KokoroDecoder $sys 'Streaming'); Generator = (Open-KokoroGenerator $sys); Styles = (Open-KokoroVoice $sys $Voice) }
}

function Get-Phones($instrument, [string] $words) { $read = $instrument.Front.Pronounce.Invoke($words); if (!$read.Complete) { throw 'Pronunciation incomplete' }; [string]$read.KokoroPhones }

function Write-Speech($instrument, [string] $phones, [int[]] $d, [float[]] $f0, [float[]] $n, [string] $file) {
    if (Test-Path $file) { Remove-Item $file }
    $tokens = [int[]]::new($phones.Length + 2); for ($i = 0; $i -lt $phones.Length; $i++) { $tokens[$i + 1] = $instrument.Front.Vocab[[string]$phones[$i]] }
    $style = [float[]]::new(128); [Array]::Copy($instrument.Styles, 128 * 120, $style, 0, 128)
    $fieldOut = Invoke-StudentSmallDecoder $instrument.Decoder $tokens $d $f0 $n
    $audio = & $instrument.Generator { param($f, $s, $p) $profile.Clear(); $draw = New-OfflineDraws (300 * $p.Length); [float[]] $pcm = Invoke-OfflineGenerator $f $s $p $draw.Uniform $draw.Harmonic $draw.Extra; , $pcm } $fieldOut $style $f0
    & $instrument.Generator { param($p, $a) Write-OfflineWave $p $a } $file $audio
}

if ($Mode -ceq 'Render') {
    $instrument = Open-Instrument; $phones = Get-Phones $instrument $Text
    if ($Which -ceq 'Perform') {
        $evidence = Import-Clixml (Join-Path $here 'evidence.clixml')
        $field = Read-Field $Text $phones; $gestures = Get-Gestures $field
        $made = Invoke-Performance $phones $evidence $gestures (Get-PerformanceType)
        Write-Speech $instrument $phones $made.Durations $made.Pitch $made.Energy $Out
        [ordered]@{ Text = $Text; Phones = $phones; D = $made.Durations; F0 = $made.Pitch; N = $made.Energy; Gestures = $gestures } | Export-Clixml -Depth 4 ([IO.Path]::ChangeExtension($Out, '.clixml'))
    }
    elseif ($Which -ceq 'Stock') {
        $stock = New-Module -ScriptBlock { . $powerml/tools/Invoke-KokoroPrecomputedDecoder.ps1 -Mode Library -InputRepository $assets/stock-kokoro -OutputDirectory $powerml/build/stock -Threads 4 -Seed 17 -CompiledAssembly $powerml/build/stock/0EB24EA7DA2DC521229240DD7EE5930DE5489F3C47AA84A236E13D57B2B77FA9/Kokoro.OfflineRender.dll; Set-StrictMode -Off }
        $s = & $stock { param($p) Invoke-OfflineSpeech -Phonemes $p -Voice af_heart } $phones
        if (Test-Path $Out) { Remove-Item $Out }
        & $instrument.Generator { param($p, $a) Write-OfflineWave $p $a } $Out ([float[]]$s.Pcm)
        $r = & $stock { param($p) Invoke-OfflineSpeech -Phonemes $p -Voice af_heart -SkipDecoder } $phones
        [ordered]@{ Text = $Text; Phones = $phones; D = [int[]]$r.Durations; F0 = [float[]]$r.F0; N = [float[]]$r.N } | Export-Clixml -Depth 4 ([IO.Path]::ChangeExtension($Out, '.clixml'))
    }
    else {
        # Today's front end, run whole as a black box for comparison only.
        $o = Invoke-KokoroStages $instrument.System $Text @{} $null $false $null @{ Bare = $true }
        Write-Speech $instrument $o.Phones ([int[]]$o.Durations) ([float[]]$o.F0) ([float[]]$o.N) $Out
        [ordered]@{ Text = $Text; Phones = $o.Phones; D = [int[]]$o.Durations; F0 = [float[]]$o.F0; N = [float[]]$o.N } | Export-Clixml -Depth 4 ([IO.Path]::ChangeExtension($Out, '.clixml'))
    }
    "wrote $Out"; return
}

if ($Mode -ceq 'Time') {
    . "$powerml/PowerML.ps1"; $sys = Open-Kokoro "$powerml/PowerML.ps1" $assets 'Preferred'; $front = Open-KokoroPronunciation $sys 'Objects'
    $evidence = Import-Clixml (Join-Path $here 'evidence.clixml'); $type = Get-PerformanceType
    foreach ($passage in $Text.Split('|')) {
        $phones = [string]$front.Pronounce.Invoke($passage).KokoroPhones; $field = Read-Field $passage $phones; $gestures = @(Get-Gestures $field)
        $words = @($field.Tokens | Where-Object { !$_.Mark }).Count
        $p = $phones.Length; $length = [float[]]::new($p); $loud = [float[]]::new($p); $bend = [float[]]::new($p); $voiced = [float[]]::new($p)
        for ($i = 0; $i -lt $p; $i++) { $e = $evidence.Sounds.([string]$phones[$i]); $length[$i] = $e.Length; $loud[$i] = $e.Loud; $bend[$i] = $e.Bend; $voiced[$i] = $e.Voiced }
        $k = [int[]]$gestures.Kind; $f = [int[]]$gestures.From; $t = [int[]]$gestures.To; $a = [double[]]$gestures.Amount; $s = [double[]]$gestures.Shape
        for ($w = 0; $w -lt 20; $w++) { $null = $type::Play($phones, $length, $loud, $bend, $voiced, 6, 1, 200.0, $k, $f, $t, $a, $s, 8.0) }
        $runs = 500; $clock = [Diagnostics.Stopwatch]::StartNew()
        for ($r = 0; $r -lt $runs; $r++) { $null = $type::Play($phones, $length, $loud, $bend, $voiced, 6, 1, 200.0, $k, $f, $t, $a, $s, 8.0) }
        $synth = $clock.Elapsed.TotalMilliseconds / $runs
        $clock.Restart(); for ($r = 0; $r -lt 20; $r++) { $null = Get-Gestures (Read-Field $passage $phones) }; $rules = $clock.Elapsed.TotalMilliseconds / 20
        '{0} words, {1} gestures: synthesis {2:n4} ms per word ({3}); field and rules as script {4:n3} ms per word' -f $words, $gestures.Count, ($synth / $words), ($type.Assembly.Location ? 'compiled' : 'script'), ($rules / $words)
    }
}
