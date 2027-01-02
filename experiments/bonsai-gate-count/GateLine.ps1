# The recurrent half's line of work as events: one copy engine, one matrix unit, four hands, and the counters by which PSC's transfer/hexagon-kernels/bonsai/RecurLine.Program.ps1 hands out work. No chip, no numbers of the model: only what waits for what.
# README.md says which times are measured and which are guesses. Times in nanoseconds.
class LineForm {
    [int] $Groups = 1; [int] $Places = 32; [int] $Bytes = 8; [int] $Ring = 4; [int] $Slots = 4; [int] $Ahead = 4
    # how many heads later than its queries, keys and values the unit takes a head's gates: 0 is the order of today's record
    [int] $Lag = 0
    # 0 no recurrence; 1 the gate is finished, stored and read again; 2 the hand that has a head finishes its gates behind each value head's reads, and the gate is never stored; 3 the same, but while a gate's sums aren't there yet the hand makes tiles
    [int] $Gate = 0
    # a head's keys are one piece of work and each of its three value heads another, which any hand may take
    [bool] $Split = $false
    [double] $Wander = 0; [int] $Seed = 1
    # measured
    [long] $Open = 34100; [long] $Given = 34600; [long] $Dense = 10000; [long] $Pair = 1750; [long] $Make = 3280; [long] $Taps = 2310; [long] $Silu = 1640; [long] $Plain = 800; [long] $Tile = 1076
    # fitted
    [long] $Codes = 92000; [long] $Between = 230; [long] $Close = 18000
    # counted packets times a guess for each, or a guess
    [long] $Fades; [long] $Key; [long] $Value; [long] $After; [long] $Stored; [long] $Through; [long] $Copy = 3800; [long] $KeyUnit = 168; [long] $ValueUnit = 1008; [long] $Serve = 950
    # the phone's own times for $many times 64 rows, and the recurrence at $price nanoseconds a packet; $gates: packets for the four gate tiles of a value head and 64 rows with the reads multiplied in
    static [LineForm] For([int]$many, [double]$worth, [int]$gates, [bool]$recurrence) {
        [LineForm]$f = [LineForm]::new(); $f.Groups = $many; if ($many -eq 2) { $f.Given = 30300; $f.Make = 3610; $f.Taps = 4230; $f.Silu = 3000; $f.Plain = 1500; $f.Tile = 1948 }
        if ($recurrence) { $f.Make = 2905; $f.Taps = 2208; $f.Silu = 1567; if ($many -eq 2) { $f.Make = 2918; $f.Taps = 3743; $f.Silu = 2658 } }
        [double]$price = 2.6; $f.Fades = [long](7575 * $price); $f.Key = [long](2919 * $price); $f.Value = [long](1000 * $worth); $f.After = [long](439 * $price); $f.Stored = [long](1189 * $price); $f.Through = [long]($gates / 4 * $price); return $f
    }
}
class LineResult {
    [long] $Total; [long] $UnitTiles; [long] $UnitServes; [long] $WaitTile; [long] $WaitPlace; [long] $WaitCodes; [long] $Tail; [long] $HandMake; [long] $HandFinish; [long] $HandRecur; [long] $WaitUnit; [long] $WaitGate; [int] $GateWaits; [int] $GateTurns; [int] $MostPlaces; [bool] $Stuck
}
class LineRun {
    [LineForm] $F; [LineResult] $R; [Random] $Dice; [long] $Now
    # the counters
    [int] $NextMake = 3; [int] $NextFinish; [int] $NextUse; [int] $Arrived; [int] $Asked; [int] $Multiplied; [int] $Tiles = 515; [int] $CodesTaken; [int] $CodesMade; [bool] $Faded; [int] $Ended
    [bool[]] $Made; [bool[]] $Free; [bool[]] $Taken; [int[]] $Done; [bool[]] $Used; [int[]] $JobBlock; [bool[]] $JobGate; [int[]] $GateAt
    # the unit: what it does, until when; the tile whose sums are told later
    [long] $UnitEnd = -1; [int] $UnitTile = -1; [int] $UnitNext; [long] $UnitIdle; [long] $UnitFrom; [int] $Why = 1; [long] $TellAt = -1; [int] $TellTo; [bool] $Serving; [int[]] $Asks; [bool[]] $InServe
    # the engine
    [long] $CopyEnd = -1; [bool] $DenseDone; [bool] $GivenDone
    # a hand: what it does (0 nothing, 1 codes, 2 a tile, 3 finishing, 4 a step of a head, 5 waits for the unit, 6 waits for a gate's sums, 7 fade and rate), until when, with which tile; its head, and where it is in it
    [int[]] $Doing; [long[]] $HandEnd; [int[]] $HandTile; [int[]] $Head; [int[]] $At; [long[]] $Since; [Collections.Generic.Dictionary[int, int[]]] $Steps; [Collections.Generic.List[int]] $Ready; [int[]] $Parts
    LineRun([LineForm]$form) {
        $this.F = $form; $this.R = [LineResult]::new(); $this.Steps = [Collections.Generic.Dictionary[int, int[]]]::new(); $this.Ready = [Collections.Generic.List[int]]::new(); $this.Parts = [int[]]::new(17); $this.Dice = [Random]::new($form.Seed); [int]$n = $this.Tiles
        $this.Made = [bool[]]::new($n); $this.Free = [bool[]]::new($n + 64); $this.Taken = [bool[]]::new($n); $this.Done = [int[]]::new(17); $this.Used = [bool[]]::new(17); $this.Asks = [int[]]::new(4); $this.InServe = [bool[]]::new(4)
        $this.Doing = [int[]]::new(4); $this.HandEnd = [long[]]::new(4); $this.HandTile = [int[]]::new(4); $this.Head = [int[]]::new(4); $this.At = [int[]]::new(4); $this.Since = [long[]]::new(4); for ([int]$h = 0; $h -lt 4; $h++) { $this.Head[$h] = -1 }
        # the order of the unit's tiles: fade and rate, then heads, each 20 of queries, keys and values, and 12 gates of the head that is $Lag behind
        $this.JobBlock = [int[]]::new($n); $this.JobGate = [bool[]]::new($n); $this.GateAt = [int[]]::new(17); [int]$at_ = 3
        for ([int]$b = 1; $b -le 16 + $form.Lag; $b++) { if ($b -le 16) { for ([int]$i = 0; $i -lt 20; $i++) { $this.JobBlock[$at_] = $b; $at_++ } }; [int]$g = $b - $form.Lag; if ($g -ge 1) { $this.GateAt[$g] = $at_; for ([int]$i = 0; $i -lt 12; $i++) { $this.JobBlock[$at_] = $g; $this.JobGate[$at_] = $true; $at_++ } } }
    }
    hidden [long] About([long]$time) { if ($this.F.Wander -le 0) { return $time }; return [long]($time * (1.0 + $this.F.Wander * (2.0 * $this.Dice.NextDouble() - 1.0))) }
    # a place for sums is empty when the tile before in it was finished for all rows
    hidden [bool] Emptied([int]$tile) { if ($tile -lt $this.F.Places) { return $true }; return $this.Free[$tile - $this.F.Places] }
    hidden [int] Needed([int]$block) { if ($block -eq 0) { return 3 }; if ($this.F.Gate -ge 2) { return 20 }; return 32 }
    hidden [void] Start([int]$h, [int]$what, [long]$time) {
        [long]$it = $this.About($time); $this.Doing[$h] = $what; $this.HandEnd[$h] = $this.Now + $it; if ($what -ne 4 -or $this.At[$h] -eq 0) { $this.HandEnd[$h] += $this.F.Between }; if ($what -eq 2) { $this.R.HandMake += $it } elseif ($what -eq 3) { $this.R.HandFinish += $it } elseif ($what -ne 1) { $this.R.HandRecur += $it }
    }

