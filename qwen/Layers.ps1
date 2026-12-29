#requires -Version 7.7
# Qwen's two kinds of layer on a PC's processor, compiled by PSC. Written from the shapes in the weights and the order of steps in
# the published model code (Apache 2.0); none of its text is here. Qwen.ps1 reads the weights and starts the threads.
#
# It works depth first, in tiles of up to 32 rows: a tile goes through every layer before the next one starts, and each layer keeps
# only what the next tile needs. A prompt of any length takes the same room, and one new token is a tile of one row.
# Matrices are in panels of 32 outputs, each input's 32 weights together, with one step size for each output: the order that the
# Hexagon kernels take them in. The data between them are 32-bit floating point here.
#
# Both kinds share the norm, the feed forward, the matrices and the sum. The width of a head, how much of it is turned by position
# and whether the result has a gate are numbers, so that full attention also covers Qwen3's kind of layer.

class QwenMatrix {
    [int] $Inputs
    [int] $Outputs
    [int] $Wide          # outputs up to the next 32
    [int] $Bits          # 16 is the answer key: the released weights as they are
    [bool] $Thirds       # at 2 bits: -1, 0 and 1 in place of -3, -1, 1 and 3
    [bool] $Carry        # what rounding leaves over goes on to the row's next weight
    [sbyte[]] $Panels
    [ushort[]] $Key
    [float[]] $Scale     # one step size for each output

    static [QwenMatrix] Create([int] $made, [int] $from, [int] $size, [bool] $hand) {
        [QwenMatrix] $m = [QwenMatrix]::new()
        $m.Outputs = $made
        $m.Inputs = $from
        $m.Wide = ($made + 31) -band -32
        $m.Bits = $size
        $m.Carry = $hand
        $m.Scale = [float[]]::new($m.Wide)
        # A read of 8-bit weights takes 64 bytes and uses 32, so there is room after the last panel.
        if ($size -eq 16) { $m.Key = [ushort[]]::new($m.Wide * $from) } else { $m.Panels = [sbyte[]]::new($m.Wide * $from + 32) }
        return $m
    }

    # Rows of released weights, bf16, from row $first on. From 3 bits up an output's step is its largest weight over the largest whole number.
    # At 1 and 2 bits every code is used equally and the step then makes the output as loud as it was: 1 bit is the sign; at 2 bits the smaller
    # half of the weights is 1 and the larger half 3, each with its sign; in thirds the smallest third is 0 and the rest is its sign.
    # Nothing is fitted to an error at any size.
    [void] Take([byte[]] $raw, [int] $first, [int] $rows) {
        [int] $most = (1 -shl ($this.Bits - 1)) - 1
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [int] $row = $first + $r
            [int] $at = 2 * $this.Inputs * $r
            [int] $to = ($row -band -32) * $this.Inputs + ($row -band 31)
            if ($this.Bits -eq 16) {
                for ([int] $i = 0; $i -lt $this.Inputs; $i++) { $this.Key[$to + 32 * $i] = [BitConverter]::ToUInt16($raw, $at + 2 * $i) }
                $this.Scale[$row] = [float]1
                continue
            }
            if ($this.Bits -lt 3) { $this.Few($raw, $at, $row, $to); continue }
            [float] $top = 0
            for ([int] $i = 0; $i -lt $this.Inputs; $i++) { $top = [MathF]::Max($top, [MathF]::Abs([BitConverter]::Int32BitsToSingle([int][BitConverter]::ToUInt16($raw, $at + 2 * $i) -shl 16))) }
            if ($top -eq [float]0) { continue }
            [double] $step = [double]$top / [double]$most
            [double] $over = 0
            for ([int] $i = 0; $i -lt $this.Inputs; $i++) {
                [double] $v = [double][BitConverter]::Int32BitsToSingle([int][BitConverter]::ToUInt16($raw, $at + 2 * $i) -shl 16) / $step + $over
                [int] $n = [int][Math]::Round($v)
                if ($n -gt $most) { $n = $most }
                if ($n -lt -$most) { $n = -$most }
                if ($this.Carry) { $over = [Math]::Clamp($v - [double]$n, [double]-0.5, [double]0.5) }
                $this.Panels[$to + 32 * $i] = [sbyte]$n
            }
            $this.Scale[$row] = [float]$step
        }
    }

    [void] Few([byte[]] $raw, [int] $at, [int] $row, [int] $to) {
        [int] $n = $this.Inputs
        [long[]] $order = [long[]]::new($n)
        [double] $loud = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $one = [int][BitConverter]::ToUInt16($raw, $at + 2 * $i)
            # Size first, then place, so that equal weights always sort the same way.
            $order[$i] = ([long]($one -band 0x7fff) -shl 32) -bor [long]$i
            [double] $v = [double][BitConverter]::Int32BitsToSingle($one -shl 16)
            $loud += $v * $v
        }
        if ($loud -eq [double]0) { return }
        [int] $low = 1
        [int] $high = 1
        [int] $cut = 0
        if ($this.Bits -eq 2) {
            [Array]::Sort($order)
            if ($this.Thirds) { $low = 0; $cut = [int][Math]::Floor([double]$n / [double]3) } else { $high = 3; $cut = $n -shr 1 }
        }
        for ([int] $i = 0; $i -lt $n; $i++) {
            [int] $place = [int]($order[$i] -band [long]0x7fffffff)
            [int] $code = $high
            if ($i -lt $cut) { $code = $low }
            if (([int][BitConverter]::ToUInt16($raw, $at + 2 * $place) -band 0x8000) -ne 0) { $code = -$code }
            $this.Panels[$to + 32 * $place] = [sbyte]$code
        }
        $this.Scale[$row] = [float][Math]::Sqrt($loud / [double]($cut * $low * $low + ($n - $cut) * $high * $high))
    }

    # One output's weights as numbers: a token's row, when the head's matrix is also the table of tokens.
    [void] Row([int] $row, [float[]] $y, [int] $to) {
        [int] $at = ($row -band -32) * $this.Inputs + ($row -band 31)
        for ([int] $i = 0; $i -lt $this.Inputs; $i++) {
            if ($this.Bits -eq 16) { $y[$to + $i] = [BitConverter]::Int32BitsToSingle([int]$this.Key[$at + 32 * $i] -shl 16) }
            else { $y[$to + $i] = [float]([float]$this.Panels[$at + 32 * $i] * $this.Scale[$row]) }
        }
    }
}

