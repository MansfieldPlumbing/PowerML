# The matrix unit and the row threads at once (README, "Design"): the two roles, as steps, for New-MlphalfLibrary.ps1, which dot-sources this and calls
# Add-MatrixRole in the matrix thread and Add-RowRole in a row thread. The passes in the matrix unit's order, k = 0 to 33: up(0), up(1), down(0), up(2), down(1),
# ... up(16), down(15), down(16). So up is k = 0 or odd below 32; its slice (k + 1) / 2; down's slice k / 2 - 1, and 16 at k = 33.
# Every progress word only counts up and has one writer: record + 512 tiles multiplied; + 1,280 + 128 w row thread w's tiles folded; + 3,584 + 128 w its
# slices whose row stage is done. Labels named hook_* emit nothing: the PC's check of the order of events stands its own code there.

# ---- ask for the next tile of the call in that order, if there is one: r20 its number, r16 its place in its pass. Record + 200 its pass, + 204 and + 208
# where gate and up's and down's next weights stand in buffer 2. r1 to r6, r15 and predicate 0 are lost
function Add-Ask {
    $n = $script:labels++
    & $imm 1 $Total; & $op @{Op = 'gtu'; d = 0; s = 1; t = 20 }; & $op @{Op = 'jump-p'; u = 0; Label = "more_$n" }; & $jump "none_$n"
    & $label "more_$n"
    if ($Projections) {
        # the projections' tiles are all of one size and stand one after another
        & $imm 6 $UpWeights; & $read 2 23 204; & $r3 'add' 3 2 6; & $write 23 204 3
    } else {
    & $read 1 23 200; & $when 1 0 "up_$n"; & $imm 2 1; & $r3 'and' 2 1 2; & $when 2 0 "down_$n"; & $when 1 33 "down_$n"
    foreach ($kind in @(@('up_', 204, $UpWeights, $UpTiles, ($DownTiles * $DownWeights)), @('down_', 208, $DownWeights, $DownTiles, ($UpTiles * $UpWeights)))) {
        & $label "$($kind[0])$n"
        & $imm 6 $kind[2]; & $read 2 23 $kind[1]; & $r3 'add' 3 2 6; & $write 23 $kind[1] 3
        & $more 16 1; & $imm 1 $kind[3]; & $op @{Op = 'gtu'; d = 0; s = 1; t = 16 }; & $op @{Op = 'jump-p'; u = 0; Label = "send_$n" }
        & $imm 1 $kind[4]; & $r3 'add' 3 3 1; & $write 23 $kind[1] 3; & $op @{Op = 'imm'; d = 16; i = 0 }; & $read 1 23 200; & $more 1 1; & $write 23 200 1
        & $jump "send_$n"
    }
    }
    & $label "send_$n"
    & $imm 5 ($Places - 1); & $r3 'and' 3 20 5; & $imm 5 $UpWeights; & $r3 'mpyi' 3 3 5; & $r3 'add' 3 3 18; & $place 3 3 $RingAt
    & $next; & $imm 5 ($Places - 1); & $r3 'and' 5 20 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $r3 'add' 5 5 23; & $write 5 144 1; & $send
    & $more 20 1
    & $label "none_$n"
}

# ---- queue the fold tables of slice r19 + 1 into their places (slice mod 4). They stand in the chain before that slice's first weights, which are waited for
# before its first multiply, so no wait of their own. r1 to r6, r15 are lost
function Add-Tables {
    $parts = @(@($UpTablesFrom, $UpTablesAt, $UpSlice), @($DownTablesFrom, $DownTablesAt, $DownSlice)); if ($Projections) { $parts = @(, $parts[0]) }
    foreach ($part in $parts) {
        & $op @{Op = 'addi'; d = 1; s = 19; i = 1 }; & $imm 5 $part[2]; & $r3 'mpyi' 2 1 5; & $r3 'add' 2 2 21; & $place 2 2 (4096 + $part[0])
        & $imm 5 ($TableSlices - 1); & $r3 'and' 3 1 5; & $imm 5 $part[2]; & $r3 'mpyi' 3 3 5; & $r3 'add' 3 3 18; & $place 3 3 $part[1]
        & $imm 6 $part[2]; & $next; & $send
    }
}

