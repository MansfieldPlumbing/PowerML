# What the steps of the one-call programs are written with: dot-source it inside the function that makes them, where $Emulate, $Stall, $Late, the record's words $w_, a hand's room $h_ and $standAt, room of 8,192 bytes for the
# stand-ins, are known. Registers that hold all through: r18 fast memory, r20 to r23 as the program says, r23 the record.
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
# what lies between two timed parts goes into the eighth word; 500 holds when the last one ended. r12 to r14 are lost
function Since { Clock; Keep 12 23 412; Get 13 23 500; $script:k.R3('sub', 12, 12, 13); Get 13 23 ($w_.Ticks + 28); Sum 12 12 13; Keep 12 23 ($w_.Ticks + 28) }
function Spent([int]$o) { Clock; Keep 12 23 500; Get 13 23 412; $script:k.R3('sub', 12, 12, 13); Get 13 23 $o; Sum 12 12 13; Keep 12 23 $o }
# the ninth word: from the call's first tick to here; the tenth: from the last timed part's end to the call's last tick
function Opened { Clock; Keep 12 23 500; $script:k.Load('load-d', 2, 23, 0); $script:k.R3('sub', 2, 12, 2); Keep 2 23 ($w_.Ticks + 32) }
function Closing { Clock; Get 13 23 500; $script:k.R3('sub', 12, 12, 13); Keep 12 23 ($w_.Ticks + 36) }
# where a label stands, for QuRT; filled in when the library is laid out
function Far([int]$d, [string]$to) { $script:wired.Add(@{ At = $script:k.Steps.Count; To = "call_$to" }); $script:k.Steps.Add(@{ Op = 'add-pc'; d = $d; i = 0 }); $script:k.Steps.Add(@{ Op = 'lo'; x = 15; i = 0 }); $script:k.Steps.Add(@{ Op = 'hi'; x = 15; i = 0 }); Sum $d $d 15 }
function Lock([bool]$take) { if (!$Emulate) { Imm 0 ($take ? 1 : 3); Imm 5 0; System 0x55 } }
function Send([int]$descriptor, [scriptblock]$from, [scriptblock]$to, [int]$bytes) { & $from; & $to; Imm 3 $bytes; Put 1 23 ($w_.Descriptors + ($apart_ ?? 64) * $descriptor); Call 'send' }
# a descriptor's done bit in r{d}; the line is thrown out of the cache first, because the engine writes past it
function Done([int]$d, [int]$a) { if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmpoll'; d = 0 }); $script:k.Steps.Add(@{ Op = 'dcinva'; s = $a }); $script:k.Op('syncht') }; Get $d $a 4; $script:k.I('lsr-i', $d, $d, 31) }

# A job on the matrix unit, after New-DownloopLibrary.ps1's pass, which has run on the phone: four blocks of 32 inputs add up, then low and high bytes of the sums go out. Two sets a turn, the second with its planes the
# other way round, so that each of the unit's two column tables is loaded once for both; and a set's second store doesn't keep the sums, which empties them (../ring-stream/New-ReadoutLibrary.ps1, form 5).
# That a job's planes are there is told while the next job runs, after its first eight sets, because the unit would stand still until then. Before the thread waits for anything, and before the unit does something else, it calls settle.
# r0 sets of a tile, r1 tiles, r12 weights, r9 planes, r{$codes} codes, each group's r{$stride} bytes behind the one before; r16 jobs that are done. Keeps r16 to r27, but r{$codes} goes on with the groups.
function Sets([string]$name) {
    # Every step of an address stands in the packet of the instruction that used it, so a multiply is one packet and two sets are 15. The thread gets fewer packets a second while the four hands work than alone.
    function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
    $script:k.Loop(0, 0, $name)
    foreach ($turn_ in 0, 1) {
        foreach ($b in 0..3) { With 10 2048; With 12 256; $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++ }
        With 9 ($turn_ ? -2048 : 2048); $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 9; t = 28 }); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = ($turn_ ? 8 : 7) }); With 9 4096; $script:k.Steps.Add(@{ Op = 'mxmem-after-ub'; s = 9; t = 28 })
    }
    $script:k.Op('endloop0')
}
function Tiles([int]$codes, [long]$columns, [int]$groups = 1, [int]$stride = 25) {
    if ($Emulate) {
        Keep 0 23 $w_.Stood; Keep 1 23 ($w_.Stood + 4); Keep 12 23 ($w_.Stood + 8); Keep $codes 23 ($w_.Stood + 12); Call 'settle'
        foreach ($g in 0..($groups - 1)) {
            if ($g) { Get 1 23 ($w_.Stood + 12); Sum 1 1 $stride; Keep 1 23 ($w_.Stood + 12); Get 12 23 ($w_.Stood + 8) }; Get 1 23 ($w_.Stood + 4)
            Label "small_tile$g"; Keep 1 23 $w_.Left; Get 10 23 ($w_.Stood + 12); Get 7 23 $w_.Stood; Label "set$g"; Call 'stand'; Put 10 10 8192; Put 12 12 1024; Put 9 9 4096; Mov 7 7 -1; IfMoreThan 7 0 "set$g"; Get 1 23 $w_.Left; Mov 1 1 -1; IfMoreThan 1 0 "small_tile$g"
        }; return
    }
    $script:k.I('lsr-i', 15, 0, 1); Mov 6 1; if ($groups -gt 1) { Mov 4 12 }; Imm 11 31; Imm 13 128; Imm 28 0; $script:k.Imm(7, $columns); Sum 7 7 18; Mov 8 7; Mov 7 7 256; $script:k.Op('mxclracc'); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 8 })
    Mov 10 $codes; Imm 0 4; Sets 'first_sets'; Get 1 23 $w_.Ends; Get 5 1 -2048; Get 5 1 -4096; Tell; Keep 16 23 $w_.Multiplied
    Mov 0 15 -4; IfMoreThan 0 0 'more_sets'; Goto 'tile_over'; Label 'more_sets'; Sets 'rest_sets'; Label 'tile_over'; Mov 0 15; Mov 1 6 -1; IfMoreThan 1 0 'more_tiles'; Goto 'tiles_over'
    Label 'more_tiles'; $script:k.Loop(1, 1, 'small_tile0'); Mov 10 $codes; Sets 'set0'; $script:k.Op('endloop1'); Label 'tiles_over'
    for ($g = 1; $g -lt $groups; $g++) { Sum $codes $codes $stride; Mov 12 4; Mov 1 6; $script:k.Loop(1, 1, "small_tile$g"); Mov 10 $codes; Sets "set$g"; $script:k.Op('endloop1') }
}
# The same for long sums: r2 sets add up before the unit is read, and then three planes go out, 6,144 bytes for 64 rows by 32 outputs (PSC's SumKernels). r0 sets of a tile, a multiple of r2, and r2 of 8.
function LongTiles([int]$codes, [long]$columns, [int]$groups = 1, [int]$stride = 25) {
    if ($Emulate) {
        function At([int]$o) { Put 5 23 $longAt; $o }
        $null = At 0; foreach ($one in @(0, 0), @(1, 4), @(12, 8), @($codes, 12), @(2, 16), @(9, 20)) { Keep $one[0] 5 $one[1] }; Call 'settle'
        foreach ($g in 0..($groups - 1)) {
            $null = At 0; if ($g) { Get 1 5 12; Sum 1 1 $stride; Keep 1 5 12 }; Get 1 5 8; Keep 1 5 24; Get 1 5 4; Keep 1 5 28
            Label "long_tile$g"; $null = At 0; Get 1 5 12; Keep 1 5 32; Get 1 5 0; Keep 1 5 36
            Label "long_span$g"; $null = At 0; Get 1 5 16; Keep 1 5 40; Call 'stand_zero'
            Label "long_set$g"; $null = At 0; Get 10 5 32; Get 12 5 24; Put 9 5 128; Call 'stand'; Call 'stand_add'; $null = At 0; Get 1 5 32; Put 1 1 8192; Keep 1 5 32; Get 1 5 24; Put 1 1 1024; Keep 1 5 24; Get 1 5 40; Mov 1 1 -1; Keep 1 5 40; IfMoreThan 1 0 "long_set$g"
            Call 'stand_out'; $null = At 0; Get 1 5 36; Get 2 5 16; $script:k.R3('sub', 1, 1, 2); Keep 1 5 36; IfMoreThan 1 0 "long_span$g"; Get 1 5 28; Mov 1 1 -1; Keep 1 5 28; IfMoreThan 1 0 "long_tile$g"
        }; $null = At 0; Get 9 5 20; return
    }
    function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
    # two sets, r0 times
    function Adds([string]$name) { $script:k.Loop(0, 0, $name); foreach ($b in 0..7) { With 10 2048; With 12 256; $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++ }; $script:k.Op('endloop0') }
    function Read { With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 9; t = 28 }); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 7 }); With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 9; t = 28 }); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 15 }); With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-ub'; s = 9; t = 28 }); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 8 }) }
    # r3 spans of a tile, r2 pairs of sets of a span, r4 the weights, r6 the tiles
    Imm 3 1; Label 'spans_known'; $script:k.R3('mpyi', 5, 3, 2); IfMore 0 5 'span_more'; Goto 'spans_all'; Label 'span_more'; Mov 3 3 1; Goto 'spans_known'; Label 'spans_all'; $script:k.I('lsr-i', 2, 2, 1); Mov 6 1; Mov 4 12
    Imm 11 31; Imm 13 128; Imm 28 0; $script:k.Imm(7, $columns); Sum 7 7 18; Mov 8 7; Mov 15 7 512; Mov 7 7 256; $script:k.Op('mxclracc'); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 8 })
    Mov 10 $codes; Imm 0 4; Adds 'long_first'; Get 1 23 $w_.Ends; Get 5 1 -2048; Get 5 1 -4096; Tell; Keep 16 23 $w_.Multiplied; Mov 0 2 -4; IfMoreThan 0 0 'long_more'; Goto 'long_read'; Label 'long_more'; Adds 'long_rest'; Label 'long_read'; Read
    Mov 1 3 -1; IfMoreThan 1 0 'long_spans'; Goto 'long_tiled'; Label 'long_spans'; $script:k.Loop(1, 1, 'long_span'); Mov 0 2; Adds 'long_adds'; Read; $script:k.Op('endloop1'); Label 'long_tiled'
    for ($g = 0; $g -lt $groups; $g++) {
        if ($g) { Sum $codes $codes $stride; Mov 12 4; Mov 5 6 } else { Mov 5 6 -1; IfMoreThan 5 0 'long_tile0'; Goto 'long_done0' }
        Label "long_tile$g"; Mov 10 $codes; $script:k.Loop(1, 3, "long_span$g"); Mov 0 2; Adds "long_adds$g"; Read; $script:k.Op('endloop1'); Mov 5 5 -1; IfMoreThan 5 0 "long_tile$g"; Label "long_done$g"
    }
}
function Add-LongStandParts {
    # the stand-in for long sums: 16 times four rows of 32 int32 at 128 + 4,096 behind $longAt; a set's two planes at 128 are added, and then three planes go out to where word 20 says, 6,144 bytes further each time
    Part 'stand_zero' 'Group' { Put 1 23 ($longAt + 4224); Imm 2 64; $script:k.R3('vxor', 0, 0, 0); $script:k.Loop(0, 2, 'zero'); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; $script:k.Op('endloop0'); $script:k.Op('return') }
    Part 'stand_add' 'Group' {
        Put 1 23 ($longAt + 128); Put 2 1 2048; Put 3 23 ($longAt + 4224); Imm 4 16; Imm 5 0x00010001; $script:k.R2('vsplat', 30, 5); $script:k.Loop(0, 4, 'add')
        $script:k.Load('vload', 0, 1, 0); $script:k.Load('vload', 1, 2, 0); $script:k.R3('vshuffe-b', 2, 1, 0); $script:k.R3('vshuffo-b', 3, 1, 0); foreach ($r in 0..3) { $script:k.Load('vload', (4 + @(0, 2, 1, 3)[$r]), 3, (128 * $r)) }
        $script:k.R3('vmpy-acc-ww-h-h', 4, 2, 30); $script:k.R3('vmpy-acc-ww-h-h', 6, 3, 30); foreach ($r in 0..3) { $script:k.Store('vstore', (4 + @(0, 2, 1, 3)[$r]), 3, (128 * $r)) }; Mov 1 1 128; Mov 2 2 128; Mov 3 3 512; $script:k.Op('endloop0'); $script:k.Op('return')
    }
    Part 'stand_out' 'Group' {
        Put 5 23 $longAt; Get 1 5 20; Put 2 1 6144; Keep 2 5 20; Put 2 1 2048; Put 4 1 4096; Put 3 23 ($longAt + 4224); Imm 6 16; $script:k.Loop(0, 6, 'out')
        foreach ($r in 0..3) { $script:k.Load('vload', $r, 3, (128 * $r)) }; $script:k.R3('vshuffe-b', 4, 1, 0); $script:k.R3('vshuffo-b', 5, 1, 0); $script:k.R3('vshuffe-b', 6, 3, 2); $script:k.R3('vshuffo-b', 7, 3, 2)
        $script:k.R3('vshuffe-h', 8, 6, 4); $script:k.R3('vshuffe-h', 9, 7, 5); $script:k.R3('vshuffo-h', 10, 6, 4); $script:k.Store('vstore', 8, 1, 0); $script:k.Store('vstore', 9, 2, 0); $script:k.Store('vstore', 10, 4, 0); foreach ($p in 1, 2, 4) { Mov $p $p 128 }; Mov 3 3 512; $script:k.Op('endloop0'); $script:k.Op('return')
    }
}
function Add-SettlePart { Part 'settle' 'Group' { Get 1 23 $w_.Ends; if (!$Emulate) { Get 5 1 -2048; Get 5 1 -4096 }; Tell; Keep 16 23 $w_.Multiplied; $script:k.Op('return') } }

