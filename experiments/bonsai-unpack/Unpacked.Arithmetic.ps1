# The PC side of the unpacking probe (Unpacked.Program.ps1), compiled by PSC: made-up bites, and exactly what has to come back.
# A bite: 40 sets of 1,024 bytes of 2-bit codes in weight.c's order (code of input i of output o in a block of 32 inputs: number 512 (i / 16) + 16 o + 4 (i % 4) + (i % 16) / 4, lowest bits first; 0, 1 and 3 for 0, 1
# and -1), then a byte for each output and set, 128 + an odd number m, at 128 (set / 4) + 4 o + set % 4. A weight is m, 0 or -m; as weight.sm wants it: m, 0 or 127 + m.
class UnpackedPlain {
    static [int] Code([byte[]]$all, [int]$at, [int]$block, [int]$o, [int]$i) { [int]$n = 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2); return ([int]$all[$at + 256 * $block + ($n -shr 2)] -shr (2 * ($n -band 3))) -band 3 }
    # every code that says -2 becomes 0; the scales get their top and lowest bits
    static [void] Mend([byte[]]$all, [int]$at) {
        for ([int]$i = 0; $i -lt 40960; $i++) { [int]$b = $all[$at + $i]; [int]$high = ($b -shr 1) -band 85; [int]$low = $b -band 85; $high = $high -band $low; $all[$at + $i] = [byte](($high -shl 1) -bor $low) }
        for ([int]$i = 40960; $i -lt 42240; $i++) { $all[$at + $i] = [byte]([int]$all[$at + $i] -bor 129) }
        for ([int]$i = 42240; $i -lt 42368; $i++) { $all[$at + $i] = [byte]0 }
    }
    # a bite as 8-bit weights: input i of output o of block b is byte 1,024 b + 128 (i / 4) + 4 o + i % 4
    static [void] Weights([byte[]]$all, [int]$at, [byte[]]$made, [int]$to) {
        for ([int]$b = 0; $b -lt 160; $b++) { [int]$set = $b -shr 2; for ([int]$o = 0; $o -lt 32; $o++) { [int]$m = [int]$all[$at + 40960 + 128 * ($set -shr 2) + 4 * $o + ($set -band 3)] -band 127
            for ([int]$i = 0; $i -lt 32; $i++) { [int]$c = [UnpackedPlain]::Code($all, $at, $b, $o, $i); [int]$v = 0; if ($c -eq 1) { $v = $m }; if ($c -eq 3) { $v = 127 + $m }; $made[$to + 1024 * $b + 128 * ($i -shr 2) + 4 * $o + ($i -band 3)] = [byte]$v } } }
    }
    # the unit's four planes for $groups times 64 rows: bits 0, 8, 16 and 23 and up of each sum
    static [void] Planes([byte[]]$all, [int]$at, [byte[]]$acts, [int]$groups, [byte[]]$made, [int]$to) {
        [int[]]$w = [int[]]::new(5120)
        for ([int]$o = 0; $o -lt 32; $o++) {
            for ([int]$n = 0; $n -lt 5120; $n++) { [int]$set = $n -shr 7; [int]$m = [int]$all[$at + 40960 + 128 * ($set -shr 2) + 4 * $o + ($set -band 3)] -band 127; [int]$c = [UnpackedPlain]::Code($all, $at, ($n -shr 5), $o, ($n -band 31)); [int]$v = 0; if ($c -eq 1) { $v = $m }; if ($c -eq 3) { $v = -$m }; $w[$n] = $v }
            for ([int]$g = 0; $g -lt $groups; $g++) { for ([int]$r = 0; $r -lt 64; $r++) {
                [int]$sum = 0; for ([int]$b = 0; $b -lt 160; $b++) { [int]$a = 327680 * $g + 2048 * $b + 32 * $r; [int]$n = 32 * $b; for ([int]$i = 0; $i -lt 32; $i++) { $sum += [int]$acts[$a + $i] * $w[$n + $i] } }
                [int]$k = $to + 8192 * $g + 128 * ($r -shr 2) + 4 * $o + ($r -band 3); $made[$k] = [byte]($sum -band 255); $made[$k + 2048] = [byte](($sum -shr 8) -band 255); $made[$k + 4096] = [byte](($sum -shr 16) -band 255); $made[$k + 6144] = [byte](($sum -shr 23) -band 255)
            } }
        }
    }
    # $times the planes more in a hand's sums, words of four bytes
    static [void] Count([byte[]]$planes, [int]$from, [int]$times, [byte[]]$made, [int]$to) {
        for ([int]$i = 0; $i -lt 24576; $i += 4) { [uint32]$one = [BitConverter]::ToUInt32($planes, $from + $i); [long]$sum = [long][BitConverter]::ToUInt32($made, $to + $i) + [long]$one * [long]$times; for ([int]$b = 0; $b -lt 4; $b++) { $made[$to + $i + $b] = [byte](($sum -shr (8 * $b)) -band 255) } }
    }
    # fast memory comes with something else in it
    static [void] Noise([byte[]]$made, [int]$from, [int]$bytes, [uint32]$seed) { [uint32]$x = $seed; for ([int]$i = $from; $i -lt $from + $bytes; $i++) { $x = $x -bxor ($x -shl 13); $x = $x -bxor ($x -shr 17); $x = $x -bxor ($x -shl 5); $made[$i] = [byte]($x -band 255) } }
}