class QwenMath {
    # Six rows, or one, by a panel of 32 outputs: 8-bit weights, or the released 16-bit ones as the answer key.
    static [void] Six([float[]] $x, [int] $at, [int] $step, [sbyte[]] $w, [int] $from, [int] $columns, [float[]] $scale, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a4 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b4 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a5 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b5 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[int16]] $s = [System.Runtime.Intrinsics.Vector512]::WidenLower([System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i))
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::ConvertToSingle([System.Runtime.Intrinsics.Vector512]::WidenLower($s))
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::ConvertToSingle([System.Runtime.Intrinsics.Vector512]::WidenUpper($s))
            [System.Runtime.Intrinsics.Vector512[float]] $x0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $i])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $v, $b0)
            [System.Runtime.Intrinsics.Vector512[float]] $x1 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $step + $i])
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x1, $u, $a1)
            $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x1, $v, $b1)
            [System.Runtime.Intrinsics.Vector512[float]] $x2 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 2 * $step + $i])
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x2, $u, $a2)
            $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x2, $v, $b2)
            [System.Runtime.Intrinsics.Vector512[float]] $x3 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 3 * $step + $i])
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x3, $u, $a3)
            $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x3, $v, $b3)
            [System.Runtime.Intrinsics.Vector512[float]] $x4 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 4 * $step + $i])
            $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x4, $u, $a4)
            $b4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x4, $v, $b4)
            [System.Runtime.Intrinsics.Vector512[float]] $x5 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 5 * $step + $i])
            $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x5, $u, $a5)
            $b5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x5, $v, $b5)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a0, $c), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b0, $d), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a1, $c), $y, $to + $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b1, $d), $y, $to + $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a2, $c), $y, $to + 2 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b2, $d), $y, $to + 2 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a3, $c), $y, $to + 3 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b3, $d), $y, $to + 3 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a4, $c), $y, $to + 4 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b4, $d), $y, $to + 4 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a5, $c), $y, $to + 5 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b5, $d), $y, $to + 5 * $wide + 16)
    }
    static [void] One([float[]] $x, [int] $at, [int] $step, [sbyte[]] $w, [int] $from, [int] $columns, [float[]] $scale, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[int16]] $s = [System.Runtime.Intrinsics.Vector512]::WidenLower([System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i))
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::ConvertToSingle([System.Runtime.Intrinsics.Vector512]::WidenLower($s))
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::ConvertToSingle([System.Runtime.Intrinsics.Vector512]::WidenUpper($s))
            [System.Runtime.Intrinsics.Vector512[float]] $x0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $i])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $v, $b0)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a0, $c), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b0, $d), $y, $to + 16)
    }
    static [void] SixKey([float[]] $x, [int] $at, [int] $step, [ushort[]] $w, [int] $from, [int] $columns, [float[]] $scale, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a4 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b4 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a5 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b5 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[ushort]] $s = [System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i)
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::WidenLower($s), 16))
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::WidenUpper($s), 16))
            [System.Runtime.Intrinsics.Vector512[float]] $x0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $i])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $v, $b0)
            [System.Runtime.Intrinsics.Vector512[float]] $x1 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $step + $i])
            $a1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x1, $u, $a1)
            $b1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x1, $v, $b1)
            [System.Runtime.Intrinsics.Vector512[float]] $x2 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 2 * $step + $i])
            $a2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x2, $u, $a2)
            $b2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x2, $v, $b2)
            [System.Runtime.Intrinsics.Vector512[float]] $x3 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 3 * $step + $i])
            $a3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x3, $u, $a3)
            $b3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x3, $v, $b3)
            [System.Runtime.Intrinsics.Vector512[float]] $x4 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 4 * $step + $i])
            $a4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x4, $u, $a4)
            $b4 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x4, $v, $b4)
            [System.Runtime.Intrinsics.Vector512[float]] $x5 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + 5 * $step + $i])
            $a5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x5, $u, $a5)
            $b5 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x5, $v, $b5)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a0, $c), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b0, $d), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a1, $c), $y, $to + $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b1, $d), $y, $to + $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a2, $c), $y, $to + 2 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b2, $d), $y, $to + 2 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a3, $c), $y, $to + 3 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b3, $d), $y, $to + 3 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a4, $c), $y, $to + 4 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b4, $d), $y, $to + 4 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a5, $c), $y, $to + 5 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b5, $d), $y, $to + 5 * $wide + 16)
    }
    static [void] OneKey([float[]] $x, [int] $at, [int] $step, [ushort[]] $w, [int] $from, [int] $columns, [float[]] $scale, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $columns; $i++) {
            [System.Runtime.Intrinsics.Vector512[ushort]] $s = [System.Runtime.Intrinsics.Vector512]::Create($w, $from + 32 * $i)
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::WidenLower($s), 16))
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::WidenUpper($s), 16))
            [System.Runtime.Intrinsics.Vector512[float]] $x0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$at + $i])
            $a0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $u, $a0)
            $b0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($x0, $v, $b0)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first)
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Create($scale, $first + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($a0, $c), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($b0, $d), $y, $to + 16)
    }

    # $rows rows by the panels from $first up to $last.
    static [void] Times([float[]] $x, [int] $step, [int] $rows, [QwenMatrix] $m, [float[]] $y, [int] $first, [int] $last) {
        for ([int] $p = $first; $p -lt $last; $p++) {
            [int] $from = 32 * $p * $m.Inputs
            [int] $r = 0
            for (; $r + 6 -le $rows; $r += 6) {
                if ($m.Bits -eq 16) { [QwenMath]::SixKey($x, $r * $step, $step, $m.Key, $from, $m.Inputs, $m.Scale, 32 * $p, $y, $r * $m.Wide + 32 * $p, $m.Wide) }
                else { [QwenMath]::Six($x, $r * $step, $step, $m.Panels, $from, $m.Inputs, $m.Scale, 32 * $p, $y, $r * $m.Wide + 32 * $p, $m.Wide) }
            }
            for (; $r -lt $rows; $r++) {
                if ($m.Bits -eq 16) { [QwenMath]::OneKey($x, $r * $step, $step, $m.Key, $from, $m.Inputs, $m.Scale, 32 * $p, $y, $r * $m.Wide + 32 * $p, $m.Wide) }
                else { [QwenMath]::One($x, $r * $step, $step, $m.Panels, $from, $m.Inputs, $m.Scale, 32 * $p, $y, $r * $m.Wide + 32 * $p, $m.Wide) }
            }
        }
    }

    # One trip over a head's state, 128 keys by 128 values: write in what the last token left to write, and read for this one.
    # $kept is the last token's fade, $k0 its key and $w0 its correction; $k and $q are this token's key and query.
    static [void] Sweep([float[]] $state, [int] $at, [float] $kept, [float[]] $k0, [int] $k0at, [float[]] $w0, [int] $w0at, [float[]] $k, [int] $kat, [float[]] $q, [int] $qat, [float[]] $recalled, [float[]] $read) {
        [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create($kept)
        for ([int] $half = 0; $half -lt 128; $half += 64) {
            [System.Runtime.Intrinsics.Vector512[float]] $c0 = [System.Runtime.Intrinsics.Vector512]::Create($w0, $w0at + $half + 0)
            [System.Runtime.Intrinsics.Vector512[float]] $c1 = [System.Runtime.Intrinsics.Vector512]::Create($w0, $w0at + $half + 16)
            [System.Runtime.Intrinsics.Vector512[float]] $c2 = [System.Runtime.Intrinsics.Vector512]::Create($w0, $w0at + $half + 32)
            [System.Runtime.Intrinsics.Vector512[float]] $c3 = [System.Runtime.Intrinsics.Vector512]::Create($w0, $w0at + $half + 48)
            [System.Runtime.Intrinsics.Vector512[float]] $m0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $r0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $m1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $r1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $m2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $r2 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $m3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $r3 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $i = 0; $i -lt 128; $i++) {
                [int] $j = $at + 128 * $i + $half
                [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::Create($k0[$k0at + $i])
                [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512]::Create($k[$kat + $i])
                [System.Runtime.Intrinsics.Vector512[float]] $b = [System.Runtime.Intrinsics.Vector512]::Create($q[$qat + $i])
                [System.Runtime.Intrinsics.Vector512[float]] $s0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $c0, [System.Runtime.Intrinsics.Vector512]::Multiply($g, [System.Runtime.Intrinsics.Vector512]::Create($state, $j)))
                [System.Runtime.Intrinsics.Vector512]::CopyTo($s0, $state, $j)
                $m0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($a, $s0, $m0)
                $r0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($b, $s0, $r0)
                [System.Runtime.Intrinsics.Vector512[float]] $s1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $c1, [System.Runtime.Intrinsics.Vector512]::Multiply($g, [System.Runtime.Intrinsics.Vector512]::Create($state, $j + 16)))
                [System.Runtime.Intrinsics.Vector512]::CopyTo($s1, $state, $j + 16)
                $m1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($a, $s1, $m1)
                $r1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($b, $s1, $r1)
                [System.Runtime.Intrinsics.Vector512[float]] $s2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $c2, [System.Runtime.Intrinsics.Vector512]::Multiply($g, [System.Runtime.Intrinsics.Vector512]::Create($state, $j + 32)))
                [System.Runtime.Intrinsics.Vector512]::CopyTo($s2, $state, $j + 32)
                $m2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($a, $s2, $m2)
                $r2 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($b, $s2, $r2)
                [System.Runtime.Intrinsics.Vector512[float]] $s3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $c3, [System.Runtime.Intrinsics.Vector512]::Multiply($g, [System.Runtime.Intrinsics.Vector512]::Create($state, $j + 48)))
                [System.Runtime.Intrinsics.Vector512]::CopyTo($s3, $state, $j + 48)
                $m3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($a, $s3, $m3)
                $r3 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($b, $s3, $r3)
            }
            [System.Runtime.Intrinsics.Vector512]::CopyTo($m0, $recalled, $half)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($r0, $read, $half)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($m1, $recalled, $half + 16)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($r1, $read, $half + 16)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($m2, $recalled, $half + 32)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($r2, $read, $half + 32)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($m3, $recalled, $half + 48)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($r3, $read, $half + 48)
        }
    }

    static [float] Dot([float[]] $x, [int] $at, [float[]] $y, [int] $from, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $i = 0; $i -lt $count; $i += 16) { $sum = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $i), [System.Runtime.Intrinsics.Vector512]::Create($y, $from + $i), $sum) }
        return [System.Runtime.Intrinsics.Vector512]::Sum($sum)
    }

    # A row over the root of $share times its sum of squares, plus $least, times a gain for each channel.
    static [void] Norm([float[]] $x, [int] $at, [int] $count, [double] $share, [double] $least, [float[]] $gains, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[float]] $f = [System.Runtime.Intrinsics.Vector512]::Create([float]([double]1 / [Math]::Sqrt([double][QwenMath]::Dot($x, $at, $x, $at, $count) * $share + $least)))
        for ([int] $i = 0; $i -lt $count; $i += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $i), $f), [System.Runtime.Intrinsics.Vector512]::Create($gains, $i)), $y, $to + $i) }
    }

    static [void] Sigmoid([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Divide($one, [System.Runtime.Intrinsics.Vector512]::Add($one, [System.Runtime.Intrinsics.Vector512]::Exp([System.Runtime.Intrinsics.Vector512]::Negate([System.Runtime.Intrinsics.Vector512]::Create($x, $i))))), $x, $i) }
    }
    static [void] Silu([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Divide($v, [System.Runtime.Intrinsics.Vector512]::Add($one, [System.Runtime.Intrinsics.Vector512]::Exp([System.Runtime.Intrinsics.Vector512]::Negate($v)))), $x, $i)
        }
    }
    static [void] Multiply([float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $count) {
        for ([int] $i = 0; $i -lt $count; $i += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $i), [System.Runtime.Intrinsics.Vector512]::Create($y, $to + $i)), $y, $to + $i) }
    }
    static [void] Add([float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $count) {
        for ([int] $i = 0; $i -lt $count; $i += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $i), [System.Runtime.Intrinsics.Vector512]::Create($y, $to + $i)), $y, $to + $i) }
    }
    # y += f x
    static [void] Join([float] $f, [float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create($f)
        for ([int] $i = 0; $i -lt $count; $i += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($g, [System.Runtime.Intrinsics.Vector512]::Create($x, $at + $i), [System.Runtime.Intrinsics.Vector512]::Create($y, $to + $i)), $y, $to + $i) }
    }

    # Each channel's last four rows by its four weights, oldest first. $rows are the three kept rows and then the tile's.
    static [void] Taps([float[]] $rows, [int] $row, [int] $channels, [float[]] $taps, [int] $from, [int] $count, [float[]] $y) {
        [int] $at = $row * $channels
        for ([int] $c = $from; $c -lt $from + $count; $c += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($rows, $at + $c), [System.Runtime.Intrinsics.Vector512]::Create($taps, $c))
            for ([int] $k = 1; $k -lt 4; $k++) { $s = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($rows, $at + $k * $channels + $c), [System.Runtime.Intrinsics.Vector512]::Create($taps, $k * $channels + $c), $s) }
            [System.Runtime.Intrinsics.Vector512]::CopyTo($s, $y, $at + $c)
        }
    }

    # The released file has a channel's four weights together; Taps wants each row's weights for all channels together.
    static [float[]] TapRows([float[]] $x) {
        [int] $channels = $x.Length -shr 2
        [float[]] $y = [float[]]::new($x.Length)
        for ([int] $c = 0; $c -lt $channels; $c++) { for ([int] $k = 0; $k -lt 4; $k++) { $y[$k * $channels + $c] = $x[4 * $c + $k] } }
        return $y
    }

    # The first $turned numbers of a head, turned by position: number i goes with number i + $turned / 2.
    static [void] Turn([float[]] $x, [int] $at, [int] $turned, [double[]] $speeds, [int] $position) {
        [int] $half = $turned -shr 1
        for ([int] $i = 0; $i -lt $half; $i++) {
            [double] $angle = $speeds[$i] * [double]$position
            [float] $c = [float][Math]::Cos($angle)
            [float] $s = [float][Math]::Sin($angle)
            [float] $a = $x[$at + $i]
            [float] $b = $x[$at + $half + $i]
            $x[$at + $i] = [float]($a * $c - $b * $s)
            $x[$at + $half + $i] = [float]($b * $c + $a * $s)
        }
    }

    static [void] Softmax([float[]] $s, [int] $count, [float] $scale) {
        [float] $top = [float]::NegativeInfinity
        for ([int] $j = 0; $j -lt $count; $j++) { $top = [MathF]::Max($top, $s[$j]) }
        for ([int] $j = $count; ($j -band 15) -ne 0; $j++) { $s[$j] = [float]::NegativeInfinity }
        [System.Runtime.Intrinsics.Vector512[float]] $t = [System.Runtime.Intrinsics.Vector512]::Create($top)
        [System.Runtime.Intrinsics.Vector512[float]] $f = [System.Runtime.Intrinsics.Vector512]::Create($scale)
        [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $j = 0; $j -lt $count; $j += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $e = [System.Runtime.Intrinsics.Vector512]::Exp([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($s, $j), $t), $f))
            $sum = [System.Runtime.Intrinsics.Vector512]::Add($sum, $e)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($e, $s, $j)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create([float]([float]1 / [System.Runtime.Intrinsics.Vector512]::Sum($sum)))
        for ([int] $j = 0; $j -lt $count; $j += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($s, $j), $g), $s, $j) }
    }

    # How far a's difference from b is below b, in decibels.
    static [double] Match([float[]] $a, [float[]] $b, [int] $at, [int] $count) {
        [double] $signal = 0
        [double] $off = [double]1e-300
        for ([int] $i = $at; $i -lt $at + $count; $i++) {
            [double] $d = [double]$a[$i] - [double]$b[$i]
            $off += $d * $d
            $signal += [double]$b[$i] * [double]$b[$i]
        }
        return [double]10 * [Math]::Log10($signal / $off)
    }

    # Where the original's chances for the next token ($b, its logits) are not this model's ($a): KL divergence in nats. Second, whether both would say the same token.
    static [double[]] Drift([float[]] $a, [int] $at, [float[]] $b, [int] $from, [int] $count) {
        [int] $besta = 0
        [int] $bestb = 0
        for ([int] $i = 1; $i -lt $count; $i++) { if ($a[$at + $i] -gt $a[$at + $besta]) { $besta = $i }; if ($b[$from + $i] -gt $b[$from + $bestb]) { $bestb = $i } }
        [System.Runtime.Intrinsics.Vector512[double]] $topa = [System.Runtime.Intrinsics.Vector512]::Create([double]$a[$at + $besta])
        [System.Runtime.Intrinsics.Vector512[double]] $topb = [System.Runtime.Intrinsics.Vector512]::Create([double]$b[$from + $bestb])
        [System.Runtime.Intrinsics.Vector512[double]] $suma = [System.Runtime.Intrinsics.Vector512[double]]::Zero
        [System.Runtime.Intrinsics.Vector512[double]] $sumb = [System.Runtime.Intrinsics.Vector512[double]]::Zero
        [System.Runtime.Intrinsics.Vector512[double]] $gap = [System.Runtime.Intrinsics.Vector512[double]]::Zero
        # With p the original's chances: the sum of p (log p - log q), where each log is a logit less its largest and less the log of its sum.
        for ([int] $i = 0; $i -lt $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Create($a, $at + $i)
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($b, $from + $i)
            for ([int] $half = 0; $half -lt 2; $half++) {
                [System.Runtime.Intrinsics.Vector512[double]] $x = [System.Runtime.Intrinsics.Vector512]::WidenLower($u)
                [System.Runtime.Intrinsics.Vector512[double]] $y = [System.Runtime.Intrinsics.Vector512]::WidenLower($v)
                if ($half -eq 1) { $x = [System.Runtime.Intrinsics.Vector512]::WidenUpper($u); $y = [System.Runtime.Intrinsics.Vector512]::WidenUpper($v) }
                $x = [System.Runtime.Intrinsics.Vector512]::Subtract($x, $topa)
                $y = [System.Runtime.Intrinsics.Vector512]::Subtract($y, $topb)
                [System.Runtime.Intrinsics.Vector512[double]] $p = [System.Runtime.Intrinsics.Vector512]::Exp($y)
                $suma = [System.Runtime.Intrinsics.Vector512]::Add($suma, [System.Runtime.Intrinsics.Vector512]::Exp($x))
                $sumb = [System.Runtime.Intrinsics.Vector512]::Add($sumb, $p)
                $gap = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, [System.Runtime.Intrinsics.Vector512]::Subtract($y, $x), $gap)
            }
        }
        [double] $alla = [System.Runtime.Intrinsics.Vector512]::Sum($suma)
        [double] $allb = [System.Runtime.Intrinsics.Vector512]::Sum($sumb)
        [double] $kl = [System.Runtime.Intrinsics.Vector512]::Sum($gap) / $allb - [Math]::Log($allb) + [Math]::Log($alla)
        [double] $same = 0
        if ($besta -eq $bestb) { $same = 1 }
        return [double[]]@($kl, $same)
    }
}

