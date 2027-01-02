# The matrix behind a recurrent layer's recurrence, out_proj, in the line's form: 6,144 numbers a row, whose signs are in them already, to codes, a step for each 1,024, 5,120 outputs, added to x. README.md.
# The form and most of the code are ../bonsai-feed/Line.Program.ps1's "down": copies bring 2-bit weights, hands turn them into bytes, the matrix unit gives sums of 1,024 inputs in 16 bits, hands add them to the rows.
# Dot-source it after Tables.Program.ps1, where PSC's HexagonExecution faculty and its kernels (Rows, Folds, Heads, Sums, Unpack, Short, Halves) are loaded.
#
# A job is 32 outputs by 24 sets of 128 inputs, one half of them: first all 160 tiles with inputs 0 to 3,071, which are the first eight key heads' values, then the other half. So half of the work can run while the recurrence still has eight
# key heads to go. Two jobs are a batch, what a hand adds to 16 rows in one go.
class OutCall {
    static [int] $Magic = 0x4C54554F; static [int] $XBytes = 1310720; static [int] $EBytes = 1572864; static [int] $CodeBytes = 393216; static [int] $PieceBytes = 65536; static [int] $Jobs = 320; static [int] $Batches = 160; static [int] $Digests = 2
    # what is given: numbers, a table for the 2 bits, then the jobs: 2-bit weights, scales, and for each 1,024 inputs the matrix unit's output table for the low one of two planes
    static [int] $Numbers = 0; static [int] $Masks = 256; static [int] $Short = 1024; static [int] $SmallBytes = 4096; static [int] $Stream = 4096; static [int] $Codes = 24576; static [int] $Scales = 768; static [int] $JobBytes = 26112
    # in fast memory: a job's weights as bytes, its output tables, and 64 rows of a batch's sums
    static [int] $TileBytes = 98304; static [int] $Tables = 1536; static [int] $SumBytes = 24576
    static [int] Given() { return [OutCall]::Stream + [OutCall]::Jobs * [OutCall]::JobBytes }
    # Fast memory for $groups of 64 rows; $places for batches of sums, $bytes for jobs as bytes and $ring for two jobs of 2 bits each, all powers of two
    static [hashtable] Map([int] $groups, [int] $places, [int] $bytes, [int] $ring) {
        [hashtable] $m = @{ Ring = 0; RingBytes = 2 * [OutCall]::JobBytes; PlaceBytes = [OutCall]::SumBytes * $groups; WorkBytes = 40960 }; [int] $at = $ring * $m.RingBytes
        $m.Bytes = $at; $at += $bytes * [OutCall]::TileBytes; $m.Planes = $at; $at += $places * $m.PlaceBytes; $m.Inner = $at; $at += $groups * [OutCall]::CodeBytes; $m.Small = $at; $at += [OutCall]::SmallBytes; $m.Tables = $at; $at += $bytes * [OutCall]::Tables
        $m.Rests = $at; $at += 16384; $m.Into = $at; $at += 8192 * $groups; $m.E = $at; $at += $groups * [OutCall]::EBytes; $m.X = $at; $at += $groups * [OutCall]::XBytes; $m.Work = $at; $at += 4 * $m.WorkBytes; $m.End = $at; return $m
    }
}
function Get-OutStacks([int]$Groups, [int]$n) { 8192 + $Groups * [OutCall]::XBytes + 8192 * $n }
function Get-OutOutput([int]$Groups) { ((Get-OutStacks $Groups 7) + 20480 + 128 + 4 * $Groups * 640 + 4095) -band -4096 }

