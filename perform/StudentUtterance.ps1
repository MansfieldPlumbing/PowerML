# One utterance as the generator's inputs see it, held as gestures. A gesture is one span of sounds whose length, pitch, loudness
# and voice strength stay together: a word, or the space or mark between words. It keeps which reading it came from and why it was
# chosen. Hold takes readings whole, so stock Heart's own lengths and curves come out number for number. Place puts a gesture of
# another utterance here, moved onto this one's lengths without averaging. Nothing in it is about one word.
# Sounds are the symbols of Phones. Durations has one more at each end for the padding, in frames of 25 ms. Pitch (Hz, 0 for no
# voice), Energy (N) and Voice (0 to 1) have a value every tick of 12.5 ms.
class StudentUtterance {
    [string] $Phones
    [int[]] $Durations
    [float[]] $Pitch
    [float[]] $Energy
    [float[]] $Voice
    [int[]] $Starts
    [int[]] $Counts
    [int[]] $Sources
    [string[]] $Reasons

    # Stock's readings, or anyone's, kept as they are. Each word and each gap between words is one gesture.
    static [StudentUtterance] Hold([string] $said, [int[]] $lengths, [float[]] $hz, [float[]] $loud, [int] $source) {
        if ($lengths.Length -ne $said.Length + 2) { throw 'Durations must hold the padding and one length for each sound.' }
        [int] $total = 0
        for ([int] $i = 0; $i -lt $lengths.Length; $i++) { $total += 2 * $lengths[$i] }
        if ($hz.Length -ne $total -or $loud.Length -ne $total) { throw 'Pitch and energy must have one value for each tick.' }
        [StudentUtterance] $made = [StudentUtterance]::new()
        $made.Phones = $said
        $made.Durations = [int[]]$lengths.Clone()
        $made.Pitch = [float[]]$hz.Clone()
        $made.Energy = [float[]]$loud.Clone()
        $made.Voice = [float[]]::new($total)
        for ([int] $t = 0; $t -lt $total; $t++) { if ($hz[$t] -ge 40) { $made.Voice[$t] = 1 } }
        [Collections.Generic.List[int]] $from = [Collections.Generic.List[int]]::new()
        [Collections.Generic.List[int]] $size = [Collections.Generic.List[int]]::new()
        [int] $at = 0
        while ($at -lt $said.Length) {
            [int] $end = $at + 1
            if ([int]$said[$at] -ne 32) { while ($end -lt $said.Length -and [int]$said[$end] -ne 32) { $end++ } }
            $from.Add($at)
            $size.Add($end - $at)
            $at = $end
        }
        $made.Starts = $from.ToArray()
        $made.Counts = $size.ToArray()
        $made.Sources = [int[]]::new($made.Starts.Length)
        $made.Reasons = [string[]]::new($made.Starts.Length)
        for ([int] $g = 0; $g -lt $made.Starts.Length; $g++) { $made.Sources[$g] = $source; $made.Reasons[$g] = 'held' }
        return $made
    }

    # The first tick of a sound, counting the padding before the first sound.
    [int] Tick([int] $sound) {
        [int] $t = 2 * $this.Durations[0]
        for ([int] $i = 0; $i -lt $sound; $i++) { $t += 2 * $this.Durations[$i + 1] }
        return $t
    }

    # The gesture that holds the same sounds as one of other's, or -1.
    [string] Sounds([int] $gesture) { return $this.Phones.Substring($this.Starts[$gesture], $this.Counts[$gesture]) }

