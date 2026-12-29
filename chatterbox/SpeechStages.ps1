#requires -Version 7.7
# Chatterbox Turbo's two stages before the vocoder, on a PC's processor: text to speech tokens (ChatterboxTokens) and speech tokens
# to the mel (ChatterboxMel). Compiled by PSC, on top of Kernels.ps1. Written from the shapes and the order of steps of Chatterbox's
# own code (MIT); none of its text is here.
#
# Every tensor is rows (positions or frames) by channels. Threads run the same steps side by side, each on its own share, and wait
# for each other between steps.

# Text to speech tokens: a GPT-2 of 24 layers, 1,024 channels and 16 heads. It reads the voice, the voice's own tokens, the
# text and a start, and then says one token of speech after another, 25 a second.
#
# Each token would need all 1.2 GB of weights read from memory, and that is nearly all its time. So the same model with its weights
# in 8 bits first drafts up to $Ahead tokens, one at a time, and then the full weights read all drafts at once: they are read from
# memory once for all of them, and every token that is said is the one that the full weights choose. A draft only saves time: the
# numbers for a row are the same to the last bit whether it is read alone or with others. What was read of the voice is kept for the next text.
class ChatterboxTokens {
    [int] $Threads
    [ChatterboxGate] $Gate
    [ChatterboxMatrix[]] $Query      # queries, keys and values in one
    [ChatterboxMatrix[]] $Join
    [ChatterboxMatrix[]] $Widen
    [ChatterboxMatrix[]] $Narrow
    [ChatterboxDraft[]] $QueryDraft  # the same in 8 bits
    [ChatterboxDraft[]] $JoinDraft
    [ChatterboxDraft[]] $WidenDraft
    [ChatterboxDraft[]] $NarrowDraft
    [ChatterboxDraft] $HeadDraft
    [float[][]] $NormOne
    [float[][]] $NormTwo
    [float[]] $NormEnd
    [ChatterboxMatrix] $Voice
    [ChatterboxMatrix] $Head
    [float[]] $SpeechTable
    [float[]] $Places
    [int] $Ahead             # how many tokens to draft at once; 0 for none

    # What to say, and how to choose.
    [float[]] $Speaker
    [int[]] $Prompt
    [int[]] $Text
    [float[]] $TextRows              # the text's rows of its table, 1,024 numbers each
    [int] $Seed
    [int] $Limit             # tokens at most
    [int[]] $Forced          # say these instead of choosing: for checks
    [float] $Temperature
    [int] $Top
    [double] $Mass
    [float] $Penalty

    # What came of it.
    [int[]] $Said
    [int] $Count             # tokens said, without the stop
    [bool] $Stopped          # it came to the stop itself
    [int] $Rounds            # how often the full weights were read
    [float[]] $AllLogits     # with Forced: every step's
    [float[]] $AllChances
    [float[]] $Hidden        # with Forced: the last layer's rows of what was read first

    [int] $Room                      # rows that the keys and values have room for, in whole 64s
    [float[]] $Zero
    [int] $Past
    [int] $Rows
    [bool] $Done
    [int] $Drafted
    [bool] $Drafting
    [float[]] $X
    [float[]] $Normed
    [float[]] $Wide3
    [float[]] $Mixed
    [float[]] $Wide4
    [float[]] $Added
    [float[]] $Logits
    [float[]] $Chances
    [float[][]] $Keys                # head by head
    [float[][]] $Values
    [float[]] $KeptSpeaker           # whose voice the first rows are
    [int[]] $KeptPrompt

    [bool] Same() {
        if ($null -eq $this.KeptPrompt -or $this.KeptPrompt.Length -ne $this.Prompt.Length) { return $false }
        for ([int] $i = 0; $i -lt $this.Prompt.Length; $i++) { if ($this.Prompt[$i] -ne $this.KeptPrompt[$i]) { return $false } }
        for ([int] $i = 0; $i -lt 256; $i++) { if ($this.Speaker[$i] -ne $this.KeptSpeaker[$i]) { return $false } }
        return $true
    }

    [void] Ready() {
        [int] $first = $this.Prompt.Length + $this.Text.Length + 2
        [int] $more = $this.Limit
        if ($null -ne $this.Forced) { $more = $this.Forced.Length + 1 }
        [int] $need = ($first + $more + $this.Ahead + 63) -band -64
        if ($first + $more + $this.Ahead -gt ($this.Places.Length -shr 10)) { throw [ArgumentException]::new('More positions than the model has.') }
        # The voice's rows stay from the last text, unless this one needs more room or another voice.
        [int] $kept = 0
        if ($need -gt $this.Room) {
            $this.Room = $need; $this.Zero = [float[]]::new($need)
            $this.Keys = [float[][]]::new($this.Query.Length); $this.Values = [float[][]]::new($this.Query.Length)
            for ([int] $l = 0; $l -lt $this.Query.Length; $l++) { $this.Keys[$l] = [float[]]::new(1024 * $need); $this.Values[$l] = [float[]]::new(1024 * $need) }
        } elseif ($null -eq $this.Forced -and $this.Same()) { $kept = 1 + $this.Prompt.Length }
        $this.KeptPrompt = [int[]]$this.Prompt.Clone(); $this.KeptSpeaker = [float[]]$this.Speaker.Clone()
        [int] $new = $first - $kept
        [int] $most = [Math]::Max($new, $this.Ahead + 1)
        $this.Said = [int[]]::new($more + $this.Ahead + 1); $this.Count = 0; $this.Stopped = $false; $this.Done = $false; $this.Rounds = 0; $this.Past = $kept; $this.Rows = $new
        $this.Hidden = $null
        $this.X = [float[]]::new(1024 * $most); $this.Normed = [float[]]::new(1024 * $most); $this.Wide3 = [float[]]::new(3072 * $most)
        $this.Mixed = [float[]]::new(1024 * $most); $this.Wide4 = [float[]]::new(4096 * $most); $this.Added = [float[]]::new(1024 * $most)
        $this.Logits = [float[]]::new($this.HeadDraft.Wide * ($this.Ahead + 1)); $this.Chances = [float[]]::new($this.Head.Outputs)
        if ($null -ne $this.Forced) { $this.AllLogits = [float[]]::new($more * $this.Head.Outputs); $this.AllChances = [float[]]::new($more * $this.Head.Outputs) }
        # The voice, its tokens, the text, the start.
        [int] $at = 0
        if ($kept -eq 0) {
            [ChatterboxMath]::Times($this.Speaker, 0, 256, 1, $this.Voice, $this.X, 0, 0, 32)
            $at = 1
            foreach ($t in $this.Prompt) { [Array]::Copy($this.SpeechTable, 1024 * $t, $this.X, 1024 * $at, 1024); $at++ }
        }
        [Array]::Copy($this.TextRows, 0, $this.X, 1024 * $at, 1024 * $this.Text.Length)
        $at += $this.Text.Length
        [Array]::Copy($this.SpeechTable, 1024 * 6561, $this.X, 1024 * $at, 1024)
        [ChatterboxMath]::Add($this.Places, 1024 * $kept, $this.X, 0, 1024 * $new)
        $this.Gate = [ChatterboxGate]::Create($this.Threads)
    }

