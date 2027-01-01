# Any of the 16 full attention layers of Bonsai 2.5 27B in one call, 64 rows: the steps of its program, for the phone and, with -Emulate, for QEMU. README.md, "The layer in one call".
# Dot-source it where PSC's HexagonExecution faculty (StepList) and its kernels (Rows, Folds, Heads of transfer/hexagon-kernels) are loaded.
#
# Roles, as in the Kokoro generator: the first thread owns the matrix unit and the copies, four others ("hands") own 16 rows each, from the first step to the last. A tile's weights
# and the table for the step behind the matrix unit come in one copy, in the order in which the tiles are used, each once. Every thread says how far it is in a word of its own, and
# waits for others only where it needs what they make; a hand that attends folds whatever tile is ready between two queries.
#
# What changes with -Emulate, because QEMU has no matrix unit, no DMA, no fast memory and no QuRT: the multiply of a set of 128 inputs is the routine Stand, which gives the same
# sums; the copies are done by one more thread, which walks the same descriptors; threads are Linux's; the locks are left out. All else is the same steps.
class AttentionCall {
    # fast memory, 8 MiB. What the matrix unit reads and writes does not cross 4 MiB. Pairs: two places for one head by one chunk of 128 positions each, its scores' bytes, its reads' and its shares'; the feed forward's codes stand there later.
    static [int] $PairBytes = 212992; static [int] $RoomBytes = 8192
    static [hashtable] Fast() { return @{ Ring = 0; Planes = 425984; Codes = 1212416; Small = 1605632; X = 1759232; Work = 3069952; Angles = 3332096; N = 3352576; E = 4925440; Asked = 6498304; States = 6694912; New = 7137280; Old = 7661568; Pairs = 7923712; InnerCodes = 7923712; Spare = 8349696; End = 8388608 } }
    # the small tables' parts, the same in what is given and in fast memory
    static [hashtable] Small() { return @{ Numbers = 0; Silu = 1024; AskGains = 1408; KeyGains = 1920; Columns = 4096; N1 = 8192; N2 = 18432; E = 28672; Inner = 40960; Keys = 75776; Values = 79872; Asks = 83968; Joined = 133120; End = 153600 } }
    # the numbers, 4 bytes each: gains' tops as RowTimes wants them, what 1 is worth after each matrix over what it was worth in its row's codes, and ReadUnit, what 1 is worth in what the heads read
    static [string[]] $Numbers = @('N1', 'N2', 'E', 'Inner', 'Ask', 'Key', 'AskUnit', 'ValueUnit', 'ReadUnit', 'JoinedUnit', 'GateUnit', 'InnerUnit', 'DownUnit')
    static [int] $Ring = 4; static [int] $RingBytes = 106496; static [int] $Places = 4; static [int] $PlaneBytes = 196608; static [int] $Digests = 80; static [int] $Attention = 608; static [int] $Whole = 4416; static [int] $Feed = 3808
    static [int] $XBytes = 1310720; static [int] $ChunkBytes = 131072
    # Nothing in the program belongs to one layer. Behind x stand, 4 bytes each: how many positions came before this block, whether digests are wanted, the layer's number, where the kept keys and
    # values are (pages of 4,096 bytes from the arena's first), and how many chunks of 128 positions a kept head has room for. The layer is looked up in the head of its arena, ../bonsai-weight-pack's
    # (4,096 bytes: 'BNSA', which arena, of how many, how many layers, bytes; from 128 on 32 bytes a layer: number, kind, where it starts, bytes, where its lines and its tiles are, how many tiles, its
    # small tables' bytes). A layer's record: the small tables, the passes' table, the tiles in batches.
    static [int] $Arena = 0x41534E42; static [int] $Kind = 1; static [int] $Tiles = 153600; static [int] $Stream = 157696
    # The matrix unit's work in order, as passes: matrix, first output, tiles of 32 outputs, first set of 128 inputs, sets, where the codes and N are, N's bytes from row to row, the stage that every hand must have reached; and for a matrix whose
    # sums are added to x as they are folded, 1 or 2, which of the hands' two tables of row numbers goes with it.
    # $part is whole, half (to x1) or feed (from x1, the feed forward half alone).
    static [object[]] Passes([string] $part) {
        [hashtable] $f = [AttentionCall]::Fast(); [Collections.Generic.List[object]] $made = [Collections.Generic.List[object]]::new(); [int] $slot = 786432
        if ($part -ne 'feed') {
            $made.Add(@('self_attn.k_proj', 0, 32, 0, 40, $f.Codes, ($f.N + $slot), 4096, 1)); $made.Add(@('self_attn.v_proj', 0, 32, 0, 40, $f.Codes, ($f.N + $slot + 262144), 4096, 1))
            for ([int] $g = 0; $g -lt 4; $g++) { $made.Add(@('self_attn.q_proj', (3072 * $g), 96, 0, 40, $f.Codes, ($f.N + $slot * ($g -band 1)), 12288, 1)) }
            $made.Add(@('self_attn.o_proj', 0, 160, 0, 48, $f.Codes, $f.E, 20480, 4))
        }
        if ($part -ne 'half') {
            for ([int] $s = 0; $s -le 17; $s++) {
                if ($s -lt 17) { $made.Add(@('mlp.gate_proj', (1024 * $s), 32, 0, 40, $f.Codes, $f.N, 4096, 5)); $made.Add(@('mlp.up_proj', (1024 * $s), 32, 0, 40, $f.Codes, ($f.N + 262144), 4096, 5)) }
                if ($s) { $made.Add(@('mlp.down_proj', 0, 160, (8 * ($s - 1)), 8, ($f.InnerCodes + 65536 * (($s - 1) -band 1)), $f.X, 20480, (5 + $s), (1 + (($s - 1) -band 1)))) }
            }
        }
        return $made.ToArray()
    }
    # What is paid once: a job is one tile, or five of down's small ones, and has one place for its planes; a batch of weights is two jobs, one copy. In a batch stand all its 2-bit weights, then each tile's steps and seed.
    static [int] Together([object[]] $pass) { if ($pass[4] -eq 8) { return 5 }; return 1 }
    static [int] Jobs([string] $part) { [int] $all = 0; foreach ($one in [AttentionCall]::Passes($part)) { $all += $one[2] / [AttentionCall]::Together($one) }; return $all }
}

# Bytes: a layer's record, and how far into the output thread $n's stack reaches, 1 to 4 the hands', 5 and 6 for -Emulate
function Get-AttentionCallStream([string]$Part = 'whole') { $end = [AttentionCall]::Stream; foreach ($one in [AttentionCall]::Passes($Part)) { $end += $one[2] * (1088 * $one[4] + 128) }; ($end + 4095) -band -4096 }
function Get-AttentionCallStacks([int]$n) { 4096 + 512 * [AttentionCall]::Digests + [AttentionCall]::XBytes + 8192 * $n }
# and all of the output: behind the stacks a room for each hand, and what 1 is worth in each row
function Get-AttentionCallOutput { (Get-AttentionCallStacks 7) + 4 * [AttentionCall]::RoomBytes + 4096 }