# ---- one pass of the matrix unit. r17 the tile of all, r18 fast memory, r19 the pass's slice, r21 buffer 2, r23 record, r24 the tile in the pass
function Add-Pass([string]$n, [bool]$down, [bool]$queue) {
    [int]$count = $down ? $DownTiles : $UpTiles; [int]$groups = $down ? 8 : ($OutProj ? 24 : 40)
    & $op @{Op = 'imm'; d = 24; i = 0 }
    & $label "tile_$n"
    & $imm 5 ($Places - 1); & $r3 'and' 5 17 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 2 }; & $r3 'add' 5 5 23; & $read 1 5 144
    & $from; & $wait; & $to 84
    Add-Ask
    # a place for the planes: every thread has folded the tile that stood there
    & $from; foreach ($w in 0..($Threads - 1)) { & $above (1280 + 128 * $w) 17 $Behind 176 }; & $to 88
    if ($down) {
        # the slice's codes: every thread has done its row stage of this slice
        & $when 24 0 "first_$n"; & $jump "coded_$n"
        & $label "first_$n"; & $from; foreach ($w in 0..($Threads - 1)) { & $above ($CodedWords + 128 * $w) 19 0 176 }; & $to 92
        & $label "coded_$n"
    }
    if ($queue) {
        # at the slice's first tile: the tables of the slice after it (the place's last user, four slices back, has long been folded)
        & $when 24 0 "ahead_$n"; & $jump "kept_$n"
        & $label "ahead_$n"
        # the projections have no down pass to hold N's two places apart: no tile of slice s before every thread has converted slice s - 2
        if ($Projections) { & $from; foreach ($w in 0..($Threads - 1)) { & $above ($CodedWords + 128 * $w) 19 2 176 }; & $to 92 }
        & $imm 1 ($Pieces - 1); & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = "queue_$n" }; & $jump "kept_$n"
        & $label "queue_$n"
        Add-Tables
        & $label "kept_$n"
    }
    & $from
    if ($down) { & $place 10 18 $CodesAt; & $imm 5 1; & $r3 'and' 5 19 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 16 }; & $r3 'add' 10 10 5 } else { & $place 10 18 $ActsAt }
    # out_proj: the second half of a tile starts 24 groups of 8,192 bytes of codes further on
    if ($OutProj) { & $imm 5 1; & $r3 'and' 5 17 5; & $imm 1 196608; & $r3 'mpyi' 5 5 1; & $r3 'add' 10 10 5 }
    & $imm 5 ($Places - 1); & $r3 'and' 12 17 5; & $imm 5 $UpWeights; & $op @{Op = 'mpyi'; d = 12; s = 12; t = 5 }; & $r3 'add' 12 12 18; & $place 12 12 $RingAt
    & $imm 5 ($PlanePlaces - 1); & $r3 'and' 9 17 5; & $imm 5 $UpPlanes; & $op @{Op = 'mpyi'; d = 9; s = 9; t = 5 }; & $place 1 18 $PlanesAt; & $r3 'add' 9 9 1
    & $op @{Op = 'imm'; d = 11; i = 31 }; & $imm 13 128; & $imm 2 2048; & $imm 3 256; & $imm 4 4096; & $place 8 18 $ColsAt; & $imm 7 $groups
    & $op @{Op = 'loop0-r'; s = 7; Label = "groups_$n" }; & $label "groups_$n"
    & $op @{Op = 'mxclracc' }
    foreach ($b in 0..3) { & $op @{Op = 'imm'; d = 11; i = 31 }; & $op @{Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }; $script:emitted++; & $r3 'add' 10 10 2; & $r3 'add' 12 12 3 }
    & $op @{Op = 'imm'; d = 11; i = 0 }
    foreach ($p in 0..1) { & $op @{Op = 'addi'; d = 6; s = 8; i = (256 * $p) }; & $op @{Op = 'bias-mxmem2'; s = 6 }; & $op @{Op = 'addi'; d = 5; s = 9; i = (2048 * $p) }; & $op @{Op = 'mxmem-after-retain-ub'; s = 5; t = 11 } }
    & $r3 'add' 9 9 4
    & $op @{Op = 'endloop0' }
    & $op @{Op = 'addi'; d = 5; s = 9; i = -2048 }; & $read 5 5 0; & $op @{Op = 'syncht' }; & $to 80
    & $op @{Op = 'addi'; d = 5; s = 17; i = 1 }; & $op @{Op = 'syncht' }; & $write 23 512 5
    & $more 17 1; & $more 24 1; & $imm 1 $count; & $op @{Op = 'gtu'; d = 0; s = 1; t = 24 }; & $op @{Op = 'jump-p'; u = 0; Label = "tile_$n" }
}

