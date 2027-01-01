# The PC's side of the MLP slice run, compiled by PSC. Weights come from the affine2 safetensors file (2-bit codes 0, 1, 2 for -1, 0, 1, sixteen to a word, row after row)
# and are repacked into the order the matrix unit reads; the expected sums come from the GGUF file's own PTQ1_0 blocks, decoded here, so that they share nothing with the
# repack. A tile is 32 outputs by Depth blocks of 32 inputs, its weights Depth blocks of 256 bytes: the code of input i of output o is number
# 512 (i / 16) + 16 o + 4 (i % 4) + (i % 16) / 4 of a block, lowest bits first; 00 is 0, 01 is 1, 11 is -1 (HmxRun.Arithmetic.ps1). Input i of row r of a block of
# activations is byte 32 r + i. Only the raw sums are compared: the model's scales, biases, transforms and SiLU are not applied.
class MlpSlicePlain {
    # rows: Outputs rows of RowBytes source bytes each; only the first 32 Depth inputs of a row are taken
    static [byte[]] Repack([byte[]]$rows, [int]$rowBytes, [int]$outputs, [int]$depth) {
        [byte[]]$made = [byte[]]::new(8 * $outputs * $depth)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            [int]$o = $n % 32
            for ([int]$d = 0; $d -lt $depth; $d++) {
                [int]$block = 256 * $depth * ($n -shr 5) + 256 * $d
                for ([int]$i = 0; $i -lt 32; $i++) {
                    [int]$code = ([int]$rows[$n * $rowBytes + 8 * $d + ($i -shr 2)] -shr (2 * ($i -band 3))) -band 3
                    if ($code -gt 2) { throw 'A source code is not one of the three.' }
                    [int]$weight = 0
                    if ($code -eq 2) { $weight = 1 } elseif ($code -eq 0) { $weight = 3 }
                    [int]$place = 512 * ($i -shr 4) + 16 * $o + 4 * ($i -band 3) + (($i -band 15) -shr 2)
                    [int]$at = $block + ($place -shr 2)
                    $made[$at] = [byte]([int]$made[$at] -bor ($weight -shl (2 * ($place -band 3))))
                }
            }
        }
        return $made
    }
    # raw: Outputs rows of Depth / 4 PTQ1_0 blocks (28 bytes: 26 of base three digits for 128 values, then an FP16 scale). Gives the sums of 64 rows, output n of row r at 64 n + r.
    static [int[]] Sums([byte[]]$raw, [byte[]]$acts, [int]$outputs, [int]$depth) {
        [int[]]$sums = [int[]]::new(64 * $outputs)
        [int[]]$t = [int[]]::new(32 * $depth)
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            for ([int]$k = 0; $k -lt 32 * $depth; $k++) {
                [int]$r = 28 * (($depth -shr 2) * $n + ($k -shr 7))
                [int]$i = $k -band 127
                [int]$lane = 0
                [int]$digit = 0
                if ($i -lt 80) { $lane = $i % 16; $digit = $i -shr 4 }
                elseif ($i -lt 120) { $lane = 16 + (($i - 80) % 8); $digit = ($i - 80) -shr 3 }
                else { $lane = 24 + (($i - 120) % 2); $digit = ($i - 120) -shr 1 }
                [int]$power = 1
                for ([int]$j = 0; $j -lt $digit; $j++) { $power *= 3 }
                $t[$k] = ((((([int]$raw[$r + $lane]) * $power) -band 255) * 3) -shr 8) - 1
            }
            for ([int]$row = 0; $row -lt 64; $row++) {
                [int]$s = 0
                for ([int]$k = 0; $k -lt 32 * $depth; $k++) { $s += $t[$k] * [int]$acts[2048 * ($k -shr 5) + 32 * $row + ($k -band 31)] }
                $sums[64 * $n + $row] = $s
            }
        }
        return $sums
    }
    # got: for each tile 16,384 bytes, the first 8,192 of them the four byte planes of this run's one group of rows
    static [int] Wrong([byte[]]$got, [int[]]$sums, [int]$outputs) {
        [int]$wrong = 0
        for ([int]$n = 0; $n -lt $outputs; $n++) {
            for ([int]$r = 0; $r -lt 64; $r++) {
                [int]$k = 16384 * ($n -shr 5) + 128 * ($r -shr 2) + 4 * ($n % 32) + ($r -band 3)
                [long]$v = [long]$got[$k] -bor ([long]$got[$k + 2048] -shl 8) -bor ([long]$got[$k + 4096] -shl 16) -bor ([long]($got[$k + 6144] -shr 1) -shl 24)
                if (($v -band 1073741824L) -ne 0) { $v -= 2147483648L }
                if ($v -ne $sums[64 * $n + $r]) { $wrong++ }
            }
        }
        return $wrong
    }
}
