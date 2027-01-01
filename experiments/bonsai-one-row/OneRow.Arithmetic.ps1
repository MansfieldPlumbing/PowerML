# A tile of 32 outputs as PSC's one-row kernels take it, in plain whole numbers. Compiled by PSC (Test-OneRow.ps1). Only for checking.
class OneRowPlain {
    # t: 32 outputs by inputs, -1, 0 or 1. Two bits a weight in the matrix unit's order: group, 16 inputs, output, input of four; 2 bits for every fourth input.
    static [byte[]] Packed([sbyte[]]$t, [int]$inputs) {
        [byte[]]$made = [byte[]]::new(8 * $inputs)
        for ([int]$o = 0; $o -lt 32; $o++) {
            for ([int]$k = 0; $k -lt $inputs; $k++) {
                [int]$i = $k -band 127; [int]$spot = 1024 * ($k -shr 7) + 128 * ($i -shr 4) + 4 * $o + ($i -band 3)
                $made[$spot] = [byte]([int]$made[$spot] -bor (([int]$t[$o * $inputs + $k] -band 3) -shl (2 * (($i -shr 2) -band 3))))
            }
        }
        return $made
    }
    # The steps as whole numbers over each output's power of two, two groups a vector as FoldPlanes takes them
    static [short[]] Steps([double[]]$s, [int[]]$least, [int]$groups) {
        [short[]]$made = [short[]]::new(32 * $groups + 64)
        for ([int]$o = 0; $o -lt 32; $o++) { for ([int]$g = 0; $g -lt $groups; $g++) { $made[64 * ($g -shr 1) + 2 * $o + ($g -band 1)] = [short][Math]::ScaleB($s[$o * $groups + $g], 25 - $least[$o]) } }
        return $made
    }
    # What the matrix unit leaves of four rows: the sum of t (q + 128) over each 128 inputs, low and high bytes apart. seed: what the 128 adds, taken away.
    static [byte[]] Planes([sbyte[]]$t, [byte[]]$codes, [int]$inputs, [short[]]$steps, [int[]]$seed) {
        [byte[]]$made = [byte[]]::new(32 * $inputs); [int]$groups = $inputs -shr 7
        for ([int]$o = 0; $o -lt 32; $o++) {
            [long]$less = 0
            for ([int]$g = 0; $g -lt $groups; $g++) {
                for ([int]$r = 0; $r -lt 4; $r++) {
                    [int]$sum = 0; [int]$all = 0
                    for ([int]$k = 128 * $g; $k -lt 128 * $g + 128; $k++) { [int]$w = [int]$t[$o * $inputs + $k]; [int]$q = (([int]$codes[$r * $inputs + $k]) -shl 24) -shr 24; $sum += $w * ($q + 128); $all += $w }
                    [int]$at = 4096 * $g + 4 * $o + $r; $made[$at] = [byte]($sum -band 255); $made[$at + 2048] = [byte](($sum -shr 8) -band 255)
                    if ($r -eq 0) { $less -= [long](128 * $all) * [long]$steps[64 * ($g -shr 1) + 2 * $o + ($g -band 1)] }
                }
            }
            $seed[$o] = [int]$less
        }
        return $made
    }
}
