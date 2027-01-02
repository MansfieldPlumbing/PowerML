# Sizes, places and orders of the feed-forward half's programs.
class FeedCall {
    static [int] $XBytes = 1310720; static [int] $CodeBytes = 327680; static [int] $PieceBytes = 65536; static [int] $Digests = 36
    static [int] $Arena = 0x41534E42; static [int] $SmallBytes = 53248; static [int] $Passes = 53248; static [int] $Stream = 57344; static [int] $Tiles = 3808; static [int] $Rooms = 9
    # the small tables' parts
    static [hashtable] Small() { return @{ Numbers = 0; Silu = 1024; Columns = 4096; Gains = 8192; Inner = 18432 } }
    static [string[]] $Numbers = @('Gains', 'Inner', 'GateUnit', 'InnerUnit', 'DownUnit', 'Share')
    # Fast memory. $groups of 64 rows, $places for a job's planes and $ring for a batch of weights, both powers of two. What the matrix unit touches comes first.
    # $interval: how many inputs the matrix unit adds up before it is read, 128, 1,024 or 5,120, a whole row of gate and up. 128 is the model as it is. The others need one step an output for so many inputs; down has 1,024 at most,
    # because its codes have a step for each 1,024. With them a job is four tiles, 128 columns, and a batch one job.
    static [hashtable] Form([int] $interval) {
        if ($interval -eq 128) { return @{ Interval = 128; Tiles = 1; Batch = 2; Jobs = 1728; RingBytes = 90112; JobBytes = 163840; GateSteps = 2688; PieceSteps = 640; GatePlanes = 163840; PiecePlanes = 32768 } }
        [int] $spans = 5120 / $interval; return @{ Interval = $interval; Tiles = 4; Batch = 1; Jobs = 432; RingBytes = 169984; JobBytes = 122880; GateSteps = 128 * $spans + 128; PieceSteps = 256; GatePlanes = 24576 * $spans; PiecePlanes = 24576 }
    }
    static [hashtable] Map([int] $groups, [int] $places, [int] $ring, [int] $interval) {
        [hashtable] $m = [FeedCall]::Form($interval); $m.Ring = 0; [int] $at = $ring * [int]$m.RingBytes
        $m.Planes = $at; $at += $places * $groups * [int]$m.JobBytes; $m.Codes = $at; $at += $groups * [FeedCall]::CodeBytes; $m.Inner = $at; $at += [FeedCall]::Rooms * $groups * [FeedCall]::PieceBytes
        $m.Small = $at; $at += [FeedCall]::SmallBytes; $m.Product = $at; $at += $groups * 262144; $m.X = $at; $at += $groups * [FeedCall]::XBytes
        # a hand's own: a row on its way to codes, then for each 64 rows 16 KB of gate's and up's sums and what down's sums are worth in each row, for two blocks
        $m.Work = $at; $m.Sums = 40960; $m.Into = 40960 + 16384 * $groups; $m.WorkBytes = ([int]$m.Into + 24576 * $groups + 2047) -band -2048; $at += 4 * [int]$m.WorkBytes; $m.End = $at
        return $m
    }
    # The 17 pieces of 1,024 of the 17,408 columns go through down in blocks: 0 to 4, 5 to 8, 9 to 12 and 13 to 16. Piece s has place s % 9, so a block's codes lie in one piece, and the next block's first piece never
    # takes a place that is still read: the matrix unit has work while its codes are made.
    static [int[][]] Blocks() { return [int[][]]@([int[]]@(0, 5), [int[]]@(5, 4), [int[]]@(9, 4), [int[]]@(13, 4)) }
    # Which tiles in which order: matrix, first output, first set of 128 inputs, sets. Gate and up come by turns, four tiles each. A block's part of down comes after the next piece's gate and up; its pieces stand as tiles of eight
    # sets, because each has its own seed.
    static [object[][]] Order() {
        [Collections.Generic.List[object[]]] $made = [Collections.Generic.List[object[]]]::new(); [int[][]] $blocks = [FeedCall]::Blocks(); [int] $b = 0
        for ([int] $s = 0; $s -le 17; $s++) {
            if ($s -lt 17) { for ([int] $t = 0; $t -lt 64; $t++) { [string] $name = 'gate'; if ($t -band 4) { $name = 'up' }; $made.Add([object[]]@($name, (1024 * $s + 128 * ($t -shr 3) + 32 * ($t -band 3)), 0, 40)) } }
            if ($b -lt 4) { [int[]] $one = $blocks[$b]; if ($s -eq $one[0] + $one[1]) { for ([int] $t = 0; $t -lt 160; $t++) { for ([int] $n = 0; $n -lt $one[1]; $n++) { $made.Add([object[]]@('down', (32 * $t), (8 * ($one[0] + $n)), 8)) } }; $b++ } }
        }
        return $made.ToArray()
    }
    # The same as passes, 32 bytes each: jobs, a batch's bytes, its weights' bytes, a job's bytes of steps and seeds, and in 8 bits each sets, tiles, the stage that every hand must have reached, and 0 for gate and up, for down 1 and the
    # place of the block's first piece. A job is a tile and a batch two jobs, or four tiles and one (Form): all their 2-bit weights, then each tile's steps and seeds.
    static [int[]] Table([int] $interval) {
        [hashtable] $f = [FeedCall]::Form($interval); [int] $t = [int]$f.Tiles; [int] $all = $t * [int]$f.Batch          # tiles of a job, of a batch
        [Collections.Generic.List[int]] $made = [Collections.Generic.List[int]]::new(); [int[][]] $blocks = [FeedCall]::Blocks(); [int] $b = 0
        for ([int] $s = 0; $s -le 17; $s++) {
            if ($s -lt 17) { $made.AddRange([int[]]@((64 / $t), ($all * (40960 + [int]$f.GateSteps)), ($all * 40960), ($t * [int]$f.GateSteps), (40 + 256 * $t + 65536), 0, 0, 0)) }
            if ($b -lt 4) { [int[]] $one = $blocks[$b]; if ($s -eq $one[0] + $one[1]) { [int] $n = $one[1]; $made.AddRange([int[]]@((160 / $t), ($all * $n * (8192 + [int]$f.PieceSteps)), ($all * $n * 8192), ($t * $n * [int]$f.PieceSteps), (8 * $n + 256 * $t + 65536 * ($s + 1) + 16777216 * (1 + $one[0] % 9)), 0, 0, 0)); $b++ } }
        }
        return $made.ToArray()
    }
}