function Add-MatrixRole {
    # one chain, during the join: column tables, parameters, slices 0 and 1's fold tables, three tiles' weights (7 descriptors of the ring's 8)
    & $place 2 21 (4096 + $ColsFrom); & $place 3 18 $ColsAt; & $imm 6 4096; & $next; & $send
    & $place 2 21 4096; & $place 3 18 $ParamsAt; & $imm 6 $ParamsBytes; & $next; & $send
    & $place 2 21 (4096 + $UpTablesFrom); & $place 3 18 $UpTablesAt; & $imm 6 (2 * $UpSlice); & $next; & $send
    if ($OutProj) { & $place 2 21 (4096 + $CodesFrom); & $place 3 18 $ActsAt; & $imm 6 $CodesBytes; & $next; & $send }
    if (!$Projections) { & $place 2 21 (4096 + $DownTablesFrom); & $place 3 18 $DownTablesAt; & $imm 6 (2 * $DownSlice); & $next; & $send }
    & $op @{Op = 'imm'; d = 5; i = 0 }; & $write 23 200 5; & $place 5 21 (4096 + $WeightsFrom); & $write 23 204 5; & $place 5 5 ($UpTiles * $UpWeights); & $write 23 208 5
    & $op @{Op = 'imm'; d = 20; i = 0 }; & $op @{Op = 'imm'; d = 16; i = 0 }
    foreach ($one in 1..($Places - 1)) { Add-Ask }
    & $to 72
    # every row's activations, from all four threads, before the first multiply
    & $from; & $op @{Op = 'imm'; d = 17; i = 0 }; foreach ($w in 0..($Threads - 1)) { & $above ($ActsWords + 128 * $w) 17 0 176 }; & $to 64
    & $op @{Op = 'hwticks'; d = 14 }; & $write 23 136 14
    & $op @{Op = 'imm'; d = 17; i = 0 }; & $op @{Op = 'imm'; d = 19; i = 0 }
    Add-Pass 'first' $false $false
    if ($Projections) {
        # slices of 64 tiles one after another: qkv's five, then z's three
        & $label 'slices'
        & $more 19 1; Add-Pass 'up' $false $true
        & $imm 1 ($Pieces - 1); & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'slices' }
        return
    }
    & $label 'pair'
    & $more 19 1; Add-Pass 'up' $false $true
    & $more 19 -1; Add-Pass 'down' $true $false
    & $more 19 1; & $imm 1 ($Pieces - 1); & $op @{Op = 'gtu'; d = 0; s = 1; t = 19 }; & $op @{Op = 'jump-p'; u = 0; Label = 'pair' }
    Add-Pass 'last' $true $false
}