function Add-SendPart {
    # copies: r10 from, r11 to, r3 bytes, r1 the descriptor. One chain, in the order of asking
    Part 'send' 'Plain' {
        Imm 5 0; Keep 5 1 0; if (!$Emulate) { Imm 5 0x30000000L; $script:k.R3('or', 3, 3, 5) }; Keep 3 1 4; Keep 10 1 8; Keep 11 1 12
        if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dccleana'; s = 1 }) }; $script:k.Op('syncht'); if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'release-at'; s = 1 }) }
        Get 5 23 $w_.Started; IfMoreThan 5 0 'link'; if ($Emulate) { Keep 1 23 $w_.Head; $script:k.Op('syncht') } else { $script:k.Steps.Add(@{ Op = 'dmstart'; s = 1 }) }; Imm 5 1; Keep 5 23 $w_.Started; Goto 'sent'
        Label 'link'; Get 5 23 $w_.Tail; if ($Emulate) { Keep 1 5 0 } else { $script:k.Steps.Add(@{ Op = 'dmlink'; s = 5; t = 1 }); $script:k.Steps.Add(@{ Op = 'dmpoll'; d = 0 }) }
        Label 'sent'; Keep 1 23 $w_.Tail; $script:k.Op('return')
    }
}
function Add-DigestParts {
    # 32 lanes that every vector goes through: h = h ^ v, then xorshift and a constant; at the end eight lanes at a time go into one, so 16 bytes stand there eight times. Nothing when
    # the input does not ask for it.
    Part 'digest_new' 'Group' { Get 1 23 $w_.Wants; IfMoreThan 1 0 'digest_do'; $script:k.Op('return'); Label 'digest_do'; Imm 1 0x6A09E667; $script:k.R2('vsplat', 0, 1); Put 1 19 $h_.Digest; $script:k.Store('vstore', 0, 1, 0); $script:k.Op('return') }
    Part 'digest' 'Group' {
        Get 4 23 $w_.Wants; IfMoreThan 4 0 'digesting'; $script:k.Op('return'); Label 'digesting'; Put 4 19 $h_.Digest; $script:k.Load('vload', 0, 4, 0); Imm 5 13; Imm 6 17; Imm 7 5; Imm 8 0x3C6EF372; $script:k.R2('vsplat', 3, 8); $script:k.Loop(1, 1, 'pieces'); Mov 9 0; $script:k.Loop(0, 2, 'vectors')
        $script:k.Load('vload', 1, 9, 0); Mov 9 9 128; $script:k.R3('vxor', 0, 0, 1); $script:k.R3('vasl-w', 2, 0, 5); $script:k.R3('vxor', 0, 0, 2); $script:k.R3('vlsr-uw', 2, 0, 6); $script:k.R3('vxor', 0, 0, 2); $script:k.R3('vasl-w', 2, 0, 7); $script:k.R3('vxor', 0, 0, 2); $script:k.R3('vadd-w', 0, 0, 3); $script:k.Op('endloop0')
        Sum 0 0 3; $script:k.Op('endloop1'); $script:k.Store('vstore', 0, 4, 0); $script:k.Op('return')
    }
    Part 'digest_out' 'Group' { Get 4 23 $w_.Wants; IfMoreThan 4 0 'digested'; $script:k.Op('return'); Label 'digested'; Put 4 19 $h_.Digest; $script:k.Load('vload', 0, 4, 0); [RowKernels]::Fold($script:k, 'vxor', 0, 1, 16); Left 1 0 9; Put 2 23 4096; Sum 1 1 2; Left 2 20 7; Sum 1 1 2; $script:k.Store('vstore', 0, 1, 0); $script:k.Op('return') }
}
# with -Emulate: the matrix unit's sums, and the engine for the copies
function Add-StandParts {
    # what the matrix unit leaves of 128 inputs: for 64 rows and 32 outputs the sum of weight times code, low bytes and high bytes. r10 codes, r12 weights, r9 sums; keeps those and r7, r16 to r27
    Part 'stand' 'Group' {
        Put 1 23 $standAt; Mov 2 12; Imm 3 0xAAAAAAAAL; $script:k.R2('vsplat', 30, 3); Imm 3 0x03030303; $script:k.R2('vsplat', 31, 3); Imm 3 8; $script:k.Loop(0, 3, 'open')
        # weights as t + 2, a vector for each four inputs
        $script:k.Load('vload', 0, 2, 0); $script:k.R3('vxor', 0, 0, 30); $script:k.R3('vand', 1, 0, 31); $script:k.Store('vstore', 1, 1, 0); foreach ($q in 1..3) { Imm 4 (2 * $q); $script:k.R3('vlsr-uw', 1, 0, 4); $script:k.R3('vand', 1, 1, 31); $script:k.Store('vstore', 1, 1, 128 * $q) }; Mov 1 1 512; Mov 2 2 128; $script:k.Op('endloop0')
        Mov 5 10; Mov 6 9; Put 8 9 2048; Imm 4 16; $script:k.Loop(1, 4, 'rows')
        foreach ($r in 0..3) { $script:k.R3('vxor', (8 + $r), (8 + $r), (8 + $r)); $script:k.R3('vxor', (12 + $r), (12 + $r), (12 + $r)) }; Put 1 23 $standAt; Mov 2 5; Imm 3 4; $script:k.R3('vxor', 24, 24, 24); Imm 13 0x01010101; $script:k.Loop(0, 3, 'blocks')
        $script:k.Load('vload', 16, 2, 0); $script:k.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13)
        foreach ($i in 0..7) { $script:k.Load('vload', 16, 1, 128 * $i); foreach ($r in 0..3) { Get 11 2 (32 * $r + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }
        Put 1 1 1024; Put 2 2 2048; $script:k.Op('endloop0')
        # less twice the codes' sum, which the weights' 2 added: eight lanes a row
        Put 1 23 ($standAt + 4096); $script:k.Store('vstore', 24, 1, 0)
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
# The matrix unit's products of numbers by numbers for the heads, PairKernels.Product: 64 rows' scores and reads; with -Emulate the same bytes by vectors, with 32,768 bytes of scratch at $spare from r18 on
function Add-PairParts([long]$spare) {
    $pairs_ = @(@('unit_score', [int[]](0..7).ForEach({ 2048 * $_ }), [int[]](0..7).ForEach({ 2048 * $_ }), 16384), @('unit_read', [int[]]@(0, 2048, 4096, 6144), [int[]]@(0, 2048, 32768, 34816), 8192))
    if (!$Emulate) { foreach ($one in $pairs_) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [PairKernels]::Product($one[0], $one[1], $one[2], $one[3], 16384) }) } }
    else { foreach ($one in $pairs_) { $name_, $from_, $by_, $act_ = $one; Part $name_ 'Group' {
        # the same bytes as PairKernels.Product leaves: first each row's inputs four by four, then 32 outputs of four rows at a time
        Put 4 18 $spare; Imm 7 0x80808080L; $script:k.R2('vsplat', 30, 7); Imm 7 255; $script:k.R2('vsplat', 31, 7)
        foreach ($plane in 0, 1) { foreach ($block in $from_) { Put 5 0 ($block + $plane * $act_); Imm 6 16; $script:k.Loop(1, 6, "${name_}_turn$plane-$block"); foreach ($row in 0..3) { Imm 6 8; Mov 8 5; $script:k.Loop(0, 6, "${name_}_gather$plane-$block-$row"); foreach ($i in 0..3) { $script:k.Load('load-ub', (10 + $i), 8, (4 * $i + $row)) }; foreach ($i in 1..3) { Left (10 + $i) (10 + $i) (8 * $i); $script:k.R3('or', 10, 10, (10 + $i)) }; Keep 10 4 0; Mov 4 4 4; Mov 8 8 16; $script:k.Op('endloop0') }; Mov 5 5 128; $script:k.Op('endloop1') } }
        $rows_ = 2048; $tile_ = 0
        foreach ($sum_ in @(, @(0, 0)), @(@(1, 0), @(0, 1)), @(, @(1, 1))) {
            $bytes_ = $tile_ -eq 6 ? 2 : 3
            foreach ($half in 0, 1) {
                Put 9 18 $spare; Put 8 2 (2048 * ($tile_ + 8 * $half)); Imm 6 16; $script:k.Loop(1, 6, "${name_}_four$tile_-$half"); foreach ($v in 0..7) { $script:k.R3('vxor', $v, $v, $v) }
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