    # ---- a hand looks for work, in the program's order
    hidden [bool] MakeOne([int]$h) {
        [int]$n = $this.NextMake; if ($n -ge $this.Tiles -or $this.Multiplied + $this.F.Bytes -le $n -or $this.Arrived -le (($n - 3) -shr 1) -or !$this.Emptied($n)) { return $false }
        $this.NextMake++; $this.HandTile[$h] = $n; $this.Start($h, 2, $this.F.Make); return $true
    }
    hidden [bool] FinishOne([int]$h) {
        while ($this.F.Gate -ge 2 -and $this.NextFinish -lt $this.Tiles -and $this.JobGate[$this.NextFinish]) { $this.NextFinish++ }
        [int]$n = $this.NextFinish; if ($n -ge $this.Tiles -or $this.Multiplied -le $n) { return $false }
        [int]$b = $this.JobBlock[$n]; if ($b -ge $this.F.Slots -and !$this.Used[$b - $this.F.Slots]) { return $false }
        $this.NextFinish++; $this.HandTile[$h] = $n; [long]$time = $this.F.Taps; if ($n -lt 3) { $time = $this.F.Plain } elseif ($this.JobGate[$n]) { $time = $this.F.Silu }; $this.Start($h, 3, $time); return $true
    }
    hidden [bool] UseOne([int]$h) {
        # a value head whose keys are through goes first, if a head is split among the hands
        if ($this.Ready.Count) { [int]$n = $this.Ready.get_Item(0); $this.Ready.RemoveAt(0); $this.Head[$h] = $n -shr 2; $this.Steps[$h] = $this.List($n -band 3); $this.At[$h] = 0; $this.Step($h); return $true }
        [int]$b = $this.NextUse; if ($b -gt 16 -or $this.Done[$b] -lt $this.Needed($b)) { return $false }; if ($b -and $this.F.Gate -and !$this.Faded) { return $false }
        $this.NextUse++; if (!$this.F.Gate) { $this.Used[$b] = $true; return $this.UseOne($h) }
        $this.Head[$h] = $b; if (!$b) { $this.Start($h, 7, $this.F.Fades * $this.F.Groups); return $true }
        [int]$what = 4; if ($this.F.Split) { $what = 3 }; $this.Steps[$h] = $this.List($what); $this.At[$h] = 0; $this.Step($h); return $true
    }
    # ---- the steps of a head: 1 its tables in or out, 2 keys, 3 the unit for them, 4 what comes before the unit, 5 the unit, 6 what comes behind it, 7 the gates of value head 0, 8 of 1, 9 of 2.  $what: 0 to 2 one value head, 3 the keys alone, 4 all of a head
    hidden [int[]] List([int]$what) {
        [Collections.Generic.List[int]]$l = [Collections.Generic.List[int]]::new(); if ($what -ne 3) { $l.Add(1) }
        for ([int]$g = 0; $g -lt $this.F.Groups; $g++) { if ($what -ge 3) { $l.Add(2); $l.Add(3) }; for ([int]$v = 0; $v -lt 3; $v++) { if ($what -eq 4 -or $what -eq $v) { $l.Add(4); $l.Add(5); $l.Add(6); $l.Add(7 + $v) } } }
        if ($what -ne 3) { $l.Add(1) }; return $l.ToArray()
    }
    hidden [int] Now_([int]$h) { [int[]]$l = $this.Steps[$h]; return $l[$this.At[$h]] }
    hidden [void] Step([int]$h) {
        [int]$s = $this.Now_($h); if ($s -eq 1) { [long]$c = $this.F.Copy; if ($this.F.Split) { $c = [long]($c / 3) }; $this.Start($h, 4, $c) } elseif ($s -eq 2) { $this.Start($h, 4, $this.F.Key) } elseif ($s -eq 3) { $this.Ask($h, 1) } elseif ($s -eq 4) { $this.Start($h, 4, $this.F.Value) }
        elseif ($s -eq 5) { $this.Ask($h, 2) } elseif ($s -eq 6) { $this.Start($h, 4, $this.F.After) } elseif ($this.F.Gate -eq 1) { $this.Start($h, 4, $this.F.Stored) } else { $this.Gates($h) }
    }
    hidden [void] Ask([int]$h, [int]$what) { $this.Asks[$h] = $what; $this.Doing[$h] = 5; $this.Since[$h] = $this.Now }
    # the first gate tile of the value head that this hand is at
    hidden [int] GateOf([int]$h) { return $this.GateAt[$this.Head[$h]] + 4 * ($this.Now_($h) - 7) }
    hidden [void] Gates([int]$h) {
        if ($this.Multiplied -ge $this.GateOf($h) + 4) { if ($this.Doing[$h] -ne 6) { $this.R.GateTurns++ }; $this.Start($h, 4, 4 * $this.F.Through); return }
        if ($this.Doing[$h] -ne 6) { $this.R.GateWaits++; $this.R.GateTurns++; $this.Doing[$h] = 6; $this.Since[$h] = $this.Now }
    }
    hidden [void] StepDone([int]$h) {
        [int]$at_ = $this.At[$h]; [int]$b = $this.Head[$h]; [int[]]$l = $this.Steps[$h]; [int]$s = $l[$at_]
        # the places of a value head's gates are empty once all rows are through
        if ($this.F.Gate -ge 2 -and $s -ge 7) { [bool]$last = $true; for ([int]$i = $at_ + 1; $i -lt $l.Length; $i++) { if ($l[$i] -eq $s) { $last = $false } }; if ($last) { [int]$g = $this.GateOf($h); for ([int]$i = 0; $i -lt 4; $i++) { $this.Free[$g + $i] = $true } } }
        if ($at_ -eq $l.Length - 1) { $this.ListDone($h, $b); return }; $this.At[$h] = $at_ + 1; $this.Step($h)
    }
    hidden [void] ListDone([int]$h, [int]$b) {
        $this.Head[$h] = -1; $this.Doing[$h] = 0; if ($this.F.Split) { [int[]]$l = $this.Steps[$h]; if ($l[0] -eq 2) { for ([int]$v = 0; $v -lt 3; $v++) { $this.Ready.Add(4 * $b + $v) }; return }; $this.Parts[$b]++; if ($this.Parts[$b] -lt 3) { return } }
        $this.Used[$b] = $true; $this.Ended++
    }
    hidden [void] Look([int]$h) {
        if ($this.Doing[$h] -eq 6) {
            if ($this.Multiplied -ge $this.GateOf($h) + 4) { $this.R.WaitGate += $this.Now - $this.Since[$h]; $this.Start($h, 4, 4 * $this.F.Through); return }
            if ($this.F.Gate -eq 3) { [long]$from = $this.Since[$h]; if ($this.MakeOne($h) -or $this.FinishOne($h)) { $this.R.WaitGate += $this.Now - $from; $this.Doing[$h] += 6 } }; return
        }
        if ($this.Doing[$h]) { return }
        if (!$this.GivenDone) { return }
        if ($this.CodesTaken -lt 4 * $this.F.Groups) { $this.CodesTaken++; $this.Start($h, 1, $this.F.Codes); return }
        if ($this.Multiplied + $this.F.Ahead -gt $this.NextMake) { if ($this.MakeOne($h)) { return } }
        if ($this.UseOne($h)) { return }; if ($this.CodesMade -ge 4 * $this.F.Groups -and $this.FinishOne($h)) { return }; $null = $this.MakeOne($h)
    }
    hidden [void] HandDone([int]$h) {
        [int]$what = $this.Doing[$h]; [int]$n = $this.HandTile[$h]
        if ($what -eq 4) { $this.StepDone($h); return }
        if ($what -ge 8) { if ($what -eq 8) { $this.Made[$n] = $true } else { $this.Free[$n] = $true; $this.Done[$this.JobBlock[$n]]++ }; $this.Doing[$h] = 6; $this.Since[$h] = $this.Now; return }
        $this.Doing[$h] = 0
        if ($what -eq 1) { $this.CodesMade++ } elseif ($what -eq 2) { $this.Made[$n] = $true } elseif ($what -eq 3) { $this.Free[$n] = $true; $this.Done[$this.JobBlock[$n]]++ } elseif ($what -eq 7) { $this.Faded = $true; $this.Used[0] = $true }
    }

