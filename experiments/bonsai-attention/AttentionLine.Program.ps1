# The attention half of any of Bonsai 2.5 27B's 16 full attention layers as one line of work, 128 rows in one call: x comes in and x1 = x + attention(x) goes out, whole numbers of 2^-20. README.md, "The half as a line".
# Dot-source it where PSC's HexagonExecution faculty (StepList) and its kernels (Rows, Folds, Heads, Pairs, Sums, Unpack, Short, Halves, Attend) are loaded.
#
# The form is ../bonsai-feed/Line.Program.ps1's: the first thread has the matrix unit and nothing else, a feeder asks for copies and says what the unit may begin, four hands have the vector units. Copies bring 2-bit weights, hands turn them
# into bytes with each group's scale inside, and the unit adds up whole rows of inputs, or 1,024 for the last matrix, and gives its sums in 16 bits. What the heads do comes from AttentionCall.Program.ps1, and the numbers stay in 16 bits up to there.
# A hand has 16 rows of each 64 and takes them through the heads; making tiles and adding the last matrix' answers go to whoever is free. While a hand has other work it makes the next tile as soon as fewer than the input's sixth word are ahead.
# A block is 128 rows and starts at a multiple of 128, so it is one chunk of the kept keys and values. All six heads that one kept head serves, for all 128 rows, go through a chunk before the next one, so an older chunk is copied in once.
class AttentionLine {
    static [int] $XBytes = 1310720; static [int] $CodeBytes = 327680; static [int] $InnerBytes = 393216; static [int] $Digests = 4; static [int] $Arena = 0x41534E42; static [int] $Kind = 1
    # Jobs, a tile each: k and v, 32 outputs by 40 sets of 128 inputs, then q for one kept head after the other, and o, 32 outputs by 24 sets, half of its inputs at a time. Two jobs come in one copy: 2-bit weights, scales, and the unit's output
    # table for the low one of two planes, for o one for each 1,024 inputs.
    static [int] $First = 448; static [int] $Jobs = 768; static [int] $LongJob = 42496; static [int] $PieceJob = 26112; static [int] $TileBytes = 163840; static [int] $Tables = 1536
    static [int] $Ring = 4; static [int] $RingBytes = 87040; static [int] $Bytes = 8; static [int] $Places = 8; static [int] $SumBytes = 24576; static [int] $Batches = 160; static [int] $WorkBytes = 81920
    static [int] $PairBytes = 212992; static [int] $ChunkBytes = 131072; static [int] $GroupBytes = 393216; static [int] $StateBytes = 442368
    # the small tables, and behind them the jobs. Numbers, 4 bytes each: $Names, and from 128 on 32 bytes for a kept head: what 1 is worth in each of its six gates, in 1,024ths
    static [hashtable] Small() { return @{ Numbers = 0; Gates = 128; Masks = 512; Columns = 1024; Shorts = 2048; Sigmoid = 4096; AskGains = 4608; KeyGains = 5120; Gains = 5632; Signs = 15872; Signed = 40448; End = 40960 } }
    static [string[]] $Names = @('Gains', 'Share', 'Ask', 'Key', 'ValueUnit', 'ReadUnit', 'JoinedUnit'); static [int] $Stream = 40960
    static [int] RecordBytes() { return ([AttentionLine]::Stream + [AttentionLine]::First * [AttentionLine]::LongJob + ([AttentionLine]::Jobs - [AttentionLine]::First) * [AttentionLine]::PieceJob + 4095) -band -4096 }
    # Fast memory. Where things follow each other in one place: k's and v's sums and the keys as rows, then o's codes; x's codes, then o's sums; x, then q's sums, what the heads have read and the queries, and then x again.
    static [hashtable] Map() {
        [hashtable] $m = @{ Ring = 0 }; [int] $at = [AttentionLine]::Ring * [AttentionLine]::RingBytes; $m.Bytes = $at; $at += [AttentionLine]::Bytes * [AttentionLine]::TileBytes; $m.Codes = $at; $m.Sums = $at; $at += 2 * [AttentionLine]::CodeBytes
        $m.Inner = $at; $m.Kept = $at; $m.KeyRows = $at + 524288; $at += 2 * [AttentionLine]::InnerBytes; $m.Asks = $at; $m.X = $at; $at += 4 * [AttentionLine]::GroupBytes; $m.States = $at; $at += 2 * [AttentionLine]::StateBytes; $m.Asked = $at; $at += 393216
        $m.Pairs = $at; $at += 2 * [AttentionLine]::PairBytes; $m.New = $at; $at += 4 * [AttentionLine]::ChunkBytes; $m.Old = $at; $at += 2 * [AttentionLine]::ChunkBytes; $m.Left = $at; $at += 262144; $m.Work = $at; $at += 4 * [AttentionLine]::WorkBytes
        $m.Small = $at; $at += 40960; $m.Angles = $at; $at += 32768; $m.Tables = $at; $at += [AttentionLine]::Bytes * [AttentionLine]::Tables; $m.Rests = $at; $at += 128 * [AttentionLine]::First; $m.Last = $at; $at += 16384; $m.Into = $at; $at += 16384; $m.End = $at; return $m
    }
}
# how far into the output stack $n reaches, 1 to 4 the hands', 5 the engine's for -Emulate, 6 the feeder's; and all of the output
function Get-AttentionLineStacks([int]$n) { 8192 + 2 * [AttentionLine]::XBytes + 8192 * $n }
function Get-AttentionLineOutput { (Get-AttentionLineStacks 7) + 49152 }