# One layer's weights and what it keeps from tile to tile.
class QwenLayer {
    [bool] $Linear
    [float[]] $NormOne
    [float[]] $NormTwo
    [QwenMatrix] $Gate           # the feed forward
    [QwenMatrix] $Up
    [QwenMatrix] $Down
    [QwenMatrix] $Join           # what the heads made, back to the model's width

    # Full attention.
    [QwenMatrix] $Query          # each head's queries, and behind them its gate if there is one
    [QwenMatrix] $Keys
    [QwenMatrix] $Values
    [float[]] $NormQuery
    [float[]] $NormKey
    [float[]] $KeptKeys          # head after head, each with room for every row
    [float[]] $KeptValues

    # Linear attention.
    [QwenMatrix] $Mixed          # queries, keys and values in one
    [QwenMatrix] $Side           # the gate
    [QwenMatrix] $Fade
    [QwenMatrix] $Rate
    [float[]] $Taps              # oldest row's weights first, for all channels
    [float[]] $FadeSpeed         # exp of A_log, for each head
    [float[]] $FadeShift
    [float[]] $NormOut
    [float[]] $Before            # three kept rows, then the tile's
    [float[]] $State             # heads by 128 keys by 128 values
    [float[]] $LastFade          # what the last token still has to write into the state
    [float[]] $LastKey
    [float[]] $LastWrite
}

