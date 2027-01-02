# From what Bonsai's last layer gives to the likeliest next tokens, in one call: final norm, output table, penalty, the K likeliest of 248,320, for 1 to 4 rows. README.md, "The end in one call".
# Dot-source it where ../bonsai-attention/AttentionCall.Program.ps1 and PSC's kernels (Rows, OneRow, Heads, Ends of transfer/hexagon-kernels) are loaded.
#
# Roles as there: the first thread owns the matrix unit and the copies, four hands do the rest. Each hand first takes one row through the norm to codes. Then it owns a quarter of the
# tokens, 1,940 tiles of 32: the tiles come by turns, hand 0's first, so a hand's tokens come in order, and each 1,024 go against its list of the likeliest as soon as they are there.
# So the sums of the table are never kept, and weights that are as large as three layers' need 2.4 MB of fast memory.
class EndCall {
    static [int] $Outputs = 248320; static [int] $Tiles = 7760; static [int] $Sets = 40; static [int] $Ring = 8; static [int] $RingBytes = 43648; static [int] $PlaneBytes = 163840; static [int] $Quarter = 62080
    static [hashtable] Fast() { return @{ Ring = 0; Planes = 352256; Codes = 1662976; Small = 1990656; X = 2002944; Said = 2084864; Work = 2116096; End = 2378240 } }
    static [hashtable] Small() { return @{ Numbers = 0; Columns = 1024; Gains = 2048; End = 12288 } }
    # what goes in: four rows of x, a bit for each token that was written before (by hands: 61 vectors a quarter), whether digests are wanted, how many rows are, and from 16 on each row's penalty
    static [int] $XBytes = 81920; static [int] $SaidBytes = 31232; static [int] $InBytes = 113280; static [int] $Stream = 12288
    # what comes out, behind the digests: the rows' lists, 256 bytes each, and then for each row what 1 in its sums is worth and the penalty in that unit
    static [int] $Lists = 45056; static [int] $OutBytes = 1413120
    static [int[]] Order([int]$tile) { return [int[]]@(($tile -band 3), ($tile -shr 2)) }
    static [int] Said([int]$token) { return 62464 * [int][Math]::Floor([double]$token / 62080.0) + $token % 62080 }
}