    [int] Low([int] $me, [int] $count) { return [int][Math]::Floor([double]$count * $me / $this.Threads) }

    # A matrix over the rows, or its draft over the only one. The threads share its panels, so each weight is read once.
    [void] Apply([int] $me, [ChatterboxMatrix] $m, [ChatterboxDraft] $d, [float[]] $from, [int] $step, [float[]] $to, [int] $then, [int[]] $half) {
        [int] $first = 2 * $this.Low($me, $d.Wide -shr 6)
        [int] $last = [Math]::Min(2 * $this.Low($me + 1, $d.Wide -shr 6), $m.Wide -shr 5)
        if ($this.Drafting) { [ChatterboxMath]::Guess($from, $d, $to, $first -shr 1, ($last + 1) -shr 1, $half) }
        else { [ChatterboxMath]::Times($from, 0, $step, $this.Rows, $m, $to, 0, $first, $last) }
        for ([int] $r = 0; $r -lt $this.Rows; $r++) {
            [int] $place = $r * $m.Wide + 32 * $first
            if ($then -eq 1) { [ChatterboxMath]::GeluTanh($to, $place, 32 * ($last - $first)) }
            if ($then -eq 2) { [ChatterboxMath]::Add($to, $place, $this.X, $place, 32 * ($last - $first)) }
        }
        $this.Gate.Wait($me)
    }

    [void] Level([int] $me, [float[]] $numbers) {
        [int] $low = $this.Low($me, $this.Rows)
        [ChatterboxMath]::Norm($this.X, 1024 * $low, $this.Low($me + 1, $this.Rows) - $low, 1024, $numbers, [double]0.00001, $this.Normed, 1024 * $low)
        $this.Gate.Wait($me)
    }