    # ---- the unit: what the hands ask for first, all of them at once, then the next tile
    hidden [void] LookUnit() {
        if ($this.UnitEnd -ge 0) { return }; [long]$time = 0; for ([int]$h = 0; $h -lt 4; $h++) { if ($this.Asks[$h]) { $this.InServe[$h] = $true; if ($this.Asks[$h] -eq 1) { $time += $this.F.KeyUnit } else { $time += $this.F.ValueUnit } } }
        if ($time) { $this.Waited(); $this.Serving = $true; $this.UnitEnd = $this.Now + $this.F.Serve + $time; return }
        [int]$n = $this.UnitNext; if ($n -ge $this.Tiles) { return }; [int]$no = 0; if (!$this.Made[$n]) { $no = 1 } elseif (!$this.Emptied($n)) { $no = 2 } elseif ($this.CodesMade -lt 4 * $this.F.Groups) { $no = 3 }
        if ($no) { $this.Why = $no; return }; $this.Waited(); $this.UnitTile = $n; $this.UnitNext++; $this.UnitEnd = $this.Now + $this.About($this.F.Tile)
        # that the tile before is done is told after this one's first eight sets
        if ($this.TellTo -gt $this.Multiplied) { $this.TellAt = $this.Now + [long]($this.F.Tile / 5 / $this.F.Groups) }
    }
    hidden [void] Waited() { $this.UnitFrom = $this.Now; [long]$w = $this.Now - $this.UnitIdle; if ($this.Why -eq 1) { $this.R.WaitTile += $w } elseif ($this.Why -eq 2) { $this.R.WaitPlace += $w } else { $this.R.WaitCodes += $w } }
    hidden [void] UnitDone() {
        if ($this.Serving) { $this.R.UnitServes += $this.Now - $this.UnitFrom; for ([int]$h = 0; $h -lt 4; $h++) { if ($this.InServe[$h]) { $this.InServe[$h] = $false; $this.Asks[$h] = 0; $this.R.WaitUnit += $this.Now - $this.Since[$h]; $this.Doing[$h] = 0; $this.StepDone($h) } }; $this.Serving = $false }
        else { $this.R.UnitTiles += $this.Now - $this.UnitFrom; $this.TellTo = $this.UnitTile + 1 }
        $this.UnitEnd = -1; $this.UnitIdle = $this.Now
    }
    hidden [void] LookCopies() {
        if ($this.CopyEnd -ge 0 -or !$this.DenseDone -or $this.Asked -ge 256) { return }; [int]$old = 2 * ($this.Asked - $this.F.Ring) + 3; if ($old -ge 3 -and (!$this.Made[$old] -or !$this.Made[$old + 1])) { return }
        $this.Asked++; $this.CopyEnd = $this.Now + $this.F.Pair
    }