# $Few tokens a row come out. How many of the four rows are wanted stands in the input; the others cost nothing behind the fold, which makes four at once.
# -Slow, with -Emulate: hand 2 sleeps at every 64th tile, so that the other threads run ahead of it until all places are taken.
function New-EndCallSteps([switch]$Emulate, [switch]$Slow, [ValidateRange(1, 32)][int]$Few = 20) {
    # Called with a dot, the attention layer's function leaves its helpers here (Imm, Wait, Part ...), its record $w_ and its hands' rooms $h_, so there is one set of them.
    $theirs = . New-AttentionCallSteps -Emulate:$Emulate -Which half
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    $f = [EndCall]::Fast(); $s = [EndCall]::Small(); $stream = [EndCall]::Stream
    # a hand's room besides: sums of one set of 1,024 tokens for four rows where the turned row stood, lists, marks, and a record for each row
    # all behind what the attention layer's hands keep in their first 4,096 bytes, of which the norm's records and the digest are used here
    if ($h_.State -ne 4096 -or $w_.Mine + 128 -gt $w_.Descriptors -or $d_.End -lt 19) { throw 'The attention layer''s rooms have changed.' }; $h_.Turned = 4096; $h_.Codes = 28672
    $m_ = @{ Sums = 4096; Lists = 34816; Marks = 35840; Rows = 35968; Unit = 36224; Wanted = 36232 }
    foreach ($one in $theirs.Parts) { if ($one.Name -in 'send', 'digest_new', 'digest', 'digest_out', 'stand', 'engine', 'row_through', 'tile_codes') { $script:parts.Add($one) } }
    # only the first four rows are looked at here, so the routine that stands in for the matrix unit makes only those
    if ($Emulate) { $many = @($script:parts.Where({ $_.Name -eq 'stand' })[0].Steps.Where({ $_.Op -eq 'lo' -and $_.x -eq 4 -and $_.i -eq 16 })); if ($many.Count -ne 1) { throw 'The stand-in for the matrix unit has changed.' }; $many[0].i = 1 }

    # what belongs to row $r, if it is wanted
    function Wanted([int]$r, [scriptblock]$do) { if ($r) { $n = $script:turn++; Put 2 19 $m_.Wanted; Get 2 2 0; IfMoreThan 2 $r "row$n"; Goto "none$n"; Label "row$n"; & $do; Label "none$n" } else { & $do } }

    # ======== the first thread. r16 tile, r18 fast memory, r20 input, r21 given, r23 record, r24 next tile to send
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0)
    Imm 0 0; foreach ($o in @(44; 0..7 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Multiplied, $w_.Given; 0..3 | ForEach-Object { foreach ($o in 0, 4, 12) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    Put 21 21 4096; Put 1 20 ([EndCall]::XBytes + [EndCall]::SaidBytes); Get 3 1 0; Keep 3 23 $w_.Wants
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-AttentionCallStacks 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    Send 16 { Mov 10 20 } { Put 11 18 $f.X } ([EndCall]::XBytes); Send 17 { Put 10 20 ([EndCall]::XBytes) } { Put 11 18 $f.Said } ([EndCall]::SaidBytes); Send 18 { Mov 10 21 } { Put 11 18 $f.Small } $s.End
    Imm 24 0; Call 'ask'; Lock $false
    foreach ($w in 0..3) {
        Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 21 7 4; Keep 23 7 8; Imm 1 $w; Keep 1 7 12; Keep 20 7 16
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-AttentionCallStacks ($w + 1)); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto 'hand'; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-AttentionCallStacks ($w + 1)) - 8192); Keep 5 1 28; Tell
            Put 0 23 ($w_.Threads + 4 * $w); Mov 3 7; Far 2 'hand'; Import 'qurt_thread_create'
        }
    }
    Since; Wait { param($to) Put 1 23 ($w_.Descriptors + 64 * 18); Done 2 1; IfMoreThan 2 0 $to } 'over'; Tell; Imm 1 1; Keep 1 23 $w_.Given
    Wait { param($to) Get 2 23 ($w_.Hands + 4); IfMoreThan 2 1 $to } 'over'; Spent ($w_.Ticks + 0); Imm 16 0
    # A place has to be free before the copy is looked at: until then the tile isn't asked for, and its descriptor still says that the copy of 16 tiles ago is done.
    Label 'tile'; Since; Wait { param($to) Least 2 0; Mov 2 2 ([EndCall]::Ring); IfMore 2 16 $to } 'over' { Call 'ask' }; Spent ($w_.Ticks + 8); Call 'ask'
    Since; Wait { param($to) Imm 3 15; $script:k.R3('and', 2, 16, 3); Left 2 2 6; Put 1 23 $w_.Descriptors; Sum 1 1 2; Done 2 1; IfMoreThan 2 0 $to } 'over' { Call 'ask' }; Spent ($w_.Ticks + 4)
    Since; Put 10 18 $f.Codes; Imm 3 7; $script:k.R3('and', 9, 16, 3); Times 12 9 ([EndCall]::RingBytes); Sum 12 12 18; Times 9 9 ([EndCall]::PlaneBytes); Put 1 18 $f.Planes; Sum 9 9 1; Imm 7 ([EndCall]::Sets)
    if ($Emulate) { Label 'set'; Call 'stand'; Put 10 10 8192; Put 12 12 1024; Put 9 9 4096; Mov 7 7 -1; IfMoreThan 7 0 'set' }
    else {
        # the attention layer's pass: four blocks of 32 inputs add up, then low and high bytes of the sums go out
        Imm 13 128; Imm 2 2048; Imm 3 256; Imm 4 4096; Put 8 18 ($f.Small + $s.Columns); $script:k.Loop(0, 7, 'set'); $script:k.Op('mxclracc')
        foreach ($b in 0..3) { $script:k.Steps.Add(@{ Op = 'imm'; d = 11; i = 31 }); $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++; Sum 10 10 2; Sum 12 12 3 }
        $script:k.Steps.Add(@{ Op = 'imm'; d = 11; i = 0 }); foreach ($p in 0, 1) { Mov 6 8 (256 * $p); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 6 }); Mov 5 9 (2048 * $p); $script:k.Steps.Add(@{ Op = 'mxmem-after-retain-ub'; s = 5; t = 11 }) }
        Sum 9 9 4; $script:k.Op('endloop0'); Mov 5 9 -2048; Get 5 5 0
    }
    Tell; Mov 16 16 1; Keep 16 23 $w_.Multiplied; Spent ($w_.Ticks + 16); IfMoreThan 16 ([EndCall]::Tiles - 1) 'last'; Goto 'tile'; Label 'last'; Since
    Label 'over'
    if ($Emulate) { foreach ($w in 0..3) { Label "stay$w"; Breathe; Get 2 23 ($w_.Hands + 128 * $w + 12); IfMoreThan 2 0 "went$w"; Goto "stay$w"; Label "went$w" }; Imm 2 1; Keep 2 23 $w_.Finish; Label 'engine_wait'; Breathe; Get 2 23 $w_.Finish; IfMoreThan 2 1 'engine_gone'; Goto 'engine_wait'; Label 'engine_gone' }
    else { foreach ($w in 0..3) { Get 0 23 ($w_.Threads + 4 * $w); Put 1 23 788; Import 'qurt_thread_join' }; $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }
    Spent ($w_.Ticks + 20); Lock $true
    $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8); Get 1 23 $w_.Quit; Imm 0 1; Imm 14 0; $script:k.R3('eq', 0, 1, 14); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_fine' }); Imm 0 2; Keep 0 23 44; $script:k.Leave(); Label 'fine'; Imm 0 1; Keep 0 23 44; $script:k.Leave()

    # ======== a hand. r16 its tile of all, r17 where in the set its 32 tokens stand, r18 fast memory, r19 its room, r20 which one it is, r21 input, r22 its words: 0 its next tile, 4 stage, 12 gone; r23 record, r24 set, r25 row
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 21 16 16; Get 23 16 8; Get 20 16 12
    Left 1 20 16; Put 19 18 $f.Work; Sum 19 19 1; Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Put 1 19 $h_.Limit; Keep 29 1 4; Keep 20 22 0
    Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'
    Put 1 21 ([EndCall]::XBytes + [EndCall]::SaidBytes); Get 1 1 4; Put 2 19 $m_.Wanted; Keep 1 2 0
    # its row to codes
    Put 16 19 $h_.Times; Imm 1 80; Keep 1 16 0; $script:k.Float(1, [Math]::Pow(2, -20)); Keep 1 16 4; $script:k.Float(1, 1e-6); Keep 1 16 8; $script:k.Float(1, 1 / 5120); Keep 1 16 12; Put 1 18 $f.Small; Get 1 1 0; Keep 1 16 16; Imm 1 1; Keep 1 16 20
    Times 0 20 20480; Put 1 18 $f.X; Sum 0 0 1; Put 1 18 ($f.Small + $s.Gains); Mov 2 16
    Put 5 19 $h_.Record; Imm 4 40; Keep 4 5 0; Mov 4 16 24; Keep 4 5 4; Put 4 19 $m_.Unit; Keep 4 5 8; Put 3 19 $h_.Turned; Put 4 19 $h_.Codes; Call 'row_through'
    # what 1 in the row's sums is worth, and the penalty over that
    Put 16 19 $m_.Unit; Get 17 16 0; Put 1 18 $f.Small; Get 1 1 4; $script:k.R3('sfmpy', 17, 17, 1); Keep 17 16 0; [RowKernels]::Root($script:k, 6, 17, 7); $script:k.R3('sfmpy', 6, 6, 6)
    Put 1 21 ([EndCall]::XBytes + [EndCall]::SaidBytes + 16); Left 2 20 2; Sum 1 1 2; Get 1 1 0; $script:k.R3('sfmpy', 6, 6, 1); $script:k.Float(1, 0.5); $script:k.R3('sfadd', 6, 6, 1); $script:k.R2('conv-sf2w-chop', 6, 6); Keep 6 16 4; Tell; Imm 1 1; Keep 1 22 4
    IfMoreThan 20 0 'coded'
    Wait { param($to) Least 2 4; IfMoreThan 2 0 $to } 'leave'
    Put 0 18 ($f.Work + $h_.Codes); Put 1 18 $f.Codes; Imm 2 40; Imm 3 65536; Call 'tile_codes'
    Digest 0 @(, @({ Put 0 18 $f.Codes }, 160, 1, 2048)); Tell; Imm 1 2; Keep 1 22 4
    Label 'coded'; $script:k.R3('vxor', 0, 0, 0); Put 1 19 $m_.Lists; foreach ($v in 0..7) { $script:k.Store('vstore', 0, 1, 128 * $v) }
    foreach ($r in 0..3) { Put 1 19 ($m_.Rows + 32 * $r); foreach ($pair in @(0, 1), @(4, 512), @(12, -1073741824), @(16, $Few)) { Imm 2 $pair[1]; Keep 2 1 $pair[0] }; Times 2 20 ([EndCall]::Quarter); Keep 2 1 20 }
    Call 'digest_new'; Mov 16 20; Imm 17 0; Imm 24 0
    Label 'mine'; Wait { param($to) Get 2 23 $w_.Multiplied; IfMore 2 16 $to } 'leave'
    if ($Slow) { IfIs 20 2 'sleepy'; Goto 'awake'; Label 'sleepy'; Imm 3 252; $script:k.R3('and', 3, 16, 3); IfIs 3 0 'doze'; Goto 'awake'; Label 'doze'; Imm 13 2000; Label 'dozing'; Keep 13 19 2096; Breathe; Get 13 19 2096; Mov 13 13 -1; IfMoreThan 13 0 'dozing'; Label 'awake' }
    # the penalties, now that every row has its own
    IfMoreThan 16 3 'knows'; foreach ($r in 0..3) { Put 1 18 ($f.Work + 65536 * $r + $m_.Unit); Get 1 1 4; Put 2 19 ($m_.Rows + 32 * $r); Keep 1 2 8 }; Label 'knows'
    Imm 2 7; $script:k.R3('and', 2, 16, 2); Times 0 2 ([EndCall]::PlaneBytes); Put 1 18 $f.Planes; Sum 0 0 1; Times 1 2 ([EndCall]::RingBytes); Sum 1 1 18; Put 1 1 (1024 * [EndCall]::Sets); Put 2 1 (64 * [EndCall]::Sets); Left 3 17 9; Put 4 19 $m_.Sums; Sum 3 3 4; Imm 4 ([EndCall]::Sets); Call 'fold_four'
    Tell; Mov 16 16 4; Keep 16 22 0; Mov 17 17 1; IfMoreThan 17 31 'full'; IfMoreThan 16 ([EndCall]::Tiles - 1) 'short'; Goto 'mine'
    # the last set is not full
    Label 'short'; Imm 1 -1073741824; $script:k.R2('vsplat', 0, 1); Label 'fill'; Left 3 17 9; Put 4 19 $m_.Sums; Sum 3 3 4; foreach ($v in 0..3) { $script:k.Store('vstore', 0, 3, 128 * $v) }; Mov 17 17 1; IfMoreThan 17 31 'full'; Goto 'fill'
    Label 'full'; Put 0 19 $m_.Sums; Imm 1 1; Imm 2 128; Imm 3 0; Call 'digest'
    foreach ($r in 0..3) { Wanted $r {
        Put 0 19 ($m_.Sums + 128 * $r); Times 1 20 61; Sum 1 1 24; Left 1 1 7; Put 2 18 $f.Said; Sum 1 1 2; Put 2 19 ($m_.Rows + 32 * $r); Put 3 19 $m_.Marks; Call 'mark'
        Put 0 19 ($m_.Sums + 128 * $r); Put 1 19 $m_.Marks; Put 2 19 ($m_.Rows + 32 * $r); Put 3 19 ($m_.Lists + 256 * $r); Call 'pick'; Put 2 19 ($m_.Rows + 32 * $r); Get 1 2 20; Put 1 1 1024; Keep 1 2 20
    } }
    Mov 24 24 1; Imm 17 0; IfMoreThan 16 ([EndCall]::Tiles - 1) 'counted'; Goto 'mine'
    Label 'counted'; Imm 0 1; Call 'digest_out'; Tell; Imm 1 3; Keep 1 22 4; IfMoreThan 20 0 'leave'
    # hand 0 puts the four lists together
    Wait { param($to) Least 2 4; IfMoreThan 2 2 $to } 'leave'
    foreach ($r in 0..3) { Wanted $r {
        foreach ($w in 1..3) { Put 0 18 ($f.Work + 65536 * $w + $m_.Lists + 256 * $r); Imm 1 $Few; Put 3 19 ($m_.Lists + 256 * $r); Call 'join' }
        Put 0 19 ($m_.Lists + 256 * $r); Put 1 23 ([EndCall]::Lists + 256 * $r); foreach ($v in 0, 1) { $script:k.Load('vload', 0, 0, 128 * $v); $script:k.Store('vstore', 0, 1, 128 * $v) }
        Put 0 18 ($f.Work + 65536 * $r + $m_.Unit); Put 1 23 ([EndCall]::Lists + 1024 + 8 * $r); foreach ($o in 0, 4) { Get 2 0 $o; Keep 2 1 $o }
    } }
    Label 'leave'; Put 1 19 $h_.Limit; Get 29 1 4; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    # weights as far ahead as there are places. Takes r24 as it stands and moves it on. Twice as many descriptors as places: with as many, a slow copying thread could find the descriptor that
    # it has just finished already filled in again, without the link to the next one, and wait for ever. It did, in QEMU, on a busy computer.
    Part 'ask' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'asking'; IfMoreThan 24 ([EndCall]::Tiles - 1) 'asked'; Least 4 0; Mov 4 4 ([EndCall]::Ring); IfMore 4 24 'ask_tile'; Goto 'asked'
        Label 'ask_tile'; Times 10 24 ([EndCall]::RingBytes); Sum 10 10 21; Put 10 10 $stream; Imm 3 ([EndCall]::RingBytes); Imm 5 7; $script:k.R3('and', 5, 24, 5); Times 11 5 ([EndCall]::RingBytes); Sum 11 11 18; Imm 5 15; $script:k.R3('and', 5, 24, 5); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Mov 24 24 1; Goto 'asking'
        Label 'asked'; $script:k.Op('dealloc-return')
    }
    foreach ($one in @('mark', 'Mark'), @('pick', 'Pick'), @('join', 'Join')) { $script:parts.Add(@{ Name = $one[0]; Mode = 'Group'; Steps = @(@{ Op = 'label'; Name = "call_$($one[0])" }) + [EndKernels]::($one[1])($one[0]) }) }
    $script:parts.Add(@{ Name = 'fold_four'; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = 'call_fold_four' }) + [OneRowKernels]::FoldFour('fold_four') })
    if ([EndCall]::OutBytes -ne (Get-AttentionCallStacks 7)) { throw 'The output has another size.' }
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-AttentionCallStacks 7) }
}