    # The new rows' keys and values join those of all rows before, head by head: keys in panels of 32 rows, values in two panels, so that
    # attention is two products of matrices. A row sees itself and what came before.
    [void] Attend([int] $me, [int] $layer, [float[]] $scores) {
        [float[]] $k = $this.Keys[$layer]
        [float[]] $v = $this.Values[$layer]
        for ([int] $h = $this.Low($me, 16); $h -lt $this.Low($me + 1, 16); $h++) {
            [int] $base = 64 * $this.Room * $h
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [int] $place = $this.Past + $r
                [int] $from = 3072 * $r + 1024 + 64 * $h
                [int] $to = $base + 64 * ($place -band -32) + ($place -band 31)
                for ([int] $i = 0; $i -lt 64; $i++) { $k[$to] = $this.Wide3[$from + $i]; $to += 32 }
                [Array]::Copy($this.Wide3, $from + 1024, $v, $base + 32 * $place, 32)
                [Array]::Copy($this.Wide3, $from + 1056, $v, $base + 32 * ($this.Room + $place), 32)
            }
            for ([int] $r = 0; $r -lt $this.Rows; $r += 6) {
                [int] $six = [Math]::Min(6, $this.Rows - $r)
                [int] $most = $this.Past + $r + $six
                [ChatterboxMath]::Panels($this.Wide3, 3072 * $r + 64 * $h, 3072, $six, $k, $base, 64, $this.Zero, $scores, 0, $this.Room, ($most + 63) -band -64)
                for ([int] $n = 0; $n -lt $six; $n++) {
                    [int] $seen = $this.Past + $r + $n + 1
                    [ChatterboxMath]::Softmax($scores, $this.Room * $n, $seen, [float]0.125)
                    [Array]::Clear($scores, $this.Room * $n + $seen, $most - $seen)
                }
                [ChatterboxMath]::Hear($scores, $this.Room, $six, $v, $base, 32 * $this.Room, $most, $this.Zero, $this.Mixed, 1024 * $r + 64 * $h, 1024)
            }
        }
        $this.Gate.Wait($me)
    }

    # All layers over the rows in $this.X, to logits: for the last row only, or for every row.
    [void] Read([int] $me, [float[]] $scores, [bool] $every, [int[]] $half) {
        for ([int] $l = 0; $l -lt $this.Query.Length; $l++) {
            $this.Level($me, $this.NormOne[$l])
            $this.Apply($me, $this.Query[$l], $this.QueryDraft[$l], $this.Normed, 1024, $this.Wide3, 0, $half)
            $this.Attend($me, $l, $scores)
            $this.Apply($me, $this.Join[$l], $this.JoinDraft[$l], $this.Mixed, 1024, $this.Added, 2, $half)
            $this.Level($me, $this.NormTwo[$l])
            $this.Apply($me, $this.Widen[$l], $this.WidenDraft[$l], $this.Normed, 1024, $this.Wide4, 1, $half)
            $this.Apply($me, $this.Narrow[$l], $this.NarrowDraft[$l], $this.Wide4, 4096, $this.Added, 2, $half)
        }
        $this.Level($me, $this.NormEnd)
        if ($me -eq 0 -and !$every) {
            if ($null -ne $this.Forced) { $this.Hidden = [float[]]$this.Normed.Clone() }
            [Array]::Copy($this.Normed, 1024 * ($this.Rows - 1), $this.Normed, 0, 1024)
            $this.Past += $this.Rows
            $this.Rows = 1
        }
        $this.Gate.Wait($me)
        $this.Apply($me, $this.Head, $this.HeadDraft, $this.Normed, 1024, $this.Logits, 0, $half)
    }

    # One thread, by its number.
    [void] Enter([object] $me) { try { $this.Run([int]$me) } finally { $this.Gate.Leave([int]$me) } }

    # One thread's way through. $this.Past is how many rows are read for good; the last token said is always still to be read.
    [void] Run([int] $me) {
        [float[]] $scores = [float[]]::new(6 * $this.Room)
        [int[]] $half = [int[]]::new(2048)
        $this.Read($me, $scores, $false, $half)
        if ($me -eq 0) { $this.Take($this.Choose(0, 0)) }
        $this.Gate.Wait($me)
        while (!$this.Done) {
            if ($me -eq 0) { $this.Rounds++; $this.Drafted = 0; $this.Drafting = $null -eq $this.Forced -and $this.Ahead -gt 0; $this.Rows = 1; $this.Row(0) }
            $this.Gate.Wait($me)
            while ($this.Drafting) {
                $this.Read($me, $scores, $true, $half)
                if ($me -eq 0) {
                    [int] $token = $this.Choose(0, $this.Drafted)
                    if ($token -ne 6562) { $this.Said[$this.Count + $this.Drafted] = $token; $this.Drafted++ }
                    if ($token -eq 6562 -or $this.Drafted -eq $this.Ahead) { $this.Drafting = $false; $this.Past -= $this.Drafted - 1; if ($token -eq 6562) { $this.Past-- } }
                    else { $this.Past++; $this.Row(0) }
                }
                $this.Gate.Wait($me)
            }
            if ($me -eq 0) {
                if ($null -ne $this.Forced) { $this.Drafted = [Math]::Min($this.Ahead, $this.Forced.Length - $this.Count); [Array]::Copy($this.Forced, $this.Count, $this.Said, $this.Count, $this.Drafted) }
                $this.Rows = 1 + $this.Drafted
                for ([int] $r = 0; $r -lt $this.Rows; $r++) { $this.Row($r) }
            }
            $this.Gate.Wait($me)
            $this.Read($me, $scores, $true, $half)
            if ($me -eq 0) {
                [int] $read = 0
                while ($read -lt $this.Rows) {
                    [int] $guess = -1
                    if ($read -lt $this.Drafted) { $guess = $this.Said[$this.Count] }
                    [int] $token = $this.Choose($read, 0)
                    $read++
                    $this.Take($token)
                    if ($this.Done -or $token -ne $guess) { break }
                }
                $this.Past += $read
            }
            $this.Gate.Wait($me)
        }
    }

    # Row $r of what is to be read: the token before the $r-th draft, in its place. While drafting, the last draft.
    [void] Row([int] $r) {
        [int] $token = $this.Said[$this.Count - 1 + $r]
        if ($this.Drafting) { $token = $this.Said[$this.Count - 1 + $this.Drafted] }
        [Array]::Copy($this.SpeechTable, 1024 * $token, $this.X, 1024 * $r, 1024)
        [ChatterboxMath]::Add($this.Places, 1024 * ($this.Past + $r), $this.X, 1024 * $r, 1024)
    }

    # Say a token, or stop.
    [void] Take([int] $token) {
        if ($token -eq 6562) { $this.Stopped = $true; $this.Done = $true; return }
        $this.Said[$this.Count] = $token
        $this.Count++
        [int] $end = $this.Limit
        if ($null -ne $this.Forced) { $end = $this.Forced.Length + 1 }
        if ($this.Count -ge $end) { $this.Done = $true }
    }

    # Chances from a row of logits after $said tokens: over the temperature, the likeliest Top, of those the likeliest that make up
    # Mass, and what was said before made less likely.
    [void] Weigh([int] $row, [int] $spoken) {
        [int] $n = $this.Head.Outputs
        [int] $base = $row * $this.Head.Wide
        [Array]::Clear($this.Chances, 0, $n)
        # Sorting is the slow part: first leave out what is surely below the Top, by counting in 1,024 steps between the least and the greatest.
        [float] $low = [float]::PositiveInfinity
        [float] $high = [float]::NegativeInfinity
        for ([int] $i = $base; $i -lt $base + $n; $i++) { $low = [MathF]::Min($low, $this.Logits[$i]); $high = [MathF]::Max($high, $this.Logits[$i]) }
        [float] $by = [float]([float]1023 / [MathF]::Max([float]1e-9, [float]($high - $low)))
        [int[]] $many = [int[]]::new(1025)
        for ([int] $i = $base; $i -lt $base + $n; $i++) { $many[[int][MathF]::Floor([float](($high - $this.Logits[$i]) * $by))]++ }
        [int] $cut = 0
        [int] $sure = 0
        while ($cut -lt 1024 -and $sure -lt $this.Top) { $sure += $many[$cut]; $cut++ }
        [float[]] $sorted = [float[]]::new($n)
        [int[]] $order = [int[]]::new($n)
        [int] $some = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            if ([int][MathF]::Floor([float](($high - $this.Logits[$base + $i]) * $by)) -le $cut) { $sorted[$some] = [float](-($this.Logits[$base + $i] / $this.Temperature)); $order[$some] = $i; $some++ }
        }
        [Array]::Sort($sorted, $order, 0, $some)
        [int] $kept = [Math]::Min($this.Top, $some)
        while ($kept -lt $some -and $sorted[$kept] -eq $sorted[$kept - 1]) { $kept++ }
        [double] $sum = 0
        for ([int] $i = 0; $i -lt $kept; $i++) { $sum += [Math]::Exp([double]$sorted[0] - [double]$sorted[$i]) }
        [double] $below = 0
        [int] $last = $kept
        while ($last -gt 1) {
            $below += [Math]::Exp([double]$sorted[0] - [double]$sorted[$last - 1]) / $sum
            if ($below -gt [double]1 - $this.Mass) { break }
            $last--
        }
        [bool[]] $before = [bool[]]::new($n)
        if ($spoken -eq 0) { $before[6561] = $true }
        for ([int] $i = 0; $i -lt $spoken; $i++) { $before[$this.Said[$i]] = $true }
        [double] $most = [double]::NegativeInfinity
        for ([int] $i = 0; $i -lt $last; $i++) {
            [float] $v = [float](-$sorted[$i])
            if ($before[$order[$i]]) { if ($v -lt [float]0) { $v = [float]($v * $this.Penalty) } else { $v = [float]($v / $this.Penalty) } }
            $sorted[$i] = $v
            $most = [Math]::Max($most, [double]$v)
        }
        $sum = 0
        for ([int] $i = 0; $i -lt $last; $i++) { $sum += [Math]::Exp([double]$sorted[$i] - $most) }
        for ([int] $i = 0; $i -lt $last; $i++) { $this.Chances[$order[$i]] = [float]([Math]::Exp([double]$sorted[$i] - $most) / $sum) }
    }

    # A number above 0 and up to 1 for a seed, a place in the speech and a token: always the same one.
    static [double] Draw([int] $seed, [int] $place, [int] $token) {
        [long] $z = (([long]$seed -band [long]4294967295) * [long]73856093 + [long]$place * [long]19349663) -band [long]4294967295
        $z = (($z -bxor ($z -shr 16)) * [long]73244475) -band [long]4294967295
        $z = ($z + [long]$token * [long]83492791) -band [long]4294967295
        for ([int] $turn = 0; $turn -lt 3; $turn++) { $z = (($z -bxor ($z -shr 16)) * [long]73244475) -band [long]4294967295 }
        $z = $z -bxor ($z -shr 16)
        return ([double]$z + [double]1) / [double]4294967296
    }

    # The token after $spoken more than are said. Each token that has a chance waits a time that its draw and its chance give, and the first
    # to come is said: that chooses each as often as its chance, and a draft whose chances are nearly the same nearly always chooses the same.
    [int] Choose([int] $row, [int] $drafts) {
        [int] $n = $this.Head.Outputs
        [int] $spoken = $this.Count + $drafts
        $this.Weigh($row, $spoken)
        if ($null -ne $this.Forced) {
            [int] $base = $row * $this.Head.Wide
            [Array]::Copy($this.Logits, $base, $this.AllLogits, $n * $spoken, $n)
            [Array]::Copy($this.Chances, 0, $this.AllChances, $n * $spoken, $n)
            if ($spoken -lt $this.Forced.Length) { return $this.Forced[$spoken] }
            return 6562
        }
        [int] $token = 6562
        [double] $soonest = [double]::PositiveInfinity
        for ([int] $i = 0; $i -lt $n; $i++) {
            if ($this.Chances[$i] -eq [float]0) { continue }
            [double] $time = -[Math]::Log([ChatterboxTokens]::Draw($this.Seed, $spoken, $i)) / [double]$this.Chances[$i]
            if ($time -lt $soonest) { $soonest = $time; $token = $i }
        }
        return $token
    }
}

