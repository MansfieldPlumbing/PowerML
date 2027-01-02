# The feed-forward half as one line of work: copies bring 2-bit weights, hands turn them into bytes with each group's scale inside, the matrix unit adds up whole rows, hands finish the answers. README.md.
# Dot-source it after Feed.Program.ps1, where PSC's HexagonExecution faculty and its kernels (Rows, Folds, Heads, Pairs, Sums, Unpack, Short, Halves) are loaded.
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
        [hashtable] $m = @{ Ring = 0; RingBytes = 87040; PlaceBytes = 40960 * $groups }; [int] $at = $ring * $m.RingBytes; $m.Bytes = $at; $at += $bytes * [LineCall]::TileBytes
        $m.Planes = $at; $at += $places * $m.PlaceBytes; $m.Codes = $at; $at += $groups * [LineCall]::CodeBytes; $m.Inner = $at; $at += [LineCall]::Rooms * $groups * [LineCall]::PieceBytes
        $m.Small = $at; $at += [LineCall]::SmallBytes; $m.Tables = $at; $at += $bytes * [LineCall]::Tables; $m.Rests = $at; $at += 16384; $m.Product = $at; $at += 2 * $groups * 262144; $m.X = $at; $at += $groups * [LineCall]::XBytes
        # what down's sums are worth in each row, for 16 rows and two blocks; then a hand's own: rows on their way to codes
        $m.Into = $at; $at += 4 * $groups * 24576; $m.Work = $at; $m.WorkBytes = 40960; $at += 4 * $m.WorkBytes; $m.End = $at; return $m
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
}
function Get-LineStream { $end = [LineCall]::Stream; foreach ($one in [LineCall]::Jobs_()) { $end += [LineCall]::JobBytes($one -shr 24) }; ($end + 4095) -band -4096 }
function Get-LineStacks([int]$Groups, [int]$n) { 8192 + $Groups * [LineCall]::XBytes + 8192 * $n }
function Get-LineOutput([int]$Groups) { (Get-LineStacks $Groups 7) + 32768 + 4 * $Groups * (4352 + 640) }