# -Stall, with -Emulate: the copies stop after 100, to see that all threads leave. -Late: after every 16th copy the engine stands still between saying that it is done and looking which one comes next
# -Which: whole, half or feed. -PlainPlanes: every set's sums go out low bytes first, which loads a table of the matrix unit's twice a set and not once
function New-AttentionCallSteps([switch]$Emulate, [string]$Which = 'whole', [switch]$Stall, [switch]$Late, [switch]$PlainPlanes) {
    $Half = $Which -eq 'half'; $Feed = $Which -eq 'feed'; $f = [AttentionCall]::Fast(); $s = [AttentionCall]::Small(); $tiles = $Half ? [AttentionCall]::Attention : $Feed ? [AttentionCall]::Feed : [AttentionCall]::Whole; $jobs = [AttentionCall]::Jobs($Which); $before = $Feed ? 0 : 608; $digestBytes = 512 * [AttentionCall]::Digests
    $number = @{}; $at = 0; foreach ($name in [AttentionCall]::Numbers) { $number[$name] = $s.Numbers + 4 * $at++ }   # in the layer's record
    # Fast memory answers a scalar load slowly, so what a scalar register reads or writes stands behind the stacks, in cached memory: a room for each hand, and what 1 is worth in each row
    $rooms = Get-AttentionCallStacks 7; $steps_ = $rooms + 4 * [AttentionCall]::RoomBytes
    # the record (r23): 0 and 8 ticks, 44 done, 176 who gave up, 1,024 on the first thread's ticks (the wrapper writes two times of its own at 64); each word that others wait for stands
    # 64 bytes or more from any other thread's, and none in a descriptor
    $w_ = @{ Ticks = 1024; Quit = 176; Started = 256; Tail = 260; Head = 264; Finish = 268; Past = 384; Chunk = 388; Wants = 392; Kept = 396; OldAt = 400; OldLeft = 404; Chunks = 420; AskAt = 424; AskPass = 428; AskLeft = 432; Left = 472; Layer = 180; Multiplied = 512; Scored = 516; Read = 520; Score = 436; Given = 640; Here = 576; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Descriptors = 2048 }
    # Descriptors. Twice as many for the weights' batches and the older chunks as they have places: the engine reads which one comes next after it has said that one is done, so a descriptor may be filled
    # in again only once the one behind it is done too. With as many as places that held only as long as the engine was quick (found by second/duet, in the ends' program).
    $d_ = @{ Tiles = 8; Old = 8; Olds = 4; X = 12; Angles = 13; Small = 14; Kept = 15; End = 23 }
    # a hand's room, and its rows on their way to codes in fast memory
    $h_ = @{ Times = 0; Record = 384; General = 640; Add = 1920; Gate = 2176; Silu = 2816; Digest = 3456; Limit = 3584; Stack = 3588; Row = 3596; Pass = 3600; Left = 3604; Made = 3608; Shift = 3612; Look = 3620; Softened = 3624; MixHead = 3628; MixChunk = 3632; Seen = 3636; Floats = 3712; Minus = 3840; State = 4096 }
    $fast_ = @{ Turned = 0; Codes = 24576; Into = 49152; Scores = 0; Reads = 8192; Shares = 24576; Less = 28672; Queries = 32768 }
    # no two threads' words in 64 bytes, and nothing twice: words over descriptors once let the matrix unit start too early (New-MlphalfLibrary.ps1's first run)
    $taken = [Collections.Generic.HashSet[int]]::new(); foreach ($one in @($w_.Ticks, 64), @(128, 64), @(256, 64), @(384, 64), @(448, 64), @($w_.Multiplied, 64), @($w_.Here, 64), @($w_.Given, 64), @($w_.Threads, 64), @($w_.About, 128), @($w_.Hands, 512), @($w_.Descriptors, (64 * $d_.End)), @($w_.Mine, 128)) { for ($o = $one[0]; $o -lt $one[0] + $one[1]; $o += 4) { if (!$taken.Add($o) -or $o -ge 4096 -or ($o -ge 64 -and $o -lt 80)) { throw "The record's word $o has two uses." } } }
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    function Imm([int]$r, [long]$v) { $script:k.Imm($r, $v) }
    function Mov([int]$d, [int]$s_, [int]$by = 0) { $script:k.I('addi', $d, $s_, $by) }
    function Sum([int]$d, [int]$a, [int]$b) { $script:k.R3('add', $d, $a, $b) }
    # r{d} = r{a} + a number; r15 is lost where both are the same
    function Put([int]$d, [int]$a, [long]$v) { $t = $d -eq $a ? 15 : $d; Imm $t $v; Sum $d $a $t }
    function Times([int]$d, [int]$a, [long]$v) { Imm 15 $v; $script:k.R3('mpyi', $d, $a, 15) }
    function Left([int]$d, [int]$a, [int]$n) { $script:k.I('asl-i', $d, $a, $n) }
    function Get([int]$d, [int]$a, [int]$o) { $script:k.Load('load', $d, $a, $o) }
    function Keep([int]$t, [int]$a, [int]$o) { $script:k.Store('store', $t, $a, $o) }
    function Label([string]$n) { $script:k.Label($n) }
    function Goto([string]$n) { $script:k.R3('eq', 0, 0, 0); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    # signed; the numbers' own register is r14
    function IfMore([int]$a, [int]$b, [string]$n) { $script:k.R3('gt', 0, $a, $b); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    function IfMoreThan([int]$a, [long]$v, [string]$n) { Imm 14 $v; IfMore $a 14 $n }
    function IfIs([int]$a, [long]$v, [string]$n) { Imm 14 $v; $script:k.R3('eq', 0, $a, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    function Call([string]$n) { $script:k.Steps.Add(@{ Op = 'call-direct'; Label = "call_$n" }) }
    function System([int]$n) { $script:k.Steps.Add(@{ Op = 'trap0'; i = $n }) }
    function Import([string]$n) { $script:k.Steps.Add(@{ Op = 'got-call'; Import = $n; d = 14 }) }
    function Tell { $script:k.Op('syncht') }
    function Breathe { if ($Emulate) { Imm 6 124; System 1 } else { $script:k.Steps.Add(@{ Op = 'pause'; i = 8 }) } }
    # a part of its own behind the job; what stands in $mode is how its steps go into packets
    function Part([string]$name, [string]$mode, [scriptblock]$body) { $was = $script:k; $script:k = [StepList]::new('call'); Label $name; & $body; $script:parts.Add(@{ Name = $name; Mode = $mode; Steps = $script:k.Steps.ToArray() }); $script:k = $was }
    # Goes on once the steps of $true jump to the label they are given. Ends the call, by word Quit and label $out, when another thread has given up or this one has waited too long. r0, r6, r7, r14 and r15 are lost besides what $test takes.
    function Wait([scriptblock]$test, [string]$out, [scriptblock]$meanwhile, [switch]$OfHand) {
        if ($OfHand) { $meanwhile = { Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_some' } }; $by = $OfHand ? 19 : 23; $at = $OfHand ? $h_.Look : 408
        $n = $script:turn++; Imm 8 0; Label "look$n"; & $test "seen$n"; if ($meanwhile) { Keep 8 $by $at; & $meanwhile; Get 8 $by $at }
        Get 7 23 $w_.Quit; Imm 14 0; $script:k.R3('eq', 0, 7, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_on$n" }); Goto $out; Label "on$n"
        if (!$Emulate -or $Stall) { Mov 8 8 1; Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 8); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_still$n" }); Imm 7 ($n + 1); Keep 7 23 $w_.Quit; Label "still$n" }
        Breathe; Goto "look$n"; Label "seen$n"
    }
    # the least of the four hands' words at $o in r{d}; r14 is lost
    function Least([int]$d, [int]$o) { Get $d 23 ($w_.Hands + $o); foreach ($w in 1..3) { Get 14 23 ($w_.Hands + 128 * $w + $o); $script:k.R3('min', $d, $d, 14) } }
    function Clock { $script:k.Steps.Add(@{ Op = 'hwticks'; d = 12 }) }
    # around a part: r9 stands in record word 412 while it runs
    function Since { Clock; Keep 12 23 412 }
    function Spent([int]$o) { Clock; Get 13 23 412; $script:k.R3('sub', 12, 12, 13); Get 13 23 $o; Sum 12 12 13; Keep 12 23 $o }
    # where the chunk of this block's own positions stands in the cache, for one kept head; r2, r3 and r15 are lost
    function KeptAt([int]$d, [int]$head) { Get 2 23 $w_.Chunks; Times 2 2 $head; Get 3 23 $w_.Chunk; Sum 2 2 3; Left 2 2 17; Get $d 23 $w_.Kept; Sum $d $d 2 }
    # where a label stands, for QuRT; filled in when the library is laid out
    function Far([int]$d, [string]$to) { $script:wired.Add(@{ At = $script:k.Steps.Count; To = "call_$to" }); $script:k.Steps.Add(@{ Op = 'add-pc'; d = $d; i = 0 }); $script:k.Steps.Add(@{ Op = 'lo'; x = 15; i = 0 }); $script:k.Steps.Add(@{ Op = 'hi'; x = 15; i = 0 }); Sum $d $d 15 }
    function Lock([bool]$take) { if (!$Emulate) { Imm 0 ($take ? 1 : 3); Imm 5 0; System 0x55 } }
    function Send([int]$descriptor, [scriptblock]$from, [scriptblock]$to, [int]$bytes) { & $from; & $to; Imm 3 $bytes; Put 1 23 ($w_.Descriptors + 64 * $descriptor); Call 'send' }
    # a descriptor's done bit in r{d}; the line is thrown out of the cache first, because the engine writes past it
    function Done([int]$d, [int]$a) { if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmpoll'; d = 0 }); $script:k.Steps.Add(@{ Op = 'dcinva'; s = $a }); $script:k.Op('syncht') }; Get $d $a 4; $script:k.I('lsr-i', $d, $d, 31) }

    # ======== the first thread. r18 fast memory, r20 input, r21 the layer's record, r23 record, r24 next batch to send, r25 next chunk to send, r26 chunks that are here, r27 chunks there are
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0)
    Imm 0 0; foreach ($o in @(44; 0..7 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Given, $w_.Here; 0..3 | ForEach-Object { foreach ($o in 0, 4, 8, 16, 20, 24, 28) { $w_.Hands + 128 * $_ + $o } }; $w_.Scored, $w_.Read; 0..5 | ForEach-Object { $w_.Score + 4 * $_ })) { Keep 0 23 $o }
    Put 1 20 ([AttentionCall]::XBytes); Get 2 1 0; Keep 2 23 $w_.Past; Get 3 1 4; Keep 3 23 $w_.Wants; Get 3 1 16; Keep 3 23 $w_.Chunks
    # the cache, and the layer's record, which r21 is from here on. What isn't there, or is no full attention layer with these tiles, isn't run: done says 3
    Put 21 21 4096; Get 5 1 12; Left 5 5 12; Sum 5 5 21; Keep 5 23 $w_.Kept; Keep 5 23 $w_.OldAt; Get 4 1 8; Keep 4 23 $w_.Layer; Get 5 21 0; IfIs 5 ([AttentionCall]::Arena) 'arena'; Goto 'other'
    Label 'arena'; Get 6 21 12; Mov 7 21 128; Label 'seek'; IfMoreThan 6 0 'entry'; Goto 'other'; Label 'entry'; Get 5 7 0; $script:k.R3('eq', 0, 5, 4); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_found' }); Mov 7 7 32; Mov 6 6 -1; Goto 'seek'
    Label 'other'; Imm 0 3; Keep 0 23 44; $script:k.Leave()
    Label 'found'; if (!$Feed) { Get 5 7 4; IfIs 5 ([AttentionCall]::Kind) 'kind'; Goto 'other'; Label 'kind' }; Get 5 7 16; IfIs 5 ([AttentionCall]::Tiles) 'lined'; Goto 'other'; Label 'lined'; Get 5 7 24; IfMoreThan 5 ($tiles - 1) 'known'; Goto 'other'; Label 'known'; Get 5 7 8; Sum 21 21 5
    $script:k.I('lsr-i', 3, 2, 7); Keep 3 23 $w_.Chunk; Mov 4 3 1; Times 4 4 24; Keep 4 23 ($w_.Score + 12); Left 27 3 2; Keep 3 23 $w_.OldLeft
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-AttentionCallStacks 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    # x, the angles and the small tables; the other half of the chunk that this block completes
    Send $d_.X { Mov 10 20 } { Put 11 18 $f.X } ([AttentionCall]::XBytes)
    if (!$Feed) { Send $d_.Angles { Put 10 20 ([AttentionCall]::XBytes + 128) } { Put 11 18 $f.Angles } 16384 }
    Send $d_.Small { Mov 10 21 } { Put 11 18 $f.Small } $s.End
    if (!$Feed) { Get 2 23 $w_.Past; Imm 3 64; $script:k.R3('and', 2, 2, 3); IfIs 2 0 'fresh'
    foreach ($head in 0..3) { foreach ($part in 0, 1) { Send ($d_.Kept + 2 * $head + $part) { KeptAt 10 $head; Put 10 10 (65536 * $part) } { Put 11 18 ($f.New + 131072 * $head + 65536 * $part) } 32768 } }
    Label 'fresh' } else { Imm 27 0 }
    Imm 24 0; Imm 25 0; Imm 26 0; Imm 22 0; Put 1 21 ([AttentionCall]::Stream); Keep 1 23 $w_.AskAt; Put 1 21 ([AttentionCall]::Tiles); Keep 1 23 $w_.AskPass; Get 2 1 0; $script:k.I('lsr-i', 2, 2, 1); Keep 2 23 $w_.AskLeft; Call 'pump'
    Lock $false
    foreach ($w in 0..3) {
        Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; Imm 1 $w; Keep 1 7 12
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-AttentionCallStacks ($w + 1)); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto 'hand'; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-AttentionCallStacks ($w + 1)) - 8192); Keep 5 1 28; Tell
            Put 0 23 ($w_.Threads + 4 * $w); Mov 3 7; Far 2 'hand'; Import 'qurt_thread_create'
        }
    }
    # all that was asked for before the weights is here once the last of it is
    Since; if (!$Feed) { Get 2 23 $w_.Past; Imm 3 64; $script:k.R3('and', 2, 2, 3); IfIs 2 0 'three'
    Wait { param($to) Put 1 23 ($w_.Descriptors + 64 * ($d_.Kept + 7)); Done 2 1; IfMoreThan 2 0 $to } 'over' { Call 'pump' }; Goto 'all'
    Label 'three' }
    Wait { param($to) Put 1 23 ($w_.Descriptors + 64 * $d_.Small); Done 2 1; IfMoreThan 2 0 $to } 'over' { Call 'pump' }
    Label 'all'; Spent ($w_.Ticks + 0); Tell; Imm 1 1; Keep 1 23 $w_.Given
    Call 'matrix'
    Since
    Label 'over'
    if ($Emulate) { foreach ($w in 0..3) { Label "stay$w"; Breathe; Get 2 23 ($w_.Hands + 128 * $w + 12); IfMoreThan 2 0 "went$w"; Goto "stay$w"; Label "went$w" }; Imm 2 1; Keep 2 23 $w_.Finish; Label 'engine_wait'; Breathe; Get 2 23 $w_.Finish; IfMoreThan 2 1 'engine_gone'; Goto 'engine_wait'; Label 'engine_gone' }
    else { foreach ($w in 0..3) { Get 0 23 ($w_.Threads + 4 * $w); Put 1 23 788; Import 'qurt_thread_join' }; $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }
    if (!$Stall) { Spent ($w_.Ticks + 20) }; Lock $true
    $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8); Get 1 23 $w_.Quit; Imm 0 1; Imm 14 0; $script:k.R3('eq', 0, 1, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); Imm 0 2; Keep 0 23 44; $script:k.Leave(); Label 'fine'; Imm 0 1; Keep 0 23 44; $script:k.Leave()

    # ======== a hand. r16, r17, r24 to r27 its loops, r18 fast memory, r19 its work room, r20 which one it is, r21 given, r22 its words: 0 tiles folded, 4 stage, 8 chunks gone through, 12 gone, 16 on ticks; r23 record
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12
    Left 1 20 13; Put 19 23 $rooms; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Imm 2 0; Keep 2 1 0
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    # what stays the same for all rows: 1 in x is worth 2^-20, in what the heads read as much as the layer says
    foreach ($one in 1280, 1536) { if ($one -eq 1280) { Imm 2 ([BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))) } else { Put 15 21 $number['ReadUnit']; Get 2 15 0 }; Put 1 23 ($steps_ + $one); Left 3 20 6; Sum 1 1 3; foreach ($i in 0..15) { Keep 2 1 (4 * $i) } }
    Put 1 19 ($h_.Gate + 256); Put 2 18 ($f.Small + $s.Silu); Put 3 19 ($h_.Silu + 256); foreach ($q in 0..2) { $script:k.Load('vload', 0, 2, 128 * $q); $script:k.Store('vstore', 0, 1, 128 * $q); $script:k.Store('vstore', 0, 3, 128 * $q) }
    function Stage([int]$n) { Tell; Imm 1 $n; Keep 1 22 4 }
    # r{d} = an address plus this hand's first row
    # r14 and r15 are lost
    function Mine([int]$d, [int]$base, [long]$offset, [int]$row) { Put $d $base $offset; Times 14 20 (16 * $row); Sum $d $d 14 }
    # a place in this hand's part of fast memory; r14 and r15 are lost
    function Near([int]$d, [int]$offset) { Put $d 18 ($f.Work + $offset); Left 14 20 16; Sum $d $d 14 }
    function Number([int]$d, [string]$name) { Put 15 21 $number[$name]; Get $d 15 0 }
    function Codes([string]$routine, [scriptblock]$from, [scriptblock]$gains, [string]$gain, [scriptblock]$to, [scriptblock]$steps, [int]$units) { & $from; & $gains; & $to; & $steps; Mine 4 23 ($steps_ + $units) 4; Number 5 $gain; Call $routine }
    # the digest of what this hand made: pieces of $vectors vectors, $apart bytes from one to the next
    function Digest([int]$slot, [object[]]$pieces, [scriptblock]$adjust) { Call 'digest_new'; foreach ($one in $pieces) { & $one[0]; Imm 1 $one[1]; Imm 2 $one[2]; Imm 3 $one[3]; Call 'digest' }; Imm 0 $slot; if ($adjust) { & $adjust }; Call 'digest_out' }
    function FoldTo([int]$n) { Imm 0 $n; Call 'fold_to' }
    Put 1 21 ([AttentionCall]::Tiles); Put 2 19 $h_.Pass; Keep 1 2 0; Get 1 1 0; Keep 1 2 4; Imm 1 0; Keep 1 2 8
    if (!$Feed) {
    # the first norm's codes
    Codes 'codes_5120' { Mine 0 18 $f.X 20480 } { Put 1 18 ($f.Small + $s.N1) } 'N1' { Mine 2 18 $f.Codes 32 } { Mine 3 23 $steps_ 4 } 1280; Stage 1
    Digest 0 @(, @({ Mine 0 18 $f.Codes 32 }, 160, 4, 2048))
    # keys and values: each output to one power of two, keys over their root mean square and turned, both to the chunk
    FoldTo 64
    foreach ($one in @(0, 'Keys'), @(262144, 'Values')) { Mine 0 18 ($f.N + 786432 + $one[0]) 4096; Put 1 18 ($f.Small + $s[$one[1]]); Imm 2 32; Imm 3 16; Call 'align' }
    Put 16 19 $h_.General; foreach ($pair in @(0, 4), @(4, 1024), @(8, 512)) { Imm 1 $pair[1]; Keep 1 16 $pair[0] }; Number 1 'Key'; Keep 1 16 12
    Put 17 19 $h_.Record; Imm 1 4; Keep 1 17 0; Imm 1 131072; Keep 1 17 4
    Mine 24 18 ($f.N + 786432) 4096; Mine 25 18 $f.Angles 256; Mine 27 18 $f.E 2048; Imm 26 16
    Label 'key'; Mov 0 24; Mov 1 27; Mov 2 16; Put 3 18 ($f.Small + $s.KeyGains); Mov 4 25; Call 'queries'; Put 24 24 4096; Mov 25 25 256; Put 27 27 2048; Mov 26 26 -1; IfMoreThan 26 0 'key'; Stage 2
    # Half a panel of the chunk holds 32 positions' keys side by side. So once all hands have made theirs, each takes one head's keys to the chunk; values go there four positions at a time
    Wait { param($to) Least 2 4; IfMoreThan 2 1 $to } 'leave'
    foreach ($panel in 0, 1) { Put 0 18 ($f.E + 65536 * $panel); Left 1 20 9; Sum 0 0 1; Put 1 18 ($f.New + 1024 * $panel); Left 2 20 17; Sum 1 1 2; Get 2 23 $w_.Past; Imm 3 64; $script:k.R3('and', 2, 2, 3); Left 2 2 9; Sum 1 1 2; Imm 2 2048; Imm 3 16384; Call 'columns32' }
    Digest 1 @(, @({ Mine 0 18 ($f.N + 786432) 4096 }, 1, 512, 0)); Digest 2 @(, @({ Mine 0 18 ($f.N + 786432 + 262144) 4096 }, 1, 512, 0))
    Imm 26 0
    Label 'value'; Mine 1 23 $steps_ 4; Left 2 26 4; Sum 1 1 2; Number 3 'ValueUnit'; Put 4 19 $h_.Floats; foreach ($i in 0..3) { Get 5 1 (4 * $i); $script:k.R3('sfmpy', 5, 5, 3); Keep 5 4 (4 * $i) }
    Mine 24 18 ($f.N + 786432 + 262144) 4096; Left 1 26 14; Sum 24 24 1; Get 25 23 $w_.Past; Imm 3 64; $script:k.R3('and', 25, 25, 3); Left 25 25 9; $script:k.I('lsr-i', 1, 20, 1); Left 1 1 11; Sum 25 25 1; Imm 1 1; $script:k.R3('and', 1, 20, 1); Left 1 1 9; Sum 25 25 1; Left 1 26 7; Sum 25 25 1; Put 25 25 ($f.New + 65536); Sum 25 25 18
    foreach ($head in 0..3) { Put 0 24 (1024 * $head); Imm 1 4096; Put 2 25 (131072 * $head); Imm 3 16384; Imm 4 4; Put 5 19 $h_.Floats; Call 'inputs4' }
    Mov 26 26 1; IfMoreThan 26 3 'valued'; Goto 'value'
    Label 'valued'; Stage 3
    Put 1 19 $h_.Minus; Imm 2 -8388608; $script:k.R2('vsplat', 0, 2); $script:k.Store('vstore', 0, 1, 0); Put 1 19 $h_.Softened; Imm 2 0; foreach ($o in 0, 4, 8) { Keep 2 1 $o }
    # ---- six heads at a time, all that one kept head serves. r16 the group, r26 its tiles' end
    Imm 16 0; Imm 26 160
    Label 'group'; Mov 0 26; Call 'fold_to'
    Imm 1 1; $script:k.R3('and', 1, 16, 1); Times 1 1 786432; Mine 24 18 $f.N 12288; Sum 24 24 1                       # r24: its rows of the group's N
    Mov 0 24; Times 1 16 12288; Put 2 18 ($f.Small + $s.Asks); Sum 1 1 2; Imm 2 96; Imm 3 16; Call 'align'
    Put 27 19 $h_.General; foreach ($pair in @(0, 6), @(4, 2048), @(8, 512)) { Imm 1 $pair[1]; Keep 1 27 $pair[0] }; Number 1 'Ask'; Keep 1 27 12
    # four rows' queries of six heads, and from there to the matrix unit's bytes
    Mov 17 24; Mine 25 18 $f.Asked 32; Mine 27 18 $f.Angles 256; Imm 1 4; Put 2 19 $h_.Limit; Keep 1 2 8
    Label 'ask'; foreach ($i in 0..3) { Mov 0 17; Near 1 ($fast_.Queries + 3072 * $i); Put 2 19 $h_.General; Put 3 18 ($f.Small + $s.AskGains); Mov 4 27; Call 'queries'; Put 17 17 12288; Mov 27 27 256 }
    foreach ($head in 0..5) { Near 0 ($fast_.Queries + 512 * $head); Imm 1 3072; Put 2 25 (32768 * $head); Imm 3 16384; Imm 4 4; Imm 5 1; Imm 6 0x00800080; Imm 7 0x80008000L; Call 'quads' }
    Mov 25 25 128; Put 2 19 $h_.Limit; Get 1 2 8; Mov 1 1 -1; Keep 1 2 8; IfMoreThan 1 0 'ask'
    # no position seen yet
    Mine 1 18 $f.States 6912; Imm 2 96; $script:k.R3('vxor', 0, 0, 0); $script:k.Loop(0, 2, 'state'); foreach ($q in 0..8) { $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128 }; $script:k.Op('endloop0')
    Put 1 19 $h_.State; Imm 2 96; Imm 3 -1073741824; Imm 4 0; $script:k.Loop(0, 2, 'first'); Keep 3 1 0; Keep 4 1 4; Mov 1 1 16; $script:k.Op('endloop0'); Tell; Mov 1 16 1; Keep 1 22 28
    Wait { param($to) Least 2 4; IfMoreThan 2 2 $to } 'leave'
    # the tiles that may be folded between two queries: up to the end of the next group, whose N has the other place
    Mov 1 26 96; Imm 2 448; $script:k.R3('min', 1, 1, 2); Put 2 19 $h_.Limit; Keep 1 2 0
    Imm 17 0
    # a chunk of 128 positions after the other, a head after the other: the matrix unit makes the scores, the hands their shares, the unit the reads, the hands add them up. A head's reads are taken once the next one's shares are made
    Label 'chunk'; Get 1 23 $w_.Chunk; IfMore 1 17 'older'; Left 1 16 17; Put 25 18 $f.New; Sum 25 25 1; Goto 'gaze'
    Label 'older'; Get 27 23 $w_.Chunk; $script:k.R3('mpyi', 27, 27, 16); Sum 27 27 17; Wait { param($to) Get 2 23 $w_.Here; IfMore 2 27 $to } 'leave' -OfHand
    Imm 1 1; $script:k.R3('and', 25, 27, 1); Left 25 25 17; Put 1 18 $f.Old; Sum 25 25 1
    Label 'gaze'; foreach ($part in 0..3) { Put 0 25 (32768 * ($part -shr 1) + 1024 * ($part -band 1)); Imm 1 16384; Imm 2 8; Near 3 ($fast_.Less + 128 * $part); Call 'less' }
    # a row sees the block's own positions up to its own
    Imm 1 0; Get 2 23 $w_.Chunk; IfMore 2 17 'all_seen'; Get 1 23 $w_.Past; Imm 2 127; $script:k.R3('and', 1, 1, 2); Left 2 20 4; Sum 1 1 2; Mov 1 1 1; Label 'all_seen'; Put 2 19 $h_.Seen; Keep 1 2 0
    Imm 27 0; Label 'head'; Call 'soften_head'; Put 1 19 $h_.Softened; Get 1 1 0; Get 2 22 24; Mov 2 2 1; IfMore 1 2 'mix_one'; Goto 'mixed_one'; Label 'mix_one'; Call 'mix_head'; Label 'mixed_one'; Mov 27 27 1; IfMoreThan 27 5 'looked'; Goto 'head'
    Label 'looked'; Get 1 23 $w_.Chunk; Mov 17 17 1; IfMore 17 1 'attended'; Goto 'chunk'
    Label 'attended'; Call 'mix_head'
    # by the gate: 16 rows of six heads
    Mine 25 18 $f.States 6912; Mine 27 18 $f.E 24576; Times 1 16 6144; Sum 27 27 1; Mine 17 23 $steps_ 4; Put 2 19 $h_.Limit; Imm 1 16; Keep 1 2 8; Put 2 19 $h_.Gate; foreach ($pair in @(0, 6), @(8, 1152), @(12, 2048)) { Imm 1 $pair[1]; Keep 1 2 $pair[0] }
    Mov 24 24 1024
    Label 'gate'; Put 2 19 $h_.Gate; Get 1 17 0; Number 3 'AskUnit'; $script:k.R3('sfmpy', 1, 1, 3); Keep 1 2 4; Mov 0 25 128; Mov 1 24; Mov 3 27; Call 'gate_read'
    Put 25 25 6912; Put 24 24 12288; Put 27 27 24576; Mov 17 17 4; Put 2 19 $h_.Limit; Get 1 2 8; Mov 1 1 -1; Keep 1 2 8; IfMoreThan 1 0 'gate'
    $slot = { Left 1 16 2; Sum 0 0 1 }
    Digest 4 @(, @({ Imm 1 1; $script:k.R3('and', 2, 16, 1); Times 2 2 786432; Mov 17 2; Mine 0 18 $f.N 12288; Sum 0 0 17 }, 1, 1536, 0)) $slot; Digest 5 @(, @({ Mine 0 18 $f.Asked 32 }, 96, 4, 2048)) $slot
    Digest 6 @(, @({ Mine 0 18 ($f.States + 128) 6912 }, 96, 8, 1152)) $slot; Digest 7 @(, @({ Times 17 16 6144; Mine 0 18 $f.E 24576; Sum 0 0 17 }, 16, 48, 24576)) $slot
    Mov 16 16 1; Mov 26 26 96; IfMoreThan 16 3 'joined'; Goto 'group'
    Label 'joined'; Imm 1 0; Put 2 19 $h_.Limit; Keep 1 2 0
    # the chunk that goes back to the cache, a head a hand
    Digest 3 @(@({ Left 1 20 17; Put 0 18 $f.New; Sum 0 0 1; Get 1 23 $w_.Past; Imm 2 64; $script:k.R3('and', 1, 1, 2); Left 1 1 9; Sum 0 0 1; Mov 17 0 }, 1, 256, 0), @({ Put 0 17 65536 }, 1, 256, 0))
    # back to the model's width
    Codes 'codes_6144' { Mine 0 18 $f.E 24576 } { Put 1 18 ($f.Small + $s.E) } 'E' { Mine 2 18 $f.Codes 32 } { Mine 3 23 ($steps_ + 256) 4 } 1536; Stage 4; Digest 20 @(, @({ Mine 0 18 $f.Codes 32 }, 192, 4, 2048))
    FoldTo 608; Mine 0 18 $f.E 20480; Put 1 18 ($f.Small + $s.Joined); Imm 2 160; Imm 3 16; Call 'align'; Digest 21 @(, @({ Mine 0 18 $f.E 20480 }, 1, 2560, 0))
    Mine 0 23 ($steps_ + 256) 4; Number 1 'JoinedUnit'; Call 'add_rows'; Digest 22 @(, @({ Mine 0 18 $f.X 20480 }, 1, 2560, 0))
    }
    Codes 'codes_5120' { Mine 0 18 $f.X 20480 } { Put 1 18 ($f.Small + $s.N2) } 'N2' { Mine 2 18 $f.Codes 32 } { Mine 3 23 ($steps_ + 512) 4 } 1280; Stage 5; Digest 23 @(, @({ Mine 0 18 $f.Codes 32 }, 160, 4, 2048))
    if (!$Half) {
        # the feed forward, 17 times 1,024 of its 17,408 columns. r16 which, r26 the end of the jobs it needs next. down's tiles of a piece come after the next piece's gate and up
        Imm 16 0; Imm 26 ($before + 64)
        Label 'piece'; Mov 0 26; Call 'fold_to'
        Put 2 19 $h_.Limit; Mov 1 26; IfIs 16 0 'no_down'; Mov 1 26 32; Label 'no_down'; Keep 1 2 0
        Mine 24 18 $f.N 4096; Mine 25 18 ($f.N + 786432) 4096; Mine 17 23 ($steps_ + 512) 4; Imm 27 0; Put 2 19 $h_.Silu; Imm 1 8; Keep 1 2 0
        Label 'silu'; Put 2 19 $h_.Silu; Get 4 17 0; Number 5 'GateUnit'; $script:k.R3('sfmpy', 5, 5, 4); Keep 5 2 4; $script:k.R3('sfmpy', 4, 4, 4); Number 5 'InnerUnit'; $script:k.R3('sfmpy', 4, 4, 5); Mine 5 23 ($steps_ + 1792) 4; Left 1 27 2; Sum 5 5 1; Keep 4 5 0
        Mov 0 24; Put 1 24 262144; Mov 3 25; Call 'silu_times'; Put 24 24 4096; Put 25 25 4096; Mov 17 17 4; Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_some'; Mov 27 27 1; IfMoreThan 27 15 'silued'; Goto 'silu'; Label 'silued'
        Codes 'codes_1024' { Mine 0 18 ($f.N + 786432) 4096 } { Left 1 16 11; Put 2 18 ($f.Small + $s.Inner); Sum 1 1 2 } 'Inner' { Imm 2 1; $script:k.R3('and', 2, 16, 2); Left 24 2 16; Mine 2 18 $f.InnerCodes 32; Sum 2 2 24 } { Imm 3 1; $script:k.R3('and', 3, 16, 3); Left 17 3 8; Mine 3 23 ($steps_ + 768) 4; Sum 3 3 17 } 1792
        # what 1 in down's sums of this piece is worth in x, row by row
        Imm 1 1; $script:k.R3('and', 17, 16, 1); Left 1 17 8; Mine 0 23 ($steps_ + 768) 4; Sum 0 0 1; Number 1 'DownUnit'; Left 3 17 12; Near 2 $fast_.Into; Sum 2 2 3; Call 'into_scales'; Left 1 17 2; Put 2 19 $h_.Shift; Sum 2 2 1; Keep 0 2 0
        Tell; Mov 1 16 6; Keep 1 22 4
        $slot = { Times 1 16 3; Sum 0 0 1 }
        Digest 24 @(@({ Mine 0 18 $f.N 4096 }, 1, 512, 0), @({ Mine 0 18 ($f.N + 262144) 4096 }, 1, 512, 0)) $slot; Digest 25 @(, @({ Imm 2 1; $script:k.R3('and', 2, 16, 2); Left 17 2 16; Mine 0 18 $f.InnerCodes 32; Sum 0 0 17 }, 32, 4, 2048)) $slot
        IfIs 16 0 'next_piece'
        Label 'rest'; Mov 26 26 32; Mov 0 26; Call 'fold_to'; Digest 23 @(, @({ Mine 0 18 $f.X 20480 }, 1, 2560, 0)) $slot
        Label 'next_piece'; Mov 16 16 1; IfMoreThan 16 17 'fed'; IfMoreThan 16 16 'rest'; Mov 26 26 64; Goto 'piece'; Label 'fed'
        Digest 75 @(, @({ Mine 0 18 $f.X 20480 }, 1, 2560, 0))
    }
    Mine 0 18 $f.X 20480; Mine 3 23 (4096 + $digestBytes) 20480; Imm 2 2560; $script:k.Loop(0, 2, 'out'); $script:k.Load('vload', 0, 0, 0); $script:k.Store('vstore', 0, 3, 0); Mov 0 0 128; Mov 3 3 128; $script:k.Op('endloop0')
    Label 'leave'; Put 1 19 $h_.Limit; Get 29 1 4; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    # copies: r10 from, r11 to, r3 bytes, r1 the descriptor. One chain, in the order of asking
    Part 'send' 'Plain' {
        Imm 5 0; Keep 5 1 0; if (!$Emulate) { Imm 5 0x30000000L; $script:k.R3('or', 3, 3, 5) }; Keep 3 1 4; Keep 10 1 8; Keep 11 1 12
        if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dccleana'; s = 1 }) }; $script:k.Op('syncht'); if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'release-at'; s = 1 }) }
        Get 5 23 $w_.Started; IfMoreThan 5 0 'link'; if ($Emulate) { Keep 1 23 $w_.Head; $script:k.Op('syncht') } else { $script:k.Steps.Add(@{ Op = 'dmstart'; s = 1 }) }; Imm 5 1; Keep 5 23 $w_.Started; Goto 'sent'
        Label 'link'; Get 5 23 $w_.Tail; if ($Emulate) { Keep 1 5 0 } else { $script:k.Steps.Add(@{ Op = 'dmlink'; s = 5; t = 1 }); $script:k.Steps.Add(@{ Op = 'dmpoll'; d = 0 }) }
        Label 'sent'; Keep 1 23 $w_.Tail; $script:k.Op('return')
    }
    # The matrix unit's thread: the passes one after another, a job at a time. r16 jobs done, r17 its pass, r19 batches that are here, r20 jobs left in the pass, r22 jobs that all hands have folded, as last seen.
    # What a job waits for is looked at only when it isn't known already, and only such waits are timed.
    $also = $Feed ? 'pump' : 'attend'
    Part 'matrix' 'Group' {
        $script:k.Enter(); Imm 16 0; Put 17 21 ([AttentionCall]::Tiles); Imm 19 0
        Label 'pass'; Get 20 17 0; Call 'pump'; Get 3 17 28; $script:k.I('lsr-i', 3, 3, 16); Imm 14 255; $script:k.R3('and', 3, 3, 14); Least 2 4; Mov 2 2 1; IfMore 2 3 'staged'
        Since; Wait { param($to) Least 2 4; Mov 2 2 1; Get 3 17 28; $script:k.I('lsr-i', 3, 3, 16); Imm 14 255; $script:k.R3('and', 3, 3, 14); IfMore 2 3 $to } 'stopped' { Call $also }; Spent ($w_.Ticks + 12); Label 'staged'
        Label 'job'; Call $also
        Mov 2 22 ([AttentionCall]::Places); IfMore 2 16 'room'; Since; Wait { param($to) Least 22 0; Mov 2 22 ([AttentionCall]::Places); IfMore 2 16 $to } 'stopped' { Call $also }; Spent ($w_.Ticks + 8); Label 'room'
        # the newest batch first: copies end in the order of asking, so one look can answer for all that are on their way
        $script:k.I('lsr-i', 2, 16, 1); IfMore 19 2 'weighty'
        Since; Wait { param($to)
            Mov 9 24 -1; Imm 3 ($d_.Tiles - 1); $script:k.R3('and', 3, 9, 3); Left 3 3 6; Put 1 23 $w_.Descriptors; Sum 1 1 3; Done 2 1; IfMoreThan 2 0 'newest'
            $script:k.I('lsr-i', 9, 16, 1); Imm 3 ($d_.Tiles - 1); $script:k.R3('and', 3, 9, 3); Left 3 3 6; Put 1 23 $w_.Descriptors; Sum 1 1 3; Done 2 1; IfMoreThan 2 0 'newest'; Goto 'none_yet'
            Label 'newest'; Mov 19 9 1; $script:k.I('lsr-i', 2, 16, 1); IfMore 19 2 $to; Label 'none_yet' } 'stopped' { Call $also }; Spent ($w_.Ticks + 4); Label 'weighty'
        Since; Get 0 17 28; Get 1 17 8; $script:k.I('lsr-i', 1, 1, 1); Imm 3 1; $script:k.R3('and', 3, 16, 3); $script:k.R3('mpyi', 1, 1, 3); $script:k.I('lsr-i', 2, 16, 1); Imm 3 ([AttentionCall]::Ring - 1); $script:k.R3('and', 2, 2, 3); Times 12 2 ([AttentionCall]::RingBytes); Sum 12 12 1; Sum 12 12 18
        Imm 3 ([AttentionCall]::Places - 1); $script:k.R3('and', 9, 16, 3); Times 9 9 ([AttentionCall]::PlaneBytes); Put 1 18 $f.Planes; Sum 9 9 1
        $script:k.I('lsr-i', 1, 0, 8); Imm 3 255; $script:k.R3('and', 1, 1, 3); $script:k.R3('and', 0, 0, 3)            # tiles of the job, sets of a tile
        if ($Emulate) {
            Keep 1 23 $w_.Left; Label 'small_tile'; Get 10 17 16; Sum 10 10 18; Get 7 17 28; Imm 3 255; $script:k.R3('and', 7, 7, 3)
            Label 'set'; Call 'stand'; Put 10 10 8192; Put 12 12 1024; Put 9 9 4096; Mov 7 7 -1; IfMoreThan 7 0 'set'; Get 1 23 $w_.Left; Mov 1 1 -1; Keep 1 23 $w_.Left; IfMoreThan 1 0 'small_tile'
        } else {
            # New-DownloopLibrary.ps1's pass, which has run on the phone: four blocks of 32 inputs add up, then low and high bytes of the sums go out. Two sets a turn, the second with its planes the other way round, so that each
            # of the unit's two column tables is loaded once for both.
            $script:k.I('lsr-i', 0, 0, 1); Get 7 17 16; Sum 7 7 18; Imm 13 128; Imm 2 2048; Imm 3 256; Put 8 18 ($f.Small + $s.Columns); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 8 }); $script:k.Loop(1, 1, 'small_tile'); Mov 10 7; $script:k.Loop(0, 0, 'set')
            foreach ($turn_ in 0, 1) {
                $script:k.Op('mxclracc'); foreach ($b in 0..3) { $script:k.Steps.Add(@{ Op = 'imm'; d = 11; i = 31 }); $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++; Sum 10 10 2; Sum 12 12 3 }
                $script:k.Steps.Add(@{ Op = 'imm'; d = 11; i = 0 }); $first_ = $true
                foreach ($p in ($turn_ -and !$PlainPlanes ? @(1, 0) : @(0, 1))) { if (!$first_ -or $PlainPlanes) { Mov 6 8 (256 * $p); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 6 }) }; $first_ = $false; Mov 5 9 (4096 * $turn_ + 2048 * $p); $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 5; t = 11 }) }
            }
            Put 9 9 8192; $script:k.Op('endloop0'); $script:k.Op('endloop1'); Mov 5 9 -2048; Get 5 5 0; Mov 5 9 -4096; Get 5 5 0
        }
        Tell; Mov 16 16 1; Keep 16 23 $w_.Multiplied; Spent ($w_.Ticks + 16)
        Mov 20 20 -1; IfMoreThan 20 0 'job'; Mov 17 17 32
        # all four groups of queries have their tiles, so every hand is past the keys and values: they go back to the cache
        if (!$Feed) { IfIs 16 448 'back'; Goto 'no_back'; Label 'back'; Call 'give_back'; Label 'no_back' }
        IfMoreThan 16 ($jobs - 1) 'last'; Goto 'pass'; Label 'last'; Since; Label 'stopped'; $script:k.Leave()
    }
    if (!$Feed) { Part 'give_back' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 })
        foreach ($head in 0..3) { foreach ($part in 0, 1) { Send ($d_.Kept + 2 * $head + $part) { Get 2 23 $w_.Past; Imm 3 64; $script:k.R3('and', 2, 2, 3); Left 2 2 9; Put 10 18 ($f.New + 131072 * $head + 65536 * $part); Sum 10 10 2; Keep 10 23 416 } { KeptAt 11 $head; Put 11 11 (65536 * $part); Get 2 23 $w_.Past; Imm 3 64; $script:k.R3('and', 2, 2, 3); Left 2 2 9; Sum 11 11 2; Get 10 23 416 } 32768 } }
        $script:k.Op('dealloc-return')
    } }
    if (!$Feed) {
        # Between tiles, and whenever the first thread would wait: one head's shares by values, or one head's queries by keys, for a chunk of 128 positions, if what it takes is there. Words from Score on: group, chunk and head of the next scores, how many there are, and the chunks of the two places.
        Part 'attend' 'Group' {
            $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Label 'attend_more'; Call 'pump'
            Get 2 23 $w_.Read; Get 3 23 $w_.Scored; IfMore 3 2 'read_due'; Goto 'no_read'; Label 'read_due'; Least 4 20; IfMore 4 2 'read_now'; Goto 'no_read'
            Label 'read_now'; Since; Get 2 23 $w_.Read; Imm 3 1; $script:k.R3('and', 2, 2, 3); Left 3 2 2; Sum 3 3 23; Get 3 3 ($w_.Score + 16); Keep 3 29 4; Times 2 2 ([AttentionCall]::PairBytes); Put 2 2 $f.Pairs; Sum 2 2 18; Keep 2 29 0
            foreach ($set in 0..3) { Get 2 29 0; Put 0 2 196608; Get 1 29 4; Put 1 1 (65536 + 4096 * $set); Put 2 2 (65536 + 32768 * $set); Put 3 18 ($f.Small + $s.Columns); Call 'unit_read' }
            Get 2 29 0; Put 2 2 (65536 + 3 * 32768 + 28672); Get 3 2 0; Get 3 2 2048; Tell; Get 2 23 $w_.Read; Mov 2 2 1; Keep 2 23 $w_.Read; Spent ($w_.Ticks + 24); Goto 'attend_more'
            Label 'no_read'; Get 3 23 $w_.Scored; Get 4 23 ($w_.Score + 12); IfMore 4 3 'score_due'; Goto 'attend_done'; Label 'score_due'; Least 4 24; Mov 4 4 2; IfMore 4 3 'score_room'; Goto 'attend_done'
            Label 'score_room'; Get 5 23 $w_.Score; Least 4 28; IfMore 4 5 'score_asked'; Goto 'attend_done'
            Label 'score_asked'; Get 5 23 $w_.Score; Get 6 23 ($w_.Score + 4); Get 7 23 $w_.Chunk; IfMore 7 6 'score_old'; Left 5 5 17; Put 4 18 $f.New; Sum 5 5 4; Goto 'score_now'
            Label 'score_old'; $script:k.R3('mpyi', 7, 7, 5); Sum 7 7 6; Get 4 23 $w_.Here; IfMore 4 7 'score_here'; Goto 'attend_done'; Label 'score_here'; Imm 4 1; $script:k.R3('and', 7, 7, 4); Left 7 7 17; Put 5 18 $f.Old; Sum 5 5 7
            Label 'score_now'; Keep 5 29 4; Since; Get 2 23 $w_.Scored; Imm 3 1; $script:k.R3('and', 2, 2, 3); Left 3 2 2; Sum 3 3 23; Get 5 29 4; Keep 5 3 ($w_.Score + 16); Times 2 2 ([AttentionCall]::PairBytes); Put 2 2 $f.Pairs; Sum 2 2 18; Keep 2 29 0
            foreach ($set in 0, 1) { Get 0 23 ($w_.Score + 8); Left 0 0 15; Put 1 18 $f.Asked; Sum 0 0 1; Get 1 29 4; Put 1 1 (32768 * $set); Get 2 29 0; Put 2 2 (32768 * $set); Put 3 18 ($f.Small + $s.Columns); Call 'unit_score' }
            Get 2 29 0; Put 2 2 (32768 + 28672); Get 3 2 0; Get 3 2 2048; Tell; Get 2 23 $w_.Scored; Mov 2 2 1; Keep 2 23 $w_.Scored; Spent ($w_.Ticks + 24)
            Get 2 23 ($w_.Score + 8); Mov 2 2 1; IfMoreThan 2 5 'score_chunk'; Keep 2 23 ($w_.Score + 8); Goto 'attend_more'
            Label 'score_chunk'; Imm 2 0; Keep 2 23 ($w_.Score + 8); Get 3 23 ($w_.Score + 4); Mov 3 3 1; Get 4 23 $w_.Chunk; IfMore 3 4 'score_group'; Keep 3 23 ($w_.Score + 4); Goto 'attend_more'
            Label 'score_group'; Keep 2 23 ($w_.Score + 4); Get 3 23 $w_.Score; Mov 3 3 1; Keep 3 23 $w_.Score; Goto 'attend_more'
            Label 'attend_done'; $script:k.Op('dealloc-return')
        }
        # A hand's part of one head by one chunk. r27 the head; Softened says how many it has made, and with that the place.
        function Place([int]$d, [int]$n, [long]$offset) { Imm 15 1; $script:k.R3('and', $d, $n, 15); Times $d $d ([AttentionCall]::PairBytes); Put $d $d ($f.Pairs + $offset); Sum $d $d 18; Left 15 20 9; Sum $d $d 15 }
        Part 'soften_head' 'Group' {
            $script:k.Enter(); Put 1 19 $h_.Softened; Get 16 1 0; Mov 24 27; Wait { param($to) Get 2 23 $w_.Scored; IfMore 2 16 $to } 'leave' -OfHand
            Place 0 16 0; Near 1 $fast_.Scores; Imm 2 512; Near 3 $fast_.Less; Imm 4 4; Imm 5 4; Imm 6 128; Call 'join'
            Near 25 $fast_.Scores; Near 26 $fast_.Shares; Left 27 24 4; Sum 27 27 19; Put 27 27 $h_.State; Put 2 19 $h_.Seen; Get 17 2 0; Imm 24 16; Put 2 19 $h_.General; Imm 1 23637; Keep 1 2 4
            Label 'soften_row'; Mov 0 25; Mov 1 26; Mov 3 27; Put 2 19 $h_.General; Imm 4 128; IfMoreThan 17 0 'some_seen'; Goto 'see'; Label 'some_seen'; Mov 4 17; Mov 17 17 1; Label 'see'; Keep 4 2 0; Call 'soften'
            Put 25 25 512; Put 26 26 256; Mov 27 27 96; Mov 24 24 -1; IfMoreThan 24 0 'soften_row'
            Near 0 $fast_.Shares; Imm 1 256; Place 2 16 196608; Imm 3 8192; Imm 4 2; Imm 5 4; Imm 6 0; Imm 7 0; Call 'quads'
            Tell; Mov 16 16 1; Put 1 19 $h_.Softened; Keep 16 1 0; Keep 16 22 20; Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_some'; $script:k.Leave()
        }
        Part 'mix_head' 'Group' {
            $script:k.Enter(); Get 16 22 24; Wait { param($to) Get 2 23 $w_.Read; IfMore 2 16 $to } 'leave' -OfHand
            Place 0 16 65536; Near 1 $fast_.Reads; Imm 2 1024; Put 3 19 $h_.Minus; Imm 4 8; Imm 5 4; Imm 6 0; Call 'join'
            Near 25 $fast_.Reads; Put 1 19 $h_.Softened; Get 24 1 4; Times 26 24 1152; Mine 1 18 ($f.States + 128) 6912; Sum 26 26 1; Left 27 24 4; Sum 27 27 19; Put 27 27 $h_.State; Imm 17 16
            Label 'mix_row'; Mov 0 25; Mov 1 26; Mov 2 27; Call 'mix'; Put 25 25 1024; Put 26 26 6912; Mov 27 27 96; Mov 17 17 -1; IfMoreThan 17 0 'mix_row'
            # the next head, and after the sixth the next chunk: an older one's place is free once all hands have gone through it
            Mov 24 24 1; IfMoreThan 24 5 'mix_chunk'; Goto 'mix_told'; Label 'mix_chunk'; Imm 24 0; Put 1 19 $h_.Softened; Get 2 1 8; Get 3 23 $w_.Chunk; IfMore 3 2 'mix_old'; Imm 2 0; Keep 2 1 8; Goto 'mix_told'
            Label 'mix_old'; Mov 2 2 1; Keep 2 1 8; Get 3 22 8; Mov 3 3 1; Tell; Keep 3 22 8
            Label 'mix_told'; Put 1 19 $h_.Softened; Keep 24 1 4; Tell; Mov 16 16 1; Keep 16 22 24; Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_some'; $script:k.Leave()
        }
        foreach ($one in @('quads', 'Quads', 'Group'), @('columns32', 'Columns32', 'Group'), @('inputs4', 'Inputs4', 'Group'), @('less', 'Less', 'Group'), @('join', 'Join', 'Group')) { $script:parts.Add(@{ Name = $one[0]; Mode = $one[2]; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [PairKernels]::($one[1])($one[0]) }) }
    }
    # the first thread's queues: weights as far ahead as there are places, and the older positions as far ahead as the hands let it. Takes r22 and r24 to r27 as they stand, changes r22 and r24 to r26
    Part 'pump' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 })
        Label 'weigh'; Imm 5 ($jobs / 2); IfMore 5 24 'more_weights'; Goto 'weighed'
        # a batch's place is free once the hands have folded the two jobs of the batch that was there; r22 is how far they all are, as last seen
        Label 'more_weights'; Left 5 24 1; Mov 4 22 (2 * [AttentionCall]::Ring - 1); IfMore 4 5 'ask_batch'; Least 22 0; Mov 4 22 (2 * [AttentionCall]::Ring - 1); IfMore 4 5 'ask_batch'; Goto 'weighed'
        Label 'ask_batch'; Get 10 23 $w_.AskAt; Get 4 23 $w_.AskPass; Get 3 4 4; Sum 5 10 3; Keep 5 23 $w_.AskAt; Get 5 23 $w_.AskLeft; Mov 5 5 -1; IfMoreThan 5 0 'same_pass'; Mov 4 4 32; Keep 4 23 $w_.AskPass; Get 5 4 0; $script:k.I('lsr-i', 5, 5, 1); Label 'same_pass'; Keep 5 23 $w_.AskLeft
        Imm 5 ([AttentionCall]::Ring - 1); $script:k.R3('and', 5, 24, 5); Times 11 5 ([AttentionCall]::RingBytes); Sum 11 11 18; Imm 5 ($d_.Tiles - 1); $script:k.R3('and', 5, 24, 5); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'weigh'
        Label 'weighed'; IfMore 25 26 'arriving'; Goto 'asking'
        Label 'arriving'; Imm 5 ($d_.Olds - 1); $script:k.R3('and', 5, 26, 5); Left 5 5 6; Put 1 23 ($w_.Descriptors + 64 * $d_.Old); Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'arrived'; Goto 'asking'; Label 'arrived'; Mov 26 26 1; Tell; Keep 26 23 $w_.Here
        Label 'asking'; IfMore 27 25 'chunks'; Goto 'pumped'; Label 'chunks'; Least 4 8; Mov 4 4 2; IfMore 4 25 'ask_chunk'; Goto 'pumped'
        Label 'ask_chunk'; Get 10 23 $w_.OldAt; Imm 5 1; $script:k.R3('and', 5, 25, 5); Left 11 5 17; Put 4 18 $f.Old; Sum 11 11 4; Imm 3 131072; Imm 5 ($d_.Olds - 1); $script:k.R3('and', 5, 25, 5); Left 5 5 6; Put 1 23 ($w_.Descriptors + 64 * $d_.Old); Sum 1 1 5; Call 'send'; Mov 25 25 1
        # the next one: of this kept head, or the next head's first
        Get 10 23 $w_.OldAt; Put 10 10 131072; Get 2 23 $w_.OldLeft; Mov 2 2 -1; IfMoreThan 2 0 'same_head'; Get 2 23 $w_.Chunk; Get 3 23 $w_.Chunks; $script:k.R3('sub', 3, 3, 2); Left 3 3 17; Sum 10 10 3; Label 'same_head'; Keep 10 23 $w_.OldAt; Keep 2 23 $w_.OldLeft
        Label 'pumped'; $script:k.Op('dealloc-return')
    }
    # a hand's jobs: r0 how far
    Part 'fold_to' 'Group' { $script:k.Enter(); Mov 17 0; Label 'folding'; Get 16 22 0; IfMore 17 16 'fold_next'; $script:k.Leave(); Label 'fold_next'; Wait { param($to) Get 2 23 $w_.Multiplied; IfMore 2 16 $to } 'leave'; Call 'fold_one'; Goto 'folding' }
    Part 'fold_some' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Keep 0 29 0
        Label 'some'; Get 0 29 0; Get 1 22 0; IfMore 0 1 'maybe'; $script:k.Op('dealloc-return'); Label 'maybe'; Get 2 23 $w_.Multiplied; IfMore 2 1 'ready'; $script:k.Op('dealloc-return'); Label 'ready'; Call 'fold_one'; Goto 'some'
    }
    # its next one: this hand's rows of the job's tiles, which pass it is of and how many outputs of it are done stand in the hand's room
    Part 'fold_one' 'Group' {
        $script:k.Enter(); Get 16 22 0; Put 24 19 $h_.Pass; Get 17 24 0; Get 25 24 8; Get 26 17 28; Imm 2 255; $script:k.R3('and', 4, 26, 2); $script:k.I('lsr-i', 5, 26, 8); $script:k.R3('and', 5, 5, 2); Mov 27 5
        Imm 1 ([AttentionCall]::Places - 1); $script:k.R3('and', 0, 16, 1); Times 0 0 ([AttentionCall]::PlaneBytes); Put 1 18 $f.Planes; Sum 0 0 1; Left 1 20 9; Sum 0 0 1
        $script:k.I('lsr-i', 1, 16, 1); Imm 2 ([AttentionCall]::Ring - 1); $script:k.R3('and', 1, 1, 2); Times 1 1 ([AttentionCall]::RingBytes); Sum 1 1 18; Get 2 17 8; Sum 1 1 2; Imm 2 1; $script:k.R3('and', 2, 16, 2); Get 3 17 12; $script:k.R3('mpyi', 2, 2, 3); Sum 1 1 2
        Get 6 17 24; Get 3 17 20; Sum 3 3 18; Sum 3 3 25; Left 2 20 4; $script:k.R3('mpyi', 2, 2, 6); Sum 3 3 2; if ($Half) { Call 'fold' } else { $script:k.I('lsr-i', 7, 26, 24); IfMoreThan 7 0 'into'; Call 'fold'; Goto 'folded'
        Label 'into'; Left 8 7 2; Put 2 19 ($h_.Shift - 4); Sum 8 8 2; Get 8 8 0; Left 7 7 12; Near 2 ($fast_.Into - 4096); Sum 7 7 2; Call 'fold_into'; Label 'folded' }; Tell; Mov 16 16 1; Keep 16 22 0
        Left 27 27 7; Sum 25 25 27; Get 2 24 4; Mov 2 2 -1; IfMoreThan 2 0 'same'; Mov 17 17 32; Keep 17 24 0; Get 2 17 0; Imm 25 0; Label 'same'; Keep 2 24 4; Keep 25 24 8; $script:k.Leave()
    }
    # 16 rows to the matrix unit's codes. r0 the first of them, int32   r1 gains   r2 where its rows stand in the first tile   r3 steps   r4 what 1 is worth in each row   r5 the gains' top
    foreach ($one in @(5120, 1), @(6144, 0), @(1024, 0)) {
        $width, $normed = $one; if ($Half -and $width -eq 1024) { continue }
        Part "codes_$width" 'Plain' {
            $script:k.Enter(); Mov 24 0; Mov 25 1; Mov 26 2; Mov 27 3; Mov 17 4; Put 2 19 $h_.Times; Imm 1 ($width / 64); Keep 1 2 0; $script:k.Float(1, 1e-6); Keep 1 2 8; $script:k.Float(1, 1 / $width); Keep 1 2 12; Keep 5 2 16; Imm 1 $normed; Keep 1 2 20
            Put 3 19 $h_.Record; Imm 1 ($width / 128); Keep 1 3 0; Mov 1 2 24; Keep 1 3 4; Imm 16 0
            Label "row$width"; Get 1 17 0; Put 2 19 $h_.Times; Keep 1 2 4; Mov 0 24; Mov 1 25; Near 3 $fast_.Turned; Call 'row_times'; Near 0 $fast_.Turned; Imm 1 ($width / 1024); Call 'row_turn'
            Put 2 19 $h_.Record; Keep 27 2 8; Near 0 $fast_.Turned; Imm 1 3; $script:k.R3('and', 1, 16, 1); Times 1 1 $width; Near 3 $fast_.Codes; Sum 1 1 3; Call 'row_codes'
            Imm 1 3; $script:k.R3('and', 1, 16, 1); IfIs 1 3 "tile$width"; Goto "on$width"; Label "tile$width"; Near 0 $fast_.Codes; Mov 1 26; Imm 2 ($width / 128); Imm 3 $width; Call 'tile_codes'; Mov 26 26 128
            Label "on$width"; Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_some'; Put 24 24 (4 * $width); Mov 17 17 4; Mov 27 27 4; Mov 16 16 1; IfMoreThan 16 15 "coded$width"; Goto "row$width"; Label "coded$width"; $script:k.Leave()
        }
    }
    # x += N times what 1 in it is worth, this hand's 16 rows of 5,120; N stands in E. r0 the rows' steps, r1 what goes with them
    Part 'add_rows' 'Plain' {
        $script:k.Enter(); Mov 16 0; Mov 17 1; Mine 24 18 $f.X 20480; Mine 25 18 $f.E 20480; Put 26 19 $h_.Add; Imm 1 80; Keep 1 26 0; Imm 27 16
        Label 'add_row'; Get 1 16 0; $script:k.R3('sfmpy', 1, 1, 17); Keep 1 26 4; Mov 0 24; Mov 1 25; Mov 2 26; Call 'add_one'; Put 24 24 20480; Put 25 25 20480; Mov 16 16 4; Put 2 19 $h_.Limit; Get 0 2 0; Mov 27 27 -1; IfMoreThan 27 0 'add_row'; $script:k.Leave()
    }
    # 32 lanes that every vector goes through: h = h ^ v, then xorshift and a constant; at the end eight lanes at a time go into one, so 16 bytes stand there eight times. Nothing when
    # the input does not ask for it.
    Part 'digest_new' 'Group' { Get 1 23 $w_.Wants; IfMoreThan 1 0 'digest_do'; $script:k.Op('return'); Label 'digest_do'; Imm 1 0x6A09E667; $script:k.R2('vsplat', 0, 1); Put 1 19 $h_.Digest; $script:k.Store('vstore', 0, 1, 0); $script:k.Op('return') }
    Part 'digest' 'Group' {
        Get 4 23 $w_.Wants; IfMoreThan 4 0 'digesting'; $script:k.Op('return'); Label 'digesting'; Put 4 19 $h_.Digest; $script:k.Load('vload', 0, 4, 0); Imm 5 13; Imm 6 17; Imm 7 5; Imm 8 0x3C6EF372; $script:k.R2('vsplat', 3, 8); $script:k.Loop(1, 1, 'pieces'); Mov 9 0; $script:k.Loop(0, 2, 'vectors')
        $script:k.Load('vload', 1, 9, 0); Mov 9 9 128; $script:k.R3('vxor', 0, 0, 1); $script:k.R3('vasl-w', 2, 0, 5); $script:k.R3('vxor', 0, 0, 2); $script:k.R3('vlsr-uw', 2, 0, 6); $script:k.R3('vxor', 0, 0, 2); $script:k.R3('vasl-w', 2, 0, 7); $script:k.R3('vxor', 0, 0, 2); $script:k.R3('vadd-w', 0, 0, 3); $script:k.Op('endloop0')
        Sum 0 0 3; $script:k.Op('endloop1'); $script:k.Store('vstore', 0, 4, 0); $script:k.Op('return')
    }
    Part 'digest_out' 'Group' { Get 4 23 $w_.Wants; IfMoreThan 4 0 'digested'; $script:k.Op('return'); Label 'digested'; Put 4 19 $h_.Digest; $script:k.Load('vload', 0, 4, 0); [RowKernels]::Fold($script:k, 'vxor', 0, 1, 16); Left 1 0 9; Put 2 23 4096; Sum 1 1 2; Left 2 20 7; Sum 1 1 2; $script:k.Store('vstore', 0, 1, 0); $script:k.Op('return') }
    if ($Emulate) {
        # what the matrix unit leaves of 128 inputs: for 64 rows and 32 outputs the sum of weight times code, low bytes and high bytes. r10 codes, r12 weights, r9 sums; keeps those and r7, r16 to r27
        Part 'stand' 'Group' {
            Put 1 23 (Get-AttentionCallStacks 6); Mov 2 12; Imm 3 0xAAAAAAAAL; $script:k.R2('vsplat', 30, 3); Imm 3 0x03030303; $script:k.R2('vsplat', 31, 3); Imm 3 8; $script:k.Loop(0, 3, 'open')
            # weights as t + 2, a vector for each four inputs
            $script:k.Load('vload', 0, 2, 0); $script:k.R3('vxor', 0, 0, 30); $script:k.R3('vand', 1, 0, 31); $script:k.Store('vstore', 1, 1, 0); foreach ($q in 1..3) { Imm 4 (2 * $q); $script:k.R3('vlsr-uw', 1, 0, 4); $script:k.R3('vand', 1, 1, 31); $script:k.Store('vstore', 1, 1, 128 * $q) }; Mov 1 1 512; Mov 2 2 128; $script:k.Op('endloop0')
            Mov 5 10; Mov 6 9; Put 8 9 2048; Imm 4 16; $script:k.Loop(1, 4, 'rows')
            foreach ($r in 0..3) { $script:k.R3('vxor', (8 + $r), (8 + $r), (8 + $r)); $script:k.R3('vxor', (12 + $r), (12 + $r), (12 + $r)) }; Put 1 23 (Get-AttentionCallStacks 6); Mov 2 5; Imm 3 4; $script:k.R3('vxor', 24, 24, 24); Imm 13 0x01010101; $script:k.Loop(0, 3, 'blocks')
            $script:k.Load('vload', 16, 2, 0); $script:k.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13)
            foreach ($i in 0..7) { $script:k.Load('vload', 16, 1, 128 * $i); foreach ($r in 0..3) { Get 11 2 (32 * $r + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }
            Put 1 1 1024; Put 2 2 2048; $script:k.Op('endloop0')
            # less twice the codes' sum, which the weights' 2 added: eight lanes a row
            Put 1 23 ((Get-AttentionCallStacks 6) + 4096); $script:k.Store('vstore', 24, 1, 0)
            foreach ($r in 0..3) { Get 2 1 (32 * $r); foreach ($i in 1..7) { Get 3 1 (32 * $r + 4 * $i); Sum 2 2 3 }; Left 2 2 1; $script:k.R2('vsplat', 16, 2); $script:k.R3('vsub-w', (8 + $r), (8 + $r), 16) }
            Imm 3 255; $script:k.R2('vsplat', 20, 3); $script:k.R3('vxor', 21, 21, 21); $script:k.R3('vxor', 22, 22, 22)
            foreach ($r in 0..3) { Imm 3 (8 * $r); $script:k.R3('vand', 16, (8 + $r), 20); $script:k.R3('vasl-w', 16, 16, 3); $script:k.R3('vor', 21, 21, 16); Imm 3 8; $script:k.R3('vlsr-uw', 16, (8 + $r), 3); $script:k.R3('vand', 16, 16, 20); Imm 3 (8 * $r); $script:k.R3('vasl-w', 16, 16, 3); $script:k.R3('vor', 22, 22, 16) }
            $script:k.Store('vstore', 21, 6, 0); $script:k.Store('vstore', 22, 8, 0); Mov 5 5 128; Mov 6 6 128; Mov 8 8 128; $script:k.Op('endloop1'); $script:k.Op('return')
        }
        # the copies, by a thread of their own: one descriptor after the other, at its own pace
        Part 'engine' 'Plain' {
            Label 'idle'; Breathe; Get 1 23 $w_.Finish; IfMoreThan 1 0 'halt'; Get 1 23 $w_.Started; IfMoreThan 1 0 'begin'; Goto 'idle'; Label 'begin'; Get 16 23 $w_.Head; Imm 17 0; Imm 18 0
            Label 'one'; if ($Stall) { Mov 17 17 1; IfMoreThan 17 100 'stalled' }; $script:k.Op('syncht'); Get 2 16 4; $script:k.I('lsr-i', 3, 2, 7); Get 4 16 8; Get 5 16 12; $script:k.Loop(0, 3, 'carry'); $script:k.Load('vload', 0, 4, 0); $script:k.Store('vstore', 0, 5, 0); Mov 4 4 128; Mov 5 5 128; $script:k.Op('endloop0'); Tell; Imm 3 0x80000000L; $script:k.R3('or', 2, 2, 3); Keep 2 16 4
            if ($Late) { $script:k.Op('syncht'); Mov 18 18 1; Imm 3 15; $script:k.R3('and', 3, 18, 3); IfIs 3 0 'late'; Goto 'prompt'; Label 'late'; Imm 19 20000; Label 'later'; Breathe; Mov 19 19 -1; IfMoreThan 19 0 'later'; Label 'prompt' }
            Label 'behind'; Get 1 16 0; Imm 14 0; $script:k.R3('gtu', 0, 1, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_more' }); Get 1 23 $w_.Finish; IfMoreThan 1 0 'halt'; Breathe; Goto 'behind'; Label 'more'; Mov 16 1; Goto 'one'
            if ($Stall) { Label 'stalled'; Breathe; Get 1 23 $w_.Finish; IfMoreThan 1 0 'halt'; Goto 'stalled' }
            Label 'halt'; Imm 1 2; Keep 1 23 $w_.Finish; Imm 0 0; Imm 6 93; System 1
        }
    }
    foreach ($one in @('queries', 'Queries'), @('align', 'Align'), @('soften', 'Soften'), @('mix', 'Mix'), @('gate_read', 'GateRead'), @('row_times', 'RowTimes'), @('row_turn', 'RowTurn'), @('row_codes', 'RowCodes'), @('tile_codes', 'TileCodes'), @('add_one', 'AddRow')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [HeadKernels]::($one[1])($one[0]) }) }
    if (!$Half) { $script:parts.Add(@{ Name = 'silu_times'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_silu_times' }) + [GateKernels]::SiluTimes('silu_times') }) }
    $script:parts.Add(@{ Name = 'fold'; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = 'call_fold' }) + [FoldKernels]::FoldTiles('fold') })
    if (!$Half) { $script:parts.Add(@{ Name = 'fold_into'; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = 'call_fold_into' }) + [FoldKernels]::FoldInto('fold_into') }); $script:parts.Add(@{ Name = 'into_scales'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_into_scales' }) + [FoldKernels]::IntoScales('into_scales') }) }
    # last, because the stand-ins are long and the others' jumps are not
    if (!$Feed) {
        $pairs_ = @(@('unit_score', [int[]](0..7).ForEach({ 2048 * $_ }), [int[]](0..7).ForEach({ 2048 * $_ }), 16384), @('unit_read', [int[]]@(0, 2048, 4096, 6144), [int[]]@(0, 2048, 32768, 34816), 8192))
        if (!$Emulate) { foreach ($one in $pairs_) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [PairKernels]::Product($one[0], $one[1], $one[2], $one[3], 16384) }) } }
        else { foreach ($one in $pairs_) { $name_, $from_, $by_, $act_ = $one; Part $name_ 'Group' {
            # the same bytes as PairKernels.Product leaves: first each row's inputs four by four, then 32 outputs of four rows at a time
            Put 4 18 $f.Spare; Imm 7 0x80808080L; $script:k.R2('vsplat', 30, 7); Imm 7 255; $script:k.R2('vsplat', 31, 7)
            foreach ($plane in 0, 1) { foreach ($block in $from_) { Put 5 0 ($block + $plane * $act_); Imm 6 16; $script:k.Loop(1, 6, "${name_}_turn$plane-$block"); foreach ($row in 0..3) { Imm 6 8; Mov 8 5; $script:k.Loop(0, 6, "${name_}_gather$plane-$block-$row"); foreach ($i in 0..3) { $script:k.Load('load-ub', (10 + $i), 8, (4 * $i + $row)) }; foreach ($i in 1..3) { Left (10 + $i) (10 + $i) (8 * $i); $script:k.R3('or', 10, 10, (10 + $i)) }; Keep 10 4 0; Mov 4 4 4; Mov 8 8 16; $script:k.Op('endloop0') }; Mov 5 5 128; $script:k.Op('endloop1') } }
            $rows_ = 2048; $tile_ = 0
            foreach ($sum_ in @(, @(0, 0)), @(@(1, 0), @(0, 1)), @(, @(1, 1))) {
                $bytes_ = $tile_ -eq 6 ? 2 : 3
                foreach ($half in 0, 1) {
                    Put 9 18 $f.Spare; Put 8 2 (2048 * ($tile_ + 8 * $half)); Imm 6 16; $script:k.Loop(1, 6, "${name_}_four$tile_-$half"); foreach ($v in 0..7) { $script:k.R3('vxor', $v, $v, $v) }
                    foreach ($pair in $sum_) { for ($b = 0; $b -lt $from_.Length; $b++) {
                        Put 10 1 ($by_[$b] + 16384 * $pair[1] + 1024 * $half); Put 11 9 ($rows_ * ($b + $from_.Length * $pair[0]))
                        foreach ($i in 0..7) { $script:k.Load('vload', 8, 10, 0); Mov 10 10 128; $script:k.R3('vxor', 8, 8, 30); foreach ($row in 0..3) { Get 12 11 (32 * $row + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', $row, 8, 12); $script:k.R3('vrmpy-acc-uw-ub-ub', (4 + $row), 30, 12) } }
                    } }
                    foreach ($row in 0..3) { $script:k.R3('vsub-w', $row, $row, (4 + $row)); if (!$tile_) { Imm 12 8388608; $script:k.R2('vsplat', 9, 12); $script:k.R3('vadd-w', $row, $row, 9) } }
                    for ($b = 0; $b -lt $bytes_; $b++) { $script:k.R3('vxor', 10, 10, 10); foreach ($row in 0..3) { Imm 12 (8 * $b); Imm 13 (8 * $row); $script:k.R3('vlsr-uw', 9, $row, 12); $script:k.R3('vand', 9, 9, 31); $script:k.R3('vasl-w', 9, 9, 13); $script:k.R3('vor', 10, 10, 9) }; Put 12 8 (2048 * $b); $script:k.Store('vstore', 10, 12, 0) }
                    Mov 8 8 128; Mov 9 9 128; $script:k.Op('endloop1')
                }
                $tile_ += $bytes_
            }
            $script:k.Op('return')
        } } }
    }
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-AttentionCallOutput) }
}
