# The worst case of down_proj's fold from the real weights and 8-bit codes, compiled by PSC. N of a column = sum over its groups of 128 inputs of coefficient x sum of
# t q, with q in -127 to 127, so |N| is at most the sum of coefficient x (weights that are not 0) x 127. A slice is 8 groups (1,024 inputs).
class DownBound {
    # made: the largest column over int32, the largest slice of a column over int32, the largest after each slice's sum is shifted right by $shift with rounding, and the
    # columns over int32 without a shift
    static [double[]] Worst([sbyte[]]$t, [byte[]]$raw, [int]$outputs, [int]$groups, [int]$shift) {
        [double]$whole = 0.0; [double]$slice = 0.0; [double]$shifted = 0.0; [int]$over = 0; [long[]]$m = [long[]]::new($groups); [int[]]$e = [int[]]::new($groups)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            [int]$low = 99
            for ([int]$k = 0; $k -lt $groups; $k++) {
                [int]$at = 28 * ($groups * $n + $k) + 26; [int]$h = [int]$raw[$at] + 256 * [int]$raw[$at + 1]; [int]$x = ($h -shr 10) -band 31; [int]$mm = $h -band 1023
                if ($x -ne 0) { $mm += 1024 } else { $x = 1 }
                if ($mm -ne 0) { while (($mm -band 1) -eq 0) { $mm = $mm -shr 1; $x++ }; if ($x -lt $low) { $low = $x } }
                $m[$k] = $mm; $e[$k] = $x
            }
            [double]$sum = 0.0; [double]$part = 0.0; [double]$after = 0.0
            for ([int]$k = 0; $k -lt $groups; $k++) {
                if ($m[$k] -ne 0) {
                    [int]$count = 0; [int]$from = 128 * ($groups * $n + $k); for ([int]$i = $from; $i -lt $from + 128; $i++) { if ($t[$i] -ne 0) { $count++ } }
                    $part += [double]($m[$k] -shl ($e[$k] - $low)) * $count * 127.0
                }
                if (($k -band 7) -eq 7) {
                    $sum += $part; if ($part -gt $slice) { $slice = $part }
                    $after += $shift -eq 0 ? $part : [Math]::Floor($part / [Math]::Pow(2.0, $shift) + 1.0); $part = 0.0
                }
            }
            if ($sum -gt $whole) { $whole = $sum }; if ($after -gt $shifted) { $shifted = $after }; if ($sum -gt 2147483647.0) { $over++ }
        }
        [double[]]$made = [double[]]::new(4); $made[0] = $whole / 2147483647.0; $made[1] = $slice / 2147483647.0; $made[2] = $shifted / 2147483647.0; $made[3] = $over
        return $made
    }
}
