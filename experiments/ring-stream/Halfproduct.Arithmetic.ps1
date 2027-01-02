# The PC side of New-HalfproductFixture.ps1, compiled by PSC.
class HalfproductPlain {
    # the nearest half precision number, ties to even, beyond the largest infinity
    static [int] Bits([double]$v) {
        [int]$sign = 0; if ($v -lt 0) { $sign = 32768; $v = -$v }; if ($v -eq 0) { return $sign }
        [int]$e = -14; while ($e -lt 16 -and $v -ge [Math]::Pow(2.0, $e + 1)) { $e++ }; if ($e -gt 15) { return $sign -bor 31744 }
        [int]$m = [int][Math]::Round($v * [Math]::Pow(2.0, 10 - $e)); [int]$all = ($e + 14) * 1024 + $m; if ($all -ge 31744) { $all = 31744 }; return $sign -bor $all
    }
    static [double] Value([int]$b) { [int]$e = ($b -shr 10) -band 31; [double]$v = $b -band 1023; if ($e) { $v = ($v + 1024.0) * [Math]::Pow(2.0, $e - 25) } else { $v = $v * [Math]::Pow(2.0, -24) }; if ($b -band 32768) { $v = -$v }; return $v }
    # a number of a tile is row pair, column, row: halfword 64 (r / 2) + 2 c + r % 2; weights the same with the input as the row
    static [void] Put([double[]]$v, [byte[]]$made, [int]$to) { for ([int]$n = 0; $n -lt $v.Length; $n++) { [int]$r = ($n -shr 5) -band 31; [int]$b = [HalfproductPlain]::Bits($v[$n]); [int]$at = $to + 2048 * ($n -shr 10) + 2 * (64 * ($r -shr 1) + 2 * ($n -band 31) + ($r -band 1)); $made[$at] = [byte]($b -band 255); $made[$at + 1] = [byte]($b -shr 8) } }
    static [double] Get([byte[]]$all, [int]$tile, [int]$r, [int]$c) { [int]$at = $tile + 2 * (64 * ($r -shr 1) + 2 * $c + ($r -band 1)); return [HalfproductPlain]::Value([int]$all[$at] -bor ([int]$all[$at + 1] -shl 8)) }
    static [void] Product([byte[]]$rows, [int]$from, [byte[]]$weights, [int]$by, [int]$tiles, [byte[]]$made, [int]$to) {
        [double[]]$a = [double[]]::new(32 * $tiles); [double[]]$w = [double[]]::new(1024 * $tiles); for ([int]$t = 0; $t -lt $tiles; $t++) { for ([int]$i = 0; $i -lt 32; $i++) { for ([int]$o = 0; $o -lt 32; $o++) { $w[32 * $tiles * $o + 32 * $t + $i] = [HalfproductPlain]::Get($weights, $by + 2048 * $t, $i, $o) } } }
        for ([int]$r = 0; $r -lt 32; $r++) {
            for ([int]$t = 0; $t -lt $tiles; $t++) { for ([int]$i = 0; $i -lt 32; $i++) { $a[32 * $t + $i] = [HalfproductPlain]::Get($rows, $from + 2048 * $t, $r, $i) } }
            for ([int]$o = 0; $o -lt 32; $o++) { [double]$sum = 0.0; [int]$at = 32 * $tiles * $o; for ([int]$i = 0; $i -lt $a.Length; $i++) { $sum += $a[$i] * $w[$at + $i] }; [int]$b = [HalfproductPlain]::Bits($sum); [int]$k = $to + 2 * (64 * ($r -shr 1) + 2 * $o + ($r -band 1)); $made[$k] = [byte]($b -band 255); $made[$k + 1] = [byte]($b -shr 8) }
        }
    }
}