function New-AttentionLineSteps([switch]$Emulate, [switch]$Stall, [switch]$Late, [switch]$Touch, [switch]$Deep, [long]$VtcmBytes = 8388608) {
    $f = [AttentionLine]::Map(); $s = [AttentionLine]::Small(); if ($f.End -gt $VtcmBytes) { throw "The parts take $($f.End) bytes of fast memory." }; if ($f.X + 2 * [AttentionLine]::XBytes -gt $f.Pairs) { throw 'x reaches what the last reads need.' }
    $Groups = 2; $jobs = [AttentionLine]::Jobs; $first_ = [AttentionLine]::First; $batches_ = [AttentionLine]::Batches; $number = @{}; $at = 0; foreach ($name in [AttentionLine]::Names) { $number[$name] = $s.Numbers + 4 * $at++ }; $x_ = [AttentionLine]::XBytes
    $rooms = Get-AttentionLineStacks 7; $share = $rooms + 32768; $steps_ = $share + 4096; $worths_ = $steps_ + 4096; $standAt = Get-AttentionLineStacks 6; $longAt = Get-AttentionLineOutput
    # the record (r23). Words of different threads are 64 bytes apart: the first thread's, the feeder's from 1,088 on, what the unit has done (512 to 520), a hand's 128 from 1,280 on: 0 groups of six heads it is through with, 4 stage, 8 older chunks gone
    # through, 12 gone, 20 and 24 heads softened and mixed, 28 groups asked, 32 and 36 ticks making tiles and finishing answers
    $w_ = @{ Ticks = 1024; Quit = 176; Layer = 180; Started = 256; Tail = 260; Head = 264; Finish = 268; Ahead = 272; Past = 384; Chunk = 388; Wants = 392; Kept = 396; Chunks = 420; AskAt = 424; Ends = 440; Stood = 444; Multiplied = 512; Scored = 516; Read = 520; Given = 640; Cleared = 704
        Threads = 768; About = 832; Hands = 1280; Mine = 1792; Fed = 1984; Why = 448; Descriptors = 2048; OldAt = 1088; OldLeft = 1092; OldAsked = 1096; Group = 1100; AskChunk = 1104; AskHead = 1108; Scores = 1112; Reads = 1116; PairAt = 1120; Back = 1128; Again = 1132; Here = 1152; Queued = 1216; Home = 1220 }
    # counters that several threads raise; for 16 jobs what the unit needs, 32 bytes each; and eight places for what the unit does for the heads, 16 bytes each
    $c_ = @{ Make = 128; Finish = 256; Arrived = 512; Coded = 640; Made = 768; Places = 896; Blocks = 1152; Next = 3072; Queue = 3584 }
    $d_ = @{ Tiles = 8; X = 8; Angles = 10; Small = 11; Again = 12; Kept = 14; Old = 18; Olds = 4 }
    $h_ = @{ Times = 0; Record = 384; General = 640; Digest = 1920; Limit = 2048; Stack = 2052; Base = 2056; Began = 2060; Look = 2068; Ahead = 2072; Softened = 2080; Seen = 2092; Minus = 2304; Ask = 2560; Key = 2816; Value = 3072; GateBy = 3200; State = 4096 }
    $fast_ = @{ Turned = 0; Codes = 20480; Turned1 = 65536; Codes1 = 69632; Scores = 0; Reads = 8192; Shares = 24576; Less = 28672; Queries = 32768 }
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    . "$PSScriptRoot/AttentionCall.Steps.ps1"; . "$PSScriptRoot/../bonsai-feed/Line.Steps.ps1"
    function And([int]$d, [int]$a, [int]$v) { Imm 14 $v; $script:k.R3('and', $d, $a, 14) }
    function Right([int]$d, [int]$a, [int]$n) { $script:k.I('lsr-i', $d, $a, $n) }
    function Bump([int]$offset) { Put 0 23 ($share + $offset); Call 'bump' }
    function Number([int]$d, [string]$name) { Put 15 21 $number[$name]; Get $d 15 0 }

    # ======== the first thread. r18 fast memory, r20 input, r21 the layer's record, r23 record, r26 the counters
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0); Put 26 23 $share
    Imm 0 0; foreach ($o in @(44; 0..9 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Scored, $w_.Read, $w_.Given, $w_.Fed, $w_.Why, $w_.Cleared, $w_.Here, $w_.Queued, $w_.Home; 0..11 | ForEach-Object { $w_.OldAt + 4 * $_ }; 0..3 | ForEach-Object { foreach ($o in 0, 4, 8, 12, 20, 24, 28, 32, 36) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    Mov 1 26; Imm 2 1024; $script:k.Loop(0, 2, 'wipe'); Keep 0 1 0; Mov 1 1 4; $script:k.Op('endloop0')
    # behind x: how many positions came before, whether digests are wanted, the layer, where the kept keys and values are, in pages from the arena's first, and how many chunks of 128 positions a kept head has room for; tiles to keep ahead, or 0
    Put 1 20 (2 * $x_); foreach ($one in @(0, 'Past'), @(4, 'Wants'), @(8, 'Layer'), @(16, 'Chunks')) { Get 3 1 $one[0]; Keep 3 23 $w_[$one[1]] }; Get 4 23 $w_.Layer; Get 5 1 20; IfMoreThan 5 0 'told'; Imm 5 4; Label 'told'; Keep 5 23 $w_.Ahead
    Put 21 21 4096; Get 5 1 12; Left 5 5 12; Sum 5 5 21; Keep 5 23 $w_.Kept; Keep 5 23 $w_.OldAt; Get 2 23 $w_.Past; And 3 2 127; IfIs 3 0 'whole_chunk'; Goto 'other'; Label 'whole_chunk'; Right 3 2 7; Keep 3 23 $w_.Chunk; Keep 3 23 $w_.OldLeft
    Get 5 21 0; IfIs 5 ([AttentionLine]::Arena) 'arena'; Goto 'other'
    Label 'arena'; Get 6 21 12; Mov 7 21 128; Label 'seek'; IfMoreThan 6 0 'entry'; Goto 'other'; Label 'entry'; Get 5 7 0; $script:k.R3('eq', 0, 5, 4); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_found' }); Mov 7 7 32; Mov 6 6 -1; Goto 'seek'
    Label 'other'; Imm 0 3; Keep 0 23 44; $script:k.Leave()
    Label 'found'; Get 5 7 4; IfIs 5 ([AttentionLine]::Kind) 'kind'; Goto 'other'; Label 'kind'; Get 5 7 20; IfIs 5 ([AttentionLine]::Stream) 'known'; Goto 'other'; Label 'known'; Get 5 7 8; Sum 21 21 5
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-AttentionLineStacks 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Call 'engine'; Label 'engine_made' }
    Lock $false
    foreach ($w in 0..4) {
        $top = $w -eq 4 ? 6 : $w + 1; $begin = $w -eq 4 ? 'feeder_' : 'hand'; Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; if ($w -eq 4) { Keep 20 7 12 } else { Imm 1 $w; Keep 1 7 12 }
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-AttentionLineStacks $top); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto $begin; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-AttentionLineStacks $top) - 8192); Keep 5 1 28; Tell
            Put 0 23 ($w_.Threads + 4 * $w); Mov 3 7; Far 2 $begin; Import 'qurt_thread_create'
        }
    }
    Opened; Since; Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'over'; Spent ($w_.Ticks + 0)
    Call 'matrix'; Since; Label 'over'
    if ($Emulate) { foreach ($w in 0..4) { Label "stay$w"; Breathe; Get 2 23 ($w -eq 4 ? $w_.Fed : $w_.Hands + 128 * $w + 12); IfMoreThan 2 0 "went$w"; Goto "stay$w"; Label "went$w" }; Imm 2 1; Keep 2 23 $w_.Finish; Label 'engine_wait'; Breathe; Get 2 23 $w_.Finish; IfMoreThan 2 1 'engine_gone'; Goto 'engine_wait'; Label 'engine_gone' }
    else { foreach ($w in 0..4) { Get 0 23 ($w_.Threads + 4 * $w); Put 1 23 788; Import 'qurt_thread_join' } }
    if (!$Stall) { Spent ($w_.Ticks + 20) }; Lock $true; Closing
    $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8); Get 1 23 $w_.Quit; Imm 0 1; Imm 14 0; $script:k.R3('eq', 0, 1, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); Imm 0 2; Keep 0 23 44; $script:k.Leave(); Label 'fine'; Imm 0 1; Keep 0 23 44; $script:k.Leave()

    # ======== the feeder. r18 fast memory, r20 input, r21 given, r23 record, r26 the counters
    Label 'feeder_'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12; Put 26 23 $share
    foreach ($g in 0, 1) { Send ($d_.X + $g) { Put 10 20 ($g * $x_) } { Put 11 18 ($f.X + $g * $x_) } $x_ }; Send $d_.Angles { Put 10 20 (2 * $x_ + 128) } { Put 11 18 $f.Angles } 32768; Send $d_.Small { Mov 10 21 } { Put 11 18 $f.Small } $s.End
    Put 1 21 ([AttentionLine]::Stream); Keep 1 23 $w_.AskAt; Call 'feeder'
    if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; Tell; Imm 1 1; Keep 1 23 $w_.Fed; if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== a hand. r18 fast memory, r19 its room, r20 which one it is, r21 given, r22 its words, r23 record
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12
    Left 1 20 13; Put 19 23 $rooms; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Times 2 20 ([AttentionLine]::WorkBytes); Put 3 18 $f.Work; Sum 2 2 3; Keep 2 1 8; Imm 2 0; Keep 2 1 0
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    Call 'keep'; Call 'heads'; Call 'join_all'
    Label 'leave'; Put 1 19 $h_.Limit; Get 29 1 4; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    Add-SendPart; Add-SettlePart; Add-ClaimParts
    function Stage([int]$n) { Tell; Imm 1 $n; Keep 1 22 4 }
    function Near([int]$d, [long]$offset) { Get 14 19 $h_.Base; Put $d 14 $offset }
    # r{d} = fast memory + an address + this hand's first row of 16, $row bytes each. r14 and r15 are lost
    function Mine([int]$d, [long]$at, [int]$row) { Put $d 18 $at; Times 14 20 (16 * $row); Sum $d $d 14 }
    # for the 16 rows that r25 says, 4 times the group of 64 in r24 and which of its four in r20: what 1 is worth in each row, as floats: 0 of x's codes, 1 of what is read, 2 of x; of o's codes, 64 bytes a piece
    function Worth([int]$d, [int]$which) { Put $d 23 ($steps_ + 1024 * $which); Left 14 25 6; Sum $d $d 14 }
    function Pieces([int]$d) { Put $d 23 $worths_; Times 14 25 384; Sum $d $d 14 }
    function Rows([int]$d, [long]$at, [int]$bytes_) { Times 14 25 (16 * $bytes_); Put $d 18 $at; Sum $d $d 14 }
    function Coded([int]$d, [long]$at, [int]$group) { Times 14 24 $group; Put $d 18 $at; Sum $d $d 14; Left 14 20 9; Sum $d $d 14 }
    function Slice([int]$g) { Imm 24 $g; Mov 25 20 (4 * $g) }
    # the digest of what this hand made: pieces of $vectors vectors, $apart bytes from one to the next, for both groups of 64 rows
    function Digest([int]$slot, [scriptblock]$where, [int]$vectors, [int]$times_, [int]$apart, [int[]]$of = (0, 1)) { Call 'digest_new'; foreach ($g in $of) { Slice $g; & $where; Imm 1 $vectors; Imm 2 $times_; Imm 3 $apart; Call 'digest' }; Imm 0 $slot; Call 'digest_out' }
    function Until-Multiplied([int]$many) { Wait { param($to) Get 2 23 $w_.Multiplied; IfMoreThan 2 ($many - 1) $to } 'leave' -OfHand }

    # a hand between two pieces of its own work: the next tile, if few are ahead; and while it waits: the next tile, if there is a place
    Part 'tend' 'Group' { $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Get 2 23 $w_.Multiplied; Put 3 23 ($share + $c_.Make); Get 3 3 0; Get 1 19 $h_.Ahead; Sum 2 2 1; IfMore 2 3 'tend_make'; $script:k.Op('dealloc-return'); Label 'tend_make'; Call 'make_one'; $script:k.Op('dealloc-return') }
    Part 'fold_some' 'Group' { $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Call 'make_one'; $script:k.Op('dealloc-return') }
    # four rows' numbers for AttendKernels.Inputs: f = four floats at r0 times r1, to record r2
    Part 'by_four' 'Group' {
        $r_ = 4, 5, 6, 7; foreach ($i in 0..3) { Get $r_[$i] 0 (4 * $i) }; foreach ($i in 0..3) { $script:k.R3('sfmpy', $r_[$i], $r_[$i], 1) }; $script:k.R3('max', 8, 4, 5); $script:k.R3('max', 9, 6, 7); $script:k.R3('max', 8, 8, 9); Right 8 8 23; Imm 9 141; $script:k.R3('sub', 8, 9, 8)
        Imm 9 0; $script:k.R3('max', 8, 8, 9); Imm 9 15; $script:k.R3('min', 8, 8, 9); Keep 8 2 16; Left 8 8 23; $script:k.Float(9, 1); Sum 8 8 9; $script:k.Float(9, 0.5); foreach ($i in 0..3) { $script:k.R3('sfmpy', $r_[$i], $r_[$i], 8) }; foreach ($i in 0..3) { $script:k.R3('sfadd', $r_[$i], $r_[$i], 9) }
        foreach ($i in 0..3) { $script:k.R2('conv-sf2w-chop', $r_[$i], $r_[$i]) }; Imm 9 32767; foreach ($i in 0..3) { $script:k.R3('min', $r_[$i], $r_[$i], 9) }; foreach ($i in 0..3) { $script:k.Store('store-h', $r_[$i], 2, 8 + 2 * (0, 2, 1, 3)[$i]) }; $script:k.Op('return')
    }
    # x to the norm's codes, then the block's keys and values to the chunk that stays
    Part 'keep' 'Group' {
        $script:k.Enter(); Get 2 23 $w_.Ahead; Keep 2 19 $h_.Ahead
        foreach ($g in 0, 1) {
            Slice $g; foreach ($one in @(2, ''), @(1, 'ReadUnit')) { if ($one[1]) { Number 2 $one[1] } else { Imm 2 ([BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))) }; Worth 1 $one[0]; foreach ($i in 0..15) { Keep 2 1 (4 * $i) } }
            Call 'tend'; Rows 0 $f.X 20480; Put 1 18 ($f.Small + $s.Gains); Coded 2 $f.Codes ([AttentionLine]::CodeBytes); Worth 3 0; Worth 4 2; Number 5 'Gains'; Number 6 'Share'; Call 'codes_5120'; Tell; Bump $c_.Coded
        }
        Digest 0 { Coded 0 $f.Codes ([AttentionLine]::CodeBytes) } 160 4 2048
        foreach ($one in @($h_.Ask, 6, 65536, 2048, 512, 3072, 'Ask'), @($h_.Key, 4, 32768, 1024, 512, 2048, 'Key')) { Put 16 19 $one[0]; foreach ($i in 0..4) { Imm 1 $one[1 + $i]; Keep 1 16 (4 * $i) }; Number 1 $one[6]; Keep 1 16 20 }; Put 16 19 $h_.Value; Imm 1 4; Keep 1 16 0; Imm 1 131072; Keep 1 16 4
        # keys over their root mean square and turned, as rows; half a panel of the chunk holds 32 positions' keys side by side, so once all hands have made theirs, each takes one head's to the chunk
        Until-Multiplied 32
        foreach ($g in 0, 1) { foreach ($q in 0..3) {
            Mine 0 ($f.Kept + 262144 * $g + 128 * $q) 32; Mine 1 ($f.KeyRows + 131072 * $g + 8192 * $q) 2048; Put 2 19 $h_.Key; Put 3 18 ($f.Small + $s.KeyGains); Mine 4 ($f.Angles + 16384 * $g + 1024 * $q) 256; Put 5 18 $f.Rests; Call 'asks'; Call 'tend'
        } }; Stage 2
        Wait { param($to) Least 2 4; IfMoreThan 2 1 $to } 'leave' -OfHand
        foreach ($panel in 0..3) { Put 0 18 ($f.KeyRows + 65536 * $panel); Left 1 20 9; Sum 0 0 1; Put 1 18 ($f.New + 32768 * ($panel -shr 1) + 1024 * ($panel -band 1)); Left 2 20 17; Sum 1 1 2; Imm 2 2048; Imm 3 16384; Call 'columns32'; Call 'tend' }
        Until-Multiplied 64
        foreach ($g in 0, 1) { Slice $g; foreach ($q in 0..3) {
            Worth 0 0; Mov 0 0 (16 * $q); Number 1 'ValueUnit'; Put 2 19 $h_.Value; Call 'by_four'
            Mine 0 ($f.Kept + 131072 + 262144 * $g + 128 * $q) 32; Put 1 18 ($f.New + 65536 + 32768 * $g + 128 * $q); Right 2 20 1; Left 2 2 11; Sum 1 1 2; And 2 20 1; Left 2 2 9; Sum 1 1 2; Put 2 19 $h_.Value; Put 5 18 ($f.Rests + 4096); Call 'inputs'; Call 'tend'
        } }; Stage 3
        $script:k.Leave()
    }
    # A pair: one head's 64 rows by one chunk. r27 the head, 0 to 5 for the first 64 rows and 6 to 11 for the others; Softened says how many this hand has made, and with that the place
    function Place([int]$d, [int]$n, [long]$offset) { Imm 15 1; $script:k.R3('and', $d, $n, 15); Times $d $d ([AttentionLine]::PairBytes); Put $d $d ($f.Pairs + $offset); Sum $d $d 18; Left 15 20 9; Sum $d $d 15 }
    # r{d} += r{head} $each, and for the other 64 rows $other more, less the six heads
    function OfHead([int]$d, [int]$head, [int]$each, [int]$other, [string]$name) { Times 14 $head $each; Sum $d $d 14; IfMoreThan $head 5 "$name"; Goto "${name}_on"; Label $name; Put $d $d ($other - 6 * $each); Label "${name}_on" }
    Part 'heads' 'Group' {
        $script:k.Enter(); Put 1 19 $h_.Minus; Imm 2 -8388608; $script:k.R2('vsplat', 0, 2); $script:k.Store('vstore', 0, 1, 0); Put 1 19 $h_.Softened; Imm 2 0; foreach ($o in 0, 4, 8) { Keep 2 1 $o }; Imm 16 0
        Label 'group'; Wait { param($to) Times 3 16 96; Mov 3 3 159; Get 2 23 $w_.Multiplied; IfMore 2 3 $to } 'leave' -OfHand
        foreach ($g in 0, 1) { foreach ($q in 0..3) {
            And 1 16 1; Times 1 1 786432; Mine 0 ($f.Asks + [AttentionLine]::GroupBytes * $g + 128 * $q) 32; Sum 0 0 1; Near 1 $fast_.Queries; Put 2 19 $h_.Ask; Put 3 18 ($f.Small + $s.AskGains); Mine 4 ($f.Angles + 16384 * $g + 1024 * $q) 256; Times 5 16 12288; Put 6 18 ($f.Rests + 8192); Sum 5 5 6; Call 'asks'
            foreach ($head in 0..5) { Near 0 ($fast_.Queries + 512 * $head); Imm 1 3072; Mine 2 ($f.Asked + 196608 * $g + 32768 * $head + 128 * $q) 32; Imm 3 16384; Imm 4 4; Imm 5 1; Imm 6 0x00800080; Imm 7 0x80008000L; Call 'quads' }; Call 'tend'
        } }
        # no position seen yet
        foreach ($g in 0, 1) { Mine 1 ($f.States + [AttentionLine]::StateBytes * $g) 6912; Imm 2 96; $script:k.R3('vxor', 0, 0, 0); $script:k.Loop(0, 2, "state$g"); foreach ($q in 0..8) { $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128 }; $script:k.Op('endloop0') }
        Put 1 19 $h_.State; Imm 2 192; Imm 3 -1073741824; Imm 4 0; $script:k.Loop(0, 2, 'first'); Keep 3 1 0; Keep 4 1 4; Mov 1 1 16; $script:k.Op('endloop0'); Tell; Mov 1 16 1; Keep 1 22 28
        Wait { param($to) Least 2 4; IfMoreThan 2 2 $to } 'leave' -OfHand
        # a chunk of 128 positions after the other, a head after the other: the matrix unit makes the scores, the hands their shares, the unit the reads, the hands add them up. A head's reads are taken once the next one's shares are made
        Imm 17 0; Label 'chunk'; Get 1 23 $w_.Chunk; IfMore 1 17 'older'; Left 1 16 17; Put 25 18 $f.New; Sum 25 25 1; Goto 'gaze'
        Label 'older'; Get 27 23 $w_.Chunk; $script:k.R3('mpyi', 27, 27, 16); Sum 27 27 17; Wait { param($to) Get 2 23 $w_.Here; IfMore 2 27 $to } 'leave' -OfHand; And 25 27 1; Left 25 25 17; Put 1 18 $f.Old; Sum 25 25 1
        Label 'gaze'; foreach ($part in 0..3) { Put 0 25 (32768 * ($part -shr 1) + 1024 * ($part -band 1)); Imm 1 16384; Imm 2 8; Near 3 ($fast_.Less + 128 * $part); Call 'less' }
        # a row sees the block's own positions up to its own
        Imm 1 0; Get 2 23 $w_.Chunk; IfMore 2 17 'all_seen'; Left 1 20 4; Mov 1 1 1; Label 'all_seen'; Put 2 19 $h_.Seen; Keep 1 2 0
        Imm 27 0; Label 'head'; Call 'soften_head'; Put 1 19 $h_.Softened; Get 1 1 0; Get 2 22 24; Mov 2 2 1; IfMore 1 2 'mix_one'; Goto 'mixed_one'; Label 'mix_one'; Call 'mix_head'; Label 'mixed_one'; Mov 27 27 1; IfMoreThan 27 11 'looked'; Goto 'head'
        Label 'looked'; Get 1 23 $w_.Chunk; Mov 17 17 1; IfMore 17 1 'attended'; Goto 'chunk'; Label 'attended'; Call 'mix_head'
        # by the gate, and then o's codes, a step for each 1,024 inputs. Three groups of 1,024 are two of six heads: the last two heads of the first wait for the next group's first two
        foreach ($g in 0, 1) {
            Slice $g; foreach ($head in 0..5) { Worth 0 0; Put 1 21 ($s.Gates + 4 * $head); Left 2 16 5; Sum 1 1 2; Get 1 1 0; Put 2 19 ($h_.GateBy + 128 * $head); Call 'units' }
            And 1 16 1; IfIs 1 1 "odd$g"
            function Gated([int]$head, [scriptblock]$to, [int]$stride) { foreach ($q in 0..3) {
                And 1 16 1; Times 1 1 786432; Mine 0 ($f.Asks + [AttentionLine]::GroupBytes * $g + 65536 * $head + 32768 + 128 * $q) 32; Sum 0 0 1; & $to $q; Mine 1 ($f.States + [AttentionLine]::StateBytes * $g + 27648 * $q + 128 + 1152 * $head) 6912; Put 2 18 ($f.Small + $s.Sigmoid)
                Times 4 16 6144; Put 5 18 ($f.Small + $s.Signs + 1024 * $head); Sum 4 4 5; Times 5 16 12288; Put 6 18 ($f.Rests + 8192 + 2048 * $head + 1024); Sum 5 5 6; Imm 6 6912; Imm 7 $stride; Put 8 19 ($h_.GateBy + 128 * $head + 16 * $q); Call 'gates' }; Call 'tend' }
            function Piece([int]$more) { Near 0 0; Right 17 16 1; Times 17 17 3; Mov 17 17 $more; Coded 2 $f.Inner ([AttentionLine]::InnerBytes); Left 3 17 16; Sum 2 2 3; Left 4 17 6; Pieces 3; Sum 3 3 4; Worth 4 1; Call 'codes_1024'; Call 'tend' }
            foreach ($head in 0..3) { Gated $head { param($q) Near 3 (16384 * $q + 1024 * $head) } 4096 }; Piece 0; foreach ($head in 4, 5) { Gated $head { param($q) Rows 3 ($f.Left + 8192 * $q + 1024 * ($head - 4)) 2048 } 2048 }; Goto "gated$g"
            Label "odd$g"; foreach ($head in 0, 1) { Gated $head { param($q) Near 3 (16384 * $q + 2048 + 1024 * $head) } 4096 }; Rows 0 $f.Left 2048; Near 1 0; Imm 2 16; $script:k.Loop(1, 2, "rows$g"); Imm 3 16; $script:k.Loop(0, 3, "move$g"); $script:k.Load('vload', 0, 0, 0); $script:k.Store('vstore', 0, 1, 0); Mov 0 0 128; Mov 1 1 128; $script:k.Op('endloop0'); Mov 1 1 1024; Mov 1 1 1024; $script:k.Op('endloop1'); Piece 1
            foreach ($head in 2..5) { Gated $head { param($q) Near 3 (16384 * $q + 1024 * ($head - 2)) } 4096 }; Piece 2
            # half of o's inputs are there, in these rows: what its sums are worth
            Right 17 16 1; Pieces 0; Times 1 17 192; Sum 0 0 1; Number 1 'JoinedUnit'; Put 2 18 $f.Into; Left 3 25 11; Sum 2 2 3; Left 3 17 10; Sum 2 2 3; Mov 6 2 512; Imm 3 12; Imm 4 3; Imm 5 23; Imm 7 -15; Call 'whole'; Tell; Left 1 17 2; Put 0 23 ($share + $c_.Blocks); Sum 0 0 1; Call 'bump'; Label "gated$g"
        }
        Tell; Mov 16 16 1; Keep 16 22 0; IfMoreThan 16 3 'all_groups'; Goto 'group'; Label 'all_groups'; Stage 4; $script:k.Leave()
    }
    # A hand's part of one pair
    Part 'soften_head' 'Group' {
        $script:k.Enter(); Put 1 19 $h_.Softened; Get 16 1 0; Mov 24 27; Wait { param($to) Get 2 23 $w_.Scored; IfMore 2 16 $to } 'leave' -OfHand
        Place 0 16 0; Near 1 $fast_.Scores; Imm 2 512; Near 3 $fast_.Less; Imm 4 4; Imm 5 4; Imm 6 128; Call 'join'
        Near 25 $fast_.Scores; Near 26 $fast_.Shares; Put 27 19 $h_.State; OfHead 27 24 16 1536 'soften_other'; Put 2 19 $h_.Seen; Get 17 2 0; IfMoreThan 17 0 'seen_some'; Goto 'seen_on'; Label 'seen_some'; IfMoreThan 24 5 'seen_more'; Goto 'seen_on'; Label 'seen_more'; Mov 17 17 64; Label 'seen_on'; Imm 24 16; Put 2 19 $h_.General; Imm 1 23637; Keep 1 2 4
        Label 'soften_row'; Mov 0 25; Mov 1 26; Mov 3 27; Put 2 19 $h_.General; Imm 4 128; IfMoreThan 17 0 'some_seen'; Goto 'see'; Label 'some_seen'; Mov 4 17; Mov 17 17 1; Label 'see'; Keep 4 2 0; Call 'soften'
        Put 25 25 512; Put 26 26 256; Mov 27 27 96; Mov 24 24 -1; IfMoreThan 24 0 'soften_row'
        Near 0 $fast_.Shares; Imm 1 256; Place 2 16 196608; Imm 3 8192; Imm 4 2; Imm 5 4; Imm 6 0; Imm 7 0; Call 'quads'
        Tell; Mov 16 16 1; Put 1 19 $h_.Softened; Keep 16 1 0; Keep 16 22 20; Call 'tend'; $script:k.Leave()
    }
    Part 'mix_head' 'Group' {
        $script:k.Enter(); Get 16 22 24; Wait { param($to) Get 2 23 $w_.Read; IfMore 2 16 $to } 'leave' -OfHand
        Place 0 16 65536; Near 1 $fast_.Reads; Imm 2 1024; Put 3 19 $h_.Minus; Imm 4 8; Imm 5 4; Imm 6 0; Call 'join'
        Near 25 $fast_.Reads; Put 1 19 $h_.Softened; Get 24 1 4; Mine 26 ($f.States + 128) 6912; OfHead 26 24 1152 ([AttentionLine]::StateBytes) 'mix_other'; Put 27 19 $h_.State; OfHead 27 24 16 1536 'mix_state'; Imm 17 16
        Label 'mix_row'; Mov 0 25; Mov 1 26; Mov 2 27; Call 'mix'; Put 25 25 1024; Put 26 26 6912; Mov 27 27 96; Mov 17 17 -1; IfMoreThan 17 0 'mix_row'
        # the next head, and after the last the next chunk: an older one's place is free once all hands have gone through it
        Mov 24 24 1; IfMoreThan 24 11 'mix_chunk'; Goto 'mix_told'; Label 'mix_chunk'; Imm 24 0; Put 1 19 $h_.Softened; Get 2 1 8; Get 3 23 $w_.Chunk; IfMore 3 2 'mix_old'; Imm 2 0; Keep 2 1 8; Goto 'mix_told'
        Label 'mix_old'; Mov 2 2 1; Keep 2 1 8; Get 3 22 8; Mov 3 3 1; Tell; Keep 3 22 8
        Label 'mix_told'; Put 1 19 $h_.Softened; Keep 24 1 4; Tell; Mov 16 16 1; Keep 16 22 24; Call 'tend'; $script:k.Leave()
    }
    # o's tiles and answers, whoever is free; then x1 goes out. r27 how often nothing was there
    Part 'join_all' 'Group' {
        $script:k.Enter(); Label 'next'; Imm 27 0
        Label 'look'; Get 2 23 $w_.Multiplied; Put 3 23 ($share + $c_.Make); Get 3 3 0; Get 1 19 $h_.Ahead; Sum 2 2 1; IfMore 2 3 'short'; Goto 'enough'; Label 'short'; Call 'make_one'; IfMoreThan 1 0 'next'
        Label 'enough'; Call 'finish_one'; IfMoreThan 1 0 'next'; Call 'make_one'; IfMoreThan 1 0 'next'
        Put 2 23 ($share + $c_.Finish); Get 2 2 0; IfMoreThan 2 (8 * $batches_ - 1) 'line_done'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'leave'
        if (!$Emulate -or $Stall) { Mov 27 27 1; Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_patient' }); Imm 7 99; Keep 7 23 $w_.Quit; Label 'patient' }; Breathe; Goto 'look'
        Label 'line_done'; foreach ($p in 0..([AttentionLine]::Places - 1)) { Wait { param($to) Put 2 23 ($share + $c_.Places + 4 * $p); Get 2 2 0; IfMoreThan 2 (8 * $batches_ / [AttentionLine]::Places - 1) $to } 'leave' }
        # digests: 0 x's codes, 1 a head's kept keys and values, 2 o's codes, 3 x1
        Digest 1 { Left 0 20 17; Put 1 18 $f.New; Sum 0 0 1 } 1 1024 0 (, 0); Digest 2 { Coded 0 $f.Inner ([AttentionLine]::InnerBytes) } 192 4 2048; Digest 3 { Rows 0 $f.X 20480 } 1 2560 0
        foreach ($g in 0, 1) { Slice $g; Rows 0 $f.X 20480; Times 14 25 (16 * 20480); Put 3 23 8192; Sum 3 3 14; Imm 2 2560; $script:k.Loop(0, 2, "out$g"); $script:k.Load('vload', 0, 0, 0); $script:k.Store('vstore', 0, 3, 0); Mov 0 0 128; Mov 3 3 128; $script:k.Op('endloop0') }
        $script:k.Leave()
    }
    # the next tile to bytes, if it is here and a place is free: r1 = 1, otherwise 0. r16 the job, r17 its batch
    Part 'make_one' 'Group' {
        $script:k.Enter(); Put 26 23 $share; Get 16 26 $c_.Make; IfMoreThan 16 ($jobs - 1) 'none_made'; Get 2 23 $w_.Multiplied; Mov 2 2 ([AttentionLine]::Bytes); IfMore 2 16 'has_place'; Goto 'none_made'
        Label 'has_place'; Right 17 16 1; Get 2 26 $c_.Arrived; IfMore 2 17 'has_come'; Goto 'none_made'; Label 'has_come'; Put 0 26 $c_.Make; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'making'; Label 'none_made'; Imm 1 0; $script:k.Leave()
        # r24 the tile, r25 its grains, r27 its output tables, r20 a job's bytes
        Label 'making'; Clock; Keep 12 19 $h_.Began; Imm 20 ([AttentionLine]::LongJob); Imm 25 5; Imm 27 1; IfMoreThan 16 ($first_ - 1) 'make_piece'; Goto 'make_known'; Label 'make_piece'; Imm 20 ([AttentionLine]::PieceJob); Imm 25 3; Imm 27 3; Label 'make_known'
        And 1 17 ([AttentionLine]::Ring - 1); Times 24 1 ([AttentionLine]::RingBytes); Sum 24 24 18; And 1 16 1; $script:k.R3('mpyi', 1, 1, 20); Sum 24 24 1
        Mov 0 24; Times 1 25 8192; Sum 1 1 24; if ($Deep) { And 3 16 ([AttentionLine]::Bytes - 2); And 2 16 1; Left 2 2 10 } else { And 3 16 ([AttentionLine]::Bytes - 1) }; Times 3 3 ([AttentionLine]::TileBytes); Put 4 18 $f.Bytes; Sum 3 3 4; if ($Deep) { Sum 3 3 2 }; Put 2 18 ($f.Small + ($Deep ? $s.Signed : $s.Masks)); Mov 5 25; Call 'make'
        # the unit's output tables, the low planes' as they come and the high planes' behind them, 8 places further down. The hands' part of the words: the rest of each output's scale, twice, and for o how much finer its numbers are
        Times 1 25 8448; Sum 1 1 24; And 2 16 ([AttentionLine]::Bytes - 1); Times 2 2 ([AttentionLine]::Tables); Put 3 18 $f.Tables; Sum 2 2 3; Imm 4 ([HalfKernels]::Above()); $script:k.R2('vsplat', 2, 4); Imm 4 31744; $script:k.R2('vsplat', 3, 4)
        $script:k.Load('vload', 0, 1, 0); $script:k.R3('vshuffo-h', 4, 0, 0); Imm 4 1023; $script:k.R2('vsplat', 5, 4); $script:k.R3('vand', 5, 0, 5); IfMoreThan 16 ($first_ - 1) 'rest_piece'; Left 3 16 7; Put 4 18 $f.Rests; Sum 3 3 4; $script:k.Store('vstore', 4, 3, 0); Goto 'rest_on'
        Label 'rest_piece'; And 3 17 15; Left 3 3 10; Put 4 18 $f.Last; Sum 3 3 4; And 4 16 1; Left 4 4 7; Sum 3 3 4; $script:k.Store('vstore', 4, 3, 0); $script:k.Store('vstore', 5, 3, 256); Label 'rest_on'
        $script:k.Loop(0, 27, 'tables'); $script:k.Load('vload', 0, 1, 0); $script:k.R3('vand', 0, 0, 3); $script:k.Load('vload', 1, 1, 128); $script:k.Store('vstore', 0, 2, 0); $script:k.Store('vstore', 1, 2, 128); $script:k.R3('vsub-w', 0, 0, 2); $script:k.Store('vstore', 0, 2, 256); $script:k.Store('vstore', 1, 2, 384); Mov 1 1 256; Mov 2 2 512; $script:k.Op('endloop0')
        Tell; And 1 16 15; Left 1 1 2; Put 2 26 $c_.Made; Sum 1 1 2; Mov 2 16 1; Keep 2 1 0; Clock; Get 13 19 $h_.Began; $script:k.R3('sub', 12, 12, 13); Get 13 22 32; Sum 12 12 13; Keep 12 22 32; Imm 1 1; $script:k.Leave()
    }
    # the oldest of o's answers that nobody has, 16 rows of two tiles by half of the inputs, if the matrix unit is through with it and x is back: r1 = 1, otherwise 0
    Part 'finish_one' 'Group' {
        $script:k.Enter(); Put 26 23 $share; Get 2 23 $w_.Home; IfMoreThan 2 0 'x_there'; Goto 'none_finished'; Label 'x_there'; Get 16 26 $c_.Finish; IfMoreThan 16 (8 * $batches_ - 1) 'none_finished'; Right 17 16 3; Left 1 17 1; Put 1 1 ($first_ + 2); Get 2 23 $w_.Multiplied; IfMore 1 2 'none_finished'
        Put 0 26 $c_.Finish; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'finishing'; Label 'none_finished'; Imm 1 0; $script:k.Leave()
        # r25 which 16 rows, r20 and r24 as Rows wants them, r27 the batch in its half
        Label 'finishing'; Clock; Keep 12 19 $h_.Began; And 25 16 7; Right 24 25 2; And 20 25 3; And 1 17 ([AttentionLine]::Places - 1); Times 1 1 (2 * [AttentionLine]::SumBytes); Put 0 18 $f.Sums; Sum 0 0 1; Times 1 24 ([AttentionLine]::SumBytes); Sum 0 0 1; Left 1 20 9; Sum 0 0 1
        Put 1 18 $f.Into; Left 2 25 11; Sum 1 1 2; Mov 27 17; IfMoreThan 17 ($batches_ / 2 - 1) 'second_half'; Goto 'this_half'; Label 'second_half'; Mov 27 27 (-$batches_ / 2); Mov 1 1 1024; Label 'this_half'
        Rows 3 $f.X 20480; Left 4 27 8; Sum 3 3 4; Get 6 1 512; And 2 17 15; Left 2 2 10; Put 4 18 $f.Last; Sum 2 2 4; Mov 7 2 256; Call 'add_three'; Tell; And 1 17 ([AttentionLine]::Places - 1); Left 1 1 2; Put 0 26 $c_.Places; Sum 0 0 1; Call 'bump'
        Clock; Get 13 19 $h_.Began; $script:k.R3('sub', 12, 12, 13); Get 13 22 36; Sum 12 12 13; Keep 12 22 36; Imm 1 1; $script:k.Leave()
    }
    # what stays in registers from job to job; whatever waits takes some of them
    function Constants { if (!$Emulate -or $Touch) { Imm 11 31; Imm 13 ($Deep ? 2047 : 896); Imm 28 0 } }
    # The matrix unit's jobs, and between them what the heads need: scores and reads come first. r16 jobs done, r19 jobs that the feeder has cleared, as last seen, r24 scores and reads done. Nothing else is looked up or worked out here.
    # With $Deep a turn is two jobs, two tiles side by side.
    $also = $Deep ? 1 : 0
    Part 'matrix' 'Group' {
        $script:k.Enter(); Imm 16 0; Imm 19 0; Imm 24 0; Put 1 18 ($f.Kept + 4096); Keep 1 23 $w_.Ends; Constants; if (!$Emulate) { $script:k.Op('mxclracc') }
        Label 'job'; Get 2 23 $w_.Queued; IfMore 2 24 'attend'; Mov 15 16 $also; IfMore 19 15 'cleared'; Get 19 23 $w_.Cleared; IfMore 19 15 'cleared'
        Since; Call 'settle'; Get 17 23 $w_.Why; Wait { param($to) Get 19 23 $w_.Cleared; Mov 15 16 $also; IfMore 19 15 $to; Get 2 23 $w_.Queued; IfMore 2 24 $to } 'stopped'; Clock; Keep 12 23 500; Get 13 23 412; $script:k.R3('sub', 12, 12, 13); Sum 14 17 23; Get 13 14 $w_.Ticks; Sum 12 12 13; Keep 12 14 $w_.Ticks; Constants; Goto 'job'
        Label 'attend'; Since; Call 'settle'; And 1 24 7; Left 1 1 4; Put 2 26 $c_.Queue; Sum 1 1 2; Get 20 1 4; Get 22 1 8; Get 25 1 12; Get 2 1 0; IfMoreThan 2 0 'attend_read'
        foreach ($set in 0, 1) { Mov 0 20; Put 1 22 (32768 * $set); Put 2 25 (32768 * $set); Put 3 18 ($f.Small + $s.Columns); Call 'unit_score' }; Put 2 25 (32768 + 28672); Get 3 2 0; Get 3 2 2048; Tell; Get 2 23 $w_.Scored; Mov 2 2 1; Keep 2 23 $w_.Scored; Goto 'attend_done'
        Label 'attend_read'; foreach ($set in 0..3) { Mov 0 20; Put 1 22 (4096 * $set); Put 2 25 (32768 * $set); Put 3 18 ($f.Small + $s.Columns); Call 'unit_read' }; Put 2 25 (3 * 32768 + 28672); Get 3 2 0; Get 3 2 2048; Tell; Get 2 23 $w_.Read; Mov 2 2 1; Keep 2 23 $w_.Read
        Label 'attend_done'; Spent ($w_.Ticks + 24); Mov 24 24 1; Constants; if (!$Emulate) { $script:k.Op('mxclracc') }; Goto 'job'
        Label 'cleared'; And 1 16 15; Left 1 1 5; Put 2 26 $c_.Next; Sum 1 1 2; foreach ($one in @(12, 0), @(9, 4), @(27, 8), @(25, 12), @(5, 16), @(2, 20), @(0, 24), @(8, 28)) { Get $one[0] 1 $one[1] }
        if ($Deep) { Get 20 1 36; DeepTiles ([AttentionLine]::Tables) } else { ByteTiles }; Keep ($Deep ? 20 : 9) 23 $w_.Ends; Mov 16 16 (1 + $also); IfMoreThan 16 ($jobs - 1) 'last'; Goto 'job'; Label 'last'; Since; Call 'settle'; Label 'stopped'; $script:k.Leave()
    }
    # Copies, the jobs that may begin, and the heads' scores and reads. r24 batches asked for, r19 batches here, r17 jobs cleared, r27 how often nothing moved
    Part 'feeder' 'Group' {
        $script:k.Enter(); Imm 24 0; Imm 19 0; Imm 17 0; Imm 27 0
        Label 'tend_all'; Sum 25 24 19; Sum 25 25 17; Call 'pump'; Call 'olds'; Call 'queue'; Call 'moves'; Get 2 23 $w_.Given; IfMoreThan 2 0 'clear'; Put 1 23 ($w_.Descriptors + 64 * $d_.Small); Done 2 1; IfMoreThan 2 0 'give'; Goto 'clear'; Label 'give'; Tell; Imm 1 1; Keep 1 23 $w_.Given
        Label 'clear'; IfMoreThan 17 ($jobs - 1) 'tended'; Imm 7 4; And 1 17 15; Left 1 1 2; Put 2 26 $c_.Made; Sum 1 1 2; Get 2 1 0; IfMore 2 17 'clear_tile'; Goto 'not_yet'
        # r9 where its sums go, r5 from one 64 rows' to the next, r1 the codes, r6 likewise, r0 pairs of sets for a readout, r2 readouts
        Label 'clear_tile'; IfMoreThan 17 ($first_ - 1) 'clear_join'; IfMoreThan 17 63 'clear_ask'
        Imm 7 12; Get 2 26 $c_.Coded; IfMoreThan 2 7 'clear_keep'; Goto 'not_yet'; Label 'clear_keep'; Times 9 17 4096; Put 3 18 $f.Kept; Sum 9 9 3; Imm 5 262144; Goto 'clear_row'
        Label 'clear_ask'; Mov 16 17 -64; Times 3 16 10923; Right 3 3 20; Times 2 3 96; $script:k.R3('sub', 16, 16, 2); IfMoreThan 3 1 'clear_later'; Goto 'clear_free'; Label 'clear_later'; Imm 7 8; Least 2 0; Mov 4 3 -2; IfMore 2 4 'clear_free'; Goto 'not_yet'
        Label 'clear_free'; And 4 3 1; Times 4 4 786432; Times 9 16 4096; Sum 9 9 4; Put 3 18 $f.Asks; Sum 9 9 3; Imm 5 ([AttentionLine]::GroupBytes)
        Label 'clear_row'; Imm 0 20; Imm 2 1; Put 1 18 $f.Codes; Imm 6 ([AttentionLine]::CodeBytes); Goto 'clear_known'
        Label 'clear_join'; Mov 16 17 (-$first_); Right 4 16 1; And 2 4 ([AttentionLine]::Places - 1); Times 9 2 (2 * [AttentionLine]::SumBytes); Put 3 18 $f.Sums; Sum 9 9 3; And 3 16 1; Times 3 3 12288; Sum 9 9 3
        Imm 7 8; Left 3 2 2; Put 1 26 $c_.Places; Sum 1 1 3; Get 1 1 0; Right 3 4 ([int][Math]::Log2([AttentionLine]::Places)); Left 3 3 3; IfMore 3 1 'not_yet'
        Imm 7 12; Put 1 18 $f.Inner; Put 2 26 $c_.Blocks; IfMoreThan 16 ($batches_ - 1) 'clear_second'; Goto 'clear_half'; Label 'clear_second'; Put 1 1 196608; Mov 2 2 4; Label 'clear_half'; Get 2 2 0; IfMoreThan 2 7 'clear_codes'; Goto 'not_yet'
        Label 'clear_codes'; Imm 6 ([AttentionLine]::InnerBytes); Imm 5 ([AttentionLine]::SumBytes); Imm 0 4; Imm 2 3
        Label 'clear_known'; And 8 17 15; Left 8 8 5; Put 3 26 $c_.Next; Sum 8 8 3; And 3 17 ([AttentionLine]::Bytes - 1); Times 4 3 ([AttentionLine]::TileBytes); Put 10 18 $f.Bytes; Sum 4 4 10; Keep 4 8 0; Times 4 3 ([AttentionLine]::Tables); Put 10 18 $f.Tables; Sum 4 4 10; Keep 4 8 28
        foreach ($one in @(9, 4), @(1, 8), @(6, 12), @(5, 16), @(2, 20), @(0, 24)) { Keep $one[0] 8 $one[1] }; Tell; Mov 17 17 1; Keep 17 23 $w_.Cleared; Goto 'clear'
        Label 'not_yet'; Keep 7 23 $w_.Why
        Label 'tended'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'fed_up'; IfMoreThan 17 ($jobs - 1) 'all_cleared'; Goto 'tend_on'; Label 'all_cleared'; Get 2 23 $w_.Home; IfMoreThan 2 0 'fed_up'
        Label 'tend_on'; Sum 1 24 19; Sum 1 1 17; Mov 27 27 1; IfMore 1 25 'moved'; Goto 'still'; Label 'moved'; Imm 27 0; Label 'still'
        if (!$Emulate -or $Stall) { Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_calm' }); Imm 7 98; Keep 7 23 $w_.Quit; Label 'calm' }; Breathe; Goto 'tend_all'
        Label 'fed_up'; $script:k.Leave()
    }
    # Weights as far ahead as there are places: one is free once both tiles of the batch that was there are bytes. And which batches are here, for the hands; only the feeder looks at the descriptors.
    # A copy whose source goes over a boundary of 1 MiB: this thread reads a word behind it first, so that the page is known before the engine, which has no thread to find it for it, gets there
    Part 'pump' 'Group' {
        $ring_ = [AttentionLine]::Ring; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'weigh'; IfMoreThan 24 ($jobs / 2 - 1) 'weighed'; Mov 5 24 (-$ring_); Imm 14 0; $script:k.R3('gt', 0, 14, 5); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_ask_batch' })
        Left 5 5 1; Put 4 26 $c_.Made; And 3 5 15; Left 3 3 2; Sum 3 3 4; Get 1 3 0; IfMore 1 5 'one_gone'; Goto 'weighed'; Label 'one_gone'; Get 1 3 4; Mov 5 5 1; IfMore 1 5 'ask_batch'; Goto 'weighed'
        Label 'ask_batch'; Imm 3 (2 * [AttentionLine]::LongJob); IfMoreThan 24 ($first_ / 2 - 1) 'ask_piece'; Goto 'ask_known'; Label 'ask_piece'; Imm 3 (2 * [AttentionLine]::PieceJob); Label 'ask_known'
        Get 10 23 $w_.AskAt; Sum 5 10 3; Keep 5 23 $w_.AskAt; Right 2 10 20; Mov 4 5 -1; Right 4 4 20; IfMore 4 2 'next_page'; Goto 'on_page'; Label 'next_page'; Left 4 4 20; Get 2 4 0; Label 'on_page'; And 5 24 ($ring_ - 1); Times 11 5 ([AttentionLine]::RingBytes); Sum 11 11 18; And 5 24 ($d_.Tiles - 1); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'weigh'
        Label 'weighed'; IfMore 24 19 'awaited'; $script:k.Op('dealloc-return'); Label 'awaited'; And 5 19 ($d_.Tiles - 1); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'arrived'; $script:k.Op('dealloc-return'); Label 'arrived'; Mov 19 19 1; Tell; Keep 19 26 $c_.Arrived; Goto 'weighed'
    }
    # Older chunks of keys and values, two places, as far ahead as the hands let it
    Part 'olds' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Get 5 23 $w_.OldAsked; Get 6 23 $w_.Here; IfMore 5 6 'old_coming'; Goto 'old_asking'
        Label 'old_coming'; And 5 6 ($d_.Olds - 1); Left 5 5 6; Put 1 23 ($w_.Descriptors + 64 * $d_.Old); Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'old_here'; Goto 'old_asking'; Label 'old_here'; Get 6 23 $w_.Here; Mov 6 6 1; Tell; Keep 6 23 $w_.Here
        Label 'old_asking'; Get 5 23 $w_.OldAsked; Get 4 23 $w_.Chunk; Left 4 4 2; IfMore 4 5 'old_more'; $script:k.Op('dealloc-return'); Label 'old_more'; Least 4 8; Mov 4 4 2; IfMore 4 5 'old_ask'; $script:k.Op('dealloc-return')
        Label 'old_ask'; Mov 4 5 1; Keep 4 23 $w_.OldAsked; Get 10 23 $w_.OldAt; And 4 5 1; Left 11 4 17; Put 4 18 $f.Old; Sum 11 11 4; Imm 3 ([AttentionLine]::ChunkBytes); And 5 5 ($d_.Olds - 1); Left 5 5 6; Put 1 23 ($w_.Descriptors + 64 * $d_.Old); Sum 1 1 5; Call 'send'
        # the next one: of this kept head, or the next head's first
        Get 10 23 $w_.OldAt; Put 10 10 ([AttentionLine]::ChunkBytes); Get 2 23 $w_.OldLeft; Mov 2 2 -1; IfMoreThan 2 0 'old_same'; Get 2 23 $w_.Chunk; Get 3 23 $w_.Chunks; $script:k.R3('sub', 3, 3, 2); Left 3 3 17; Sum 10 10 3; Label 'old_same'; Keep 10 23 $w_.OldAt; Keep 2 23 $w_.OldLeft; $script:k.Op('dealloc-return')
    }
    # What the unit does next for the heads, in the order in which it can: a pair's reads once all hands have its shares; a pair's scores once its queries and its chunk are there and one of the two places is free. Entries: 0 scores or 1 reads, then the routine's three addresses
    Part 'queue' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'queue_more'; Get 2 23 $w_.Reads; Get 3 23 $w_.Scores; IfMore 3 2 'queue_read'; Goto 'no_read'; Label 'queue_read'; Least 4 20; IfMore 4 2 'read_now'; Goto 'no_read'
        Label 'read_now'; Mov 4 2 1; Keep 4 23 $w_.Reads; And 4 2 1; Left 5 4 2; Sum 5 5 23; Get 9 5 $w_.PairAt; Put 9 9 65536; Times 4 4 ([AttentionLine]::PairBytes); Put 10 18 $f.Pairs; Sum 10 10 4; Put 8 10 196608; Put 10 10 65536; Imm 7 1; Goto 'queue_put'
        Label 'no_read'; Get 4 23 $w_.Chunk; Mov 4 4 1; Times 4 4 48; IfMore 4 3 'score_due'; $script:k.Op('dealloc-return'); Label 'score_due'; Least 4 24; Mov 4 4 2; IfMore 4 3 'score_room'; $script:k.Op('dealloc-return')
        Label 'score_room'; Get 5 23 $w_.Group; Least 4 28; IfMore 4 5 'score_asked'; $script:k.Op('dealloc-return')
        Label 'score_asked'; Get 6 23 $w_.AskChunk; Get 7 23 $w_.Chunk; IfMore 7 6 'score_old'; Left 9 5 17; Put 4 18 $f.New; Sum 9 9 4; Goto 'score_now'
        Label 'score_old'; $script:k.R3('mpyi', 7, 7, 5); Sum 7 7 6; Get 4 23 $w_.Here; IfMore 4 7 'score_here'; $script:k.Op('dealloc-return'); Label 'score_here'; And 9 7 1; Left 9 9 17; Put 4 18 $f.Old; Sum 9 9 4
        Label 'score_now'; Mov 4 3 1; Keep 4 23 $w_.Scores; And 4 3 1; Left 7 4 2; Sum 7 7 23; Keep 9 7 $w_.PairAt; Times 4 4 ([AttentionLine]::PairBytes); Put 10 18 $f.Pairs; Sum 10 10 4; Get 8 23 $w_.AskHead; Mov 11 8 1; Left 8 8 15; Put 4 18 $f.Asked; Sum 8 8 4
        IfMoreThan 11 11 'score_chunk'; Keep 11 23 $w_.AskHead; Goto 'score_put'; Label 'score_chunk'; Imm 11 0; Keep 11 23 $w_.AskHead; Mov 6 6 1; Get 4 23 $w_.Chunk; IfMore 6 4 'score_group'; Keep 6 23 $w_.AskChunk; Goto 'score_put'; Label 'score_group'; Keep 11 23 $w_.AskChunk; Mov 5 5 1; Keep 5 23 $w_.Group; Label 'score_put'; Imm 7 0
        # r2 and r3: reads and scores before this one. No more than four can be waiting, because there are two places
        Label 'queue_put'; Sum 2 2 3; And 3 2 7; Left 3 3 4; Put 4 26 $c_.Queue; Sum 3 3 4; Keep 7 3 0; Keep 8 3 4; Keep 9 3 8; Keep 10 3 12; Tell; Mov 2 2 1; Keep 2 23 $w_.Queued; Goto 'queue_more'
    }
    # Once each: the chunk goes back to the cache when the keys and values are made, and x comes again for the last matrix when the hands are through with the heads
    Part 'moves' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Get 2 23 $w_.Back; IfMoreThan 2 0 'went_back'; Least 2 4; IfMoreThan 2 2 'go_back'; $script:k.Op('dealloc-return'); Label 'go_back'; Imm 2 1; Keep 2 23 $w_.Back
        foreach ($head in 0..3) { Send ($d_.Kept + $head) { Put 10 18 ($f.New + 131072 * $head) } { Get 2 23 $w_.Chunks; Times 2 2 $head; Get 3 23 $w_.Chunk; Sum 2 2 3; Left 2 2 17; Get 11 23 $w_.Kept; Sum 11 11 2 } ([AttentionLine]::ChunkBytes) }; $script:k.Op('dealloc-return')
        Label 'went_back'; Get 2 23 $w_.Again; IfMoreThan 2 0 'went_again'; Least 2 4; IfMoreThan 2 3 'go_again'; $script:k.Op('dealloc-return'); Label 'go_again'; Imm 2 1; Keep 2 23 $w_.Again
        foreach ($g in 0, 1) { Send ($d_.Again + $g) { Put 10 20 ($g * $x_) } { Put 11 18 ($f.X + $g * $x_) } $x_ }; $script:k.Op('dealloc-return')
        Label 'went_again'; Get 2 23 $w_.Home; IfMoreThan 2 0 'at_home'; Put 1 23 ($w_.Descriptors + 64 * ($d_.Again + 1)); Done 2 1; IfMoreThan 2 0 'home'; Label 'at_home'; $script:k.Op('dealloc-return'); Label 'home'; Tell; Imm 1 1; Keep 1 23 $w_.Home; $script:k.Op('dealloc-return')
    }
    Add-CodesParts ($f.Small + $s.Shorts); Add-DigestParts
    $script:parts.Add(@{ Name = 'make'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_make' }) + ($Deep ? [TightKernels]::Unpack('make', $false, $true, $true) : [UnpackKernels]::Unpack('make')) })
    foreach ($one in @('row_norm', 'RowNorm', 'Short'), @('row_short', 'RowShort', 'Short'), @('tile_codes', 'TileCodes', 'Head'), @('whole', 'Whole', 'Half'), @('units', 'Units', 'Half'), @('asks', 'Asks', 'Attend'), @('inputs', 'Inputs', 'Attend'), @('gates', 'Gates', 'Attend'), @('soften', 'Soften', 'Head'), @('mix', 'Mix', 'Head')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + ([type]"$($one[2])Kernels")::($one[1])($one[0]) }) }
    foreach ($one in @('quads', 'Quads'), @('columns32', 'Columns32'), @('less', 'Less'), @('join', 'Join')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [PairKernels]::($one[1])($one[0]) }) }
    $script:parts.Add(@{ Name = 'add_three'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_add_three' }) + [HalfKernels]::Add('add_three', 3, 2, 20480) })
    # last, because the stand-ins are long and the others' jumps are not
    if ($Emulate) { Add-StandParts; Add-ByteStandParts }; Add-PairParts $f.End
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-AttentionLineOutput) + ($Emulate ? 16384 : 0); VtcmUsed = $f.End }
}
