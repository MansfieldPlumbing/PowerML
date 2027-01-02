# The feed-forward half as one line of work: copies bring 2-bit weights, hands turn them into bytes with each group's scale inside, the matrix unit adds up whole rows, hands finish the answers. README.md.
# PSC compiles it with ../bonsai-attention/StepProgram.ps1, LineProgram.ps1 and FeedCall.ps1 (../bonsai-attention/New-ProgramAssembly.ps1).
#
# Six threads, as in yue2/phone-test's memory probe: the first has the matrix unit and nothing else, a feeder asks for copies and says what the unit may begin, four hands have the vector units.
# x1 comes in and x2 goes out, whole numbers of 2^-20. No hand owns rows or tiles. There are two counters, the next tile to make and the next answer to finish, and a hand that is free takes what the matrix unit needs soonest.
# A tile is 32 outputs by 40 sets of 128 inputs for gate and up, and by four or five pieces of eight sets for down, whose codes have a step for each piece. Every sum leaves the unit once a tile, or once a piece for down.
class LineCall {
    static [int] $XBytes = 1310720; static [int] $CodeBytes = 327680; static [int] $PieceBytes = 65536; static [int] $Digests = 3; static [int] $Rooms = 9; static [int] $Jobs = 1728; static [int] $Batches = 456
    static [int] $SmallBytes = 53248; static [int] $JobsAt = 53248; static [int] $BatchesAt = 61440; static [int] $Stream = 69632; static [int] $Masks = 256; static [int] $Signed = 640
    # a grain: eight sets of a tile. 2-bit weights, scales, then bytes as the matrix unit takes them. Behind a tile's grains its output table for the low plane of its sums, 256 bytes, for down one a piece; in fast memory the high plane's is
    # behind each. Planes: 64 rows by 32 outputs in 16 bits
    static [int] $Codes = 8192; static [int] $Scales = 256; static [int] $GrainBytes = 32768; static [int] $TileBytes = 163840; static [int] $Planes = 4096; static [int] $Tables = 2560
    # Fast memory. $groups of 64 rows; $places for batches of sums, $bytes for tiles as bytes and $ring for two tiles of 2 bits each, all powers of two.
    static [hashtable] Map([int] $groups, [int] $places, [int] $bytes, [int] $ring) {
        [hashtable] $m = @{ Ring = 0; RingBytes = 87040; PlaceBytes = 40960 * $groups }; [int] $at = $ring * [int]$m.RingBytes; $m.Bytes = $at; $at += $bytes * [LineCall]::TileBytes
        $m.Planes = $at; $at += $places * [int]$m.PlaceBytes; $m.Codes = $at; $at += $groups * [LineCall]::CodeBytes; $m.Inner = $at; $at += [LineCall]::Rooms * $groups * [LineCall]::PieceBytes
        $m.Small = $at; $at += [LineCall]::SmallBytes; $m.Tables = $at; $at += $bytes * [LineCall]::Tables; $m.Rests = $at; $at += 16384; $m.Product = $at; $at += 2 * $groups * 262144; $m.X = $at; $at += $groups * [LineCall]::XBytes
        # what down's sums are worth in each row, for 16 rows and two blocks; then a hand's own: rows on their way to codes
        $m.Into = $at; $at += 4 * $groups * 24576; $m.Work = $at; $m.WorkBytes = 40960; $at += 4 * [int]$m.WorkBytes; $m.End = $at; return $m
    }
    # a batch is what is finished in one go: a strip of 128 columns of gate and of up, eight tiles, or two tiles of down. 16 bytes each: jobs up to its end; 0 for a strip, or the pieces; what it is of; where the counter stands
    # that must have reached all rows before the unit begins it
    static [int[][]] Batches_() {
        [Collections.Generic.List[int[]]] $made = [Collections.Generic.List[int[]]]::new(); [int[][]] $blocks = [FeedCall]::Blocks(); [int] $b = 0; [int] $jobs_ = 0
        for ([int] $s = 0; $s -le 17; $s++) {
            if ($s -lt 17) { for ([int] $c = 0; $c -lt 8; $c++) { $jobs_ += 8; [int] $need = 640; if ($s -gt 1) { $need = 1024 + 4 * ($s - 2) }; $made.Add([int[]]@($jobs_, 0, ($s + 256 * $c), $need)) } }
            if ($b -lt 4) { [int[]] $one = $blocks[$b]; if ($s -eq $one[0] + $one[1]) { for ([int] $t = 0; $t -lt 160; $t += 2) { $jobs_ += 2; $made.Add([int[]]@($jobs_, $one[1], ($t + 65536 * ($one[0] % 9)), (1152 + 4 * $b))) }; $b++ } }
        }
        return $made.ToArray()
    }
    # a job is a tile: its batch, which one it is there, and the batch's pieces
    static [int[]] Jobs_() {
        [Collections.Generic.List[int]] $made = [Collections.Generic.List[int]]::new(); [int] $n = 0; foreach ($one in [LineCall]::Batches_()) { [int] $from = $made.Count; while ($made.Count -lt $one[0]) { $made.Add($n + 65536 * ($made.Count - $from) + 16777216 * $one[1]) }; $n++ }
        return $made.ToArray()
    }
    static [int] JobBytes([int] $pieces) { if ($pieces) { return 8704 * $pieces }; return 42496 }
    static [long] Record() { [long] $end = [LineCall]::Stream; foreach ($one in [LineCall]::Jobs_()) { $end += [LineCall]::JobBytes($one -shr 24) }; return ($end + 4095) -band -4096 }
    # how far into the output stack $n reaches, 1 to 4 the hands', 5 the engine's for -Emulate, 6 the feeder's; and all of the output
    static [int] Stacks([int] $groups, [int] $n) { return 8192 + $groups * [LineCall]::XBytes + 8192 * $n }
    static [int] Output([int] $groups) { return [LineCall]::Stacks($groups, 7) + 32768 + 4 * $groups * (4352 + 640) }
}