function New-OutSteps([switch]$Emulate, [ValidateRange(1, 2)][int]$Groups = 1, [ValidateSet(2, 4, 8)][int]$Places = 4, [ValidateSet(4, 8)][int]$Bytes = 8, [ValidateSet(2, 4, 8)][int]$Ring = 4, [switch]$Stall, [switch]$Late, [long]$VtcmBytes = 8388608, [long]$Behind = 0) {
    # -Behind, for a call that the tables' line has begun (Half.Program.ps1): the heads' numbers stand that many bytes from the record, in 2^-23, and the input is x and then the words
    $f = [OutCall]::Map($Groups, $Places, $Bytes, $Ring); if ($f.End -gt $VtcmBytes) { throw "$Groups times 64 rows, $Places places, $Bytes jobs and $Ring batches take $($f.End) bytes of fast memory." }
    $jobs = [OutCall]::Jobs; $fours = 4 * $Groups; $items = [OutCall]::Batches * $fours; $log = [int][Math]::Log2($fours)
    $rooms = Get-OutStacks $Groups 7; $share = $rooms + 16384; $steps_ = $share + 4096; $worths_ = $steps_ + 128; $standAt = Get-OutStacks $Groups 6; $longAt = Get-OutOutput $Groups
    $w_ = @{ Ticks = 1024; Quit = 176; Layer = 180; Started = 256; Tail = 260; Head = 264; Finish = 268; Wants = 392; AskAt = 424; Ends = 440; Stood = 444; Multiplied = 512; Given = 640; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Fed = 1984; Why = 448; Ahead = 272; Cleared = 704; Descriptors = 2048 }
    # counters that several threads raise, and from Next on what the unit needs for 16 jobs, 16 bytes each, $share bytes into the output: tickets for the codes, jobs to make and answers to finish; batches that are here; for each job that it is there as bytes,
    # for each place what was added, for each half the sets of 16 rows with codes, and in each half for each set of 16 rows the pieces
    $c_ = @{ Turn = 0; Make = 128; Finish = 256; Arrived = 512; Made = 768; Places = 896; Blocks = 1152; InBlock = 1280; Next = 3072 }
    $d_ = @{ Tiles = 2 * $Ring; X = 2 * $Ring; E = 2 * $Ring + $Groups; Small = 2 * $Ring + 2 * $Groups }
    $h_ = @{ Times = 0; Record = 384; General = 640; Digest = 1920; Limit = 2048; Stack = 2052; Base = 2056; Began = 2060; Look = 2068; Ahead = 2072 }; $fast_ = @{ Turned = 0; Codes = 20480 }
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    . "$PSScriptRoot/../bonsai-attention/AttentionCall.Steps.ps1"
    function And([int]$d, [int]$a, [int]$v) { Imm 14 $v; $script:k.R3('and', $d, $a, 14) }
    function Right([int]$d, [int]$a, [int]$n) { $script:k.I('lsr-i', $d, $a, $n) }
    function Bump([int]$offset) { Put 0 26 $offset; Call 'bump' }

    # ======== the first thread. r18 fast memory, r20 input, r21 what was given, r23 record, r26 the counters
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0); Put 26 23 $share
    Imm 0 0; foreach ($o in @(44; 0..9 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Given, $w_.Fed, $w_.Why, $w_.Cleared; 0..3 | ForEach-Object { foreach ($o in 12, 16, 20, 24) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    Mov 1 26; Imm 2 1024; $script:k.Loop(0, 2, 'wipe'); Keep 0 1 0; Mov 1 1 4; $script:k.Op('endloop0')
    Put 1 20 ($Groups * ([OutCall]::XBytes + ($Behind ? 0 : [OutCall]::EBytes))); foreach ($one in @(4, 'Wants'), @(8, 'Layer')) { Get 3 1 $one[0]; Keep 3 23 $w_[$one[1]] }; Get 5 1 12; IfMoreThan 5 0 'told'; Imm 5 4; Label 'told'; Keep 5 23 $w_.Ahead; if ($Behind) { Imm 2 ([BitConverter]::SingleToInt32Bits([float][Math]::ScaleB(1, -23))) } else { Get 2 1 16 }; Put 1 23 $steps_; foreach ($i in 0..15) { Keep 2 1 (4 * $i) }
    Put 21 21 4096; Get 5 21 ([OutCall]::Numbers + 124); IfIs 5 ([OutCall]::Magic) 'known'; Imm 0 3; Keep 0 23 44; $script:k.Leave(); Label 'known'
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-OutStacks $Groups 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    Lock $false
    # the four hands, and as the fifth the feeder
    foreach ($w in 0..4) {
        $top = $w -eq 4 ? 6 : $w + 1; $begin = $w -eq 4 ? 'feeder_' : 'hand'; Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; if ($w -eq 4) { Keep 20 7 12 } else { Imm 1 $w; Keep 1 7 12 }
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-OutStacks $Groups $top); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto $begin; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-OutStacks $Groups $top) - 8192); Keep 5 1 28; Tell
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
    foreach ($g in 0..($Groups - 1)) { Send ($d_.X + $g) { Put 10 20 ($g * [OutCall]::XBytes) } { Put 11 18 ($f.X + $g * [OutCall]::XBytes) } ([OutCall]::XBytes) }
    foreach ($g in 0..($Groups - 1)) { Send ($d_.E + $g) { if ($Behind) { Put 10 23 ($Behind + $g * [OutCall]::EBytes) } else { Put 10 20 ($Groups * [OutCall]::XBytes + $g * [OutCall]::EBytes) } } { Put 11 18 ($f.E + $g * [OutCall]::EBytes) } ([OutCall]::EBytes) }
    Send $d_.Small { Mov 10 21 } { Put 11 18 $f.Small } ([OutCall]::SmallBytes)
    Imm 24 0; Imm 19 0; Put 1 21 ([OutCall]::Stream); Keep 1 23 $w_.AskAt; Call 'feeder'
    if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; Tell; Imm 1 1; Keep 1 23 $w_.Fed; if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== a hand. r18 fast memory, r19 its room, r21 given, r22 its words (12 gone; ticks 16 making tiles, 20 finishing answers), r23 record, r26 the counters
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12; Put 26 23 $share
    Left 1 20 12; Put 19 23 $rooms; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Times 2 20 $f.WorkBytes; Put 3 18 $f.Work; Sum 2 2 3; Keep 2 1 8
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    Call 'line'; Call 'line_end'
    Label 'leave'; Put 1 19 $h_.Limit; Get 29 1 4; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    Add-SendPart; Add-SettlePart
    # the word at r0 and one more, r1; and: r1 = 1 if the word at r0 was r2 and is one more now, otherwise 0
    Part 'bump' 'Plain' { Label 'bump_again'; $script:k.Steps.Add(@{ Op = 'load-locked'; d = 1; s = 0 }); Mov 1 1 1; $script:k.Steps.Add(@{ Op = 'store-locked'; d = 0; s = 0; t = 1 }); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_bumped' }); Goto 'bump_again'; Label 'bumped'; $script:k.Op('return') }
    Part 'claim' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'load-locked'; d = 1; s = 0 }); $script:k.R3('eq', 0, 1, 2); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_free' }); Imm 1 0; $script:k.Op('return')
        Label 'free'; Mov 3 2 1; Imm 1 1; $script:k.Steps.Add(@{ Op = 'store-locked'; d = 0; s = 0; t = 3 }); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_claimed' }); Imm 1 0; Label 'claimed'; $script:k.Op('return')
    }
    # where things are for 16 rows: r24 the group, r20 which 16 of its 64, r25 both, 4 r24 + r20. r14 and r15 are lost
    function Near([int]$d, [long]$offset) { Get 14 19 $h_.Base; Put $d 14 $offset }
    function Rows([int]$d, [long]$at, [int]$bytes_) { Times 14 25 (16 * $bytes_); Put $d 18 $at; Sum $d $d 14 }
    function Coded([int]$d, [long]$at, [int]$group) { Times 14 24 $group; Put $d 18 $at; Sum $d $d 14; Left 14 20 9; Sum $d $d 14 }
    function Pieces([int]$d) { Put $d 23 $worths_; Times 14 25 640; Sum $d $d 14 }
    function Whose { Right 24 25 2; And 20 25 3 }
    # What next? The matrix unit must not run dry, so first a job, if fewer than the input's fourth word are ahead of it, the ones being made included; then codes; then the oldest answer; then a job if there is room. r27 how often nothing was there
    Part 'line' 'Group' {
        $script:k.Enter(); Get 2 23 $w_.Ahead; Keep 2 19 $h_.Ahead; Label 'next'; Imm 27 0
        Label 'look'; Get 2 23 $w_.Multiplied; Get 3 26 $c_.Make; Get 1 19 $h_.Ahead; Sum 2 2 1; IfMore 2 3 'short'; Goto 'enough'; Label 'short'; Call 'make_one'; IfMoreThan 1 0 'made_one'
        Label 'enough'; Call 'turn_one'; IfMoreThan 1 0 'turned_one'; Call 'finish_one'; IfMoreThan 1 0 'finished_one'; Call 'make_one'; IfMoreThan 1 0 'made_one'
        Get 2 26 $c_.Finish; IfMoreThan 2 ($items - 1) 'line_done'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'leave'
        if (!$Emulate -or $Stall) { Mov 27 27 1; Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_patient' }); Imm 7 99; Keep 7 23 $w_.Quit; Label 'patient' }; Breathe; Goto 'look'
        foreach ($one in @('made_one', 16), @('finished_one', 20), @('turned_one', 24)) { Label $one[0]; Clock; Get 13 19 $h_.Began; $script:k.R3('sub', 12, 12, 13); Get 13 22 $one[1]; Sum 12 12 13; Keep 12 22 $one[1]; Goto 'next' }
        Label 'line_done'; $script:k.Leave()
    }
    # the next 16 rows of 1,024 to codes: r1 = 1, otherwise 0. r16 the piece, and with the last one of a half what its sums are worth in these rows
    Part 'turn_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Turn; IfMoreThan 16 (6 * $fours - 1) 'none_turned'; Put 0 26 $c_.Turn; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'turning'; Label 'none_turned'; Imm 1 0; $script:k.Leave()
        Label 'turning'; Clock; Keep 12 19 $h_.Began; And 25 16 ($fours - 1); Right 16 16 $log; Whose; Times 0 16 (64 * $Groups * 4096); Put 1 18 $f.E; Sum 0 0 1; Left 1 25 16; Sum 0 0 1; Coded 2 $f.Inner ([OutCall]::CodeBytes); Left 3 16 16; Sum 2 2 3; Left 4 16 6; Pieces 3; Sum 3 3 4; Put 4 23 $steps_; Call 'codes_1024'; Tell
        foreach ($b in 0, 1) {
            if (!$b) { IfMoreThan 16 2 'other_half' } else { Label 'other_half' }
            Put 0 26 ($c_.InBlock + 64 * $b); Left 1 25 2; Sum 0 0 1; Call 'bump'; IfIs 1 3 "whole$b"; Goto 'turned'; Label "whole$b"
            Pieces 0; Mov 0 0 (192 * $b); Put 1 21 ([OutCall]::Numbers); Get 1 1 0; Put 2 18 ($f.Into + 1024 * $b); Left 3 25 11; Sum 2 2 3; Mov 6 2 512; Imm 3 12; Imm 4 3; Imm 5 23; Imm 7 -15; Call 'whole'; Tell; Bump ($c_.Blocks + 4 * $b); Goto 'turned'
        }
        Label 'turned'; Imm 1 1; $script:k.Leave()
    }
    # the next job to bytes, if it is here and a place is free: r1 = 1, otherwise 0
    Part 'make_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Make; IfMoreThan 16 ($jobs - 1) 'none_made'; Get 2 23 $w_.Multiplied; Mov 2 2 $Bytes; IfMore 2 16 'has_place'; Goto 'none_made'
        Label 'has_place'; Right 17 16 1; Get 2 26 $c_.Arrived; IfMore 2 17 'has_come'; Goto 'none_made'; Label 'has_come'; Put 0 26 $c_.Make; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'making'; Label 'none_made'; Imm 1 0; $script:k.Leave()
        Label 'making'; Clock; Keep 12 19 $h_.Began; And 1 17 ($Ring - 1); Times 24 1 $f.RingBytes; Sum 24 24 18; And 1 16 1; Times 1 1 ([OutCall]::JobBytes); Sum 24 24 1
        Mov 0 24; Put 1 24 ([OutCall]::Codes); And 3 16 ($Bytes - 1); Times 3 3 ([OutCall]::TileBytes); Put 4 18 $f.Bytes; Sum 3 3 4; Put 2 18 ($f.Small + [OutCall]::Masks); Imm 5 3; Call 'make'
        # the unit's output tables, the low planes' as they come and the high planes' behind them, 8 places further down. The hands' part of the words goes where the answers will need it, because the tile's place is used again before:
        # the rest of each output's scale, twice, and how much finer its numbers are
        Put 1 24 ([OutCall]::Codes + [OutCall]::Scales); And 2 16 ($Bytes - 1); Times 2 2 ([OutCall]::Tables); Put 3 18 $f.Tables; Sum 2 2 3; Imm 4 ([HalfKernels]::Above()); $script:k.R2('vsplat', 2, 4); Imm 4 31744; $script:k.R2('vsplat', 3, 4)
        $script:k.Load('vload', 0, 1, 0); $script:k.R3('vshuffo-h', 4, 0, 0); Imm 4 1023; $script:k.R2('vsplat', 5, 4); $script:k.R3('vand', 5, 0, 5); And 3 17 15; Left 3 3 10; Put 4 18 $f.Rests; Sum 3 3 4; And 4 16 1; Left 4 4 7; Sum 3 3 4; $script:k.Store('vstore', 4, 3, 0)
        $script:k.Store('vstore', 5, 3, 256); Imm 27 3
        $script:k.Loop(0, 27, 'tables'); $script:k.Load('vload', 0, 1, 0); $script:k.R3('vand', 0, 0, 3); $script:k.Load('vload', 1, 1, 128); $script:k.Store('vstore', 0, 2, 0); $script:k.Store('vstore', 1, 2, 128); $script:k.R3('vsub-w', 0, 0, 2); $script:k.Store('vstore', 0, 2, 256); $script:k.Store('vstore', 1, 2, 384); Mov 1 1 256; Mov 2 2 512; $script:k.Op('endloop0')
        Tell; And 1 16 15; Left 1 1 2; Put 2 26 $c_.Made; Sum 1 1 2; Mov 2 16 1; Keep 2 1 0; Imm 1 1; $script:k.Leave()
    }
    # the oldest answer that nobody has, 16 rows of a batch, two tiles, if the matrix unit is through with it: r1 = 1, otherwise 0
    Part 'finish_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Finish; IfMoreThan 16 ($items - 1) 'none_finished'; Right 17 16 $log; Left 1 17 1; Mov 1 1 2; Get 2 23 $w_.Multiplied; IfMore 1 2 'none_finished'
        Put 0 26 $c_.Finish; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'finishing'; Label 'none_finished'; Imm 1 0; $script:k.Leave()
        Label 'finishing'; Clock; Keep 12 19 $h_.Began; And 25 16 ($fours - 1); Whose; And 1 17 ($Places - 1); Times 1 1 $f.PlaceBytes; Put 0 18 $f.Planes; Sum 0 0 1; Times 1 24 ([OutCall]::SumBytes); Sum 0 0 1; Left 1 20 9; Sum 0 0 1
        # r27 the batch in its half
        Put 1 18 $f.Into; Left 2 25 11; Sum 1 1 2; Mov 27 17; IfMoreThan 17 ([OutCall]::Batches / 2 - 1) 'second_half'; Goto 'this_half'; Label 'second_half'; Mov 27 27 (-[OutCall]::Batches / 2); Mov 1 1 1024; Label 'this_half'
        Rows 3 $f.X 20480; Left 4 27 8; Sum 3 3 4; Get 6 1 512; And 2 17 15; Left 2 2 10; Put 4 18 $f.Rests; Sum 2 2 4; Mov 7 2 256; Call 'add_three'; Tell; And 1 17 ($Places - 1); Left 1 1 2; Put 0 26 $c_.Places; Sum 0 0 1; Call 'bump'; Imm 1 1; $script:k.Leave()
    }
    # when all answers are in: x out, and digests: 0 the codes, 1 x
    Part 'line_end' 'Group' {
        $script:k.Enter(); foreach ($p in 0..($Places - 1)) { $all = $fours * @(0..([OutCall]::Batches - 1)).Where({ $_ % $Places -eq $p }).Count; Wait { param($to) Get 2 26 ($c_.Places + 4 * $p); IfMoreThan 2 ($all - 1) $to } 'leave' }
        function Digest([int]$slot, [scriptblock]$where, [int]$vectors, [int]$times_, [int]$apart) { Call 'digest_new'; foreach ($g in 0..($Groups - 1)) { Imm 24 $g; Put 25 20 (4 * $g); & $where; Imm 1 $vectors; Imm 2 $times_; Imm 3 $apart; Call 'digest' }; Imm 0 $slot; Call 'digest_out' }
        Digest 0 { Coded 0 $f.Inner ([OutCall]::CodeBytes) } 192 4 2048; Digest 1 { Rows 0 $f.X 20480 } 1 2560 0
        foreach ($g in 0..($Groups - 1)) { Put 25 20 (4 * $g); Rows 0 $f.X 20480; Times 14 25 (16 * 20480); Put 3 23 8192; Sum 3 3 14; Imm 2 2560; $script:k.Loop(0, 2, "out$g"); $script:k.Load('vload', 0, 0, 0); $script:k.Store('vstore', 0, 3, 0); Mov 0 0 128; Mov 3 3 128; $script:k.Op('endloop0') }
        $script:k.Leave()
    }
    # r12 a job's weights, r9 its place for sums, r27 the codes, r14 the output tables; for each 64 rows the sums of three times 1,024 inputs go out as two planes of bytes each, with the output's scale in them
    function ByteTiles {
        if ($Emulate) {
            Imm 0 4; Imm 2 3; Imm 5 ([OutCall]::SumBytes); Imm 25 ([OutCall]::CodeBytes); Put 7 23 $longAt; foreach ($one in @(0, 0), @(2, 4), @(12, 8), @(9, 12), @(5, 16), @(14, 44)) { Keep $one[0] 7 $one[1] }; Call 'settle'
            foreach ($g in 0..($Groups - 1)) {
                Put 7 23 $longAt; Get 1 7 4; Keep 1 7 20; Get 1 7 44; Keep 1 7 40; Get 1 7 8; Keep 1 7 24; Get 1 7 12; if ($g) { Get 2 7 16; Sum 1 1 2; Keep 1 7 12; Sum 27 27 25 }; Keep 1 7 28; Keep 27 7 32
                Label "byte_span$g"; Put 7 23 $longAt; Get 1 7 0; Left 1 1 1; Keep 1 7 36; Call 'byte_zero'; Label "byte_set$g"; Put 7 23 $longAt; Get 10 7 32; Get 12 7 24; Call 'byte_set'; Put 7 23 $longAt; Get 1 7 32; Put 1 1 8192; Keep 1 7 32; Get 1 7 24; Put 1 1 4096; Keep 1 7 24; Get 1 7 36; Mov 1 1 -1; Keep 1 7 36; IfMoreThan 1 0 "byte_set$g"
                Call 'byte_out'; Put 7 23 $longAt; Get 1 7 20; Mov 1 1 -1; Keep 1 7 20; IfMoreThan 1 0 "byte_span$g"
            }; Put 7 23 $longAt; Get 9 7 28; return
        }
        # Written as weight.n; New-TablesLibrary.ps1 makes weight.sm of it, whose bytes 00 to 7F are 0 to 127 and 80 to FF -1 to -128. Every step of an address stands in the packet of the instruction that used it
        # The start of a loop of r$count turns. With $table the table's address in r7 steps on in the same packet, behind it: a loop starts in slot 3 alone, so its start has to stand first in a packet
        function Around([int]$count, [string]$name, [bool]$table) { if (!$table) { $script:k.Loop(0, $count, $name); return }; $script:k.Steps.Add(@{ Op = 'loop0-r'; s = $count; Label = "call_$name"; Pack = 1 }); Mov 7 7 256; Label $name }
        function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
        function Adds([int]$count, [string]$name, [switch]$Stepping) { Around $count $name $Stepping; foreach ($b in 0..7) { With 10 2048; With 12 1024; $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++ }; $script:k.Op('endloop0') }
    function Table { $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }); With 7 256 }
        function Read { With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 9; t = 28 }); Table; With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-sat-ub'; s = 9; t = 28 }) }
        Mov 4 12; Mov 3 9; Imm 6 4; Mov 7 14; Table
        # eight sets, then the job before is told, and the rest
        Mov 10 27; Adds 6 'byte_first'; Get 1 23 $w_.Ends; Get 0 1 -2048; Get 0 1 -4096; Tell; Keep 16 23 $w_.Multiplied; Read; Imm 1 2; $script:k.Loop(1, 1, 'byte_span'); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }); Adds 6 'byte_adds' -Stepping; Read; $script:k.Op('endloop1')
        for ($g = 1; $g -lt $Groups; $g++) { Put 27 27 ([OutCall]::CodeBytes); Put 3 3 ([OutCall]::SumBytes); Mov 10 27; Mov 12 4; Mov 9 3; Mov 7 14; Imm 1 3; $script:k.Loop(1, 1, "byte_span$g"); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }); Adds 6 "byte_adds$g" -Stepping; Read; $script:k.Op('endloop1') }
    }
    # what stays in registers from job to job; whatever waits takes some of them
    function Constants { if (!$Emulate) { Imm 11 31; Imm 13 896; Imm 28 0 } }
    # The matrix unit's jobs. r16 jobs done, r19 jobs that the feeder has cleared, as last seen. That a job's sums are there is told while the next one runs; before the thread waits, it tells. Waits are timed by what was missing
    Part 'matrix' 'Group' {
        $script:k.Enter(); Imm 16 0; Imm 19 0; Put 1 18 ($f.Planes + 4096); Keep 1 23 $w_.Ends; Constants; if (!$Emulate) { $script:k.Op('mxclracc') }
        Label 'job'; IfMore 19 16 'cleared'; Get 19 23 $w_.Cleared; IfMore 19 16 'cleared'
        Since; Call 'settle'; Get 17 23 $w_.Why; Wait { param($to) Get 19 23 $w_.Cleared; IfMore 19 16 $to } 'stopped'; Clock; Keep 12 23 500; Get 13 23 412; $script:k.R3('sub', 12, 12, 13); Sum 14 17 23; Get 13 14 $w_.Ticks; Sum 12 12 13; Keep 12 14 $w_.Ticks; Constants
        Label 'cleared'; And 1 16 15; Left 1 1 4; Put 2 26 $c_.Next; Sum 1 1 2; foreach ($one in @(12, 0), @(9, 4), @(27, 8), @(14, 12)) { Get $one[0] 1 $one[1] }
        ByteTiles; Keep 9 23 $w_.Ends; Mov 16 16 1; IfMoreThan 16 ($jobs - 1) 'last'; Goto 'job'; Label 'last'; Since; Call 'settle'; Label 'stopped'; $script:k.Leave()
    }
    # Copies, and the jobs that may begin: a job must be bytes, its batch's place empty, and the codes of its half there. r24 batches asked for, r19 batches here, r17 jobs cleared, r27 how often nothing moved
    Part 'feeder' 'Group' {
        $script:k.Enter(); Imm 24 0; Imm 19 0; Imm 17 0; Imm 27 0
        Label 'tend'; Sum 25 24 19; Sum 25 25 17; Call 'pump'; Get 2 23 $w_.Given; IfMoreThan 2 0 'clear'; Put 1 23 ($w_.Descriptors + 64 * $d_.Small); Done 2 1; IfMoreThan 2 0 'give'; Goto 'clear'; Label 'give'; Tell; Imm 1 1; Keep 1 23 $w_.Given
        Label 'clear'; IfMoreThan 17 ($jobs - 1) 'tended'; Imm 7 4; And 1 17 15; Left 1 1 2; Put 2 26 $c_.Made; Sum 1 1 2; Get 2 1 0; IfMore 2 17 'clear_tile'; Goto 'not_yet'
        Label 'clear_tile'; Imm 7 8; Right 16 17 1; And 2 16 ($Places - 1); Times 9 2 $f.PlaceBytes; Put 3 18 $f.Planes; Sum 9 9 3; Left 2 2 2; Put 3 26 $c_.Places; Sum 2 2 3; Get 2 2 0; Right 3 16 ([int][Math]::Log2($Places)); Times 3 3 $fours; IfMore 3 2 'not_yet'
        Imm 7 12; Put 6 18 $f.Inner; Put 2 26 $c_.Blocks; IfMoreThan 16 ([OutCall]::Batches / 2 - 1) 'clear_second'; Goto 'clear_half'; Label 'clear_second'; Put 6 6 (3 * [OutCall]::PieceBytes); Mov 2 2 4; Label 'clear_half'; Get 2 2 0; IfMoreThan 2 ($fours - 1) 'clear_codes'; Goto 'not_yet'
        Label 'clear_codes'; And 8 17 15; Left 8 8 4; Put 2 26 $c_.Next; Sum 8 8 2; And 3 17 ($Bytes - 1); Times 1 3 ([OutCall]::TileBytes); Put 2 18 $f.Bytes; Sum 1 1 2; Keep 1 8 0; Times 1 3 ([OutCall]::Tables); Put 2 18 $f.Tables; Sum 1 1 2; Keep 1 8 12
        And 3 17 1; Times 3 3 ([OutCall]::SumBytes / 2); Sum 9 9 3; Keep 9 8 4; Keep 6 8 8; Tell; Mov 17 17 1; Keep 17 23 $w_.Cleared; Goto 'clear'
        Label 'not_yet'; Keep 7 23 $w_.Why
        Label 'tended'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'fed_up'; IfMoreThan 17 ($jobs - 1) 'all_cleared'; Goto 'tend_on'; Label 'all_cleared'; IfMoreThan 19 ($jobs / 2 - 1) 'fed_up'
        Label 'tend_on'; Sum 1 24 19; Sum 1 1 17; Mov 27 27 1; IfMore 1 25 'moved'; Goto 'still'; Label 'moved'; Imm 27 0; Label 'still'
        if (!$Emulate -or $Stall) { Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_calm' }); Imm 7 98; Keep 7 23 $w_.Quit; Label 'calm' }; Breathe; Goto 'tend'
        Label 'fed_up'; $script:k.Leave()
    }
    # Weights as far ahead as there are places: one is free once both tiles of the batch that was there are bytes. And which batches are here, for the hands; only this thread looks at the descriptors.
    Part 'pump' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'weigh'; IfMoreThan 24 ($jobs / 2 - 1) 'weighed'; Mov 5 24 (-$Ring); Imm 14 0; $script:k.R3('gt', 0, 14, 5); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_ask_batch' })
        Left 5 5 1; Put 4 26 $c_.Made; And 3 5 15; Left 3 3 2; Sum 3 3 4; Get 1 3 0; IfMore 1 5 'one_gone'; Goto 'weighed'; Label 'one_gone'; Get 1 3 4; Mov 5 5 1; IfMore 1 5 'ask_batch'; Goto 'weighed'
        Label 'ask_batch'; Imm 3 (2 * [OutCall]::JobBytes)
        Get 10 23 $w_.AskAt; Sum 5 10 3; Keep 5 23 $w_.AskAt; And 5 24 ($Ring - 1); Times 11 5 $f.RingBytes; Sum 11 11 18; And 5 24 ($d_.Tiles - 1); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'weigh'
        Label 'weighed'; IfMore 24 19 'awaited'; $script:k.Op('dealloc-return'); Label 'awaited'; And 5 19 ($d_.Tiles - 1); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'arrived'; $script:k.Op('dealloc-return'); Label 'arrived'; Mov 19 19 1; Tell; Keep 19 26 $c_.Arrived; Goto 'weighed'
    }
    # 16 rows of 1,024: the transform in 16 bits. The codes' order within 128 is ShortKernels::Column's, and the weights have it too. r0 the first row, int32   r2 where its rows stand in the first tile   r3 steps   r4 what 1 is worth in each row
    Part 'codes_1024' 'Group' {
        $script:k.Enter(); Mov 24 0; Mov 26 2; Mov 27 3; Mov 17 4; Imm 16 0
        Label 'halves'; Mov 0 24; Get 1 17 0; Mov 2 27; And 3 16 3; Left 3 3 10; Near 4 $fast_.Codes; Sum 3 3 4; Near 4 $fast_.Turned; Put 5 21 ([OutCall]::Short); Call 'row_short'; And 1 16 3; IfIs 1 3 'halves_tile'; Goto 'halves_on'
        Label 'halves_tile'; Near 0 $fast_.Codes; Mov 1 26; Imm 2 8; Imm 3 1024; Call 'tile_codes'; Mov 26 26 128; Label 'halves_on'; Put 24 24 4096; Mov 17 17 4; Mov 27 27 4; Mov 16 16 1; IfMoreThan 16 15 'halves_done'; Goto 'halves'; Label 'halves_done'; $script:k.Leave()
    }
    Add-DigestParts
    if ($Emulate) {
        Add-StandParts
        # the matrix unit's stand-in for bytes, as Add-LongStandParts': 16 times four rows of 32 int32 at 128 behind $longAt
        Part 'byte_zero' 'Group' { Put 1 23 ($longAt + 128); Imm 2 64; $script:k.R3('vxor', 0, 0, 0); $script:k.Loop(0, 2, 'byte_clear'); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; $script:k.Op('endloop0'); $script:k.Op('return') }
        Part 'byte_set' 'Group' {
            Put 3 23 ($longAt + 128); Mov 5 10; Imm 4 0x80808080L; $script:k.R2('vsplat', 31, 4); Imm 10 7; Imm 13 0x01010101; Imm 4 16; $script:k.Loop(1, 4, 'byte_rows')
            foreach ($r in 0..3) { $script:k.Load('vload', (8 + $r), 3, (128 * $r)) }; Mov 1 12; Mov 2 5; Imm 4 4; $script:k.R3('vxor', 24, 24, 24); $script:k.Loop(0, 4, 'byte_blocks'); $script:k.Load('vload', 16, 2, 0); $script:k.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13)
            foreach ($i in 0..7) { $script:k.Load('vload', 16, 1, 128 * $i); $script:k.R3('vand', 17, 16, 31); $script:k.R3('vlsr-uw', 18, 17, 10); $script:k.R3('vsub-w', 17, 17, 18); $script:k.R3('vxor', 16, 16, 17); $script:k.R3('vxor', 16, 16, 31); foreach ($r in 0..3) { Get 11 2 (32 * $r + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }; Put 1 1 1024; Put 2 2 2048; $script:k.Op('endloop0')
            # less 128 times the codes' sum, which the weights' 128 added: eight lanes a row
            Put 1 23 $standAt; $script:k.Store('vstore', 24, 1, 0); foreach ($r in 0..3) { Get 2 1 (32 * $r); foreach ($i in 1..7) { Get 6 1 (32 * $r + 4 * $i); Sum 2 2 6 }; Left 2 2 7; $script:k.R2('vsplat', 16, 2); $script:k.R3('vsub-w', (8 + $r), (8 + $r), 16); $script:k.Store('vstore', (8 + $r), 3, (128 * $r)) }
            Mov 3 3 512; Mov 5 5 128; $script:k.Op('endloop1'); $script:k.Op('return')
        }
        # a readout by the table that comes next: (sum + offset) (1,024 + m) >> (34 - e), its low byte, or at most 255 and at least 0 for the second plane. v6 what m adds to, v7 the places less 11
        Part 'byte_out' 'Group' {
            $script:k.Enter(); Put 16 23 $longAt; Imm 17 0; Imm 10 1023; $script:k.R2('vsplat', 20, 10); Imm 10 1024; $script:k.R2('vsplat', 21, 10); Imm 10 23; $script:k.R2('vsplat', 22, 10); Imm 10 2047; $script:k.R2('vsplat', 23, 10); Imm 10 255; $script:k.R2('vsplat', 24, 10); $script:k.R3('vxor', 25, 25, 25)
            Label 'plane'; Get 1 16 28; Put 2 1 2048; Keep 2 16 28; Get 2 16 40; Mov 4 2 256; Keep 4 16 40; $script:k.Load('vload', 6, 2, 0); $script:k.Load('vload', 5, 2, 128); Imm 4 10; $script:k.R3('vlsr-uw', 7, 6, 4); $script:k.R3('vsub-w', 7, 22, 7); $script:k.R3('vand', 6, 6, 20); $script:k.R3('vor', 6, 6, 21)
            Put 3 23 ($longAt + 128); Imm 5 11; Imm 6 8; Imm 8 16; Imm 9 16; $script:k.Loop(0, 9, 'plane_rows')
            foreach ($r in 0..3) {
                $script:k.Load('vload', 0, 3, (128 * $r)); $script:k.R3('vadd-w', 0, 0, 5); $script:k.R3('vand', 1, 0, 23); $script:k.R3('vasr-w', 0, 0, 5); $script:k.R3('vmpyie-w-uh', 0, 0, 6); $script:k.R3('vmpyie-w-uh', 1, 1, 6); $script:k.R3('vlsr-uw', 1, 1, 5); $script:k.R3('vadd-w', 0, 0, 1); $script:k.R3('vasr-wv', 0, 0, 7)
                $script:k.R3('vmax-w', 1, 0, 25); $script:k.R3('vmin-w', 1, 1, 24); $script:k.R3('vand', 0, 0, 24); IfMoreThan 17 0 "kept$r"; Goto "cut$r"; Label "kept$r"; $script:k.R3('vor', 0, 1, 1); Label "cut$r"
                if ($r -eq 0) { $script:k.R3('vor', 2, 0, 0) } else { Imm 10 (8 * $r); $script:k.R3('vasl-w', 0, 0, 10); $script:k.R3('vor', 2, 2, 0) }
            }
            $script:k.Store('vstore', 2, 1, 0); Mov 1 1 128; Mov 3 3 512; $script:k.Op('endloop0'); Mov 17 17 1; IfMoreThan 17 1 'planes_done'; Goto 'plane'; Label 'planes_done'; $script:k.Leave()
        }
    }
    $script:parts.Add(@{ Name = 'make'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_make' }) + [UnpackKernels]::Unpack('make') })
    foreach ($one in @('row_short', 'RowShort', 'Short'), @('tile_codes', 'TileCodes', 'Head'), @('whole', 'Whole', 'Half')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + ([type]"$($one[2])Kernels")::($one[1])($one[0]) }) }
    $script:parts.Add(@{ Name = 'add_three'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_add_three' }) + [HalfKernels]::Add('add_three', 3, 2, 20480) })
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-OutOutput $Groups) + ($Emulate ? 16384 : 0); VtcmUsed = $f.End }
}