class QwenModel {
    [int] $Threads
    [System.Threading.Barrier] $Gate
    [int] $Width                 # 2,560
    [int] $Inner                 # 9,216
    [int] $Heads                 # full attention: 16 heads, 4 of keys and values
    [int] $KeyHeads
    [int] $HeadWidth             # 256; Qwen3 has 128
    [int] $Turned                # 64 of them turn with the position; Qwen3 turns them all
    [bool] $Gated                # Qwen3 has no gate
    [double[]] $Speeds
    [QwenLayer[]] $Layers
    [float[]] $NormEnd
    [QwenMatrix] $Head           # also the table of tokens
    [double] $Least

    [int] $Room                  # rows that full attention can keep
    [int] $Past
    [int] $Rows                  # of this tile, up to 32
    [int] $Since                 # layers to run, for checks
    [int] $Until
    [bool] $Score                # logits for every row, or only for the last
    [int] $Scored
    [float[]] $Flow              # the tile: rows of the model's width
    [float[]] $Normed
    [float[]] $WorkA                 # work: 8,192 a row
    [float[]] $WorkB
    [float[]] $WorkC
    [float[]] $WorkD
    [float[]] $WorkE                 # work: the feed forward
    [float[]] $WorkF
    [float[]] $Logits
    [float[]] $Answers           # with these, the original's logits for the same rows, each thread also measures its rows' drift
    [double[]] $Drifts           # for each row the drift, then 1 for the same choice
    [float[]] $Ones

