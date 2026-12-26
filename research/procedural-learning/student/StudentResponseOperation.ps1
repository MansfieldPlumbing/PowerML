# What a push does to the 512-channel field over time, gathered from interventions and played back.
# Fields are channels by ticks, two ticks to a frame. A response is channels by lags in ticks.
# Realized through PSC and admitted to Providence by identity and revision. The responses are evidence that the caller supplies.
# A change here needs a new revision that names this one as its predecessor.

[PscDefinitionRevision('b1d0a7c6-3f52-4e19-9a8d-52c7e6f40301', '7d94e2b8-61c5-4a0f-b3e2-0f8a5d1c0301')]
class StudentResponseOperation {
    # The state of each symbol, 512 numbers, laid over the frames that the symbol owns.
    static [float[]] Lay([float[]] $states, [int[]] $owners) {
        [int] $frames = $owners.Length
        [float[]] $wide = [float[]]::new(512 * $frames)
        for ([int] $k = 0; $k -lt $frames; $k++) { for ([int] $c = 0; $c -lt 512; $c++) { $wide[$c * $frames + $k] = $states[512 * $owners[$k] + $c] } }
        return $wide
    }

    # Overlapping pushes added to the states of a sentence. Each push is reach symbols by 512 and starts at symbol first.
    static [void] Push([float[]] $states, [float[]] $push, [int] $first, [int] $reach, [float] $amount) {
        for ([int] $k = 0; $k -lt $reach; $k++) {
            [int] $symbol = $first + $k
            if ($symbol -ge 0 -and 512 * ($symbol + 1) -le $states.Length) {
                for ([int] $c = 0; $c -lt 512; $c++) { $states[512 * $symbol + $c] = [float]($states[512 * $symbol + $c] + $amount * $push[512 * $k + $c]) }
            }
        }
    }

    # Squared difference by tick, summed over channels.
    static [void] Apart([float[]] $one, [float[]] $two, [int] $ticks, [double[]] $sums) {
        for ([int] $c = 0; $c -lt 512; $c++) { for ([int] $i = 0; $i -lt $ticks; $i++) {
            [double] $q = [double]$one[$c * $ticks + $i] - [double]$two[$c * $ticks + $i]
            $sums[$i] = $sums[$i] + $q * $q
        } }
    }

    # target += amount * (one - two)
    static [void] AddMove([float[]] $target, [float[]] $one, [float[]] $two, [float] $amount) {
        for ([int] $i = 0; $i -lt $target.Length; $i++) { $target[$i] = [float]($target[$i] + $amount * ($one[$i] - $two[$i])) }
    }

    # The move around one frame, for lags from -before in ticks, added to one group's response with a weight.
    static [void] Gather([float[]] $moved, [float[]] $rest, [int] $ticks, [int] $frame, [int] $before, [int] $lags, [float] $weight, [int] $group, [float[]] $responses) {
        for ([int] $c = 0; $c -lt 512; $c++) { for ([int] $g = 0; $g -lt $lags; $g++) {
            [int] $i = 2 * $frame - $before + $g
            if ($i -ge 0 -and $i -lt $ticks) {
                [int] $at = ($group * 512 + $c) * $lags + $g
                $responses[$at] = [float]($responses[$at] + $weight * ($moved[$c * $ticks + $i] - $rest[$c * $ticks + $i]))
            }
        } }
    }

    # Play the response of each frame's group into the field, scaled by that frame's push. Nothing is kept but the field.
    static [void] Play([float[]] $field, [int] $ticks, [int[]] $groups, [float[]] $pushes, [float[]] $responses, [int] $before, [int] $lags) {
        for ([int] $k = 0; $k -lt $groups.Length; $k++) {
            [float] $push = $pushes[$k]
            if ($push -eq 0 -or $groups[$k] -lt 0) { continue }
            for ([int] $c = 0; $c -lt 512; $c++) {
                [int] $from = ($groups[$k] * 512 + $c) * $lags
                [int] $to = $c * $ticks + 2 * $k - $before
                for ([int] $g = 0; $g -lt $lags; $g++) {
                    [int] $i = 2 * $k - $before + $g
                    if ($i -ge 0 -and $i -lt $ticks) { $field[$to + $g] = [float]($field[$to + $g] + $push * $responses[$from + $g]) }
                }
            }
        }
    }

    # A move measured at one set of symbol lengths, laid onto another. places says which source tick each tick reads, or -1.
    static [void] Move([float[]] $field, [int] $ticks, [int[]] $places, [float[]] $one, [float[]] $two, [int] $width, [float] $amount) {
        for ([int] $c = 0; $c -lt 512; $c++) { for ([int] $i = 0; $i -lt $ticks; $i++) {
            [int] $from = $places[$i]
            if ($from -ge 0) { $field[$c * $ticks + $i] = [float]($field[$c * $ticks + $i] + $amount * ($one[$c * $width + $from] - $two[$c * $width + $from])) }
        } }
    }
}