    # Puts gesture which of other in place of this one's gesture at. Each sound keeps this utterance's length unless keep is false, when
    # it takes other's. Within a sound the curve is read at the same share of the way through, so its own movement stays. Refuses,
    # changing nothing, when the two gestures are not the same sounds. Lengths must be settled before ticks are read, so a change of
    # length rebuilds the curves around the gesture from what this utterance had.
    [bool] Place([int] $at, [StudentUtterance] $other, [int] $which, [bool] $keep, [string] $why) {
        if ($this.Counts[$at] -ne $other.Counts[$which]) { return $false }
        if ($this.Sounds($at) -cne $other.Sounds($which)) { return $false }
        [int] $first = $this.Starts[$at]
        [int] $n = $this.Counts[$at]
        if (!$keep) {
            [int[]] $old = [int[]]$this.Durations.Clone()
            for ([int] $i = 0; $i -lt $n; $i++) { $this.Durations[$first + $i + 1] = $other.Durations[$other.Starts[$which] + $i + 1] }
            $this.Refit($old)
        }
        [int] $mine = $this.Tick($first)
        [int] $theirs = $other.Tick($other.Starts[$which])
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $want = 2 * $this.Durations[$first + $i + 1]
            [int] $have = 2 * $other.Durations[$other.Starts[$which] + $i + 1]
            if ($want -eq $have) {
                [Array]::Copy($other.Pitch, $theirs, $this.Pitch, $mine, $want)
                [Array]::Copy($other.Energy, $theirs, $this.Energy, $mine, $want)
                [Array]::Copy($other.Voice, $theirs, $this.Voice, $mine, $want)
                $mine += $want
                $theirs += $have
                continue
            }
            for ([int] $k = 0; $k -lt $want; $k++) {
                [double] $p = ($k + 0.5) * $have / $want - 0.5
                if ($p -lt 0) { $p = 0 }
                if ($p -gt $have - 1) { $p = $have - 1 }
                [int] $lo = [int][Math]::Floor($p)
                [int] $hi = $lo + 1
                if ($hi -gt $have - 1) { $hi = $have - 1 }
                [double] $w = $p - $lo
                [int] $a = $theirs + $lo
                [int] $b = $theirs + $hi
                [double] $strength = (1 - $w) * $other.Voice[$a] + $w * $other.Voice[$b]
                [double] $hz = 0
                if ($other.Pitch[$a] -ge 40 -and $other.Pitch[$b] -ge 40) { $hz = (1 - $w) * $other.Pitch[$a] + $w * $other.Pitch[$b] }
                elseif ($w -lt 0.5) { $hz = $other.Pitch[$a] }
                else { $hz = $other.Pitch[$b] }
                $this.Pitch[$mine + $k] = [float]$hz
                $this.Energy[$mine + $k] = [float]((1 - $w) * $other.Energy[$a] + $w * $other.Energy[$b])
                $this.Voice[$mine + $k] = [float]$strength
            }
            $mine += $want
            $theirs += $have
        }
        $this.Sources[$at] = $other.Sources[$which]
        $this.Reasons[$at] = $why
        return $true
    }

    # After lengths change, moves every curve onto the new ticks. Sounds whose length did not change keep their values exactly.
    hidden [void] Refit([int[]] $old) {
        [int] $total = 0
        for ([int] $i = 0; $i -lt $this.Durations.Length; $i++) { $total += 2 * $this.Durations[$i] }
        [float[]] $hz = [float[]]::new($total)
        [float[]] $loud = [float[]]::new($total)
        [float[]] $strength = [float[]]::new($total)
        [int] $was = 0
        [int] $now = 0
        for ([int] $i = 0; $i -lt $old.Length; $i++) {
            [int] $have = 2 * $old[$i]
            [int] $want = 2 * $this.Durations[$i]
            for ([int] $k = 0; $k -lt $want; $k++) {
                [int] $src = $was + [int][Math]::Min($have - 1, [Math]::Floor(($k + 0.5) * $have / $want))
                $hz[$now + $k] = $this.Pitch[$src]
                $loud[$now + $k] = $this.Energy[$src]
                $strength[$now + $k] = $this.Voice[$src]
            }
            $was += $have
            $now += $want
        }
        $this.Pitch = $hz
        $this.Energy = $loud
        $this.Voice = $strength
    }
}
