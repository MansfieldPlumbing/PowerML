# Any of the 16 full attention layers of Bonsai 2.5 27B in one call, 64 rows: the steps of its program, for the phone and, with -Emulate, for QEMU. README.md, "The layer in one call".
# PSC compiles it with StepProgram.ps1, on its HexagonExecution faculty and its kernels' assembly (README.md, "Nothing runs as a script").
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
    static [object[][]] Passes([string] $part) {
        [hashtable] $f = [AttentionCall]::Fast(); [Collections.Generic.List[object[]]] $made = [Collections.Generic.List[object[]]]::new(); [int] $slot = 786432
        if ($part -ne 'feed') {
            $made.Add([object[]]@('self_attn.k_proj', 0, 32, 0, 40, [int]$f.Codes, ([int]$f.N + $slot), 4096, 1)); $made.Add([object[]]@('self_attn.v_proj', 0, 32, 0, 40, [int]$f.Codes, ([int]$f.N + $slot + 262144), 4096, 1))
            for ([int] $g = 0; $g -lt 4; $g++) { $made.Add([object[]]@('self_attn.q_proj', (3072 * $g), 96, 0, 40, [int]$f.Codes, ([int]$f.N + $slot * ($g -band 1)), 12288, 1)) }
            $made.Add([object[]]@('self_attn.o_proj', 0, 160, 0, 48, [int]$f.Codes, [int]$f.E, 20480, 4))
        }
        if ($part -ne 'half') {
            for ([int] $s = 0; $s -le 17; $s++) {
                if ($s -lt 17) { $made.Add([object[]]@('mlp.gate_proj', (1024 * $s), 32, 0, 40, [int]$f.Codes, [int]$f.N, 4096, 5)); $made.Add([object[]]@('mlp.up_proj', (1024 * $s), 32, 0, 40, [int]$f.Codes, ([int]$f.N + 262144), 4096, 5)) }
                if ($s) { $made.Add([object[]]@('mlp.down_proj', 0, 160, (8 * ($s - 1)), 8, ([int]$f.InnerCodes + 65536 * (($s - 1) -band 1)), [int]$f.X, 20480, (5 + $s), (1 + (($s - 1) -band 1)))) }
            }
        }
        return $made.ToArray()
    }
    # What is paid once: a job is one tile, or five of down's small ones, and has one place for its planes; a batch of weights is two jobs, one copy. In a batch stand all its 2-bit weights, then each tile's steps and seed.
    # a layer's record in bytes, and how far into the output thread $n's stack reaches, 1 to 4 the hands', 5 and 6 for -Emulate
    static [long] Record([string] $part) { [long] $end = [AttentionCall]::Stream; foreach ($one in [AttentionCall]::Passes($part)) { $end += [int]$one[2] * (1088 * [int]$one[4] + 128) }; return ($end + 4095) -band -4096 }
    static [int] Stacks([int] $n) { return 4096 + 512 * [AttentionCall]::Digests + [AttentionCall]::XBytes + 8192 * $n }
    # and all of the output: behind the stacks a room for each hand, and what 1 is worth in each row
    static [int] Output() { return [AttentionCall]::Stacks(7) + 4 * [AttentionCall]::RoomBytes + 4096 }
    static [int] Together([object[]] $pass) { if ([int]$pass[4] -eq 8) { return 5 }; return 1 }
    static [int] Jobs([string] $part) { [int] $all = 0; foreach ($one in [AttentionCall]::Passes($part)) { $all += [int]([int]$one[2] / [AttentionCall]::Together($one)) }; return $all }
}

