# What the tables' program is given and has to give, as plain whole numbers and doubles, compiled by PSC for New-TablesFixture.ps1 and Test-Tables.ps1.
class TablesPlain {
    static [void] PutWord([byte[]]$made, [int]$at, [int]$v) { for ([int]$b = 0; $b -lt 4; $b++) { $made[$at + $b] = [byte](($v -shr (8 * $b)) -band 255) } }
    # The coefficients behind a tile of 2-bit weights and scales: what is taken off a sum for the codes' 128, in 256 times the planes, whose lowest four bits the unit dropped (half of them on average)
    static [void] Less([byte[]]$made, [int]$at, [int]$scales, [int]$coefs) {
        [long[]]$sum = [long[]]::new(32)
        for ([int]$i = 0; $i -lt 40960; $i++) {
            [int]$g = $i -shr 10; [int]$o = ($i -band 127) -shr 2; [int]$part = $made[$scales + 128 * ($g -shr 2) + 4 * $o + ($g -band 3)] -band 127
            for ([int]$q = 0; $q -lt 4; $q++) { [int]$code = ([int]$made[$at + $i] -shr (2 * $q)) -band 3; if ($code -eq 1) { $sum[$o] += $part } elseif ($code -eq 3) { $sum[$o] -= $part } }
        }
        [TablesPlain]::Zero($sum, $made, $coefs)
    }
    static [void] Zero([long[]]$sum, [byte[]]$made, [int]$coefs) {
        for ([int]$o = 0; $o -lt 32; $o++) { [long]$z = 120 - 2048 * $sum[$o]; if ([Math]::Abs($z) -ge 2147483648L) { throw 'A tile''s weights add up to more than 32 bits hold.' }; [TablesPlain]::PutWord($made, $coefs + 128 + 4 * $o, [int]$z) }
    }
    # 32 rows of 5,120 numbers from row $first of w as bytes for weight.sm (00 to 7F are 0 to 127, 80 to FF -1 to -128), each in 127 parts of its largest, and their coefficients. Rows that aren't there are 0
    static [void] Dense([double[]]$w, [int]$rows, [int]$first, [double]$worth, [byte[]]$made, [int]$at, [int]$coefs) {
        [long[]]$sum = [long[]]::new(32)
        for ([int]$o = 0; $o -lt 32; $o++) {
            [int]$n = $first + $o; if ($n -ge $rows) { [TablesPlain]::PutWord($made, $coefs + 4 * $o, 1); continue }; [double]$top = 0.0; for ([int]$i = 0; $i -lt 5120; $i++) { $top = [Math]::Max($top, [Math]::Abs($w[5120 * $n + $i])) }
            for ([int]$i = 0; $i -lt 5120; $i++) { [int]$v = [int][Math]::Round($w[5120 * $n + $i] * 127.0 / $top); $sum[$o] += $v; [int]$b = $v; if ($v -lt 0) { $b = 127 - $v }; $made[$at + 128 * ($i -shr 2) + 4 * $o + ($i -band 3)] = [byte]$b }
            [int]$c = [int][Math]::Round($top * $worth); if ($c -lt 1 -or $c -gt 65535) { throw 'A coefficient does not fit 16 bits.' }; [TablesPlain]::PutWord($made, $coefs + 4 * $o, $c)
        }
        [TablesPlain]::Zero($sum, $made, $coefs)
    }
    # four weights of each of 32 channels from $first, oldest row first, in parts of 2^-$places, in the words' upper halves: a vector for each row
    static [void] Taps([double[]]$w, [int]$first, [int]$places, [byte[]]$made, [int]$at) {
        for ([int]$k = 0; $k -lt 4; $k++) { for ([int]$o = 0; $o -lt 32; $o++) { [int]$v = [int][Math]::Round([Math]::ScaleB($w[4 * ($first + $o) + $k], $places)); if ([Math]::Abs($v) -gt 32767) { throw 'A tap does not fit 16 bits.' }; [TablesPlain]::PutWord($made, $at + 128 * $k + 4 * $o, $v * 65536) } }
    }
    # $columns columns from $first of a block's rows, 128 to a row and eighth $eighth of it, whole numbers of 2^-24
    static [double[]] Read([byte[]]$made, [int]$at, [int]$rows, [int]$eighth, [int]$first, [int]$columns) {
        [double[]]$y = [double[]]::new($rows * $columns)
        for ([int]$r = 0; $r -lt $rows; $r++) { for ([int]$c = 0; $c -lt $columns; $c++) { $y[$columns * $r + $c] = [Math]::ScaleB([BitConverter]::ToInt32($made, $at + 512 * ($rows * $eighth + $r) + 4 * ($first + $c)), -24) } }
        return $y
    }
    # the recurrence's answer as rows of 6,144 without out_proj's signs: 1,024 columns of all rows after another, whole numbers of 2^-23
    static [double[]] Heads([byte[]]$made, [int]$at, [int]$rows, [byte[]]$signs) {
        [double[]]$y = [double[]]::new($rows * 6144)
        for ([int]$r = 0; $r -lt $rows; $r++) { for ([int]$c = 0; $c -lt 6144; $c++) { [double]$v = [Math]::ScaleB([BitConverter]::ToInt32($made, $at + 4096 * ($rows * ($c -shr 10) + $r) + 4 * ($c -band 1023)), -23); if ($signs[$c] -gt 127) { $v = -$v }; $y[6144 * $r + $c] = $v } }
        return $y
    }
    # the same the other way: 64 rows, which are the $g-th of $groups times 64
    static [void] PutHeads([double[]]$y, [byte[]]$signs, [byte[]]$made, [int]$at, [int]$g, [int]$groups) {
        for ([int]$r = 0; $r -lt 64; $r++) { for ([int]$c = 0; $c -lt 6144; $c++) { [double]$v = [Math]::Round([Math]::ScaleB($y[6144 * $r + $c], 23)); if ($signs[$c] -gt 127) { $v = -$v }; [TablesPlain]::PutWord($made, $at + 4096 * (64 * ($groups * ($c -shr 10) + $g) + $r) + 4 * ($c -band 1023), [int]$v) } }
    }
    static [void] PutTables([double[]]$y, [byte[]]$made, [int]$at) {
        for ([int]$n = 0; $n -lt 786432; $n++) { [int]$r = ($n -shr 7) -band 127; [int]$c = $n -band 127; [double]$v = [Math]::Abs(256.0 * $y[$n]); [int]$h = 0; if ($v -lt 0.00006103515625) { $h = [int][Math]::Round([Math]::ScaleB($v, 24)) } else { [int]$e = [Math]::ILogB($v); $h = 1024 * ($e + 14) + [int][Math]::Round([Math]::ScaleB($v, 10 - $e)) }; if ($y[$n] -lt 0) { $h += 32768 }; [int]$to = $at + 32768 * ($n -shr 14) + 8192 * ($r -shr 5) + 2048 * ($c -shr 5) + 128 * (($r -band 31) -shr 1) + 4 * ($c -band 31) + 2 * ($r -band 1); $made[$to] = [byte]($h -band 255); $made[$to + 1] = [byte]($h -shr 8) }
    }
    # 48 tables of 128 keys by 128 values from tiles of 32 by 32 half floats, which hold them at 256 times their size
    static [double[]] Tables([byte[]]$made, [int]$at) {
        [double[]]$y = [double[]]::new(786432)
        for ([int]$n = 0; $n -lt 786432; $n++) {
            [int]$r = ($n -shr 7) -band 127; [int]$c = $n -band 127; [int]$to = $at + 32768 * ($n -shr 14) + 8192 * ($r -shr 5) + 2048 * ($c -shr 5) + 128 * (($r -band 31) -shr 1) + 4 * ($c -band 31) + 2 * ($r -band 1)
            [int]$h = [int]$made[$to] + 256 * [int]$made[$to + 1]; [int]$e = ($h -shr 10) -band 31; [int]$m = $h -band 1023; [double]$v = 0.0; if ($e -eq 0) { $v = [Math]::ScaleB([double]$m, -32) } else { $v = [Math]::ScaleB([double]($m + 1024), $e - 33) }; if ($h -gt 32767) { $v = -$v }; $y[$n] = $v
        }
        return $y
    }
    # relative RMS of a against b
    static [double[]] Off([double[]]$a, [double[]]$b) { [double]$d = 0.0; [double]$all = 0.0; for ([int]$i = 0; $i -lt $a.Length; $i++) { $d += ($a[$i] - $b[$i]) * ($a[$i] - $b[$i]); $all += $b[$i] * $b[$i] }; return [double[]]@($d, $all) }
}
