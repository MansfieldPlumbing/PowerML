# A copy of ../bonsai-feed/Feed.Program.ps1 with one thing more, README.md: gate and up column first, in strips of columns of the weight tables, with running sums for all outputs of a piece. [FeedCall]::Use(0) is
# the original's order. The class keeps its name so that ../bonsai-feed/Feed.Layer.ps1 makes the weights' record in either order.
# The feed-forward half of any of Bonsai 2.5 27B's 64 layers in one call, for 64, 128 or 192 rows: the steps of its program, for the phone and, with -Emulate, for QEMU. README.md.
# Dot-source it where PSC's HexagonExecution faculty and its kernels (Rows, Folds, Heads of transfer/hexagon-kernels) are loaded.
#
# x1 comes in and x2 goes out, whole numbers of 2^-20. Every tile of weights is read once and multiplied by all the rows, 64 at a time. A hand's rows are 16 of each 64. Nothing waits in a buffer that can be used up at once,
# as in the Kokoro generator's fills: when a hand has the sums of 128 columns of gate and of up, it makes their product; down's sums go into x from the registers.
class FeedCall {
    static [int] $RingBytes = 90112; static [int] $JobBytes = 163840; static [int] $XBytes = 1310720; static [int] $CodeBytes = 327680; static [int] $PieceBytes = 65536; static [int] $Digests = 36
    static [int] $Arena = 0x41534E42; static [int] $SmallBytes = 53248; static [int] $Passes = 53248; static [int] $Stream = 57344; static [int] $Jobs = 1632; static [int] $Tiles = 3808
    # sets of 128 columns in a strip of gate and up; 0 for the original's tiles of all 40. A job is then 4 tiles, 128 columns of outputs of gate or of up, so a piece's strip is 16 jobs. A hand's sums of a piece: 128 KB for each 64 rows and not 16.
    static [int] $Strip = 0; static [int] $SumBytes = 16384
    static [void] Use([int]$inStrips) {
        if ($inStrips -ne 0 -and $inStrips -ne 8) { throw 'A strip is 8 sets, 1,024 columns: the matrix unit''s first pass takes 8 sets and a job''s planes hold 40.' }
        [FeedCall]::Strip = $inStrips; [FeedCall]::SumBytes = $inStrips ? 131072 : 16384; [int]$up = $inStrips ? 16 * (40 / $inStrips) : 64
        [FeedCall]::Jobs = 17 * ($up + 32); [FeedCall]::Tiles = 17 * (($inStrips ? 4 * $up : 64) + 160)
    }
    # the small tables' parts
    static [hashtable] Small() { return @{ Numbers = 0; Silu = 1024; Columns = 4096; Gains = 8192; Inner = 18432 } }
    static [string[]] $Numbers = @('Gains', 'Inner', 'GateUnit', 'InnerUnit', 'DownUnit')
    # Fast memory. $groups of 64 rows, $places for a job's planes and $ring for a batch of weights, both powers of two. What the matrix unit touches comes first.
    static [hashtable] Map([int] $groups, [int] $places, [int] $ring) {
        [hashtable] $m = @{ Ring = 0 }; [int] $at = $ring * [FeedCall]::RingBytes
        $m.Planes = $at; $at += $places * $groups * [FeedCall]::JobBytes; $m.Codes = $at; $at += $groups * [FeedCall]::CodeBytes; $m.Inner = $at; $at += 2 * $groups * [FeedCall]::PieceBytes
        $m.Small = $at; $at += [FeedCall]::SmallBytes; $m.Product = $at; $at += $groups * 262144; $m.X = $at; $at += $groups * [FeedCall]::XBytes
        # a hand's own: a row on its way to codes, then for each 64 rows 16 KB of gate's and up's sums and what down's sums are worth in each row, twice
        $m.Work = $at; $m.Sums = 40960; $m.Into = 40960 + [FeedCall]::SumBytes * $groups; $m.WorkBytes = ($m.Into + 8192 * $groups + 2047) -band -2048; $at += 4 * $m.WorkBytes; $m.End = $at
        return $m
    }
    # Which tiles in which order: matrix, first output, first set of 128 inputs, sets. 17 pieces of 1,024 of the 17,408 columns. Gate and up come by turns, four tiles each. A piece's part of down comes after the next piece's gate and up, so that the matrix unit has work while its codes are made.
    static [object[]] Order() {
        [Collections.Generic.List[object]] $made = [Collections.Generic.List[object]]::new()
        for ([int] $s = 0; $s -le 17; $s++) {
            if ($s -lt 17) {
                [int] $wide = [FeedCall]::Strip; if (!$wide) { $wide = 40 }
                for ([int] $from = 0; $from -lt 40; $from += $wide) { for ([int] $t = 0; $t -lt 64; $t++) { [string] $name = 'gate'; if ($t -band 4) { $name = 'up' }; $made.Add(@($name, (1024 * $s + 128 * ($t -shr 3) + 32 * ($t -band 3)), $from, $wide)) } }
            }
            if ($s) { for ([int] $t = 0; $t -lt 160; $t++) { $made.Add(@('down', (32 * $t), (8 * ($s - 1)), 8)) } }
        }
        return $made.ToArray()
    }
    # The same as passes, 32 bytes each: jobs, a batch's bytes, its weights' bytes, a job's bytes of steps and seeds, and in 8 bits each sets a tile, tiles a job, the stage that every hand must have reached, and 0 for gate and up, 1 or 2 for down: which place the piece's codes have.
    # A job is a tile, or five of down's small ones; a batch is two jobs: all their 2-bit weights, then each tile's steps and seed.
    static [int[]] Table() {
        [Collections.Generic.List[int]] $made = [Collections.Generic.List[int]]::new()
        for ([int] $s = 0; $s -le 17; $s++) {
            if ($s -lt 17) {
                [int] $wide = [FeedCall]::Strip
                if ($wide) { $made.AddRange([int[]]@((16 * (40 / $wide)), (2 * 4 * (1088 * $wide + 128)), (2 * 4 * 1024 * $wide), (4 * (64 * $wide + 128)), ($wide + 4 * 256 + 65536), 0, 0, 0)) }
                else { $made.AddRange([int[]]@(64, 87296, 81920, 2688, (40 + 256 + 65536), 0, 0, 0)) }
            }
            if ($s) { $made.AddRange([int[]]@(32, 88320, 81920, 3200, (8 + 5 * 256 + 65536 * ($s + 1) + 16777216 * (1 + (($s - 1) -band 1))), 0, 0, 0)) }
        }
        return $made.ToArray()
    }
}
function Get-FeedStream { $end = [FeedCall]::Stream; foreach ($one in [FeedCall]::Order()) { $end += 1088 * $one[3] + 128 }; ($end + 4095) -band -4096 }
# how far into the output stack $n reaches, 1 to 4 the hands', 5 and 6 for -Emulate; and all of it, with a room for each hand and what 1 is worth in each row
function Get-FeedStacks([int]$Groups, [int]$n) { 4096 + 512 * [FeedCall]::Digests + $Groups * [FeedCall]::XBytes + 8192 * $n }
function Get-FeedOutput([int]$Groups) { (Get-FeedStacks $Groups 7) + 24576 + 16 * 4352 }

