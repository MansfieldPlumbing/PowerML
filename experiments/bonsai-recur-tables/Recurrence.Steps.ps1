# The recurrence in the tables' line of work: 64 rows of a head at once, by PSC's RecurrenceKernels, whose head says what is computed and in which order. Dot-source it in New-TablesSteps, behind AttentionCall.Steps.ps1.
# A hand that finds a block's rows finished takes its key head and the three value heads of it, for all rows. The matrix unit does two kinds of jobs in between its ternary tiles, tiles of 32 by 32 half floats all of them:
#   for a key head and 64 rows: K K' and Q K' (24 products)          for a value head: E = V - (P o K) S,  D = X E,  reads = (P o Q) S + (R o Q K') D,  S = P[63] S + K' (R[63] o D) (144 products)
# The first block of rows has fade and rate; the keeps and rates of all heads come from there before any head begins. Where x stood in fast memory there is room by then: nobody reads x after its codes.
class RecurCall {
    # what is given behind the weights: RecurrenceKernels' constants; Fades' nine vectors; for each column what 1 of its side numbers is worth, its gain and its sign in it
    static [int] $Layer = 6144; static [int] $Gains = 7296; static [int] $GivenBytes = 31872
    static [int] $TableBytes = 1572864; static [int] $HeadBytes = 262144
    # a hand's room. Matrices of 64 by 128 are 2 by 4 tiles, those of 128 by 64 are 4 by 2, triangles three tiles, the tables 4 by 4
    static [int] $K = 0; static [int] $Q = 0x4000; static [int] $Turned = 0x8000; static [int] $KK = 0xC000; static [int] $QK = 0xD800; static [int] $R = 0xF000; static [int] $RQ = 0x10800; static [int] $Y = 0x12000; static [int] $C = 0x13800; static [int] $Record = 0x15800
    static [int] $V = 0x16000; static [int] $PK = 0x1A000; static [int] $PQ = 0x1E000; static [int] $KR = 0x22000; static [int] $E = 0x26000; static [int] $D = 0x2A000; static [int] $Reads = 0x2E000; static [int] $Fade = 0x32000; static [int] $Sums = 0x32800; static [int] $Roots = 0x32900
    static [int] $One = 0x33000; static [int] $Tables = 0x34000; static [int] $RoomBytes = 0x4C000
    static [int] $Table = 32768; static [int] $Output = 11776
}
# r{d} = this hand's or, with $of, hand r{of}'s room
function Room([int]$d, [int]$of = 20) { Times $d $of (327680 * $Groups); Put 15 18 $f.X; Sum $d $d 15 }
function Sizes([int]$down = 8192) { Imm 4 2048; Imm 5 $down }
# r0 = where this head's 64 rows of the block's eighth stand; r17 the block's rows, r25 the 64 rows
function Rows([int]$d, [int]$eighth) { Left $d 25 15; Sum $d $d 17; Put $d $d (32768 * $Groups * $eighth) }
# r{d} = which of 48 the value head is: r27 the key head, r16 which of its three
function Head([int]$d) { Times $d 27 3; Sum $d $d 16 }
function Ask([string]$kind, [string]$n) { Tell; if ($kind) { Imm 1 1 } else { Mov 1 16 2 }; Left 2 20 1; Put 3 26 $c_.Asks; Sum 3 3 2; $script:k.Store('store-h', 1, 3, 0); Wait { param($to) Left 2 20 1; Put 3 26 $c_.Asks; Sum 3 3 2; $script:k.Load('load-ub', 2, 3, 0); IfIs 2 0 $to } 'rc_out' }

# goes to $to if a hand has asked for something. r0 to r2 are lost
function Asked([string]$to) { $script:k.Load('load-d', 0, 26, $c_.Asks); $script:k.R3('or', 2, 0, 1); IfMoreThan 2 0 $to }

