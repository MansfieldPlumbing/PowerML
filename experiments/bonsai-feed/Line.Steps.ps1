# What the programs in the line's form share: counters that several threads raise, rows on their way to codes, and the matrix unit's tiles of 8-bit weights with their stand-ins for QEMU. Dot-source it inside the function that makes the
# steps, behind ../bonsai-attention/AttentionCall.Steps.ps1, where $Emulate, $Groups, $longAt, $standAt, the record's words $w_, a hand's room $h_, its places in fast memory $fast_ and Near are known.
# $shorts: where ShortKernels::Table stands, from r18 on.
function Add-ClaimParts {
    # the word at r0 and one more, r1; and: r1 = 1 if the word at r0 was r2 and is one more now, otherwise 0
    Part 'bump' 'Plain' { Label 'bump_again'; $script:k.Steps.Add(@{ Op = 'load-locked'; d = 1; s = 0 }); Mov 1 1 1; $script:k.Steps.Add(@{ Op = 'store-locked'; d = 0; s = 0; t = 1 }); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_bumped' }); Goto 'bump_again'; Label 'bumped'; $script:k.Op('return') }
    Part 'claim' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'load-locked'; d = 1; s = 0 }); $script:k.R3('eq', 0, 1, 2); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_free' }); Imm 1 0; $script:k.Op('return')
        Label 'free'; Mov 3 2 1; Imm 1 1; $script:k.Steps.Add(@{ Op = 'store-locked'; d = 0; s = 0; t = 3 }); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_claimed' }); Imm 1 0; Label 'claimed'; $script:k.Op('return')
    }
}
function Add-CodesParts([long]$shorts) {
    # 16 rows of x to the matrix unit's codes, each 128 in the order of ShortKernels::Column, as gate's and up's weights have them. r0 the first of them, int32   r1 gains   r2 where its rows stand in the first tile   r3 steps
    # r4 what 1 is worth in each row   r5 the gains' top   r6 their mean size. A row's guess of its shifts starts from the row before.
    Part 'codes_5120' 'Plain' {
        $script:k.Enter(); Mov 24 0; Mov 25 1; Mov 26 2; Mov 27 3; Mov 17 4; Put 2 19 $h_.Times; $script:k.Float(1, 1e-6); Keep 1 2 4; Keep 5 2 8; Keep 6 2 12; Imm 1 0; Keep 1 2 16; Keep 1 2 20; Imm 16 0
        Label 'row'; Get 1 17 0; Put 2 19 $h_.Times; Keep 1 2 0; Mov 0 24; Mov 1 25; Near 3 $fast_.Turned; And 4 16 3; Times 4 4 5120; Near 6 $fast_.Codes; Sum 4 4 6; Put 5 18 $shorts; Mov 6 27; Call 'row_norm'
        And 1 16 3; IfIs 1 3 'row_tile'; Goto 'row_on'; Label 'row_tile'; Near 0 $fast_.Codes; Mov 1 26; Imm 2 40; Imm 3 5120; Call 'tile_codes'; Mov 26 26 128
        Label 'row_on'; Put 24 24 20480; Mov 17 17 4; Mov 27 27 4; Mov 16 16 1; IfMoreThan 16 15 'rows_done'; Goto 'row'; Label 'rows_done'; $script:k.Leave()
    }
    # 16 rows of 1,024 of gate times up, whose signs up's weights already have: the transform in 16 bits. The codes' order within 128 is ShortKernels::Column's, and down's weights have it too. r0 the first row   r2, r3, r4 as above
    Part 'codes_1024' 'Group' {
        $script:k.Enter(); Mov 24 0; Mov 26 2; Mov 27 3; Mov 17 4; Imm 16 0
        Label 'halves'; Mov 0 24; Get 1 17 0; Mov 2 27; And 3 16 3; Left 3 3 10; Near 4 ($fast_.Codes1 ?? $fast_.Codes); Sum 3 3 4; Near 4 ($fast_.Turned1 ?? $fast_.Turned); Put 5 18 $shorts; Call 'row_short'; And 1 16 3; IfIs 1 3 'halves_tile'; Goto 'halves_on'
        Label 'halves_tile'; Near 0 ($fast_.Codes1 ?? $fast_.Codes); Mov 1 26; Imm 2 8; Imm 3 1024; Call 'tile_codes'; Mov 26 26 128; Label 'halves_on'; Put 24 24 4096; Mov 17 17 4; Mov 27 27 4; Mov 16 16 1; IfMoreThan 16 15 'halves_done'; Goto 'halves'; Label 'halves_done'; $script:k.Leave()
    }
}
# The start of a loop of $count turns. With $table it also steps that table's address on, in the loop start's packet and behind it: a loop starts in slot 3 alone, so its start has to stand first in a packet
function Around([int]$count, [string]$name, [int]$table) {
    if (!$table) { $script:k.Loop(0, $count, $name); return }
    $script:k.Steps.Add(@{ Op = 'loop0-r'; s = $count; Label = "call_$name"; Pack = 1 }); Mov $table $table 256; Label $name
}
# for each 64 rows: r2 times, r0 pairs of sets add up, and the sums go out as two planes of bytes with the output's scale in them, by the tables at r8, because every comparison with a number loses r14. Keeps r16 to r25
# With $Touch the phone's own steps run in QEMU, and each of the unit's reads and writes the first vector of what it is given: a wrong address or a wait that never ends shows, the numbers mean nothing
function ByteTiles {
    if ($Emulate -and !$Touch) {
        Put 7 23 $longAt; foreach ($one in @(0, 0), @(2, 4), @(12, 8), @(9, 12), @(5, 16), @(8, 44)) { Keep $one[0] 7 $one[1] }; Call 'settle'
        foreach ($g in 0..($Groups - 1)) {
            Put 7 23 $longAt; Get 1 7 4; Keep 1 7 20; Get 1 7 44; Keep 1 7 40; Get 1 7 8; Keep 1 7 24; Get 1 7 12; if ($g) { Get 2 7 16; Sum 1 1 2; Keep 1 7 12; Sum 27 27 25 }; Keep 1 7 28; Keep 27 7 32
            Label "byte_span$g"; Put 7 23 $longAt; Get 1 7 0; Left 1 1 1; Keep 1 7 36; Call 'byte_zero'; Label "byte_set$g"; Put 7 23 $longAt; Get 10 7 32; Get 12 7 24; Call 'byte_set'; Put 7 23 $longAt; Get 1 7 32; Put 1 1 8192; Keep 1 7 32; Get 1 7 24; Put 1 1 4096; Keep 1 7 24; Get 1 7 36; Mov 1 1 -1; Keep 1 7 36; IfMoreThan 1 0 "byte_set$g"
            Call 'byte_out'; Put 7 23 $longAt; Get 1 7 20; Mov 1 1 -1; Keep 1 7 20; IfMoreThan 1 0 "byte_span$g"
        }; Put 7 23 $longAt; Get 9 7 28; return
    }
    # Written as weight.n; New-FeedLibrary.ps1 makes weight.sm of it, whose bytes 00 to 7F are 0 to 127 and 80 to FF -1 to -128. Every step of an address stands in the packet of the instruction that used it
    function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
    function Adds([int]$count, [string]$name, [int]$table) { Around $count $name $table; foreach ($b in 0..7) { if ($Touch) { foreach ($one in @(10, 2048), @(12, 1024)) { $script:k.Load('vload', 0, $one[0], 0); Mov $one[0] $one[0] $one[1] } } else { With 10 2048; With 12 1024; $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }) }; $script:multiplies++ }; $script:k.Op('endloop0') }
    function Take([int]$r) { if ($Touch) { $script:k.Load('vload', 0, $r, 0) } else { $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = $r }) } }
    function Table { Take 7; if ($Touch) { Mov 7 7 256 } else { With 7 256 } }
    function Read { if ($Touch) { $script:k.Store('vstore', 0, 9, 0); Mov 9 9 2048; Table; $script:k.Store('vstore', 0, 9, 0); Mov 9 9 2048; return }; With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 9; t = 28 }); Table; With 9 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-sat-ub'; s = 9; t = 28 }) }
    Mov 4 12; Mov 3 9; Mov 6 0; Mov 7 8; Table
    # eight sets, then the job before is told, and the rest of the first sum
    Mov 10 27; Imm 0 4; Adds 0 'byte_first'; Get 1 23 $w_.Ends; Get 0 1 -2048; Get 0 1 -4096; Tell; Keep 16 23 $w_.Multiplied; Mov 0 6 -4; IfMoreThan 0 0 'byte_more'; Goto 'byte_read'; Label 'byte_more'; Adds 0 'byte_rest'; Label 'byte_read'; Read
    Mov 1 2 -1; IfMoreThan 1 0 'byte_spans'; Goto 'byte_done'; Label 'byte_spans'; $script:k.Loop(1, 1, 'byte_span'); Take 7; Adds 6 'byte_adds' 7; Read; $script:k.Op('endloop1'); Label 'byte_done'
    for ($g = 1; $g -lt $Groups; $g++) { Sum 27 27 25; Sum 3 3 5; Mov 10 27; Mov 12 4; Mov 9 3; Mov 7 8; $script:k.Loop(1, 2, "byte_span$g"); Take 7; Adds 6 "byte_adds$g" 7; Read; $script:k.Op('endloop1') }
}
# The same for two tiles at once, 64 outputs a pass, whose bytes are in two's complement and stand 1,024 by 1,024 in turn. r12, r9 and r8 are the first tile's as above, r20 is where the second one's sums go; its output tables stand $apart
# behind the first one's. A store that doesn't keep the sums goes on to the next 32 outputs. Loses r20 to r22.
function DeepTiles([int]$apart) {
    if ($Emulate -and !$Touch) {
        Put 7 23 $longAt; foreach ($one in @(0, 0), @(2, 4), @(12, 8), @(9, 12), @(5, 16), @(8, 44), @(20, 48)) { Keep $one[0] 7 $one[1] }; Call 'settle'
        foreach ($g in 0..($Groups - 1)) {
            if ($g) { Sum 27 27 25 }
            foreach ($t in 0, 1) {
                $n = "$g$t"; $planes = $t ? 48 : 12; Put 7 23 $longAt; Get 1 7 4; Keep 1 7 20; Get 1 7 44; if ($t) { Put 1 1 $apart }; Keep 1 7 40; Get 1 7 8; if ($t) { Put 1 1 1024 }; Keep 1 7 24; Get 1 7 $planes; if ($g) { Get 2 7 16; Sum 1 1 2; Keep 1 7 $planes }; Keep 1 7 28; Keep 27 7 32
                Label "deep_span$n"; Put 7 23 $longAt; Get 1 7 0; Left 1 1 1; Keep 1 7 36; Call 'byte_zero'; Label "deep_set$n"; Put 7 23 $longAt; Get 10 7 32; Get 12 7 24; Call 'byte_set'; Put 7 23 $longAt; Get 1 7 32; Put 1 1 8192; Keep 1 7 32; Get 1 7 24; Put 1 1 8192; Keep 1 7 24; Get 1 7 36; Mov 1 1 -1; Keep 1 7 36; IfMoreThan 1 0 "deep_set$n"
                Call 'byte_out'; Put 7 23 $longAt; Get 1 7 20; Mov 1 1 -1; Keep 1 7 20; IfMoreThan 1 0 "deep_span$n"
            }
        }; Put 7 23 $longAt; Get 20 7 28; return
    }
    function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
    function Adds([int]$count, [string]$name, [int]$table) { Around $count $name $table; foreach ($b in 0..7) { if ($Touch) { foreach ($r in 10, 12) { $script:k.Load('vload', 0, $r, 0); Mov $r $r 2048 } } else { With 10 2048; With 12 2048; $script:k.Steps.Add(@{ Op = 'hmx-pair'; Act = 'act-ub-cm'; s = 10; t = 11; Wt = 'wt-b-deep'; u = 12; v = 13 }) } }; $script:k.Op('endloop0') }
    function Take([int]$r) { if ($Touch) { $script:k.Load('vload', 0, $r, 0) } else { $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = $r }) } }
    function Table([int]$r) { Take $r; if ($Touch) { Mov $r $r 256 } else { With $r 256 } }
    function Read { foreach ($one in @(9, 7), @(20, 22)) { $to, $by = $one; if ($to -eq 20) { Table $by }; if ($Touch) { $script:k.Store('vstore', 0, $to, 0); Mov $to $to 2048; Table $by; $script:k.Store('vstore', 0, $to, 0); Mov $to $to 2048; continue }; With $to 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = $to; t = 28 }); Table $by; With $to 2048; $script:k.Steps.Add(@{ Op = 'mxmem-after-sat-ub'; s = $to; t = 28 }) } }
    Mov 4 12; Mov 3 9; Mov 21 20; Mov 6 0; Mov 7 8; Put 22 8 $apart; Table 7
    Mov 10 27; Imm 0 4; Adds 0 'deep_first'; Get 1 23 $w_.Ends; Get 0 1 -2048; Get 0 1 -4096; Tell; Keep 16 23 $w_.Multiplied; Mov 0 6 -4; IfMoreThan 0 0 'deep_more'; Goto 'deep_read'; Label 'deep_more'; Adds 0 'deep_rest'; Label 'deep_read'; Read
    Mov 1 2 -1; IfMoreThan 1 0 'deep_spans'; Goto 'deep_done'; Label 'deep_spans'; $script:k.Loop(1, 1, 'deep_span'); Take 7; Adds 6 'deep_adds' 7; Read; $script:k.Op('endloop1'); Label 'deep_done'
    for ($g = 1; $g -lt $Groups; $g++) { Sum 27 27 25; Sum 3 3 5; Sum 21 21 5; Mov 10 27; Mov 12 4; Mov 9 3; Mov 20 21; Mov 7 8; Put 22 8 $apart; $script:k.Loop(1, 2, "deep_span$g"); Take 7; Adds 6 "deep_adds$g" 7; Read; $script:k.Op('endloop1') }
}
function Add-ByteStandParts {
    # the matrix unit's stand-in for bytes, as Add-LongStandParts': 16 times four rows of 32 int32 at 128 behind $longAt
    Part 'byte_zero' 'Group' { Put 1 23 ($longAt + 128); Imm 2 64; $script:k.R3('vxor', 0, 0, 0); $script:k.Loop(0, 2, 'byte_clear'); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; $script:k.Op('endloop0'); $script:k.Op('return') }
    Part 'byte_set' 'Group' {
        Put 3 23 ($longAt + 128); Mov 5 10; Imm 4 0x80808080L; $script:k.R2('vsplat', 31, 4); Imm 10 7; Imm 13 0x01010101; Imm 4 16; $script:k.Loop(1, 4, 'byte_rows')
        foreach ($r in 0..3) { $script:k.Load('vload', (8 + $r), 3, (128 * $r)) }; Mov 1 12; Mov 2 5; Imm 4 4; $script:k.R3('vxor', 24, 24, 24); $script:k.Loop(0, 4, 'byte_blocks'); $script:k.Load('vload', 16, 2, 0); $script:k.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13)
        foreach ($i in 0..7) { $script:k.Load('vload', 16, 1, 128 * $i); if (!$Deep) { $script:k.R3('vand', 17, 16, 31); $script:k.R3('vlsr-uw', 18, 17, 10); $script:k.R3('vsub-w', 17, 17, 18); $script:k.R3('vxor', 16, 16, 17) }; $script:k.R3('vxor', 16, 16, 31); foreach ($r in 0..3) { Get 11 2 (32 * $r + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }; Put 1 1 ($Deep ? 2048 : 1024); Put 2 2 2048; $script:k.Op('endloop0')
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