# One layer of attention and a feed forward, for either half of the mel stage.
class ChatterboxLayer {
    [ChatterboxMatrix] $Q
    [ChatterboxMatrix] $K
    [ChatterboxMatrix] $V
    [ChatterboxMatrix] $Place        # the first half's relative positions; $null in the second
    [ChatterboxMatrix] $Join
    [ChatterboxMatrix] $Widen
    [ChatterboxMatrix] $Narrow
    [float[]] $BiasU
    [float[]] $BiasV
    [float[]] $NormOne
    [float[]] $NormTwo
}

# Two causal convolutions of three frames with the time between them, and a straight way past.
class ChatterboxBlock {
    [ChatterboxMatrix] $One
    [ChatterboxMatrix] $Two
    [ChatterboxMatrix] $Past
    [ChatterboxMatrix] $Time
    [float[]] $NormOne
    [float[]] $NormTwo
    [ChatterboxLayer[]] $Layers
}

# Speech tokens to the mel: an encoder of 6 layers at 25 rows a second and 4 at 50, then a decoder of 14 blocks with 4 layers
# each, which goes from noise to the mel in two steps. The voice's own tokens and mel stand in front and are cut off at the end.
class ChatterboxMel {
    [int] $Threads
    [ChatterboxGate] $Gate
    [float[]] $TokenTable
    [ChatterboxMatrix] $Speaker
    [ChatterboxMatrix] $EnterOne
    [float[]] $EnterOneNorm
    [ChatterboxMatrix] $AheadOne
    [ChatterboxMatrix] $AheadTwo
    [ChatterboxLayer[]] $Slow
    [ChatterboxMatrix] $Double
    [ChatterboxMatrix] $EnterTwo
    [float[]] $EnterTwoNorm
    [ChatterboxLayer[]] $Fast
    [float[]] $EncoderNorm
    [ChatterboxMatrix] $ToMel
    [ChatterboxMatrix] $TimeOne
    [ChatterboxMatrix] $TimeTwo
    [ChatterboxMatrix] $TimeMix
    [ChatterboxBlock[]] $Blocks       # down, 12 in the middle, up
    [ChatterboxMatrix] $DownEnd
    [ChatterboxMatrix] $UpEnd
    [ChatterboxMatrix] $Final
    [float[]] $FinalNorm
    [ChatterboxMatrix] $Out

    [int[]] $PromptTokens
    [float[]] $PromptMel              # frames by 80
    [float[]] $Voice                  # 192 numbers
    [int[]] $Tokens
    [float[]] $Noise                  # frames by 80, the prompt's too

    [float[]] $Mel                    # frames by 80, the prompt's cut off
    [float[]] $Encoded                # for checks
    [float[]] $FirstBlock
    [float[]] $FirstStep
    [bool] $Keep

    [int] $T
    [float[]] $WorkA
    [float[]] $WorkB
    [float[]] $WorkC
    [float[]] $WorkD
    [float[]] $WorkE
    [float[]] $WorkF
    [float[]] $WorkG
    [float[]] $Skip
    [float[]] $Mu
    [float[]] $State
    [float[]] $VoiceRow
    [float[]] $Wave
    [float[]] $Shift
    [float[]] $Moment
    [float[]] $Zero
    [float[]] $KeyPanels              # for each head, the keys in panels of 32, as a matrix from a query to scores
    [float[]] $ValuePanels            # for each head, the values in two panels, as a matrix from shares to what is heard
    [int] $Across                     # scores in a row: the rows up to the next 64

    # Every buffer has four blank rows in front: what a convolution finds before the first frame.
    [void] Ready() {
        [int] $both = $this.PromptTokens.Length + $this.Tokens.Length
        $this.T = 2 * $both
        if ($this.Noise.Length -ne 80 * $this.T -or $this.PromptMel.Length -ne 160 * $this.PromptTokens.Length) { throw [ArgumentException]::new('Noise and mel must be 80 numbers for each frame, two frames a token.') }
        [int] $room = ($this.T + 8)
        $this.WorkA = [float[]]::new(512 * $room); $this.WorkB = [float[]]::new(512 * $room); $this.WorkC = [float[]]::new(512 * $room); $this.WorkD = [float[]]::new(512 * $room)
        $this.WorkE = [float[]]::new(512 * $room); $this.WorkF = [float[]]::new(512 * $room); $this.WorkG = [float[]]::new(1024 * $room); $this.Skip = [float[]]::new(256 * $room)
        $this.Mu = [float[]]::new(96 * $room); $this.State = [float[]]$this.Noise.Clone(); $this.VoiceRow = [float[]]::new(96); $this.Shift = [float[]]::new(256 * $this.Blocks.Length); $this.Moment = [float[]]::new(1024)
        $this.Across = ($this.T + 63) -band -64; $this.Zero = [float[]]::new([Math]::Max($this.Across, 2048)); $this.KeyPanels = [float[]]::new(512 * $this.Across); $this.ValuePanels = [float[]]::new(512 * $this.Across)
        [double] $size = 0
        for ([int] $i = 0; $i -lt 192; $i++) { $size += [double]$this.Voice[$i] * [double]$this.Voice[$i] }
        [float[]] $unit = [float[]]::new(192)
        for ([int] $i = 0; $i -lt 192; $i++) { $unit[$i] = [float]([double]$this.Voice[$i] / [Math]::Max([Math]::Sqrt($size), [double]1e-12)) }
        [ChatterboxMath]::Times($unit, 0, 192, 1, $this.Speaker, $this.VoiceRow, 0, 0, 3)
        for ([int] $i = 0; $i -lt $both; $i++) {
            [int] $one = 0
            if ($i -lt $this.PromptTokens.Length) { $one = $this.PromptTokens[$i] } else { $one = $this.Tokens[$i - $this.PromptTokens.Length] }
            [Array]::Copy($this.TokenTable, 512 * $one, $this.WorkA, 512 * (4 + $i), 512)
        }
        $this.Gate = [ChatterboxGate]::Create($this.Threads)
    }

    # Where a thread's share starts, in whole sixes of rows, which is what a kernel takes.
    [int] Low([int] $me, [int] $count) { if ($me -eq $this.Threads) { return $count }; return 6 * [int][Math]::Floor([double]$count * $me / $this.Threads / 6) }

    # $x and $y are buffers with four rows in front. $reach is how many frames the matrix sees, $ahead how many of those come after.
    [void] Apply([int] $me, [ChatterboxMatrix] $m, [float[]] $x, [int] $channels, [int] $reach, [int] $ahead, [float[]] $y, [int] $rows) {
        [int] $low = $this.Low($me, $rows)
        [int] $high = $this.Low($me + 1, $rows)
        [ChatterboxMath]::Times($x, $channels * (4 + $low - $reach + 1 + $ahead), $channels, $high - $low, $m, $y, $m.Wide * (4 + $low), 0, $m.Wide -shr 5)
    }