    [void] Ready([int] $space) {
        $this.Room = ($space + 15) -band -16
        [int] $wide = [Math]::Max(8192, 2 * $this.Heads * $this.HeadWidth)
        $this.Flow = [float[]]::new(32 * $this.Width); $this.Normed = [float[]]::new(32 * $this.Width)
        $this.WorkA = [float[]]::new(35 * $wide); $this.WorkB = [float[]]::new(32 * $wide); $this.WorkC = [float[]]::new(32 * $wide); $this.WorkD = [float[]]::new(32 * $wide)
        $this.WorkE = [float[]]::new(32 * $this.Inner); $this.WorkF = [float[]]::new(32 * $this.Inner)
        $this.Ones = [float[]]::new(256)
        for ([int] $i = 0; $i -lt 256; $i++) { $this.Ones[$i] = [float]1 }
        $this.Gate = [System.Threading.Barrier]::new($this.Threads)
        $this.Since = 0
        $this.Until = $this.Layers.Length
        $this.Drifts = [double[]]::new(64)
        $this.Fresh()
    }
    # Forget everything read so far.
    [void] Fresh() {
        $this.Past = 0
        foreach ($l in $this.Layers) {
            if ($null -eq $l) { continue }
            if ($l.Linear) {
                $l.Before = [float[]]::new(35 * 8192); $l.State = [float[]]::new(32 * 128 * 128)
                $l.LastFade = [float[]]::new(32); $l.LastKey = [float[]]::new(32 * 128); $l.LastWrite = [float[]]::new(32 * 128)
            } else {
                $l.KeptKeys = [float[]]::new($this.KeyHeads * $this.HeadWidth * $this.Room); $l.KeptValues = [float[]]::new($this.KeyHeads * $this.HeadWidth * $this.Room)
            }
        }
    }

    [int] Low([int] $me, [int] $count) { return [int][Math]::Floor([double]$count * $me / $this.Threads) }

