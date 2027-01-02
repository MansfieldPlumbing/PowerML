# The unpacking of 2-bit weights with their scales into 8-bit ones, at scale: the steps of the probe's program, for the phone and, with -Emulate, for QEMU. README.md.
# Dot-source it where PSC's HexagonExecution faculty and its Unpack.ps1 (transfer/hexagon-kernels) are loaded.
#
# A bite is what the matrix unit multiplies 64 rows by: 32 outputs by 5,120 inputs, 40 sets of 128. It comes as 42,368 bytes, codes and scales, and goes to the unit as 163,840 bytes of weight.sm.
# The first thread owns the unit and the copies. Hand h of H unpacks the bites h, h + H, h + 2 H ... into eight places that go round; a place is free once the unit has used it.
class UnpackedCall {
    static [int] $BiteBytes = 42368; static [int] $WeightBytes = 163840; static [int] $PlaneBytes = 24576; static [int] $GroupBytes = 327680; static [int] $Groups = 3; static [int] $Places = 8; static [int] $Ring = 16
    # Fast memory. Planes, what the hands count and the weights lie one behind the other, as they come out at the end.
    static [hashtable] Fast() { return @{ Planes = 0; Counts = 196608; Weights = 294912; Kept = 1605632; Codes = 1605632; Small = 2283520; Acts = 2287616; End = 3270656 } }
    # What goes in: three times 64 rows of codes, then the words that say what runs.
    static [int] $WordsAt = 983040; static [int] $InBytes = 983168
    static [string[]] $Words = @('Rows', 'Unit', 'Hands', 'Bites', 'Mask', 'Asks', 'Unpacks', 'Alone', 'Count', 'Used', 'Trail', 'Form')
    # Form, for what the unit's thread does between two bites: 1 a thread of its own does the copies, 2 a bite's end is told without a syncht, 4 copies by fours, 8 two more looks at the clock for each bite, to see what they cost.
    # What is given: 256 bytes of UnpackKernels' table, the unit's column tables at 1,024, the bites from 4,096 on.
    static [int] $Stream = 4096
    static [byte[]] Small() {
        [byte[]] $made = [byte[]]::new(4096); ([type]'UnpackKernels')::Table().CopyTo($made, 0); [int[]] $top = @(24, 16, 8, 1)
        for ([int] $p = 0; $p -lt 4; $p++) { for ([int] $c = 0; $c -lt 32; $c++) { [BitConverter]::GetBytes([uint32]($top[$p] -shl 10)).CopyTo($made, 1024 + 256 * $p + 4 * $c) } }   # bits 0, 8, 16 and 23 and up, as in yue2/phone-test/New-LowBitCheck.ps1
        return $made
    }
    static [int] $Never = 268435456
}
# how far into the output stack $n reaches, 1 to 4 the hands', 5 and 6 for -Emulate, and then the stand-in's room
function Get-UnpackedStacks([int]$n) { 4096 + [UnpackedCall]::Fast().Kept + 8192 * $n }