# ---- a row thread: one unit at a time, a tile if one is ready (this frees a place), else one row of the row stage if ready, else a pause. What it is at stands in
# its work room (21,760, free): + 0 the next tile's pass, + 4 its place in the pass, + 8 the row stage's slice, + 12 its row of 16, + 16 the tiles folded at which
# that slice is ready (64, 128, then 224 more each), + 20 pauses since the last unit. r23 the tiles folded; r16, r17, r22 and r26 are set for each unit
function Add-RowRole {
    [int]$State = 21760
    $at = { & $imm 1 $State; & $r3 'add' 5 19 1 }
    & $label 'hook_state'
    & $at; & $op @{Op = 'imm'; d = 1; i = 0 }; foreach ($o in 0, 4, 8, 12, 20) { & $write 5 $o 1 }; & $imm 1 $UpTiles; & $write 5 16 1
    & $op @{Op = 'imm'; d = 23; i = 0 }
    & $label 'unit'
    & $at; & $read 1 21 512; & $op @{Op = 'gtu'; d = 0; s = 1; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = 'tile' }
    & $read 1 5 8; & $imm 2 $Pieces; & $op @{Op = 'gtu'; d = 0; s = 2; t = 1 }; & $op @{Op = 'jump-p'; u = 0; Label = 'rows_left' }
    & $imm 1 $Total; & $op @{Op = 'gtu'; d = 0; s = 1; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = 'idle' }
    & $jump 'finished'
    & $label 'rows_left'; & $read 2 5 16; & $op @{Op = 'gtu'; d = 0; s = 2; t = 23 }; & $op @{Op = 'jump-p'; u = 0; Label = 'idle' }
    & $jump 'row'
    & $label 'idle'; & $read 1 5 20; & $more 1 1; & $write 5 20 1; & $imm 2 33554432; & $op @{Op = 'gtu'; d = 0; s = 1; t = 2 }; & $op @{Op = 'jump-p'; u = 0; Label = 'gave' }
    & $op @{Op = 'pause'; i = 8 }; & $jump 'unit'
    # waited too long: say so, let the others finish
    & $label 'gave'; & $op @{Op = 'imm'; d = 1; i = 1 }; & $write 21 176 1; & $op @{Op = 'asl-i'; d = 2; s = 27; i = 7 }; & $r3 'add' 2 21 2; & $imm 1 $Total; & $write 2 1280 1; & $imm 1 $Pieces; & $write 2 $CodedWords 1
    & $jump 'finished'

    # ---- a tile
    & $label 'tile'
    & $op @{Op = 'imm'; d = 1; i = 0 }; & $write 5 20 1
    & $read 1 5 0; & $read 26 5 4
    if ($Projections) { & $op @{Op = 'addi'; d = 17; s = 1; i = 0 }; & $jump 'take_up' }
    if (!$Projections) {
    & $when 1 0 'zeroth'; & $imm 2 1; & $r3 'and' 2 1 2; & $when 2 0 'even'; & $when 1 33 'final'
    & $op @{Op = 'addi'; d = 17; s = 1; i = 1 }; & $op @{Op = 'lsr-i'; d = 17; s = 17; i = 1 }; & $jump 'take_up'
    & $label 'zeroth'; & $op @{Op = 'imm'; d = 17; i = 0 }; & $jump 'take_up'
    & $label 'even'; & $op @{Op = 'lsr-i'; d = 17; s = 1; i = 1 }; & $op @{Op = 'addi'; d = 17; s = 17; i = -1 }; & $jump 'take_down'
    & $label 'final'; & $imm 17 ($Pieces - 1); & $jump 'take_down'
    }

    & $label 'take_up'
    & $mine; Add-Planes
    & $imm 5 ($TableSlices - 1); & $r3 'and' 5 17 5; & $imm 1 $UpSlice; & $r3 'mpyi' 5 5 1; & $imm 1 $UpTable; & $r3 'mpyi' 1 26 1; & $r3 'add' 1 1 5; & $place 2 20 $UpTablesAt; & $r3 'add' 1 1 2; & $op @{Op = 'addi'; d = 2; s = 1; i = ($OutProj ? 1536 : 2560) }
    & $place 22 20 $NAt; & $imm 5 1; & $r3 'and' 5 17 5; & $op @{Op = 'asl-i'; d = 5; s = 5; i = 19 }; & $r3 'add' 22 22 5
    if ($OutProj) {
        # r22: this thread's N of the tile r26 / 2; the first half folds there, the second into the work room, and is then added
        & $op @{Op = 'lsr-i'; d = 3; s = 26; i = 1 }; & $op @{Op = 'asl-i'; d = 3; s = 3; i = 13 }; & $r3 'add' 22 22 3; & $op @{Op = 'asl-i'; d = 5; s = 27; i = 11 }; & $r3 'add' 22 22 5; & $op @{Op = 'addi'; d = 3; s = 22; i = 0 }
        & $imm 5 1; & $r3 'and' 5 26 5; & $imm 6 0; & $op @{Op = 'gtu'; d = 0; s = 5; t = 6 }; & $op @{Op = 'jump-p'; u = 0; Label = 'second' }; & $jump 'folds'
        & $label 'second'; & $place 3 19 $FoldAt
        & $label 'folds'; & $imm 4 24; & $imm 5 1
    } else {
    & $op @{Op = 'asl-i'; d = 3; s = 26; i = 13 }; & $r3 'add' 3 3 22; & $op @{Op = 'asl-i'; d = 5; s = 27; i = 11 }; & $r3 'add' 3 3 5; & $imm 4 40; & $imm 5 1
    }
    & $label 'hook_up'
    Add-Kernel ([FoldKernels]::FoldPlanes('up'))
    if ($OutProj) {
        & $imm 5 1; & $r3 'and' 5 26 5; & $imm 6 0; & $op @{Op = 'gtu'; d = 0; s = 5; t = 6 }; & $op @{Op = 'jump-p'; u = 0; Label = 'add_half' }; & $jump 'added'
        & $label 'add_half'; & $place 6 19 $FoldAt; & $op @{Op = 'addi'; d = 7; s = 22; i = 0 }
        & $loop 16 'halves'
        & $load 0 6; & $load 1 7; & $r3 'vadd-w' 1 1 0; & $store 1 7; & $more 6 128; & $more 7 128
        & $op @{Op = 'endloop0' }
        & $label 'added'
    }
    & $label 'hook_up_end'
    Add-Folded; & $spent 116
    & $imm 3 $UpTiles; & $jump 'advance'

    if (!$Projections) {
    & $label 'take_down'
    & $mine; Add-Planes
    & $imm 5 ($TableSlices - 1); & $r3 'and' 5 17 5; & $imm 1 $DownSlice; & $r3 'mpyi' 5 5 1; & $imm 1 $DownTable; & $r3 'mpyi' 1 26 1; & $r3 'add' 1 1 5; & $place 2 20 $DownTablesAt; & $r3 'add' 1 1 2; & $op @{Op = 'addi'; d = 2; s = 1; i = 512 }
    & $place 3 19 $FoldAt; & $imm 4 8; & $imm 5 1
    & $label 'hook_down'
    Add-Kernel ([FoldKernels]::FoldPlanes('down'))
    & $addDown
    & $label 'hook_down_end'
    Add-Folded; & $spent 116
    & $imm 3 $DownTiles
    }

    # r3: the pass's tiles
    & $label 'advance'
    & $at; & $read 1 5 4; & $more 1 1; & $op @{Op = 'gtu'; d = 0; s = 3; t = 1 }; & $op @{Op = 'jump-p'; u = 0; Label = 'placed' }
    & $read 2 5 0; & $more 2 1; & $write 5 0 2; & $op @{Op = 'imm'; d = 1; i = 0 }
    & $label 'placed'; & $write 5 4 1; & $jump 'unit'

    # ---- one row of the row stage
    & $label 'row'
    & $op @{Op = 'imm'; d = 1; i = 0 }; & $write 5 20 1
    & $mine
    & $read 17 5 8; & $read 1 5 12; & $op @{Op = 'asl-i'; d = 16; s = 27; i = 4 }; & $r3 'add' 16 16 1
    & $place 22 20 $NAt; & $imm 1 1; & $r3 'and' 1 17 1; & $op @{Op = 'asl-i'; d = 1; s = 1; i = 19 }; & $r3 'add' 22 22 1
    & $label 'hook_row'
    if ($Projections) { Add-ProjectRow } else { Add-InnerRow }
    & $label 'hook_row_end'
    & $spent 100
    & $at; & $read 1 5 12; & $more 1 1; & $imm 2 16; & $op @{Op = 'gtu'; d = 0; s = 2; t = 1 }; & $op @{Op = 'jump-p'; u = 0; Label = 'rowed' }
    # the slice's 16 rows are done: its codes are in memory before the word says so
    & $read 2 5 8; & $op @{Op = 'syncht' }; & $op @{Op = 'addi'; d = 3; s = 2; i = 1 }; & $op @{Op = 'asl-i'; d = 4; s = 27; i = 7 }; & $r3 'add' 4 21 4; & $write 4 $CodedWords 3; & $write 5 8 3
    & $read 4 5 16; & $imm 1 ($Projections ? $UpTiles : 224); & $when 2 0 'early'; & $jump 'step'
    & $label 'early'; & $imm 1 $UpTiles
    & $label 'step'; & $r3 'add' 4 4 1; & $write 5 16 4; & $op @{Op = 'imm'; d = 1; i = 0 }
    & $label 'rowed'; & $write 5 12 1; & $jump 'unit'
    & $label 'finished'
}