    # A matrix over the tile. Each thread takes some of its panels.
    [void] Apply([int] $me, [QwenMatrix] $m, [float[]] $x, [int] $step, [float[]] $y) {
        [int] $panels = $m.Wide -shr 5
        [QwenMath]::Times($x, $step, $this.Rows, $m, $y, $this.Low($me, $panels), $this.Low($me + 1, $panels))
    }
    [void] Level([int] $me, [float[]] $gains) {
        $this.Gate.SignalAndWait()
        for ([int] $r = $this.Low($me, $this.Rows); $r -lt $this.Low($me + 1, $this.Rows); $r++) {
            [QwenMath]::Norm($this.Flow, $r * $this.Width, $this.Width, [double]1 / $this.Width, $this.Least, $gains, $this.Normed, $r * $this.Width)
        }
        $this.Gate.SignalAndWait()
    }
    # A matrix's result onto the model's own rows.
    [void] Onto([int] $me, [QwenMatrix] $m, [float[]] $x, [int] $step) {
        $this.Gate.SignalAndWait()
        $this.Apply($me, $m, $x, $step, $this.WorkD)
        [int] $panels = $m.Wide -shr 5
        [int] $first = 32 * $this.Low($me, $panels)
        [int] $count = 32 * $this.Low($me + 1, $panels) - $first
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [QwenMath]::Add($this.WorkD, $r * $m.Wide + $first, $this.Flow, $r * $this.Width + $first, $count) }
    }

    [void] Feed([int] $me, [QwenLayer] $l) {
        $this.Level($me, $l.NormTwo)
        $this.Apply($me, $l.Gate, $this.Normed, $this.Width, $this.WorkE)
        $this.Apply($me, $l.Up, $this.Normed, $this.Width, $this.WorkF)
        [int] $panels = $l.Gate.Wide -shr 5
        [int] $first = 32 * $this.Low($me, $panels)
        [int] $count = 32 * $this.Low($me + 1, $panels) - $first
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [QwenMath]::Silu($this.WorkE, $r * $this.Inner + $first, $count); [QwenMath]::Multiply($this.WorkF, $r * $this.Inner + $first, $this.WorkE, $r * $this.Inner + $first, $count) }
        $this.Onto($me, $l.Down, $this.WorkE, $this.Inner)
    }

    # Full attention: every row looks back at every row kept.
    [void] Attend([int] $me, [QwenLayer] $l, [float[]] $scores) {
        $this.Level($me, $l.NormOne)
        $this.Apply($me, $l.Query, $this.Normed, $this.Width, $this.WorkA)
        $this.Apply($me, $l.Keys, $this.Normed, $this.Width, $this.WorkB)
        $this.Apply($me, $l.Values, $this.Normed, $this.Width, $this.WorkC)
        $this.Gate.SignalAndWait()
        [int] $w = $this.HeadWidth
        [double] $share = [double]1 / $w
        for ([int] $h = $this.Low($me, $this.KeyHeads); $h -lt $this.Low($me + 1, $this.KeyHeads); $h++) {
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [int] $to = $w * ($this.Room * $h + $this.Past + $r)
                [QwenMath]::Norm($this.WorkB, $r * $l.Keys.Wide + $w * $h, $w, $share, $this.Least, $l.NormKey, $l.KeptKeys, $to)
                [QwenMath]::Turn($l.KeptKeys, $to, $this.Turned, $this.Speeds, $this.Past + $r)
                [Array]::Copy($this.WorkC, $r * $l.Values.Wide + $w * $h, $l.KeptValues, $to, $w)
            }
        }
        $this.Gate.SignalAndWait()
        [int] $each = $w
        if ($this.Gated) { $each = 2 * $w }
        [float] $scale = [float]([double]1 / [Math]::Sqrt([double]$w))
        for ([int] $h = $this.Low($me, $this.Heads); $h -lt $this.Low($me + 1, $this.Heads); $h++) {
            [int] $base = $w * $this.Room * [int][Math]::Floor([double]$h * $this.KeyHeads / $this.Heads)
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [int] $q = $r * $l.Query.Wide + $each * $h
                [int] $y = $r * $this.Heads * $w + $w * $h
                [QwenMath]::Norm($this.WorkA, $q, $w, $share, $this.Least, $l.NormQuery, $this.WorkA, $q)
                [QwenMath]::Turn($this.WorkA, $q, $this.Turned, $this.Speeds, $this.Past + $r)
                [int] $seen = $this.Past + $r + 1
                for ([int] $j = 0; $j -lt $seen; $j++) { $scores[$j] = [QwenMath]::Dot($this.WorkA, $q, $l.KeptKeys, $base + $w * $j, $w) }
                [QwenMath]::Softmax($scores, $seen, $scale)
                [Array]::Clear($this.WorkE, $y, $w)
                for ([int] $j = 0; $j -lt $seen; $j++) { [QwenMath]::Join($scores[$j], $l.KeptValues, $base + $w * $j, $this.WorkE, $y, $w) }
                if ($this.Gated) { [QwenMath]::Sigmoid($this.WorkA, $q + $w, $w); [QwenMath]::Multiply($this.WorkA, $q + $w, $this.WorkE, $y, $w) }
            }
        }
        $this.Onto($me, $l.Join, $this.WorkE, $this.Heads * $w)
    }

    # Linear attention: no row is kept. Each of 32 heads has a table of 128 keys by 128 values. A token fades the table, looks up
    # its own key, writes in what is missing between its value and what it found, and then reads the table with its query.
    [void] Recall([int] $me, [QwenLayer] $l, [float[]] $recalled, [float[]] $read) {
        $this.Level($me, $l.NormOne)
        $this.Apply($me, $l.Mixed, $this.Normed, $this.Width, $this.WorkB)
        $this.Apply($me, $l.Side, $this.Normed, $this.Width, $this.WorkC)
        if ($me -eq 0) {
            [QwenMath]::Times($this.Normed, $this.Width, $this.Rows, $l.Fade, $this.WorkD, 0, 1)
            [QwenMath]::Times($this.Normed, $this.Width, $this.Rows, $l.Rate, $this.WorkF, 0, 1)
        }
        $this.Gate.SignalAndWait()
        # Four rows of each channel, then the bend.
        [int] $first = 1024 * $this.Low($me, 8)
        [int] $count = 1024 * $this.Low($me + 1, 8) - $first
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [Array]::Copy($this.WorkB, 8192 * $r + $first, $l.Before, 8192 * ($r + 3) + $first, $count) }
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [QwenMath]::Taps($l.Before, $r, 8192, $l.Taps, $first, $count, $this.WorkA); [QwenMath]::Silu($this.WorkA, 8192 * $r + $first, $count) }
        for ([int] $r = 0; $r -lt 3; $r++) { [Array]::Copy($l.Before, 8192 * ($this.Rows + $r) + $first, $l.Before, 8192 * $r + $first, $count) }
        $this.Gate.SignalAndWait()
        # A head of queries and keys serves two of values. Both have length 1, and the query is then over the root of 128.
        for ([int] $h = $this.Low($me, 16); $h -lt $this.Low($me + 1, 16); $h++) {
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [QwenMath]::Norm($this.WorkA, 8192 * $r + 128 * $h, 128, [double]1, [double]1e-6, $this.Ones, $this.WorkA, 8192 * $r + 128 * $h)
                [QwenMath]::Norm($this.WorkA, 8192 * $r + 2048 + 128 * $h, 128, [double]1, [double]1e-6, $this.Ones, $this.WorkA, 8192 * $r + 2048 + 128 * $h)
            }
        }
        $this.Gate.SignalAndWait()
        [float] $even = [float]([double]1 / [Math]::Sqrt([double]128))
        for ([int] $h = $this.Low($me, 32); $h -lt $this.Low($me + 1, 32); $h++) {
            [int] $table = 16384 * $h
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [int] $q = 8192 * $r + 128 * ($h -shr 1)
                [int] $k = $q + 2048
                [int] $v = 8192 * $r + 4096 + 128 * $h
                [int] $y = 4096 * $r + 128 * $h
                [QwenMath]::Sweep($l.State, $table, $l.LastFade[$h], $l.LastKey, 128 * $h, $l.LastWrite, 128 * $h, $this.WorkA, $k, $this.WorkA, $q, $recalled, $read)
                [double] $a = [double]$this.WorkD[32 * $r + $h] + [double]$l.FadeShift[$h]
                [double] $soft = $a
                if ($a -lt [double]40) { $soft = [Math]::Log([double]1 + [Math]::Exp($a)) }
                [float] $fade = [float][Math]::Exp(-[double]$l.FadeSpeed[$h] * $soft)
                [float] $rate = [float]([double]1 / ([double]1 + [Math]::Exp(-[double]$this.WorkF[32 * $r + $h])))
                # What is missing, times how much of it to write: rate (v - fade recalled). It goes into the table with the next trip.
                [Array]::Clear($l.LastWrite, 128 * $h, 128)
                [QwenMath]::Join($rate, $this.WorkA, $v, $l.LastWrite, 128 * $h, 128)
                [QwenMath]::Join([float](-$rate * $fade), $recalled, 0, $l.LastWrite, 128 * $h, 128)
                [Array]::Copy($this.WorkA, $k, $l.LastKey, 128 * $h, 128)
                $l.LastFade[$h] = $fade
                # What the query reads once that is written: fade read + (q k) written.
                [Array]::Clear($this.WorkE, $y, 128)
                [QwenMath]::Join([float]($fade * $even), $read, 0, $this.WorkE, $y, 128)
                [QwenMath]::Join([float]([QwenMath]::Dot($this.WorkA, $q, $this.WorkA, $k, 128) * $even), $l.LastWrite, 128 * $h, $this.WorkE, $y, 128)
                [QwenMath]::Norm($this.WorkE, $y, 128, [double]1 / 128, $this.Least, $l.NormOut, $this.WorkE, $y)
                [QwenMath]::Silu($this.WorkC, $y, 128)
                [QwenMath]::Multiply($this.WorkC, $y, $this.WorkE, $y, 128)
            }
        }
        $this.Onto($me, $l.Join, $this.WorkE, 4096)
    }

    # One thread's part of a tile: Flow holds its rows, and then what the last layer made of them.
    [void] Run([int] $me) {
        [float[]] $scores = [float[]]::new($this.Room + 16)
        [float[]] $recalled = [float[]]::new(128)
        [float[]] $read = [float[]]::new(128)
        for ([int] $n = $this.Since; $n -lt $this.Until; $n++) {
            [QwenLayer] $l = $this.Layers[$n]
            if ($l.Linear) { $this.Recall($me, $l, $recalled, $read) } else { $this.Attend($me, $l, $scores) }
            $this.Feed($me, $l)
        }
        $this.Gate.SignalAndWait()
        if ($me -eq 0) { $this.Past += $this.Rows }
        if ($null -eq $this.Head -or $this.Until -lt $this.Layers.Length) { return }
        $this.Level($me, $this.NormEnd)
        if ($me -eq 0) {
            $this.Scored = $this.Rows
            if (-not $this.Score -and $this.Rows -gt 1) { [Array]::Copy($this.Normed, $this.Width * ($this.Rows - 1), $this.Normed, 0, $this.Width); $this.Rows = 1; $this.Scored = 1 }
            if ($null -eq $this.Logits -or $this.Logits.Length -lt $this.Rows * $this.Head.Wide) { $this.Logits = [float[]]::new($this.Rows * $this.Head.Wide) }
        }
        $this.Gate.SignalAndWait()
        $this.Apply($me, $this.Head, $this.Normed, $this.Width, $this.Logits)
        $this.Gate.SignalAndWait()
        if ($null -eq $this.Answers) { return }
        for ([int] $r = $me; $r -lt $this.Rows; $r += $this.Threads) {
            [double[]] $d = [QwenMath]::Drift($this.Logits, $r * $this.Head.Wide, $this.Answers, $r * $this.Head.Outputs, $this.Head.Outputs)
            $this.Drifts[2 * $r] = $d[0]
            $this.Drifts[2 * $r + 1] = $d[1]
        }
        $this.Gate.SignalAndWait()
    }
    [int] Likeliest([int] $row) {
        [int] $at = $row * $this.Head.Wide
        [int] $best = 0
        for ([int] $i = 1; $i -lt $this.Head.Outputs; $i++) { if ($this.Logits[$at + $i] -gt $this.Logits[$at + $best]) { $best = $i } }
        return $best
    }
}