function New-LineSteps([switch]$Emulate, [ValidateRange(1, 4)][int]$Groups = 1, [ValidateSet(2, 4, 8)][int]$Places = 4, [ValidateSet(4, 8)][int]$Bytes = 8, [ValidateSet(2, 4, 8)][int]$Ring = 4, [switch]$Clocks, [switch]$Stall, [switch]$Late, [switch]$Touch, [switch]$Deep, [long]$VtcmBytes = 8388608) {
    $f = [LineCall]::Map($Groups, $Places, $Bytes, $Ring); $s = [FeedCall]::Small(); if ($f.End -gt $VtcmBytes) { throw "$Groups times 64 rows, $Places places, $Bytes tiles and $Ring batches take $($f.End) bytes of fast memory." }
    $jobs = [LineCall]::Jobs; $fours = 4 * $Groups; $items = [LineCall]::Batches * $fours; $number = @{}; $at = 0; foreach ($name in [FeedCall]::Numbers) { $number[$name] = $s.Numbers + 4 * $at++ }
    $rooms = Get-LineStacks $Groups 7; $share = $rooms + 16384; $steps_ = $share + 4096; $scales_ = $rooms + 32768; $worths_ = $scales_ + $fours * 4352; $standAt = Get-LineStacks $Groups 6; $longAt = Get-LineOutput $Groups
    $w_ = @{ Ticks = 1024; Quit = 176; Layer = 180; Started = 256; Tail = 260; Head = 264; Finish = 268; Wants = 392; AskAt = 424; Ends = 440; Stood = 444; Multiplied = 512; Given = 640; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Fed = 1984; Engine = 1988; Why = 448; Ahead = 272; Cleared = 704; Descriptors = 2048 }
    # counters that several threads raise, and from Next on what the unit needs for 16 jobs, 32 bytes each, $share bytes into the output: tickets for the first codes, tiles to make and answers to finish; batches that are here; sets of 16 rows with first codes; and for each place, piece or block
    $c_ = @{ First = 0; Make = 128; Finish = 256; Arrived = 512; Coded = 640; Made = 768; Places = 896; Turned = 1024; Blocks = 1152; Strips = 1280; InBlock = 2432; Next = 3072 }
    # descriptors stand 128 bytes apart, a line of the second cache each: writing one must not write its neighbour back while the engine is about to mark that one done
    $apart_ = 128
    $d_ = @{ Tiles = 2 * $Ring; X = 2 * $Ring; Small = 2 * $Ring + $Groups }
    $h_ = @{ Times = 0; Record = 384; General = 640; Digest = 1920; Limit = 2048; Stack = 2052; Base = 2056; Began = 2060; Look = 2068; Ahead = 2072 }; $fast_ = @{ Turned = 0; Codes = 20480 }
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    . "$PSScriptRoot/../bonsai-attention/AttentionCall.Steps.ps1"; . "$PSScriptRoot/Line.Steps.ps1"
    function And([int]$d, [int]$a, [int]$v) { Imm 14 $v; $script:k.R3('and', $d, $a, 14) }
    function Right([int]$d, [int]$a, [int]$n) { $script:k.I('lsr-i', $d, $a, $n) }
    function Bump([int]$offset) { Put 0 26 $offset; Call 'bump' }

    # ======== the first thread. r18 fast memory, r20 input, r21 the layer's record, r23 record, r24 next batch to ask for, r26 the counters
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0); Put 26 23 $share
    Imm 0 0; foreach ($o in @(44; 0..9 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Given, $w_.Fed, $w_.Why, $w_.Cleared; 0..3 | ForEach-Object { foreach ($o in 12, 16, 20, 24) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    Mov 1 26; Imm 2 1024; $script:k.Loop(0, 2, 'wipe'); Keep 0 1 0; Mov 1 1 4; $script:k.Op('endloop0')
    Put 1 20 ($Groups * [LineCall]::XBytes); Get 3 1 4; Keep 3 23 $w_.Wants; Get 4 1 8; Keep 4 23 $w_.Layer; Get 5 1 12; IfMoreThan 5 0 'told'; Imm 5 4; Label 'told'; Keep 5 23 $w_.Ahead; Put 21 21 4096; Get 5 21 0; IfIs 5 ([FeedCall]::Arena) 'arena'; Goto 'other'
    Label 'arena'; Get 6 21 12; Mov 7 21 128; Label 'seek'; IfMoreThan 6 0 'entry'; Goto 'other'; Label 'entry'; Get 5 7 0; $script:k.R3('eq', 0, 5, 4); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_found' }); Mov 7 7 32; Mov 6 6 -1; Goto 'seek'
    Label 'other'; Imm 0 3; Keep 0 23 44; $script:k.Leave()
    Label 'found'; Get 5 7 20; IfIs 5 ([LineCall]::Stream) 'known'; Goto 'other'; Label 'known'; Get 5 7 8; Sum 21 21 5
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-LineStacks $Groups 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    Lock $false
    # the four hands, and as the fifth the feeder
    foreach ($w in 0..4) {
        $top = $w -eq 4 ? 6 : $w + 1; $begin = $w -eq 4 ? 'feeder_' : 'hand'; Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; if ($w -eq 4) { Keep 20 7 12 } else { Imm 1 $w; Keep 1 7 12 }
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-LineStacks $Groups $top); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto $begin; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-LineStacks $Groups $top) - 8192); Keep 5 1 28; Tell
            Put 0 23 ($w_.Threads + 4 * $w); Mov 3 7; Far 2 $begin; Import 'qurt_thread_create'
        }
    }
    Opened; Since; Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'over'; Spent ($w_.Ticks + 0)
    Call 'matrix'; Since; Label 'over'
    if ($Emulate) { foreach ($w in 0..4) { Label "stay$w"; Breathe; Get 2 23 ($w -eq 4 ? $w_.Fed : $w_.Hands + 128 * $w + 12); IfMoreThan 2 0 "went$w"; Goto "stay$w"; Label "went$w" }; Imm 2 1; Keep 2 23 $w_.Finish; Label 'engine_wait'; Breathe; Get 2 23 $w_.Finish; IfMoreThan 2 1 'engine_gone'; Goto 'engine_wait'; Label 'engine_gone' }
    else { foreach ($w in 0..4) { Get 0 23 ($w_.Threads + 4 * $w); Put 1 23 788; Import 'qurt_thread_join' } }
    if (!$Stall) { Spent ($w_.Ticks + 20) }; Lock $true; Closing
    $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8); Call 'account'; Get 1 23 $w_.Quit; Imm 0 1; Imm 14 0; $script:k.R3('eq', 0, 1, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); Imm 0 2; Keep 0 23 44; $script:k.Leave(); Label 'fine'; Imm 0 1; Keep 0 23 44; $script:k.Leave()

    # ======== the feeder. r18 fast memory, r20 input, r21 given, r23 record, r26 the counters
    Label 'feeder_'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12; Put 26 23 $share
    foreach ($g in 0..($Groups - 1)) { Send ($d_.X + $g) { Put 10 20 ($g * [LineCall]::XBytes) } { Put 11 18 ($f.X + $g * [LineCall]::XBytes) } ([LineCall]::XBytes) }
    Send $d_.Small { Mov 10 21 } { Put 11 18 $f.Small } ([LineCall]::SmallBytes)
    Imm 24 0; Imm 19 0; Put 1 21 ([LineCall]::Stream); Keep 1 23 $w_.AskAt; Call 'feeder'
    Imm 0 0; if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; Keep 0 23 $w_.Engine; Tell; Imm 1 1; Keep 1 23 $w_.Fed; if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== a hand. r18 fast memory, r19 its room, r21 given, r22 its words (12 gone; ticks 16 making tiles, 20 finishing answers), r23 record, r26 the counters
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12; Put 26 23 $share
    Left 1 20 12; Put 19 23 $rooms; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Times 2 20 $f.WorkBytes; Put 3 18 $f.Work; Sum 2 2 3; Keep 2 1 8
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    Call 'line_start'; Call 'line'; Call 'line_end'
    Label 'leave'; Put 1 19 $h_.Limit; Get 29 1 4; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    Add-SendPart; Add-SettlePart
    # When a wait gave up, the ticks say why instead: tiles made or being made, answers finished or begun, batches here, how many jobs the place of the next batch's first tile last held, where the next copy would read from (from the record on),
    # what the engine said at the end, and of the next batch's descriptor its length with the done bit, its successor and its source (from the record on); then how many 16 rows have all codes of the first block. Keeps r16 to r27.
    Part 'account' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Get 1 23 $w_.Quit; IfMoreThan 1 0 'gave_up'; $script:k.Op('dealloc-return'); Label 'gave_up'
        Get 2 26 $c_.Arrived; And 3 2 ($d_.Tiles - 1); Left 3 3 7; Put 1 23 $w_.Descriptors; Sum 1 1 3; if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dcinva'; s = 1 }) }; Tell
        Keep 2 23 ($w_.Ticks + 8); Get 3 26 $c_.Make; Keep 3 23 $w_.Ticks; Get 3 26 $c_.Finish; Keep 3 23 ($w_.Ticks + 4); Left 3 2 1; And 3 3 15; Left 3 3 2; Put 4 26 $c_.Made; Sum 3 3 4; Get 3 3 0; Keep 3 23 ($w_.Ticks + 12)
        Get 3 23 $w_.AskAt; $script:k.R3('sub', 3, 3, 21); Keep 3 23 ($w_.Ticks + 16); Get 3 23 $w_.Engine; Keep 3 23 ($w_.Ticks + 20); Get 3 1 4; Keep 3 23 ($w_.Ticks + 24); Get 3 1 0; Keep 3 23 ($w_.Ticks + 28); Get 3 1 8; $script:k.R3('sub', 3, 3, 21); Keep 3 23 ($w_.Ticks + 32)
        Get 3 26 $c_.Blocks; Keep 3 23 ($w_.Ticks + 36); $script:k.Op('dealloc-return')
    }
    Add-ClaimParts
    # where things are for 16 rows: r24 the group, r20 which 16 of its 64, r25 both, 4 r24 + r20. r14 and r15 are lost
    function Near([int]$d, [long]$offset) { Get 14 19 $h_.Base; Put $d 14 $offset }
    function Rows([int]$d, [long]$at, [int]$bytes_) { Times 14 25 (16 * $bytes_); Put $d 18 $at; Sum $d $d 14 }
    function Coded([int]$d, [long]$at, [int]$group) { Times 14 24 $group; Put $d 18 $at; Sum $d $d 14; Left 14 20 9; Sum $d $d 14 }
    function Worth([int]$d, [int]$which) { Put $d 23 ($steps_ + 1024 * $which); Left 14 25 6; Sum $d $d 14 }          # as floats, what 1 is worth: 0 of x's codes, 1 of the product, 2 of x
    function Scales([int]$d) { Put $d 23 $scales_; Times 14 25 4352; Sum $d $d 14 }
    function Pieces([int]$d) { Put $d 23 $worths_; Times 14 25 640; Sum $d $d 14 }
    function Number([int]$d, [string]$name) { Put 15 21 $number[$name]; Get $d 15 0 }
    function Whose { Right 24 25 2; And 20 25 3 }
    # x to the norm's codes, and what a code is worth in the products of gate and up
    Part 'line_start' 'Group' {
        $script:k.Enter(); Label 'starting'; Bump $c_.First; Mov 25 1 -1; IfMoreThan 25 ($fours - 1) 'started'; Whose
        Imm 2 ([BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))); Worth 1 2; foreach ($i in 0..15) { Keep 2 1 (4 * $i) }
        Rows 0 $f.X 20480; Put 1 18 ($f.Small + $s.Gains); Coded 2 $f.Codes ([LineCall]::CodeBytes); Worth 3 0; Worth 4 2; Number 5 'Gains'; Number 6 'Share'; Call 'codes_5120'; Worth 0 0; Number 1 'GateUnit'; Scales 2; Call 'units'
        Worth 1 0; Worth 2 1; Number 3 'InnerUnit'; foreach ($i in 0..15) { Get 4 1 (4 * $i); $script:k.R3('sfmpy', 4, 4, 4); $script:k.R3('sfmpy', 4, 4, 3); Keep 4 2 (4 * $i) }
        Tell; Bump $c_.Coded; Goto 'starting'; Label 'started'; $script:k.Leave()
    }
    # What next? The matrix unit must not run dry, so first a tile, if fewer than the input's fourth word are ahead of it (4, where that says 0), the ones being made included; then the oldest answer; then a tile if there is room. r27 how often nothing was there
    Part 'line' 'Group' {
        $script:k.Enter(); Get 2 23 $w_.Ahead; Keep 2 19 $h_.Ahead; Label 'next'; Imm 27 0
        Label 'look'; Get 2 23 $w_.Multiplied; Get 3 26 $c_.Make; Get 1 19 $h_.Ahead; Sum 2 2 1; IfMore 2 3 'short'; Goto 'enough'; Label 'short'; Call 'make_one'; IfMoreThan 1 0 'made_one'
        Label 'enough'; Call 'finish_one'; IfMoreThan 1 0 'finished_one'; Call 'make_one'; IfMoreThan 1 0 'made_one'
        Get 2 26 $c_.Finish; IfMoreThan 2 ($items - 1) 'line_done'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'leave'
        if (!$Emulate -or $Stall) { Mov 27 27 1; Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_patient' }); Imm 7 99; Keep 7 23 $w_.Quit; Label 'patient' }; Breathe; Goto 'look'
        foreach ($one in @('made_one', 16), @('finished_one', 20)) { Label $one[0]; Clock; Get 13 19 $h_.Began; $script:k.R3('sub', 12, 12, 13); Get 13 22 $one[1]; Sum 12 12 13; Keep 12 22 $one[1]; Goto 'next' }
        Label 'line_done'; $script:k.Leave()
    }
    # the next tile to bytes, if it is here and a place is free: r1 = 1, otherwise 0
    Part 'make_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Make; IfMoreThan 16 ($jobs - 1) 'none_made'; Get 2 23 $w_.Multiplied; Mov 2 2 $Bytes; IfMore 2 16 'has_place'; Goto 'none_made'
        Label 'has_place'; Right 17 16 1; Get 2 26 $c_.Arrived; IfMore 2 17 'has_come'; Goto 'none_made'; Label 'has_come'; Put 0 26 $c_.Make; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'making'; Label 'none_made'; Imm 1 0; $script:k.Leave()
        # r24 the tile, r25 its grains, r27 its coefficients' number, r20 a job's bytes
        Label 'making'; Clock; Keep 12 19 $h_.Began; Left 1 16 2; Put 2 21 ([LineCall]::JobsAt); Sum 1 1 2; Get 22 1 0; Imm 25 5; Imm 27 1; Imm 20 ([LineCall]::JobBytes(0)); Right 1 22 24; IfMoreThan 1 0 'make_down'; Goto 'make_known'
        Label 'make_down'; Mov 25 1; Mov 27 1; Times 20 1 ([LineCall]::JobBytes(1)); Label 'make_known'; And 1 17 ($Ring - 1); Times 24 1 $f.RingBytes; Sum 24 24 18; And 1 16 1; $script:k.R3('mpyi', 1, 1, 20); Sum 24 24 1
        Mov 0 24; Times 1 25 ([LineCall]::Codes); Sum 1 1 24; if ($Deep) { And 3 16 ($Bytes - 2); And 2 16 1; Left 2 2 10 } else { And 3 16 ($Bytes - 1) }; Times 3 3 ([LineCall]::TileBytes); Put 4 18 $f.Bytes; Sum 3 3 4; if ($Deep) { Sum 3 3 2 }; Put 2 18 ($f.Small + ($Deep ? [LineCall]::Signed : [LineCall]::Masks)); Mov 5 25; Call 'make'
        # the unit's output tables, the low planes' as they come and the high planes' behind them, 8 places further down. The hands' part of the words goes where the answers will need it, because the tile's place is used again before:
        # the rest of each output's scale, twice, and for down how much finer its numbers are
        Times 1 25 ([LineCall]::Codes + [LineCall]::Scales); Sum 1 1 24; And 2 16 ($Bytes - 1); Times 2 2 ([LineCall]::Tables); Put 3 18 $f.Tables; Sum 2 2 3; Imm 4 ([HalfKernels]::Above()); $script:k.R2('vsplat', 2, 4); Imm 4 31744; $script:k.R2('vsplat', 3, 4)
        $script:k.Load('vload', 0, 1, 0); $script:k.R3('vshuffo-h', 4, 0, 0); Imm 4 1023; $script:k.R2('vsplat', 5, 4); $script:k.R3('vand', 5, 0, 5); And 3 22 15; Left 3 3 10; Put 4 18 $f.Rests; Sum 3 3 4; Right 4 22 16; And 4 4 7; Left 4 4 7; Sum 3 3 4; $script:k.Store('vstore', 4, 3, 0)
        IfIs 20 ([LineCall]::JobBytes(0)) 'no_finer'; $script:k.Store('vstore', 5, 3, 256); Label 'no_finer'
        $script:k.Loop(0, 27, 'tables'); $script:k.Load('vload', 0, 1, 0); $script:k.R3('vand', 0, 0, 3); $script:k.Load('vload', 1, 1, 128); $script:k.Store('vstore', 0, 2, 0); $script:k.Store('vstore', 1, 2, 128); $script:k.R3('vsub-w', 0, 0, 2); $script:k.Store('vstore', 0, 2, 256); $script:k.Store('vstore', 1, 2, 384); Mov 1 1 256; Mov 2 2 512; $script:k.Op('endloop0')
        Tell; And 1 16 15; Left 1 1 2; Put 2 26 $c_.Made; Sum 1 1 2; Mov 2 16 1; Keep 2 1 0; Imm 1 1; $script:k.Leave()
    }
    # the oldest answer that nobody has, 16 rows of a batch, if the matrix unit is through with it: r1 = 1, otherwise 0
    Part 'finish_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Finish; IfMoreThan 16 ($items - 1) 'none_finished'; if ($Groups -in 1, 2, 4) { Right 17 16 ([int][Math]::Log2($fours)) } else { Times 17 16 10923; Right 17 17 17 }; Left 1 17 4; Put 27 21 ([LineCall]::BatchesAt); Sum 27 27 1; Get 1 27 0; Get 2 23 $w_.Multiplied
        IfMore 1 2 'none_finished'; Put 0 26 $c_.Finish; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'finishing'; Label 'none_finished'; Imm 1 0; $script:k.Leave()
        # r22 the batch's sums, r27 what it is of
        Label 'finishing'; Clock; Keep 12 19 $h_.Began; Times 1 17 $fours; $script:k.R3('sub', 25, 16, 1); Whose; And 1 17 ($Places - 1); Times 1 1 $f.PlaceBytes; Put 22 18 $f.Planes; Sum 22 22 1
        Left 1 20 9; Sum 22 22 1; Get 1 27 4; Get 27 27 8; IfMoreThan 1 4 'into_five'; IfMoreThan 1 3 'into_four'
        # a strip: 128 columns of gate and of up, and their product
        Times 1 24 (8 * [LineCall]::Planes); Sum 0 22 1; Scales 1; Put 2 18 ($f.Small + $s.Silu); Rows 3 $f.Product 4096; Right 4 27 8; Left 4 4 9; Sum 3 3 4; And 4 27 1; Times 4 4 ($Groups * 262144); Sum 3 3 4; And 5 17 15; Left 5 5 10; Put 4 18 $f.Rests; Sum 5 5 4; Call 'silu'
        Tell; And 1 17 ($Places - 1); Left 1 1 2; Put 0 26 $c_.Places; Sum 0 0 1; Call 'bump'; And 16 27 255; Left 1 16 6; Put 0 26 $c_.Strips; Sum 0 0 1; Left 1 25 2; Sum 0 0 1; Call 'bump'; IfIs 1 8 'turn'; Goto 'finished'
        # the last strip of a piece: 16 rows of 1,024 to codes, piece r16 in place r17
        Label 'turn'; Mov 17 16; IfMoreThan 17 8 'past_eight'; Goto 'placed'; Label 'past_eight'; Mov 17 17 -9; Label 'placed'; Rows 0 $f.Product 4096; And 1 16 1; Times 1 1 ($Groups * 262144); Sum 0 0 1
        Coded 2 $f.Inner ([LineCall]::Rooms * [LineCall]::PieceBytes); Left 3 17 16; Sum 2 2 3; Left 4 17 6; Pieces 3; Sum 3 3 4; Worth 4 1; Call 'codes_1024'; Tell; Left 1 16 2; Put 0 26 $c_.Turned; Sum 0 0 1; Call 'bump'
        foreach ($b in 0..3) {
            $from, $many = [FeedCall]::Blocks()[$b]; if ($b -lt 3) { IfMoreThan 16 ($from + $many - 1) "behind$b" }
            Put 0 26 ($c_.InBlock + 64 * $b); Left 1 25 2; Sum 0 0 1; Call 'bump'; IfIs 1 $many "whole$b"; Goto 'finished'; Label "whole$b"
            Pieces 0; Mov 0 0 (64 * ($from % 9)); Number 1 'DownUnit'; Put 2 18 ($f.Into + 12288 * [int]($from % 9 -ne 0)); Times 3 25 24576; Sum 2 2 3; Mov 6 2 512; Imm 3 12; Imm 4 $many; Imm 5 23; Imm 7 -15; Call 'whole'; Tell; Bump ($c_.Blocks + 4 * $b); Goto 'finished'; if ($b -lt 3) { Label "behind$b" }
        }
        # two tiles of down, into x. r27 the first of them, and 65,536 times its block's first place
        foreach ($one in @('five', 5), @('four', 4)) {
            Label "into_$($one[0])"; Times 1 24 (2 * $one[1] * [LineCall]::Planes); Sum 0 22 1; Rows 3 $f.X 20480; And 4 27 255; Left 4 4 7; Sum 3 3 4; Put 1 18 $f.Into; Times 4 25 24576; Sum 1 1 4; if ($one[1] -eq 4) { Right 4 27 16; IfMoreThan 4 0 'other_half'; Goto 'this_half'; Label 'other_half'; Put 1 1 12288; Label 'this_half' }
            Get 6 1 512; And 2 17 15; Left 2 2 10; Put 4 18 $f.Rests; Sum 2 2 4; Mov 7 2 256; Call "add_$($one[0])"; Tell; And 1 17 ($Places - 1); Left 1 1 2; Put 0 26 $c_.Places; Sum 0 0 1; Call 'bump'; Goto 'finished'
        }
        Label 'finished'; Imm 1 1; $script:k.Leave()
    }
    # when all answers are in: x2 out, and digests of what is there: 0 x1's codes, 1 the last nine pieces', 2 x2
    Part 'line_end' 'Group' {
        $script:k.Enter(); foreach ($p in 0..($Places - 1)) { $all = $fours * @(0..([LineCall]::Batches - 1)).Where({ $_ % $Places -eq $p }).Count; Wait { param($to) Get 2 26 ($c_.Places + 4 * $p); IfMoreThan 2 ($all - 1) $to } 'leave' }
        function Digest([int]$slot, [scriptblock]$where, [int]$vectors, [int]$times_, [int]$apart) { Call 'digest_new'; foreach ($g in 0..($Groups - 1)) { Imm 24 $g; Put 25 20 (4 * $g); & $where; Imm 1 $vectors; Imm 2 $times_; Imm 3 $apart; Call 'digest' }; Imm 0 $slot; Call 'digest_out' }
        Digest 0 { Coded 0 $f.Codes ([LineCall]::CodeBytes) } 160 4 2048; Digest 1 { Coded 0 $f.Inner ([LineCall]::Rooms * [LineCall]::PieceBytes) } 288 4 2048; Digest 2 { Rows 0 $f.X 20480 } 1 2560 0
        foreach ($g in 0..($Groups - 1)) { Put 25 20 (4 * $g); Rows 0 $f.X 20480; Times 14 25 (16 * 20480); Put 3 23 8192; Sum 3 3 14; Imm 2 2560; $script:k.Loop(0, 2, "out$g"); $script:k.Load('vload', 0, 0, 0); $script:k.Store('vstore', 0, 3, 0); Mov 0 0 128; Mov 3 3 128; $script:k.Op('endloop0') }
        $script:k.Leave()
    }
    # what stays in registers from job to job; whatever waits takes some of them
    function Constants { if (!$Emulate -or $Touch) { Imm 11 31; Imm 13 ($Deep ? 2047 : 896); Imm 28 0 } }
    # The matrix unit's jobs, a tile at a time for all rows. r16 jobs done, r19 jobs that the feeder has cleared, as last seen. Nothing else is looked up or worked out here: the unit stands still meanwhile.
    # That a job's sums are there is told while the next job runs, because the unit would stand still until then; before the thread waits, it tells. Waits are timed by what was missing; with $Clocks also each job.
    # With $Deep a turn is two jobs, two tiles side by side.
    $also = $Deep ? 1 : 0
    Part 'matrix' 'Group' {
        $script:k.Enter(); Imm 16 0; Imm 19 0; Put 1 18 ($f.Planes + 4096); Keep 1 23 $w_.Ends; Constants; if (!$Emulate) { $script:k.Op('mxclracc') }
        Label 'job'; Mov 15 16 $also; IfMore 19 15 'cleared'; Get 19 23 $w_.Cleared; IfMore 19 15 'cleared'
        Since; Call 'settle'; Get 17 23 $w_.Why; Wait { param($to) Get 19 23 $w_.Cleared; Mov 15 16 $also; IfMore 19 15 $to } 'stopped'; Clock; Keep 12 23 500; Get 13 23 412; $script:k.R3('sub', 12, 12, 13); Sum 14 17 23; Get 13 14 $w_.Ticks; Sum 12 12 13; Keep 12 14 $w_.Ticks; Constants
        Label 'cleared'; if ($Clocks) { Since; Constants }; And 1 16 15; Left 1 1 5; Put 2 26 $c_.Next; Sum 1 1 2; foreach ($one in @(12, 0), @(9, 4), @(27, 8), @(25, 12), @(5, 16), @(2, 20), @(0, 24), @(8, 28)) { Get $one[0] 1 $one[1] }; if ($Deep) { Get 20 1 36 }
        if ($Deep) { DeepTiles ([LineCall]::Tables) } else { ByteTiles }; Keep ($Deep ? 20 : 9) 23 $w_.Ends; Mov 16 16 (1 + $also); if ($Clocks) { Spent ($w_.Ticks + 16) }; IfMoreThan 16 ($jobs - 1) 'last'; Goto 'job'; Label 'last'; Since; Call 'settle'; Label 'stopped'; $script:k.Leave()
    }
    # Copies, and the jobs that may begin: a job's tile must be bytes, its batch's place free, and its codes there. r24 batches asked for, r19 batches here, r17 jobs cleared, r22 the next one's word, r27 how often nothing moved
    Part 'feeder' 'Group' {
        $script:k.Enter(); Imm 24 0; Imm 19 0; Imm 17 0; Imm 27 0; Put 22 21 ([LineCall]::JobsAt)
        Label 'tend'; Sum 25 24 19; Sum 25 25 17; Call 'pump'; Get 2 23 $w_.Given; IfMoreThan 2 0 'clear'; Put 1 23 ($w_.Descriptors + $apart_ * $d_.Small); Done 2 1; IfMoreThan 2 0 'give'; Goto 'clear'; Label 'give'; Tell; Imm 1 1; Keep 1 23 $w_.Given
        Label 'clear'; IfMoreThan 17 ($jobs - 1) 'tended'; Imm 7 4; And 1 17 15; Left 1 1 2; Put 2 26 $c_.Made; Sum 1 1 2; Get 2 1 0; IfMore 2 17 'clear_tile'; Goto 'not_yet'
        Label 'clear_tile'; Imm 7 8; Get 20 22 0; And 16 20 65535; And 2 16 ($Places - 1); Times 9 2 $f.PlaceBytes; Put 3 18 $f.Planes; Sum 9 9 3; Left 2 2 2; Put 3 26 $c_.Places; Sum 2 2 3; Get 2 2 0; Right 3 16 ([int][Math]::Log2($Places)); Times 3 3 $fours; IfMore 3 2 'not_yet'
        Imm 7 12; Left 1 16 4; Put 2 21 ([LineCall]::BatchesAt); Sum 16 1 2; Get 2 16 12; Sum 2 2 26; Get 2 2 0; IfMoreThan 2 ($fours - 1) 'clear_codes'; Goto 'not_yet'
        # r8 the job's words: weights, sums, codes, from one 64 rows' codes and sums to the next's, readouts a tile, pairs of sets for each, output tables
        Label 'clear_codes'; And 8 17 15; Left 8 8 5; Put 2 26 $c_.Next; Sum 8 8 2; And 1 17 ($Bytes - 1); Times 1 1 ([LineCall]::TileBytes); Put 2 18 $f.Bytes; Sum 1 1 2; Keep 1 8 0; And 1 17 ($Bytes - 1); Times 1 1 ([LineCall]::Tables); Put 2 18 $f.Tables; Sum 1 1 2; Keep 1 8 28; Right 3 20 16; And 3 3 255; Right 2 20 24; IfMoreThan 2 0 'clear_down'
        Imm 2 1; Imm 0 20; Put 1 18 $f.Codes; Imm 5 (8 * [LineCall]::Planes); Imm 4 ([LineCall]::Planes); Imm 6 ([LineCall]::CodeBytes); Goto 'clear_known'
        Label 'clear_down'; Imm 0 4; Get 1 16 8; Right 1 1 16; Left 1 1 16; Put 4 18 $f.Inner; Sum 1 1 4; Imm 6 ([LineCall]::Rooms * [LineCall]::PieceBytes); Times 4 2 ([LineCall]::Planes); Left 5 4 1
        Label 'clear_known'; $script:k.R3('mpyi', 3, 3, 4); Sum 9 9 3; foreach ($one in @(9, 4), @(1, 8), @(6, 12), @(5, 16), @(2, 20), @(0, 24)) { Keep $one[0] 8 $one[1] }; Tell; Mov 17 17 1; Mov 22 22 4; Keep 17 23 $w_.Cleared; Goto 'clear'
        Label 'not_yet'; Keep 7 23 $w_.Why
        Label 'tended'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'fed_up'; IfMoreThan 17 ($jobs - 1) 'all_cleared'; Goto 'tend_on'; Label 'all_cleared'; IfMoreThan 19 ($jobs / 2 - 1) 'fed_up'
        Label 'tend_on'; Sum 1 24 19; Sum 1 1 17; Mov 27 27 1; IfMore 1 25 'moved'; Goto 'still'; Label 'moved'; Imm 27 0; Label 'still'
        if (!$Emulate -or $Stall) { Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_calm' }); Imm 7 98; Keep 7 23 $w_.Quit; Label 'calm' }; Breathe; Goto 'tend'
        Label 'fed_up'; $script:k.Leave()
    }
    # Weights as far ahead as there are places: one is free once both tiles of the batch that was there are bytes. And which batches are here, for the hands; only this thread looks at the descriptors.
    # A copy whose source goes over a boundary of 1 MiB: this thread reads a word behind it first, so that the page is known before the engine, which has no thread to find it for it, gets there
    Part 'pump' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'weigh'; IfMoreThan 24 ($jobs / 2 - 1) 'weighed'; Mov 5 24 (-$Ring); Imm 14 0; $script:k.R3('gt', 0, 14, 5); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_ask_batch' })
        Left 5 5 1; Put 4 26 $c_.Made; And 3 5 15; Left 3 3 2; Sum 3 3 4; Get 1 3 0; IfMore 1 5 'one_gone'; Goto 'weighed'; Label 'one_gone'; Get 1 3 4; Mov 5 5 1; IfMore 1 5 'ask_batch'; Goto 'weighed'
        Label 'ask_batch'; Left 5 24 3; Put 4 21 ([LineCall]::JobsAt); Sum 4 4 5; Get 4 4 0; Right 4 4 24; Imm 3 (2 * [LineCall]::JobBytes(0)); IfMoreThan 4 0 'ask_down'; Goto 'ask_known'; Label 'ask_down'; Times 3 4 (2 * [LineCall]::JobBytes(1)); Label 'ask_known'
        Get 10 23 $w_.AskAt; Sum 5 10 3; Keep 5 23 $w_.AskAt; Right 2 10 20; Mov 4 5 -1; Right 4 4 20; IfMore 4 2 'next_page'; Goto 'on_page'; Label 'next_page'; Left 4 4 20; Get 2 4 0; Label 'on_page'; And 5 24 ($Ring - 1); Times 11 5 $f.RingBytes; Sum 11 11 18; And 5 24 ($d_.Tiles - 1); Left 5 5 7; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'weigh'
        Label 'weighed'; IfMore 24 19 'awaited'; $script:k.Op('dealloc-return'); Label 'awaited'; And 5 19 ($d_.Tiles - 1); Left 5 5 7; Put 1 23 $w_.Descriptors; Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'arrived'; $script:k.Op('dealloc-return'); Label 'arrived'; Mov 19 19 1; Tell; Keep 19 26 $c_.Arrived; Goto 'weighed'
    }
    Add-CodesParts ($f.Small + $s.Columns)
    Add-DigestParts
    if ($Emulate) {
        Add-StandParts
        Add-ByteStandParts
    }
    $script:parts.Add(@{ Name = 'make'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_make' }) + ($Deep ? [TightKernels]::Unpack('make', $false, $true, $true) : [UnpackKernels]::Unpack('make')) })
    foreach ($one in @('row_norm', 'RowNorm', 'Short'), @('row_short', 'RowShort', 'Short'), @('tile_codes', 'TileCodes', 'Head'), @('whole', 'Whole', 'Half'), @('units', 'Units', 'Half')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + ([type]"$($one[2])Kernels")::($one[1])($one[0]) }) }
    foreach ($one in @('add_four', 4), @('add_five', 5)) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [HalfKernels]::Add($one[0], $one[1], 2, 20480) }) }
    $script:parts.Add(@{ Name = 'silu'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_silu' }) + [HalfKernels]::Silu('silu', 4096) })
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-LineOutput $Groups) + ($Emulate ? 16384 : 0); VtcmUsed = $f.End }
}