    # Linear, norm, and 22.6 times that: the way into either part of the encoder.
    [void] Begin([int] $me, [ChatterboxMatrix] $m, [float[]] $norm, [float[]] $x, [float[]] $y, [int] $rows) {
        [int] $low = $this.Low($me, $rows)
        [int] $count = $this.Low($me + 1, $rows) - $low
        $this.Apply($me, $m, $x, 512, 1, 0, $y, $rows)
        [ChatterboxMath]::Norm($y, 512 * (4 + $low), $count, 512, $norm, [double]0.00001, $y, 512 * (4 + $low))
        [float] $scale = [float][Math]::Sqrt([double]512)
        for ([int] $i = 512 * (4 + $low); $i -lt 512 * (4 + $low + $count); $i++) { $y[$i] = [float]($y[$i] * $scale) }
        $this.Gate.Wait($me)
    }

    # Sines and cosines of the distance from one row to another, from rows - 1 down to 1 - rows. The threads share them.
    [void] Distances([int] $me, [int] $rows) {
        if ($me -eq 0) { $this.Wave = [float[]]::new(512 * (2 * $rows - 1)) }
        $this.Gate.Wait($me)
        [float[]] $rate = [float[]]::new(256)
        for ([int] $i = 0; $i -lt 256; $i++) { $rate[$i] = [MathF]::Exp([float]([float](2 * $i) * [float](-[Math]::Log([double]10000) / [double]512))) }
        [float[]] $w = $this.Wave
        for ([int] $n = $this.Low($me, 2 * $rows - 1); $n -lt $this.Low($me + 1, 2 * $rows - 1); $n++) {
            [float] $far = [float]($rows - 1 - $n)
            for ([int] $i = 0; $i -lt 256; $i++) {
                [float] $turn = [float]($far * $rate[$i])
                $w[512 * $n + 2 * $i] = [MathF]::Sin($turn)
                $w[512 * $n + 2 * $i + 1] = [MathF]::Cos($turn)
            }
        }
        $this.Gate.Wait($me)
    }

    # Attention of all rows to all rows and a feed forward, both added to $x. $size is 512 in the encoder and 256 in the decoder.
    # $scores has room for six rows of scores and $near for 24 rows of the feed forward, inside and out: a thread's own, since others may still read the queries.
    [void] Layer([int] $me, [ChatterboxLayer] $l, [float[]] $x, [int] $size, [int] $rows, [float[]] $scores, [float[]] $near) {
        [bool] $first = $null -ne $l.Place
        [double] $least = [double]0.00001
        if ($first) { $least = [double]1e-12 }
        [int] $low = $this.Low($me, $rows)
        [int] $high = $this.Low($me + 1, $rows)
        [int] $count = $high - $low
        [ChatterboxMath]::Norm($x, $size * (4 + $low), $count, $size, $l.NormOne, $least, $this.WorkB, $size * (4 + $low))
        $this.Apply($me, $l.Q, $this.WorkB, $size, 1, 0, $this.WorkC, $rows)
        $this.Apply($me, $l.K, $this.WorkB, $size, 1, 0, $this.WorkD, $rows)
        $this.Apply($me, $l.V, $this.WorkB, $size, 1, 0, $this.WorkE, $rows)
        if ($first) {
            [int] $a = $this.Low($me, 2 * $rows - 1)
            [ChatterboxMath]::Times($this.Wave, 512 * $a, 512, $this.Low($me + 1, 2 * $rows - 1) - $a, $l.Place, $this.WorkG, 512 * $a, 0, 16)
        }
        $this.Gate.Wait($me)
        # Keys and values head by head, in panels, so that attention is two products of matrices.
        [int] $wide = ($rows + 63) -band -64
        [float[]] $k = $this.KeyPanels
        [float[]] $v = $this.ValuePanels
        for ([int] $r = $low; $r -lt $high; $r++) {
            for ([int] $h = 0; $h -lt 8; $h++) {
                [int] $from = 512 * (4 + $r) + 64 * $h
                [int] $to = 64 * $wide * $h + 64 * ($r -band -32) + ($r -band 31)
                for ([int] $i = 0; $i -lt 64; $i++) { $k[$to] = $this.WorkD[$from + $i]; $to += 32 }
                [Array]::Copy($this.WorkE, $from, $v, 64 * $wide * $h + 32 * $r, 32)
                [Array]::Copy($this.WorkE, $from + 32, $v, 64 * $wide * $h + 32 * ($wide + $r), 32)
            }
        }
        $this.Gate.Wait($me)
        # Scores for keys that aren't there come from what an earlier, longer turn left; the shares leave them out.
        for ([int] $r = $low; $r -lt $high; $r += 6) {
            [int] $six = [Math]::Min(6, $high - $r)
            for ([int] $h = 0; $h -lt 8; $h++) {
                [int] $q = 512 * (4 + $r) + 64 * $h
                [int] $of = 64 * $wide * $h
                if ($first) {
                    for ([int] $n = 0; $n -lt $six; $n++) { for ([int] $i = 0; $i -lt 64; $i++) { $near[64 * $n + $i] = [float]($this.WorkC[$q + 512 * $n + $i] + $l.BiasU[64 * $h + $i]); $near[384 + 64 * $n + $i] = [float]($this.WorkC[$q + 512 * $n + $i] + $l.BiasV[64 * $h + $i]) } }
                    [ChatterboxMath]::Panels($near, 0, 64, $six, $k, $of, 64, $this.Zero, $scores, 0, $wide, $wide)
                    for ([int] $n = 0; $n -lt $six; $n++) { [ChatterboxMath]::Dots($near, 384 + 64 * $n, $this.WorkG, 512 * ($rows - 1 - $r - $n) + 64 * $h, 512, $rows, $scores, $wide * $n) }
                } else { [ChatterboxMath]::Panels($this.WorkC, $q, 512, $six, $k, $of, 64, $this.Zero, $scores, 0, $wide, $wide) }
                for ([int] $n = 0; $n -lt $six; $n++) { [ChatterboxMath]::Softmax($scores, $wide * $n, $rows, [float]0.125) }
                [ChatterboxMath]::Hear($scores, $wide, $six, $v, $of, 32 * $wide, $rows, $this.Zero, $this.WorkF, $q, 512)
            }
        }
        # From here on a frame needs only itself: 24 at a time, so that what is between stays near.
        [int] $many = 4 * $size
        for ([int] $r = $low; $r -lt $high; $r += 24) {
            [int] $here = [Math]::Min(24, $high - $r)
            [int] $at = $size * (4 + $r)
            [ChatterboxMath]::Times($this.WorkF, 512 * (4 + $r), 512, $here, $l.Join, $this.WorkB, $at, 0, $size -shr 5)
            [ChatterboxMath]::Add($this.WorkB, $at, $x, $at, $size * $here)
            [ChatterboxMath]::Norm($x, $at, $here, $size, $l.NormTwo, $least, $this.WorkB, $at)
            [ChatterboxMath]::Times($this.WorkB, $at, $size, $here, $l.Widen, $near, 0, 0, $many -shr 5)
            if ($first) { [ChatterboxMath]::Silu($near, 0, $many * $here) } else { [ChatterboxMath]::Gelu($near, 0, $many * $here) }
            [ChatterboxMath]::Times($near, 0, $many, $here, $l.Narrow, $near, 24 * 2048, 0, $size -shr 5)
            [ChatterboxMath]::Add($near, 24 * 2048, $x, $at, $size * $here)
        }
        $this.Gate.Wait($me)
    }