class QwenThread {
    [int] $Me
    [QwenModel] $Model
    # Or one matrix's rows from the released file.
    [string] $Path
    [long] $Start
    [QwenMatrix] $Matrix
    [int] $Of                    # how many threads share it: each takes every so manyth panel
    [void] Go() {
        if ($null -ne $this.Model) { $this.Model.Run($this.Me); return }
        [System.IO.FileStream] $s = [System.IO.File]::OpenRead($this.Path)
        [int] $size = 2 * $this.Matrix.Inputs
        [byte[]] $raw = [byte[]]::new(32 * $size)
        for ([int] $row = 32 * $this.Me; $row -lt $this.Matrix.Outputs; $row += 32 * $this.Of) {
            [int] $rows = [Math]::Min(32, $this.Matrix.Outputs - $row)
            $s.Position = $this.Start + [long]$row * $size
            [int] $have = 0
            while ($have -lt $rows * $size) { [int] $n = $s.Read($raw, $have, $rows * $size - $have); if ($n -le 0) { throw [System.IO.EndOfStreamException]::new($this.Path) }; $have += $n }
            $this.Matrix.Take($raw, $row, $rows)
        }
        $s.Dispose()
    }
}

# Text to tokens and back, from Qwen's list of joins (merges.txt) alone.
class QwenWords {
    [System.Collections.Generic.Dictionary[string,int]] $Pieces
    [System.Collections.Generic.Dictionary[string,int]] $Joins
    [string[]] $Signs            # such as <|im_end|>, from token $FirstSign on
    [int] $FirstSign
    [string[]] $Letters          # the sign that stands for each byte
    [string[]] $Spelled          # each token, in those signs
    [System.Collections.Generic.Dictionary[char,int]] $Bytes

    # Tokens follow from the joins: the 256 bytes, those that print first, then each join that makes a new piece. A few numbers in
    # between belong to tokens that no join makes, so no text turns into them. They are left out by number.
    static [QwenWords] Create([string[]] $pairs, [int[]] $unmade, [string[]] $named) {
        [QwenWords] $w = [QwenWords]::new()
        $w.Pieces = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $w.Joins = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $w.Bytes = [System.Collections.Generic.Dictionary[char,int]]::new()
        $w.Letters = [string[]]::new(256)
        $w.Spelled = [string[]]::new($pairs.Length + 256 + $unmade.Length)
        [int] $id = 0
        [int] $next = 256
        for ([int] $round = 0; $round -lt 2; $round++) {
            for ([int] $b = 0; $b -lt 256; $b++) {
                [bool] $prints = ($b -ge 33 -and $b -le 126) -or ($b -ge 161 -and $b -le 172) -or $b -ge 174
                if ($prints -ne ($round -eq 0)) { continue }
                [int] $code = $b
                if ($round -eq 1) { $code = $next; $next++ }
                $w.Letters[$b] = [string][char]$code
                $w.Bytes.Add([char]$code, $b)
                $w.Pieces.Add($w.Letters[$b], $id)
                $w.Spelled[$id] = $w.Letters[$b]
                $id++
            }
        }
        [int] $gap = 0
        for ([int] $i = 0; $i -lt $pairs.Length; $i++) {
            if ($pairs[$i].Length -lt 3 -or $pairs[$i].StartsWith('#version', [StringComparison]::Ordinal)) { continue }
            $w.Joins[$pairs[$i]] = $w.Joins.Count
            [string] $piece = $pairs[$i].Replace(' ', '')
            if ($w.Pieces.ContainsKey($piece)) { continue }
            while ($gap -lt $unmade.Length -and $unmade[$gap] -eq $id) { $gap++; $id++ }
            $w.Pieces.Add($piece, $id)
            $w.Spelled[$id] = $piece
            $id++
        }
        $w.Signs = $named
        $w.FirstSign = $id
        return $w
    }

