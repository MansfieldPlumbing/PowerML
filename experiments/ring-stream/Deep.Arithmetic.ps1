# The PC side of New-DeepFixture.ps1, compiled by PSC: where a number stands in each form, and what the matrix unit's bytes have to be.
class DeepPlain {
    # rows $acts (327,680 bytes for each 64 rows, 32 inputs of a row side by side) with every four rows' bytes of an input side by side instead, as the unit's :single form reads them
    static [void] Turn([byte[]]$acts, [byte[]]$made) { for ([int]$t = 0; $t -lt $acts.Length; $t += 2048) { for ([int]$r = 0; $r -lt 64; $r++) { for ([int]$i = 0; $i -lt 32; $i++) { $made[$t + 128 * ($r -shr 2) + 4 * $i + ($r -band 3)] = $acts[$t + 32 * $r + $i] } } } }
    # weights $w (64 outputs by 5,120 inputs a pair, output by output) as bytes: two tiles of 1,024 bytes a step of 32 inputs behind each other, or ($deep) both tiles' bytes of a step side by side. $signed: two's complement, else 127 - v for v < 0
    static [void] Weights([sbyte[]]$w, [bool]$deep, [bool]$signed, [byte[]]$made, [int]$to) {
        for ([int]$n = 0; $n -lt $w.Length; $n++) {
            [int]$i = $n % 5120; [int]$o = [int][Math]::Floor($n / 5120); [int]$pair = $o -shr 6; [int]$tile = ($o -shr 5) -band 1; [int]$step = $i -shr 5; [int]$v = $w[$n]; if ($v -lt 0) { if ($signed) { $v += 256 } else { $v = 127 - $v } }
            [int]$at = $to + 327680 * $pair + 128 * (($i -band 31) -shr 2) + 4 * ($o -band 31) + ($i -band 3); if ($deep) { $at += 2048 * $step + 1024 * $tile } else { $at += 163840 * $tile + 1024 * $step }; $made[$at] = [byte]$v
        }
    }
    # bits 4 to 27 of every sum in three bytes: pair, 64 rows, tile, byte, then 2,048 bytes, output by four rows
    static [void] Planes([sbyte[]]$w, [byte[]]$acts, [int]$groups, [byte[]]$made) {
        for ([int]$n = 0; $n -lt $w.Length; $n += 5120) { [int]$o = [int][Math]::Floor($n / 5120)
            for ([int]$r = 0; $r -lt 64 * $groups; $r++) {
                [int]$sum = 0; [int]$from = 327680 * ($r -shr 6) + 32 * ($r -band 63); for ([int]$s = 0; $s -lt 160; $s++) { [int]$a = $from + 2048 * $s; [int]$b = $n + 32 * $s; for ([int]$i = 0; $i -lt 32; $i++) { $sum += [int]$acts[$a + $i] * [int]$w[$b + $i] } }
                [int]$at = 6144 * ((($o -shr 6) * $groups + ($r -shr 6)) * 2 + (($o -shr 5) -band 1)) + 128 * (($r -band 63) -shr 2) + 4 * ($o -band 31) + ($r -band 3); for ([int]$p = 0; $p -lt 3; $p++) { $made[$at + 2048 * $p] = [byte](($sum -shr (4 + 8 * $p)) -band 255) }
            } }
    }
}