    # ---- from event to event
    [LineResult] Go() {
        $this.Now = 0; $this.UnitIdle = 0; [long]$began = $this.F.Open; $this.Now = $began; $this.UnitIdle = $began + $this.F.Given * $this.F.Groups; $this.CopyEnd = $this.UnitIdle; [int]$turns = 0
        while ($true) {
            # everybody looks, until nobody finds anything
            if ($this.GivenDone) { $this.LookCopies(); $this.LookUnit(); for ([int]$h = 0; $h -lt 4; $h++) { $this.Look($h) }; $this.LookUnit() }
            [int]$full = 0; for ([int]$t = [Math]::Max(0, $this.UnitNext - $this.F.Places); $t -lt $this.UnitNext; $t++) { if (!$this.Free[$t]) { $full++ } }; if ($full -gt $this.R.MostPlaces) { $this.R.MostPlaces = $full }
            [long]$next = [long]::MaxValue; if ($this.CopyEnd -ge 0) { $next = $this.CopyEnd }; if ($this.UnitEnd -ge 0 -and $this.UnitEnd -lt $next) { $next = $this.UnitEnd }; if ($this.TellAt -ge 0 -and $this.TellAt -lt $next) { $next = $this.TellAt }
            for ([int]$h = 0; $h -lt 4; $h++) { [int]$d = $this.Doing[$h]; if ($d -and $d -ne 5 -and $d -ne 6 -and $this.HandEnd[$h] -lt $next) { $next = $this.HandEnd[$h] } }
            # the unit stands and has nothing to do: then it tells at once
            if ($this.UnitEnd -lt 0 -and $this.TellTo -gt $this.Multiplied -and $this.TellAt -lt 0) { $this.Multiplied = $this.TellTo; continue }
            if ($next -eq [long]::MaxValue) { break }; $this.Now = $next; $turns++; if ($turns -gt 1000000) { break }
            if ($this.TellAt -eq $next) { $this.TellAt = -1; $this.Multiplied = $this.TellTo }
            if ($this.UnitEnd -eq $next) { if ($this.TellAt -ge 0) { $this.Multiplied = $this.TellTo; $this.TellAt = -1 }; $this.UnitDone() }
            if ($this.CopyEnd -eq $next) { $this.CopyEnd = -1; if (!$this.GivenDone) { $this.GivenDone = $true; $this.CopyEnd = $this.Now + $this.F.Dense } elseif (!$this.DenseDone) { $this.DenseDone = $true; for ([int]$t = 0; $t -lt 3; $t++) { $this.Made[$t] = $true } } else { $this.Arrived++ } }
            for ([int]$h = 0; $h -lt 4; $h++) { [int]$d = $this.Doing[$h]; if ($d -and $d -ne 5 -and $d -ne 6 -and $this.HandEnd[$h] -eq $next) { $this.HandDone($h) } }
        }
        $this.R.Total = $this.Now + $this.F.Close; $this.R.Tail = $this.Now - $this.UnitIdle; [bool]$all = $this.UnitNext -eq $this.Tiles -and $this.NextUse -eq 17; if ($this.F.Gate) { $all = $all -and $this.Ended -eq 16 }; $this.R.Stuck = !$all; return $this.R
    }
}
class LineTable {
    # the middle one of $runs runs whose times wander by a quarter, each run with dice of its own
    static [LineResult] Middle([LineForm]$form, [int]$runs) {
        [Collections.Generic.List[LineResult]]$all = [Collections.Generic.List[LineResult]]::new(); [Collections.Generic.List[long]]$times = [Collections.Generic.List[long]]::new()
        for ([int]$i = 1; $i -le $runs; $i++) { $form.Seed = $i; $form.Wander = 0.25; [LineResult]$r = [LineRun]::new($form).Go(); if ($r.Stuck) { return $r }; $all.Add($r); $times.Add($r.Total) }
        $times.Sort(); [long]$mid = $times.get_Item($runs -shr 1); for ([int]$i = 0; $i -lt $runs; $i++) { if ($all.get_Item($i).Total -eq $mid) { return $all.get_Item($i) } }; return $all.get_Item(0)
    }
    hidden static [string] Us([long]$time) { return ($time / 1000.0).ToString('0', [Globalization.CultureInfo]::InvariantCulture) }
    static [string] Line([string]$name, [LineForm]$form, [int]$runs) {
        [LineResult]$r = [LineTable]::Middle($form, $runs); [string]$stuck = ''; if ($r.Stuck) { $stuck = ' STUCK' }
        return '| ' + $name + ' | ' + [LineTable]::Us($r.Total) + $stuck + ' | ' + [LineTable]::Us($r.UnitTiles + $r.UnitServes) + ' | ' + [LineTable]::Us($r.WaitTile + $r.WaitCodes) + ' | ' + [LineTable]::Us($r.UnitServes) + ', tail ' + [LineTable]::Us($r.Tail) + ' | ' + [LineTable]::Us($r.HandMake / 4) + '+' + [LineTable]::Us($r.HandFinish / 4) + '+' + [LineTable]::Us($r.HandRecur / 4) + ' | ' + [LineTable]::Us($r.WaitUnit / 4) + ' | ' + [LineTable]::Us($r.WaitGate / 4) + ' | ' + $r.GateWaits + ' of ' + $r.GateTurns + ' | ' + $r.MostPlaces + ' |'
    }
    hidden static [string] Kind([LineForm]$f) { if ($f.Gate -eq 1) { return 'stored' }; if ($f.Gate -eq 2) { return 'through' }; return 'through, the hand works on meanwhile' }
    hidden static [string] Split([LineForm]$f) { if ($f.Split) { return ', value heads apart' }; return ', a whole head a hand' }
    static [string[]] All([int]$runs, [int]$gates) {
        [Collections.Generic.List[string]]$out = [Collections.Generic.List[string]]::new()
        for ([int]$g = 1; $g -le 2; $g++) {
            $out.Add(''); $out.Add('' + (64 * $g) + ' rows'); $out.Add('| form | call, us | unit at work | unit waits for bytes or codes | unit for the recurrence, tail | a hand: making + finishing + blocks | a hand waits for the unit | for a gate | gates not there yet | most places |'); $out.Add('|---|---|---|---|---|---|---|---|---|---|')
            [LineForm]$f = [LineForm]::For($g, 14.2, $gates, $false); $out.Add([LineTable]::Line('tables alone', $f, $runs))
            foreach ($price in [double[]](14.2, 60)) { foreach ($one in [int[]](1000, 1002, 2000, 2002, 2003, 11000, 21000, 31000, 11002, 21002, 31002, 12002, 22002, 32002)) {
                $f = [LineForm]::For($g, $price, $gates, $true); [int]$small = [int][Math]::Floor($one / 10000); if ($small % 2) { $f.Bytes = 4 }; if ($small -ge 2) { $f.Slots = 2 }; $f.Gate = [int][Math]::Floor($one / 1000) % 10; $f.Lag = [int][Math]::Floor($one / 100) % 10; if ($one % 2) { $f.Places = 64 }; $f.Split = $one % 10 -ge 2
                $out.Add([LineTable]::Line('' + $price.ToString([Globalization.CultureInfo]::InvariantCulture) + ' us, gate ' + [LineTable]::Kind($f) + ', ' + $f.Bytes + ' tiles, ' + $f.Slots + ' blocks, ' + $f.Places + ' places' + [LineTable]::Split($f), $f, $runs))
            } }
        }
        return $out.ToArray()
    }
}