    # A block's convolutions: $x, $channels wide, to $this.WorkA, 256 wide. $x is not $this.WorkA.
    [void] Convolve([int] $me, [int] $block, [float[]] $x, [int] $channels) {
        [ChatterboxBlock] $b = $this.Blocks[$block]
        [int] $low = $this.Low($me, $this.T)
        [int] $count = $this.Low($me + 1, $this.T) - $low
        [int] $at = 256 * (4 + $low)
        if ($me -eq 0) { [Array]::Clear($this.WorkB, 0, 1024) }
        $this.Apply($me, $b.One, $x, $channels, 3, 0, $this.WorkC, $this.T)
        [ChatterboxMath]::Norm($this.WorkC, $at, $count, 256, $b.NormOne, [double]0.00001, $this.WorkB, $at)
        [ChatterboxMath]::Mish($this.WorkB, $at, 256 * $count)
        for ([int] $r = 0; $r -lt $count; $r++) { [ChatterboxMath]::Add($this.Shift, 256 * $block, $this.WorkB, $at + 256 * $r, 256) }
        $this.Gate.Wait($me)
        $this.Apply($me, $b.Two, $this.WorkB, 256, 3, 0, $this.WorkC, $this.T)
        [ChatterboxMath]::Norm($this.WorkC, $at, $count, 256, $b.NormTwo, [double]0.00001, $this.WorkC, $at)
        [ChatterboxMath]::Mish($this.WorkC, $at, 256 * $count)
        $this.Apply($me, $b.Past, $x, $channels, 1, 0, $this.WorkD, $this.T)
        $this.Gate.Wait($me)
        [ChatterboxMath]::Add($this.WorkD, $at, $this.WorkC, $at, 256 * $count)
        [Array]::Copy($this.WorkC, $at, $this.WorkA, $at, 256 * $count)
        if ($me -eq 0) { [Array]::Clear($this.WorkA, 0, 1024) }
        $this.Gate.Wait($me)
    }

    # Where the decoder is on its way, and where it is going, as numbers: 1,024 of them.
    [float[]] Clock([float] $time) {
        [float[]] $waves = [float[]]::new(320)
        [float] $rate = [float]([Math]::Log([double]10000) / [double]159)
        for ([int] $i = 0; $i -lt 160; $i++) {
            [float] $turn = [float]([float]([float]1000 * $time) * [MathF]::Exp([float](-[float]$i * $rate)))
            $waves[$i] = [MathF]::Sin($turn)
            $waves[160 + $i] = [MathF]::Cos($turn)
        }
        [float[]] $one = [float[]]::new(1024)
        [float[]] $two = [float[]]::new(1024)
        [ChatterboxMath]::Times($waves, 0, 320, 1, $this.TimeOne, $one, 0, 0, 32)
        [ChatterboxMath]::Silu($one, 0, 1024)
        [ChatterboxMath]::Times($one, 0, 1024, 1, $this.TimeTwo, $two, 0, 0, 32)
        return $two
    }
    [void] Times([float] $from, [float] $to) {
        [float[]] $both = [float[]]::new(2048)
        [Array]::Copy($this.Clock($from), 0, $both, 0, 1024)
        [Array]::Copy($this.Clock($to), 0, $both, 1024, 1024)
        [ChatterboxMath]::Times($both, 0, 2048, 1, $this.TimeMix, $this.Moment, 0, 0, 32)
        [ChatterboxMath]::Mish($this.Moment, 0, 1024)
        for ([int] $b = 0; $b -lt $this.Blocks.Length; $b++) { [ChatterboxMath]::Times($this.Moment, 0, 1024, 1, $this.Blocks[$b].Time, $this.Shift, 256 * $b, 0, 8) }
    }

    [void] Encode([int] $me, [float[]] $scores, [float[]] $near) {
        [int] $rows = [int]($this.T / 2)
        [int] $low = $this.Low($me, $rows)
        [int] $count = $this.Low($me + 1, $rows) - $low
        $this.Distances($me, $rows)
        $this.Begin($me, $this.EnterOne, $this.EnterOneNorm, $this.WorkA, $this.WorkB, $rows)
        # Three tokens ahead and two back.
        $this.Apply($me, $this.AheadOne, $this.WorkB, 512, 4, 3, $this.WorkC, $rows)
        for ([int] $i = 512 * (4 + $low); $i -lt 512 * (4 + $low + $count); $i++) { if ($this.WorkC[$i] -lt [float]0) { $this.WorkC[$i] = [float]($this.WorkC[$i] * [float]0.01) } }
        $this.Gate.Wait($me)
        $this.Apply($me, $this.AheadTwo, $this.WorkC, 512, 3, 0, $this.WorkA, $rows)
        [ChatterboxMath]::Add($this.WorkB, 512 * (4 + $low), $this.WorkA, 512 * (4 + $low), 512 * $count)
        $this.Gate.Wait($me)
        foreach ($l in $this.Slow) { $this.Layer($me, $l, $this.WorkA, 512, $rows, $scores, $near) }
        # Every row twice, then a convolution over five.
        for ([int] $r = 2 * $low; $r -lt 2 * ($low + $count); $r++) { [Array]::Copy($this.WorkA, 512 * (4 + ($r -shr 1)), $this.WorkB, 512 * (4 + $r), 512) }
        if ($me -eq 0) { [Array]::Clear($this.WorkB, 0, 2048) }
        $this.Distances($me, $this.T)
        $this.Apply($me, $this.Double, $this.WorkB, 512, 5, 0, $this.WorkC, $this.T)
        $this.Gate.Wait($me)
        $this.Begin($me, $this.EnterTwo, $this.EnterTwoNorm, $this.WorkC, $this.WorkA, $this.T)
        foreach ($l in $this.Fast) { $this.Layer($me, $l, $this.WorkA, 512, $this.T, $scores, $near) }
        $low = $this.Low($me, $this.T)
        $count = $this.Low($me + 1, $this.T) - $low
        [ChatterboxMath]::Norm($this.WorkA, 512 * (4 + $low), $count, 512, $this.EncoderNorm, [double]0.00001, $this.WorkB, 512 * (4 + $low))
        $this.Apply($me, $this.ToMel, $this.WorkB, 512, 1, 0, $this.Mu, $this.T)
        $this.Gate.Wait($me)
        if ($me -eq 0 -and $this.Keep) { $this.Encoded = [float[]]::new(512 * $this.T); [Array]::Copy($this.WorkB, 2048, $this.Encoded, 0, 512 * $this.T) }
        $this.Gate.Wait($me)
    }