function Add-RecurrenceParts {
    # r0 = to, r1 = from, r2 = vectors, a multiple of 4
    Part 'rc_copy' 'Group' { Right 2 2 2; $script:k.Loop(0, 2, 'rc_four'); foreach ($q in 0..3) { $script:k.Load('vload', $q, 1, 128 * $q) }; foreach ($q in 0..3) { $script:k.Store('vstore', $q, 0, 128 * $q) }; Put 0 0 512; Put 1 1 512; $script:k.Op('endloop0'); $script:k.Op('return') }
    # fade's and rate's rows to keeps and rates. r0 = the first block's rows
    Part 'rc_first' 'Group' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Put 0 0 (7 * 32768 * $Groups); Put 1 18 $f.Work; Put 2 21 ([TablesCall]::Recur); Put 3 2 ([RecurCall]::Layer); Imm 5 (64 * $Groups); Call 'rc_fades'
        Tell; Imm 1 1; Put 2 26 $c_.Faded; Keep 1 2 0; $script:k.Op('dealloc-return')
    }
    # a key head and its three value heads, all rows. r0 = the block less 1, r1 = its rows. r16 value head, r17 rows, r24 room, r25 64 rows, r27 key head
    Part 'rc_head' 'Group' {
        $script:k.Enter(); Mov 27 0; Mov 17 1; Room 24; $tables_ = [RecurCall]::Tables
        Put 0 24 ([RecurCall]::One); Imm 1 0x3C003C00; Put 2 21 ([TablesCall]::Recur); Call 'rc_diagonal'
        Times 1 27 (3 * [RecurCall]::Table); Get 2 23 $w_.Input; Sum 1 1 2; Put 1 1 ($Groups * [TablesCall]::XBytes + 128 + [TablesCall]::KeptBytes); Put 0 24 $tables_; Imm 2 (3 * [RecurCall]::Table / 128); Call 'rc_copy'
        Imm 25 0; Label 'rc_rows'
        foreach ($one in @(0, [RecurCall]::Q), @(1, [RecurCall]::K)) {
            Rows 0 $one[0]; Put 1 24 $one[1]; $script:k.Float(2, [Math]::Pow(2, -24)); Imm 3 2; Sizes; Call 'rc_halves'
            Put 0 24 $one[1]; Put 1 24 ([RecurCall]::Sums); Sizes; Call 'rc_squares'; Put 0 24 ([RecurCall]::Sums); Put 1 24 ([RecurCall]::Roots); $script:k.Float(2, 1); $script:k.Float(3, 1e-6); $script:k.Float(4, 1); Call 'rc_roots'
            Put 0 24 $one[1]; Mov 1 0; Put 2 24 ([RecurCall]::Roots); Sizes; Call 'rc_scale'
        }
        Put 0 24 ([RecurCall]::K); Put 1 24 ([RecurCall]::Turned); Sizes; Imm 6 2048; Imm 7 4096; Call 'rc_turn'; Ask 'keys'
        Imm 16 0; Label 'rc_value'
        Head 0; Left 0 0 2; Left 1 25 15; Sum 0 0 1; Put 1 18 ($f.Work + 128); Sum 0 0 1; Put 1 0 192; Put 2 24 ([RecurCall]::Record); Call 'rc_record'
        Put 0 24 ([RecurCall]::Record); Put 1 24 ([RecurCall]::R); Put 2 21 ([TablesCall]::Recur); Call 'rc_chain'
        $n = 0; foreach ($at in 'KK', 'QK', 'R', 'RQ', 'C') { Put $n 24 ([RecurCall]::$at); $n++ }; Put 5 24 ([RecurCall]::Record + 1152); Call 'rc_mix'
        Put 0 24 ([RecurCall]::C); Put 1 24 ([RecurCall]::Y); Put 2 21 ([TablesCall]::Recur); Call 'rc_solve'; Put 0 24 ([RecurCall]::Y); Mov 1 0; Put 2 24 ([RecurCall]::Record + 1024); Call 'rc_weigh'
        Rows 0 2; Times 1 16 (32768 * $Groups); Sum 0 0 1; Put 1 24 ([RecurCall]::V); $script:k.Float(2, [Math]::Pow(2, -16)); Imm 3 2; Sizes; Call 'rc_halves'
        foreach ($one in @('K', 'PK', 768), @('Q', 'PQ', 896)) { Put 0 24 ([RecurCall]::($one[0])); Put 1 24 ([RecurCall]::($one[1])); Put 2 24 ([RecurCall]::Record + $one[2]); Sizes; Call 'rc_scale' }
        Put 0 24 ([RecurCall]::Turned); Put 1 24 ([RecurCall]::KR); Put 2 24 ([RecurCall]::R); Sizes 4096; Call 'rc_last'
        Put 2 24 ([RecurCall]::Record + 896 + 124); Get 1 2 0; Right 1 1 16; Times 1 1 65537; Put 0 24 ([RecurCall]::Fade); Put 2 21 ([TablesCall]::Recur); Call 'rc_diagonal'; Ask
        Put 0 24 ([RecurCall]::Reads); Put 1 24 ([RecurCall]::Sums); Sizes; Call 'rc_squares'; Put 0 24 ([RecurCall]::Sums); Put 1 24 ([RecurCall]::Roots); $script:k.Float(2, 1 / 128); $script:k.Float(3, 65536 * 1.28e-4); $script:k.Float(4, 4096); Call 'rc_roots'
        # to where the next matrix wants it: 1,024 columns of all rows after another
        Head 8; Right 9 8 3; Times 9 9 $Groups; Sum 9 9 25; Times 9 9 ([RecurCall]::HeadBytes); And 2 8 7; Left 2 2 9; Sum 2 2 9; Put 9 23 $valuesAt; Sum 2 2 9
        Left 7 8 9; Sum 7 7 21; Put 7 7 ([TablesCall]::Recur + [RecurCall]::Gains); Rows 1 5; Times 8 16 (32768 * $Groups); Sum 1 1 8; Put 0 24 ([RecurCall]::Reads); Imm 3 4096; Sizes; Put 6 24 ([RecurCall]::Roots); Call 'rc_finish'
        Mov 16 16 1; IfMoreThan 16 2 'rc_heads'; Goto 'rc_value'; Label 'rc_heads'; Mov 25 25 1; IfMoreThan 25 ($Groups - 1) 'rc_all'; Goto 'rc_rows'; Label 'rc_all'
        Times 0 27 (3 * [RecurCall]::Table); Put 2 23 ($valuesAt + 6 * $Groups * [RecurCall]::HeadBytes); Sum 0 0 2; Put 1 24 $tables_; Imm 2 (3 * [RecurCall]::Table / 128); Call 'rc_copy'; Tell; Bump $c_.Ended; Label 'rc_out'; $script:k.Leave()
    }
    foreach ($one in 'Fades', 'Halves', 'Squares', 'Roots', 'Scale', 'Turn', 'Record', 'Chain', 'Mix', 'Solve', 'Weigh', 'Last', 'Diagonal', 'Finish') { $name = "rc_$($one.ToLowerInvariant())"; $script:parts.Add(@{ Name = $name; Mode = 'Lanes'; Steps = @(@{ Op = 'label'; Name = "call_$name" }) + [RecurrenceKernels]::$one($name) }) }

    # ---- the matrix unit's side: what the hands have asked for, the first thread's, between two ternary tiles. r17 a hand, r24 its room, r25 the table
    # sum += tile of $act by tile of $by; then out. Addresses go on from where they stand if that is near
    $script:stands = @{}
    function Point([int]$r, [int]$base_, [int]$offset) { $was = $script:stands[$r]; $by = $null -eq $was ? 0 : $offset - $was; $script:stands[$r] = $offset; if ($null -ne $was -and [Math]::Abs($by) -lt 32000) { if ($by) { Mov $r $r $by } } else { Put $r $base_ $offset } }
    function Product([int]$act, [int]$by, [switch]$Kept) {
        if ($Emulate -and !$Touch) { Put 10 24 $act; Put 12 ($Kept ? 25 : 24) $by; Call 'half_add'; return }
        $u = $Kept ? 5 : 12; Point 10 24 $act; Point $u ($Kept ? 25 : 24) $by
        if ($Touch) { Call "touch_add$u"; return }; $script:k.Steps.Add(@{ Op = 'hmx-pair'; Act = 'act-hf-single'; s = 10; t = 11; Wt = 'wt-hf'; u = $u; v = 13 })
    }
    function Out-Tile([int]$to, [switch]$Kept) { if ($Emulate -and !$Touch) { Put 9 ($Kept ? 25 : 24) $to; Call 'half_out'; return }; $s_ = $Kept ? 6 : 9; Point $s_ ($Kept ? 25 : 24) $to; if ($Touch) { Call "touch_out$s_"; return }; $script:k.Steps.Add(@{ Op = 'mxmem-after-hf'; s = $s_; t = 28 }) }
    # what was written before has landed when this is back
    function Landed([switch]$Kept) { if (!$Emulate -or $Touch) { Get 1 ($Kept ? 6 : 9) 0 } }
    Part 'serve' 'Group' {
        $T_ = 2048; $low = { param($r, $c) 2048 * ($r + $c) }; $wide = { param($r, $c) 8192 * $r + 2048 * $c }; $tall = { param($r, $c) 4096 * $r + 2048 * $c }
        $script:k.Enter(); Since; Call 'settle'; Imm 17 0; if (!$Emulate -or $Touch) { Imm 11 4094; Imm 13 2047; Imm 28 0; Put 7 18 ($f.Small + [RecurCall]::Output) }; if (!$Emulate) { $script:k.Op('mxclracc.hf'); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }) }
        Label 'rc_hand'; Left 1 17 1; Put 2 26 $c_.Asks; Sum 1 1 2; $script:k.Load('load-ub', 2, 1, 0); IfMoreThan 2 0 'rc_asked'; Goto 'rc_next'
        Label 'rc_asked'; Room 24 17; IfMoreThan 2 1 'rc_table'; $script:stands = @{}
        foreach ($one in @('K', 'KK'), @('Q', 'QK')) { foreach ($at in @(0, 0), @(1, 0), @(1, 1)) { foreach ($i in 0..3) { Product ([RecurCall]::($one[0]) + (& $wide $at[0] $i)) ([RecurCall]::Turned + (& $tall $i $at[1])) }; Out-Tile ([RecurCall]::($one[1]) + (& $low $at[0] $at[1])) } }
        Landed; Goto 'rc_done'
        Label 'rc_table'; Mov 2 2 -2; Left 2 2 15; Put 25 24 ([RecurCall]::Tables); Sum 25 25 2; $script:stands = @{}
        foreach ($r in 0, 1) { foreach ($c in 0..3) { Product ([RecurCall]::One) ([RecurCall]::V + (& $wide $r $c)); foreach ($i in 0..3) { Product ([RecurCall]::PK + (& $wide $r $i)) (& $wide $i $c) -Kept }; Out-Tile ([RecurCall]::E + (& $wide $r $c)) } }; Landed
        foreach ($r in 0, 1) { foreach ($c in 0..3) { foreach ($i in 0..$r) { Product ([RecurCall]::Y + (& $low $r $i)) ([RecurCall]::E + (& $wide $i $c)) }; Out-Tile ([RecurCall]::D + (& $wide $r $c)) } }; Landed
        foreach ($r in 0, 1) { foreach ($c in 0..3) { foreach ($i in 0..3) { Product ([RecurCall]::PQ + (& $wide $r $i)) (& $wide $i $c) -Kept }; foreach ($i in 0..$r) { Product ([RecurCall]::RQ + (& $low $r $i)) ([RecurCall]::D + (& $wide $i $c)) }; Out-Tile ([RecurCall]::Reads + (& $wide $r $c)) } }; Landed
        foreach ($r in 0..3) { foreach ($c in 0..3) { Product ([RecurCall]::Fade) (& $wide $r $c) -Kept; foreach ($i in 0, 1) { Product ([RecurCall]::KR + (& $tall $r $i)) ([RecurCall]::D + (& $wide $i $c)) }; Out-Tile (& $wide $r $c) -Kept } }; Landed -Kept
        Label 'rc_done'; Tell; Imm 1 0; Left 2 17 1; Put 3 26 $c_.Asks; Sum 3 3 2; $script:k.Store('store-h', 1, 3, 0)
        Label 'rc_next'; Mov 17 17 1; IfMoreThan 17 3 'rc_served'; Goto 'rc_hand'; Label 'rc_served'; Spent ($w_.Ticks + 24); $script:k.Leave()
    }
    if (!$Emulate) { return }
    # -Touch: the phone's own steps of 'serve' run, and in place of each of the unit's words a routine that does the same from the registers those steps set, and leaves all of them as it found them
    if ($Touch) {
        foreach ($one in @('touch_add12', 12, 'half_add'), @('touch_add5', 5, 'half_add'), @('touch_out9', 9, 'half_out'), @('touch_out6', 6, 'half_out')) {
            $name, $from, $into = $one
            Part $name 'Plain' { $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Put 14 23 ($halfAt + 12288); foreach ($n in 0..13) { Keep $n 14 (4 * $n) }; if ($into -eq 'half_add' -and $from -ne 12) { Mov 12 $from }; if ($into -eq 'half_out' -and $from -ne 9) { Mov 9 $from }; Call $into; Put 14 23 ($halfAt + 12288); foreach ($n in 0..13) { Get $n 14 (4 * $n) }; $script:k.Op('dealloc-return') }
        }
    }
    # its stand-in: the sums as floats at $halfAt, the two tiles as floats behind them
    Part 'half_open' 'Plain' { Mov 2 0; Imm 10 16; $script:k.Loop(1, 10, 'half_two'); Imm 11 32; $script:k.Loop(0, 11, 'half_one'); foreach ($b in 0, 1) { [FloatStand]::LoadHalf($script:k, 3, 2 * $b); [FloatStand]::Wide($script:k, 3); Keep 3 1 (128 * $b) }; Mov 2 2 4; Mov 1 1 4; $script:k.Op('endloop0'); Mov 1 1 128; $script:k.Op('endloop1'); $script:k.Op('return') }
    Part 'half_add' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Mov 0 10; Put 1 23 ($halfAt + 4096); Call 'half_open'; Mov 0 12; Put 1 23 ($halfAt + 8192); Call 'half_open'; Put 7 23 $halfAt; Put 8 23 ($halfAt + 4096); Imm 13 32
        Label 'half_row'; Put 9 23 ($halfAt + 8192); Imm 4 32; $script:k.Loop(1, 4, 'half_in'); Get 3 8 0; Mov 8 8 4; Mov 6 7; Imm 5 32; $script:k.Loop(0, 5, 'half_over'); Get 1 9 0; $script:k.R3('sfmpy', 1, 3, 1); Get 2 6 0; $script:k.R3('sfadd', 2, 2, 1); Keep 2 6 0; Mov 9 9 4; Mov 6 6 4; $script:k.Op('endloop0'); $script:k.Op('endloop1')
        Mov 7 7 128; Mov 13 13 -1; IfMoreThan 13 0 'half_row'; $script:k.Op('dealloc-return')
    }
    Part 'half_out' 'Plain' { Put 1 23 $halfAt; Imm 10 16; $script:k.Loop(1, 10, 'half_rows'); Imm 11 32; $script:k.Loop(0, 11, 'half_round'); foreach ($b in 0, 1) { Get 3 1 (128 * $b); [FloatStand]::Half($script:k); $script:k.Store('store-h', 3, 9, 2 * $b); Imm 3 0; Keep 3 1 (128 * $b) }; Mov 9 9 4; Mov 1 1 4; $script:k.Op('endloop0'); Mov 1 1 128; $script:k.Op('endloop1'); $script:k.Op('return') }
}
