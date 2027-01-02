# The ternary matrices before a recurrent layer's recurrence, as one line of work: queries, keys and values (10,240 outputs) with their filter down the rows and SiLU, the gate z (6,144) with its SiLU, and the two small
# matrices for fade and rate (48 each), for 64, 128 or 192 rows. README.md. The form is ../bonsai-feed/Line.Program.ps1's: copies bring 2-bit weights, hands turn them into bytes with the scales inside, the matrix unit adds up
# whole rows and does nothing else, a feeder asks for copies and says what the unit may begin, four hands take what is ready.
# Dot-source it where PSC's HexagonExecution faculty and its kernels (Rows, Folds, Heads, Sums, Unpack, Loops, Taps) are loaded.
#
# A tile is 32 outputs by 40 sets of 128 inputs. Tiles 0 to 2 are fade and rate, whose weights come as bytes. Then 16 key heads, 32 tiles each: its queries and its keys (4 and 4), its three value heads (12), their gates (12). So with
# m = tile + 29 the block is m / 32 (0 for fade and rate), and m % 32 says which eighth of the block, 128 columns, and which 32 of those.
class TablesCall {
    static [int] $Magic = 0x4C425452; static [int] $XBytes = 1310720; static [int] $CodeBytes = 327680; static [int] $Tiles = 515; static [int] $Blocks = 17; static [int] $KeptBytes = 122880; static [int] $BlockBytes = 262144; static [int] $Digests = 5
    # what is given: small tables; fade's and rate's tiles as bytes, each with its coefficients; then pairs of tiles: 2-bit weights, scales, coefficients (C, Z and the four taps, a vector each)
    static [int] $Numbers = 0; static [int] $Silu = 128; static [int] $Masks = 512; static [int] $Columns = 768; static [int] $Gains = 1536; static [int] $SmallBytes = 12288; static [int] $Dense = 12288; static [int] $TileBytes = 163840; static [int] $Coefs = 768
    static [int] $Stream = 507904; static [int] $Codes = 40960; static [int] $Scales = 1280; static [int] $PairBytes = 86016
    static [int] $Recur = 22528000
    static [int] Given() { return [TablesCall]::Recur + 31872 }
    # The recurrence's rooms stand where x does, and the matrix unit reads them. Each of its tiles starts on a 2,048-byte line and no read's 4,096-byte window passes a 4 MB page
    # of fast memory, so x starts on a 4,096-byte line, or on the next page where its 1,310,720 bytes a group would reach over one. Left where the map puts it, 256 bytes off,
    # the phone stopped on the first tile that stood over the 4 MB line (recurone, Jan 2). QEMU's stand-in takes any address.
    static [void] Align([hashtable] $m, [int] $groups) {
        [int] $page = 4194304; [int] $bytes = $groups * [TablesCall]::XBytes; [int] $at = ([int] $m.X + 4095) -band -4096; [int] $end = $at + $bytes - 1
        if (($at -shr 22) -ne ($end -shr 22)) { $at = (($at -shr 22) + 1) * $page }
        $m.X = $at; $m.Work = $at + $bytes; $m.End = [int] $m.Work + 4 * [int] $m.WorkBytes
    }
    # Fast memory for $groups of 64 rows, $places for sums, $bytes for tiles as bytes, $ring for pairs of 2-bit tiles and $slots for blocks of finished rows, all powers of two
    static [hashtable] Map([int] $groups, [int] $places, [int] $bytes, [int] $ring, [int] $slots) {
        [hashtable] $m = @{ Ring = 0; PlaceBytes = 6144 * $groups; RecordBytes = 768 + 8192 * $groups; SlotBytes = [TablesCall]::BlockBytes * $groups; WorkBytes = 40960 }; [int] $at = $ring * [TablesCall]::PairBytes
        $m.Bytes = $at; $at += $bytes * [TablesCall]::TileBytes; $m.Planes = $at; $at += $places * $m.PlaceBytes; $m.Codes = $at; $at += $groups * [TablesCall]::CodeBytes; $m.Small = $at; $at += [TablesCall]::SmallBytes; $m.Coefs = $at; $at += $places * [TablesCall]::Coefs
        $m.Records = $at; $at += 3 * $m.RecordBytes; $m.Kept = $at; $at += [TablesCall]::KeptBytes; $m.Slots = $at; $at += $slots * $m.SlotBytes; $m.X = $at; $at += $groups * [TablesCall]::XBytes; $m.Work = $at; $at += 4 * $m.WorkBytes; $m.End = $at; return $m
    }
}
function Get-TablesStacks([int]$n) { 131072 + 8192 * $n }
function Get-TablesOutput { (Get-TablesStacks 7) + 16384 + 4096 + 4096 }