    # One step of the decoder: the state, the encoder's mel, the voice and the voice's own mel, side by side.
    [void] Step([int] $me, [float] $from, [float] $to, [float[]] $scores, [float[]] $near) {
        [int] $low = $this.Low($me, $this.T)
        [int] $high = $this.Low($me + 1, $this.T)
        if ($me -eq 0) { $this.Times($from, $to); [Array]::Clear($this.WorkE, 0, 2048); [Array]::Clear($this.WorkB, 0, 2048) }
        for ([int] $r = $low; $r -lt $high; $r++) {
            [int] $at = 320 * (4 + $r)
            [Array]::Copy($this.State, 80 * $r, $this.WorkG, $at, 80)
            [Array]::Copy($this.Mu, 96 * (4 + $r), $this.WorkG, $at + 80, 80)
            [Array]::Copy($this.VoiceRow, 0, $this.WorkG, $at + 160, 80)
            if (80 * $r -lt $this.PromptMel.Length) { [Array]::Copy($this.PromptMel, 80 * $r, $this.WorkG, $at + 240, 80) } else { [Array]::Clear($this.WorkG, $at + 240, 80) }
        }
        if ($me -eq 0) { [Array]::Clear($this.WorkG, 0, 1280) }
        $this.Gate.Wait($me)
        [int] $last = $this.Blocks.Length - 1
        for ([int] $b = 0; $b -le $last; $b++) {
            if ($b -eq 0) { $this.Convolve($me, 0, $this.WorkG, 320) }
            else {
                # $this.WorkG holds what goes in: the last block's result, and for the way up the first block's too.
                if ($b -eq $last) { $this.Convolve($me, $b, $this.WorkG, 512) } else { $this.Convolve($me, $b, $this.WorkG, 256) }
            }
            foreach ($l in $this.Blocks[$b].Layers) {
                $this.Layer($me, $l, $this.WorkA, 256, $this.T, $scores, $near)
                if ($b -eq 0 -and $me -eq 0 -and $this.Keep -and $null -eq $this.FirstBlock) { $this.FirstBlock = [float[]]::new(256 * $this.T); [Array]::Copy($this.WorkA, 1024, $this.FirstBlock, 0, 256 * $this.T) }
                $this.Gate.Wait($me)
            }
            if ($b -eq 0) {
                [Array]::Copy($this.WorkA, 256 * (4 + $low), $this.Skip, 256 * (4 + $low), 256 * ($high - $low))
                $this.Apply($me, $this.DownEnd, $this.WorkA, 256, 3, 0, $this.WorkG, $this.T)
                if ($me -eq 0) { [Array]::Clear($this.WorkG, 0, 1024) }
            } elseif ($b -lt $last - 1) { [Array]::Copy($this.WorkA, 256 * (4 + $low), $this.WorkG, 256 * (4 + $low), 256 * ($high - $low)) }
            elseif ($b -eq $last - 1) {
                for ([int] $r = $low; $r -lt $high; $r++) { [Array]::Copy($this.WorkA, 256 * (4 + $r), $this.WorkG, 512 * (4 + $r), 256); [Array]::Copy($this.Skip, 256 * (4 + $r), $this.WorkG, 512 * (4 + $r) + 256, 256) }
                if ($me -eq 0) { [Array]::Clear($this.WorkG, 0, 2048) }
            }
            $this.Gate.Wait($me)
        }
        if ($me -eq 0) { [Array]::Clear($this.WorkB, 0, 1024) }
        $this.Apply($me, $this.UpEnd, $this.WorkA, 256, 3, 0, $this.WorkB, $this.T)
        $this.Gate.Wait($me)
        $this.Apply($me, $this.Final, $this.WorkB, 256, 3, 0, $this.WorkC, $this.T)
        [int] $place = 256 * (4 + $low)
        [ChatterboxMath]::Norm($this.WorkC, $place, $high - $low, 256, $this.FinalNorm, [double]0.00001, $this.WorkC, $place)
        [ChatterboxMath]::Mish($this.WorkC, $place, 256 * ($high - $low))
        $this.Apply($me, $this.Out, $this.WorkC, 256, 1, 0, $this.WorkD, $this.T)
        [float] $far = [float]($to - $from)
        for ([int] $r = $low; $r -lt $high; $r++) { for ([int] $c = 0; $c -lt 80; $c++) { $this.State[80 * $r + $c] = [float]($this.State[80 * $r + $c] + [float]($far * $this.WorkD[96 * (4 + $r) + $c])) } }
        $this.Gate.Wait($me)
        if ($me -eq 0 -and $this.Keep -and $null -eq $this.FirstStep) {
            $this.FirstStep = [float[]]::new(80 * $this.T)
            for ([int] $r = 0; $r -lt $this.T; $r++) { [Array]::Copy($this.WorkD, 96 * (4 + $r), $this.FirstStep, 80 * $r, 80) }
        }
        $this.Gate.Wait($me)
    }

    # One thread, by its number.
    [void] Enter([object] $me) { try { $this.Run([int]$me) } finally { $this.Gate.Leave([int]$me) } }
    [void] Run([int] $me) {
        [float[]] $scores = [float[]]::new(6 * $this.Across)
        [float[]] $near = [float[]]::new(24 * 2560)
        $this.Encode($me, $scores, $near)
        $this.Step($me, [float]0, [float]0.5, $scores, $near)
        $this.Step($me, [float]0.5, [float]1, $scores, $near)
        if ($me -eq 0) { $this.Mel = [float[]]::new($this.State.Length - $this.PromptMel.Length); [Array]::Copy($this.State, $this.PromptMel.Length, $this.Mel, 0, $this.Mel.Length) }
    }
}

# Text to the text model's tokens: GPT-2's pairs of bytes, joined in the order of their list, and a few tags such as [laugh].
class ChatterboxWords {
    [System.Collections.Generic.Dictionary[string,int]] $Pieces
    [System.Collections.Generic.Dictionary[string,int]] $Joins
    [string[]] $Tags           # longest first
    [int[]] $TagTokens
    [string[]] $Letters        # the sign that stands for each byte