function New-UnpackedSteps([switch]$Emulate, [switch]$Stall) {
    $f = [UnpackedCall]::Fast(); $places = [UnpackedCall]::Places; $ring = [UnpackedCall]::Ring; $never = [UnpackedCall]::Never; $word = @{}; $at_ = [UnpackedCall]::WordsAt; foreach ($name in [UnpackedCall]::Words) { $word[$name] = $at_; $at_ += 4 }; $standAt = Get-UnpackedStacks 7
    # the record: 0 and 8 the ticks before and after, 44 done. A hand's words: 0 its next bite, 12 gone, 16 ticks unpacking, 20 ticks waiting. Here: how many bites' codes are here. Used: how many bites the unit has done
    $w_ = @{ Ticks = 1024; Quit = 176; Started = 256; Tail = 260; Head = 264; Finish = 268; Ends = 440; Used = 512; Form = 448; Grain = 452; GivenAt = 456; Here = 576; Given = 640; Copies = 704; Threads = 768; About = 832; Hands = 1280; Mine = 1792; Descriptors = 2048 }
    $h_ = @{ Limit = 0; Look = 0 }; $ofSmall = 32; $ofActs = 33
    $script:k = [StepList]::new('call'); $script:wired = [Collections.Generic.List[object]]::new(); $script:parts = [Collections.Generic.List[object]]::new(); $script:multiplies = 0; $script:turn = 0
    . "$PSScriptRoot/../bonsai-attention/AttentionCall.Steps.ps1"
    function Word([int]$d, [string]$name) { Put $d 20 $word[$name]; Get $d $d 0 }
    function With([int]$r, [int]$by) { $script:k.Steps.Add(@{ Op = 'addi'; d = $r; s = $r; i = $by; Pack = 1 }) }
    # goes to label $n if bit $bit of r{a} stands; r14 is lost
    function IfBit([int]$a, [int]$bit, [string]$n) { Imm 14 $bit; $script:k.R3('and', 14, $a, 14); $script:k.Steps.Add(@{ Op = 'imm'; d = 15; i = 0 }); $script:k.R3('gtu', 0, 14, 15); $script:k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = "call_$n" }) }
    # a thread at label $to, number $w of five; 5 is the one for the copies. For -Emulate its stack is the one behind the engine's
    function Thread([int]$w, [string]$to) {
        $n = $w -eq 4 ? 6 : $w + 1; Put 7 23 ($w_.Mine + 32 * $w); Keep 18 7 0; Keep 20 7 4; Keep 23 7 8; Imm 1 $w; Keep 1 7 12
        if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-UnpackedStacks $n); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; Tell; System 1; Mov 1 0; IfMoreThan 1 0 "made$w"; Put 0 23 ($w_.Mine + 32 * $w); Goto $to; Label "made$w" }
        else {
            Put 1 23 ($w_.About + 32 * $w); Imm 5 0; foreach ($o in 0, 4, 8, 12) { Keep 5 1 $o }; Imm 5 0x007F0000L; Keep 5 1 16; Imm 5 0xFFFEFF00L; Keep 5 1 20; Imm 5 8192; Keep 5 1 24; Put 5 23 ((Get-UnpackedStacks $n) - 8192); Keep 5 1 28; Tell
            Put 0 23 ($w_.Threads + 4 * $w); Mov 3 7; Far 2 $to; Import 'qurt_thread_create'
        }
    }
    # r{d} = the place of bite r{t} among $many
    function Place([int]$d, [int]$t, [int]$many, [long]$bytes, [long]$base) { Imm $d ($many - 1); $script:k.R3('and', $d, $t, $d); Times $d $d $bytes; Put $d $d $base; Sum $d $d 18 }

    # ======== the first thread. r16 bite, r17 bites to ask for, r18 fast memory, r20 input, r21 given, r22 bites that are here, r23 record, r24 next to ask for, r25 where the stream starts again, r26 bites, r27 times 64 rows
    $script:k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $script:k.Enter(); Put 21 21 4096
    Imm 0 0; foreach ($o in @(0, 4, 8, 12, 44; 0..7 | ForEach-Object { $w_.Ticks + 4 * $_ }; $w_.Quit, $w_.Started, $w_.Tail, $w_.Head, $w_.Finish, $w_.Here, $w_.Given, $w_.Copies; 0..3 | ForEach-Object { foreach ($o in 0, 12, 16, 20, 24) { $w_.Hands + 128 * $_ + $o } })) { Keep 0 23 $o }
    Word 1 'Used'; Keep 1 23 $w_.Used; Word 1 'Form'; Keep 1 23 $w_.Form; Imm 2 1; IfBit 1 4 'by_fours'; Goto 'by_ones'; Label 'by_fours'; Imm 2 4; Label 'by_ones'; Keep 2 23 $w_.Grain; Keep 21 23 $w_.GivenAt; Word 17 'Asks'; Word 25 'Mask'; Word 26 'Bites'; Word 27 'Rows'; Put 1 18 ($f.Planes + 6144); Keep 1 23 $w_.Ends
    $script:k.R3('vxor', 0, 0, 0); Mov 1 18; Imm 2 ($f.Weights / 128); $script:k.Loop(0, 2, 'clear'); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; $script:k.Op('endloop0'); Tell
    if ($Emulate) { Imm 0 0x50F00; Put 1 23 (Get-UnpackedStacks 5); foreach ($r in 2..5) { Imm $r 0 }; Imm 6 220; System 1; Mov 1 0; IfMoreThan 1 0 'engine_made'; Goto 'engine'; Label 'engine_made' }
    Send $ofSmall { Mov 10 21 } { Put 11 18 $f.Small } 4096; Send $ofActs { Mov 10 20 } { Put 11 18 $f.Acts } ([UnpackedCall]::WordsAt); Imm 24 0; Imm 22 0; Get 1 23 $w_.Form; IfBit 1 1 'no_copies'; Call 'pump'; Label 'no_copies'; Lock $false
    foreach ($w in 0..3) { Thread $w 'hand' }
    # the clock starts once all rows and the first eight bites' codes are here; for the unit alone, once its eight places are full and the hands are gone
    Wait { param($to) Put 1 23 ($w_.Descriptors + 64 * $ofActs); Done 2 1; IfMoreThan 2 0 $to } 'over' { Call 'pump_if' }
    # the copies' own thread starts once this one's copies are over: each thread has a DMA of its own, and so a chain of its own
    Get 1 23 $w_.Form; IfBit 1 1 'copies'; Goto 'copied'; Label 'copies'; if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }); Imm 1 0; Keep 1 23 $w_.Started }; Thread 4 'copier'; Label 'copied'; Wait { param($to) Get 2 23 $w_.Here; IfMoreThan 2 ($places - 1) $to } 'over' { Call 'pump_if' }
    Word 1 'Alone'; IfMoreThan 1 0 'alone'; $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0); Tell; Imm 1 1; Keep 1 23 $w_.Given; Goto 'timed'
    Label 'alone'; Tell; Imm 1 1; Keep 1 23 $w_.Given; Wait { param($to) Least 2 0; IfMoreThan 2 ($never - 1) $to } 'over'; $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 0)
    Label 'timed'; Word 1 'Trail'; IfMoreThan 1 0 'trail'; Goto 'over'
    # a bite: that it is done is told while the next one runs, and before the thread waits
    Label 'trail'; Imm 16 0; Imm 13 896; Imm 28 0; Imm 11 31; if (!$Emulate) { $script:k.Op('mxclracc') }
    Label 'bite'; Call 'pump_if'; Least 2 0; IfMore 2 16 'fed'; Call 'settle'; Since; Wait { param($to) Least 2 0; IfMore 2 16 $to } 'over' { Call 'pump_if' }; Spent ($w_.Ticks + 4); Label 'fed'
    Get 1 23 $w_.Form; IfBit 1 8 'clocks'; Goto 'unclocked'; Label 'clocks'; Clock; Mov 4 12; Clock; $script:k.R3('sub', 12, 12, 4); Keep 12 23 ($w_.Ticks + 8); Label 'unclocked'
    Word 1 'Unit'; IfMoreThan 1 0 'unit'; Goto 'bitten'; Label 'unit'; if (!$Emulate) { Imm 13 896; Imm 28 0; Imm 11 31 }
    Place 9 16 $places ([UnpackedCall]::PlaneBytes) $f.Planes; Put 8 18 ($f.Small + 1024)
    foreach ($g in 0..([UnpackedCall]::Groups - 1)) {
        if ($g) { IfMoreThan 27 $g "rows$g"; Goto 'rowed'; Label "rows$g" }; Place 12 16 $places ([UnpackedCall]::WeightBytes) $f.Weights; Put 10 18 ($f.Acts + $g * [UnpackedCall]::GroupBytes)
        if ($Emulate) { Call 'stand'; Mov 9 9 8192; if (!$g) { Call 'settle' } }
        else {
            # all 5,120 inputs add up, then four bytes of each sum go out; the last store doesn't keep the sums, which empties them
            foreach ($part in @($g ? , @('all', 40) : @('start', 8), @('rest', 32))) {
                Imm 7 $part[1]; $script:k.Loop(0, 7, "$($part[0])$g"); foreach ($b in 0..3) { With 10 2048; With 12 1024; $script:k.Steps.Add(@{ Op = 'mxmpy-w4a8-cm'; s = 10; t = 11; u = 12; v = 13 }); $script:multiplies++ }; $script:k.Op('endloop0'); if ($part[0] -eq 'start') { Call 'settle' }
            }
            foreach ($p in 0..3) { Mov 6 8 (256 * $p); $script:k.Steps.Add(@{ Op = 'bias-mxmem2'; s = 6 }); $script:k.Steps.Add(@{ Op = ($p -eq 3 ? 'mxmem-after-ub' : 'mxmem-after-retain-ub'); s = 9; t = 28 }); Mov 9 9 2048 }
        }
    }
    Label 'rowed'; Mov 1 9 -2048; Keep 1 23 $w_.Ends; Label 'bitten'; Mov 16 16 1; IfMore 26 16 'bite'; Call 'settle'; $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8)
    Label 'over'
    if ($Emulate) { foreach ($w in 0..3) { Label "stay$w"; Breathe; Get 2 23 ($w_.Hands + 128 * $w + 12); IfMoreThan 2 0 "went$w"; Goto "stay$w"; Label "went$w" }; Get 1 23 $w_.Form; IfBit 1 1 'copier_wait'; Goto 'copier_gone'; Label 'copier_wait'; Breathe; Get 2 23 $w_.Copies; IfMoreThan 2 0 'copier_gone'; Goto 'copier_wait'; Label 'copier_gone'
        Imm 2 1; Keep 2 23 $w_.Finish; Label 'engine_wait'; Breathe; Get 2 23 $w_.Finish; IfMoreThan 2 1 'engine_gone'; Goto 'engine_wait'; Label 'engine_gone' }
    else { foreach ($w in 0..3) { Get 0 23 ($w_.Threads + 4 * $w); Put 1 23 788; Import 'qurt_thread_join' }; Get 1 23 $w_.Copies; IfMoreThan 1 0 'join_copier'; Goto 'joined'; Label 'join_copier'; Get 0 23 ($w_.Threads + 16); Put 1 23 788; Import 'qurt_thread_join'; Label 'joined' }
    Word 1 'Trail'; IfMoreThan 1 0 'trailed'; $script:k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $script:k.Store('store-d', 0, 23, 8); Label 'trailed'
    if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; Lock $true
    Mov 1 18; Put 3 23 4096; Imm 2 ($f.Kept / 128); $script:k.Loop(0, 2, 'out'); $script:k.Load('vload', 0, 1, 0); $script:k.Store('vstore', 0, 3, 0); Mov 1 1 128; Mov 3 3 128; $script:k.Op('endloop0')
    Get 1 23 $w_.Quit; Imm 0 1; IfIs 1 0 'fine'; Imm 0 2; Label 'fine'; Keep 0 23 44; $script:k.Leave()

    # ======== a hand. r16 its bite, r17 whether it counts, r18 fast memory, r19 when it started what it does, r20 which one it is, r21 input, r22 its words, r23 record, r24 ticks unpacking, r25 ticks waiting, r26 where it ends, r27 hands
    Label 'hand'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Lock $true; Get 18 16 0; Get 20 16 4; Get 23 16 8; Word 26 'Unpacks'; Word 27 'Hands'; Word 17 'Count'; Get 20 16 12
    Left 1 20 7; Put 22 23 $w_.Hands; Sum 22 22 1; Keep 29 22 24; Mov 16 20; Imm 24 0; Imm 25 0; IfMore 27 20 'works'; Goto 'gone'
    Label 'works'; Keep 16 22 0; Wait { param($to) Get 2 23 $w_.Given; IfMoreThan 2 0 $to } 'leave'; Clock; Mov 19 12
    Label 'mine'; IfMore 26 16 'go'; Goto 'gone'
    Label 'go'; Wait { param($to) Get 2 23 $w_.Used; Mov 2 2 $places; IfMore 2 16 $to } 'leave'; Wait { param($to) Get 2 23 $w_.Here; IfMore 2 16 $to } 'leave'; Clock; $script:k.R3('sub', 1, 12, 19); Sum 25 25 1; Mov 19 12
    # every plane that the unit made goes into the hand's sums before its place is used again
    IfMoreThan 17 0 'counts'; Goto 'counted'; Label 'counts'; IfMoreThan 16 ($places - 1) 'older'; Goto 'counted'; Label 'older'; Place 0 16 $places ([UnpackedCall]::PlaneBytes) $f.Planes; Times 1 20 ([UnpackedCall]::PlaneBytes); Put 1 1 $f.Counts; Sum 1 1 18; Call 'count'; Label 'counted'
    Place 0 16 $ring ([UnpackedCall]::BiteBytes) $f.Codes; Put 1 0 40960; Put 2 18 $f.Small; Place 3 16 $places ([UnpackedCall]::WeightBytes) $f.Weights; Imm 5 5; Call 'unpack'
    Tell; Clock; $script:k.R3('sub', 1, 12, 19); Sum 24 24 1; Mov 19 12; Sum 16 16 27; Keep 16 22 0; Goto 'mine'
    Label 'gone'; Keep 24 22 16; Keep 25 22 20; Tell; Imm 1 $never; Keep 1 22 0
    Label 'leave'; Get 29 22 24; Lock $false; Tell; Imm 1 1; Keep 1 22 12
    if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== the thread for the copies: nothing but asking and looking, until all bites are here. Registers as the first thread's
    Label 'copier'; $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 16 }); Mov 16 0; Get 18 16 0; Get 20 16 4; Get 23 16 8; Imm 24 0; Imm 22 0; Word 17 'Asks'; Word 25 'Mask'; Get 21 23 $w_.GivenAt
    Label 'copying'; Call 'pump'; IfMore 17 22 'copy_on'; Goto 'copies_over'; Label 'copy_on'; Get 2 23 $w_.Quit; IfIs 2 0 'copy_rest'; Goto 'copies_over'; Label 'copy_rest'; Breathe; Goto 'copying'
    Label 'copies_over'; if (!$Emulate) { $script:k.Steps.Add(@{ Op = 'dmwait'; d = 0 }) }; Tell; Imm 1 1; Keep 1 23 $w_.Copies; if ($Emulate) { Imm 0 0; Imm 6 93; System 1 } else { Imm 0 0; Import 'qurt_thread_exit' }

    # ======== routines
    Add-SendPart
    # Codes as far ahead as there are places, and then how many bites are here, in the order of asking. 32 descriptors for 16 places, and only what has been asked for is looked at: an older copy's "done" would stand there otherwise.
    # What doesn't come again is always here: then Here says so for good.
    Part 'pump_if' 'Plain' { Get 1 23 $w_.Form; IfBit 1 1 'not_mine'; Goto 'pump'; Label 'not_mine'; $script:k.Op('return') }
    Part 'pump' 'Plain' {
        $script:k.Steps.Add(@{ Op = 'allocframe'; Bytes = 8 }); Label 'asking'; IfMore 17 24 'wanted'; Goto 'asked'; Label 'wanted'; Least 4 0; Mov 4 4 ($ring + 1); Get 6 23 $w_.Grain; $script:k.R3('sub', 4, 4, 6); IfMore 4 24 'ask'; Goto 'asked'
        Label 'ask'; $script:k.R3('and', 10, 24, 25); Times 10 10 ([UnpackedCall]::BiteBytes); Put 10 10 ([UnpackedCall]::Stream); Sum 10 10 21; Place 11 24 $ring ([UnpackedCall]::BiteBytes) $f.Codes; Times 3 6 ([UnpackedCall]::BiteBytes)
        Imm 5 (2 * $ring - 1); $script:k.R3('and', 5, 24, 5); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Call 'send'; Get 6 23 $w_.Grain; Sum 24 24 6; Goto 'asking'
        # by fours nobody looks while the hands have four bites' codes and more before them
        Label 'asked'; IfMore 24 22 'look'; Goto 'looked'; Label 'look'; Get 6 23 $w_.Grain; IfIs 6 1 'looks'; Least 4 0; Mov 4 4 8; IfMore 4 22 'looks'; Goto 'looked'
        Label 'looks'; Imm 5 (2 * $ring - 1); $script:k.R3('and', 5, 22, 5); Left 5 5 6; Put 1 23 $w_.Descriptors; Sum 1 1 5; Done 2 1; IfMoreThan 2 0 'came'; Goto 'looked'; Label 'came'; Get 6 23 $w_.Grain; Sum 22 22 6; Goto 'asked'
        Label 'looked'; Mov 2 22; IfMore 17 22 'some'; Imm 2 $never; Label 'some'; Tell; Keep 2 23 $w_.Here; $script:k.Op('dealloc-return')
    }
    # r16 bites are done, once the last one's last plane has landed
    Part 'settle' 'Plain' { Word 1 'Unit'; IfMoreThan 1 0 'settles'; $script:k.Op('return'); Label 'settles'; Get 4 23 $w_.Ends; Get 5 4 0; Get 1 23 $w_.Form; IfBit 1 2 'quietly'; Tell; Keep 16 23 $w_.Used; $script:k.Op('return')
        # the word that is stored needs what was read, so it can't go out before
        Label 'quietly'; Imm 1 0; $script:k.R3('and', 5, 5, 1); Sum 5 5 16; Keep 5 23 $w_.Used; $script:k.Op('return') }
    Part 'count' 'Group' { Imm 2 ([UnpackedCall]::PlaneBytes / 128); $script:k.Loop(0, 2, 'counting'); $script:k.Load('vload', 0, 0, 0); $script:k.Load('vload', 1, 1, 0); $script:k.R3('vadd-w', 0, 0, 1); $script:k.Store('vstore', 0, 1, 0); Mov 0 0 128; Mov 1 1 128; $script:k.Op('endloop0'); $script:k.Op('return') }
    $script:parts.Add(@{ Name = 'unpack'; Mode = 'Plain'; Steps = @(@{ Op = 'label'; Name = 'call_unpack' }) + [UnpackKernels]::Unpack('unpack') })
    if ($Emulate) {
        # What the unit makes of 64 rows and a bite: r10 codes, r12 weights, r9 four planes. Keeps those and r16 to r27. A weight b stands for b to 127, and for 127 - b above it: 128 more is b or 128, and 255 - b.
        Part 'stand' 'Group' {
            Put 1 23 $standAt; Mov 2 12; Imm 3 0x80808080L; $script:k.R2('vsplat', 30, 3); Imm 3 0x01010101; $script:k.R2('vsplat', 31, 3); Imm 4 7; Imm 3 1280; $script:k.Loop(0, 3, 'open')
            $script:k.Load('vload', 0, 2, 0); $script:k.R3('vlsr-uw', 1, 0, 4); $script:k.R3('vand', 1, 1, 31); $script:k.R3('vasl-w', 2, 1, 4); $script:k.R3('vsub-w', 2, 2, 1); $script:k.R3('vxor', 0, 0, 30); $script:k.R3('vxor', 0, 0, 2); $script:k.Store('vstore', 0, 1, 0); Mov 1 1 128; Mov 2 2 128; $script:k.Op('endloop0')
            Mov 5 10; Mov 6 9; Imm 4 16; $script:k.Loop(1, 4, 'rows')
            foreach ($r in 0..3) { $script:k.R3('vxor', (8 + $r), (8 + $r), (8 + $r)) }; Put 1 23 $standAt; Mov 2 5; Imm 3 160; $script:k.R3('vxor', 24, 24, 24); Imm 13 0x01010101; $script:k.Loop(0, 3, 'blocks')
            $script:k.Load('vload', 16, 2, 0); $script:k.R3('vrmpy-acc-uw-ub-ub', 24, 16, 13); foreach ($i in 0..7) { $script:k.Load('vload', 16, 1, 128 * $i); foreach ($r in 0..3) { Get 11 2 (32 * $r + 4 * $i); $script:k.R3('vrmpy-acc-uw-ub-ub', (8 + $r), 16, 11) } }
            Mov 1 1 1024; Mov 2 2 2048; $script:k.Op('endloop0'); Put 1 23 ($standAt + 163840); $script:k.Store('vstore', 24, 1, 0); foreach ($r in 0..3) { Get 2 1 (32 * $r); foreach ($i in 1..7) { Get 3 1 (32 * $r + 4 * $i); Sum 2 2 3 }; Left 2 2 7; $script:k.R2('vsplat', 16, 2); $script:k.R3('vsub-w', (8 + $r), (8 + $r), 16) }
            Imm 3 255; $script:k.R2('vsplat', 20, 3)
            foreach ($p in 0..3) { $script:k.R3('vxor', 21, 21, 21); foreach ($r in 0..3) { Imm 3 (@(0, 8, 16, 23)[$p]); $script:k.R3('vlsr-uw', 16, (8 + $r), 3); $script:k.R3('vand', 16, 16, 20); Imm 3 (8 * $r); $script:k.R3('vasl-w', 16, 16, 3); $script:k.R3('vor', 21, 21, 16) }; Put 8 6 (2048 * $p); $script:k.Store('vstore', 21, 8, 0) }
            Mov 5 5 128; Mov 6 6 128; $script:k.Op('endloop1'); $script:k.Op('return')
        }
        $theirs = $script:parts; $script:parts = [Collections.Generic.List[object]]::new(); Add-StandParts; foreach ($one in $script:parts) { if ($one.Name -eq 'engine') { $theirs.Add($one) } }; $script:parts = $theirs
    }
    [pscustomobject]@{ Job = $script:k.Steps.ToArray(); Parts = $script:parts.ToArray(); Wired = $script:wired.ToArray(); Multiplies = $script:multiplies; OutputBytes = (Get-UnpackedStacks 7) + ($Emulate ? 164096 : 0) }
}