function New-TablesSteps([switch]$Emulate, [ValidateRange(1, 3)][int]$Groups = 1, [ValidateSet(16, 32)][int]$Places = 32, [ValidateSet(4, 8)][int]$Bytes = 8, [ValidateSet(2, 4)][int]$Ring = 4, [ValidateSet(2, 4)][int]$Slots = 4, [switch]$Recurrence, [switch]$Touch, [switch]$Stall, [switch]$Late, [long]$VtcmBytes = 8388608) {
    $f = [TablesCall]::Map($Groups, $Places, $Bytes, $Ring, $Slots); if ($Recurrence) { [TablesCall]::Align($f, $Groups) }; if ($f.End -gt $VtcmBytes) { throw "$Groups times 64 rows, $Places places, $Bytes tiles, $Ring pairs and $Slots blocks take $($f.End) bytes of fast memory." }
    $tiles = [TablesCall]::Tiles; $fours = 4 * $Groups; $rooms = Get-TablesStacks 7; $share = $rooms + 16384; $steps_ = $share + 4096; $standAt = Get-TablesStacks 6; $valuesAt = Get-TablesOutput; $longAt = $valuesAt + ($Recurrence ? 1572864 * $Groups + 1572864 : [TablesCall]::Blocks * $f.SlotBytes); $halfAt = $longAt + 16384; $bits = { param($n) [int][Math]::Log2($n) }
    $w_ = @{ Ticks = 1024; Quit = 176; Layer = 180; Unit = 184; Started = 256; Tail = 260; Head = 264; Finish = 268; Ahead = 272; Wants = 392; KeptUnit = 396; AskAt = 424; Ends = 440; Stood = 444; Multiplied = 512; Given = 640; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Fed = 1984; Why = 448; Input = 464; Cleared = 704; Descriptors = 2048 }
    # counters that several threads raise, $share bytes into the output: tickets for the first codes, tiles to make and to finish, blocks to use; pairs that are here; sets of 16 rows with codes; then for each place the tile that is there as bytes, and how
    # often its sums were taken; for each block its finished tiles; for each slot how often it was used; whether the rows' factors are there; and what the unit needs for 16 tiles
    $c_ = @{ First = 0; Make = 128; Finish = 256; Use = 384; Arrived = 512; Coded = 640; Made = 768; Places = 896; Done = 1024; Used = 1152; Scaled = 1280; Faded = 1408; Ended = 1536; Asks = 1664; Next = 3072 }
    $d_ = @{ Tiles = 2 * $Ring; X = 2 * $Ring; Small = 2 * $Ring + $Groups; Kept = 2 * $Ring + $Groups + 1; Dense = 2 * $Ring + $Groups + 2 }
    $h_ = @{ Times = 0; Record = 384; General = 640; Digest = 1920; Limit = 2048; Stack = 2052; Base = 2056; Began = 2060; Look = 2068; Ahead = 2072 }; $fast_ = @{ Turned = 0; Codes = 20480 }; $number = @{ Gains = 0; One = 4; Taps = 16; Unit = 20 }
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    . "$PSScriptRoot/../bonsai-attention/AttentionCall.Steps.ps1"; if ($Recurrence) { . "$PSScriptRoot/Recurrence.Steps.ps1" }
    function And([int]$d, [int]$a, [int]$v) { Imm 14 $v; $script:k.R3('and', $d, $a, 14) }
    function Right([int]$d, [int]$a, [int]$n) { $script:k.I('lsr-i', $d, $a, $n) }
    function Bump([int]$offset) { Put 0 26 $offset; Call 'bump' }
    # r{d} = the address of word r{n} of a counter's list
    function Word([int]$d, [int]$n, [int]$list) { Left $d $n 2; Put 15 26 $list; Sum $d $d 15 }

    # ======== the first thread. r18 fast memory, r20 input, r21 what was given, r23 record, r26 the counters
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0); Put 26 23 $share
    Imm 0 0; foreach ($o in @(44; 0..9 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Given, $w_.Fed, $w_.Why, $w_.Cleared; 0..3 | ForEach-Object { foreach ($o in 12, 16, 20, 24) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    Mov 1 26; Imm 2 1024; $script:k.Loop(0, 2, 'wipe'); Keep 0 1 0; Mov 1 1 4; $script:k.Op('endloop0'); Imm 0 3; Put 1 26 $c_.Make; Keep 0 1 0
    Put 1 20 ($Groups * [TablesCall]::XBytes); foreach ($one in @(4, 'Wants'), @(8, 'Layer'), @(16, 'KeptUnit')) { Get 3 1 $one[0]; Keep 3 23 $w_[$one[1]] }; Get 5 1 12; IfMoreThan 5 0 'told'; Imm 5 4; Label 'told'; Keep 5 23 $w_.Ahead
    Put 21 21 4096; Get 5 21 ([TablesCall]::Numbers + 124); IfIs 5 ([TablesCall]::Magic) 'known'; Imm 0 3; Keep 0 23 44; $script:k.Leave(); Label 'known'
    if ($Recurrence) { Keep 20 23 $w_.Input }
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-TablesStacks 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    Lock $false
    foreach ($w in 0..4) {
        $top = $w -eq 4 ? 6 : $w + 1; $begin = $w -eq 4 ? 'feeder_' : 'hand'; Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; if ($w -eq 4) { Keep 20 7 12 } else { Imm 1 $w; Keep 1 7 12 }
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-TablesStacks $top); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto $begin; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-TablesStacks $top) - 8192); Keep 5 1 28; Tell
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
    foreach ($g in 0..($Groups - 1)) { Send ($d_.X + $g) { Put 10 20 ($g * [TablesCall]::XBytes) } { Put 11 18 ($f.X + $g * [TablesCall]::XBytes) } ([TablesCall]::XBytes) }
    Send $d_.Small { Mov 10 21 } { Put 11 18 $f.Small } ([TablesCall]::SmallBytes); Send $d_.Kept { Put 10 20 ($Groups * [TablesCall]::XBytes + 128) } { Put 11 18 $f.Kept } ([TablesCall]::KeptBytes)
    foreach ($t in 0..2) {
        $from_ = [TablesCall]::Dense + $t * ([TablesCall]::TileBytes + [TablesCall]::Coefs); Send ($d_.Dense + 2 * $t) { Put 10 21 ($from_ + [TablesCall]::TileBytes) } { Put 11 18 ($f.Coefs + $t * [TablesCall]::Coefs) } ([TablesCall]::Coefs)
        Send ($d_.Dense + 2 * $t + 1) { Put 10 21 $from_ } { Put 11 18 ($f.Bytes + $t * [TablesCall]::TileBytes) } ([TablesCall]::TileBytes)
    }
    Put 1 21 ([TablesCall]::Stream); Keep 1 23 $w_.AskAt; Call 'feeder'
    if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; Tell; Imm 1 1; Keep 1 23 $w_.Fed; if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== a hand. r18 fast memory, r19 its room, r21 given, r22 its words (12 gone; ticks 16 making tiles, 20 finishing them, 24 using blocks), r23 record, r26 the counters
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 4; Get 23 16 8; Get 20 16 12; Put 26 23 $share
    Left 1 20 12; Put 19 23 $rooms; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Times 2 20 $f.WorkBytes; Put 3 18 $f.Work; Sum 2 2 3; Keep 2 1 8
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    Call 'line_start'; Call 'line'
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
    function Near([int]$d, [long]$offset) { Get 14 19 $h_.Base; Put $d 14 $offset }
    function Number([int]$d, [int]$offset) { Put 15 21 ([TablesCall]::Numbers + $offset); Get $d 15 0 }
    # x to the norm's codes, 16 rows at a time; the hand that makes the last ones also makes the rows' factors for the three kinds of tiles
    Part 'line_start' 'Group' {
        $script:k.Enter(); Label 'starting'; Bump $c_.First; Mov 25 1 -1; IfMoreThan 25 ($fours - 1) 'started'; Right 24 25 2; And 20 25 3
        Imm 2 ([BitConverter]::SingleToInt32Bits([float][Math]::Pow(2, -20))); Put 4 19 $h_.General; foreach ($i in 0..15) { Keep 2 4 (4 * $i) }
        Times 14 25 327680; Put 0 18 $f.X; Sum 0 0 14; Put 1 18 ($f.Small + [TablesCall]::Gains); Times 14 24 ([TablesCall]::CodeBytes); Put 2 18 $f.Codes; Sum 2 2 14; Left 14 20 9; Sum 2 2 14; Put 3 23 $steps_; Left 14 25 6; Sum 3 3 14; Number 5 $number.Gains; Call 'codes_5120'
        Tell; Bump $c_.Coded; IfMoreThan 1 ($fours - 1) 'factors'; Goto 'starting'
        Label 'factors'; Imm 16 0; Put 17 18 $f.Records
        Label 'kind'; Put 1 18 ($f.Small + [TablesCall]::Silu); foreach ($q in 0..2) { $script:k.Load('vload', $q, 1, 128 * $q); $script:k.Store('vstore', $q, 17, 128 * $q) }
        Left 2 16 2; Put 15 21 ([TablesCall]::Numbers + $number.One); Sum 15 15 2; Get 1 15 0; Get 4 15 ($number.Unit - $number.One); Imm 3 0; Get 6 23 $w_.KeptUnit; IfMoreThan 16 0 'no_taps'; Number 3 $number.Taps; Label 'no_taps'
        Put 0 23 $steps_; Mov 2 17; Imm 5 (64 * $Groups); Call 'tap_scales'; IfMoreThan 16 0 'not_kept'; Keep 0 23 $w_.Unit; Label 'not_kept'; Put 17 17 $f.RecordBytes; Mov 16 16 1; IfMoreThan 16 2 'scaled'; Goto 'kind'
        Label 'scaled'; Tell; Imm 1 1; Put 2 26 $c_.Scaled; Keep 1 2 0; Goto 'starting'; Label 'started'; $script:k.Leave()
    }
    # What next? The matrix unit must not run dry, so first a tile, if fewer than the input's fourth word are ahead of it, the ones being made included; then a block whose rows are all there; then the oldest sums; then a tile if there is room
    Part 'line' 'Group' {
        $script:k.Enter(); Get 2 23 $w_.Ahead; Keep 2 19 $h_.Ahead; Label 'next'; Imm 27 0
        Label 'look'; Get 2 23 $w_.Multiplied; Get 3 26 $c_.Make; Get 1 19 $h_.Ahead; Sum 2 2 1; IfMore 2 3 'short'; Goto 'enough'; Label 'short'; Call 'make_one'; IfMoreThan 1 0 'made_one'
        Label 'enough'; Call 'use_one'; IfMoreThan 1 0 'used_one'; Call 'finish_one'; IfMoreThan 1 0 'finished_one'; Call 'make_one'; IfMoreThan 1 0 'made_one'
        Get 2 26 $c_.Use; IfMoreThan 2 ([TablesCall]::Blocks - 1) 'line_done'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'leave'
        if (!$Emulate -or $Stall) { Mov 27 27 1; Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_patient' }); Imm 7 99; Keep 7 23 $w_.Quit; Label 'patient' }; Breathe; Goto 'look'
        foreach ($one in @('made_one', 16), @('finished_one', 20), @('used_one', 24)) { Label $one[0]; Clock; Get 13 19 $h_.Began; $script:k.R3('sub', 12, 12, 13); Get 13 22 $one[1]; Sum 12 12 13; Keep 12 22 $one[1]; Goto 'next' }
        Label 'line_done'; $script:k.Leave()
    }
    # r1 above 0 if place r16 % $Places was emptied of the tile before r16 there. r2, r3, r14 and r15 are lost
    function Emptied([string]$no) { And 2 16 ($Places - 1); Word 2 2 $c_.Places; Get 2 2 0; Right 3 16 (& $bits $Places); IfMore 3 2 $no }
    # the next tile to bytes, if it is here and a place is free for it and for its coefficients: r1 = 1, otherwise 0
    Part 'make_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Make; IfMoreThan 16 ($tiles - 1) 'none_made'; Get 2 23 $w_.Multiplied; Mov 2 2 $Bytes; IfMore 2 16 'has_place'; Goto 'none_made'
        Label 'has_place'; Mov 17 16 -3; Right 17 17 1; Get 2 26 $c_.Arrived; IfMore 2 17 'has_come'; Goto 'none_made'; Label 'has_come'; Emptied 'none_made'; Put 0 26 $c_.Make; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'making'; Label 'none_made'; Imm 1 0; $script:k.Leave()
        Label 'making'; Clock; Keep 12 19 $h_.Began; And 1 17 ($Ring - 1); Times 24 1 ([TablesCall]::PairBytes); Sum 24 24 18; Mov 1 16 -3; And 1 1 1; Times 1 1 ([TablesCall]::PairBytes / 2); Sum 24 24 1
        Mov 0 24; Put 1 24 ([TablesCall]::Codes); And 3 16 ($Bytes - 1); Times 3 3 ([TablesCall]::TileBytes); Put 4 18 $f.Bytes; Sum 3 3 4; Put 2 18 ($f.Small + [TablesCall]::Masks); Imm 5 5; Call 'make'
        Put 1 24 ([TablesCall]::Codes + [TablesCall]::Scales); And 2 16 ($Places - 1); Times 2 2 ([TablesCall]::Coefs); Put 3 18 $f.Coefs; Sum 2 2 3; foreach ($q in 0..5) { $script:k.Load('vload', $q, 1, 128 * $q); $script:k.Store('vstore', $q, 2, 128 * $q) }
        Tell; And 1 16 15; Word 2 1 $c_.Made; Mov 1 16 1; Keep 1 2 0; Imm 1 1; $script:k.Leave()
    }
    # the oldest sums that nobody has, all rows of a tile, if the matrix unit is through with them and their block has a slot: r1 = 1, otherwise 0
    Part 'finish_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Finish; IfMoreThan 16 ($tiles - 1) 'none_finished'; Get 2 23 $w_.Multiplied; IfMore 2 16 'has_sums'; Goto 'none_finished'
        Label 'has_sums'; Get 2 26 $c_.Scaled; IfMoreThan 2 0 'has_factors'; Goto 'none_finished'; Label 'has_factors'; Mov 17 16 29; Right 24 17 5; And 25 17 31; And 2 24 ($Slots - 1); Word 2 2 $c_.Used; Get 2 2 0; Right 3 24 (& $bits $Slots); IfMore 3 2 'none_finished'
        Put 0 26 $c_.Finish; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'finishing'; Label 'none_finished'; Imm 1 0; $script:k.Leave()
        # r24 the block, r25 the tile in it, r27 its eighth, r17 its place
        Label 'finishing'; Clock; Keep 12 19 $h_.Began; And 17 16 ($Places - 1); Right 27 25 2; Times 0 17 $f.PlaceBytes; Put 1 18 $f.Planes; Sum 0 0 1; Times 1 17 ([TablesCall]::Coefs); Put 2 18 $f.Coefs; Sum 1 1 2
        And 3 24 ($Slots - 1); Times 3 3 $f.SlotBytes; Times 2 27 (32768 * $Groups); Sum 3 3 2; And 2 25 3; Left 2 2 7; Sum 3 3 2; Put 2 18 $f.Slots; Sum 3 3 2; Put 2 18 $f.Records; Imm 5 $Groups; Imm 6 (2048 * $Groups)
        IfMoreThan 24 0 'of_a_head'; Put 2 2 (2 * $f.RecordBytes); Call 'tile_plain'; Goto 'tile_done'
        Label 'of_a_head'; IfMoreThan 27 4 'of_a_gate'
        # which 32 of the 10,240 these are: queries, keys and three values of 128 stand 16 heads apart, the values three to a head
        Mov 7 24 -1; And 4 25 3; IfMoreThan 27 1 'of_a_value'; Left 7 7 2; Sum 4 4 7; Left 7 27 6; Sum 4 4 7; Goto 'of_known'; Label 'of_a_value'; Times 7 7 3; Sum 7 7 27; Mov 7 7 -2; Left 7 7 2; Sum 4 4 7; Mov 4 4 128
        Label 'of_known'; Times 4 4 384; Put 7 18 $f.Kept; Sum 4 4 7; Call 'tile_taps'; Goto 'tile_done'
        Label 'of_a_gate'; Put 2 2 $f.RecordBytes; Call 'tile_silu'
        Label 'tile_done'; Tell; Word 0 17 $c_.Places; Call 'bump'; Word 0 24 $c_.Done; Call 'bump'; Imm 1 1; $script:k.Leave()
    }
    # the oldest block whose rows are all there: here only its digest, and its rows to the output if the input asks for them. The recurrence is to take its place. r1 = 1, otherwise 0
    Part 'use_one' 'Group' {
        $script:k.Enter(); Get 16 26 $c_.Use; IfMoreThan 16 ([TablesCall]::Blocks - 1) 'none_used'; Word 2 16 $c_.Done; Get 2 2 0; Imm 3 32; IfMoreThan 16 0 'whole_block'; Imm 3 3; Label 'whole_block'; IfMore 3 2 'none_used'
        if ($Recurrence) { IfMoreThan 16 0 'of_heads'; Goto 'may_use'; Label 'of_heads'; Get 2 26 $c_.Faded; IfMoreThan 2 0 'may_use'; Goto 'none_used'; Label 'may_use' }
        Put 0 26 $c_.Use; Mov 2 16; Call 'claim'; IfMoreThan 1 0 'using'; Label 'none_used'; Imm 1 0; $script:k.Leave()
        Label 'using'; Clock; Keep 12 19 $h_.Began; And 17 16 ($Slots - 1); Times 24 17 $f.SlotBytes; Put 1 18 $f.Slots; Sum 24 24 1; Call 'digest_new'; Mov 0 24; Imm 1 1; Imm 2 ($f.SlotBytes / 128); Imm 3 0; IfMoreThan 16 0 'of_block'; Put 0 24 (7 * 32768 * $Groups + 128); Imm 1 (64 * $Groups); Imm 2 3; Imm 3 512
        Label 'of_block'; Call 'digest'; Right 0 16 2; And 20 16 3; Call 'digest_out'
        if ($Recurrence) { Mov 1 24; IfMoreThan 16 0 'heads'; Mov 0 24; Call 'rc_first'; Goto 'no_values'; Label 'heads'; Mov 0 16 -1; Call 'rc_head'; Label 'no_values' }
        else { Get 1 23 $w_.Wants; IfMoreThan 1 1 'values'; Goto 'no_values'; Label 'values'; Times 2 16 $f.SlotBytes; Put 1 23 $valuesAt; Sum 1 1 2; Mov 2 24; Imm 3 ($f.SlotBytes / 128); $script:k.Loop(0, 3, 'values_out'); $script:k.Load('vload', 0, 2, 0); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; Mov 2 2 128; $script:k.Op('endloop0'); Label 'no_values' }
        # with the last one also the three rows that the next block of rows needs
        IfIs 16 ([TablesCall]::Blocks - 1) 'kept_out'; Goto 'used'; Label 'kept_out'; Call 'digest_new'; Put 24 18 $f.Kept; Mov 0 24; Imm 1 1; Imm 2 ([TablesCall]::KeptBytes / 128); Imm 3 0; Call 'digest'; Imm 0 4; Imm 20 1; Call 'digest_out'
        Put 1 23 8192; Mov 2 24; Imm 3 ([TablesCall]::KeptBytes / 128); $script:k.Loop(0, 3, 'kept_row'); $script:k.Load('vload', 0, 2, 0); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; Mov 2 2 128; $script:k.Op('endloop0')
        Label 'used'; Tell; Word 0 17 $c_.Used; Call 'bump'; Imm 1 1; $script:k.Leave()
    }
    # A tile for all rows: r12 its bytes, r9 its place for sums. Of a place the low bytes of all rows stand first, then the middle ones, then the high ones
    function ByteTile {
        if ($Emulate) {
            Put 7 23 $longAt; Keep 12 7 0; Keep 9 7 4; Call 'settle'
            foreach ($g in 0..($Groups - 1)) {
                Put 7 23 $longAt; Get 1 7 0; Keep 1 7 24; Get 1 7 4; Put 1 1 (2048 * $g); Keep 1 7 28; Put 1 18 ($f.Codes + $g * [TablesCall]::CodeBytes); Keep 1 7 32; Imm 1 40; Keep 1 7 36; Call 'byte_zero'
                Label "byte_set$g"; Put 7 23 $longAt; Get 10 7 32; Get 12 7 24; Call 'byte_set'; Put 7 23 $longAt; Get 1 7 32; Put 1 1 8192; Keep 1 7 32; Get 1 7 24; Put 1 1 4096; Keep 1 7 24; Get 1 7 36; Mov 1 1 -1; Keep 1 7 36; IfMoreThan 1 0 "byte_set$g"; Call 'byte_out'
            }; Put 7 23 $longAt; Get 9 7 4; Put 9 9 $f.PlaceBytes; return
        }
        # Written as weight.n; New-TablesLibrary.ps1 makes weight.sm of it. Every step of an address stands in the packet of the instruction that used it
        function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
        function Adds([int]$count, [string]$name) { $script:k.Loop(0, $count, $name); foreach ($b in 0..7) { With 10 2048; With 12 1024; $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++ }; $script:k.Op('endloop0') }
        function Read { foreach ($one in @('mxmem-after-retain-ub', 15, (2048 * $Groups)), @('mxmem-after-retain-ub', 8, (2048 * $Groups)), @('mxmem-after-ub', 7, 2048)) { With 9 $one[2]; $script:k.Steps.Add(@{ Op = $one[0]; s = 9; t = 28 }); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = $one[1] }) } }
        # eight sets, then the tile before is told, and the rest; the other groups' rows; r9 ends behind the last place written
        Mov 4 12; Mov 3 9; Mov 10 27; Imm 0 4; Adds 0 'byte_first'; Get 1 23 $w_.Ends; Get 0 1 -2048; Get 0 1 -4096; Tell; Keep 16 23 $w_.Multiplied; Imm 0 16; Adds 0 'byte_rest'; Read
        for ($g = 1; $g -lt $Groups; $g++) { Mov 3 3 2048; Mov 9 3; Mov 12 4; Mov 10 (19 + $g); Imm 0 20; Adds 0 "byte_adds$g"; Read }
    }
    # what stays in registers from tile to tile; whatever waits takes some of them
    function Constants { if (!$Emulate) { Imm 11 31; Imm 13 896; Imm 28 0; Put 7 18 ($f.Small + [TablesCall]::Columns); Mov 15 7 256; Mov 8 7 512; Put 27 18 $f.Codes; for ($g = 1; $g -lt $Groups; $g++) { Put (19 + $g) 18 ($f.Codes + $g * [TablesCall]::CodeBytes) } } }
    # The matrix unit's tiles. r16 tiles done, r19 tiles that the feeder has cleared, as last seen. That a tile's sums are there is told while the next one runs; before the thread waits, it tells. Waits are timed by what was missing
    Part 'matrix' 'Group' {
        $script:k.Enter(); Imm 16 0; Imm 19 0; Put 1 18 ($f.Planes + 4096); Keep 1 23 $w_.Ends; Constants; if (!$Emulate) { $script:k.Op('mxclracc'); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }) }
        Label 'job'; if ($Recurrence) { Asked 'serving' }; IfMore 19 16 'cleared'; Get 19 23 $w_.Cleared; IfMore 19 16 'cleared'
        Since; Call 'settle'; Get 17 23 $w_.Why; Wait { param($to) if ($Recurrence) { Asked $to }; Get 19 23 $w_.Cleared; IfMore 19 16 $to } 'stopped'; Clock; Keep 12 23 500; Get 13 23 412; $script:k.R3('sub', 12, 12, 13); Sum 14 17 23; Get 13 14 $w_.Ticks; Sum 12 12 13; Keep 12 14 $w_.Ticks; Constants; if ($Recurrence) { Goto 'job' }
        Label 'cleared'; And 1 16 15; Left 1 1 3; Put 2 26 $c_.Next; Sum 1 1 2; Get 12 1 0; Get 9 1 4
        ByteTile; Keep 9 23 $w_.Ends; Mov 16 16 1; IfMoreThan 16 ($tiles - 1) 'last'; Goto 'job'; Label 'last'; Since; Call 'settle'
        # what the hands still ask for, until every head is through
        if ($Recurrence) { Goto 'rest'; Label 'serving'; Call 'serve'; Constants; if (!$Emulate) { $script:k.Op('mxclracc'); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }) }; IfMoreThan 16 ($tiles - 1) 'rest'; Goto 'job'; Label 'rest'; Wait { param($to) Asked $to; Get 2 26 $c_.Ended; IfMoreThan 2 ([TablesCall]::Blocks - 2) $to } 'stopped'; Get 2 26 $c_.Ended; IfMoreThan 2 ([TablesCall]::Blocks - 2) 'stopped'; Goto 'serving' }
        Label 'stopped'; $script:k.Leave()
    }
    # Copies, and the tiles that may begin: a tile must be bytes, its place for sums empty, and the codes there. r24 pairs asked for, r19 pairs here, r17 tiles cleared, r22 what is still to be told (1 the hands may start, 2 fade and rate are here), r27 how often nothing moved
    Part 'feeder' 'Group' {
        $script:k.Enter(); Imm 24 0; Imm 19 0; Imm 17 0; Imm 27 0; Imm 22 0
        Label 'tend'; Sum 25 24 19; Sum 25 25 17; Call 'pump'; IfMoreThan 22 1 'clear'; IfMoreThan 22 0 'dense'
        Put 1 23 ($w_.Descriptors + 64 * $d_.Small); Done 2 1; IfMoreThan 2 0 'give'; Goto 'clear'; Label 'give'; Tell; Imm 1 1; Keep 1 23 $w_.Given; Imm 22 1; Goto 'clear'
        Label 'dense'; Put 1 23 ($w_.Descriptors + 64 * ($d_.Dense + 5)); Done 2 1; IfMoreThan 2 0 'dense_here'; Goto 'clear'; Label 'dense_here'; Tell; Put 1 26 $c_.Made; foreach ($t in 1..3) { Imm 2 $t; Keep 2 1 (4 * $t - 4) }; Imm 22 2
        Label 'clear'; IfMoreThan 17 ($tiles - 1) 'tended'; Mov 16 17; Imm 7 4; And 1 16 15; Word 1 1 $c_.Made; Get 2 1 0; IfMore 2 16 'clear_tile'; Goto 'not_yet'
        Label 'clear_tile'; Imm 7 8; Emptied 'not_yet'; Imm 7 12; Get 2 26 $c_.Coded; IfMoreThan 2 ($fours - 1) 'clear_codes'; Goto 'not_yet'
        Label 'clear_codes'; And 8 16 15; Left 8 8 3; Put 2 26 $c_.Next; Sum 8 8 2; And 1 16 ($Bytes - 1); Times 1 1 ([TablesCall]::TileBytes); Put 2 18 $f.Bytes; Sum 1 1 2; Keep 1 8 0; And 1 16 ($Places - 1); Times 1 1 $f.PlaceBytes; Put 2 18 $f.Planes; Sum 1 1 2; Keep 1 8 4; Tell; Mov 17 17 1; Keep 17 23 $w_.Cleared; Goto 'clear'
        Label 'not_yet'; Keep 7 23 $w_.Why
        Label 'tended'; Get 7 23 $w_.Quit; IfMoreThan 7 0 'fed_up'; IfMoreThan 17 ($tiles - 1) 'fed_up'; Sum 1 24 19; Sum 1 1 17; Mov 27 27 1; IfMore 1 25 'moved'; Goto 'still'; Label 'moved'; Imm 27 0; Label 'still'
        if (!$Emulate -or $Stall) { Imm 14 ($Stall ? 300000 : 33554432); $script:k.R3('gt', 0, 14, 27); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_calm' }); Imm 7 98; Keep 7 23 $w_.Quit; Label 'calm' }; Breathe; Goto 'tend'
        Label 'fed_up'; $script:k.Leave()
    }
    # Weights as far ahead as there are places: one is free once both tiles of the pair that was there are bytes. And which pairs are here, for the hands; only this thread looks at the descriptors
    Part 'pump' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'weigh'; IfMoreThan 24 255 'weighed'; Mov 5 24 (-$Ring); Imm 14 0; $script:k.R3('gt', 0, 14, 5); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_ask_pair' })
        Left 5 5 1; foreach ($n in 3, 4) { Mov 4 5 $n; And 3 4 15; Word 3 3 $c_.Made; Get 1 3 0; IfMore 1 4 "one_gone$n"; Goto 'weighed'; Label "one_gone$n" }
        Label 'ask_pair'; Get 10 23 $w_.AskAt; Imm 3 ([TablesCall]::PairBytes); Sum 5 10 3; Keep 5 23 $w_.AskAt; And 5 24 ($Ring - 1); Times 11 5 ([TablesCall]::PairBytes); Sum 11 11 18; And 5 24 ($d_.Tiles - 1); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'weigh'
        Label 'weighed'; IfMore 24 19 'awaited'; $script:k.Op('dealloc-return'); Label 'awaited'; And 5 19 ($d_.Tiles - 1); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'arrived'; $script:k.Op('dealloc-return'); Label 'arrived'; Mov 19 19 1; Tell; Keep 19 26 $c_.Arrived; Goto 'weighed'
    }
    # 16 rows of x to the matrix unit's codes, as in ../bonsai-feed/Line.Program.ps1. r0 the first of them, int32   r1 gains   r2 where its rows stand in the first tile   r3 steps   r4 what 1 is worth in each row   r5 the gains' top
    Part 'codes_5120' 'Plain' {
        $script:k.Enter(); Mov 24 0; Mov 25 1; Mov 26 2; Mov 27 3; Mov 17 4; Put 2 19 $h_.Times; Imm 1 80; Keep 1 2 0; $script:k.Float(1, 1e-6); Keep 1 2 8; $script:k.Float(1, 1 / 5120); Keep 1 2 12; Keep 5 2 16; Imm 1 1; Keep 1 2 20
        Put 3 19 $h_.Record; Imm 1 40; Keep 1 3 0; Mov 1 2 24; Keep 1 3 4; Imm 16 0
        Label 'row'; Get 1 17 0; Put 2 19 $h_.Times; Keep 1 2 4; Put 5 19 $h_.Record; Keep 27 5 8; Mov 0 24; Mov 1 25; Near 3 $fast_.Turned; Imm 4 3; $script:k.R3('and', 4, 16, 4); Times 4 4 5120; Near 6 $fast_.Codes; Sum 4 4 6; Call 'row_through'
        Imm 1 3; $script:k.R3('and', 1, 16, 1); IfIs 1 3 'row_tile'; Goto 'row_on'; Label 'row_tile'; Near 0 $fast_.Codes; Mov 1 26; Imm 2 40; Imm 3 5120; Call 'tile_codes'; Mov 26 26 128
        Label 'row_on'; Put 24 24 20480; Mov 17 17 4; Mov 27 27 4; Mov 16 16 1; IfMoreThan 16 15 'rows_done'; Goto 'row'; Label 'rows_done'; $script:k.Leave()
    }
    Add-DigestParts; if ($Recurrence) { Add-RecurrenceParts }
    if ($Emulate) {
        Add-StandParts
        # the matrix unit's stand-in for bytes, as the line's: 16 times four rows of 32 int32 at 128 behind $longAt
        Part 'byte_zero' 'Group' { Put 1 23 ($longAt + 128); Imm 2 64; $script:k.R3('vxor', 0, 0, 0); $script:k.Loop(0, 2, 'byte_clear'); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; $script:k.Op('endloop0'); $script:k.Op('return') }
        Part 'byte_set' 'Group' {
            Put 3 23 ($longAt + 128); Mov 5 10; Imm 4 0x80808080L; $script:k.R2('vsplat', 31, 4); Imm 10 7; Imm 13 0x01010101; Imm 4 16; $script:k.Loop(1, 4, 'byte_rows')
            foreach ($r in 0..3) { $script:k.Load('vload', (8 + $r), 3, (128 * $r)) }; Mov 1 12; Mov 2 5; Imm 4 4; $script:k.R3('vxor', 24, 24, 24); $script:k.Loop(0, 4, 'byte_blocks'); $script:k.Load('vload', 16, 2, 0); $script:k.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13)
            foreach ($i in 0..7) { $script:k.Load('vload', 16, 1, 128 * $i); $script:k.R3('vand', 17, 16, 31); $script:k.R3('vlsr-uw', 18, 17, 10); $script:k.R3('vsub-w', 17, 17, 18); $script:k.R3('vxor', 16, 16, 17); $script:k.R3('vxor', 16, 16, 31); foreach ($r in 0..3) { Get 11 2 (32 * $r + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }; Put 1 1 1024; Put 2 2 2048; $script:k.Op('endloop0')
            # less 128 times the codes' sum, which the weights' 128 added: eight lanes a row
            Put 1 23 $standAt; $script:k.Store('vstore', 24, 1, 0); foreach ($r in 0..3) { Get 2 1 (32 * $r); foreach ($i in 1..7) { Get 6 1 (32 * $r + 4 * $i); Sum 2 2 6 }; Left 2 2 7; $script:k.R2('vsplat', 16, 2); $script:k.R3('vsub-w', (8 + $r), (8 + $r), 16); $script:k.Store('vstore', (8 + $r), 3, (128 * $r)) }
            Mov 3 3 512; Mov 5 5 128; $script:k.Op('endloop1'); $script:k.Op('return')
        }
        Part 'byte_out' 'Group' {
            Put 5 23 $longAt; Get 1 5 28; Put 2 1 (2048 * $Groups); Put 4 1 (4096 * $Groups); Put 3 23 ($longAt + 128); Imm 7 4; Imm 6 16; $script:k.Loop(0, 6, 'byte_planes')
            foreach ($r in 0..3) { $script:k.Load('vload', $r, 3, (128 * $r)); $script:k.R3('vlsr-uw', $r, $r, 7) }; $script:k.R3('vshuffe-b', 4, 1, 0); $script:k.R3('vshuffo-b', 5, 1, 0); $script:k.R3('vshuffe-b', 6, 3, 2); $script:k.R3('vshuffo-b', 7, 3, 2)
            $script:k.R3('vshuffe-h', 8, 6, 4); $script:k.R3('vshuffe-h', 9, 7, 5); $script:k.R3('vshuffo-h', 10, 6, 4); $script:k.Store('vstore', 8, 1, 0); $script:k.Store('vstore', 9, 2, 0); $script:k.Store('vstore', 10, 4, 0); foreach ($p in 1, 2, 4) { Mov $p $p 128 }; Mov 3 3 512; $script:k.Op('endloop0'); $script:k.Op('return')
        }
    }
    $script:parts.Add(@{ Name = 'make'; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = 'call_make' }) + [UnpackKernels]::Unpack('make') })
    foreach ($one in @('row_through', 'RowThrough', 'Head'), @('tile_codes', 'TileCodes', 'Head'), @('tap_scales', 'Scales', 'Tap')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + ([type]"$($one[2])Kernels")::($one[1])($one[0]) }) }
    # loops whose turns overlap stand in packets already
    foreach ($one in @('tile_taps', $true, $true), @('tile_silu', $false, $true), @('tile_plain', $false, $false)) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [TapKernels]::Tile($one[0], $one[1], $one[2], 512) }) }
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = $longAt + ($Emulate ? 32768 : 0); VtcmUsed = $f.End }
}
