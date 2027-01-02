# Where everything of a layer of Bonsai 2.5 27B stands in 8 MiB of fast memory with 64 to 512 rows a pass, x coming in and going out by slices. README.md. Plain types only; Get-Slices.ps1 compiles this with PSC and calls it.
#
# The layout of x in main memory is what makes its copies plain: 80 strips of 64 columns, in a strip all rows of the pass, 64 int32 each. So 64 rows of a strip are 16,384 bytes in one piece, and a strip of 256 rows is 65,536.
class SliceRoom {
    [string] $Name; [long] $At; [long] $Bytes; [bool] $Early; [bool] $Late; [bool] $Unit; [string] $Lives
    # $Early: holds something while x becomes codes; $Late: and afterwards. $Unit: the matrix unit reads or writes it
    SliceRoom([string] $name, [long] $bytes, [bool] $early, [bool] $late, [bool] $unit, [string] $lives) { $this.Name = $name; $this.At = -1; $this.Bytes = $bytes; $this.Early = $early; $this.Late = $late; $this.Unit = $unit; $this.Lives = $lives }
}
class SliceMap {
    static [long] $Page = 4194304; static [long] $Fast = 8388608; static [long] $XBytes = 1310720
    [string] $Name; [int] $Groups; [int] $Rounds; [int] $Slots; [string] $Form; [int[]] $Numbers; [Collections.Generic.List[SliceRoom]] $Rooms
    SliceMap([string] $name, [int] $groups) { $this.Name = $name; $this.Groups = $groups; $this.Rooms = [Collections.Generic.List[SliceRoom]]::new() }
    static [long] Up([long] $n) { return ($n + 2047) -band -2048L }
    # $low from the bottom up, $high from the top down, both with what the unit names in one step; $live and then $free in between, and these may lie across the page. Then x for its norm, 64 rows a slot, where nothing stands yet.
    hidden [void] Place([SliceRoom[]] $low, [SliceRoom[]] $live, [SliceRoom[]] $free, [SliceRoom[]] $high) {
        [long] $at = 0; [long] $open = 0
        foreach ($one in $low) { $one.At = $at; $at += [SliceMap]::Up($one.Bytes); $this.Rooms.Add($one) }; foreach ($one in $live) { $one.At = $at; $at += [SliceMap]::Up($one.Bytes); $this.Rooms.Add($one) }; $open = $at
        foreach ($one in $free) { $one.At = $at; $at += [SliceMap]::Up($one.Bytes); $this.Rooms.Add($one) }
        [long] $top = [SliceMap]::Fast; foreach ($one in $high) { $top -= [SliceMap]::Up($one.Bytes); $one.At = $top; $this.Rooms.Add($one) }
        # a room of the unit's in between that would lie across the page stands behind it
        foreach ($one in $free) { if ($one.Unit -and $one.At -lt [SliceMap]::Page -and $one.At + $one.Bytes -gt [SliceMap]::Page) { [long] $by = [SliceMap]::Page - $one.At; foreach ($other in $free) { if ($other.At -ge $one.At) { $other.At += $by } } } }
        $this.Slots = [Math]::Min($this.Groups, [int][Math]::Floor(([SliceMap]::Fast - $open) / [double] [SliceMap]::XBytes))
        [SliceRoom] $x = [SliceRoom]::new("x for its norm, $($this.Slots) slots of 64 rows", $this.Slots * [SliceMap]::XBytes, $true, $false, $false, 'in, normed by the hands, gone before the first sums'); $x.At = $open; $this.Rooms.Add($x)
    }
    # The feed-forward half. $rooms for pieces of down's codes, $places for sums, $slices of x by columns. Down is done in rounds of $rooms - 1 pieces, the last one of $rooms; x goes through once a round.
    # Two rings of weights as bytes: a multiply names weights and codes at once, and no phone has shown yet that the two may lie in different pages.
    static [SliceMap] Feed([int] $g, [int] $rooms_, [int] $places, [int] $slices, [int] $gate, [int] $down, [int] $bytes) {
        [SliceMap] $m = [SliceMap]::new('feed-forward', $g); $m.Rounds = 1 + [int][Math]::Ceiling((17 - $rooms_) / [double]($rooms_ - 1)); $m.Numbers = [int[]]@($rooms_, $places, $slices, $gate, $down, $bytes); $m.Form = "$rooms_ rooms, $places places, $slices slices, $gate + $down tiles, products of $(8 * $bytes) bits"
        $m.Place([SliceRoom[]]@([SliceRoom]::new("gate and up as bytes, $gate tiles", 163840L * $gate, $true, $true, $true, 'until multiplied by all rows'), [SliceRoom]::new('codes of x', 327680L * $g, $true, $true, $true, 'from the norm until the last tile of gate and up')),
            [SliceRoom[]]@([SliceRoom]::new('weights, 2 bits, 4 batches', 348160, $true, $true, $false, 'from the copy until bytes'), [SliceRoom]::new('small tables', 53248, $true, $true, $false, 'the whole call'), [SliceRoom]::new('hands'' own rows', 163840, $true, $true, $false, 'the whole call'),
                [SliceRoom]::new('output tables and rests', 36864, $true, $true, $false, 'with their tile'), [SliceRoom]::new('what down''s sums are worth', 5120L * $g, $true, $true, $false, 'a round')),
            [SliceRoom[]]@([SliceRoom]::new("sums, $places places", 40960L * $places * $g, $false, $true, $true, 'until finished'), [SliceRoom]::new("SiLU(gate) up in $(8 * $bytes) bits, 2 pieces", 131072L * $bytes * $g, $false, $true, $false, 'until the piece is codes'),
                [SliceRoom]::new("x by 64 columns, $slices slices", 16384L * $slices * $g, $false, $true, $false, 'in, a round''s sums added, out')),
            [SliceRoom[]]@([SliceRoom]::new("down as bytes, $down tiles", 163840L * $down, $false, $true, $true, 'until multiplied by all rows'), [SliceRoom]::new("codes for down, $rooms_ pieces", 65536L * $rooms_ * $g, $false, $true, $true, 'until their round is multiplied')))
        return $m
    }
    # A recurrent layer's tables with the recurrence. Finished rows as half floats, which is how the recurrence takes them (board 393, B1). $eighths of a block that are kept: 8, or 5 where the gate is multiplied in and never stored (C3)
    static [SliceMap] Tables([int] $g, [int] $blocks, [int] $places, [int] $eighths) {
        [SliceMap] $m = [SliceMap]::new('recurrent: tables and recurrence', $g); $m.Rounds = 0; $m.Form = "$blocks blocks of $eighths eighths, $places places"
        $m.Place([SliceRoom[]]@([SliceRoom]::new('tiles as bytes, 8', 1310720, $true, $true, $true, 'until multiplied by all rows'), [SliceRoom]::new('codes of x', 327680L * $g, $true, $true, $true, 'from the norm until the last tile')),
            [SliceRoom[]]@([SliceRoom]::new('weights, 2 bits, 4 pairs', 344064, $true, $true, $false, 'from the copy until bytes'), [SliceRoom]::new('small tables and coefficients', 36864, $true, $true, $false, 'the whole call'), [SliceRoom]::new('rows'' factors', 2304 + 24576L * $g, $true, $true, $false, 'the whole call'),
                [SliceRoom]::new('the filter''s last rows', 122880, $true, $true, $false, 'from call to call'), [SliceRoom]::new('hands'' own rows', 163840, $true, $true, $false, 'the whole call')),
            [SliceRoom[]]@([SliceRoom]::new("sums, $places places", 6144L * $places * $g, $false, $true, $true, 'until finished')),
            [SliceRoom[]]@([SliceRoom]::new('the recurrence''s rooms, 4', 1245184, $false, $true, $true, 'a key head and its three tables'), [SliceRoom]::new("finished rows, $blocks blocks", 16384L * $eighths * $blocks * $g, $false, $true, $true, 'until a hand has taken them through the recurrence')))
        return $m
    }
    # out_proj behind it as a call of its own. Both halves of a tile one behind the other, so x goes through once; the inputs come in by 64 rows of 1,024 and go as codes
    static [SliceMap] Out([int] $g, [int] $places, [int] $slices) {
        [SliceMap] $m = [SliceMap]::new('recurrent: out_proj', $g); $m.Rounds = 1; $m.Form = "$places places, $slices slices"
        $m.Place([SliceRoom[]]@([SliceRoom]::new('jobs as bytes, 8', 786432, $true, $true, $true, 'until multiplied by all rows'), [SliceRoom]::new('codes', 393216L * $g, $true, $true, $true, 'from the transform until the last tile')),
            [SliceRoom[]]@([SliceRoom]::new('weights, 2 bits, 4 batches', 208896, $true, $true, $false, 'from the copy until bytes'), [SliceRoom]::new('small tables, output tables, rests', 32768, $true, $true, $false, 'the whole call'), [SliceRoom]::new('what sums are worth', 8192L * $g, $true, $true, $false, 'the whole call'),
                [SliceRoom]::new('hands'' own rows', 163840, $true, $true, $false, 'the whole call')),
            [SliceRoom[]]@([SliceRoom]::new("x by 64 columns, $slices slices", 16384L * $slices * $g, $false, $true, $false, 'in, sums added, out')), [SliceRoom[]]@([SliceRoom]::new("sums, $places places", 24576L * $places * $g, $false, $true, $true, 'until added')))
        return $m
    }
    # bytes that are in use at once, and what is free
    [long] Used() { [long] $sum = 0; foreach ($one in $this.Rooms) { if ($one.Late) { $sum += [SliceMap]::Up($one.Bytes) } }; return $sum }
    # What is wrong with it, nothing if it holds: two rooms in one place at one time, a room outside, a room of the unit's that doesn't begin at a multiple of 2,048 or lies across a page. In such a room every read starts at a multiple of its
    # own size, two tiles at most, so none goes over a page either.
    [string[]] Wrong() {
        [Collections.Generic.List[string]] $said = [Collections.Generic.List[string]]::new(); if ($this.Slots -lt 1) { $said.Add('no slot for x') }
        for ([int] $i = 0; $i -lt $this.Rooms.Count; $i++) {
            [SliceRoom] $a = $this.Rooms[$i]; if ($a.At -lt 0 -or $a.At + $a.Bytes -gt [SliceMap]::Fast) { $said.Add("$($a.Name) lies outside") }
            if ($a.Unit -and ($a.At % 2048)) { $said.Add("$($a.Name) begins at $($a.At)") }; if ($a.Unit -and $a.At -lt [SliceMap]::Page -and $a.At + $a.Bytes -gt [SliceMap]::Page) { $said.Add("$($a.Name) lies across the page") }
            for ([int] $j = $i + 1; $j -lt $this.Rooms.Count; $j++) { [SliceRoom] $b = $this.Rooms[$j]; if ($a.At -lt $b.At + $b.Bytes -and $b.At -lt $a.At + $a.Bytes -and (($a.Early -and $b.Early) -or ($a.Late -and $b.Late))) { $said.Add("$($a.Name) and $($b.Name) in one place") } }
        }
        return $said.ToArray()
    }
    # The form for so many rows that fits and lets x through least often, then with the most room for queues; nothing if none fits
    static [SliceMap] BestFeed([int] $g) {
        # four tiles of down and four places first: with two of either the unit stands still more often than another way of x costs (Slices.Count.ps1)
        foreach ($down in [int[]]@(4, 2)) { foreach ($bytes in [int[]]@(4, 2)) { foreach ($places in [int[]]@(4, 2)) { foreach ($rooms_ in [int[]]@(9, 7, 6, 5, 4, 3)) { foreach ($gate in [int[]]@(6, 4)) { foreach ($slices in [int[]]@(8, 4)) { [SliceMap] $m = [SliceMap]::Feed($g, $rooms_, $places, $slices, $gate, $down, $bytes); if (!$m.Wrong().Length) { return $m } } } } } } }; return $null
    }
    static [SliceMap] BestTables([int] $g, [int] $eighths) {
        foreach ($blocks in [int[]]@(4, 2)) { foreach ($places in [int[]]@(32, 16)) { [SliceMap] $m = [SliceMap]::Tables($g, $blocks, $places, $eighths); if (!$m.Wrong().Length) { return $m } } }; return $null
    }
    static [SliceMap] BestOut([int] $g) {
        foreach ($places in [int[]]@(4, 2)) { foreach ($slices in [int[]]@(8, 4)) { [SliceMap] $m = [SliceMap]::Out($g, $places, $slices); if (!$m.Wrong().Length) { return $m } } }; return $null
    }
}