    # 1 a letter or a mark on one, 2 a digit, 3 the end of a line, 4 another space, 0 anything else.
    static [int] Kind([string] $text, [int] $at) {
        [char] $c = $text[$at]
        if ([int]$c -eq 10 -or [int]$c -eq 13) { return 3 }
        if ([char]::IsWhiteSpace($c)) { return 4 }
        [int] $n = [int][System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($text, $at)
        if ($n -le 7) { return 1 }
        if ($n -le 10) { return 2 }
        return 0
    }
    static [bool] Marks([string] $text, [int] $at) {
        [int] $n = [int][System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($text, $at)
        return $n -ge 5 -and $n -le 7
    }
    static [int] Step([string] $text, [int] $at) {
        if ([char]::IsHighSurrogate($text[$at]) -and $at + 1 -lt $text.Length -and [char]::IsLowSurrogate($text[$at + 1])) { return 2 }
        return 1
    }
    static [int] While([string] $text, [int] $at, [int] $stop, [int] $kind) {
        while ($at -lt $stop -and [QwenWords]::Kind($text, $at) -eq $kind) { $at += [QwenWords]::Step($text, $at) }
        return $at
    }

    # Where the word that starts at $at ends: an ending such as 's; letters with one sign or space before them; one digit;
    # signs with a space before them and the line ends behind them; spaces up to the last line end; or spaces, of which the last goes with what follows.
    static [int] End([string] $text, [int] $at, [int] $stop) {
        if ([int]$text[$at] -eq 39 -and $at + 1 -lt $stop) {
            [int] $c = [int][char]::ToLowerInvariant($text[$at + 1])
            # The long s, U+017F, is an s when case is ignored.
            if ($c -eq 383 -or $c -eq 115 -or $c -eq 116 -or $c -eq 109 -or $c -eq 100) { return $at + 2 }
            if ($at + 2 -lt $stop) {
                [int] $d = [int][char]::ToLowerInvariant($text[$at + 2])
                if (($c -eq 114 -and $d -eq 101) -or ($c -eq 118 -and $d -eq 101) -or ($c -eq 108 -and $d -eq 108)) { return $at + 3 }
            }
        }
        [int] $kind = [QwenWords]::Kind($text, $at)
        if ($kind -eq 1) { return [QwenWords]::While($text, $at, $stop, 1) }
        [int] $after = $at + [QwenWords]::Step($text, $at)
        if ($kind -eq 2) { return $after }
        if ($kind -ne 3 -and $after -lt $stop -and [QwenWords]::Kind($text, $after) -eq 1) { return [QwenWords]::While($text, $after, $stop, 1) }
        if ($kind -eq 0) { return [QwenWords]::While($text, [QwenWords]::While($text, $at, $stop, 0), $stop, 3) }
        if ([int]$text[$at] -eq 32 -and $after -lt $stop -and [QwenWords]::Kind($text, $after) -eq 0) { return [QwenWords]::While($text, [QwenWords]::While($text, $after, $stop, 0), $stop, 3) }
        [int] $i = $at
        [int] $line = -1
        while ($i -lt $stop -and [QwenWords]::Kind($text, $i) -ge 3) { if ([QwenWords]::Kind($text, $i) -eq 3) { $line = $i + 1 }; $i++ }
        if ($line -ge 0) { return $line }
        if ($i -lt $stop -and $i - $at -gt 1) { $i-- }
        return $i
    }

    [void] Word([string] $word, [System.Collections.Generic.List[int]] $to) {
        [byte[]] $raw = [System.Text.Encoding]::UTF8.GetBytes($word)
        [string[]] $parts = [string[]]::new($raw.Length)
        for ([int] $i = 0; $i -lt $raw.Length; $i++) { $parts[$i] = $this.Letters[[int]$raw[$i]] }
        [int] $n = $parts.Length
        while ($n -gt 1) {
            [int] $best = [int]::MaxValue
            [int] $where = -1
            for ([int] $i = 0; $i + 1 -lt $n; $i++) {
                [string] $pair = $parts[$i] + ' ' + $parts[$i + 1]
                if ($this.Joins.ContainsKey($pair)) {
                    [int] $place = $this.Joins[$pair]
                    if ($place -lt $best) { $best = $place; $where = $i }
                }
            }
            if ($where -lt 0) { break }
            $parts[$where] = $parts[$where] + $parts[$where + 1]
            for ([int] $i = $where + 1; $i + 1 -lt $n; $i++) { $parts[$i] = $parts[$i + 1] }
            $n--
        }
        for ([int] $i = 0; $i -lt $n; $i++) { $to.Add($this.Pieces[$parts[$i]]) }
    }

    [int[]] Tokens([string] $given) {
        [string] $text = $given.Normalize()
        [System.Collections.Generic.List[int]] $said = [System.Collections.Generic.List[int]]::new()
        [int] $at = 0
        while ($at -lt $text.Length) {
            [int] $stop = $text.Length
            [int] $sign = -1
            for ([int] $k = 0; $k -lt $this.Signs.Length; $k++) {
                [int] $found = $text.IndexOf($this.Signs[$k], $at, [StringComparison]::Ordinal)
                if ($found -ge 0 -and $found -lt $stop) { $stop = $found; $sign = $k }
            }
            while ($at -lt $stop) {
                [int] $end = [QwenWords]::End($text, $at, $stop)
                $this.Word($text.Substring($at, $end - $at), $said)
                $at = $end
            }
            if ($sign -ge 0) { $said.Add($this.FirstSign + $sign); $at = $stop + $this.Signs[$sign].Length }
        }
        return $said.ToArray()
    }

    # A token's bytes. A letter may be split over two tokens, so join the bytes before reading them as text.
    [byte[]] Raw([int] $token) {
        if ($token -ge $this.FirstSign) {
            if ($token - $this.FirstSign -ge $this.Signs.Length) { return [byte[]]::new(0) }
            return [System.Text.Encoding]::UTF8.GetBytes($this.Signs[$token - $this.FirstSign])
        }
        [string] $s = $this.Spelled[$token]
        if ($null -eq $s) { return [byte[]]::new(0) }
        [byte[]] $b = [byte[]]::new($s.Length)
        for ([int] $i = 0; $i -lt $s.Length; $i++) { $b[$i] = [byte]$this.Bytes[$s[$i]] }
        return $b
    }
}
