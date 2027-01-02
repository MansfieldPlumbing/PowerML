# How long a call should take: the feed-forward half acted out, a step of 50 ns after the other. Six parties as in ../bonsai-feed's Line.Program.ps1: the copy engine takes what it is asked for in turn, the matrix unit multiplies what is
# ready in order, and four hands take, by the program's own rule, a tile to make or an answer to finish. Packets are counted by the kernels' tests; what one costs is fitted to four timed runs on the phone. README.md says which is which.
class SliceSpeed {
    [double] $Make = 2.4; [double] $Finish = 2.95; [double] $Unit = 930; [double] $UnitDeep = 700; [double] $Copy = 49; [double] $Ask = 0; [double] $Begin = 60000   # ns a packet of a hand; ns for 32 outputs by 5,120 inputs by 64 rows; bytes a ns; ns a copy; ns before and after
}
class SliceForm {
    [int] $Groups = 2; [int[]] $Blocks = [int[]]@(5, 4, 4, 4); [int] $Ring = 4; [int] $Bytes = 8; [int] $Down = 0; [int] $Places = 4; [int] $Ahead = 6; [int] $Slices = 0; [int] $Slots = 0; [bool] $Deep = $true
    static [SliceForm] Of([SliceMap] $m) {
        [int] $rooms_ = $m.Numbers[0]
        [SliceForm] $f = [SliceForm]::new(); $f.Groups = $m.Groups; $f.Bytes = $m.Numbers[3]; $f.Down = $m.Numbers[4]; $f.Places = $m.Numbers[1]; $f.Slices = $m.Numbers[2]; $f.Slots = $m.Slots
        [Collections.Generic.List[int]] $made = [Collections.Generic.List[int]]::new(); [int] $left = 17; while ($left -gt $rooms_) { $made.Add($rooms_ - 1); $left -= $rooms_ - 1 }; $made.Add($left); $f.Blocks = $made.ToArray(); return $f
    }
}
class SliceRun {
    [double] $Total; [double] $Busy; [double] $Copies; [double] $Made; [double] $Finished; [double] $WaitTile; [double] $WaitPlace; [double] $WaitCodes; [long] $Moved
    static [SliceRun] Feed([SliceForm] $f, [SliceSpeed] $s) {
        [SliceRun] $r = [SliceRun]::new(); [int] $sets16 = 4 * $f.Groups
        # batches of sums in the unit's order: tiles, pieces (0 for a strip of gate and up), which piece or slice, whether it is the last of its slice
        [Collections.Generic.List[int]] $tiles = [Collections.Generic.List[int]]::new(); [Collections.Generic.List[int]] $pieces = [Collections.Generic.List[int]]::new(); [Collections.Generic.List[int]] $of = [Collections.Generic.List[int]]::new(); [Collections.Generic.List[int]] $last = [Collections.Generic.List[int]]::new(); [Collections.Generic.List[int]] $upTo = [Collections.Generic.List[int]]::new()
        [int] $block = 0; [int] $from = 0; [int] $slice = 0
        for ([int] $p = 0; $p -le 17; $p++) {
            if ($p -lt 17) { for ([int] $c = 0; $c -lt 8; $c++) { $tiles.Add(8); $pieces.Add(0); $of.Add($p); $last.Add(0); $upTo.Add(0) } }
            if ($block -lt $f.Blocks.Length -and $p -eq $from + $f.Blocks[$block]) {
                for ([int] $t = 0; $t -lt 80; $t++) { [int] $left = $f.Blocks[$block]; [int] $at = $from; while ($left -gt 0) { [int] $n = [Math]::Min(5, $left); if ($left -in 6, 8) { $n = $left / 2 }; $left -= $n; $at += $n; $tiles.Add(2); $pieces.Add($n); $of.Add($slice); $last.Add($left ? 0 : 1); $upTo.Add($at) }; $slice++ }
                $from += $f.Blocks[$block]; $block++
            }
        }
        [int] $batches = $tiles.Count; [int] $sliceCount = $slice; [int] $jobs = 0; foreach ($n in $tiles) { $jobs += $n }
        [int[]] $batchOf = [int[]]::new($jobs); [int[]] $kindAt = [int[]]::new($jobs); [int[]] $endOf = [int[]]::new($batches); [int] $j = 0; [int] $gates = 0; [int] $downs = 0
        for ([int] $b = 0; $b -lt $batches; $b++) { for ([int] $n = 0; $n -lt $tiles[$b]; $n++) { $batchOf[$j] = $b; if ($pieces[$b]) { $kindAt[$j] = $downs++ } else { $kindAt[$j] = $gates++ }; $j++ }; $endOf[$b] = $j }
        [double] $a = $f.Deep ? 38.2 : 33.4; [double] $unitTile = $f.Groups * ($f.Deep ? $s.UnitDeep : $s.Unit); [int] $together = $f.Deep ? 2 : 1; [bool] $stream = $f.Slices -gt 0
        # what has happened so far
        [bool[]] $made_ = [bool[]]::new($jobs); [int[]] $done = [int[]]::new($batches); [int[]] $stripped = [int[]]::new(17 * $sets16); [int[]] $coded = [int[]]::new(17); [int[]] $sliceDone = [int[]]::new($sliceCount); [double[]] $sliceIn = [double[]]::new($sliceCount); [double[]] $sliceOut = [double[]]::new($sliceCount)
        for ([int] $i = 0; $i -lt $sliceCount; $i++) { $sliceIn[$i] = [double]::MaxValue; $sliceOut[$i] = [double]::MaxValue }
        [double[]] $pairIn = [double[]]::new($jobs / 2); for ([int] $i = 0; $i -lt $pairIn.Length; $i++) { $pairIn[$i] = [double]::MaxValue }
        [double[]] $groupIn = [double[]]::new($f.Groups); for ([int] $i = 0; $i -lt $f.Groups; $i++) { $groupIn[$i] = [double]::MaxValue }; [int[]] $groupDone = [int[]]::new($f.Groups)
        [int] $pairAsked = 0; [int] $sliceAsked = 0; [int] $sliceFreed = 0; [int] $groupAsked = 0; [int] $groupFreed = 0; [double] $copyFree = 0
        [double[]] $handFree = [double[]]::new(4); [int[]] $handDoes = [int[]]::new(4); [int[]] $handAt = [int[]]::new(4); [int] $make = 0; [int] $finish = 0; [int] $first = 0; [int] $firstDone = 0; [int] $finishBatch = 0
        [int] $multiplied = 0; [int] $gatesOver = 0; [int] $downsOver = 0; [int] $running = 0; [double] $unitFree = 0; [int] $items = $batches * $sets16; [int] $answered = 0; [double] $step = 50; [double] $now = 0
        while ($now -lt 60000000) {
            # copies, in the order of asking
            while ($groupAsked -lt $f.Groups -and ($groupAsked -lt $groupFreed + ($stream ? $f.Slots : $f.Groups))) { $copyFree = [Math]::Max($copyFree, $now) + 1310720 / $s.Copy + $s.Ask * ($stream ? 80 : 1); $groupIn[$groupAsked] = $copyFree; $groupAsked++; $r.Moved += 1310720 }
            while ($groupAsked -eq $f.Groups -and $pairAsked -lt $pairIn.Length -and ($pairAsked -lt $f.Ring -or ($made_[2 * ($pairAsked - $f.Ring)] -and $made_[2 * ($pairAsked - $f.Ring) + 1]))) {
                [int] $p_ = $pieces[$batchOf[2 * $pairAsked]]; [long] $size = $p_ ? 17408L * $p_ : 84992L; $copyFree = [Math]::Max($copyFree, $now) + $size / $s.Copy + $s.Ask; $pairIn[$pairAsked] = $copyFree; $pairAsked++; $r.Moved += $size
            }
            if ($stream) {
                while ($sliceFreed -lt $sliceCount -and $sliceOut[$sliceFreed] -le $now) { $sliceFreed++ }
                while ($firstDone -eq $sets16 -and $sliceAsked -lt $sliceCount -and $sliceAsked -lt $sliceFreed + $f.Slices -and ($sliceAsked -eq 0 -or $make -ge $gates / 17)) { $copyFree = [Math]::Max($copyFree, $now) + 16384.0 * $f.Groups / $s.Copy + $s.Ask; $sliceIn[$sliceAsked] = $copyFree; $sliceAsked++; $r.Moved += 16384 * $f.Groups }
            }
            # the unit: what it was at, then the next if its tiles are bytes, its place is free and its codes are there
            if ($running -and $unitFree -le $now) { for ([int] $i = 0; $i -lt $running; $i++) { if ($pieces[$batchOf[$multiplied + $i]]) { $downsOver++ } else { $gatesOver++ } }; $multiplied += $running; $running = 0 }
            if (!$running -and $multiplied -lt $jobs) {
                [int] $b = $batchOf[$multiplied]; [bool] $ready = $true; for ([int] $i = 0; $i -lt $together; $i++) { $ready = $ready -and $made_[$multiplied + $i] }
                [bool] $place = $b -lt $f.Places -or $done[$b - $f.Places] -eq $sets16; [bool] $codes = $pieces[$b] ? $coded[$upTo[$b] - 1] -eq $sets16 : $firstDone -eq $sets16
                if ($ready -and $place -and $codes) { [double] $long = $unitTile * $together * ($pieces[$b] ? 8 * $pieces[$b] / 40.0 : 1.0); $unitFree = $now + $long; $running = $together; $r.Busy += $long }
                elseif (!$codes) { $r.WaitCodes += $step } elseif (!$ready) { $r.WaitTile += $step } else { $r.WaitPlace += $step }
            }
            for ([int] $h = 0; $h -lt 4; $h++) {
                if ($handFree[$h] -gt $now) { continue }
                [int] $did = $handDoes[$h]; [int] $at_ = $handAt[$h]; $handDoes[$h] = 0
                if ($did -eq 1) { $made_[$at_] = $true }
                elseif ($did -eq 3) { $firstDone++; [int] $g = [Math]::Floor($at_ / 4.0); $groupDone[$g]++; while ($groupFreed -lt $f.Groups -and $groupDone[$groupFreed] -eq 4) { $groupFreed++ } }
                elseif ($did -eq 2) {
                    [int] $b = [Math]::Floor($at_ / [double] $sets16); [int] $w = $at_ % $sets16; $done[$b]++; $answered++
                    if (!$pieces[$b]) { [int] $q = 17 * $w + $of[$b]; if ($stripped[$q] -ge 100) { $coded[$of[$b]]++ } }
                    elseif ($stream) { [int] $i = $of[$b]; $sliceDone[$i]++; if ($last[$b] -and $done[$b] -eq $sets16) { $copyFree = [Math]::Max($copyFree, $now) + 16384.0 * $f.Groups / $s.Copy + $s.Ask; $sliceOut[$i] = $copyFree; $r.Moved += 16384 * $f.Groups } }
                }
                if ($first -lt $sets16) {
                    [int] $g = [Math]::Floor($first / 4.0); if ($groupIn[$g] -gt $now) { continue }
                    [double] $long = $s.Finish * ($stream ? 23520 : 20800); $handFree[$h] = $now + $long; $handDoes[$h] = 3; $handAt[$h] = $first++; $r.Finished += $long; continue
                }
                [bool] $canMake = $false
                if ($make -lt $jobs) { [int] $b = $batchOf[$make]; [int] $pair = [Math]::Floor($make / 2.0); [bool] $room = $f.Down ? ($pieces[$b] ? $kindAt[$make] -lt $downsOver + $f.Down : $kindAt[$make] -lt $gatesOver + $f.Bytes) : $make -lt $multiplied + $f.Bytes; $canMake = $room -and $pairIn[$pair] -le $now }
                [bool] $canFinish = $false; if ($finish -lt $items) { [int] $b = [Math]::Floor($finish / [double] $sets16); $canFinish = $multiplied -ge $endOf[$b] -and (!$stream -or !$pieces[$b] -or $sliceIn[$of[$b]] -le $now) }
                if ($canMake -and ($make -lt $multiplied + $f.Ahead -or !$canFinish)) {
                    [int] $p_ = $pieces[$batchOf[$make]]; [double] $long = $s.Make * (($p_ ? 8 * $p_ : 40) * $a + 145); $handFree[$h] = $now + $long; $handDoes[$h] = 1; $handAt[$h] = $make++; $r.Made += $long
                } elseif ($canFinish) {
                    [int] $b = [Math]::Floor($finish / [double] $sets16); [int] $w = $finish % $sets16; [double] $n = 47.0 * $pieces[$b]
                    if (!$pieces[$b]) { $n = $stream ? 434 : 386; [int] $q = 17 * $w + $of[$b]; $stripped[$q]++; if ($stripped[$q] -eq 8) { $stripped[$q] = 100; $n += 4044 } }
                    [double] $long = $s.Finish * $n; $handFree[$h] = $now + $long; $handDoes[$h] = 2; $handAt[$h] = $finish++; $r.Finished += $long
                }
            }
            if ($answered -eq $items -and $copyFree -le $now) { break }; $now += $step
        }
        $r.Total = $now + $s.Begin + ($stream ? 0 : $s.Finish * 2600 * $f.Groups); $r.Copies = $r.Moved / $s.Copy; return $r
    }
}
class SliceReport {
    static [string] $Culture = ''
    static [string] N([double] $v, [string] $how) { return $v.ToString($how, [Globalization.CultureInfo]::InvariantCulture) }
    static [void] Map([Collections.Generic.List[string]] $said, [SliceMap] $m) {
        $said.Add(''); $said.Add("$($m.Name), $(64 * $m.Groups) rows: $($m.Form); $([SliceReport]::N($m.Used(), 'N0')) bytes in use, $([SliceReport]::N([SliceMap]::Fast - $m.Used(), 'N0')) free")
        foreach ($one in $m.Rooms) { $said.Add("  $([SliceReport]::N($one.At, 'N0').PadLeft(10)) $([SliceReport]::N($one.Bytes, 'N0').PadLeft(10))  $($one.Unit ? 'unit' : '    ')  $($one.Name): $($one.Lives)") }
        foreach ($fault in $m.Wrong()) { $said.Add("  WRONG: $fault") }
    }
    static [string] Line([string] $name, [SliceRun] $r, [int] $g) { return "  $($name.PadRight(46)) $([SliceReport]::N($r.Total / 1e6, '0.00')) ms, $([SliceReport]::N($r.Total / 5e5 / $g, '0.00')) for 128 rows; unit at work $([SliceReport]::N(100 * $r.Busy / $r.Total, '0')) %, copies $([SliceReport]::N(100 * $r.Copies / $r.Total, '0')) %, hands $([SliceReport]::N(25 * ($r.Made + $r.Finished) / $r.Total, '0')) %; waits for tiles $([SliceReport]::N($r.WaitTile / 1e6, '0.00')), places $([SliceReport]::N($r.WaitPlace / 1e6, '0.00')), codes $([SliceReport]::N($r.WaitCodes / 1e6, '0.00'))" }
    # Three sets of costs that all give the four timed runs to 0.05 ms; what lies between their answers isn't known
    static [SliceSpeed[]] Speeds() {
        [SliceSpeed[]] $all = [SliceSpeed[]]::new(3); [double[]] $numbers = [double[]]@(2.4, 4.1, 1000, 700, 140000, 2.2, 3.3, 930, 800, 450000, 2.4, 2.9, 1000, 900, 368000)
        for ([int] $i = 0; $i -lt 3; $i++) { [SliceSpeed] $s = [SliceSpeed]::new(); $s.Make = $numbers[5 * $i]; $s.Finish = $numbers[5 * $i + 1]; $s.Unit = $numbers[5 * $i + 2]; $s.UnitDeep = $numbers[5 * $i + 3]; $s.Begin = $numbers[5 * $i + 4]; $all[$i] = $s }; return $all
    }
    static [void] Time([Collections.Generic.List[string]] $said, [string] $name, [SliceForm] $f) {
        [double] $low = 1e9; [double] $high = 0; [SliceRun] $one = $null; [SliceSpeed[]] $all = [SliceReport]::Speeds()
        for ([int] $i = 0; $i -lt $all.Length; $i++) { [SliceRun] $r = [SliceRun]::Feed($f, $all[$i]); $low = [Math]::Min($low, $r.Total); $high = [Math]::Max($high, $r.Total); if ($i -eq 0) { $one = $r } }
        $said.Add("  $($name.PadRight(62)) $([SliceReport]::N($low / 1e6, '0.00')) to $([SliceReport]::N($high / 1e6, '0.00')) ms; for 128 rows $([SliceReport]::N($low / 5e5 / $f.Groups, '0.00')) to $([SliceReport]::N($high / 5e5 / $f.Groups, '0.00')); copies $([SliceReport]::N(100 * $one.Copies / $one.Total, '0')) %, unit $([SliceReport]::N(100 * $one.Busy / $one.Total, '0')) %, hands $([SliceReport]::N(25 * ($one.Made + $one.Finished) / $one.Total, '0')) %")
    }
    static [SliceForm] Streamed([int] $g, [int] $rooms_, [int] $places, [int] $slices, [int] $gate, [int] $down) { return [SliceForm]::Of([SliceMap]::Feed($g, $rooms_, $places, $slices, $gate, $down)) }
    static [string[]] Times() {
        [Collections.Generic.List[string]] $said = [Collections.Generic.List[string]]::new()
        $said.Add('The line as it ran on the phone, 2.562, 3.928, 2.661 and 3.604 ms:')
        foreach ($deep in [bool[]]@($false, $true)) { foreach ($g in [int[]]@(1, 2)) { [SliceForm] $f = [SliceForm]::new(); $f.Groups = $g; $f.Deep = $deep; $f.Ahead = $g -eq 1 ? 4 : 6; [SliceReport]::Time($said, "$(64 * $g) rows, $($deep ? 64 : 32) outputs a pass", $f) } }
        $said.Add('x in slices, 64 outputs a pass, the form that fits:')
        foreach ($g in [int[]]@(1, 2, 3, 4, 5, 6, 7)) { [SliceMap] $m = [SliceMap]::BestFeed($g); [SliceReport]::Time($said, "$(64 * $g) rows, $($m.Form), x $($m.Rounds) times", [SliceForm]::Of($m)) }
        $said.Add('256 rows with other queues, whether they fit or not:')
        foreach ($rooms_ in [int[]]@(7, 5, 4, 3)) { [SliceReport]::Time($said, "$rooms_ rooms, 4 places, 8 slices, 6 + 4 tiles", [SliceReport]::Streamed(4, $rooms_, 4, 8, 6, 4)) }
        [SliceReport]::Time($said, '9 rooms, 2 places, 8 slices, 6 + 4 tiles', [SliceReport]::Streamed(4, 9, 2, 8, 6, 4)); [SliceReport]::Time($said, '9 rooms, 4 places, 4 slices, 6 + 4 tiles', [SliceReport]::Streamed(4, 9, 4, 4, 6, 4)); [SliceReport]::Time($said, '9 rooms, 4 places, 8 slices, 4 + 4 tiles', [SliceReport]::Streamed(4, 9, 4, 8, 4, 4)); [SliceReport]::Time($said, '9 rooms, 4 places, 8 slices, 4 + 2 tiles', [SliceReport]::Streamed(4, 9, 4, 8, 4, 2))
        [SliceForm] $one = [SliceReport]::Streamed(4, 9, 4, 8, 4, 4); $one.Bytes = 8; $one.Down = 0; [SliceReport]::Time($said, '9 rooms, 4 places, 8 slices, one ring of 8 tiles', $one)
        # the recurrent half by a straight line through its timed runs: nothing of it was acted out
        $said.Add('The recurrent half by a straight line (tables 0.944 and 1.348 ms, out_proj 0.609 and 1.007, the recurrence 0.906 and 1.657 beside the tables):')
        foreach ($g in [int[]]@(1, 2, 3, 4, 5, 6, 7, 8)) { [double] $tables = 0.54 + 0.404 * $g; [double] $out = 0.211 + 0.398 * $g; [double] $recur = 0.155 + 0.751 * $g; $said.Add("  $(64 * $g) rows: $([SliceReport]::N($tables + $recur, '0.00')) + $([SliceReport]::N($out, '0.00')) ms; for 128 rows $([SliceReport]::N(2 * ($tables + $recur + $out) / $g, '0.00'))") }
        return $said.ToArray()
    }
    static [string[]] Maps() {
        [Collections.Generic.List[string]] $said = [Collections.Generic.List[string]]::new()
        foreach ($g in [int[]]@(4, 5, 6, 7, 8)) { [SliceMap] $m = [SliceMap]::BestFeed($g); if ($null -eq $m) { $said.Add("feed-forward, $(64 * $g) rows: doesn't fit") } else { [SliceReport]::Map($said, $m) } }
        foreach ($eighths in [int[]]@(8, 5)) { foreach ($g in [int[]]@(4, 5, 6, 7, 8)) { [SliceMap] $m = [SliceMap]::BestTables($g, $eighths); if ($null -eq $m) { $said.Add("recurrent tables, $eighths eighths, $(64 * $g) rows: doesn't fit") } else { [SliceReport]::Map($said, $m) } } }
        foreach ($g in [int[]]@(4, 5, 6, 7, 8)) { [SliceMap] $m = [SliceMap]::BestOut($g); if ($null -eq $m) { $said.Add("out_proj, $(64 * $g) rows: doesn't fit") } else { [SliceReport]::Map($said, $m) } }
        return $said.ToArray()
    }
}