    # From the list of joins, a pair with a space between on each line; lines that start with #version are skipped. Tokens follow from it as GPT-2 made
    # them: first the 256 bytes, those that print before the others, then each join that makes a new piece, then a sign for the end of a text, then the tags.
    static [ChatterboxWords] Create([string[]] $pairs, [string[]] $signs) {
        [ChatterboxWords] $w = [ChatterboxWords]::new()
        $w.Pieces = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $w.Joins = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $w.Letters = [string[]]::new(256)
        for ([int] $b = 0; $b -lt 256; $b++) {
            if (($b -ge 33 -and $b -le 126) -or ($b -ge 161 -and $b -le 172) -or $b -ge 174) { $w.Letters[$b] = [string][char]$b; $w.Pieces.Add($w.Letters[$b], $w.Pieces.Count) }
        }
        [int] $next = 256
        for ([int] $b = 0; $b -lt 256; $b++) {
            if ([object]::ReferenceEquals($w.Letters[$b], $null)) { $w.Letters[$b] = [string][char]$next; $next++; $w.Pieces.Add($w.Letters[$b], $w.Pieces.Count) }
        }
        for ([int] $i = 0; $i -lt $pairs.Length; $i++) {
            if ($pairs[$i].Length -lt 3 -or $pairs[$i].StartsWith('#version', [StringComparison]::Ordinal)) { continue }
            $w.Joins[$pairs[$i]] = $w.Joins.Count
            [string] $piece = $pairs[$i].Replace(' ', '')
            if (-not $w.Pieces.ContainsKey($piece)) { $w.Pieces.Add($piece, $w.Pieces.Count) }
        }
        $w.Tags = $signs
        $w.TagTokens = [int[]]::new($signs.Length)
        [int[]] $sizes = [int[]]::new($signs.Length)
        for ([int] $i = 0; $i -lt $signs.Length; $i++) { $w.TagTokens[$i] = $w.Pieces.Count + $i; $sizes[$i] = -$signs[$i].Length }
        [Array]::Sort($sizes.Clone(), $w.TagTokens)
        [Array]::Sort($sizes, $w.Tags)
        return $w
    }

    # As Chatterbox tidies a text: a capital first, single spaces, plain signs, and an end.
    static [string] Tidy([string] $text) {
        if ($text.Length -eq 0) { return 'You need to add some text for me to talk.' }
        [System.Text.StringBuilder] $b = [System.Text.StringBuilder]::new()
        [bool] $gap = $false
        for ([int] $i = 0; $i -lt $text.Length; $i++) {
            [char] $c = $text[$i]
            if ($i -eq 0 -and [char]::IsLower($c)) { $c = [char]::ToUpperInvariant($c) }
            if ([char]::IsWhiteSpace($c) -or ([int]$c -ge 28 -and [int]$c -le 31)) { $gap = $true; continue }
            if ($gap -and $b.Length -gt 0) { $null = $b.Append(' ') }
            $gap = $false
            $null = $b.Append($c)
        }
        [string] $t = $b.ToString()
        $t = $t.Replace([string][char]0x2026, ', ').Replace(':', ',').Replace([string][char]0x2014, '-').Replace([string][char]0x2013, '-').Replace(' ,', ',')
        $t = $t.Replace([string][char]0x201C, '"').Replace([string][char]0x201D, '"').Replace([string][char]0x2018, "'").Replace([string][char]0x2019, "'").TrimEnd(' ')
        if ($t.Length -eq 0 -or '.!?-,'.IndexOf($t[$t.Length - 1]) -lt 0) { $t = $t + '.' }
        return $t
    }

    # 1 a letter, 2 a digit, 3 a space, 0 anything else.
    static [int] Kind([string] $text, [int] $at) {
        [System.Globalization.UnicodeCategory] $c = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($text, $at)
        [int] $n = [int]$c
        if ($n -le 4) { return 1 }
        if ($n -ge 8 -and $n -le 10) { return 2 }
        if ([char]::IsWhiteSpace($text[$at])) { return 3 }
        return 0
    }
    static [int] Step([string] $text, [int] $at) {
        if ([char]::IsHighSurrogate($text[$at]) -and $at + 1 -lt $text.Length -and [char]::IsLowSurrogate($text[$at + 1])) { return 2 }
        return 1
    }

    # Where the word that starts at $at ends: a run of letters, of digits or of signs, each with a space before it, or an ending such as 's.
    static [int] End([string] $text, [int] $at, [int] $stop) {
        if ($text[$at] -eq [char]39 -and $at + 1 -lt $stop) {
            [char] $c = $text[$at + 1]
            if ($at + 2 -lt $stop) {
                [string] $two = $text.Substring($at + 1, 2)
                if ([string]::Equals($two, 're', [StringComparison]::Ordinal) -or [string]::Equals($two, 've', [StringComparison]::Ordinal) -or [string]::Equals($two, 'll', [StringComparison]::Ordinal)) { return $at + 3 }
            }
            [int] $letter = [int]$c
            if ($letter -eq 115 -or $letter -eq 116 -or $letter -eq 109 -or $letter -eq 100) { return $at + 2 }
        }
        [int] $i = $at
        if ([int]$text[$at] -eq 32 -and $at + 1 -lt $stop -and [ChatterboxWords]::Kind($text, $at + 1) -ne 3) { $i = $at + 1 }
        [int] $kind = [ChatterboxWords]::Kind($text, $i)
        while ($i -lt $stop -and [ChatterboxWords]::Kind($text, $i) -eq $kind) { $i += [ChatterboxWords]::Step($text, $i) }
        # Of several spaces the last goes with the word behind it.
        if ($kind -eq 3 -and $i -lt $stop -and $i - $at -gt 1) { $i-- }
        return $i
    }

    [void] Word([string] $word, [System.Collections.Generic.List[int]] $to) {
        [byte[]] $bytes = [System.Text.Encoding]::UTF8.GetBytes($word)
        [string[]] $parts = [string[]]::new($bytes.Length)
        for ([int] $i = 0; $i -lt $bytes.Length; $i++) { $parts[$i] = $this.Letters[[int]$bytes[$i]] }
        [int] $n = $parts.Length
        while ($n -gt 1) {
            [int] $best = [int]::MaxValue
            [int] $where = -1
            for ([int] $i = 0; $i + 1 -lt $n; $i++) {
                [string] $pair = $parts[$i] + ' ' + $parts[$i + 1]
                if ($this.Joins.ContainsKey($pair)) {
                    [int] $place = $this.Joins[$pair]
                    if ($place -lt $best) { $best = $place; $where = $i }
                }
            }
            if ($where -lt 0) { break }
            $parts[$where] = $parts[$where] + $parts[$where + 1]
            for ([int] $i = $where + 1; $i + 1 -lt $n; $i++) { $parts[$i] = $parts[$i + 1] }
            $n--
        }
        for ([int] $i = 0; $i -lt $n; $i++) { if ($this.Pieces.ContainsKey($parts[$i])) { $to.Add($this.Pieces[$parts[$i]]) } }
    }

    [int[]] Tokens([string] $text) {
        [System.Collections.Generic.List[int]] $said = [System.Collections.Generic.List[int]]::new()
        [int] $at = 0
        while ($at -lt $text.Length) {
            # The next tag, if there is one.
            [int] $stop = $text.Length
            [int] $tag = -1
            for ([int] $k = 0; $k -lt $this.Tags.Length; $k++) {
                [int] $found = $text.IndexOf($this.Tags[$k], $at, [StringComparison]::Ordinal)
                if ($found -ge 0 -and $found -lt $stop) { $stop = $found; $tag = $k }
            }
            while ($at -lt $stop) {
                [int] $end = [ChatterboxWords]::End($text, $at, $stop)
                $this.Word($text.Substring($at, $end - $at), $said)
                $at = $end
            }
            if ($tag -ge 0) { $said.Add($this.TagTokens[$tag]); $at = $stop + $this.Tags[$tag].Length }
        }
        return $said.ToArray()
    }
}