function New-FeedSteps([switch]$Emulate, [ValidateRange(1, 4)][int]$Groups = 1, [ValidateSet(1, 2, 4, 8)][int]$Places = 4, [ValidateSet(2, 4, 8)][int]$Ring = 8, [switch]$Stall, [switch]$Late, [long]$VtcmBytes = 8388608) {
    $f = [FeedCall]::Map($Groups, $Places, $Ring); $s = [FeedCall]::Small(); if ($f.End -gt $VtcmBytes) { throw "$Groups times 64 rows, $Places places and $Ring batches take $($f.End) bytes of fast memory." }; $jobs = [FeedCall]::Jobs; $inStrips = [FeedCall]::Strip; $sumsApart = [FeedCall]::SumBytes; $up = $inStrips ? 16 * (40 / $inStrips) : 64
    $number = @{}; $at = 0; foreach ($name in [FeedCall]::Numbers) { $number[$name] = $s.Numbers + 4 * $at++ }; $rooms = Get-FeedStacks $Groups 7; $steps_ = $rooms + 16384; $scales_ = $steps_ + 8192; $standAt = Get-FeedStacks $Groups 6
    # the record (r23), 64 bytes apart for words of different threads: 0 and 8 ticks, 44 done, 176 who gave up, 180 the layer, 1,024 on the first thread's ticks
    $w_ = @{ Ticks = 1024; Quit = 176; Layer = 180; Started = 256; Tail = 260; Head = 264; Finish = 268; Wants = 392; AskAt = 424; AskPass = 428; AskLeft = 432; Left = 436; Ends = 440; Multiplied = 512; Given = 640; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Descriptors = 2048 }
    $d_ = @{ Tiles = 2 * $Ring; X = 2 * $Ring; Small = 2 * $Ring + $Groups }
    # a hand's room, 4,096 bytes of cached memory: what is read and written by scalars
    $h_ = @{ Times = 0; Record = 384; General = 640; Digest = 1920; Limit = 2048; Stack = 2052; Pass = 2056; PassLeft = 2060; Made = 2064; Look = 2068; Shift = 2080 }; $fast_ = @{ Turned = 0; Codes = 20480 }
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    . "$PSScriptRoot/../bonsai-attention/AttentionCall.Steps.ps1"

    # ======== the first thread. r18 fast memory, r20 input, r21 the layer's record, r23 record, r22 jobs that all hands have folded, as last seen, r24 next batch to send
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0)
    Imm 0 0; foreach ($o in @(44; 0..7 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Given; 0..3 | ForEach-Object { foreach ($o in 0, 4, 12) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    # behind x: whether digests are wanted, and the layer's number, which is looked up in the arena's head (../bonsai-weight-pack). What isn't there, or is made another way, isn't run: done says 3
    Put 1 20 ($Groups * [FeedCall]::XBytes); Get 3 1 4; Keep 3 23 $w_.Wants; Get 4 1 8; Keep 4 23 $w_.Layer; Put 21 21 4096; Get 5 21 0; IfIs 5 ([FeedCall]::Arena) 'arena'; Goto 'other'
    Label 'arena'; Get 6 21 12; Mov 7 21 128; Label 'seek'; IfMoreThan 6 0 'entry'; Goto 'other'; Label 'entry'; Get 5 7 0; $script:k.R3('eq', 0, 5, 4); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_found' }); Mov 7 7 32; Mov 6 6 -1; Goto 'seek'
    Label 'other'; Imm 0 3; Keep 0 23 44; $script:k.Leave()
    Label 'found'; Get 5 7 20; IfIs 5 ([FeedCall]::Stream) 'known'; Goto 'other'; Label 'known'; Get 5 7 8; Sum 21 21 5
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-FeedStacks $Groups 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    foreach ($g in 0..($Groups - 1)) { Send ($d_.X + $g) { Put 10 20 ($g * [FeedCall]::XBytes) } { Put 11 18 ($f.X + $g * [FeedCall]::XBytes) } ([FeedCall]::XBytes) }
    Send $d_.Small { Mov 10 21 } { Put 11 18 $f.Small } ([FeedCall]::SmallBytes)
    Imm 24 0; Imm 22 0; Put 1 21 ([FeedCall]::Stream); Keep 1 23 $w_.AskAt; Put 1 21 ([FeedCall]::Passes); Keep 1 23 $w_.AskPass; Get 2 1 0; $script:k.I('lsr-i', 2, 2, 1); Keep 2 23 $w_.AskLeft; Call 'pump'; Lock $false
    foreach ($w in 0..3) {
        Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; Imm 1 $w; Keep 1 7 12
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-FeedStacks $Groups ($w + 1)); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto 'hand'; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-FeedStacks $Groups ($w + 1)) - 8192); Keep 5 1 28; Tell
            Put 0 23 ($w_.Threads + 4 * $w); Mov 3 7; Far 2 'hand'; Import 'qurt_thread_create'
        }
    }
    Since; Wait { param($to) Put 1 23 ($w_.Descriptors + 64 * $d_.Small); Done 2 1; IfMoreThan 2 0 $to } 'over' { Call 'pump' }; Spent ($w_.Ticks + 0); Tell; Imm 1 1; Keep 1 23 $w_.Given
    Call 'matrix'; Since; Label 'over'
    if ($Emulate) { foreach ($w in 0..3) { Label "stay$w"; Breathe; Get 2 23 ($w_.Hands + 128 * $w + 12); IfMoreThan 2 0 "went$w"; Goto "stay$w"; Label "went$w" }; Imm 2 1; Keep 2 23 $w_.Finish; Label 'engine_wait'; Breathe; Get 2 23 $w_.Finish; IfMoreThan 2 1 'engine_gone'; Goto 'engine_wait'; Label 'engine_gone' }
    else { foreach ($w in 0..3) { Get 0 23 ($w_.Threads + 4 * $w); Put 1 23 788; Import 'qurt_thread_join' }; $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }
    if (!$Stall) { Spent ($w_.Ticks + 20) }; Lock $true
    $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8); Get 1 23 $w_.Quit; Imm 0 1; Imm 14 0; $script:k.R3('eq', 0, 1, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); Imm 0 2; Keep 0 23 44; $script:k.Leave(); Label 'fine'; Imm 0 1; Keep 0 23 44; $script:k.Leave()

    # ======== a hand. r16 the piece, r17 the tile in it, r24 to r27 its loops, r18 fast memory, r19 its room, r20 which one it is, r21 given, r22 its words: 0 jobs folded, 4 stage, 12 gone; r23 record
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12
    Left 1 20 12; Put 19 23 $rooms; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Imm 2 0; Keep 2 1 0
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    function Stage([int]$n) { Tell; Imm 1 $n; Keep 1 22 4 }
    # r{d} = an address plus this hand's first row; a place in its part of fast memory; what 1 is worth in its rows of group $g: $which 0 of x's codes, 1 and 2 of a piece's, 3 of the product, 4 of x, as floats. r14 and r15 are lost
    function Mine([int]$d, [int]$base, [long]$offset, [int]$row) { Put $d $base $offset; Times 14 20 (16 * $row); Sum $d $d 14 }
    function Near([int]$d, [long]$offset) { Put $d 18 ($f.Work + $offset); Times 14 20 $f.WorkBytes; Sum $d $d 14 }
    function Worth([int]$d, [int]$g, [int]$which) { Mine $d 23 ($steps_ + 256 * ($g + 4 * $which)) 4 }
    function Scales([int]$d, [int]$g) { Put $d 23 ($scales_ + 4 * 4352 * $g); Times 14 20 4352; Sum $d $d 14 }
    function Number([int]$d, [string]$name) { Put 15 21 $number[$name]; Get $d 15 0 }
    function Digest([int]$slot, [object[]]$pieces, [scriptblock]$adjust) { Call 'digest_new'; foreach ($one in $pieces) { & $one[0] $one[4]; Imm 1 $one[1]; Imm 2 $one[2]; Imm 3 $one[3]; Call 'digest' }; Imm 0 $slot; if ($adjust) { & $adjust }; Call 'digest_out' }
    Put 1 21 ([FeedCall]::Passes); Put 2 19 $h_.Pass; Keep 1 2 0; Get 1 1 0; Keep 1 2 4; Imm 1 0; Keep 1 2 8; Imm 2 ([BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))); Worth 1 0 4; foreach ($i in 0..15) { Keep 2 1 (4 * $i) }
    # x to the norm's codes, and what a code is worth in the products of gate and up
    foreach ($g in 0..($Groups - 1)) {
        Mine 0 18 ($f.X + $g * [FeedCall]::XBytes) 20480; Put 1 18 ($f.Small + $s.Gains); Mine 2 18 ($f.Codes + $g * [FeedCall]::CodeBytes) 32; Worth 3 $g 0; Worth 4 0 4; Number 5 'Gains'; Call 'codes_5120'
        Worth 0 $g 0; Number 1 'GateUnit'; Scales 2 $g; Call 'silu_scales'
        Worth 24 $g 0; Worth 25 $g 3; Number 3 'InnerUnit'; foreach ($i in 0..15) { Get 1 24 (4 * $i); $script:k.R3('sfmpy', 1, 1, 1); $script:k.R3('sfmpy', 1, 1, 3); Keep 1 25 (4 * $i) }
    }
    Stage 1; Digest 0 @(foreach ($g in 0..($Groups - 1)) { , @({ param($g) Mine 0 18 ($f.Codes + $g * [FeedCall]::CodeBytes) 32 }, 160, 4, 2048, $g) })
    Imm 16 0
    Label 'piece'; Put 2 19 $h_.Limit; Imm 1 0; Keep 1 2 0; Imm 17 0
    if ($inStrips) {
        # Sums are complete only in the last strip, its 16 jobs: gate's 128 columns, then up's, eight times. After each up, their product.
        Label 'tile'; Call 'fold_wait'; IfMoreThan 17 ($up - 17) 'last_strip'; Goto 'next_tile'; Label 'last_strip'; Imm 1 1; $script:k.R3('and', 1, 17, 1); IfIs 1 1 'silu'; Goto 'next_tile'
        Label 'silu'; $script:k.I('lsr-i', 26, 17, 1); Imm 1 7; $script:k.R3('and', 26, 26, 1); Left 25 26 9; Left 26 26 14
        foreach ($g in 0..($Groups - 1)) { Near 0 ($f.Sums + $sumsApart * $g); Sum 0 0 26; Imm 1 1024; Scales 2 $g; Mine 3 18 ($f.Product + 262144 * $g) 4096; Sum 3 3 25; Imm 4 4096; Put 5 18 ($f.Small + $s.Silu); Call 'silu_rows' }
        Label 'next_tile'; Mov 17 17 1; IfMoreThan 17 ($up - 1) 'made_piece'; Goto 'tile'
    } else {
    Label 'tile'; Call 'fold_wait'; Imm 1 7; $script:k.R3('and', 1, 17, 1); IfIs 1 7 'silu'; Goto 'next_tile'
    Label 'silu'; $script:k.I('lsr-i', 25, 17, 3); Left 25 25 9
    foreach ($g in 0..($Groups - 1)) { Near 0 ($f.Sums + 16384 * $g); Imm 1 1024; Scales 2 $g; Mine 3 18 ($f.Product + 262144 * $g) 4096; Sum 3 3 25; Imm 4 4096; Put 5 18 ($f.Small + $s.Silu); Call 'silu_rows' }
    Label 'next_tile'; Mov 17 17 1; IfMoreThan 17 63 'made_piece'; Goto 'tile'
    }
    # the piece's codes. Meanwhile the piece before it may go through down: its 32 jobs come next
    Label 'made_piece'; Put 2 19 $h_.Limit; Get 1 22 0; IfIs 16 0 'no_down'; Mov 1 1 32; Label 'no_down'; Keep 1 2 0; Imm 1 1; $script:k.R3('and', 17, 16, 1)
    foreach ($g in 0..($Groups - 1)) {
        Mine 0 18 ($f.Product + 262144 * $g) 4096; Left 1 16 11; Put 2 18 ($f.Small + $s.Inner); Sum 1 1 2; Times 24 17 ($Groups * [FeedCall]::PieceBytes); Mine 2 18 ($f.Inner + $g * [FeedCall]::PieceBytes) 32; Sum 2 2 24; Left 25 17 10; Worth 3 $g 1; Sum 3 3 25; Worth 4 $g 3; Number 5 'Inner'; Call 'codes_1024'
        Worth 0 $g 1; Sum 0 0 25; Number 1 'DownUnit'; Near 2 ($f.Into + 8192 * $g); Left 3 17 12; Sum 2 2 3; Call 'into_scales'; Left 1 17 4; Put 2 19 ($h_.Shift + 4 * $g); Sum 2 2 1; Keep 0 2 0
    }
    Tell; Mov 1 16 2; Keep 1 22 4
    Digest 1 @(foreach ($g in 0..($Groups - 1)) { , @({ param($g) Mine 0 18 ($f.Inner + $g * [FeedCall]::PieceBytes) 32; Imm 1 1; $script:k.R3('and', 1, 16, 1); Times 1 1 ($Groups * [FeedCall]::PieceBytes); Sum 0 0 1 }, 32, 4, 2048, $g) }) { Left 1 16 1; Sum 0 0 1 }
    Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_to'; $rows = @(foreach ($g in 0..($Groups - 1)) { , @({ param($g) Mine 0 18 ($f.X + $g * [FeedCall]::XBytes) 20480 }, 1, 2560, 0, $g) })
    IfIs 16 0 'first_piece'; Digest 0 $rows { Left 1 16 1; Sum 0 0 1 }; Label 'first_piece'; Mov 16 16 1; IfMoreThan 16 16 'fed'; Goto 'piece'
    Label 'fed'; Imm 0 $jobs; Call 'fold_to'; Digest 34 $rows
    foreach ($g in 0..($Groups - 1)) { Mine 0 18 ($f.X + $g * [FeedCall]::XBytes) 20480; Mine 3 23 ((Get-FeedStacks $Groups 0) - ($Groups - $g) * [FeedCall]::XBytes) 20480; Imm 2 2560; $script:k.Loop(0, 2, "out$g"); $script:k.Load('vload', 0, 0, 0); $script:k.Store('vstore', 0, 3, 0); Mov 0 0 128; Mov 3 3 128; $script:k.Op('endloop0') }
    Label 'leave'; Put 1 19 $h_.Limit; Get 29 1 4; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    Add-SendPart
    # The passes one after another, a job at a time. That a job's planes are there is told while the next job runs, because the unit would stand still until then; before the thread waits for anything, it tells. r16 jobs done, r17 its pass, r19 batches that are here, r20 jobs left in the pass. What a job waits for is looked at only when it isn't known already, and only such waits are timed.
    Part 'matrix' 'Group' {
        $script:k.Enter(); Imm 16 0; Put 17 21 ([FeedCall]::Passes); Imm 19 0; Put 1 18 ($f.Planes + 4096); Keep 1 23 $w_.Ends
        function Due([int]$d) { Get $d 17 16; $script:k.I('lsr-i', $d, $d, 16); Imm 14 255; $script:k.R3('and', $d, $d, 14) }
        Label 'pass'; Get 20 17 0; Call 'pump'; Due 3; Least 2 4; Mov 2 2 1; IfMore 2 3 'staged'; Since; Call 'settle'; Wait { param($to) Least 2 4; Mov 2 2 1; Due 3; IfMore 2 3 $to } 'stopped' { Call 'pump' }; Spent ($w_.Ticks + 12); Label 'staged'
        Label 'job'; Call 'pump'; Mov 2 22 $Places; IfMore 2 16 'room'; Since; Call 'settle'; Wait { param($to) Least 22 0; Mov 2 22 $Places; IfMore 2 16 $to } 'stopped' { Call 'pump' }; Spent ($w_.Ticks + 8); Label 'room'
        # the newest batch first: copies end in the order of asking, so one look can answer for all that are on their way
        function Batch([int]$n) { Imm 3 ($d_.Tiles - 1); $script:k.R3('and', 3, $n, 3); Left 3 3 6; Put 1 23 $w_.Descriptors; Sum 1 1 3; Done 2 1 }
        $script:k.I('lsr-i', 2, 16, 1); IfMore 19 2 'weighty'; Since; Call 'settle'; Wait { param($to) Mov 9 24 -1; Batch 9; IfMoreThan 2 0 'newest'; $script:k.I('lsr-i', 9, 16, 1); Batch 9; IfMoreThan 2 0 'newest'; Goto 'none_yet'; Label 'newest'; Mov 19 9 1; $script:k.I('lsr-i', 2, 16, 1); IfMore 19 2 $to; Label 'none_yet' } 'stopped' { Call 'pump' }; Spent ($w_.Ticks + 4); Label 'weighty'
        # r26 the job's weights, r9 its planes, r27 the first 64 rows' codes, r25 from there to the next 64's
        Since; Get 0 17 16; Get 1 17 8; $script:k.I('lsr-i', 1, 1, 1); Imm 3 1; $script:k.R3('and', 3, 16, 3); $script:k.R3('mpyi', 1, 1, 3); $script:k.I('lsr-i', 2, 16, 1); Imm 3 ($Ring - 1); $script:k.R3('and', 2, 2, 3); Times 26 2 ([FeedCall]::RingBytes); Sum 26 26 1; Sum 26 26 18
        Imm 3 ($Places - 1); $script:k.R3('and', 9, 16, 3); Times 9 9 ($Groups * [FeedCall]::JobBytes); Put 1 18 $f.Planes; Sum 9 9 1
        $script:k.I('lsr-i', 2, 0, 24); IfMoreThan 2 0 'of_piece'; Put 27 18 $f.Codes; Imm 25 ([FeedCall]::CodeBytes); if ($inStrips) { Get 1 17 0; $script:k.R3('sub', 1, 1, 20); $script:k.I('lsr-i', 1, 1, 4); Times 1 1 (8192 * $inStrips); Sum 27 27 1 }; Goto 'codes_known'; Label 'of_piece'; Mov 2 2 -1; Times 27 2 ($Groups * [FeedCall]::PieceBytes); Put 1 18 $f.Inner; Sum 27 27 1; Imm 25 ([FeedCall]::PieceBytes); Label 'codes_known'
        $script:k.I('lsr-i', 1, 0, 8); Imm 3 255; $script:k.R3('and', 1, 1, 3); $script:k.R3('and', 0, 0, 3)            # tiles of the job, sets of a tile
        if ($Emulate) {
            Call 'settle'; foreach ($g in 0..($Groups - 1)) { Get 1 17 16; $script:k.I('lsr-i', 1, 1, 8); Imm 3 255; $script:k.R3('and', 1, 1, 3); Mov 12 26; Label "small_tile$g"; Keep 1 23 $w_.Left; Mov 10 27; Get 7 17 16; Imm 3 255; $script:k.R3('and', 7, 7, 3); Label "set$g"; Call 'stand'; Put 10 10 8192; Put 12 12 1024; Put 9 9 4096; Mov 7 7 -1; IfMoreThan 7 0 "set$g"; Get 1 23 $w_.Left; Mov 1 1 -1; IfMoreThan 1 0 "small_tile$g"; Sum 27 27 25 }
        } else {
            Mov 12 26; Tiles 27 ($f.Small + $s.Columns) $Groups 25
        }
        Keep 9 23 $w_.Ends; Mov 16 16 1; Spent ($w_.Ticks + 16); Mov 20 20 -1; IfMoreThan 20 0 'job'; Mov 17 17 32; IfMoreThan 16 ($jobs - 1) 'last'; Goto 'pass'; Label 'last'; Since; Call 'settle'; Label 'stopped'; $script:k.Leave()
    }
    Add-SettlePart
    # weights as far ahead as there are places: a batch's is free once the hands have folded both jobs of the one that was there
    Part 'pump' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'weigh'; Imm 5 ($jobs / 2); IfMore 5 24 'more_weights'; Goto 'weighed'
        Label 'more_weights'; Left 5 24 1; Mov 4 22 (2 * $Ring - 1); IfMore 4 5 'ask_batch'; Least 22 0; Mov 4 22 (2 * $Ring - 1); IfMore 4 5 'ask_batch'; Goto 'weighed'
        Label 'ask_batch'; Get 10 23 $w_.AskAt; Get 4 23 $w_.AskPass; Get 3 4 4; Sum 5 10 3; Keep 5 23 $w_.AskAt; Get 5 23 $w_.AskLeft; Mov 5 5 -1; IfMoreThan 5 0 'same_pass'; Mov 4 4 32; Keep 4 23 $w_.AskPass; Get 5 4 0; $script:k.I('lsr-i', 5, 5, 1); Label 'same_pass'; Keep 5 23 $w_.AskLeft
        Imm 5 ($Ring - 1); $script:k.R3('and', 5, 24, 5); Times 11 5 ([FeedCall]::RingBytes); Sum 11 11 18; Imm 5 ($d_.Tiles - 1); $script:k.R3('and', 5, 24, 5); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'weigh'
        Label 'weighed'; $script:k.Op('dealloc-return')
    }
    Part 'fold_wait' 'Group' { $script:k.Enter(); Get 16 22 0; Wait { param($to) Get 2 23 $w_.Multiplied; IfMore 2 16 $to } 'leave'; Call 'fold_one'; $script:k.Leave() }
    Part 'fold_to' 'Group' { $script:k.Enter(); Mov 17 0; Label 'folding'; Get 16 22 0; IfMore 17 16 'fold_next'; $script:k.Leave(); Label 'fold_next'; Call 'fold_wait'; Goto 'folding' }
    Part 'fold_some' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Keep 0 29 0
        Label 'some'; Get 0 29 0; Get 1 22 0; IfMore 0 1 'maybe'; $script:k.Op('dealloc-return'); Label 'maybe'; Get 2 23 $w_.Multiplied; IfMore 2 1 'ready'; $script:k.Op('dealloc-return'); Label 'ready'; Call 'fold_one'; Goto 'some'
    }
    # the next job, this hand's rows. gate and up: to its own sums, 1,024 bytes a row, 128 columns of gate and 128 of up. down: into x. r16 the job, r17 its pass, r24 its planes, r25 its steps, r26 the pass' numbers, r27 how many jobs of the pass are done
    Part 'fold_one' 'Group' {
        $script:k.Enter(); Get 16 22 0; Put 2 19 $h_.Pass; Get 17 2 0; Get 27 2 8; Get 26 17 16; Imm 1 ($Places - 1); $script:k.R3('and', 24, 16, 1); Times 24 24 ($Groups * [FeedCall]::JobBytes); Put 1 18 $f.Planes; Sum 24 24 1; Left 1 20 9; Sum 24 24 1
        $script:k.I('lsr-i', 1, 16, 1); Imm 2 ($Ring - 1); $script:k.R3('and', 1, 1, 2); Times 25 1 ([FeedCall]::RingBytes); Sum 25 25 18; Get 2 17 8; Sum 25 25 2; Imm 2 1; $script:k.R3('and', 2, 16, 2); Get 3 17 12; $script:k.R3('mpyi', 2, 2, 3); Sum 25 25 2
        $script:k.I('lsr-i', 1, 26, 24); IfMoreThan 1 0 'into'
        if ($inStrips) {
            # a job here has 4 tiles of 8 sets, so each 64 rows' planes are 131,072 bytes and not a job's 163,840
            foreach ($g in 0..($Groups - 1)) {
                Put 0 24 ($g * 4 * $inStrips * 4096); Mov 1 25; Near 3 ($f.Sums + $sumsApart * $g); Imm 4 15; $script:k.R3('and', 4, 27, 4); $script:k.I('lsr-i', 5, 4, 1); Left 5 5 14; Sum 3 3 5; Imm 5 1; $script:k.R3('and', 4, 4, 5); Left 4 4 9; Sum 3 3 4
                Imm 4 $inStrips; Imm 5 4; Imm 6 1024; IfMoreThan 27 15 "further$g"; Call 'fold'; Goto "summed$g"; Label "further$g"; Call 'fold_on'; Label "summed$g"
            }
            Goto 'folded'
        } else {
        foreach ($g in 0..($Groups - 1)) { Put 0 24 ($g * [FeedCall]::JobBytes); Mov 1 25; Near 3 ($f.Sums + 16384 * $g); Imm 4 7; $script:k.R3('and', 4, 27, 4); Left 4 4 7; Sum 3 3 4; Imm 4 40; Imm 5 1; Imm 6 1024; Call 'fold' }; Goto 'folded'
        }
        Label 'into'; foreach ($g in 0..($Groups - 1)) { Put 0 24 ($g * [FeedCall]::JobBytes); Mov 1 25; Mine 3 18 ($f.X + $g * [FeedCall]::XBytes) 20480; Times 4 27 640; Sum 3 3 4; $script:k.I('lsr-i', 5, 26, 24); Mov 5 5 -1; Left 6 5 4; Put 8 19 ($h_.Shift + 4 * $g); Sum 8 8 6; Get 8 8 0; Near 7 ($f.Into + 8192 * $g); Left 5 5 12; Sum 7 7 5; Imm 4 8; Imm 5 5; Imm 6 20480; Call 'fold_into' }
        Label 'folded'; Tell; Mov 16 16 1; Keep 16 22 0; Mov 27 27 1; Put 2 19 $h_.Pass; Get 1 2 4; Mov 1 1 -1; IfMoreThan 1 0 'same'; Mov 17 17 32; Keep 17 2 0; Get 1 17 0; Imm 27 0; Label 'same'; Keep 1 2 4; Keep 27 2 8; $script:k.Leave()
    }
    # 16 rows to the matrix unit's codes. r0 the first of them, int32   r1 gains   r2 where its rows stand in the first tile   r3 steps   r4 what 1 is worth in each row   r5 the gains' top
    foreach ($one in @(5120, 1), @(1024, 0)) {
        $width, $normed = $one
        Part "codes_$width" 'Plain' {
            $script:k.Enter(); Mov 24 0; Mov 25 1; Mov 26 2; Mov 27 3; Mov 17 4; Put 2 19 $h_.Times; Imm 1 ($width / 64); Keep 1 2 0; $script:k.Float(1, 1e-6); Keep 1 2 8; $script:k.Float(1, 1 / $width); Keep 1 2 12; Keep 5 2 16; Imm 1 $normed; Keep 1 2 20
            Put 3 19 $h_.Record; Imm 1 ($width / 128); Keep 1 3 0; Mov 1 2 24; Keep 1 3 4; Imm 16 0
            Label "row$width"; Get 1 17 0; Put 2 19 $h_.Times; Keep 1 2 4; Put 5 19 $h_.Record; Keep 27 5 8; Mov 0 24; Mov 1 25; Near 3 $fast_.Turned; Imm 4 3; $script:k.R3('and', 4, 16, 4); Times 4 4 $width; Near 6 $fast_.Codes; Sum 4 4 6; Call 'row_through'
            Imm 1 3; $script:k.R3('and', 1, 16, 1); IfIs 1 3 "tile$width"; Goto "on$width"; Label "tile$width"; Near 0 $fast_.Codes; Mov 1 26; Imm 2 ($width / 128); Imm 3 $width; Call 'tile_codes'; Mov 26 26 128
            Label "on$width"; Put 2 19 $h_.Limit; Get 0 2 0; Call 'fold_some'; Put 24 24 (4 * $width); Mov 17 17 4; Mov 27 27 4; Mov 16 16 1; IfMoreThan 16 15 "coded$width"; Goto "row$width"; Label "coded$width"; $script:k.Leave()
        }
    }
    Add-DigestParts; if ($Emulate) { Add-StandParts }
    foreach ($one in @('row_through', 'RowThrough'), @('tile_codes', 'TileCodes')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [HeadKernels]::($one[1])($one[0]) }) }
    foreach ($one in @('silu_scales', 'SiluScales'), @('silu_rows', 'SiluRows')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [GateKernels]::($one[1])($one[0]) }) }
    foreach ($one in @('fold', 'FoldTiles', 'Plain'), @('fold_on', 'FoldTilesOn', 'Plain'), @('fold_into', 'FoldInto', 'Plain'), @('into_scales', 'IntoScales', 'Group')) { $script:parts.Add(@{ Name = $one[0]; Mode = $one[2]; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [FoldKernels]::($one[1])($one[0]) }) }
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-FeedOutput $Groups); VtcmUsed = $f.End }
}