# The program: Steps of K are the job, Parts what stands behind it. $Which: whole, half or feed. $Stall, with $Emulate: the copies stop after 100, to see that all threads leave. $Late: after every 16th copy the engine stands still between saying that
# it is done and looking which one comes next.
class AttentionCallProgram : StepProgram {
    [bool]$Half; [bool]$Feed; [hashtable]$Fast; [hashtable]$Small; [hashtable]$Numbers; [hashtable]$Chain; [hashtable]$Own; [int]$Count; [int]$Jobs; [int]$Ahead; [int]$DigestBytes; [int]$Rooms; [int]$Units
    # where the chunk of this block's own positions stands in the cache, for one kept head; r2, r3 and r15 are lost
    [void] KeptAt([int]$d, [int]$head) { $this.Get(2, 23, [int]$this.Words.Chunks); $this.Times(2, 2, $head); $this.Get(3, 23, [int]$this.Words.Chunk); $this.Sum(2, 2, 3); $this.Left(2, 2, 17); $this.Get($d, 23, [int]$this.Words.Kept); $this.Sum($d, $d, 2) }
    [void] Stage([int]$n) { $this.Tell(); $this.Imm(1, $n); $this.Keep(1, 22, 4) }
    # r{d} = an address plus this hand's first row, $row bytes each; r14 and r15 are lost
    [void] Mine([int]$d, [int]$base, [long]$offset, [int]$row) { $this.Put($d, $base, $offset); $this.Times(14, 20, 16 * $row); $this.Sum($d, $d, 14) }
    # a place in this hand's part of fast memory; r14 and r15 are lost
    [void] Near([int]$d, [int]$offset) { $this.Put($d, 18, [int]$this.Fast.Work + $offset); $this.Left(14, 20, 16); $this.Sum($d, $d, 14) }
    [void] Number([int]$d, [string]$name) { $this.Put(15, 21, [int]$this.Numbers[$name]); $this.Get($d, 15, 0) }
    # rows to codes, once r0 to r3 stand: the gains' top, and what 1 is worth in each row
    [void] Codes([string]$routine, [string]$gain, [int]$units_) { $this.Mine(4, 23, $this.Units + $units_, 4); $this.Number(5, $gain); $this.Call($routine) }
    # one piece of a digest from r0 on: $vectors vectors, $times_ times, $apart_ bytes from one to the next
    [void] Piece([int]$vectors, [int]$times_, [int]$apart_) { $this.Imm(1, $vectors); $this.Imm(2, $times_); $this.Imm(3, $apart_); $this.Call('digest') }
    [void] FoldTo([int]$n) { $this.Imm(0, $n); $this.Call('fold_to') }
    # the place of pair $n, two by turns, this hand's rows
    [void] Place([int]$d, [int]$n, [long]$offset) { $this.Imm(15, 1); $this.K.R3('and', $d, $n, 15); $this.Times($d, $d, [AttentionCall]::PairBytes); $this.Put($d, $d, [int]$this.Fast.Pairs + $offset); $this.Sum($d, $d, 18); $this.Left(15, 20, 9); $this.Sum($d, $d, 15) }
    AttentionCallProgram([string]$Which, [bool]$Emulate, [bool]$Stall, [bool]$Late) : base($Emulate, $Stall, $Late) {
        $this.Half = $Which -eq 'half'; $this.Feed = $Which -eq 'feed'; $this.Fast = [AttentionCall]::Fast(); $this.Small = [AttentionCall]::Small(); $this.Count = [AttentionCall]::Whole; if ($this.Half) { $this.Count = [AttentionCall]::Attention }; if ($this.Feed) { $this.Count = [AttentionCall]::Feed }
        $this.Jobs = [AttentionCall]::Jobs($Which); $this.Ahead = $this.Feed ? 0 : 608; $this.DigestBytes = 512 * [AttentionCall]::Digests
        $this.Numbers = @{}; for ([int]$n = 0; $n -lt [AttentionCall]::Numbers.Length; $n++) { $this.Numbers[[AttentionCall]::Numbers[$n]] = [int]$this.Small.Numbers + 4 * $n }   # in the layer's record
        # Fast memory answers a scalar load slowly, so what a scalar register reads or writes stands behind the stacks, in cached memory: a room for each hand, and what 1 is worth in each row
        $this.Rooms = [AttentionCall]::Stacks(7); $this.Units = $this.Rooms + 4 * [AttentionCall]::RoomBytes
        # the record (r23): 0 and 8 ticks, 44 done, 176 who gave up, 1,024 on the first thread's ticks (the wrapper writes two times of its own at 64); each word that others wait for stands
        # 64 bytes or more from any other thread's, and none in a descriptor
        $this.Words = @{ Ticks = 1024; Quit = 176; Started = 256; Tail = 260; Head = 264; Finish = 268; Past = 384; Chunk = 388; Wants = 392; Kept = 396; OldAt = 400; OldLeft = 404; Chunks = 420; AskAt = 424; AskPass = 428; AskLeft = 432; Left = 472; Layer = 180; Multiplied = 512; Scored = 516; Read = 520; Ends = 480; Stood = 484; Score = 436; Given = 640; Here = 576; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Descriptors = 2048 }
        # Descriptors. Twice as many for the weights' batches and the older chunks as they have places: the engine reads which one comes next after it has said that one is done, so a descriptor may be filled
        # in again only once the one behind it is done too. With as many as places that held only as long as the engine was quick (found by second/duet, in the ends' program).
        $this.Chain = @{ Tiles = 8; Old = 8; Olds = 4; X = 12; Angles = 13; Small = 14; Kept = 15; End = 23 }
        # a hand's room, and its rows on their way to codes in fast memory
        $this.Room = @{ Times = 0; Record = 384; General = 640; Add = 1920; Gate = 2176; Silu = 2816; Digest = 3456; Limit = 3584; Stack = 3588; Row = 3596; Pass = 3600; Left = 3604; Made = 3608; Shift = 3612; Look = 3620; Softened = 3624; MixHead = 3628; MixChunk = 3632; Seen = 3636; Floats = 3712; Minus = 3840; State = 4096 }
        $this.Own = @{ Turned = 0; Codes = 24576; Into = 49152; Scores = 0; Reads = 8192; Shares = 24576; Less = 28672; Queries = 32768 }
        # no two threads' words in 64 bytes, and nothing twice: words over descriptors once let the matrix unit start too early (New-MlphalfLibrary.ps1's first run)
        $taken = [Collections.Generic.HashSet[int]]::new(); foreach ($one in [int[][]]@([int[]]@([int]$this.Words.Ticks, 64), [int[]]@(128, 64), [int[]]@(256, 64), [int[]]@(384, 64), [int[]]@(448, 64), [int[]]@([int]$this.Words.Multiplied, 64), [int[]]@([int]$this.Words.Here, 64), [int[]]@([int]$this.Words.Given, 64), [int[]]@([int]$this.Words.Threads, 64), [int[]]@([int]$this.Words.About, 128), [int[]]@([int]$this.Words.Hands, 512), [int[]]@([int]$this.Words.Descriptors, (64 * [int]$this.Chain.End)), [int[]]@([int]$this.Words.Mine, 128))) { for ([int]$o = $one[0]; $o -lt $one[0] + $one[1]; $o += 4) { if (!$taken.Add($o) -or $o -ge 4096 -or ($o -ge 64 -and $o -lt 80)) { throw "The record's word $o has two uses." } } }
        $this.StandAt = [AttentionCall]::Stacks(6)
        $this.Matrix('The bytes of a place', [int]$this.Fast.Planes, 2048, [int]([AttentionCall]::Places * [AttentionCall]::PlaneBytes / 2048), 2048); $this.Matrix('The codes', [int]$this.Fast.Codes, 2048, 192, 2048)
        if (!$this.Feed) { $this.Matrix('The queries', [int]$this.Fast.Asked, 2048, 96, 2048); $this.Matrix('The new chunks', [int]$this.Fast.New, 2048, 256, 2048); $this.Matrix('The older chunks', [int]$this.Fast.Old, 2048, 128, 2048); $this.Matrix('The pairs', [int]$this.Fast.Pairs, 2048, 208, 2048) }
    }
        # the whole program; one that stands on this one may take the parts it needs instead
        [void] Build() {
        $this.Thread(); $this.Hand(); $this.AddSendPart(); $this.Unit(); if (!$this.Feed) { $this.Heads() }; $this.Queues(); $this.RowParts(); $this.Kernels()
    }
    hidden [void] Thread() {
        # ======== the first thread. r18 fast memory, r20 input, r21 the layer's record, r23 record, r24 next batch to send, r25 next chunk to send, r26 chunks that are here, r27 chunks there are
        $this.K.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $this.K.Enter(); $this.K.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $this.K.Store('store-d', 0, 23, 0)
        $this.Imm(0, 0); $this.Keep(0, 23, 44); for ([int]$n = 0; $n -le 9; $n++) { $this.Keep(0, 23, [int]$this.Words.Ticks + 4 * $n) }; foreach ($name in [string[]]@('Quit', 'Started', 'Tail', 'Head', 'Finish', 'Multiplied', 'Given', 'Here')) { $this.Keep(0, 23, [int]$this.Words[$name]) }
        for ([int]$hand = 0; $hand -le 3; $hand++) { foreach ($o in [int[]]@(0, 4, 8, 16, 20, 24, 28)) { $this.Keep(0, 23, [int]$this.Words.Hands + 128 * $hand + $o) } }; $this.Keep(0, 23, [int]$this.Words.Scored); $this.Keep(0, 23, [int]$this.Words.Read); for ([int]$n = 0; $n -le 5; $n++) { $this.Keep(0, 23, [int]$this.Words.Score + 4 * $n) }
        $this.Put(1, 20, [AttentionCall]::XBytes); $this.Get(2, 1, 0); $this.Keep(2, 23, [int]$this.Words.Past); $this.Get(3, 1, 4); $this.Keep(3, 23, [int]$this.Words.Wants); $this.Get(3, 1, 16); $this.Keep(3, 23, [int]$this.Words.Chunks)
        # the cache, and the layer's record, which r21 is from here on. What isn't there, or is no full attention layer with these tiles, isn't run: done says 3
        $this.Put(21, 21, 4096); $this.Get(5, 1, 12); $this.Left(5, 5, 12); $this.Sum(5, 5, 21); $this.Keep(5, 23, [int]$this.Words.Kept); $this.Keep(5, 23, [int]$this.Words.OldAt); $this.Get(4, 1, 8); $this.Keep(4, 23, [int]$this.Words.Layer); $this.Get(5, 21, 0); $this.IfIs(5, [AttentionCall]::Arena, 'arena'); $this.Goto('other')
        $this.Label('arena'); $this.Get(6, 21, 12); $this.Mov(7, 21, 128); $this.Label('seek'); $this.IfMoreThan(6, 0, 'entry'); $this.Goto('other'); $this.Label('entry'); $this.Get(5, 7, 0); $this.K.R3('eq', 0, 5, 4); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_found' }); $this.Mov(7, 7, 32); $this.Mov(6, 6, -1); $this.Goto('seek')
        $this.Label('other'); $this.Imm(0, 3); $this.Keep(0, 23, 44); $this.K.Leave()
        $this.Label('found'); if (!$this.Feed) { $this.Get(5, 7, 4); $this.IfIs(5, [AttentionCall]::Kind, 'kind'); $this.Goto('other'); $this.Label('kind') }; $this.Get(5, 7, 16); $this.IfIs(5, [AttentionCall]::Tiles, 'lined'); $this.Goto('other'); $this.Label('lined'); $this.Get(5, 7, 24); $this.IfMoreThan(5, $this.Count - 1, 'known'); $this.Goto('other'); $this.Label('known'); $this.Get(5, 7, 8); $this.Sum(21, 21, 5)
        $this.K.I('lsr-i', 3, 2, 7); $this.Keep(3, 23, [int]$this.Words.Chunk); $this.Mov(4, 3, 1); $this.Times(4, 4, 24); $this.Keep(4, 23, [int]$this.Words.Score + 12); $this.Left(27, 3, 2); $this.Keep(3, 23, [int]$this.Words.OldLeft)
        if ($this.Emulate) { $this.Imm(0, 0x50F00); $this.Put(1, 23, [AttentionCall]::Stacks(5)); for ([int]$r = 2; $r -le 5; $r++) { $this.Imm($r, 0) }; $this.Imm(6, 220); $this.System(1); $this.Mov(1, 0); $this.IfMoreThan(1, 0, 'engine_made'); $this.Goto('engine'); $this.Label('engine_made') }
        # x, the angles and the small tables; the other half of the chunk that this block completes
        $this.Mov(10, 20); $this.Put(11, 18, [int]$this.Fast.X); $this.Send([int]$this.Chain.X, [AttentionCall]::XBytes)
        if (!$this.Feed) { $this.Put(10, 20, [AttentionCall]::XBytes + 128); $this.Put(11, 18, [int]$this.Fast.Angles); $this.Send([int]$this.Chain.Angles, 16384) }
        $this.Mov(10, 21); $this.Put(11, 18, [int]$this.Fast.Small); $this.Send([int]$this.Chain.Small, [int]$this.Small.End)
        if (!$this.Feed) { $this.Get(2, 23, [int]$this.Words.Past); $this.Imm(3, 64); $this.K.R3('and', 2, 2, 3); $this.IfIs(2, 0, 'fresh')
        for ([int]$head = 0; $head -le 3; $head++) { foreach ($part in [int[]]@(0, 1)) { $this.KeptAt(10, $head); $this.Put(10, 10, 65536 * $part); $this.Put(11, 18, [int]$this.Fast.New + 131072 * $head + 65536 * $part); $this.Send([int]$this.Chain.Kept + 2 * $head + $part, 32768) } }
        $this.Label('fresh') } else { $this.Imm(27, 0) }
        $this.Imm(24, 0); $this.Imm(25, 0); $this.Imm(26, 0); $this.Imm(22, 0); $this.Put(1, 21, [AttentionCall]::Stream); $this.Keep(1, 23, [int]$this.Words.AskAt); $this.Put(1, 21, [AttentionCall]::Tiles); $this.Keep(1, 23, [int]$this.Words.AskPass); $this.Get(2, 1, 0); $this.K.I('lsr-i', 2, 2, 1); $this.Keep(2, 23, [int]$this.Words.AskLeft); $this.Call('pump')
        $this.Lock($false)
        for ([int]$w = 0; $w -le 3; $w++) {
            $this.Put(7, 23, [int]$this.Words.Mine + 32 * $w); $this.Keep(18, 7, 0); $this.Keep(21, 7, 4); $this.Keep(23, 7, 8); $this.Imm(1, $w); $this.Keep(1, 7, 12)
            if ($this.Emulate) { $this.Imm(0, 0x50F00); $this.Put(1, 23, [AttentionCall]::Stacks($w + 1)); for ([int]$r = 2; $r -le 5; $r++) { $this.Imm($r, 0) }; $this.Imm(6, 220); $this.Tell(); $this.System(1); $this.Mov(1, 0); $this.IfMoreThan(1, 0, "made$w"); $this.Put(0, 23, [int]$this.Words.Mine + 32 * $w); $this.Goto('hand'); $this.Label("made$w") }
            else {
                $this.Put(1, 23, [int]$this.Words.About + 32 * $w); $this.Imm(5, 0); foreach ($o in [int[]]@(0, 4, 8, 12)) { $this.Keep(5, 1, $o) }; $this.Imm(5, 0x007F0000L); $this.Keep(5, 1, 16); $this.Imm(5, 0xFFFEFF00L); $this.Keep(5, 1, 20); $this.Imm(5, 8192); $this.Keep(5, 1, 24); $this.Put(5, 23, ([AttentionCall]::Stacks($w + 1)) - 8192); $this.Keep(5, 1, 28); $this.Tell()
                $this.Put(0, 23, [int]$this.Words.Threads + 4 * $w); $this.Mov(3, 7); $this.Far(2, 'hand'); $this.Import('qurt_thread_create')
            }
        }
        # all that was asked for before the weights is here once the last of it is
        $this.Opened(); $this.Since(); if (!$this.Feed) { $this.Get(2, 23, [int]$this.Words.Past); $this.Imm(3, 64); $this.K.R3('and', 2, 2, 3); $this.IfIs(2, 0, 'three')
        [string]$to = $this.Look(); $this.Put(1, 23, [int]$this.Words.Descriptors + 64 * ([int]$this.Chain.Kept + 7)); $this.Done(2, 1); $this.IfMoreThan(2, 0, $to); $this.Else(); $this.Call('pump'); $this.Or('over'); $this.Goto('all')
        $this.Label('three') }
        [string]$to = $this.Look(); $this.Put(1, 23, [int]$this.Words.Descriptors + 64 * [int]$this.Chain.Small); $this.Done(2, 1); $this.IfMoreThan(2, 0, $to); $this.Else(); $this.Call('pump'); $this.Or('over')
        $this.Label('all'); $this.Spent([int]$this.Words.Ticks + 0); $this.Tell(); $this.Imm(1, 1); $this.Keep(1, 23, [int]$this.Words.Given)
        $this.Call('matrix')
        $this.Since()
        $this.Label('over')
        if ($this.Emulate) { for ([int]$w = 0; $w -le 3; $w++) { $this.Label("stay$w"); $this.Breathe(); $this.Get(2, 23, [int]$this.Words.Hands + 128 * $w + 12); $this.IfMoreThan(2, 0, "went$w"); $this.Goto("stay$w"); $this.Label("went$w") }; $this.Imm(2, 1); $this.Keep(2, 23, [int]$this.Words.Finish); $this.Label('engine_wait'); $this.Breathe(); $this.Get(2, 23, [int]$this.Words.Finish); $this.IfMoreThan(2, 1, 'engine_gone'); $this.Goto('engine_wait'); $this.Label('engine_gone') }
        else { for ([int]$w = 0; $w -le 3; $w++) { $this.Get(0, 23, [int]$this.Words.Threads + 4 * $w); $this.Put(1, 23, 788); $this.Import('qurt_thread_join') }; $this.K.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }
        if (!$this.Stall) { $this.Spent([int]$this.Words.Ticks + 20) }; $this.Lock($true); $this.Closing()
        $this.K.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $this.K.Store('store-d', 0, 23, 8); $this.Get(1, 23, [int]$this.Words.Quit); $this.Imm(0, 1); $this.Imm(14, 0); $this.K.R3('eq', 0, 1, 14); $this.K.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); $this.Imm(0, 2); $this.Keep(0, 23, 44); $this.K.Leave(); $this.Label('fine'); $this.Imm(0, 1); $this.Keep(0, 23, 44); $this.K.Leave()
    }
    hidden [void] Hand() {
        # ======== a hand. r16, r17, r24 to r27 its loops, r18 fast memory, r19 its work room, r20 which one it is, r21 given, r22 its words: 0 tiles folded, 4 stage, 8 chunks gone through, 12 gone, 16 on ticks; r23 record
        $this.Label('hand'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); $this.Mov(16, 0); $this.Lock($true); $this.Get(18, 16, 0); $this.Get(21, 16, 4); $this.Get(23, 16, 8); $this.Get(20, 16, 12)
        $this.Left(1, 20, 13); $this.Put(19, 23, $this.Rooms); $this.Sum(19, 19, 1); $this.Left(1, 20, 7); $this.Put(22, 23, [int]$this.Words.Hands); $this.Sum(22, 22, 1); $this.Put(1, 19, [int]$this.Room.Limit); $this.Keep(29, 1, 4); $this.Imm(2, 0); $this.Keep(2, 1, 0)
        [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Given); $this.IfMoreThan(2, 0, $to); $this.Or('leave')
        # what stays the same for all rows: 1 in x is worth 2^-20, in what the heads read as much as the layer says
        foreach ($one in [int[]]@(1280, 1536)) { if ($one -eq 1280) { $this.Imm(2, [BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))) } else { $this.Put(15, 21, [int]$this.Numbers['ReadUnit']); $this.Get(2, 15, 0) }; $this.Put(1, 23, $this.Units + $one); $this.Left(3, 20, 6); $this.Sum(1, 1, 3); for ([int]$i = 0; $i -le 15; $i++) { $this.Keep(2, 1, 4 * $i) } }
        $this.Put(1, 19, [int]$this.Room.Gate + 256); $this.Put(2, 18, [int]$this.Fast.Small + [int]$this.Small.Silu); $this.Put(3, 19, [int]$this.Room.Silu + 256); for ([int]$q = 0; $q -le 2; $q++) { $this.K.Load('vload', 0, 2, 128 * $q); $this.K.Store('vstore', 0, 1, 128 * $q); $this.K.Store('vstore', 0, 3, 128 * $q) }
        $this.Put(1, 21, [AttentionCall]::Tiles); $this.Put(2, 19, [int]$this.Room.Pass); $this.Keep(1, 2, 0); $this.Get(1, 1, 0); $this.Keep(1, 2, 4); $this.Imm(1, 0); $this.Keep(1, 2, 8)
        if (!$this.Feed) {
        # the first norm's codes
        $this.Mine(0, 18, [int]$this.Fast.X, 20480); $this.Put(1, 18, [int]$this.Fast.Small + [int]$this.Small.N1); $this.Mine(2, 18, [int]$this.Fast.Codes, 32); $this.Mine(3, 23, $this.Units, 4); $this.Codes('codes_5120', 'N1', 1280); $this.Stage(1)
        $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.Codes, 32); $this.Piece(160, 4, 2048); $this.Imm(0, 0); $this.Call('digest_out')
        # keys and values: each output to one power of two, keys over their root mean square and turned, both to the chunk
        $this.FoldTo(64)
        foreach ($part in [int[]]@(0, 1)) { $this.Mine(0, 18, [int]$this.Fast.N + 786432 + 262144 * $part, 4096); $this.Put(1, 18, [int]$this.Fast.Small + ($part ? [int]$this.Small['Values'] : [int]$this.Small['Keys'])); $this.Imm(2, 32); $this.Imm(3, 16); $this.Call('align') }
        $this.Put(16, 19, [int]$this.Room.General); foreach ($pair in [int[][]]@([int[]]@(0, 4), [int[]]@(4, 1024), [int[]]@(8, 512))) { $this.Imm(1, $pair[1]); $this.Keep(1, 16, $pair[0]) }; $this.Number(1, 'Key'); $this.Keep(1, 16, 12)
        $this.Put(17, 19, [int]$this.Room.Record); $this.Imm(1, 4); $this.Keep(1, 17, 0); $this.Imm(1, 131072); $this.Keep(1, 17, 4)
        $this.Mine(24, 18, [int]$this.Fast.N + 786432, 4096); $this.Mine(25, 18, [int]$this.Fast.Angles, 256); $this.Mine(27, 18, [int]$this.Fast.E, 2048); $this.Imm(26, 16)
        $this.Label('key'); $this.Mov(0, 24); $this.Mov(1, 27); $this.Mov(2, 16); $this.Put(3, 18, [int]$this.Fast.Small + [int]$this.Small.KeyGains); $this.Mov(4, 25); $this.Call('queries'); $this.Put(24, 24, 4096); $this.Mov(25, 25, 256); $this.Put(27, 27, 2048); $this.Mov(26, 26, -1); $this.IfMoreThan(26, 0, 'key'); $this.Stage(2)
        # Half a panel of the chunk holds 32 positions' keys side by side. So once all hands have made theirs, each takes one head's keys to the chunk; values go there four positions at a time
        [string]$to = $this.Look(); $this.Least(2, 4); $this.IfMoreThan(2, 1, $to); $this.Or('leave')
        foreach ($panel in [int[]]@(0, 1)) { $this.Put(0, 18, [int]$this.Fast.E + 65536 * $panel); $this.Left(1, 20, 9); $this.Sum(0, 0, 1); $this.Put(1, 18, [int]$this.Fast.New + 1024 * $panel); $this.Left(2, 20, 17); $this.Sum(1, 1, 2); $this.Get(2, 23, [int]$this.Words.Past); $this.Imm(3, 64); $this.K.R3('and', 2, 2, 3); $this.Left(2, 2, 9); $this.Sum(1, 1, 2); $this.Imm(2, 2048); $this.Imm(3, 16384); $this.Call('columns32') }
        $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.N + 786432, 4096); $this.Piece(1, 512, 0); $this.Imm(0, 1); $this.Call('digest_out'); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.N + 786432 + 262144, 4096); $this.Piece(1, 512, 0); $this.Imm(0, 2); $this.Call('digest_out')
        $this.Imm(26, 0)
        $this.Label('value'); $this.Mine(1, 23, $this.Units, 4); $this.Left(2, 26, 4); $this.Sum(1, 1, 2); $this.Number(3, 'ValueUnit'); $this.Put(4, 19, [int]$this.Room.Floats); for ([int]$i = 0; $i -le 3; $i++) { $this.Get(5, 1, 4 * $i); $this.K.R3('sfmpy', 5, 5, 3); $this.Keep(5, 4, 4 * $i) }
        $this.Mine(24, 18, [int]$this.Fast.N + 786432 + 262144, 4096); $this.Left(1, 26, 14); $this.Sum(24, 24, 1); $this.Get(25, 23, [int]$this.Words.Past); $this.Imm(3, 64); $this.K.R3('and', 25, 25, 3); $this.Left(25, 25, 9); $this.K.I('lsr-i', 1, 20, 1); $this.Left(1, 1, 11); $this.Sum(25, 25, 1); $this.Imm(1, 1); $this.K.R3('and', 1, 20, 1); $this.Left(1, 1, 9); $this.Sum(25, 25, 1); $this.Left(1, 26, 7); $this.Sum(25, 25, 1); $this.Put(25, 25, [int]$this.Fast.New + 65536); $this.Sum(25, 25, 18)
        for ([int]$head = 0; $head -le 3; $head++) { $this.Put(0, 24, 1024 * $head); $this.Imm(1, 4096); $this.Put(2, 25, 131072 * $head); $this.Imm(3, 16384); $this.Imm(4, 4); $this.Put(5, 19, [int]$this.Room.Floats); $this.Call('inputs4') }
        $this.Mov(26, 26, 1); $this.IfMoreThan(26, 3, 'valued'); $this.Goto('value')
        $this.Label('valued'); $this.Stage(3)
        $this.Put(1, 19, [int]$this.Room.Minus); $this.Imm(2, -8388608); $this.K.R2('vsplat', 0, 2); $this.K.Store('vstore', 0, 1, 0); $this.Put(1, 19, [int]$this.Room.Softened); $this.Imm(2, 0); foreach ($o in [int[]]@(0, 4, 8)) { $this.Keep(2, 1, $o) }
        # ---- six heads at a time, all that one kept head serves. r16 the group, r26 its tiles' end
        $this.Imm(16, 0); $this.Imm(26, 160)
        $this.Label('group'); $this.Mov(0, 26); $this.Call('fold_to')
        $this.Imm(1, 1); $this.K.R3('and', 1, 16, 1); $this.Times(1, 1, 786432); $this.Mine(24, 18, [int]$this.Fast.N, 12288); $this.Sum(24, 24, 1)                       # r24: its rows of the group's N
        $this.Mov(0, 24); $this.Times(1, 16, 12288); $this.Put(2, 18, [int]$this.Fast.Small + [int]$this.Small.Asks); $this.Sum(1, 1, 2); $this.Imm(2, 96); $this.Imm(3, 16); $this.Call('align')
        $this.Put(27, 19, [int]$this.Room.General); foreach ($pair in [int[][]]@([int[]]@(0, 6), [int[]]@(4, 2048), [int[]]@(8, 512))) { $this.Imm(1, $pair[1]); $this.Keep(1, 27, $pair[0]) }; $this.Number(1, 'Ask'); $this.Keep(1, 27, 12)
        # four rows' queries of six heads, and from there to the matrix unit's bytes
        $this.Mov(17, 24); $this.Mine(25, 18, [int]$this.Fast.Asked, 32); $this.Mine(27, 18, [int]$this.Fast.Angles, 256); $this.Imm(1, 4); $this.Put(2, 19, [int]$this.Room.Limit); $this.Keep(1, 2, 8)
        $this.Label('ask'); for ([int]$i = 0; $i -le 3; $i++) { $this.Mov(0, 17); $this.Near(1, [int]$this.Own.Queries + 3072 * $i); $this.Put(2, 19, [int]$this.Room.General); $this.Put(3, 18, [int]$this.Fast.Small + [int]$this.Small.AskGains); $this.Mov(4, 27); $this.Call('queries'); $this.Put(17, 17, 12288); $this.Mov(27, 27, 256) }
        for ([int]$head = 0; $head -le 5; $head++) { $this.Near(0, [int]$this.Own.Queries + 512 * $head); $this.Imm(1, 3072); $this.Put(2, 25, 32768 * $head); $this.Imm(3, 16384); $this.Imm(4, 4); $this.Imm(5, 1); $this.Imm(6, 0x00800080); $this.Imm(7, 0x80008000L); $this.Call('quads') }
        $this.Mov(25, 25, 128); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(1, 2, 8); $this.Mov(1, 1, -1); $this.Keep(1, 2, 8); $this.IfMoreThan(1, 0, 'ask')
        # no position seen yet
        $this.Mine(1, 18, [int]$this.Fast.States, 6912); $this.Imm(2, 96); $this.K.R3('vxor', 0, 0, 0); $this.K.Loop(0, 2, 'state'); for ([int]$q = 0; $q -le 8; $q++) { $this.K.Store('vstore', 0, 1, 0); $this.Mov(1, 1, 128) }; $this.K.Op('endloop0')
        $this.Put(1, 19, [int]$this.Room.State); $this.Imm(2, 96); $this.Imm(3, -1073741824); $this.Imm(4, 0); $this.K.Loop(0, 2, 'first'); $this.Keep(3, 1, 0); $this.Keep(4, 1, 4); $this.Mov(1, 1, 16); $this.K.Op('endloop0'); $this.Tell(); $this.Mov(1, 16, 1); $this.Keep(1, 22, 28)
        [string]$to = $this.Look(); $this.Least(2, 4); $this.IfMoreThan(2, 2, $to); $this.Or('leave')
        # the tiles that may be folded between two queries: up to the end of the next group, whose N has the other place
        $this.Mov(1, 26, 96); $this.Imm(2, 448); $this.K.R3('min', 1, 1, 2); $this.Put(2, 19, [int]$this.Room.Limit); $this.Keep(1, 2, 0)
        $this.Imm(17, 0)
        # a chunk of 128 positions after the other, a head after the other: the matrix unit makes the scores, the hands their shares, the unit the reads, the hands add them up. A head's reads are taken once the next one's shares are made
        $this.Label('chunk'); $this.Get(1, 23, [int]$this.Words.Chunk); $this.IfMore(1, 17, 'older'); $this.Left(1, 16, 17); $this.Put(25, 18, [int]$this.Fast.New); $this.Sum(25, 25, 1); $this.Goto('gaze')
        $this.Label('older'); $this.Get(27, 23, [int]$this.Words.Chunk); $this.K.R3('mpyi', 27, 27, 16); $this.Sum(27, 27, 17); [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Here); $this.IfMore(2, 27, $to); $this.OrHand('leave')
        $this.Imm(1, 1); $this.K.R3('and', 25, 27, 1); $this.Left(25, 25, 17); $this.Put(1, 18, [int]$this.Fast.Old); $this.Sum(25, 25, 1)
        $this.Label('gaze'); for ([int]$part = 0; $part -le 3; $part++) { $this.Put(0, 25, 32768 * ($part -shr 1) + 1024 * ($part -band 1)); $this.Imm(1, 16384); $this.Imm(2, 8); $this.Near(3, [int]$this.Own.Less + 128 * $part); $this.Call('less') }
        # a row sees the block's own positions up to its own
        $this.Imm(1, 0); $this.Get(2, 23, [int]$this.Words.Chunk); $this.IfMore(2, 17, 'all_seen'); $this.Get(1, 23, [int]$this.Words.Past); $this.Imm(2, 127); $this.K.R3('and', 1, 1, 2); $this.Left(2, 20, 4); $this.Sum(1, 1, 2); $this.Mov(1, 1, 1); $this.Label('all_seen'); $this.Put(2, 19, [int]$this.Room.Seen); $this.Keep(1, 2, 0)
        $this.Imm(27, 0); $this.Label('head'); $this.Call('soften_head'); $this.Put(1, 19, [int]$this.Room.Softened); $this.Get(1, 1, 0); $this.Get(2, 22, 24); $this.Mov(2, 2, 1); $this.IfMore(1, 2, 'mix_one'); $this.Goto('mixed_one'); $this.Label('mix_one'); $this.Call('mix_head'); $this.Label('mixed_one'); $this.Mov(27, 27, 1); $this.IfMoreThan(27, 5, 'looked'); $this.Goto('head')
        $this.Label('looked'); $this.Get(1, 23, [int]$this.Words.Chunk); $this.Mov(17, 17, 1); $this.IfMore(17, 1, 'attended'); $this.Goto('chunk')
        $this.Label('attended'); $this.Call('mix_head')
        # by the gate: 16 rows of six heads
        $this.Mine(25, 18, [int]$this.Fast.States, 6912); $this.Mine(27, 18, [int]$this.Fast.E, 24576); $this.Times(1, 16, 6144); $this.Sum(27, 27, 1); $this.Mine(17, 23, $this.Units, 4); $this.Put(2, 19, [int]$this.Room.Limit); $this.Imm(1, 16); $this.Keep(1, 2, 8); $this.Put(2, 19, [int]$this.Room.Gate); foreach ($pair in [int[][]]@([int[]]@(0, 6), [int[]]@(8, 1152), [int[]]@(12, 2048))) { $this.Imm(1, $pair[1]); $this.Keep(1, 2, $pair[0]) }
        $this.Mov(24, 24, 1024)
        $this.Label('gate'); $this.Put(2, 19, [int]$this.Room.Gate); $this.Get(1, 17, 0); $this.Number(3, 'AskUnit'); $this.K.R3('sfmpy', 1, 1, 3); $this.Keep(1, 2, 4); $this.Mov(0, 25, 128); $this.Mov(1, 24); $this.Mov(3, 27); $this.Call('gate_read')
        $this.Put(25, 25, 6912); $this.Put(24, 24, 12288); $this.Put(27, 27, 24576); $this.Mov(17, 17, 4); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(1, 2, 8); $this.Mov(1, 1, -1); $this.Keep(1, 2, 8); $this.IfMoreThan(1, 0, 'gate')
        $this.Call('digest_new'); $this.Imm(1, 1); $this.K.R3('and', 2, 16, 1); $this.Times(2, 2, 786432); $this.Mov(17, 2); $this.Mine(0, 18, [int]$this.Fast.N, 12288); $this.Sum(0, 0, 17); $this.Piece(1, 1536, 0); $this.Imm(0, 4); $this.Left(1, 16, 2); $this.Sum(0, 0, 1); $this.Call('digest_out'); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.Asked, 32); $this.Piece(96, 4, 2048); $this.Imm(0, 5); $this.Left(1, 16, 2); $this.Sum(0, 0, 1); $this.Call('digest_out')
        $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.States + 128, 6912); $this.Piece(96, 8, 1152); $this.Imm(0, 6); $this.Left(1, 16, 2); $this.Sum(0, 0, 1); $this.Call('digest_out'); $this.Call('digest_new'); $this.Times(17, 16, 6144); $this.Mine(0, 18, [int]$this.Fast.E, 24576); $this.Sum(0, 0, 17); $this.Piece(16, 48, 24576); $this.Imm(0, 7); $this.Left(1, 16, 2); $this.Sum(0, 0, 1); $this.Call('digest_out')
        $this.Mov(16, 16, 1); $this.Mov(26, 26, 96); $this.IfMoreThan(16, 3, 'joined'); $this.Goto('group')
        $this.Label('joined'); $this.Imm(1, 0); $this.Put(2, 19, [int]$this.Room.Limit); $this.Keep(1, 2, 0)
        # the chunk that goes back to the cache, a head a hand
        $this.Call('digest_new'); $this.Left(1, 20, 17); $this.Put(0, 18, [int]$this.Fast.New); $this.Sum(0, 0, 1); $this.Get(1, 23, [int]$this.Words.Past); $this.Imm(2, 64); $this.K.R3('and', 1, 1, 2); $this.Left(1, 1, 9); $this.Sum(0, 0, 1); $this.Mov(17, 0); $this.Piece(1, 256, 0); $this.Put(0, 17, 65536); $this.Piece(1, 256, 0); $this.Imm(0, 3); $this.Call('digest_out')
        # back to the model's width
        $this.Mine(0, 18, [int]$this.Fast.E, 24576); $this.Put(1, 18, [int]$this.Fast.Small + [int]$this.Small.E); $this.Mine(2, 18, [int]$this.Fast.Codes, 32); $this.Mine(3, 23, $this.Units + 256, 4); $this.Codes('codes_6144', 'E', 1536); $this.Stage(4); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.Codes, 32); $this.Piece(192, 4, 2048); $this.Imm(0, 20); $this.Call('digest_out')
        $this.FoldTo(608); $this.Mine(0, 18, [int]$this.Fast.E, 20480); $this.Put(1, 18, [int]$this.Fast.Small + [int]$this.Small.Joined); $this.Imm(2, 160); $this.Imm(3, 16); $this.Call('align'); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.E, 20480); $this.Piece(1, 2560, 0); $this.Imm(0, 21); $this.Call('digest_out')
        $this.Mine(0, 23, $this.Units + 256, 4); $this.Number(1, 'JoinedUnit'); $this.Call('add_rows'); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.X, 20480); $this.Piece(1, 2560, 0); $this.Imm(0, 22); $this.Call('digest_out')
        }
        $this.Mine(0, 18, [int]$this.Fast.X, 20480); $this.Put(1, 18, [int]$this.Fast.Small + [int]$this.Small.N2); $this.Mine(2, 18, [int]$this.Fast.Codes, 32); $this.Mine(3, 23, $this.Units + 512, 4); $this.Codes('codes_5120', 'N2', 1280); $this.Stage(5); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.Codes, 32); $this.Piece(160, 4, 2048); $this.Imm(0, 23); $this.Call('digest_out')
        if (!$this.Half) {
            # the feed forward, 17 times 1,024 of its 17,408 columns. r16 which, r26 the end of the jobs it needs next. down's tiles of a piece come after the next piece's gate and up
            $this.Imm(16, 0); $this.Imm(26, $this.Ahead + 64)
            $this.Label('piece'); $this.Mov(0, 26); $this.Call('fold_to')
            $this.Put(2, 19, [int]$this.Room.Limit); $this.Mov(1, 26); $this.IfIs(16, 0, 'no_down'); $this.Mov(1, 26, 32); $this.Label('no_down'); $this.Keep(1, 2, 0)
            $this.Mine(24, 18, [int]$this.Fast.N, 4096); $this.Mine(25, 18, [int]$this.Fast.N + 786432, 4096); $this.Mine(17, 23, $this.Units + 512, 4); $this.Imm(27, 0); $this.Put(2, 19, [int]$this.Room.Silu); $this.Imm(1, 8); $this.Keep(1, 2, 0)
            $this.Label('silu'); $this.Put(2, 19, [int]$this.Room.Silu); $this.Get(4, 17, 0); $this.Number(5, 'GateUnit'); $this.K.R3('sfmpy', 5, 5, 4); $this.Keep(5, 2, 4); $this.K.R3('sfmpy', 4, 4, 4); $this.Number(5, 'InnerUnit'); $this.K.R3('sfmpy', 4, 4, 5); $this.Mine(5, 23, $this.Units + 1792, 4); $this.Left(1, 27, 2); $this.Sum(5, 5, 1); $this.Keep(4, 5, 0)
            $this.Mov(0, 24); $this.Put(1, 24, 262144); $this.Mov(3, 25); $this.Call('silu_times'); $this.Put(24, 24, 4096); $this.Put(25, 25, 4096); $this.Mov(17, 17, 4); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(0, 2, 0); $this.Call('fold_some'); $this.Mov(27, 27, 1); $this.IfMoreThan(27, 15, 'silued'); $this.Goto('silu'); $this.Label('silued')
            $this.Mine(0, 18, [int]$this.Fast.N + 786432, 4096); $this.Left(1, 16, 11); $this.Put(2, 18, [int]$this.Fast.Small + [int]$this.Small.Inner); $this.Sum(1, 1, 2); $this.Imm(2, 1); $this.K.R3('and', 2, 16, 2); $this.Left(24, 2, 16); $this.Mine(2, 18, [int]$this.Fast.InnerCodes, 32); $this.Sum(2, 2, 24); $this.Imm(3, 1); $this.K.R3('and', 3, 16, 3); $this.Left(17, 3, 8); $this.Mine(3, 23, $this.Units + 768, 4); $this.Sum(3, 3, 17); $this.Codes('codes_1024', 'Inner', 1792)
            # what 1 in down's sums of this piece is worth in x, row by row
            $this.Imm(1, 1); $this.K.R3('and', 17, 16, 1); $this.Left(1, 17, 8); $this.Mine(0, 23, $this.Units + 768, 4); $this.Sum(0, 0, 1); $this.Number(1, 'DownUnit'); $this.Left(3, 17, 12); $this.Near(2, [int]$this.Own.Into); $this.Sum(2, 2, 3); $this.Call('into_scales'); $this.Left(1, 17, 2); $this.Put(2, 19, [int]$this.Room.Shift); $this.Sum(2, 2, 1); $this.Keep(0, 2, 0)
            $this.Tell(); $this.Mov(1, 16, 6); $this.Keep(1, 22, 4)
            $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.N, 4096); $this.Piece(1, 512, 0); $this.Mine(0, 18, [int]$this.Fast.N + 262144, 4096); $this.Piece(1, 512, 0); $this.Imm(0, 24); $this.Times(1, 16, 3); $this.Sum(0, 0, 1); $this.Call('digest_out'); $this.Call('digest_new'); $this.Imm(2, 1); $this.K.R3('and', 2, 16, 2); $this.Left(17, 2, 16); $this.Mine(0, 18, [int]$this.Fast.InnerCodes, 32); $this.Sum(0, 0, 17); $this.Piece(32, 4, 2048); $this.Imm(0, 25); $this.Times(1, 16, 3); $this.Sum(0, 0, 1); $this.Call('digest_out')
            $this.IfIs(16, 0, 'next_piece')
            $this.Label('rest'); $this.Mov(26, 26, 32); $this.Mov(0, 26); $this.Call('fold_to'); $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.X, 20480); $this.Piece(1, 2560, 0); $this.Imm(0, 23); $this.Times(1, 16, 3); $this.Sum(0, 0, 1); $this.Call('digest_out')
            $this.Label('next_piece'); $this.Mov(16, 16, 1); $this.IfMoreThan(16, 17, 'fed'); $this.IfMoreThan(16, 16, 'rest'); $this.Mov(26, 26, 64); $this.Goto('piece'); $this.Label('fed')
            $this.Call('digest_new'); $this.Mine(0, 18, [int]$this.Fast.X, 20480); $this.Piece(1, 2560, 0); $this.Imm(0, 75); $this.Call('digest_out')
        }
        $this.Mine(0, 18, [int]$this.Fast.X, 20480); $this.Mine(3, 23, 4096 + $this.DigestBytes, 20480); $this.Imm(2, 2560); $this.K.Loop(0, 2, 'out'); $this.K.Load('vload', 0, 0, 0); $this.K.Store('vstore', 0, 3, 0); $this.Mov(0, 0, 128); $this.Mov(3, 3, 128); $this.K.Op('endloop0')
        $this.Label('leave'); $this.Put(1, 19, [int]$this.Room.Limit); $this.Get(29, 1, 4); $this.Lock($false); $this.Tell(); $this.Imm(1, 1); $this.Keep(1, 22, 12)
        if ($this.Emulate) { $this.Imm(0, 0); $this.Imm(6, 93); $this.System(1) } else { $this.Imm(0, 0); $this.Import('qurt_thread_exit') }
    }
    hidden [void] Unit() {
        # The matrix unit's thread: the passes one after another, a job at a time. r16 jobs done, r17 its pass, r19 batches that are here, r20 jobs left in the pass, r22 jobs that all hands have folded, as last seen.
        # What a job waits for is looked at only when it isn't known already, and only such waits are timed.
        [string]$also = $this.Feed ? 'pump' : 'attend'
        $this.Open('matrix', 'Group'); $this.K.Enter(); $this.Imm(16, 0); $this.Put(17, 21, [AttentionCall]::Tiles); $this.Imm(19, 0); $this.Put(1, 18, [int]$this.Fast.Planes + 4096); $this.Keep(1, 23, [int]$this.Words.Ends)
            $this.Label('pass'); $this.Get(20, 17, 0); $this.Call('pump'); $this.Get(3, 17, 28); $this.K.I('lsr-i', 3, 3, 16); $this.Imm(14, 255); $this.K.R3('and', 3, 3, 14); $this.Least(2, 4); $this.Mov(2, 2, 1); $this.IfMore(2, 3, 'staged')
            $this.Since(); $this.Call('settle'); [string]$to = $this.Look(); $this.Least(2, 4); $this.Mov(2, 2, 1); $this.Get(3, 17, 28); $this.K.I('lsr-i', 3, 3, 16); $this.Imm(14, 255); $this.K.R3('and', 3, 3, 14); $this.IfMore(2, 3, $to); $this.Else(); $this.Call($also); $this.Or('stopped'); $this.Spent([int]$this.Words.Ticks + 12); $this.Label('staged')
            $this.Label('job'); $this.Call($also)
            $this.Mov(2, 22, [AttentionCall]::Places); $this.IfMore(2, 16, 'room'); $this.Since(); $this.Call('settle'); [string]$to = $this.Look(); $this.Least(22, 0); $this.Mov(2, 22, [AttentionCall]::Places); $this.IfMore(2, 16, $to); $this.Else(); $this.Call($also); $this.Or('stopped'); $this.Spent([int]$this.Words.Ticks + 8); $this.Label('room')
            # the newest batch first: copies end in the order of asking, so one look can answer for all that are on their way
            $this.K.I('lsr-i', 2, 16, 1); $this.IfMore(19, 2, 'weighty')
            $this.Since(); $this.Call('settle'); [string]$to = $this.Look(); $this.Mov(9, 24, -1); $this.Imm(3, [int]$this.Chain.Tiles - 1); $this.K.R3('and', 3, 9, 3); $this.Left(3, 3, 6); $this.Put(1, 23, [int]$this.Words.Descriptors); $this.Sum(1, 1, 3); $this.Done(2, 1); $this.IfMoreThan(2, 0, 'newest'); $this.K.I('lsr-i', 9, 16, 1); $this.Imm(3, [int]$this.Chain.Tiles - 1); $this.K.R3('and', 3, 9, 3); $this.Left(3, 3, 6); $this.Put(1, 23, [int]$this.Words.Descriptors); $this.Sum(1, 1, 3); $this.Done(2, 1); $this.IfMoreThan(2, 0, 'newest'); $this.Goto('none_yet'); $this.Label('newest'); $this.Mov(19, 9, 1); $this.K.I('lsr-i', 2, 16, 1); $this.IfMore(19, 2, $to); $this.Label('none_yet'); $this.Else(); $this.Call($also); $this.Or('stopped'); $this.Spent([int]$this.Words.Ticks + 4); $this.Label('weighty')
            $this.Since(); $this.Get(0, 17, 28); $this.Get(1, 17, 8); $this.K.I('lsr-i', 1, 1, 1); $this.Imm(3, 1); $this.K.R3('and', 3, 16, 3); $this.K.R3('mpyi', 1, 1, 3); $this.K.I('lsr-i', 2, 16, 1); $this.Imm(3, [AttentionCall]::Ring - 1); $this.K.R3('and', 2, 2, 3); $this.Times(12, 2, [AttentionCall]::RingBytes); $this.Sum(12, 12, 1); $this.Sum(12, 12, 18)
            $this.Imm(3, [AttentionCall]::Places - 1); $this.K.R3('and', 9, 16, 3); $this.Times(9, 9, [AttentionCall]::PlaneBytes); $this.Put(1, 18, [int]$this.Fast.Planes); $this.Sum(9, 9, 1)
            $this.K.I('lsr-i', 1, 0, 8); $this.Imm(3, 255); $this.K.R3('and', 1, 1, 3); $this.K.R3('and', 0, 0, 3)            # tiles of the job, sets of a tile
            $this.Get(4, 17, 16); $this.Sum(4, 4, 18); $this.Tiles(4, [int]$this.Fast.Small + [int]$this.Small.Columns)
            $this.Keep(9, 23, [int]$this.Words.Ends); $this.Mov(16, 16, 1); $this.Spent([int]$this.Words.Ticks + 16)
            $this.Mov(20, 20, -1); $this.IfMoreThan(20, 0, 'job'); $this.Mov(17, 17, 32)
            # all four groups of queries have their tiles, so every hand is past the keys and values: they go back to the cache
            if (!$this.Feed) { $this.IfIs(16, 448, 'back'); $this.Goto('no_back'); $this.Label('back'); $this.Call('give_back'); $this.Label('no_back') }
            $this.IfMoreThan(16, $this.Jobs - 1, 'last'); $this.Goto('pass'); $this.Label('last'); $this.Since(); $this.Call('settle'); $this.Label('stopped'); $this.K.Leave(); $this.Close()
        $this.AddSettlePart()
        if (!$this.Feed) { $this.Open('give_back', 'Plain'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 })
            for ([int]$head = 0; $head -le 3; $head++) { foreach ($part in [int[]]@(0, 1)) { $this.Get(2, 23, [int]$this.Words.Past); $this.Imm(3, 64); $this.K.R3('and', 2, 2, 3); $this.Left(2, 2, 9); $this.Put(10, 18, [int]$this.Fast.New + 131072 * $head + 65536 * $part); $this.Sum(10, 10, 2); $this.Keep(10, 23, 416); $this.KeptAt(11, $head); $this.Put(11, 11, 65536 * $part); $this.Get(2, 23, [int]$this.Words.Past); $this.Imm(3, 64); $this.K.R3('and', 2, 2, 3); $this.Left(2, 2, 9); $this.Sum(11, 11, 2); $this.Get(10, 23, 416); $this.Send([int]$this.Chain.Kept + 2 * $head + $part, 32768) } }
            $this.K.Op('dealloc-return'); $this.Close() }
    }
    hidden [void] Heads() {
        if (!$this.Feed) {
            # Between tiles, and whenever the first thread would wait: one head's shares by values, or one head's queries by keys, for a chunk of 128 positions, if what it takes is there. Words from Score on: group, chunk and head of the next scores, how many there are, and the chunks of the two places.
            $this.Open('attend', 'Group'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); $this.Label('attend_more'); $this.Call('pump')
                $this.Get(2, 23, [int]$this.Words.Read); $this.Get(3, 23, [int]$this.Words.Scored); $this.IfMore(3, 2, 'read_due'); $this.Goto('no_read'); $this.Label('read_due'); $this.Least(4, 20); $this.IfMore(4, 2, 'read_now'); $this.Goto('no_read')
                $this.Label('read_now'); $this.Since(); $this.Call('settle'); $this.Get(2, 23, [int]$this.Words.Read); $this.Imm(3, 1); $this.K.R3('and', 2, 2, 3); $this.Left(3, 2, 2); $this.Sum(3, 3, 23); $this.Get(3, 3, [int]$this.Words.Score + 16); $this.Keep(3, 29, 4); $this.Times(2, 2, [AttentionCall]::PairBytes); $this.Put(2, 2, [int]$this.Fast.Pairs); $this.Sum(2, 2, 18); $this.Keep(2, 29, 0)
                for ([int]$set = 0; $set -le 3; $set++) { $this.Get(2, 29, 0); $this.Put(0, 2, 196608); $this.Get(1, 29, 4); $this.Put(1, 1, 65536 + 4096 * $set); $this.Put(2, 2, 65536 + 32768 * $set); $this.Put(3, 18, [int]$this.Fast.Small + [int]$this.Small.Columns); $this.Call('unit_read') }
                $this.Get(2, 29, 0); $this.Put(2, 2, 65536 + 3 * 32768 + 28672); $this.Get(3, 2, 0); $this.Get(3, 2, 2048); $this.Tell(); $this.Get(2, 23, [int]$this.Words.Read); $this.Mov(2, 2, 1); $this.Keep(2, 23, [int]$this.Words.Read); $this.Spent([int]$this.Words.Ticks + 24); $this.Goto('attend_more')
                $this.Label('no_read'); $this.Get(3, 23, [int]$this.Words.Scored); $this.Get(4, 23, [int]$this.Words.Score + 12); $this.IfMore(4, 3, 'score_due'); $this.Goto('attend_done'); $this.Label('score_due'); $this.Least(4, 24); $this.Mov(4, 4, 2); $this.IfMore(4, 3, 'score_room'); $this.Goto('attend_done')
                $this.Label('score_room'); $this.Get(5, 23, [int]$this.Words.Score); $this.Least(4, 28); $this.IfMore(4, 5, 'score_asked'); $this.Goto('attend_done')
                $this.Label('score_asked'); $this.Get(5, 23, [int]$this.Words.Score); $this.Get(6, 23, [int]$this.Words.Score + 4); $this.Get(7, 23, [int]$this.Words.Chunk); $this.IfMore(7, 6, 'score_old'); $this.Left(5, 5, 17); $this.Put(4, 18, [int]$this.Fast.New); $this.Sum(5, 5, 4); $this.Goto('score_now')
                $this.Label('score_old'); $this.K.R3('mpyi', 7, 7, 5); $this.Sum(7, 7, 6); $this.Get(4, 23, [int]$this.Words.Here); $this.IfMore(4, 7, 'score_here'); $this.Goto('attend_done'); $this.Label('score_here'); $this.Imm(4, 1); $this.K.R3('and', 7, 7, 4); $this.Left(7, 7, 17); $this.Put(5, 18, [int]$this.Fast.Old); $this.Sum(5, 5, 7)
                $this.Label('score_now'); $this.Keep(5, 29, 4); $this.Since(); $this.Call('settle'); $this.Get(2, 23, [int]$this.Words.Scored); $this.Imm(3, 1); $this.K.R3('and', 2, 2, 3); $this.Left(3, 2, 2); $this.Sum(3, 3, 23); $this.Get(5, 29, 4); $this.Keep(5, 3, [int]$this.Words.Score + 16); $this.Times(2, 2, [AttentionCall]::PairBytes); $this.Put(2, 2, [int]$this.Fast.Pairs); $this.Sum(2, 2, 18); $this.Keep(2, 29, 0)
                foreach ($set in [int[]]@(0, 1)) { $this.Get(0, 23, [int]$this.Words.Score + 8); $this.Left(0, 0, 15); $this.Put(1, 18, [int]$this.Fast.Asked); $this.Sum(0, 0, 1); $this.Get(1, 29, 4); $this.Put(1, 1, 32768 * $set); $this.Get(2, 29, 0); $this.Put(2, 2, 32768 * $set); $this.Put(3, 18, [int]$this.Fast.Small + [int]$this.Small.Columns); $this.Call('unit_score') }
                $this.Get(2, 29, 0); $this.Put(2, 2, 32768 + 28672); $this.Get(3, 2, 0); $this.Get(3, 2, 2048); $this.Tell(); $this.Get(2, 23, [int]$this.Words.Scored); $this.Mov(2, 2, 1); $this.Keep(2, 23, [int]$this.Words.Scored); $this.Spent([int]$this.Words.Ticks + 24)
                $this.Get(2, 23, [int]$this.Words.Score + 8); $this.Mov(2, 2, 1); $this.IfMoreThan(2, 5, 'score_chunk'); $this.Keep(2, 23, [int]$this.Words.Score + 8); $this.Goto('attend_more')
                $this.Label('score_chunk'); $this.Imm(2, 0); $this.Keep(2, 23, [int]$this.Words.Score + 8); $this.Get(3, 23, [int]$this.Words.Score + 4); $this.Mov(3, 3, 1); $this.Get(4, 23, [int]$this.Words.Chunk); $this.IfMore(3, 4, 'score_group'); $this.Keep(3, 23, [int]$this.Words.Score + 4); $this.Goto('attend_more')
                $this.Label('score_group'); $this.Keep(2, 23, [int]$this.Words.Score + 4); $this.Get(3, 23, [int]$this.Words.Score); $this.Mov(3, 3, 1); $this.Keep(3, 23, [int]$this.Words.Score); $this.Goto('attend_more')
                $this.Label('attend_done'); $this.K.Op('dealloc-return'); $this.Close()
            $this.Open('soften_head', 'Group'); $this.K.Enter(); $this.Put(1, 19, [int]$this.Room.Softened); $this.Get(16, 1, 0); $this.Mov(24, 27); [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Scored); $this.IfMore(2, 16, $to); $this.OrHand('leave')
                $this.Place(0, 16, 0); $this.Near(1, [int]$this.Own.Scores); $this.Imm(2, 512); $this.Near(3, [int]$this.Own.Less); $this.Imm(4, 4); $this.Imm(5, 4); $this.Imm(6, 128); $this.Call('join')
                $this.Near(25, [int]$this.Own.Scores); $this.Near(26, [int]$this.Own.Shares); $this.Left(27, 24, 4); $this.Sum(27, 27, 19); $this.Put(27, 27, [int]$this.Room.State); $this.Put(2, 19, [int]$this.Room.Seen); $this.Get(17, 2, 0); $this.Imm(24, 16); $this.Put(2, 19, [int]$this.Room.General); $this.Imm(1, 23637); $this.Keep(1, 2, 4)
                $this.Label('soften_row'); $this.Mov(0, 25); $this.Mov(1, 26); $this.Mov(3, 27); $this.Put(2, 19, [int]$this.Room.General); $this.Imm(4, 128); $this.IfMoreThan(17, 0, 'some_seen'); $this.Goto('see'); $this.Label('some_seen'); $this.Mov(4, 17); $this.Mov(17, 17, 1); $this.Label('see'); $this.Keep(4, 2, 0); $this.Call('soften')
                $this.Put(25, 25, 512); $this.Put(26, 26, 256); $this.Mov(27, 27, 96); $this.Mov(24, 24, -1); $this.IfMoreThan(24, 0, 'soften_row')
                $this.Near(0, [int]$this.Own.Shares); $this.Imm(1, 256); $this.Place(2, 16, 196608); $this.Imm(3, 8192); $this.Imm(4, 2); $this.Imm(5, 4); $this.Imm(6, 0); $this.Imm(7, 0); $this.Call('quads')
                $this.Tell(); $this.Mov(16, 16, 1); $this.Put(1, 19, [int]$this.Room.Softened); $this.Keep(16, 1, 0); $this.Keep(16, 22, 20); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(0, 2, 0); $this.Call('fold_some'); $this.K.Leave(); $this.Close()
            $this.Open('mix_head', 'Group'); $this.K.Enter(); $this.Get(16, 22, 24); [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Read); $this.IfMore(2, 16, $to); $this.OrHand('leave')
                $this.Place(0, 16, 65536); $this.Near(1, [int]$this.Own.Reads); $this.Imm(2, 1024); $this.Put(3, 19, [int]$this.Room.Minus); $this.Imm(4, 8); $this.Imm(5, 4); $this.Imm(6, 0); $this.Call('join')
                $this.Near(25, [int]$this.Own.Reads); $this.Put(1, 19, [int]$this.Room.Softened); $this.Get(24, 1, 4); $this.Times(26, 24, 1152); $this.Mine(1, 18, [int]$this.Fast.States + 128, 6912); $this.Sum(26, 26, 1); $this.Left(27, 24, 4); $this.Sum(27, 27, 19); $this.Put(27, 27, [int]$this.Room.State); $this.Imm(17, 16)
                $this.Label('mix_row'); $this.Mov(0, 25); $this.Mov(1, 26); $this.Mov(2, 27); $this.Call('mix'); $this.Put(25, 25, 1024); $this.Put(26, 26, 6912); $this.Mov(27, 27, 96); $this.Mov(17, 17, -1); $this.IfMoreThan(17, 0, 'mix_row')
                # the next head, and after the sixth the next chunk: an older one's place is free once all hands have gone through it
                $this.Mov(24, 24, 1); $this.IfMoreThan(24, 5, 'mix_chunk'); $this.Goto('mix_told'); $this.Label('mix_chunk'); $this.Imm(24, 0); $this.Put(1, 19, [int]$this.Room.Softened); $this.Get(2, 1, 8); $this.Get(3, 23, [int]$this.Words.Chunk); $this.IfMore(3, 2, 'mix_old'); $this.Imm(2, 0); $this.Keep(2, 1, 8); $this.Goto('mix_told')
                $this.Label('mix_old'); $this.Mov(2, 2, 1); $this.Keep(2, 1, 8); $this.Get(3, 22, 8); $this.Mov(3, 3, 1); $this.Tell(); $this.Keep(3, 22, 8)
                $this.Label('mix_told'); $this.Put(1, 19, [int]$this.Room.Softened); $this.Keep(24, 1, 4); $this.Tell(); $this.Mov(16, 16, 1); $this.Keep(16, 22, 24); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(0, 2, 0); $this.Call('fold_some'); $this.K.Leave(); $this.Close()
            $this.Kernel('quads', 'Group', [PairKernels]::Quads('quads')); $this.Kernel('columns32', 'Group', [PairKernels]::Columns32('columns32')); $this.Kernel('inputs4', 'Group', [PairKernels]::Inputs4('inputs4')); $this.Kernel('less', 'Group', [PairKernels]::Less('less')); $this.Kernel('join', 'Group', [PairKernels]::Join('join'))
        }
    }
    hidden [void] Queues() {
        # the first thread's queues: weights as far ahead as there are places, and the older positions as far ahead as the hands let it. Takes r22 and r24 to r27 as they stand, changes r22 and r24 to r26
        $this.Open('pump', 'Group'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 })
            $this.Label('weigh'); $this.Imm(5, $this.Jobs / 2); $this.IfMore(5, 24, 'more_weights'); $this.Goto('weighed')
            # a batch's place is free once the hands have folded the two jobs of the batch that was there; r22 is how far they all are, as last seen
            $this.Label('more_weights'); $this.Left(5, 24, 1); $this.Mov(4, 22, 2 * [AttentionCall]::Ring - 1); $this.IfMore(4, 5, 'ask_batch'); $this.Least(22, 0); $this.Mov(4, 22, 2 * [AttentionCall]::Ring - 1); $this.IfMore(4, 5, 'ask_batch'); $this.Goto('weighed')
            $this.Label('ask_batch'); $this.Get(10, 23, [int]$this.Words.AskAt); $this.Get(4, 23, [int]$this.Words.AskPass); $this.Get(3, 4, 4); $this.Sum(5, 10, 3); $this.Keep(5, 23, [int]$this.Words.AskAt); $this.Get(5, 23, [int]$this.Words.AskLeft); $this.Mov(5, 5, -1); $this.IfMoreThan(5, 0, 'same_pass'); $this.Mov(4, 4, 32); $this.Keep(4, 23, [int]$this.Words.AskPass); $this.Get(5, 4, 0); $this.K.I('lsr-i', 5, 5, 1); $this.Label('same_pass'); $this.Keep(5, 23, [int]$this.Words.AskLeft)
            $this.Imm(5, [AttentionCall]::Ring - 1); $this.K.R3('and', 5, 24, 5); $this.Times(11, 5, [AttentionCall]::RingBytes); $this.Sum(11, 11, 18); $this.Imm(5, [int]$this.Chain.Tiles - 1); $this.K.R3('and', 5, 24, 5); $this.Left(5, 5, 6); $this.Put(1, 23, [int]$this.Words.Descriptors); $this.Sum(1, 1, 5); $this.Call('send'); $this.Mov(24, 24, 1); $this.Goto('weigh')
            $this.Label('weighed'); $this.IfMore(25, 26, 'arriving'); $this.Goto('asking')
            $this.Label('arriving'); $this.Imm(5, [int]$this.Chain.Olds - 1); $this.K.R3('and', 5, 26, 5); $this.Left(5, 5, 6); $this.Put(1, 23, [int]$this.Words.Descriptors + 64 * [int]$this.Chain.Old); $this.Sum(1, 1, 5); $this.Done(2, 1); $this.IfMoreThan(2, 0, 'arrived'); $this.Goto('asking'); $this.Label('arrived'); $this.Mov(26, 26, 1); $this.Tell(); $this.Keep(26, 23, [int]$this.Words.Here)
            $this.Label('asking'); $this.IfMore(27, 25, 'chunks'); $this.Goto('pumped'); $this.Label('chunks'); $this.Least(4, 8); $this.Mov(4, 4, 2); $this.IfMore(4, 25, 'ask_chunk'); $this.Goto('pumped')
            $this.Label('ask_chunk'); $this.Get(10, 23, [int]$this.Words.OldAt); $this.Imm(5, 1); $this.K.R3('and', 5, 25, 5); $this.Left(11, 5, 17); $this.Put(4, 18, [int]$this.Fast.Old); $this.Sum(11, 11, 4); $this.Imm(3, 131072); $this.Imm(5, [int]$this.Chain.Olds - 1); $this.K.R3('and', 5, 25, 5); $this.Left(5, 5, 6); $this.Put(1, 23, [int]$this.Words.Descriptors + 64 * [int]$this.Chain.Old); $this.Sum(1, 1, 5); $this.Call('send'); $this.Mov(25, 25, 1)
            # the next one: of this kept head, or the next head's first
            $this.Get(10, 23, [int]$this.Words.OldAt); $this.Put(10, 10, 131072); $this.Get(2, 23, [int]$this.Words.OldLeft); $this.Mov(2, 2, -1); $this.IfMoreThan(2, 0, 'same_head'); $this.Get(2, 23, [int]$this.Words.Chunk); $this.Get(3, 23, [int]$this.Words.Chunks); $this.K.R3('sub', 3, 3, 2); $this.Left(3, 3, 17); $this.Sum(10, 10, 3); $this.Label('same_head'); $this.Keep(10, 23, [int]$this.Words.OldAt); $this.Keep(2, 23, [int]$this.Words.OldLeft)
            $this.Label('pumped'); $this.K.Op('dealloc-return'); $this.Close()
        # a hand's jobs: r0 how far
        $this.Open('fold_to', 'Group'); $this.K.Enter(); $this.Mov(17, 0); $this.Label('folding'); $this.Get(16, 22, 0); $this.IfMore(17, 16, 'fold_next'); $this.K.Leave(); $this.Label('fold_next'); [string]$to = $this.Look(); $this.Get(2, 23, [int]$this.Words.Multiplied); $this.IfMore(2, 16, $to); $this.Or('leave'); $this.Call('fold_one'); $this.Goto('folding'); $this.Close()
        $this.Open('fold_some', 'Group'); $this.K.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); $this.Keep(0, 29, 0)
            $this.Label('some'); $this.Get(0, 29, 0); $this.Get(1, 22, 0); $this.IfMore(0, 1, 'maybe'); $this.K.Op('dealloc-return'); $this.Label('maybe'); $this.Get(2, 23, [int]$this.Words.Multiplied); $this.IfMore(2, 1, 'ready'); $this.K.Op('dealloc-return'); $this.Label('ready'); $this.Call('fold_one'); $this.Goto('some'); $this.Close()
        # its next one: this hand's rows of the job's tiles, which pass it is of and how many outputs of it are done stand in the hand's room
        $this.Open('fold_one', 'Group'); $this.K.Enter(); $this.Get(16, 22, 0); $this.Put(24, 19, [int]$this.Room.Pass); $this.Get(17, 24, 0); $this.Get(25, 24, 8); $this.Get(26, 17, 28); $this.Imm(2, 255); $this.K.R3('and', 4, 26, 2); $this.K.I('lsr-i', 5, 26, 8); $this.K.R3('and', 5, 5, 2); $this.Mov(27, 5)
            $this.Imm(1, [AttentionCall]::Places - 1); $this.K.R3('and', 0, 16, 1); $this.Times(0, 0, [AttentionCall]::PlaneBytes); $this.Put(1, 18, [int]$this.Fast.Planes); $this.Sum(0, 0, 1); $this.Left(1, 20, 9); $this.Sum(0, 0, 1)
            $this.K.I('lsr-i', 1, 16, 1); $this.Imm(2, [AttentionCall]::Ring - 1); $this.K.R3('and', 1, 1, 2); $this.Times(1, 1, [AttentionCall]::RingBytes); $this.Sum(1, 1, 18); $this.Get(2, 17, 8); $this.Sum(1, 1, 2); $this.Imm(2, 1); $this.K.R3('and', 2, 16, 2); $this.Get(3, 17, 12); $this.K.R3('mpyi', 2, 2, 3); $this.Sum(1, 1, 2)
            $this.Get(6, 17, 24); $this.Get(3, 17, 20); $this.Sum(3, 3, 18); $this.Sum(3, 3, 25); $this.Left(2, 20, 4); $this.K.R3('mpyi', 2, 2, 6); $this.Sum(3, 3, 2); if ($this.Half) { $this.Call('fold') } else { $this.K.I('lsr-i', 7, 26, 24); $this.IfMoreThan(7, 0, 'into'); $this.Call('fold'); $this.Goto('folded')
            $this.Label('into'); $this.Left(8, 7, 2); $this.Put(2, 19, [int]$this.Room.Shift - 4); $this.Sum(8, 8, 2); $this.Get(8, 8, 0); $this.Left(7, 7, 12); $this.Near(2, [int]$this.Own.Into - 4096); $this.Sum(7, 7, 2); $this.Call('fold_into'); $this.Label('folded') }; $this.Tell(); $this.Mov(16, 16, 1); $this.Keep(16, 22, 0)
            $this.Left(27, 27, 7); $this.Sum(25, 25, 27); $this.Get(2, 24, 4); $this.Mov(2, 2, -1); $this.IfMoreThan(2, 0, 'same'); $this.Mov(17, 17, 32); $this.Keep(17, 24, 0); $this.Get(2, 17, 0); $this.Imm(25, 0); $this.Label('same'); $this.Keep(2, 24, 4); $this.Keep(25, 24, 8); $this.K.Leave(); $this.Close()
    }
    hidden [void] RowParts() {
        # 16 rows to the matrix unit's codes. r0 the first of them, int32   r1 gains   r2 where its rows stand in the first tile   r3 steps   r4 what 1 is worth in each row   r5 the gains' top
        foreach ($one in [int[][]]@([int[]]@(5120, 1), [int[]]@(6144, 0), [int[]]@(1024, 0))) {
            [int]$width = $one[0]; [int]$normed = $one[1]; if ($this.Half -and $width -eq 1024) { continue }
            $this.Open("codes_$width", 'Plain'); $this.K.Enter(); $this.Mov(24, 0); $this.Mov(25, 1); $this.Mov(26, 2); $this.Mov(27, 3); $this.Mov(17, 4); $this.Put(2, 19, [int]$this.Room.Times); $this.Imm(1, $width / 64); $this.Keep(1, 2, 0); $this.K.Float(1, 1e-6); $this.Keep(1, 2, 8); $this.K.Float(1, 1.0 / $width); $this.Keep(1, 2, 12); $this.Keep(5, 2, 16); $this.Imm(1, $normed); $this.Keep(1, 2, 20)
                $this.Put(3, 19, [int]$this.Room.Record); $this.Imm(1, $width / 128); $this.Keep(1, 3, 0); $this.Mov(1, 2, 24); $this.Keep(1, 3, 4); $this.Imm(16, 0)
                $this.Label("row$width"); $this.Get(1, 17, 0); $this.Put(2, 19, [int]$this.Room.Times); $this.Keep(1, 2, 4); $this.Put(5, 19, [int]$this.Room.Record); $this.Keep(27, 5, 8); $this.Mov(0, 24); $this.Mov(1, 25); $this.Near(3, [int]$this.Own.Turned); $this.Imm(4, 3); $this.K.R3('and', 4, 16, 4); $this.Times(4, 4, $width); $this.Near(6, [int]$this.Own.Codes); $this.Sum(4, 4, 6); $this.Call('row_through')
                $this.Imm(1, 3); $this.K.R3('and', 1, 16, 1); $this.IfIs(1, 3, "tile$width"); $this.Goto("on$width"); $this.Label("tile$width"); $this.Near(0, [int]$this.Own.Codes); $this.Mov(1, 26); $this.Imm(2, $width / 128); $this.Imm(3, $width); $this.Call('tile_codes'); $this.Mov(26, 26, 128)
                $this.Label("on$width"); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(0, 2, 0); $this.Call('fold_some'); $this.Put(24, 24, 4 * $width); $this.Mov(17, 17, 4); $this.Mov(27, 27, 4); $this.Mov(16, 16, 1); $this.IfMoreThan(16, 15, "coded$width"); $this.Goto("row$width"); $this.Label("coded$width"); $this.K.Leave(); $this.Close()
        }
        # x += N times what 1 in it is worth, this hand's 16 rows of 5,120; N stands in E. r0 the rows' steps, r1 what goes with them
        $this.Open('add_rows', 'Plain'); $this.K.Enter(); $this.Mov(16, 0); $this.Mov(17, 1); $this.Mine(24, 18, [int]$this.Fast.X, 20480); $this.Mine(25, 18, [int]$this.Fast.E, 20480); $this.Put(26, 19, [int]$this.Room.Add); $this.Imm(1, 80); $this.Keep(1, 26, 0); $this.Imm(27, 16)
            $this.Label('add_row'); $this.Get(1, 16, 0); $this.K.R3('sfmpy', 1, 1, 17); $this.Keep(1, 26, 4); $this.Mov(0, 24); $this.Mov(1, 25); $this.Mov(2, 26); $this.Call('add_one'); $this.Put(24, 24, 20480); $this.Put(25, 25, 20480); $this.Mov(16, 16, 4); $this.Put(2, 19, [int]$this.Room.Limit); $this.Get(0, 2, 0); $this.Mov(27, 27, -1); $this.IfMoreThan(27, 0, 'add_row'); $this.K.Leave(); $this.Close()
    }
    hidden [void] Kernels() {
        $this.AddDigestParts(); if ($this.Emulate) { $this.AddStandParts() }
        $this.Kernel('queries', 'Group', [HeadKernels]::Queries('queries')); $this.Kernel('align', 'Group', [HeadKernels]::Align('align')); $this.Kernel('soften', 'Group', [HeadKernels]::Soften('soften')); $this.Kernel('mix', 'Group', [HeadKernels]::Mix('mix'))
        $this.Kernel('gate_read', 'Group', [HeadKernels]::GateRead('gate_read')); $this.Kernel('row_through', 'Group', [HeadKernels]::RowThrough('row_through')); $this.Kernel('tile_codes', 'Group', [HeadKernels]::TileCodes('tile_codes')); $this.Kernel('add_one', 'Group', [HeadKernels]::AddRow('add_one'))
        if (!$this.Half) { $this.Kernel('silu_times', 'Group', [GateKernels]::SiluTimes('silu_times')) }; $this.Kernel('fold', 'Plain', [FoldKernels]::FoldTiles('fold'))
        if (!$this.Half) { $this.Kernel('fold_into', 'Plain', [FoldKernels]::FoldInto('fold_into')); $this.Kernel('into_scales', 'Group', [FoldKernels]::IntoScales('into_scales')) }
        # last, because the stand-ins are long and the others' jumps are not
        if (!$this.Feed) { $this.AddPairParts([int]$this.Fast.Spare) }
    }
}
