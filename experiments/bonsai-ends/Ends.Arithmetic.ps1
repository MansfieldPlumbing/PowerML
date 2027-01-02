# What stands around Bonsai's layers, for the PC: the table of tokens in the chip's packing, and each step's exact answer. Compiled by PSC.
# Codes (-1, 0, 1) and steps are BonsaiPlain's (../bonsai-layer-reference), tiles of the output table AttentionCallPlain's (../bonsai-attention).
class EndsPlain {
    # A token's row as EndKernels.TokenRow takes it, 1,152 bytes: 5,120 weights, five a byte, 40 steps as whole numbers over the row's power of two, and the shift to parts of 2^-20.
    # $least is the row's: a step is a whole number times 2^(least - 25).
    static [void] Pack([sbyte[]]$t, [double[]]$s, [int]$row, [int]$least, [byte[]]$made, [int]$at) {
        for ([int]$v = 0; $v -lt 8; $v++) {
            for ([int]$p = 0; $p -lt 128; $p++) {
                [int]$i = 5120 * $row + 640 * $v + 32 * ($p -band 3) + ($p -shr 2)
                [int]$all = 81 * ([int]$t[$i] + 1) + 27 * ([int]$t[$i + 128] + 1) + 9 * ([int]$t[$i + 256] + 1) + 3 * ([int]$t[$i + 384] + 1) + [int]$t[$i + 512] + 1
                $made[$at + 128 * $v + $p] = [byte][Math]::Floor([double](256 * $all + 242) / 243.0)
            }
        }
        for ([int]$g = 0; $g -lt 40; $g++) {
            [double]$exact = [Math]::ScaleB($s[40 * $row + $g], 25 - $least); [int]$w = [int]$exact; if ([double]$w -ne $exact -or $w -gt 8191) { throw 'A step is not whole, or too large for the transform.' }
            $made[$at + 1024 + 2 * $g] = [byte]($w -band 255); $made[$at + 1025 + 2 * $g] = [byte]($w -shr 8)
        }
        # the kernel's sums are 256 times the whole numbers, and the transform's 32 is still in them: x 2^20 = N 2^(least - 25 - 8 - 5 + 20)
        [int]$shift = 18 - $least; if ($shift -lt 1 -or $shift -gt 30) { throw 'The shift does not fit.' }
        $made[$at + 1104] = [byte]$shift; [int]$half = 1 -shl ($shift - 1); for ([int]$q = 0; $q -lt 4; $q++) { $made[$at + 1108 + $q] = [byte](($half -shr (8 * $q)) -band 255) }
    }
    # The same row by exact arithmetic, in parts of 2^-20, halves up. The sums are whole numbers that a double holds exactly.
    static [void] Token([sbyte[]]$t, [double[]]$s, [int]$row, [int]$least, [double[]]$signs, [int[]]$x, [int]$to) {
        [double[]]$y = [double[]]::new(5120)
        for ([int]$i = 0; $i -lt 5120; $i++) { $y[$i] = [double]$t[5120 * $row + $i] * [Math]::ScaleB($s[40 * $row + ($i -shr 7)], 25 - $least) }
        for ([int]$half = 1; $half -lt 1024; $half += $half) { for ([int]$i = 0; $i -lt 5120; $i++) { if (($i -band $half) -eq 0) { [double]$a = $y[$i]; [double]$b = $y[$i + $half]; $y[$i] = $a + $b; $y[$i + $half] = $a - $b } } }
        for ([int]$i = 0; $i -lt 5120; $i++) { $x[$to + $i] = [int][Math]::Floor([Math]::ScaleB($y[$i] * $signs[$i], $least - 10) + 0.5) }
    }
    # A bit for each number that is below zero, in EndKernels' order: bit 31 - n of a lane is vector n's
    static [void] Bits([double[]]$x, [byte[]]$made, [int]$at) { for ([int]$i = 0; $i -lt $x.Length; $i++) { if ($x[$i] -lt 0.0) { [EndsPlain]::Bit($i, $made, $at) } } }
    static [void] Bit([int]$i, [byte[]]$made, [int]$at) { [int]$bit = 31 - (($i -shr 5) -band 31); [int]$b = $at + 128 * ($i -shr 10) + 4 * ($i -band 31) + ($bit -shr 3); $made[$b] = [byte]([int]$made[$b] -bor (1 -shl ($bit -band 7))) }
    # Made-up weights in the chip's tiles, 1,088 bytes a set of 128 inputs and 128 more, for a run with no model at hand: codes -1, 0 and 1 in thirds, steps from 512 to 4,607, and the seeds that belong to them
    static [void] Made([uint32]$seed, [byte[]]$made, [int]$stream, [int]$tiles, [int]$groups, [int]$first, [int]$by) {
        [int]$bytes = 1088 * $groups + 128; [int]$table = 1024 * $groups; [long[]]$sum = [long[]]::new(32); [int[]]$all = [int[]]::new(32)
        for ([int]$k = $first; $k -lt $tiles; $k += $by) {
            [int]$at = $stream + $bytes * $k; [uint32]$x = [uint32](([long]$seed + 0x9E3779B9L * ($k + 1)) -band 4294967295L); [Array]::Clear($sum, 0, 32)
            for ([int]$g = 0; $g -lt $groups; $g++) {
                [Array]::Clear($all, 0, 32)
                for ([int]$b = 0; $b -lt 1024; $b++) {
                    $x = $x -bxor ($x -shl 13); $x = $x -bxor ($x -shr 17); $x = $x -bxor ($x -shl 5); [int]$byte = 0; [int]$rest = [int]($x -shr 8)
                    for ([int]$q = 0; $q -lt 8; $q += 2) { [int]$is = $rest % 3; $rest = [int][Math]::Floor([double]$rest / 3.0); if ($is -eq 2) { $byte = $byte -bor (3 -shl $q); $all[($b -band 127) -shr 2] -= 1 } elseif ($is -eq 1) { $byte = $byte -bor (1 -shl $q); $all[($b -band 127) -shr 2] += 1 } }
                    $made[$at + 1024 * $g + $b] = [byte]$byte
                }
                for ([int]$o = 0; $o -lt 32; $o++) {
                    $x = $x -bxor ($x -shl 13); $x = $x -bxor ($x -shr 17); $x = $x -bxor ($x -shl 5); [int]$step = 512 + [int]($x -shr 20); $sum[$o] -= 128L * $all[$o] * $step
                    [int]$to = $at + $table + 128 * ($g -shr 1) + 4 * $o + 2 * ($g -band 1); $made[$to] = [byte]($step -band 255); $made[$to + 1] = [byte]($step -shr 8)
                }
            }
            for ([int]$o = 0; $o -lt 32; $o++) { for ([int]$q = 0; $q -lt 4; $q++) { $made[$at + $table + 64 * $groups + 4 * $o + $q] = [byte](($sum[$o] -shr (8 * $q)) -band 255) } }
        }
    }
    # The $few largest of a row of whole sums after the penalty, equal ones by their place: places, then sums
    static [int[]] Likeliest([int[]]$n, [int]$at, [int]$count, [bool[]]$said, [int]$less, [int]$few) {
        [int[]]$made = [int[]]::new(2 * $few); for ([int]$q = 0; $q -lt $few; $q++) { $made[$q] = -1; $made[$few + $q] = -2147483648 }
        for ([int]$i = 0; $i -lt $count; $i++) {
            [int]$v = $n[$at + $i]; if ($said[$i]) { $v -= $less }; if ($v -le $made[2 * $few - 1]) { continue }
            [int]$to = $few - 1; while ($to -gt 0 -and $made[$few + $to - 1] -lt $v) { $made[$to] = $made[$to - 1]; $made[$few + $to] = $made[$few + $to - 1]; $to-- }
            $made[$to] = $i; $made[$few + $to] = $v
        }
        return $made
    }
    # The program's digest of $sets times 128 vectors of whole sums, four rows side by side, a hand's quarter of the tokens: 16 bytes. What fills the last set up is -2^30.
    static [byte[]] Digest([int[]]$n, [int]$width, [int]$first, [int]$count) {
        [uint32[]]$h = [uint32[]]::new(32); for ([int]$l = 0; $l -lt 32; $l++) { $h[$l] = [uint32]0x6A09E667 }; [int]$all = ($count + 1023) -band -1024
        for ([int]$i = 0; $i -lt $all; $i += 32) {
            for ([int]$r = 0; $r -lt 4; $r++) { for ([int]$l = 0; $l -lt 32; $l++) {
                    [int]$v = -1073741824; if ($i -lt $count) { $v = $n[$r * $width + $first + $i + $l] }; [uint32]$x = $h[$l] -bxor [BitConverter]::ToUInt32([BitConverter]::GetBytes($v), 0)
                    $x = $x -bxor ($x -shl 13); $x = $x -bxor ($x -shr 17); $x = $x -bxor ($x -shl 5); $h[$l] = [uint32](([long]$x + 0x3C6EF372L) -band 4294967295L)
                } }
        }
        [byte[]]$made = [byte[]]::new(16); for ([int]$q = 0; $q -lt 4; $q++) { [uint32]$x = [uint32]0; for ([int]$l = $q; $l -lt 32; $l += 4) { $x = $x -bxor $h[$l] }; [BitConverter]::GetBytes($x).CopyTo($made, 4 * $q) }; return $made
    }
}
