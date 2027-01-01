# The PC's side of the ring stream measurement, compiled by PSC: the digest of one slot by plain arithmetic, from what the bytes mean.
# A slot is SlotBytes of the seeded pool from Offset, with the first word of each megabyte replaced by (pass << 24) | (slot << 8) | megabyte.
# For each of 32 word lanes, over the slot's 128-byte vectors in order: a += word, b += a, both modulo 2^32. The answer is a[0..31], b[0..31].
class RingPlain {
    static [byte[]] Digest([byte[]]$pool, [int]$offset, [int]$slotBytes, [int]$pass, [int]$slot) {
        [int] $words = $slotBytes -shr 2
        [int[]] $w = [int[]]::new($words)
        [Buffer]::BlockCopy($pool, $offset, $w, 0, $slotBytes)
        [int] $megabytes = $slotBytes -shr 20
        for ([int] $m = 0; $m -lt $megabytes; $m++) { $w[$m * 262144] = ($pass -shl 24) -bor ($slot -shl 8) -bor $m }
        return [RingPlain]::Lanes($w)
    }
    # One quarter of a buffer of an arena: megabyte m of buffer b of arena c is filled with the byte (83 c + 29 b + m) mod 256
    static [byte[]] Filled([int]$arena, [int]$buffer, [int]$quarter, [int]$quarterMB) {
        [int[]] $w = [int[]]::new($quarterMB * 262144)
        for ([int] $m = 0; $m -lt $quarterMB; $m++) {
            [int] $v = (83 * $arena + 29 * $buffer + $quarterMB * $quarter + $m) -band 255
            [int] $word = $v -bor ($v -shl 8) -bor ($v -shl 16) -bor ($v -shl 24)
            for ([int] $n = 0; $n -lt 262144; $n++) { $w[$m * 262144 + $n] = $word }
        }
        return [RingPlain]::Lanes($w)
    }
    static [byte[]] Lanes([int[]]$w) {
        [int] $words = $w.Length
        [long[]] $a = [long[]]::new(32)
        [long[]] $b = [long[]]::new(32)
        for ([int] $n = 0; $n -lt $words; $n++) {
            [int] $lane = $n -band 31
            $a[$lane] = ($a[$lane] + [long]$w[$n]) -band 4294967295L
            $b[$lane] = ($b[$lane] + $a[$lane]) -band 4294967295L
        }
        [byte[]] $out = [byte[]]::new(256)
        for ([int] $lane = 0; $lane -lt 32; $lane++) {
            for ([int] $k = 0; $k -lt 4; $k++) {
                $out[4 * $lane + $k] = [byte](($a[$lane] -shr (8 * $k)) -band 255)
                $out[128 + 4 * $lane + $k] = [byte](($b[$lane] -shr (8 * $k)) -band 255)
            }
        }
        return $out
    }
}
