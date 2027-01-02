# What the steps of the one-call programs are written with: a program is a class that stands on this one. PSC compiles it (README.md, "Nothing runs as a script"); it is never dot-sourced into a build.
# Its short words put one or a few steps into the list K. A program sets Words, the record's words by name, Room, a hand's room, StandAt, room of 8,192 bytes for the stand-ins, and LongAt, theirs for long sums, before it uses what needs them.
# Registers that hold all through: r18 fast memory, r20 to r23 as the program says, r23 the record. With Emulate: for QEMU, which has no matrix unit, no copies, no fast memory and no QuRT. Stall: the copies stop after 100. Late: the engine
# of the copies stands still now and then.
class StepProgram {
    [StepList]$K = [StepList]::new('call'); [Collections.Generic.List[hashtable]]$Parts = [Collections.Generic.List[hashtable]]::new(); [Collections.Generic.List[hashtable]]$Wired = [Collections.Generic.List[hashtable]]::new(); [int]$Multiplies
    [hashtable]$Words; [hashtable]$Room; [long]$StandAt; [long]$LongAt; [int]$Apart = 64; [bool]$Emulate; [bool]$Stall; [bool]$Late
    hidden [StepList]$Before; hidden [string]$PartName = ''; hidden [string]$PartMode = ''; hidden [int]$Turn; hidden [int]$Waiting; hidden [int]$WaitBy; hidden [int]$WaitAt
    StepProgram([bool]$Emulate, [bool]$Stall, [bool]$Late) { $this.Emulate = $Emulate; $this.Stall = $Stall; $this.Late = $Late }
    [void] Imm([int]$r, [long]$v) { $this.K.Imm($r, $v) }
    [void] Mov([int]$d, [int]$from) { $this.K.I('addi', $d, $from, 0) }
    [void] Mov([int]$d, [int]$from, [int]$by) { $this.K.I('addi', $d, $from, $by) }
    [void] Sum([int]$d, [int]$a, [int]$b) { $this.K.R3('add', $d, $a, $b) }
    # r{d} = r{a} + a number; r15 is lost where both are the same
    [void] Put([int]$d, [int]$a, [long]$v) { [int]$t = $d -eq $a ? 15 : $d; $this.Imm($t, $v); $this.Sum($d, $a, $t) }
    [void] Times([int]$d, [int]$a, [long]$v) { $this.Imm(15, $v); $this.K.R3('mpyi', $d, $a, 15) }
    [void] Left([int]$d, [int]$a, [int]$n) { $this.K.I('asl-i', $d, $a, $n) }
    [void] Get([int]$d, [int]$a, [int]$o) { $this.K.Load('load', $d, $a, $o) }
    [void] Keep([int]$t, [int]$a, [int]$o) { $this.K.Store('store', $t, $a, $o) }
    [void] Label([string]$n) { $this.K.Label($n) }
    [void] Goto([string]$n) { $this.K.R3('eq', 0, 0, 0); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    # signed; the numbers' own register is r14
    [void] IfMore([int]$a, [int]$b, [string]$n) { $this.K.R3('gt', 0, $a, $b); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    [void] IfMoreThan([int]$a, [long]$v, [string]$n) { $this.Imm(14, $v); $this.IfMore($a, 14, $n) }
    [void] IfIs([int]$a, [long]$v, [string]$n) { $this.Imm(14, $v); $this.K.R3('eq', 0, $a, 14); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    [void] Call([string]$n) { $this.K.Steps.Add(@{ Op = 'call-direct'; Label = "call_$n" }) }
    [void] System([int]$n) { $this.K.Steps.Add(@{ Op = 'trap0'; i = $n }) }
    [void] Import([string]$n) { $this.K.Steps.Add(@{ Op = 'got-call'; Import = $n; d = 14 }) }
    [void] Tell() { $this.K.Op('syncht') }
    [void] Breathe() { if ($this.Emulate) { $this.Imm(6, 124); $this.System(1) } else { $this.K.Steps.Add(@{ Op = 'pause'; i = 8 }) } }
    # What the matrix unit reads or writes at once: $many places from $at in fast memory on, $apart bytes from one to the next, $reach bytes each. A tile off a multiple of 2,048, or a read that goes over a page of 4 MiB, faults on the phone
    # and nowhere else (the recurrence's first run there, 2027-01-02), so a program says its places and isn't built with a wrong one.
    [void] Matrix([string]$what, [long]$at_, [long]$apart_, [int]$many, [long]$reach) {
        for ([int]$n = 0; $n -lt $many; $n++) { [long]$from = $at_ + $n * $apart_; if ($from % 2048 -ne 0) { throw "$what stands at $from, off a multiple of 2,048." }; if (($from -shr 22) -ne (($from + $reach - 1) -shr 22)) { throw "$what from $from on goes over a page of 4 MiB." } }
    }
    # a part of its own behind the job; what stands in $mode is how its steps go into packets
    [void] Open([string]$name, [string]$mode) { if ($this.PartName) { throw "$name begins inside $($this.PartName)." }; $this.Before = $this.K; $this.PartName = $name; $this.PartMode = $mode; $this.K = [StepList]::new('call'); $this.Label($name) }
    [void] Close() { $this.Parts.Add(@{ Name = $this.PartName; Mode = $this.PartMode; Steps = $this.K.Steps.ToArray() }); $this.K = $this.Before; $this.PartName = '' }
    # a part that is one of PSC's kernels
    [void] Kernel([string]$name, [string]$mode, [hashtable[]]$steps) { [Collections.Generic.List[hashtable]]$all = [Collections.Generic.List[hashtable]]::new(); $all.Add(@{ Op = 'label'; Name = "call_$name" }); $all.AddRange($steps); $this.Parts.Add(@{ Name = $name; Mode = $mode; Steps = $all.ToArray() }) }
    # Waiting: [string]$to = $this.Look(); what jumps to $to once it may go on; $this.Or('out'). Or ends the call, by word Quit and label out, when another thread has given up or this one has waited too long. What is to be done meanwhile
    # stands between $this.Else() and Or. OrHand is a hand's: meanwhile it takes whatever work is ready. r0, r6, r7, r14 and r15 are lost besides what the test takes.
    [string] Look() { [int]$n = $this.Turn; $this.Waiting = $n; $this.Turn = $n + 1; $this.WaitAt = 0; $this.Imm(8, 0); $this.Label("look$n"); return "seen$n" }
    [void] Else() { $this.WaitBy = 23; $this.WaitAt = 408; $this.Keep(8, 23, 408) }
    [void] OrHand([string]$out) { $this.WaitBy = 19; $this.WaitAt = [int]$this.Room.Look; $this.Keep(8, 19, $this.WaitAt); $this.Meanwhile(); $this.Or($out) }
    [void] Meanwhile() { $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(0, 2, 0); $this.Call('fold_some') }
    [void] Or([string]$out) {
        [int]$n = $this.Waiting; if ($this.WaitAt) { $this.Get(8, $this.WaitBy, $this.WaitAt) }
        $this.Get(7, 23, [int]$this.Words.Quit); $this.Imm(14, 0); $this.K.R3('eq', 0, 7, 14); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_on$n" }); $this.Goto($out); $this.Label("on$n")
        if (!$this.Emulate -or $this.Stall) { $this.Mov(8, 8, 1); $this.Imm(14, $this.Stall ? 300000 : 33554432); $this.K.R3('gt', 0, 14, 8); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_still$n" }); $this.Imm(7, $n + 1); $this.Keep(7, 23, [int]$this.Words.Quit); $this.Label("still$n") }
        $this.Breathe(); $this.Goto("look$n"); $this.Label("seen$n")
    }
    # the least of the four hands' words at $o in r{d}; r14 is lost
    [void] Least([int]$d, [int]$o) { $this.Get($d, 23, [int]$this.Words.Hands + $o); for ([int]$w = 1; $w -le 3; $w++) { $this.Get(14, 23, [int]$this.Words.Hands + 128 * $w + $o); $this.K.R3('min', $d, $d, 14) } }
    [void] Clock() { $this.K.Steps.Add(@{ Op = 'hwticks'; d = 12 }) }
    # around a part: r9 stands in record word 412 while it runs
    # what lies between two timed parts goes into the eighth word; 500 holds when the last one ended. r12 to r14 are lost
    [void] Since() { $this.Clock(); $this.Keep(12, 23, 412); $this.Get(13, 23, 500); $this.K.R3('sub', 12, 12, 13); $this.Get(13, 23, [int]$this.Words.Ticks + 28); $this.Sum(12, 12, 13); $this.Keep(12, 23, [int]$this.Words.Ticks + 28) }
    [void] Spent([int]$o) { $this.Clock(); $this.Keep(12, 23, 500); $this.Get(13, 23, 412); $this.K.R3('sub', 12, 12, 13); $this.Get(13, 23, $o); $this.Sum(12, 12, 13); $this.Keep(12, 23, $o) }
    # the ninth word: from the call's first tick to here; the tenth: from the last timed part's end to the call's last tick
    [void] Opened() { $this.Clock(); $this.Keep(12, 23, 500); $this.K.Load('load-d', 2, 23, 0); $this.K.R3('sub', 2, 12, 2); $this.Keep(2, 23, [int]$this.Words.Ticks + 32) }
    [void] Closing() { $this.Clock(); $this.Get(13, 23, 500); $this.K.R3('sub', 12, 12, 13); $this.Keep(12, 23, [int]$this.Words.Ticks + 36) }
    # where a label stands, for QuRT; filled in when the library is laid out
    [void] Far([int]$d, [string]$to) { $this.Wired.Add(@{ At = $this.K.Steps.Count; To = "call_$to" }); $this.K.Steps.Add(@{ Op = 'add-pc'; d = $d; i = 0 }); $this.K.Steps.Add(@{ Op = 'lo'; x = 15; i = 0 }); $this.K.Steps.Add(@{ Op = 'hi'; x = 15; i = 0 }); $this.Sum($d, $d, 15) }
    [void] Lock([bool]$take) { if (!$this.Emulate) { $this.Imm(0, $take ? 1 : 3); $this.Imm(5, 0); $this.System(0x55) } }
    [void] Send([int]$descriptor, [int]$bytes) { $this.Imm(3, $bytes); $this.Put(1, 23, [int]$this.Words.Descriptors + $this.Apart * $descriptor); $this.Call('send') }
    # a descriptor's done bit in r{d}; the line is thrown out of the cache first, because the engine writes past it
    [void] Done([int]$d, [int]$a) { if (!$this.Emulate) { $this.K.Steps.Add(@{ Op = 'dmpoll'; d = 0 }); $this.K.Steps.Add(@{ Op = 'dcinva'; s = $a }); $this.K.Op('syncht') }; $this.Get($d, $a, 4); $this.K.I('lsr-i', $d, $d, 31) }
    # A job on the matrix unit, after New-DownloopLibrary.ps1's pass, which has run on the phone: four blocks of 32 inputs add up, then low and high bytes of the sums go out. Two sets a turn, the second with its planes the
    # other way round, so that each of the unit's two column tables is loaded once for both; and a set's second store doesn't keep the sums, which empties them (../ring-stream/New-ReadoutLibrary.ps1, form 5).
    # That a job's planes are there is told while the next job runs, after its first eight sets, because the unit would stand still until then. Before the thread waits for anything, and before the unit does something else, it calls settle.
    # r0 sets of a tile, r1 tiles, r12 weights, r9 planes, r{$codes} codes, each group's r{$stride} bytes behind the one before; r16 jobs that are done. Keeps r16 to r27, but r{$codes} goes on with the groups.
    [void] With([int]$r, [int]$by) { $this.K.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
    [void] Sets([string]$name) { # Every step of an address stands in the packet of the instruction that used it, so a multiply is one packet and two sets are 15. The thread gets fewer packets a second while the four hands work than alone.
        $this.K.Loop(0, 0, $name)
        foreach ($turn_ in [int[]]@(0, 1)) {
            for ([int]$b = 0; $b -le 3; $b++) { $this.With(10, 2048); $this.With(12, 256); $this.K.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $this.Multiplies += 1 }
            $this.With(9, $turn_ ? -2048 : 2048); $this.K.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 9; t = 28 }); $this.K.Steps.Add(@{ Op = 'bias-mxmem2'; s = ($turn_ ? 8 : 7) }); $this.With(9, 4096); $this.K.Steps.Add(@{ Op = 'mxmem-after-ub'; s = 9; t = 28 })
        }
        $this.K.Op('endloop0') }
    [void] Tiles([int]$codes, [long]$columns) { $this.Tiles($codes, $columns, 1, 25) }
    [void] Tiles([int]$codes, [long]$columns, [int]$groups, [int]$stride) { if ($this.Emulate) {
            $this.Keep(0, 23, [int]$this.Words.Stood); $this.Keep(1, 23, [int]$this.Words.Stood + 4); $this.Keep(12, 23, [int]$this.Words.Stood + 8); $this.Keep($codes, 23, [int]$this.Words.Stood + 12); $this.Call('settle')
            for ([int]$g = 0; $g -le ($groups - 1); $g++) {
                if ($g) { $this.Get(1, 23, [int]$this.Words.Stood + 12); $this.Sum(1, 1, $stride); $this.Keep(1, 23, [int]$this.Words.Stood + 12); $this.Get(12, 23, [int]$this.Words.Stood + 8) }; $this.Get(1, 23, [int]$this.Words.Stood + 4)
                $this.Label("small_tile$g"); $this.Keep(1, 23, [int]$this.Words.Left); $this.Get(10, 23, [int]$this.Words.Stood + 12); $this.Get(7, 23, [int]$this.Words.Stood); $this.Label("set$g"); $this.Call('stand'); $this.Put(10, 10, 8192); $this.Put(12, 12, 1024); $this.Put(9, 9, 4096); $this.Mov(7, 7, -1); $this.IfMoreThan(7, 0, "set$g"); $this.Get(1, 23, [int]$this.Words.Left); $this.Mov(1, 1, -1); $this.IfMoreThan(1, 0, "small_tile$g")
            }; return
        }
        $this.K.I('lsr-i', 15, 0, 1); $this.Mov(6, 1); if ($groups -gt 1) { $this.Mov(4, 12) }; $this.Imm(11, 31); $this.Imm(13, 128); $this.Imm(28, 0); $this.K.Imm(7, $columns); $this.Sum(7, 7, 18); $this.Mov(8, 7); $this.Mov(7, 7, 256); $this.K.Op('mxclracc'); $this.K.Steps.Add(@{ Op = 'bias-mxmem2'; s = 8 })
        $this.Mov(10, $codes); $this.Imm(0, 4); $this.Sets('first_sets'); $this.Get(1, 23, [int]$this.Words.Ends); $this.Get(5, 1, -2048); $this.Get(5, 1, -4096); $this.Tell(); $this.Keep(16, 23, [int]$this.Words.Multiplied)
        $this.Mov(0, 15, -4); $this.IfMoreThan(0, 0, 'more_sets'); $this.Goto('tile_over'); $this.Label('more_sets'); $this.Sets('rest_sets'); $this.Label('tile_over'); $this.Mov(0, 15); $this.Mov(1, 6, -1); $this.IfMoreThan(1, 0, 'more_tiles'); $this.Goto('tiles_over')
        $this.Label('more_tiles'); $this.K.Loop(1, 1, 'small_tile0'); $this.Mov(10, $codes); $this.Sets('set0'); $this.K.Op('endloop1'); $this.Label('tiles_over')
        for ([int]$g = 1; $g -lt $groups; $g++) { $this.Sum($codes, $codes, $stride); $this.Mov(12, 4); $this.Mov(1, 6); $this.K.Loop(1, 1, "small_tile$g"); $this.Mov(10, $codes); $this.Sets("set$g"); $this.K.Op('endloop1') } }
    # The same for long sums: r2 sets add up before the unit is read, and then three planes go out, 6,144 bytes for 64 rows by 32 outputs (PSC's SumKernels). r0 sets of a tile, a multiple of r2, and r2 of 8.
    [void] LongRoom() { $this.Put(5, 23, $this.LongAt) }
    # two sets, r0 times
    [void] Adds([string]$name) { $this.K.Loop(0, 0, $name); for ([int]$b = 0; $b -le 7; $b++) { $this.With(10, 2048); $this.With(12, 256); $this.K.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $this.Multiplies += 1 }; $this.K.Op('endloop0') }
    [void] Read() { foreach ($table in [int[]]@(7, 15, 8)) { $this.With(9, 2048); $this.K.Steps.Add(@{ Op = ($table -eq 8 ? 'mxmem-after-ub' : 'mxmem-after-retain-ub'); s = 9; t = 28 }); $this.K.Steps.Add(@{ Op = 'bias-mxmem2'; s = $table }) } }
    [void] LongTiles([int]$codes, [long]$columns) { $this.LongTiles($codes, $columns, 1, 25) }
    [void] LongTiles([int]$codes, [long]$columns, [int]$groups, [int]$stride) { if ($this.Emulate) {
            $this.LongRoom(); foreach ($one in [int[][]]@([int[]]@(0, 0), [int[]]@(1, 4), [int[]]@(12, 8), [int[]]@($codes, 12), [int[]]@(2, 16), [int[]]@(9, 20))) { $this.Keep($one[0], 5, $one[1]) }; $this.Call('settle')
            for ([int]$g = 0; $g -le ($groups - 1); $g++) {
                $this.LongRoom(); if ($g) { $this.Get(1, 5, 12); $this.Sum(1, 1, $stride); $this.Keep(1, 5, 12) }; $this.Get(1, 5, 8); $this.Keep(1, 5, 24); $this.Get(1, 5, 4); $this.Keep(1, 5, 28)
                $this.Label("long_tile$g"); $this.LongRoom(); $this.Get(1, 5, 12); $this.Keep(1, 5, 32); $this.Get(1, 5, 0); $this.Keep(1, 5, 36)
                $this.Label("long_span$g"); $this.LongRoom(); $this.Get(1, 5, 16); $this.Keep(1, 5, 40); $this.Call('stand_zero')
                $this.Label("long_set$g"); $this.LongRoom(); $this.Get(10, 5, 32); $this.Get(12, 5, 24); $this.Put(9, 5, 128); $this.Call('stand'); $this.Call('stand_add'); $this.LongRoom(); $this.Get(1, 5, 32); $this.Put(1, 1, 8192); $this.Keep(1, 5, 32); $this.Get(1, 5, 24); $this.Put(1, 1, 1024); $this.Keep(1, 5, 24); $this.Get(1, 5, 40); $this.Mov(1, 1, -1); $this.Keep(1, 5, 40); $this.IfMoreThan(1, 0, "long_set$g")
                $this.Call('stand_out'); $this.LongRoom(); $this.Get(1, 5, 36); $this.Get(2, 5, 16); $this.K.R3('sub', 1, 1, 2); $this.Keep(1, 5, 36); $this.IfMoreThan(1, 0, "long_span$g"); $this.Get(1, 5, 28); $this.Mov(1, 1, -1); $this.Keep(1, 5, 28); $this.IfMoreThan(1, 0, "long_tile$g")
            }; $this.LongRoom(); $this.Get(9, 5, 20); return
        }
        # r3 spans of a tile, r2 pairs of sets of a span, r4 the weights, r6 the tiles
        $this.Imm(3, 1); $this.Label('spans_known'); $this.K.R3('mpyi', 5, 3, 2); $this.IfMore(0, 5, 'span_more'); $this.Goto('spans_all'); $this.Label('span_more'); $this.Mov(3, 3, 1); $this.Goto('spans_known'); $this.Label('spans_all'); $this.K.I('lsr-i', 2, 2, 1); $this.Mov(6, 1); $this.Mov(4, 12)
        $this.Imm(11, 31); $this.Imm(13, 128); $this.Imm(28, 0); $this.K.Imm(7, $columns); $this.Sum(7, 7, 18); $this.Mov(8, 7); $this.Mov(15, 7, 512); $this.Mov(7, 7, 256); $this.K.Op('mxclracc'); $this.K.Steps.Add(@{ Op = 'bias-mxmem2'; s = 8 })
        $this.Mov(10, $codes); $this.Imm(0, 4); $this.Adds('long_first'); $this.Get(1, 23, [int]$this.Words.Ends); $this.Get(5, 1, -2048); $this.Get(5, 1, -4096); $this.Tell(); $this.Keep(16, 23, [int]$this.Words.Multiplied); $this.Mov(0, 2, -4); $this.IfMoreThan(0, 0, 'long_more'); $this.Goto('long_read'); $this.Label('long_more'); $this.Adds('long_rest'); $this.Label('long_read'); $this.Read()
        $this.Mov(1, 3, -1); $this.IfMoreThan(1, 0, 'long_spans'); $this.Goto('long_tiled'); $this.Label('long_spans'); $this.K.Loop(1, 1, 'long_span'); $this.Mov(0, 2); $this.Adds('long_adds'); $this.Read(); $this.K.Op('endloop1'); $this.Label('long_tiled')
        for ([int]$g = 0; $g -lt $groups; $g++) {
            if ($g) { $this.Sum($codes, $codes, $stride); $this.Mov(12, 4); $this.Mov(5, 6) } else { $this.Mov(5, 6, -1); $this.IfMoreThan(5, 0, 'long_tile0'); $this.Goto('long_done0') }
            $this.Label("long_tile$g"); $this.Mov(10, $codes); $this.K.Loop(1, 3, "long_span$g"); $this.Mov(0, 2); $this.Adds("long_adds$g"); $this.Read(); $this.K.Op('endloop1'); $this.Mov(5, 5, -1); $this.IfMoreThan(5, 0, "long_tile$g"); $this.Label("long_done$g")
        } }
    [void] AddLongStandParts() { # the stand-in for long sums: 16 times four rows of 32 int32 at 128 + 4,096 behind $longAt; a set's two planes at 128 are added, and then three planes go out to where word 20 says, 6,144 bytes further each time
        $this.Open('stand_zero', 'Group'); $this.Put(1, 23, $this.LongAt + 4224); $this.Imm(2, 64); $this.K.R3('vxor', 0, 0, 0); $this.K.Loop(0, 2, 'zero'); $this.K.Store('vstore', 0, 1, 0); $this.Mov(1, 1, 128); $this.K.Op('endloop0'); $this.K.Op('return'); $this.Close()
        $this.Open('stand_add', 'Group'); $this.Put(1, 23, $this.LongAt + 128); $this.Put(2, 1, 2048); $this.Put(3, 23, $this.LongAt + 4224); $this.Imm(4, 16); $this.Imm(5, 0x00010001); $this.K.R2('vsplat', 30, 5); $this.K.Loop(0, 4, 'add')
            $this.K.Load('vload', 0, 1, 0); $this.K.Load('vload', 1, 2, 0); $this.K.R3('vshuffe-b', 2, 1, 0); $this.K.R3('vshuffo-b', 3, 1, 0); for ([int]$r = 0; $r -le 3; $r++) { $this.K.Load('vload', (4 + ([int[]]@(0, 2, 1, 3))[$r]), 3, (128 * $r)) }
            $this.K.R3('vmpy-acc-ww-h-h', 4, 2, 30); $this.K.R3('vmpy-acc-ww-h-h', 6, 3, 30); for ([int]$r = 0; $r -le 3; $r++) { $this.K.Store('vstore', (4 + ([int[]]@(0, 2, 1, 3))[$r]), 3, (128 * $r)) }; $this.Mov(1, 1, 128); $this.Mov(2, 2, 128); $this.Mov(3, 3, 512); $this.K.Op('endloop0'); $this.K.Op('return'); $this.Close()
        $this.Open('stand_out', 'Group'); $this.Put(5, 23, $this.LongAt); $this.Get(1, 5, 20); $this.Put(2, 1, 6144); $this.Keep(2, 5, 20); $this.Put(2, 1, 2048); $this.Put(4, 1, 4096); $this.Put(3, 23, $this.LongAt + 4224); $this.Imm(6, 16); $this.K.Loop(0, 6, 'out')
            for ([int]$r = 0; $r -le 3; $r++) { $this.K.Load('vload', $r, 3, (128 * $r)) }; $this.K.R3('vshuffe-b', 4, 1, 0); $this.K.R3('vshuffo-b', 5, 1, 0); $this.K.R3('vshuffe-b', 6, 3, 2); $this.K.R3('vshuffo-b', 7, 3, 2)
            $this.K.R3('vshuffe-h', 8, 6, 4); $this.K.R3('vshuffe-h', 9, 7, 5); $this.K.R3('vshuffo-h', 10, 6, 4); $this.K.Store('vstore', 8, 1, 0); $this.K.Store('vstore', 9, 2, 0); $this.K.Store('vstore', 10, 4, 0); foreach ($p in [int[]]@(1, 2, 4)) { $this.Mov($p, $p, 128) }; $this.Mov(3, 3, 512); $this.K.Op('endloop0'); $this.K.Op('return'); $this.Close() }
    [void] AddSettlePart() { $this.Open('settle', 'Group'); $this.Get(1, 23, [int]$this.Words.Ends); if (!$this.Emulate) { $this.Get(5, 1, -2048); $this.Get(5, 1, -4096) }; $this.Tell(); $this.Keep(16, 23, [int]$this.Words.Multiplied); $this.K.Op('return'); $this.Close() }
    [void] AddSendPart() { # copies: r10 from, r11 to, r3 bytes, r1 the descriptor. One chain, in the order of asking
        $this.Open('send', 'Plain'); $this.Imm(5, 0); $this.Keep(5, 1, 0); if (!$this.Emulate) { $this.Imm(5, 0x30000000L); $this.K.R3('or', 3, 3, 5) }; $this.Keep(3, 1, 4); $this.Keep(10, 1, 8); $this.Keep(11, 1, 12)
            if (!$this.Emulate) { $this.K.Steps.Add(@{ Op = 'dccleana'; s = 1 }) }; $this.K.Op('syncht'); if (!$this.Emulate) { $this.K.Steps.Add(@{ Op = 'release-at'; s = 1 }) }
            $this.Get(5, 23, [int]$this.Words.Started); $this.IfMoreThan(5, 0, 'link'); if ($this.Emulate) { $this.Keep(1, 23, [int]$this.Words.Head); $this.K.Op('syncht') } else { $this.K.Steps.Add(@{ Op = 'dmstart'; s = 1 }) }; $this.Imm(5, 1); $this.Keep(5, 23, [int]$this.Words.Started); $this.Goto('sent')
            $this.Label('link'); $this.Get(5, 23, [int]$this.Words.Tail); if ($this.Emulate) { $this.Keep(1, 5, 0) } else { $this.K.Steps.Add(@{ Op = 'dmlink'; s = 5; t = 1 }); $this.K.Steps.Add(@{ Op = 'dmpoll'; d = 0 }) }
            $this.Label('sent'); $this.Keep(1, 23, [int]$this.Words.Tail); $this.K.Op('return'); $this.Close() }
    [void] AddDigestParts() { # 32 lanes that every vector goes through: h = h ^ v, then xorshift and a constant; at the end eight lanes at a time go into one, so 16 bytes stand there eight times. Nothing when
        # the input does not ask for it.
        $this.Open('digest_new', 'Group'); $this.Get(1, 23, [int]$this.Words.Wants); $this.IfMoreThan(1, 0, 'digest_do'); $this.K.Op('return'); $this.Label('digest_do'); $this.Imm(1, 0x6A09E667); $this.K.R2('vsplat', 0, 1); $this.Put(1, 19, [int]$this.Room.Digest); $this.K.Store('vstore', 0, 1, 0); $this.K.Op('return'); $this.Close()
        $this.Open('digest', 'Group'); $this.Get(4, 23, [int]$this.Words.Wants); $this.IfMoreThan(4, 0, 'digesting'); $this.K.Op('return'); $this.Label('digesting'); $this.Put(4, 19, [int]$this.Room.Digest); $this.K.Load('vload', 0, 4, 0); $this.Imm(5, 13); $this.Imm(6, 17); $this.Imm(7, 5); $this.Imm(8, 0x3C6EF372); $this.K.R2('vsplat', 3, 8); $this.K.Loop(1, 1, 'pieces'); $this.Mov(9, 0); $this.K.Loop(0, 2, 'vectors')
            $this.K.Load('vload', 1, 9, 0); $this.Mov(9, 9, 128); $this.K.R3('vxor', 0, 0, 1); $this.K.R3('vasl-w', 2, 0, 5); $this.K.R3('vxor', 0, 0, 2); $this.K.R3('vlsr-uw', 2, 0, 6); $this.K.R3('vxor', 0, 0, 2); $this.K.R3('vasl-w', 2, 0, 7); $this.K.R3('vxor', 0, 0, 2); $this.K.R3('vadd-w', 0, 0, 3); $this.K.Op('endloop0')
            $this.Sum(0, 0, 3); $this.K.Op('endloop1'); $this.K.Store('vstore', 0, 4, 0); $this.K.Op('return'); $this.Close()
        $this.Open('digest_out', 'Group'); $this.Get(4, 23, [int]$this.Words.Wants); $this.IfMoreThan(4, 0, 'digested'); $this.K.Op('return'); $this.Label('digested'); $this.Put(4, 19, [int]$this.Room.Digest); $this.K.Load('vload', 0, 4, 0); [RowKernels]::Fold($this.K, 'vxor', 0, 1, 16); $this.Left(1, 0, 9); $this.Put(2, 23, 4096); $this.Sum(1, 1, 2); $this.Left(2, 20, 7); $this.Sum(1, 1, 2); $this.K.Store('vstore', 0, 1, 0); $this.K.Op('return'); $this.Close() }
    # with -Emulate: the matrix unit's sums, and the engine for the copies
    [void] AddStandParts() { # what the matrix unit leaves of 128 inputs: for 64 rows and 32 outputs the sum of weight times code, low bytes and high bytes. r10 codes, r12 weights, r9 sums; keeps those and r7, r16 to r27
        $this.Open('stand', 'Group'); $this.Put(1, 23, $this.StandAt); $this.Mov(2, 12); $this.Imm(3, 0xAAAAAAAAL); $this.K.R2('vsplat', 30, 3); $this.Imm(3, 0x03030303); $this.K.R2('vsplat', 31, 3); $this.Imm(3, 8); $this.K.Loop(0, 3, 'open')
            # weights as t + 2, a vector for each four inputs
            $this.K.Load('vload', 0, 2, 0); $this.K.R3('vxor', 0, 0, 30); $this.K.R3('vand', 1, 0, 31); $this.K.Store('vstore', 1, 1, 0); for ([int]$q = 1; $q -le 3; $q++) { $this.Imm(4, 2 * $q); $this.K.R3('vlsr-uw', 1, 0, 4); $this.K.R3('vand', 1, 1, 31); $this.K.Store('vstore', 1, 1, 128 * $q) }; $this.Mov(1, 1, 512); $this.Mov(2, 2, 128); $this.K.Op('endloop0')
            $this.Mov(5, 10); $this.Mov(6, 9); $this.Put(8, 9, 2048); $this.Imm(4, 16); $this.K.Loop(1, 4, 'rows')
            for ([int]$r = 0; $r -le 3; $r++) { $this.K.R3('vxor', (8 + $r), (8 + $r), (8 + $r)); $this.K.R3('vxor', (12 + $r), (12 + $r), (12 + $r)) }; $this.Put(1, 23, $this.StandAt); $this.Mov(2, 5); $this.Imm(3, 4); $this.K.R3('vxor', 24, 24, 24); $this.Imm(13, 0x01010101); $this.K.Loop(0, 3, 'blocks')
            $this.K.Load('vload', 16, 2, 0); $this.K.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13)
            for ([int]$i = 0; $i -le 7; $i++) { $this.K.Load('vload', 16, 1, 128 * $i); for ([int]$r = 0; $r -le 3; $r++) { $this.Get(11, 2, 32 * $r + 4 * $i); $this.K.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }
            $this.Put(1, 1, 1024); $this.Put(2, 2, 2048); $this.K.Op('endloop0')
            # less twice the codes' sum, which the weights' 2 added: eight lanes a row
            $this.Put(1, 23, $this.StandAt + 4096); $this.K.Store('vstore', 24, 1, 0)
            for ([int]$r = 0; $r -le 3; $r++) { $this.Get(2, 1, 32 * $r); for ([int]$i = 1; $i -le 7; $i++) { $this.Get(3, 1, 32 * $r + 4 * $i); $this.Sum(2, 2, 3) }; $this.Left(2, 2, 1); $this.K.R2('vsplat', 16, 2); $this.K.R3('vsub-w', (8 + $r), (8 + $r), 16) }
            $this.Imm(3, 255); $this.K.R2('vsplat', 20, 3); $this.K.R3('vxor', 21, 21, 21); $this.K.R3('vxor', 22, 22, 22)
            for ([int]$r = 0; $r -le 3; $r++) { $this.Imm(3, 8 * $r); $this.K.R3('vand', 16, (8 + $r), 20); $this.K.R3('vasl-w', 16, 16, 3); $this.K.R3('vor', 21, 21, 16); $this.Imm(3, 8); $this.K.R3('vlsr-uw', 16, (8 + $r), 3); $this.K.R3('vand', 16, 16, 20); $this.Imm(3, 8 * $r); $this.K.R3('vasl-w', 16, 16, 3); $this.K.R3('vor', 22, 22, 16) }
            $this.K.Store('vstore', 21, 6, 0); $this.K.Store('vstore', 22, 8, 0); $this.Mov(5, 5, 128); $this.Mov(6, 6, 128); $this.Mov(8, 8, 128); $this.K.Op('endloop1'); $this.K.Op('return'); $this.Close()
        # the copies, by a thread of their own: one descriptor after the other, at its own pace
        $this.Open('engine', 'Plain'); $this.Label('idle'); $this.Breathe(); $this.Get(1, 23, [int]$this.Words.Finish); $this.IfMoreThan(1, 0, 'halt'); $this.Get(1, 23, [int]$this.Words.Started); $this.IfMoreThan(1, 0, 'begin'); $this.Goto('idle'); $this.Label('begin'); $this.Get(16, 23, [int]$this.Words.Head); $this.Imm(17, 0); $this.Imm(18, 0)
            $this.Label('one'); if ($this.Stall) { $this.Mov(17, 17, 1); $this.IfMoreThan(17, 100, 'stalled') }; $this.K.Op('syncht'); $this.Get(2, 16, 4); $this.K.I('lsr-i', 3, 2, 7); $this.Get(4, 16, 8); $this.Get(5, 16, 12); $this.K.Loop(0, 3, 'carry'); $this.K.Load('vload', 0, 4, 0); $this.K.Store('vstore', 0, 5, 0); $this.Mov(4, 4, 128); $this.Mov(5, 5, 128); $this.K.Op('endloop0'); $this.Tell(); $this.Imm(3, 0x80000000L); $this.K.R3('or', 2, 2, 3); $this.Keep(2, 16, 4)
            if ($this.Late) { $this.K.Op('syncht'); $this.Mov(18, 18, 1); $this.Imm(3, 15); $this.K.R3('and', 3, 18, 3); $this.IfIs(3, 0, 'late'); $this.Goto('prompt'); $this.Label('late'); $this.Imm(19, 20000); $this.Label('later'); $this.Breathe(); $this.Mov(19, 19, -1); $this.IfMoreThan(19, 0, 'later'); $this.Label('prompt') }
            $this.Label('behind'); $this.Get(1, 16, 0); $this.Imm(14, 0); $this.K.R3('gtu', 0, 1, 14); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_more' }); $this.Get(1, 23, [int]$this.Words.Finish); $this.IfMoreThan(1, 0, 'halt'); $this.Breathe(); $this.Goto('behind'); $this.Label('more'); $this.Mov(16, 1); $this.Goto('one')
            if ($this.Stall) { $this.Label('stalled'); $this.Breathe(); $this.Get(1, 23, [int]$this.Words.Finish); $this.IfMoreThan(1, 0, 'halt'); $this.Goto('stalled') }
            $this.Label('halt'); $this.Imm(1, 2); $this.Keep(1, 23, [int]$this.Words.Finish); $this.Imm(0, 0); $this.Imm(6, 93); $this.System(1); $this.Close() }
    # The matrix unit's products of numbers by numbers for the heads, PairKernels.Product: 64 rows' scores and reads; with -Emulate the same bytes by vectors, with 32,768 bytes of scratch at $spare from r18 on
    [void] AddPairParts([long]$spare) {
        [int[]]$eight = [int[]]@(0, 2048, 4096, 6144, 8192, 10240, 12288, 14336); [int[]]$four = [int[]]@(0, 2048, 4096, 6144); [int[]]$values = [int[]]@(0, 2048, 32768, 34816)
        if ($this.Emulate) { $this.Pair('unit_score', $eight, $eight, 16384, $spare); $this.Pair('unit_read', $four, $values, 8192, $spare); return }
        $this.Kernel('unit_score', 'Plain', [PairKernels]::Product('unit_score', $eight, $eight, 16384, 16384)); $this.Kernel('unit_read', 'Plain', [PairKernels]::Product('unit_read', $four, $values, 8192, 16384))
    }
    hidden [void] Pair([string]$name_, [int[]]$from_, [int[]]$by_, [int]$act_, [long]$spare) {
        $this.Open($name_, 'Group')
            # the same bytes as PairKernels.Product leaves: first each row's inputs four by four, then 32 outputs of four rows at a time
            $this.Put(4, 18, $spare); $this.Imm(7, 0x80808080L); $this.K.R2('vsplat', 30, 7); $this.Imm(7, 255); $this.K.R2('vsplat', 31, 7)
            foreach ($plane in [int[]]@(0, 1)) { foreach ($block in $from_) { $this.Put(5, 0, $block + $plane * $act_); $this.Imm(6, 16); $this.K.Loop(1, 6, "${name_}_turn$plane-$block"); for ([int]$row = 0; $row -le 3; $row++) { $this.Imm(6, 8); $this.Mov(8, 5); $this.K.Loop(0, 6, "${name_}_gather$plane-$block-$row"); for ([int]$i = 0; $i -le 3; $i++) { $this.K.Load('load-ub', (10 + $i), 8, (4 * $i + $row)) }; for ([int]$i = 1; $i -le 3; $i++) { $this.Left(10 + $i, 10 + $i, 8 * $i); $this.K.R3('or', 10, 10, (10 + $i)) }; $this.Keep(10, 4, 0); $this.Mov(4, 4, 4); $this.Mov(8, 8, 16); $this.K.Op('endloop0') }; $this.Mov(5, 5, 128); $this.K.Op('endloop1') } }
            [int]$tile_ = 0
            # byte of the rows and byte of the columns by turns
            foreach ($sum_ in [int[][]]@([int[]]@(0, 0), [int[]]@(1, 0, 0, 1), [int[]]@(1, 1))) {
                [int]$bytes_ = $tile_ -eq 6 ? 2 : 3
                foreach ($half in [int[]]@(0, 1)) {
                    $this.Put(9, 18, $spare); $this.Put(8, 2, 2048 * ($tile_ + 8 * $half)); $this.Imm(6, 16); $this.K.Loop(1, 6, "${name_}_four$tile_-$half"); for ([int]$v = 0; $v -le 7; $v++) { $this.K.R3('vxor', $v, $v, $v) }
                    for ([int]$one = 0; $one -lt $sum_.Length; $one += 2) { for ([int]$b = 0; $b -lt $from_.Length; $b++) {
                        $this.Put(10, 1, $by_[$b] + 16384 * $sum_[$one + 1] + 1024 * $half); $this.Put(11, 9, 2048 * ($b + $from_.Length * $sum_[$one]))
                        for ([int]$i = 0; $i -le 7; $i++) { $this.K.Load('vload', 8, 10, 0); $this.Mov(10, 10, 128); $this.K.R3('vxor', 8, 8, 30); for ([int]$row = 0; $row -le 3; $row++) { $this.Get(12, 11, 32 * $row + 4 * $i); $this.K.R3('vrmpy-acc-uw-ub-ub', $row, 8, 12); $this.K.R3('vrmpy-acc-uw-ub-ub', (4 + $row), 30, 12) } }
                    } }
                    for ([int]$row = 0; $row -le 3; $row++) { $this.K.R3('vsub-w', $row, $row, (4 + $row)); if (!$tile_) { $this.Imm(12, 8388608); $this.K.R2('vsplat', 9, 12); $this.K.R3('vadd-w', $row, $row, 9) } }
                    for ([int]$b = 0; $b -lt $bytes_; $b++) { $this.K.R3('vxor', 10, 10, 10); for ([int]$row = 0; $row -le 3; $row++) { $this.Imm(12, 8 * $b); $this.Imm(13, 8 * $row); $this.K.R3('vlsr-uw', 9, $row, 12); $this.K.R3('vand', 9, 9, 31); $this.K.R3('vasl-w', 9, 9, 13); $this.K.R3('vor', 10, 10, 9) }; $this.Put(12, 8, 2048 * $b); $this.K.Store('vstore', 10, 12, 0) }
                    $this.Mov(8, 8, 128); $this.Mov(9, 9, 128); $this.K.Op('endloop1')
                }
                $tile_ += $bytes_
            }
            $this.K.Op('return'); $this.Close()
    }
}