# The program: $Groups times 64 rows, $Places for batches of sums, $Bytes for tiles as bytes, $Ring for two tiles of 2 bits each. $Clocks also times each of the unit's jobs.
class FeedLineProgram : LineProgram {
    [int]$Places; [int]$Bytes; [int]$Ring; [bool]$Clocks; [hashtable]$Fast; [hashtable]$Small; [hashtable]$Counters; [hashtable]$Chain; [int]$Jobs; [int]$Fours; [int]$Items; [int]$Also; [int]$Rooms; [int]$Share; [int]$Units; [int]$ScalesAt; [int]$WorthsAt
    # a counter goes up by one, r1 is what it is then
    [void] Bump([int]$offset) { $this.Put(0, 26, $offset); $this.Call('bump') }
    # where things are for 16 rows: r24 the group, r20 which 16 of its 64, r25 both, 4 r24 + r20. r14 and r15 are lost
    [void] Rows([int]$d, [long]$at, [int]$bytes_) { $this.Times(14, 25, 16 * $bytes_); $this.Put($d, 18, $at); $this.Sum($d, $d, 14) }
    [void] Coded([int]$d, [long]$at, [int]$group) { $this.Times(14, 24, $group); $this.Put($d, 18, $at); $this.Sum($d, $d, 14); $this.Left(14, 20, 9); $this.Sum($d, $d, 14) }
    # as floats, what 1 is worth: 0 of x's codes, 1 of the product, 2 of x
    [void] Worth([int]$d, [int]$which) { $this.Put($d, 23, $this.Units + 1024 * $which); $this.Left(14, 25, 6); $this.Sum($d, $d, 14) }
    [void] Scales([int]$d) { $this.Put($d, 23, $this.ScalesAt); $this.Times(14, 25, 4352); $this.Sum($d, $d, 14) }
    [void] Pieces([int]$d) { $this.Put($d, 23, $this.WorthsAt); $this.Times(14, 25, 640); $this.Sum($d, $d, 14) }
    [void] Whose() { $this.Right(24, 25, 2); $this.And(20, 25, 3) }
    [void] Slice([int]$g) { $this.Imm(24, $g); $this.Put(25, 20, 4 * $g) }
    FeedLineProgram([int]$Groups, [int]$Places, [int]$Bytes, [int]$Ring, [long]$VtcmBytes, [bool]$Emulate, [bool]$Stall, [bool]$Late, [bool]$Touch, [bool]$Deep) : base($Emulate, $Stall, $Late, $Touch, $Deep) {
        $this.Groups = $Groups; $this.Places = $Places; $this.Bytes = $Bytes; $this.Ring = $Ring
        $this.Fast = [LineCall]::Map($Groups, $Places, $Bytes, $Ring); $this.Small = [FeedCall]::Small(); if ([int]$this.Fast.End -gt $VtcmBytes) { throw "$Groups times 64 rows, $Places places, $Bytes tiles and $Ring batches take $([int]$this.Fast.End) bytes of fast memory." }
        $this.Jobs = [LineCall]::Jobs; $this.Fours = 4 * $Groups; $this.Items = [LineCall]::Batches * $this.Fours; $this.Also = $Deep ? 1 : 0; $this.Numbers = @{}; for ([int]$n = 0; $n -lt [FeedCall]::Numbers.Length; $n++) { $this.Numbers[[FeedCall]::Numbers[$n]] = [int]$this.Small.Numbers + 4 * $n }
        $this.Rooms = [LineCall]::Stacks($this.Groups, 7); $this.Share = $this.Rooms + 16384; $this.Units = $this.Share + 4096; $this.ScalesAt = $this.Rooms + 32768; $this.WorthsAt = $this.ScalesAt + $this.Fours * 4352; $this.StandAt = [LineCall]::Stacks($this.Groups, 6); $this.LongAt = [LineCall]::Output($this.Groups)
        $this.Words = @{ Ticks = 1024; Quit = 176; Layer = 180; Started = 256; Tail = 260; Head = 264; Finish = 268; Wants = 392; AskAt = 424; Ends = 440; Stood = 444; Multiplied = 512; Given = 640; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Fed = 1984; Engine = 1988; Why = 448; Ahead = 272; Cleared = 704; Descriptors = 2048 }
        # counters that several threads raise, and from Next on what the unit needs for 16 jobs, 32 bytes each, $share bytes into the output: tickets for the first codes, tiles to make and answers to finish; batches that are here; sets of 16 rows with first codes; and for each place, piece or block
        $this.Counters = @{ First = 0; Make = 128; Finish = 256; Arrived = 512; Coded = 640; Made = 768; Places = 896; Turned = 1024; Blocks = 1152; Strips = 1280; InBlock = 2432; Next = 3072 }
        # descriptors stand 128 bytes apart, a line of the second cache each: writing one must not write its neighbour back while the engine is about to mark that one done
        $this.Apart = 128
        $this.Chain = @{ Tiles = 2 * $this.Ring; X = 2 * $this.Ring; Small = 2 * $this.Ring + $this.Groups }
        $this.Room = @{ Times = 0; Record = 384; General = 640; Digest = 1920; Limit = 2048; Stack = 2052; Base = 2056; Began = 2060; Look = 2068; Ahead = 2072 }; $this.Own = @{ Turned = 0; Codes = 20480; Turned1 = 0; Codes1 = 20480 }
        [int]$page = 2048; $this.Matrix('The tiles as bytes', [int]$this.Fast.Bytes, $page, $Bytes * 80, $page); $this.Matrix('The sums', [int]$this.Fast.Planes, $page, [int]($Places * [int]$this.Fast.PlaceBytes / $page), $page); $this.Matrix('The codes', [int]$this.Fast.Codes, $page, $Groups * (160 + [LineCall]::Rooms * 32), $page)
    }
    [void] Build() { $this.Thread(); $this.FeederThread(); $this.Hand(); $this.AddSendPart(); $this.AddSettlePart(); $this.Account(); $this.AddClaimParts(); $this.Line(); $this.Unit(); $this.Feeder(); $this.Kernels()
    }
    hidden [void] Thread() {
        # ======== the first thread. r18 fast memory, r20 input, r21 the layer's record, r23 record, r24 next batch to ask for, r26 the counters
        $this.K.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $this.K.Enter(); $this.K.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $this.K.Store('store-d', 0, 23, 0); $this.Put(26, 23, $this.Share)
        $this.Imm(0, 0); $this.Keep(0, 23, 44); for ([int]$n = 0; $n -le 9; $n++) { $this.Keep(0, 23, [int]$this.Words.Ticks + 4 * $n) }; foreach ($name in [string[]]@('Quit', 'Started', 'Tail', 'Head', 'Finish', 'Multiplied', 'Given', 'Fed', 'Why', 'Cleared')) { $this.Keep(0, 23, [int]$this.Words[$name]) }; for ([int]$hand = 0; $hand -le 3; $hand++) { foreach ($o in [int[]]@(12, 16, 20, 24)) { $this.Keep(0, 23, [int]$this.Words.Hands + 128 * $hand + $o) } }
        $this.Mov(1, 26); $this.Imm(2, 1024); $this.K.Loop(0, 2, 'wipe'); $this.Keep(0, 1, 0); $this.Mov(1, 1, 4); $this.K.Op('endloop0')
        $this.Put(1, 20, $this.Groups * [LineCall]::XBytes); $this.Get(3, 1, 4); $this.Keep(3, 23, [int]$this.Words.Wants); $this.Get(4, 1, 8); $this.Keep(4, 23, [int]$this.Words.Layer); $this.Get(5, 1, 12); $this.IfMoreThan(5, 0, 'told'); $this.Imm(5, 4); $this.Label('told'); $this.Keep(5, 23, [int]$this.Words.Ahead); $this.Put(21, 21, 4096); $this.Get(5, 21, 0); $this.IfIs(5, [FeedCall]::Arena, 'arena'); $this.Goto('other')
        $this.Label('arena'); $this.Get(6, 21, 12); $this.Mov(7, 21, 128); $this.Label('seek'); $this.IfMoreThan(6, 0, 'entry'); $this.Goto('other'); $this.Label('entry'); $this.Get(5, 7, 0); $this.K.R3('eq', 0, 5, 4); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_found' }); $this.Mov(7, 7, 32); $this.Mov(6, 6, -1); $this.Goto('seek')
        $this.Label('other'); $this.Imm(0, 3); $this.Keep(0, 23, 44); $this.K.Leave()
        $this.Label('found'); $this.Get(5, 7, 20); $this.IfIs(5, [LineCall]::Stream, 'known'); $this.Goto('other'); $this.Label('known'); $this.Get(5, 7, 8); $this.Sum(21, 21, 5)
        if ($this.Emulate) { $this.Imm(0, 0x50F00); $this.Put(1, 23, [LineCall]::Stacks($this.Groups, 5)); for ([int]$r = 2; $r -le 5; $r++) { $this.Imm($r, 0) }; $this.Imm(6, 220); $this.System(1); $this.Mov(1, 0); $this.IfMoreThan(1, 0, 'engine_made'); $this.Goto('engine'); $this.Label('engine_made') }
        $this.Lock($false)
        # the four hands, and as the fifth the feeder
        for ([int]$w = 0; $w -le 4; $w++) {
            $top = $w -eq 4 ? 6 : $w + 1; $begin = $w -eq 4 ? 'feeder_' : 'hand'; $this.Put(7, 23, [int]$this.Words.Mine + 32 * $w); $this.Keep(18, 7, 0); $this.Keep(21, 7, 4); $this.Keep(23, 7, 8); if ($w -eq 4) { $this.Keep(20, 7, 12) } else { $this.Imm(1, $w); $this.Keep(1, 7, 12) }
            if ($this.Emulate) { $this.Imm(0, 0x50F00); $this.Put(1, 23, [LineCall]::Stacks($this.Groups, $top)); for ([int]$r = 2; $r -le 5; $r++) { $this.Imm($r, 0) }; $this.Imm(6, 220); $this.Tell(); $this.System(1); $this.Mov(1, 0); $this.IfMoreThan(1, 0, "made$w"); $this.Put(0, 23, [int]$this.Words.Mine + 32 * $w); $this.Goto($begin); $this.Label("made$w") }
            else {
                $this.Put(1, 23, [int]$this.Words.About + 32 * $w); $this.Imm(5, 0); foreach ($o in [int[]]@(0, 4, 8, 12)) { $this.Keep(5, 1, $o) }; $this.Imm(5, 0x007F0000L); $this.Keep(5, 1, 16); $this.Imm(5, 0xFFFEFF00L); $this.Keep(5, 1, 20); $this.Imm(5, 8192); $this.Keep(5, 1, 24); $this.Put(5, 23, ([LineCall]::Stacks($this.Groups, $top)) - 8192); $this.Keep(5, 1, 28); $this.Tell()
                $this.Put(0, 23, [int]$this.Words.Threads + 4 * $w); $this.Mov(3, 7); $this.Far(2, $begin); $this.Import('qurt_thread_create')
            }
        }
        $this.Opened(); $this.Since(); [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Given); $this.IfMoreThan(2, 0, $to); $this.Or('over'); $this.Spent([int]$this.Words.Ticks + 0)
        $this.Call('matrix'); $this.Since(); $this.Label('over')
        if ($this.Emulate) { for ([int]$w = 0; $w -le 4; $w++) { $this.Label("stay$w"); $this.Breathe(); $this.Get(2, 23, $w -eq 4 ? [int]$this.Words.Fed : [int]$this.Words.Hands + 128 * $w + 12); $this.IfMoreThan(2, 0, "went$w"); $this.Goto("stay$w"); $this.Label("went$w") }; $this.Imm(2, 1); $this.Keep(2, 23, [int]$this.Words.Finish); $this.Label('engine_wait'); $this.Breathe(); $this.Get(2, 23, [int]$this.Words.Finish); $this.IfMoreThan(2, 1, 'engine_gone'); $this.Goto('engine_wait'); $this.Label('engine_gone') }
        else { for ([int]$w = 0; $w -le 4; $w++) { $this.Get(0, 23, [int]$this.Words.Threads + 4 * $w); $this.Put(1, 23, 788); $this.Import('qurt_thread_join') } }
        if (!$this.Stall) { $this.Spent([int]$this.Words.Ticks + 20) }; $this.Lock($true); $this.Closing()
        $this.K.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $this.K.Store('store-d', 0, 23, 8); $this.Call('account'); $this.Get(1, 23, [int]$this.Words.Quit); $this.Imm(0, 1); $this.Imm(14, 0); $this.K.R3('eq', 0, 1, 14); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); $this.Imm(0, 2); $this.Keep(0, 23, 44); $this.K.Leave(); $this.Label('fine'); $this.Imm(0, 1); $this.Keep(0, 23, 44); $this.K.Leave()
    }
    hidden [void] FeederThread() {
        # ======== the feeder. r18 fast memory, r20 input, r21 given, r23 record, r26 the counters
        $this.Label('feeder_'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); $this.Mov(16, 0); $this.Get(18, 16, 0); $this.Get(21, 16, 4); $this.Get(23, 16, 8); $this.Get(20, 16, 12); $this.Put(26, 23, $this.Share)
        for ([int]$g = 0; $g -le ($this.Groups - 1); $g++) { $this.Put(10, 20, $g * [LineCall]::XBytes); $this.Put(11, 18, [int]$this.Fast.X + $g * [LineCall]::XBytes); $this.Send([int]$this.Chain.X + $g, [LineCall]::XBytes) }
        $this.Mov(10, 21); $this.Put(11, 18, [int]$this.Fast.Small); $this.Send([int]$this.Chain.Small, [LineCall]::SmallBytes)
        $this.Imm(24, 0); $this.Imm(19, 0); $this.Put(1, 21, [LineCall]::Stream); $this.Keep(1, 23, [int]$this.Words.AskAt); $this.Call('feeder')
        $this.Imm(0, 0); if (!$this.Emulate) { $this.K.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; $this.Keep(0, 23, [int]$this.Words.Engine); $this.Tell(); $this.Imm(1, 1); $this.Keep(1, 23, [int]$this.Words.Fed); if ($this.Emulate) { $this.Imm(0, 0); $this.Imm(6, 93); $this.System(1) } else { $this.Imm(0, 0); $this.Import('qurt_thread_exit') }
    }
    hidden [void] Hand() {
        # ======== a hand. r18 fast memory, r19 its room, r21 given, r22 its words (12 gone; ticks 16 making tiles, 20 finishing answers), r23 record, r26 the counters
        $this.Label('hand'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); $this.Mov(16, 0); $this.Lock($true); $this.Get(18, 16, 0); $this.Get(21, 16, 4); $this.Get(23, 16, 8); $this.Get(20, 16, 12); $this.Put(26, 23, $this.Share)
        $this.Left(1, 20, 12); $this.Put(19, 23, $this.Rooms); $this.Sum(19, 19, 1); $this.Left(1, 20, 7); $this.Put(22, 23, [int]$this.Words.Hands); $this.Sum(22, 22, 1); $this.Put(1, 19, [int]$this.Room.Limit); $this.Keep(29, 1, 4); $this.Times(2, 20, [int]$this.Fast.WorkBytes); $this.Put(3, 18, [int]$this.Fast.Work); $this.Sum(2, 2, 3); $this.Keep(2, 1, 8)
        [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Given); $this.IfMoreThan(2, 0, $to); $this.Or('leave')
        $this.Call('line_start'); $this.Call('line'); $this.Call('line_end')
        $this.Label('leave'); $this.Put(1, 19, [int]$this.Room.Limit); $this.Get(29, 1, 4); $this.Lock($false); $this.Tell(); $this.Imm(1, 1); $this.Keep(1, 22, 12)
        if ($this.Emulate) { $this.Imm(0, 0); $this.Imm(6, 93); $this.System(1) } else { $this.Imm(0, 0); $this.Import('qurt_thread_exit') }
    }
    hidden [void] Account() {
        # When a wait gave up, the ticks say why instead: tiles made or being made, answers finished or begun, batches here, how many jobs the place of the next batch's first tile last held, where the next copy would read from (from the record on),
        # what the engine said at the end, and of the next batch's descriptor its length with the done bit, its successor and its source (from the record on); then how many 16 rows have all codes of the first block. Keeps r16 to r27.
        $this.Open('account', 'Plain'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); $this.Get(1, 23, [int]$this.Words.Quit); $this.IfMoreThan(1, 0, 'gave_up'); $this.K.Op('dealloc-return'); $this.Label('gave_up')
            $this.Get(2, 26, [int]$this.Counters.Arrived); $this.And(3, 2, [int]$this.Chain.Tiles - 1); $this.Left(3, 3, 7); $this.Put(1, 23, [int]$this.Words.Descriptors); $this.Sum(1, 1, 3); if (!$this.Emulate) { $this.K.Steps.Add(@{ Op = 'dcinva'; s = 1 }) }; $this.Tell()
            $this.Keep(2, 23, [int]$this.Words.Ticks + 8); $this.Get(3, 26, [int]$this.Counters.Make); $this.Keep(3, 23, [int]$this.Words.Ticks); $this.Get(3, 26, [int]$this.Counters.Finish); $this.Keep(3, 23, [int]$this.Words.Ticks + 4); $this.Left(3, 2, 1); $this.And(3, 3, 15); $this.Left(3, 3, 2); $this.Put(4, 26, [int]$this.Counters.Made); $this.Sum(3, 3, 4); $this.Get(3, 3, 0); $this.Keep(3, 23, [int]$this.Words.Ticks + 12)
            $this.Get(3, 23, [int]$this.Words.AskAt); $this.K.R3('sub', 3, 3, 21); $this.Keep(3, 23, [int]$this.Words.Ticks + 16); $this.Get(3, 23, [int]$this.Words.Engine); $this.Keep(3, 23, [int]$this.Words.Ticks + 20); $this.Get(3, 1, 4); $this.Keep(3, 23, [int]$this.Words.Ticks + 24); $this.Get(3, 1, 0); $this.Keep(3, 23, [int]$this.Words.Ticks + 28); $this.Get(3, 1, 8); $this.K.R3('sub', 3, 3, 21); $this.Keep(3, 23, [int]$this.Words.Ticks + 32)
            $this.Get(3, 26, [int]$this.Counters.Blocks); $this.Keep(3, 23, [int]$this.Words.Ticks + 36); $this.K.Op('dealloc-return'); $this.Close()
    }
    hidden [void] Line() {
        # x to the norm's codes, and what a code is worth in the products of gate and up
        $this.Open('line_start', 'Group'); $this.K.Enter(); $this.Label('starting'); $this.Bump([int]$this.Counters.First); $this.Mov(25, 1, -1); $this.IfMoreThan(25, $this.Fours - 1, 'started'); $this.Whose()
            $this.Imm(2, [BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))); $this.Worth(1, 2); for ([int]$i = 0; $i -le 15; $i++) { $this.Keep(2, 1, 4 * $i) }
            $this.Rows(0, [int]$this.Fast.X, 20480); $this.Put(1, 18, [int]$this.Fast.Small + [int]$this.Small.Gains); $this.Coded(2, [int]$this.Fast.Codes, [LineCall]::CodeBytes); $this.Worth(3, 0); $this.Worth(4, 2); $this.Number(5, 'Gains'); $this.Number(6, 'Share'); $this.Call('codes_5120'); $this.Worth(0, 0); $this.Number(1, 'GateUnit'); $this.Scales(2); $this.Call('units')
            $this.Worth(1, 0); $this.Worth(2, 1); $this.Number(3, 'InnerUnit'); for ([int]$i = 0; $i -le 15; $i++) { $this.Get(4, 1, 4 * $i); $this.K.R3('sfmpy', 4, 4, 4); $this.K.R3('sfmpy', 4, 4, 3); $this.Keep(4, 2, 4 * $i) }
            $this.Tell(); $this.Bump([int]$this.Counters.Coded); $this.Goto('starting'); $this.Label('started'); $this.K.Leave(); $this.Close()
        # What next? The matrix unit must not run dry, so first a tile, if fewer than the input's fourth word are ahead of it (4, where that says 0), the ones being made included; then the oldest answer; then a tile if there is room. r27 how often nothing was there
        $this.Open('line', 'Group'); $this.K.Enter(); $this.Get(2, 23, [int]$this.Words.Ahead); $this.Keep(2, 19, [int]$this.Room.Ahead); $this.Label('next'); $this.Imm(27, 0)
            $this.Label('look'); $this.Get(2, 23, [int]$this.Words.Multiplied); $this.Get(3, 26, [int]$this.Counters.Make); $this.Get(1, 19, [int]$this.Room.Ahead); $this.Sum(2, 2, 1); $this.IfMore(2, 3, 'short'); $this.Goto('enough'); $this.Label('short'); $this.Call('make_one'); $this.IfMoreThan(1, 0, 'made_one')
            $this.Label('enough'); $this.Call('finish_one'); $this.IfMoreThan(1, 0, 'finished_one'); $this.Call('make_one'); $this.IfMoreThan(1, 0, 'made_one')
            $this.Get(2, 26, [int]$this.Counters.Finish); $this.IfMoreThan(2, $this.Items - 1, 'line_done'); $this.Get(7, 23, [int]$this.Words.Quit); $this.IfMoreThan(7, 0, 'leave')
            if (!$this.Emulate -or $this.Stall) { $this.Mov(27, 27, 1); $this.Imm(14, $this.Stall ? 300000 : 33554432); $this.K.R3('gt', 0, 14, 27); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_patient' }); $this.Imm(7, 99); $this.Keep(7, 23, [int]$this.Words.Quit); $this.Label('patient') }; $this.Breathe(); $this.Goto('look')
            foreach ($o in [int[]]@(16, 20)) { $this.Label($o -eq 16 ? 'made_one' : 'finished_one'); $this.Clock(); $this.Get(13, 19, [int]$this.Room.Began); $this.K.R3('sub', 12, 12, 13); $this.Get(13, 22, $o); $this.Sum(12, 12, 13); $this.Keep(12, 22, $o); $this.Goto('next') }
            $this.Label('line_done'); $this.K.Leave(); $this.Close()
        # the next tile to bytes, if it is here and a place is free: r1 = 1, otherwise 0
        $this.Open('make_one', 'Group'); $this.K.Enter(); $this.Get(16, 26, [int]$this.Counters.Make); $this.IfMoreThan(16, $this.Jobs - 1, 'none_made'); $this.Get(2, 23, [int]$this.Words.Multiplied); $this.Mov(2, 2, $this.Bytes); $this.IfMore(2, 16, 'has_place'); $this.Goto('none_made')
            $this.Label('has_place'); $this.Right(17, 16, 1); $this.Get(2, 26, [int]$this.Counters.Arrived); $this.IfMore(2, 17, 'has_come'); $this.Goto('none_made'); $this.Label('has_come'); $this.Put(0, 26, [int]$this.Counters.Make); $this.Mov(2, 16); $this.Call('claim'); $this.IfMoreThan(1, 0, 'making'); $this.Label('none_made'); $this.Imm(1, 0); $this.K.Leave()
            # r24 the tile, r25 its grains, r27 its coefficients' number, r20 a job's bytes
            $this.Label('making'); $this.Clock(); $this.Keep(12, 19, [int]$this.Room.Began); $this.Left(1, 16, 2); $this.Put(2, 21, [LineCall]::JobsAt); $this.Sum(1, 1, 2); $this.Get(22, 1, 0); $this.Imm(25, 5); $this.Imm(27, 1); $this.Imm(20, [LineCall]::JobBytes(0)); $this.Right(1, 22, 24); $this.IfMoreThan(1, 0, 'make_down'); $this.Goto('make_known')
            $this.Label('make_down'); $this.Mov(25, 1); $this.Mov(27, 1); $this.Times(20, 1, [LineCall]::JobBytes(1)); $this.Label('make_known'); $this.And(1, 17, $this.Ring - 1); $this.Times(24, 1, [int]$this.Fast.RingBytes); $this.Sum(24, 24, 18); $this.And(1, 16, 1); $this.K.R3('mpyi', 1, 1, 20); $this.Sum(24, 24, 1)
            $this.Mov(0, 24); $this.Times(1, 25, [LineCall]::Codes); $this.Sum(1, 1, 24); if ($this.Deep) { $this.And(3, 16, $this.Bytes - 2); $this.And(2, 16, 1); $this.Left(2, 2, 10) } else { $this.And(3, 16, $this.Bytes - 1) }; $this.Times(3, 3, [LineCall]::TileBytes); $this.Put(4, 18, [int]$this.Fast.Bytes); $this.Sum(3, 3, 4); if ($this.Deep) { $this.Sum(3, 3, 2) }; $this.Put(2, 18, [int]$this.Fast.Small + ($this.Deep ? [LineCall]::Signed : [LineCall]::Masks)); $this.Mov(5, 25); $this.Call('make')
            # the unit's output tables, the low planes' as they come and the high planes' behind them, 8 places further down. The hands' part of the words goes where the answers will need it, because the tile's place is used again before:
            # the rest of each output's scale, twice, and for down how much finer its numbers are
            $this.Times(1, 25, [LineCall]::Codes + [LineCall]::Scales); $this.Sum(1, 1, 24); $this.And(2, 16, $this.Bytes - 1); $this.Times(2, 2, [LineCall]::Tables); $this.Put(3, 18, [int]$this.Fast.Tables); $this.Sum(2, 2, 3); $this.Imm(4, [HalfKernels]::Above()); $this.K.R2('vsplat', 2, 4); $this.Imm(4, 31744); $this.K.R2('vsplat', 3, 4)
            $this.K.Load('vload', 0, 1, 0); $this.K.R3('vshuffo-h', 4, 0, 0); $this.Imm(4, 1023); $this.K.R2('vsplat', 5, 4); $this.K.R3('vand', 5, 0, 5); $this.And(3, 22, 15); $this.Left(3, 3, 10); $this.Put(4, 18, [int]$this.Fast.Rests); $this.Sum(3, 3, 4); $this.Right(4, 22, 16); $this.And(4, 4, 7); $this.Left(4, 4, 7); $this.Sum(3, 3, 4); $this.K.Store('vstore', 4, 3, 0)
            $this.IfIs(20, [LineCall]::JobBytes(0), 'no_finer'); $this.K.Store('vstore', 5, 3, 256); $this.Label('no_finer')
            $this.K.Loop(0, 27, 'tables'); $this.K.Load('vload', 0, 1, 0); $this.K.R3('vand', 0, 0, 3); $this.K.Load('vload', 1, 1, 128); $this.K.Store('vstore', 0, 2, 0); $this.K.Store('vstore', 1, 2, 128); $this.K.R3('vsub-w', 0, 0, 2); $this.K.Store('vstore', 0, 2, 256); $this.K.Store('vstore', 1, 2, 384); $this.Mov(1, 1, 256); $this.Mov(2, 2, 512); $this.K.Op('endloop0')
            $this.Tell(); $this.And(1, 16, 15); $this.Left(1, 1, 2); $this.Put(2, 26, [int]$this.Counters.Made); $this.Sum(1, 1, 2); $this.Mov(2, 16, 1); $this.Keep(2, 1, 0); $this.Imm(1, 1); $this.K.Leave(); $this.Close()
        # the oldest answer that nobody has, 16 rows of a batch, if the matrix unit is through with it: r1 = 1, otherwise 0
        $this.Open('finish_one', 'Group'); $this.K.Enter(); $this.Get(16, 26, [int]$this.Counters.Finish); $this.IfMoreThan(16, $this.Items - 1, 'none_finished'); if ($this.Groups -ne 3) { $this.Right(17, 16, [int][Math]::Log2($this.Fours)) } else { $this.Times(17, 16, 10923); $this.Right(17, 17, 17) }; $this.Left(1, 17, 4); $this.Put(27, 21, [LineCall]::BatchesAt); $this.Sum(27, 27, 1); $this.Get(1, 27, 0); $this.Get(2, 23, [int]$this.Words.Multiplied)
            $this.IfMore(1, 2, 'none_finished'); $this.Put(0, 26, [int]$this.Counters.Finish); $this.Mov(2, 16); $this.Call('claim'); $this.IfMoreThan(1, 0, 'finishing'); $this.Label('none_finished'); $this.Imm(1, 0); $this.K.Leave()
            # r22 the batch's sums, r27 what it is of
            $this.Label('finishing'); $this.Clock(); $this.Keep(12, 19, [int]$this.Room.Began); $this.Times(1, 17, $this.Fours); $this.K.R3('sub', 25, 16, 1); $this.Whose(); $this.And(1, 17, $this.Places - 1); $this.Times(1, 1, [int]$this.Fast.PlaceBytes); $this.Put(22, 18, [int]$this.Fast.Planes); $this.Sum(22, 22, 1)
            $this.Left(1, 20, 9); $this.Sum(22, 22, 1); $this.Get(1, 27, 4); $this.Get(27, 27, 8); $this.IfMoreThan(1, 4, 'into_five'); $this.IfMoreThan(1, 3, 'into_four')
            # a strip: 128 columns of gate and of up, and their product
            $this.Times(1, 24, 8 * [LineCall]::Planes); $this.Sum(0, 22, 1); $this.Scales(1); $this.Put(2, 18, [int]$this.Fast.Small + [int]$this.Small.Silu); $this.Rows(3, [int]$this.Fast.Product, 4096); $this.Right(4, 27, 8); $this.Left(4, 4, 9); $this.Sum(3, 3, 4); $this.And(4, 27, 1); $this.Times(4, 4, $this.Groups * 262144); $this.Sum(3, 3, 4); $this.And(5, 17, 15); $this.Left(5, 5, 10); $this.Put(4, 18, [int]$this.Fast.Rests); $this.Sum(5, 5, 4); $this.Call('silu')
            $this.Tell(); $this.And(1, 17, $this.Places - 1); $this.Left(1, 1, 2); $this.Put(0, 26, [int]$this.Counters.Places); $this.Sum(0, 0, 1); $this.Call('bump'); $this.And(16, 27, 255); $this.Left(1, 16, 6); $this.Put(0, 26, [int]$this.Counters.Strips); $this.Sum(0, 0, 1); $this.Left(1, 25, 2); $this.Sum(0, 0, 1); $this.Call('bump'); $this.IfIs(1, 8, 'turn'); $this.Goto('finished')
            # the last strip of a piece: 16 rows of 1,024 to codes, piece r16 in place r17
            $this.Label('turn'); $this.Mov(17, 16); $this.IfMoreThan(17, 8, 'past_eight'); $this.Goto('placed'); $this.Label('past_eight'); $this.Mov(17, 17, -9); $this.Label('placed'); $this.Rows(0, [int]$this.Fast.Product, 4096); $this.And(1, 16, 1); $this.Times(1, 1, $this.Groups * 262144); $this.Sum(0, 0, 1)
            $this.Coded(2, [int]$this.Fast.Inner, [LineCall]::Rooms * [LineCall]::PieceBytes); $this.Left(3, 17, 16); $this.Sum(2, 2, 3); $this.Left(4, 17, 6); $this.Pieces(3); $this.Sum(3, 3, 4); $this.Worth(4, 1); $this.Call('codes_1024'); $this.Tell(); $this.Left(1, 16, 2); $this.Put(0, 26, [int]$this.Counters.Turned); $this.Sum(0, 0, 1); $this.Call('bump')
            for ([int]$b = 0; $b -le 3; $b++) {
                [int[]]$block = [FeedCall]::Blocks()[$b]; [int]$from = $block[0]; [int]$many = $block[1]; if ($b -lt 3) { $this.IfMoreThan(16, $from + $many - 1, "behind$b") }
                $this.Put(0, 26, [int]$this.Counters.InBlock + 64 * $b); $this.Left(1, 25, 2); $this.Sum(0, 0, 1); $this.Call('bump'); $this.IfIs(1, $many, "whole$b"); $this.Goto('finished'); $this.Label("whole$b")
                $this.Pieces(0); $this.Mov(0, 0, 64 * ($from % 9)); $this.Number(1, 'DownUnit'); $this.Put(2, 18, [int]$this.Fast.Into + 12288 * [int]($from % 9 -ne 0)); $this.Times(3, 25, 24576); $this.Sum(2, 2, 3); $this.Mov(6, 2, 512); $this.Imm(3, 12); $this.Imm(4, $many); $this.Imm(5, 23); $this.Imm(7, -15); $this.Call('whole'); $this.Tell(); $this.Bump([int]$this.Counters.Blocks + 4 * $b); $this.Goto('finished'); if ($b -lt 3) { $this.Label("behind$b") }
            }
            # two tiles of down, into x. r27 the first of them, and 65,536 times its block's first place
            foreach ($many in [int[]]@(5, 4)) {
                [string]$name = $many -eq 5 ? 'five' : 'four'
                $this.Label("into_$name"); $this.Times(1, 24, 2 * $many * [LineCall]::Planes); $this.Sum(0, 22, 1); $this.Rows(3, [int]$this.Fast.X, 20480); $this.And(4, 27, 255); $this.Left(4, 4, 7); $this.Sum(3, 3, 4); $this.Put(1, 18, [int]$this.Fast.Into); $this.Times(4, 25, 24576); $this.Sum(1, 1, 4); if ($many -eq 4) { $this.Right(4, 27, 16); $this.IfMoreThan(4, 0, 'other_half'); $this.Goto('this_half'); $this.Label('other_half'); $this.Put(1, 1, 12288); $this.Label('this_half') }
                $this.Get(6, 1, 512); $this.And(2, 17, 15); $this.Left(2, 2, 10); $this.Put(4, 18, [int]$this.Fast.Rests); $this.Sum(2, 2, 4); $this.Mov(7, 2, 256); $this.Call("add_$name"); $this.Tell(); $this.And(1, 17, $this.Places - 1); $this.Left(1, 1, 2); $this.Put(0, 26, [int]$this.Counters.Places); $this.Sum(0, 0, 1); $this.Call('bump'); $this.Goto('finished')
            }
            $this.Label('finished'); $this.Imm(1, 1); $this.K.Leave(); $this.Close()
        # when all answers are in: x2 out, and digests of what is there: 0 x1's codes, 1 the last nine pieces', 2 x2
        $this.Open('line_end', 'Group'); $this.K.Enter(); for ([int]$p = 0; $p -le ($this.Places - 1); $p++) { [int]$all = $this.Fours * [int][Math]::Ceiling(([LineCall]::Batches - $p) / [double]$this.Places); [string]$to = $this.Look(); $this.Get(2, 26, [int]$this.Counters.Places + 4 * $p); $this.IfMoreThan(2, $all - 1, $to); $this.Or('leave') }
            $this.Call('digest_new'); for ([int]$g = 0; $g -lt $this.Groups; $g++) { $this.Slice($g); $this.Coded(0, [int]$this.Fast.Codes, [LineCall]::CodeBytes); $this.Piece(160, 4, 2048) }; $this.Imm(0, 0); $this.Call('digest_out'); $this.Call('digest_new'); for ([int]$g = 0; $g -lt $this.Groups; $g++) { $this.Slice($g); $this.Coded(0, [int]$this.Fast.Inner, [LineCall]::Rooms * [LineCall]::PieceBytes); $this.Piece(288, 4, 2048) }; $this.Imm(0, 1); $this.Call('digest_out'); $this.Call('digest_new'); for ([int]$g = 0; $g -lt $this.Groups; $g++) { $this.Slice($g); $this.Rows(0, [int]$this.Fast.X, 20480); $this.Piece(1, 2560, 0) }; $this.Imm(0, 2); $this.Call('digest_out')
            for ([int]$g = 0; $g -le ($this.Groups - 1); $g++) { $this.Put(25, 20, 4 * $g); $this.Rows(0, [int]$this.Fast.X, 20480); $this.Times(14, 25, 16 * 20480); $this.Put(3, 23, 8192); $this.Sum(3, 3, 14); $this.Imm(2, 2560); $this.K.Loop(0, 2, "out$g"); $this.K.Load('vload', 0, 0, 0); $this.K.Store('vstore', 0, 3, 0); $this.Mov(0, 0, 128); $this.Mov(3, 3, 128); $this.K.Op('endloop0') }
            $this.K.Leave(); $this.Close()
    }
    hidden [void] Unit() {
        # The matrix unit's jobs, a tile at a time for all rows. r16 jobs done, r19 jobs that the feeder has cleared, as last seen. Nothing else is looked up or worked out here: the unit stands still meanwhile.
        # That a job's sums are there is told while the next job runs, because the unit would stand still until then; before the thread waits, it tells. Waits are timed by what was missing; with $Clocks also each job.
        # With $Deep a turn is two jobs, two tiles side by side.
        $this.Open('matrix', 'Group'); $this.K.Enter(); $this.Imm(16, 0); $this.Imm(19, 0); $this.Put(1, 18, [int]$this.Fast.Planes + 4096); $this.Keep(1, 23, [int]$this.Words.Ends); $this.Constants(); if (!$this.Emulate) { $this.K.Op('mxclracc') }
            $this.Label('job'); $this.Mov(15, 16, $this.Also); $this.IfMore(19, 15, 'cleared'); $this.Get(19, 23, [int]$this.Words.Cleared); $this.IfMore(19, 15, 'cleared')
            $this.Since(); $this.Call('settle'); $this.Get(17, 23, [int]$this.Words.Why); [string]$to = $this.Look(); $this.Get(19, 23, [int]$this.Words.Cleared); $this.Mov(15, 16, $this.Also); $this.IfMore(19, 15, $to); $this.Or('stopped'); $this.Clock(); $this.Keep(12, 23, 500); $this.Get(13, 23, 412); $this.K.R3('sub', 12, 12, 13); $this.Sum(14, 17, 23); $this.Get(13, 14, [int]$this.Words.Ticks); $this.Sum(12, 12, 13); $this.Keep(12, 14, [int]$this.Words.Ticks); $this.Constants()
            $this.Label('cleared'); if ($this.Clocks) { $this.Since(); $this.Constants() }; $this.And(1, 16, 15); $this.Left(1, 1, 5); $this.Put(2, 26, [int]$this.Counters.Next); $this.Sum(1, 1, 2); foreach ($one in [int[][]]@([int[]]@(12, 0), [int[]]@(9, 4), [int[]]@(27, 8), [int[]]@(25, 12), [int[]]@(5, 16), [int[]]@(2, 20), [int[]]@(0, 24), [int[]]@(8, 28))) { $this.Get($one[0], 1, $one[1]) }; if ($this.Deep) { $this.Get(20, 1, 36) }
            if ($this.Deep) { $this.DeepTiles([LineCall]::Tables) } else { $this.ByteTiles() }; $this.Keep($this.Deep ? 20 : 9, 23, [int]$this.Words.Ends); $this.Mov(16, 16, 1 + $this.Also); if ($this.Clocks) { $this.Spent([int]$this.Words.Ticks + 16) }; $this.IfMoreThan(16, $this.Jobs - 1, 'last'); $this.Goto('job'); $this.Label('last'); $this.Since(); $this.Call('settle'); $this.Label('stopped'); $this.K.Leave(); $this.Close()
    }
    hidden [void] Feeder() {
        # Copies, and the jobs that may begin: a job's tile must be bytes, its batch's place free, and its codes there. r24 batches asked for, r19 batches here, r17 jobs cleared, r22 the next one's word, r27 how often nothing moved
        $this.Open('feeder', 'Group'); $this.K.Enter(); $this.Imm(24, 0); $this.Imm(19, 0); $this.Imm(17, 0); $this.Imm(27, 0); $this.Put(22, 21, [LineCall]::JobsAt)
            $this.Label('tend'); $this.Sum(25, 24, 19); $this.Sum(25, 25, 17); $this.Call('pump'); $this.Get(2, 23, [int]$this.Words.Given); $this.IfMoreThan(2, 0, 'clear'); $this.Put(1, 23, [int]$this.Words.Descriptors + $this.Apart * [int]$this.Chain.Small); $this.Done(2, 1); $this.IfMoreThan(2, 0, 'give'); $this.Goto('clear'); $this.Label('give'); $this.Tell(); $this.Imm(1, 1); $this.Keep(1, 23, [int]$this.Words.Given)
            $this.Label('clear'); $this.IfMoreThan(17, $this.Jobs - 1, 'tended'); $this.Imm(7, 4); $this.And(1, 17, 15); $this.Left(1, 1, 2); $this.Put(2, 26, [int]$this.Counters.Made); $this.Sum(1, 1, 2); $this.Get(2, 1, 0); $this.IfMore(2, 17, 'clear_tile'); $this.Goto('not_yet')
            $this.Label('clear_tile'); $this.Imm(7, 8); $this.Get(20, 22, 0); $this.And(16, 20, 65535); $this.And(2, 16, $this.Places - 1); $this.Times(9, 2, [int]$this.Fast.PlaceBytes); $this.Put(3, 18, [int]$this.Fast.Planes); $this.Sum(9, 9, 3); $this.Left(2, 2, 2); $this.Put(3, 26, [int]$this.Counters.Places); $this.Sum(2, 2, 3); $this.Get(2, 2, 0); $this.Right(3, 16, [int][Math]::Log2($this.Places)); $this.Times(3, 3, $this.Fours); $this.IfMore(3, 2, 'not_yet')
            $this.Imm(7, 12); $this.Left(1, 16, 4); $this.Put(2, 21, [LineCall]::BatchesAt); $this.Sum(16, 1, 2); $this.Get(2, 16, 12); $this.Sum(2, 2, 26); $this.Get(2, 2, 0); $this.IfMoreThan(2, $this.Fours - 1, 'clear_codes'); $this.Goto('not_yet')
            # r8 the job's words: weights, sums, codes, from one 64 rows' codes and sums to the next's, readouts a tile, pairs of sets for each, output tables
            $this.Label('clear_codes'); $this.And(8, 17, 15); $this.Left(8, 8, 5); $this.Put(2, 26, [int]$this.Counters.Next); $this.Sum(8, 8, 2); $this.And(1, 17, $this.Bytes - 1); $this.Times(1, 1, [LineCall]::TileBytes); $this.Put(2, 18, [int]$this.Fast.Bytes); $this.Sum(1, 1, 2); $this.Keep(1, 8, 0); $this.And(1, 17, $this.Bytes - 1); $this.Times(1, 1, [LineCall]::Tables); $this.Put(2, 18, [int]$this.Fast.Tables); $this.Sum(1, 1, 2); $this.Keep(1, 8, 28); $this.Right(3, 20, 16); $this.And(3, 3, 255); $this.Right(2, 20, 24); $this.IfMoreThan(2, 0, 'clear_down')
            $this.Imm(2, 1); $this.Imm(0, 20); $this.Put(1, 18, [int]$this.Fast.Codes); $this.Imm(5, 8 * [LineCall]::Planes); $this.Imm(4, [LineCall]::Planes); $this.Imm(6, [LineCall]::CodeBytes); $this.Goto('clear_known')
            $this.Label('clear_down'); $this.Imm(0, 4); $this.Get(1, 16, 8); $this.Right(1, 1, 16); $this.Left(1, 1, 16); $this.Put(4, 18, [int]$this.Fast.Inner); $this.Sum(1, 1, 4); $this.Imm(6, [LineCall]::Rooms * [LineCall]::PieceBytes); $this.Times(4, 2, [LineCall]::Planes); $this.Left(5, 4, 1)
            $this.Label('clear_known'); $this.K.R3('mpyi', 3, 3, 4); $this.Sum(9, 9, 3); foreach ($one in [int[][]]@([int[]]@(9, 4), [int[]]@(1, 8), [int[]]@(6, 12), [int[]]@(5, 16), [int[]]@(2, 20), [int[]]@(0, 24))) { $this.Keep($one[0], 8, $one[1]) }; $this.Tell(); $this.Mov(17, 17, 1); $this.Mov(22, 22, 4); $this.Keep(17, 23, [int]$this.Words.Cleared); $this.Goto('clear')
            $this.Label('not_yet'); $this.Keep(7, 23, [int]$this.Words.Why)
            $this.Label('tended'); $this.Get(7, 23, [int]$this.Words.Quit); $this.IfMoreThan(7, 0, 'fed_up'); $this.IfMoreThan(17, $this.Jobs - 1, 'all_cleared'); $this.Goto('tend_on'); $this.Label('all_cleared'); $this.IfMoreThan(19, $this.Jobs / 2 - 1, 'fed_up')
            $this.Label('tend_on'); $this.Sum(1, 24, 19); $this.Sum(1, 1, 17); $this.Mov(27, 27, 1); $this.IfMore(1, 25, 'moved'); $this.Goto('still'); $this.Label('moved'); $this.Imm(27, 0); $this.Label('still')
            if (!$this.Emulate -or $this.Stall) { $this.Imm(14, $this.Stall ? 300000 : 33554432); $this.K.R3('gt', 0, 14, 27); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_calm' }); $this.Imm(7, 98); $this.Keep(7, 23, [int]$this.Words.Quit); $this.Label('calm') }; $this.Breathe(); $this.Goto('tend')
            $this.Label('fed_up'); $this.K.Leave(); $this.Close()
        # Weights as far ahead as there are places: one is free once both tiles of the batch that was there are bytes. And which batches are here, for the hands; only this thread looks at the descriptors.
        # A copy whose source goes over a boundary of 1 MiB: this thread reads a word behind it first, so that the page is known before the engine, which has no thread to find it for it, gets there
        $this.Open('pump', 'Group'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); $this.Label('weigh'); $this.IfMoreThan(24, $this.Jobs / 2 - 1, 'weighed'); $this.Mov(5, 24, -$this.Ring); $this.Imm(14, 0); $this.K.R3('gt', 0, 14, 5); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_ask_batch' })
            $this.Left(5, 5, 1); $this.Put(4, 26, [int]$this.Counters.Made); $this.And(3, 5, 15); $this.Left(3, 3, 2); $this.Sum(3, 3, 4); $this.Get(1, 3, 0); $this.IfMore(1, 5, 'one_gone'); $this.Goto('weighed'); $this.Label('one_gone'); $this.Get(1, 3, 4); $this.Mov(5, 5, 1); $this.IfMore(1, 5, 'ask_batch'); $this.Goto('weighed')
            $this.Label('ask_batch'); $this.Left(5, 24, 3); $this.Put(4, 21, [LineCall]::JobsAt); $this.Sum(4, 4, 5); $this.Get(4, 4, 0); $this.Right(4, 4, 24); $this.Imm(3, 2 * [LineCall]::JobBytes(0)); $this.IfMoreThan(4, 0, 'ask_down'); $this.Goto('ask_known'); $this.Label('ask_down'); $this.Times(3, 4, 2 * [LineCall]::JobBytes(1)); $this.Label('ask_known')
            $this.Get(10, 23, [int]$this.Words.AskAt); $this.Sum(5, 10, 3); $this.Keep(5, 23, [int]$this.Words.AskAt); $this.Right(2, 10, 20); $this.Mov(4, 5, -1); $this.Right(4, 4, 20); $this.IfMore(4, 2, 'next_page'); $this.Goto('on_page'); $this.Label('next_page'); $this.Left(4, 4, 20); $this.Get(2, 4, 0); $this.Label('on_page'); $this.And(5, 24, $this.Ring - 1); $this.Times(11, 5, [int]$this.Fast.RingBytes); $this.Sum(11, 11, 18); $this.And(5, 24, [int]$this.Chain.Tiles - 1); $this.Left(5, 5, 7); $this.Put(1, 23, [int]$this.Words.Descriptors); $this.Sum(1, 1, 5); $this.Call('send'); $this.Mov(24, 24, 1); $this.Goto('weigh')
            $this.Label('weighed'); $this.IfMore(24, 19, 'awaited'); $this.K.Op('dealloc-return'); $this.Label('awaited'); $this.And(5, 19, [int]$this.Chain.Tiles - 1); $this.Left(5, 5, 7); $this.Put(1, 23, [int]$this.Words.Descriptors); $this.Sum(1, 1, 5); $this.Done(2, 1); $this.IfMoreThan(2, 0, 'arrived'); $this.K.Op('dealloc-return'); $this.Label('arrived'); $this.Mov(19, 19, 1); $this.Tell(); $this.Keep(19, 26, [int]$this.Counters.Arrived); $this.Goto('weighed'); $this.Close()
    }
    hidden [void] Kernels() {
        $this.AddCodesParts([int]$this.Fast.Small + [int]$this.Small.Columns); $this.AddDigestParts(); if ($this.Emulate) { $this.AddStandParts(); $this.AddByteStandParts() }
        if ($this.Deep) { $this.Kernel('make', 'Group', [TightKernels]::Unpack('make', $false, $true, $true)) } else { $this.Kernel('make', 'Group', [UnpackKernels]::Unpack('make')) }
        $this.Kernel('row_norm', 'Group', [ShortKernels]::RowNorm('row_norm')); $this.Kernel('row_short', 'Group', [ShortKernels]::RowShort('row_short')); $this.Kernel('tile_codes', 'Group', [HeadKernels]::TileCodes('tile_codes')); $this.Kernel('whole', 'Group', [HalfKernels]::Whole('whole')); $this.Kernel('units', 'Group', [HalfKernels]::Units('units'))
        $this.Kernel('add_four', 'Group', [HalfKernels]::Add('add_four', 4, 2, 20480)); $this.Kernel('add_five', 'Group', [HalfKernels]::Add('add_five', 5, 2, 20480)); $this.Kernel('silu', 'Group', [HalfKernels]::Silu('silu', 4096))
    }
}
