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
#
# A ternary matrix keeps its weights as they were released: -1, 0 and 1, one step size for every 128 inputs of an output, and a turn
# that its inputs take first (Spin). In memory they take two bits each, in panels that are in the Hexagon matrix unit's own order.

class QwenMatrix {
    [int] $Inputs
    [int] $Outputs
    [int] $Wide          # outputs up to the next 32
    [int] $Bits          # 16 is the answer key: the released weights as they are
    [bool] $Carry        # what rounding leaves over goes on to the row's next weight
    [sbyte[]] $Panels
    [ushort[]] $Key
    [float[]] $Scale     # one step size for each output
    [bool] $Ternary      # weights of -1, 0 and 1, two bits each, as Spin's inputs take them:
    [int[]] $Codes       # by panel, then 16 inputs, then 32 outputs: 01 is 1 and 11 is -1; byte b of a word has inputs b, b + 4, b + 8 and b + 12
    [ushort[]] $Steps    # by panel, then 128 inputs, then 32 outputs: 16-bit floats
    [float[]] $Signs     # one for each input, 1 or -1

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

    static [QwenMatrix] Three([int] $made, [int] $from, [float[]] $turn) {
        [QwenMatrix] $m = [QwenMatrix]::new()
        $m.Outputs = $made
        $m.Inputs = $from
        $m.Wide = $made
        $m.Bits = 2
        $m.Ternary = $true
        $m.Codes = [int[]]::new($made * ($from -shr 4))
        $m.Steps = [ushort[]]::new($made * ($from -shr 7))
        $m.Signs = $turn
        return $m
    }

    # Rows of released weights, bf16, from row $first on. An output's step is its largest weight over the largest whole number.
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

    # 32-bit numbers that are 16-bit ones, bf16, with zeros behind them.
    [void] Keep([float[]] $x) {
        for ([int] $n = 0; $n -lt $x.Length; $n++) {
            [int] $row = [int][Math]::Floor([double]$n / $this.Inputs)
            [int] $whole = [BitConverter]::SingleToInt32Bits($x[$n])
            if (($whole -band 65535) -ne 0) { throw [System.IO.InvalidDataException]::new('A number that 16 bits do not hold') }
            $this.Key[($row -band -32) * $this.Inputs + ($row -band 31) + 32 * ($n - $row * $this.Inputs)] = [ushort](($whole -shr 16) -band 65535)
            $this.Scale[$row] = [float]1
        }
    }

    # One output's weights as numbers: a token's row, when the head's matrix is also the table of tokens.
    [void] Row([int] $row, [float[]] $y, [int] $to) {
        if ($this.Ternary) {
            [int] $words = ($row -band -32) * ($this.Inputs -shr 4) + ($row -band 31)
            [int] $sizes = ($row -band -32) * ($this.Inputs -shr 7) + ($row -band 31)
            for ([int] $i = 0; $i -lt $this.Inputs; $i++) {
                [int] $code = $this.Codes[$words + 32 * ($i -shr 4)] -shl (30 - 2 * [QwenTernary]::Place($i))
                $y[$to + $i] = [float]([float]($code -shr 30) * [QwenTernary]::Half($this.Steps[$sizes + 32 * ($i -shr 7)]))
            }
            [QwenTernary]::Back($y, $to, $this.Inputs, $this.Signs)
            return
        }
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

    # $rows rows by the panels from $first up to $last. For a ternary matrix the rows are Spin's tables.
    static [void] Times([float[]] $x, [int] $step, [int] $rows, [QwenMatrix] $m, [float[]] $y, [int] $first, [int] $last) {
        for ([int] $p = $first; $p -lt $last; $p++) {
            if ($m.Ternary) {
                for ([int] $r = 0; $r -lt $rows; $r++) { [QwenTernary]::One($x, $r * $step, $m.Codes, 2 * $p * $m.Inputs, $m.Steps, $p * ($m.Inputs -shr 2), $m.Inputs, $y, $r * $m.Wide + 32 * $p) }
                continue
            }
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
        [double] $topa = [double]$a[$at + $besta]
        [double] $topb = [double]$b[$from + $bestb]
        [double] $suma = 0
        [double] $sumb = 0
        for ([int] $i = 0; $i -lt $count; $i++) { $suma += [Math]::Exp([double]$a[$at + $i] - $topa); $sumb += [Math]::Exp([double]$b[$from + $i] - $topb) }
        [double] $la = [Math]::Log($suma)
        [double] $lb = [Math]::Log($sumb)
        [double] $kl = 0
        for ([int] $i = 0; $i -lt $count; $i++) {
            [double] $y = [double]$b[$from + $i] - $topb - $lb
            if ($y -gt [double]-40) { $kl += [Math]::Exp($y) * ($y - ([double]$a[$at + $i] - $topa - $la)) }
        }
        [double] $same = 0
        if ($besta -eq $bestb) { $same = 1 }
        return [double[]]@($kl, $same)
    }
}

# Ternary matrices. Their inputs are turned first: each number takes its sign, and each 1,024 of them go through a Walsh-Hadamard
# transform over the root of 1,024. A table of rows is turned back the same way: the transform, then the signs.
class QwenTernary {
    # Where input $i of 16 stands in its word, counted in codes.
    static [int] Place([int] $i) { return 4 * ($i -band 3) + (($i -band 15) -shr 2) }
    # A 16-bit float that is zero or more, as 32 bits.
    static [float] Half([ushort] $h) { return [float]([BitConverter]::Int32BitsToSingle([int]$h -shl 13) * [BitConverter]::Int32BitsToSingle(0x77800000)) }

    # The transform of 1,024 numbers in place: within each vector of 16, then across the 64 vectors.
    static [void] Walsh([float[]] $x, [int] $at, [float[]] $small) {
        for ([int] $v = $at; $v -lt $at + 1024; $v += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($x[$v]), [System.Runtime.Intrinsics.Vector512]::Create($small, 0))
            for ([int] $i = 1; $i -lt 16; $i++) { $sum = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($x[$v + $i]), [System.Runtime.Intrinsics.Vector512]::Create($small, 16 * $i), $sum) }
            [System.Runtime.Intrinsics.Vector512]::CopyTo($sum, $x, $v)
        }
        for ([int] $apart = 16; $apart -lt 1024; $apart += $apart) {
            for ([int] $from = $at; $from -lt $at + 1024; $from += 2 * $apart) {
                for ([int] $v = $from; $v -lt $from + $apart; $v += 16) {
                    [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512]::Create($x, $v)
                    [System.Runtime.Intrinsics.Vector512[float]] $b = [System.Runtime.Intrinsics.Vector512]::Create($x, $v + $apart)
                    [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a, $b), $x, $v)
                    [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Subtract($a, $b), $x, $v + $apart)
                }
            }
        }
    }
    # The 16 by 16 transform, over 32: with it the whole one comes out over the root of 1,024.
    static [float[]] Small() {
        [float[]] $m = [float[]]::new(256)
        for ([int] $i = 0; $i -lt 16; $i++) {
            for ([int] $j = 0; $j -lt 16; $j++) {
                [int] $both = $i -band $j
                [int] $odd = ($both -bxor ($both -shr 1) -bxor ($both -shr 2) -bxor ($both -shr 3)) -band 1
                $m[16 * $i + $j] = [float](1 - 2 * $odd) / [float]32
            }
        }
        return $m
    }
    static [void] Back([float[]] $x, [int] $at, [int] $count, [float[]] $signs) {
        [float[]] $small = [QwenTernary]::Small()
        for ([int] $b = 0; $b -lt $count; $b += 1024) { [QwenTernary]::Walsh($x, $at + $b, $small) }
        [QwenMath]::Multiply($signs, 0, $x, $at, $count)
    }
    # Turns 1,024 inputs, and writes what each four bits of a word stand for: the sum of two inputs, each times 0, 1 or -1.
    static [void] Spin([float[]] $x, [int] $at, [float[]] $signs, [int] $first, [float[]] $small, [float[]] $work, [float[]] $table, [int] $to) {
        [Array]::Copy($x, $at, $work, 0, 1024)
        [QwenMath]::Multiply($signs, $first, $work, 0, 1024)
        [QwenTernary]::Walsh($work, 0, $small)
        [float[]] $ways = [float[]]::new(32)
        for ([int] $c = 0; $c -lt 4; $c++) { for ([int] $k = 0; $k -lt 4; $k++) { [int] $n = 4 * $c + $k; if (($c -band 1) -eq 1) { $ways[16 + $n] = [float](2 - $c) }; if (($k -band 1) -eq 1) { $ways[$n] = [float](2 - $k) } } }
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create($ways, 0)
        [System.Runtime.Intrinsics.Vector512[float]] $two = [System.Runtime.Intrinsics.Vector512]::Create($ways, 16)
        for ([int] $i = 0; $i -lt 1024; $i += 16) {
            for ([int] $n = 0; $n -lt 8; $n++) {
                [int] $from = $i + ($n -shr 1) + 8 * ($n -band 1)
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create($work[$from]), $one, [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($work[$from + 4]), $two)), $table, $to + 8 * $i + 16 * $n)
            }
        }
    }

    # One row, as Spin's table, by a panel of 32 outputs. Four bits of 16 outputs' words pick 16 sums at once.
    static [void] One([float[]] $table, [int] $at, [int[]] $codes, [int] $from, [ushort[]] $steps, [int] $step, [int] $inputs, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[int]] $low = [System.Runtime.Intrinsics.Vector512]::Create([int]15)
        [System.Runtime.Intrinsics.Vector512[float]] $lift = [System.Runtime.Intrinsics.Vector512]::Create([BitConverter]::Int32BitsToSingle(0x77800000))
        [System.Runtime.Intrinsics.Vector512[float]] $all0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $all1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $g = 0; $g -lt $inputs; $g += 128) {
            [System.Runtime.Intrinsics.Vector512[float]] $sum0 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            [System.Runtime.Intrinsics.Vector512[float]] $sum1 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $i = $g; $i -lt $g + 128; $i += 16) {
                [int] $t = $at + 8 * $i
                [int] $w = $from + 2 * $i
                [System.Runtime.Intrinsics.Vector512[float]] $t0 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 0)
                [System.Runtime.Intrinsics.Vector512[float]] $t1 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $t2 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 32)
                [System.Runtime.Intrinsics.Vector512[float]] $t3 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 48)
                [System.Runtime.Intrinsics.Vector512[float]] $t4 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 64)
                [System.Runtime.Intrinsics.Vector512[float]] $t5 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 80)
                [System.Runtime.Intrinsics.Vector512[float]] $t6 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 96)
                [System.Runtime.Intrinsics.Vector512[float]] $t7 = [System.Runtime.Intrinsics.Vector512]::Create($table, $t + 112)
                [System.Runtime.Intrinsics.Vector512[int]] $c0 = [System.Runtime.Intrinsics.Vector512]::Create($codes, $w + 0)
                $sum0 = [System.Runtime.Intrinsics.Vector512]::Add($sum0, [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t0, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd($c0, $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t1, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 4), $low))), [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t2, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 8), $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t3, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 12), $low)))), [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t4, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 16), $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t5, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 20), $low))), [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t6, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 24), $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t7, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c0, 28), $low))))))
                [System.Runtime.Intrinsics.Vector512[int]] $c1 = [System.Runtime.Intrinsics.Vector512]::Create($codes, $w + 16)
                $sum1 = [System.Runtime.Intrinsics.Vector512]::Add($sum1, [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t0, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd($c1, $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t1, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 4), $low))), [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t2, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 8), $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t3, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 12), $low)))), [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t4, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 16), $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t5, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 20), $low))), [System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ShuffleNative($t6, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 24), $low)), [System.Runtime.Intrinsics.Vector512]::ShuffleNative($t7, [System.Runtime.Intrinsics.Vector512]::BitwiseAnd([System.Runtime.Intrinsics.Vector512]::ShiftRightLogical($c1, 28), $low))))))
            }
            [System.Runtime.Intrinsics.Vector512[ushort]] $h = [System.Runtime.Intrinsics.Vector512]::Create($steps, $step + ($g -shr 2))
            $all0 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($sum0, [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::WidenLower($h), 13)), $lift), $all0)
            $all1 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($sum1, [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::WidenUpper($h), 13)), $lift), $all1)
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo($all0, $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($all1, $y, $to + 16)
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

# Draws the next token the way the model's makers say to: less for what was already said, then by heat, the likeliest few, and of
# those the ones that make up a share of the chances. The same seed draws the same tokens from the same numbers.
class QwenPick {
    [float] $Warmth              # temperature
    [int] $TopK                   # top-k
    [double] $Mass              # top-p
    [float] $Penalty             # presence penalty: what a token's score loses once it has been written
    [System.Random] $Dice
    [bool[]] $Said
    static [QwenPick] Create([float] $heat, [int] $few, [double] $share, [float] $again, [int] $seed) {
        [QwenPick] $p = [QwenPick]::new()
        $p.Warmth = $heat
        $p.TopK = $few
        $p.Mass = $share
        $p.Penalty = $again
        $p.Dice = [System.Random]::new($seed)
        return $p
    }
    [int] Draw([float[]] $scores, [int] $many) {
        if ($null -eq $this.Said) { $this.Said = [bool[]]::new($many) }
        [int[]] $who = [int[]]::new($this.TopK)
        [double[]] $high = [double[]]::new($this.TopK)
        [int] $held = 0
        for ([int] $i = 0; $i -lt $many; $i++) {
            [double] $s = $scores[$i]
            if ($this.Said[$i]) { $s -= $this.Penalty }
            if ($held -eq $this.TopK -and $s -le $high[$held - 1]) { continue }
            if ($held -lt $this.TopK) { $held++ }
            [int] $at = $held - 1
            while ($at -gt 0 -and $high[$at - 1] -lt $s) { $high[$at] = $high[$at - 1]; $who[$at] = $who[$at - 1]; $at-- }
            $high[$at] = $s
            $who[$at] = $i
        }
        [double] $all = 0.0
        [double] $top = $high[0]
        for ([int] $i = 0; $i -lt $held; $i++) { $high[$i] = [Math]::Exp(($high[$i] - $top) / $this.Warmth); $all += $high[$i] }
        # The last one taken is the one that brings the sum to the share.
        [double] $sum = 0.0
        [int] $taken = 0
        while ($taken -lt $held -and $sum -lt $this.Mass * $all) { $sum += $high[$taken]; $taken++ }
        [double] $point = $this.Dice.NextDouble() * $sum
        [int] $one = 0
        while ($one -lt $taken - 1 -and $point -ge $high[$one]) { $point -= $high[$one]; $one++ }
        $this.Said[$who[$one]] = $true
        return $who[$one]
    }
}

class QwenModel {
    [int] $Threads
    [System.Threading.Barrier] $Gate
    [int] $Width                 # 2,560 in the 4B, 5,120 in the 27B
    [int] $Inner                 # 9,216 or 17,408
    [int] $Heads                 # full attention: 16 or 24 heads, 4 of keys and values
    [int] $KeyHeads
    [int] $HeadWidth             # 256; Qwen3 has 128
    [int] $Turned                # 64 of them turn with the position; Qwen3 turns them all
    [bool] $Gated                # Qwen3 has no gate
    [double[]] $Speeds
    [int] $Asks                  # linear attention: 16 heads of queries and keys, each 128 wide,
    [int] $Tables                # and 32 or 48 of values, each with a table of its own
    [int] $Asked                 # their widths in a row: 2,048,
    [int] $Valued                # 4,096 or 6,144,
    [int] $Mix                   # and 8,192 or 10,240 for queries, keys and values together
    [QwenLayer[]] $Layers
    [float[]] $NormEnd
    [QwenMatrix] $Head
    [QwenMatrix] $Words          # the table of tokens; the 4B's is its head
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
    [float[]] $WorkA                 # work: as wide as the widest result of an attention matrix
    [float[]] $WorkB
    [float[]] $WorkC
    [float[]] $WorkD
    [float[]] $WorkE                 # work: the feed forward
    [float[]] $WorkF
    [float[]] $Spun                  # a ternary matrix's inputs, turned, as tables of eight numbers for each
    [float[]] $Small
    [float[]] $Logits
    [float[]] $Ones
    [string] $Fault              # why a thread stopped
    [double] $ReadSeconds        # what the last Write took to read the prompt, and to write
    [double] $WriteSeconds

    [void] Ready([int] $space) {
        $this.Room = ($space + 15) -band -16
        $this.Asked = 128 * $this.Asks
        $this.Valued = 128 * $this.Tables
        $this.Mix = 2 * $this.Asked + $this.Valued
        [int] $wide = [Math]::Max($this.Mix, 2 * $this.Heads * $this.HeadWidth)
        $this.Flow = [float[]]::new(32 * $this.Width); $this.Normed = [float[]]::new(32 * $this.Width)
        $this.WorkA = [float[]]::new(35 * $wide); $this.WorkB = [float[]]::new(32 * $wide); $this.WorkC = [float[]]::new(32 * $wide); $this.WorkD = [float[]]::new(32 * $wide)
        $this.WorkE = [float[]]::new(32 * $this.Inner); $this.WorkF = [float[]]::new(32 * $this.Inner)
        $this.Ones = [float[]]::new(256)
        for ([int] $i = 0; $i -lt 256; $i++) { $this.Ones[$i] = [float]1 }
        if ($null -eq $this.Words) { $this.Words = $this.Head }
        foreach ($l in $this.Layers) { if ($null -ne $l -and $l.Gate.Ternary -and $null -eq $this.Spun) { $this.Spun = [float[]]::new(256 * $this.Inner); $this.Small = [QwenTernary]::Small() } }
        $this.Gate = [System.Threading.Barrier]::new($this.Threads)
        $this.Since = 0
        $this.Until = $this.Layers.Length
        $this.Fresh()
    }
    # Forget everything read so far.
    [void] Fresh() {
        $this.Past = 0
        foreach ($l in $this.Layers) {
            if ($null -eq $l) { continue }
            if ($l.Linear) {
                $l.Before = [float[]]::new(35 * $this.Mix); $l.State = [float[]]::new($this.Tables * 128 * 128)
                $l.LastFade = [float[]]::new($this.Tables); $l.LastKey = [float[]]::new($this.Valued); $l.LastWrite = [float[]]::new($this.Valued)
            } else {
                $l.KeptKeys = [float[]]::new($this.KeyHeads * $this.HeadWidth * $this.Room); $l.KeptValues = [float[]]::new($this.KeyHeads * $this.HeadWidth * $this.Room)
            }
        }
    }

    [int] Low([int] $me, [int] $count) { return [int][Math]::Floor([double]$count * $me / $this.Threads) }

    # A matrix over the tile. Each thread takes some of its panels.
    [void] Apply([int] $me, [QwenMatrix] $m, [float[]] $x, [int] $step, [float[]] $y) {
        [int] $panels = $m.Wide -shr 5
        if ($m.Ternary) { [QwenMath]::Times($this.Spun, 8 * $m.Inputs, $this.Rows, $m, $y, $this.Low($me, $panels), $this.Low($me + 1, $panels)); return }
        [QwenMath]::Times($x, $step, $this.Rows, $m, $y, $this.Low($me, $panels), $this.Low($me + 1, $panels))
    }
    # Turns the tile for the ternary matrices that read it next: all of them have the same signs. Another kind needs no turn.
    [void] Spin([int] $me, [QwenMatrix] $m, [float[]] $x, [int] $step) {
        if (-not $m.Ternary) { return }
        [int] $each = $m.Inputs -shr 10
        [int] $parts = $this.Rows * $each
        [float[]] $work = [float[]]::new(1024)
        for ([int] $n = $this.Low($me, $parts); $n -lt $this.Low($me + 1, $parts); $n++) {
            [int] $r = [int][Math]::Floor([double]$n / $each)
            [int] $first = 1024 * ($n - $r * $each)
            [QwenTernary]::Spin($x, $r * $step + $first, $m.Signs, $first, $this.Small, $work, $this.Spun, 8 * ($r * $m.Inputs + $first))
        }
        $this.Gate.SignalAndWait()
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
        $this.Spin($me, $m, $x, $step)
        $this.Apply($me, $m, $x, $step, $this.WorkD)
        [int] $panels = $m.Wide -shr 5
        [int] $first = 32 * $this.Low($me, $panels)
        [int] $count = 32 * $this.Low($me + 1, $panels) - $first
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [QwenMath]::Add($this.WorkD, $r * $m.Wide + $first, $this.Flow, $r * $this.Width + $first, $count) }
    }

    [void] Feed([int] $me, [QwenLayer] $l) {
        $this.Level($me, $l.NormTwo)
        $this.Spin($me, $l.Gate, $this.Normed, $this.Width)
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
        $this.Spin($me, $l.Query, $this.Normed, $this.Width)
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

    # Linear attention: no row is kept. Each of 32 or 48 heads has a table of 128 keys by 128 values. A token fades the table, looks up
    # its own key, writes in what is missing between its value and what it found, and then reads the table with its query.
    [void] Recall([int] $me, [QwenLayer] $l, [float[]] $recalled, [float[]] $read) {
        $this.Level($me, $l.NormOne)
        $this.Spin($me, $l.Mixed, $this.Normed, $this.Width)
        $this.Apply($me, $l.Mixed, $this.Normed, $this.Width, $this.WorkB)
        $this.Apply($me, $l.Side, $this.Normed, $this.Width, $this.WorkC)
        if ($me -eq 0) {
            [QwenMath]::Times($this.Normed, $this.Width, $this.Rows, $l.Fade, $this.WorkD, 0, $l.Fade.Wide -shr 5)
            [QwenMath]::Times($this.Normed, $this.Width, $this.Rows, $l.Rate, $this.WorkF, 0, $l.Rate.Wide -shr 5)
        }
        $this.Gate.SignalAndWait()
        # Four rows of each channel, then the bend.
        [int] $across = $this.Mix
        [int] $first = 1024 * $this.Low($me, $across -shr 10)
        [int] $count = 1024 * $this.Low($me + 1, $across -shr 10) - $first
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [Array]::Copy($this.WorkB, $across * $r + $first, $l.Before, $across * ($r + 3) + $first, $count) }
        for ([int] $r = 0; $r -lt $this.Rows; $r++) { [QwenMath]::Taps($l.Before, $r, $across, $l.Taps, $first, $count, $this.WorkA); [QwenMath]::Silu($this.WorkA, $across * $r + $first, $count) }
        for ([int] $r = 0; $r -lt 3; $r++) { [Array]::Copy($l.Before, $across * ($this.Rows + $r) + $first, $l.Before, $across * $r + $first, $count) }
        $this.Gate.SignalAndWait()
        # A head of queries and keys serves two of values, or three in the 27B. Both have length 1, and the query is then over the root of 128.
        for ([int] $h = $this.Low($me, $this.Asks); $h -lt $this.Low($me + 1, $this.Asks); $h++) {
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [QwenMath]::Norm($this.WorkA, $across * $r + 128 * $h, 128, [double]1, [double]1e-6, $this.Ones, $this.WorkA, $across * $r + 128 * $h)
                [QwenMath]::Norm($this.WorkA, $across * $r + $this.Asked + 128 * $h, 128, [double]1, [double]1e-6, $this.Ones, $this.WorkA, $across * $r + $this.Asked + 128 * $h)
            }
        }
        $this.Gate.SignalAndWait()
        [double] $serves = [double]$this.Tables / $this.Asks
        [float] $even = [float]([double]1 / [Math]::Sqrt([double]128))
        for ([int] $h = $this.Low($me, $this.Tables); $h -lt $this.Low($me + 1, $this.Tables); $h++) {
            [int] $table = 16384 * $h
            for ([int] $r = 0; $r -lt $this.Rows; $r++) {
                [int] $q = $across * $r + 128 * [int][Math]::Floor([double]$h / $serves)
                [int] $k = $q + $this.Asked
                [int] $v = $across * $r + 2 * $this.Asked + 128 * $h
                [int] $y = $this.Valued * $r + 128 * $h
                [QwenMath]::Sweep($l.State, $table, $l.LastFade[$h], $l.LastKey, 128 * $h, $l.LastWrite, 128 * $h, $this.WorkA, $k, $this.WorkA, $q, $recalled, $read)
                [double] $a = [double]$this.WorkD[$l.Fade.Wide * $r + $h] + [double]$l.FadeShift[$h]
                [double] $soft = $a
                if ($a -lt [double]40) { $soft = [Math]::Log([double]1 + [Math]::Exp($a)) }
                [float] $fade = [float][Math]::Exp(-[double]$l.FadeSpeed[$h] * $soft)
                [float] $rate = [float]([double]1 / ([double]1 + [Math]::Exp(-[double]$this.WorkF[$l.Rate.Wide * $r + $h])))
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
        $this.Onto($me, $l.Join, $this.WorkE, $this.Valued)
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
        $this.Spin($me, $this.Head, $this.Normed, $this.Width)
        $this.Apply($me, $this.Head, $this.Normed, $this.Width, $this.Logits)
        $this.Gate.SignalAndWait()
    }
    # A tile on all threads: up to 32 rows that are already in Flow. This thread is one of them.
    [void] Tile([int] $many) {
        $this.Rows = $many
        $this.Fault = ''
        [System.Threading.ParameterizedThreadStart] $begin = [QwenThread]::Begin
        [System.Threading.Thread[]] $others = [System.Threading.Thread[]]::new($this.Threads - 1)
        for ([int] $n = 0; $n -lt $this.Threads; $n++) {
            [QwenThread] $one = [QwenThread]::new()
            $one.Me = $n
            $one.Model = $this
            if ($n -eq $this.Threads - 1) { [QwenThread]::Begin($one); break }
            $others[$n] = [System.Threading.Thread]::new($begin)
            $others[$n].Start($one)
        }
        foreach ($t in $others) { $t.Join() }
        if ($this.Fault.Length -gt 0) { throw [InvalidOperationException]::new($this.Fault) }
    }
    # Reads tokens. The logits after the last one are in Logits.
    [void] Read([int[]] $tokens) {
        if ($this.Past + $tokens.Length -gt $this.Room) { throw [InvalidOperationException]::new('No room for ' + $tokens.Length.ToString() + ' more tokens: open the model with a larger -Room.') }
        for ([int] $i = 0; $i -lt $tokens.Length; $i += 32) {
            [int] $many = [Math]::Min(32, $tokens.Length - $i)
            for ([int] $r = 0; $r -lt $many; $r++) { $this.Words.Row($tokens[$i + $r], $this.Flow, $r * $this.Width) }
            $this.Tile($many)
        }
    }
    # Reads a prompt and writes on from it, up to $most tokens or one of $stops: always the likeliest token, or what $pick draws.
    [int[]] Write([QwenWords] $spell, [int[]] $prompt, [int] $most, [int[]] $stops, [bool] $show, [QwenPick] $pick) {
        [System.Diagnostics.Stopwatch] $clock = [System.Diagnostics.Stopwatch]::StartNew()
        [System.Collections.Generic.List[int]] $said = [System.Collections.Generic.List[int]]::new()
        [System.IO.Stream] $screen = [Console]::OpenStandardOutput()
        $this.Read($prompt)
        $this.ReadSeconds = $clock.Elapsed.TotalSeconds
        [int[]] $one = [int[]]::new(1)
        while ($said.Count -lt $most) {
            [int] $next = 0
            if ($null -eq $pick) { $next = $this.Likeliest(0) } else { $next = $pick.Draw($this.Logits, $this.Head.Outputs) }
            if ([Array]::IndexOf($stops, $next) -ge 0) { break }
            $said.Add($next)
            # The bytes as they are: a letter that is split over two tokens comes together on the screen.
            if ($show) { [byte[]] $raw = $spell.Raw($next); $screen.Write($raw, 0, $raw.Length); $screen.Flush() }
            $one[0] = $next
            if ($said.Count -lt $most) { $this.Read($one) }
        }
        $this.WriteSeconds = $clock.Elapsed.TotalSeconds - $this.ReadSeconds
        return $said.ToArray()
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
    static [void] Begin([object] $given) {
        [QwenThread] $one = [QwenThread]$given
        try { $one.Go() } catch [Exception] {
            # The others go on without this one, and the reason comes out when all are done.
            $one.Model.Fault = $_.Exception.Message
            $one.Model.Gate.RemoveParticipant()
        }
    }
    [void] Go() {
        if ($null -ne $this.Model) { $this.Model.Run($this.Me); return }
        [System.IO.FileStream] $s = [System.IO.File]::OpenRead($this.Path)
        if ($this.Matrix.Ternary) {
            # From three to the byte into panels of two bits, 1,024 outputs at a time. A thread takes every so manyth lot.
            [int[]] $table = [QwenPack]::Table()
            [int] $wide = 28 * ($this.Matrix.Inputs -shr 7)
            [byte[]] $some = [byte[]]::new(1024 * $wide)
            for ([int] $o = 1024 * $this.Me; $o -lt $this.Matrix.Outputs; $o += 1024 * $this.Of) {
                [int] $n = [Math]::Min(1024, $this.Matrix.Outputs - $o)
                [QwenPack]::Read($s, $this.Start + [long]$o * $wide, $some, $n * $wide)
                [QwenPack]::Unpack($some, $o, $n, $this.Matrix, $table)
            }
            $s.Dispose()
            return
        }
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

# Ternary weights as a file holds them: Prism's own PTQ1_0 packing, 28 bytes for every 128 inputs of an output. Five weights go into a
# byte as the digits 0, 1 and 2, for -1, 0 and 1, of a fraction of 256, the first one largest: 80 weights in 16 bytes, of which byte j
# has weights j, j + 16, j + 32, j + 48 and j + 64; then 40 in 8 bytes, 8 apart; then 8 in 2 bytes, 2 apart and four to a byte. The
# last two bytes are the step size as a 16-bit float.
#
# Pack makes such a block from the released MLX file: a row after another, two bits a weight for 0, 1 and 2, and for every 128 of them
# a scale and a bias, where the weight is code times scale plus bias. The bias is always minus the scale, so it need not be kept.
# That, and that no code is 3, is checked for every number: a file where it fails is refused.
class QwenPack {
    [string] $Released
    [string] $Made
    [long] $FromCodes
    [long] $FromScales
    [long] $FromBiases
    [long] $ToBlocks
    [int] $Outputs
    [int] $Inputs                # 0: not a matrix but $Bytes bytes as they are, from $FromCodes to $ToBlocks
    [long] $Bytes
    [int] $Me
    [int] $Of
    [bool] $Check                # rebuild the released bytes from the new file alone, and count those that differ
    [long] $Wrong

    static [void] Read([System.IO.FileStream] $s, [long] $at, [byte[]] $to, [int] $count) {
        $s.Position = $at
        [int] $have = 0
        while ($have -lt $count) { [int] $n = $s.Read($to, $have, $count - $have); if ($n -le 0) { throw [System.IO.EndOfStreamException]::new($s.Name) }; $have += $n }
    }

    [void] Go() {
        [System.IO.FileStream] $a = [System.IO.File]::OpenRead($this.Released)
        [System.IO.FileStream] $b = [System.IO.FileStream]::new($this.Made, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
        try {
            if ($this.Inputs -eq 0) { $this.Same($a, $b) } else {
                # 1,024 outputs at a time. Each thread takes every so manyth lot.
                for ([int] $o = 1024 * $this.Me; $o -lt $this.Outputs; $o += 1024 * $this.Of) { $this.Lot($a, $b, $o, [Math]::Min(1024, $this.Outputs - $o)) }
            }
        } finally { $a.Dispose(); $b.Dispose() }
    }

    hidden [void] Same([System.IO.FileStream] $a, [System.IO.FileStream] $b) {
        if ($this.Me -ne 0) { return }
        [byte[]] $x = [byte[]]::new([int]$this.Bytes)
        [QwenPack]::Read($a, $this.FromCodes, $x, $x.Length)
        if (-not $this.Check) { $b.Position = $this.ToBlocks; $b.Write($x, 0, $x.Length); return }
        [byte[]] $y = [byte[]]::new($x.Length)
        [QwenPack]::Read($b, $this.ToBlocks, $y, $y.Length)
        for ([int] $i = 0; $i -lt $x.Length; $i++) { if ($x[$i] -ne $y[$i]) { $this.Wrong++ } }
    }

    hidden [void] Lot([System.IO.FileStream] $a, [System.IO.FileStream] $b, [int] $o, [int] $rows) {
        [int] $groups = $this.Inputs -shr 7
        [int] $many = $rows * $groups
        [long] $before = [long]$o * $groups
        [byte[]] $raw = [byte[]]::new(32 * $many)
        [byte[]] $scales = [byte[]]::new(2 * $many)
        [byte[]] $biases = [byte[]]::new(2 * $many)
        [byte[]] $blocks = [byte[]]::new(28 * $many)
        [int[]] $x = [int[]]::new(8 * $many)
        [QwenPack]::Read($a, $this.FromCodes + 32 * $before, $raw, $raw.Length)
        [QwenPack]::Read($a, $this.FromScales + 2 * $before, $scales, $scales.Length)
        [QwenPack]::Read($a, $this.FromBiases + 2 * $before, $biases, $biases.Length)
        [Buffer]::BlockCopy($raw, 0, $x, 0, $raw.Length)
        if ($this.Check) { [QwenPack]::Read($b, $this.ToBlocks + 28 * $before, $blocks, $blocks.Length) }
        [int[]] $y = [int[]]::new(8)
        for ([int] $g = 0; $g -lt $many; $g++) {
            [int] $at = 28 * $g
            if ($this.Check) {
                [QwenPack]::Digits($blocks, $at, $y)
                for ([int] $w = 0; $w -lt 8; $w++) { if ($y[$w] -ne $x[8 * $g + $w]) { $this.Wrong++ } }
                if ($blocks[$at + 26] -ne $scales[2 * $g] -or $blocks[$at + 27] -ne $scales[2 * $g + 1]) { $this.Wrong++ }
                if ($blocks[$at + 26] -ne $biases[2 * $g] -or ([int]$blocks[$at + 27] -bxor 128) -ne [int]$biases[2 * $g + 1]) { $this.Wrong++ }
                continue
            }
            for ([int] $w = 0; $w -lt 8; $w++) { if (($x[8 * $g + $w] -band ($x[8 * $g + $w] -shr 1) -band 0x55555555) -ne 0) { throw [System.IO.InvalidDataException]::new('A code of 3 in output ' + ($o + $g / $groups).ToString()) } }
            # No sign, a number, and the bias has the same bits but for its sign.
            [int] $h = [int]$scales[2 * $g + 1]
            if ($h -ge 124 -or $scales[2 * $g] -ne $biases[2 * $g] -or [int]$biases[2 * $g + 1] -ne $h + 128) { throw [System.IO.InvalidDataException]::new('A scale and bias that are no step in output ' + ($o + $g / $groups).ToString()) }
            for ([int] $j = 0; $j -lt 26; $j++) {
                [int] $first = $j
                [int] $apart = 16
                [int] $count = 5
                if ($j -ge 24) { $first = 96 + $j; $apart = 2; $count = 4 } elseif ($j -ge 16) { $first = 64 + $j; $apart = 8 }
                [int] $v = 0
                for ([int] $t = 0; $t -lt $count; $t++) { [int] $i = $first + $apart * $t; $v = 3 * $v + (($x[8 * $g + ($i -shr 4)] -shr (2 * ($i -band 15))) -band 3) }
                if ($count -eq 4) { $v *= 3 }
                $blocks[$at + $j] = [byte][Math]::Floor([double](256 * $v + 242) / 243)
            }
            $blocks[$at + 26] = $scales[2 * $g]
            $blocks[$at + 27] = $scales[2 * $g + 1]
        }
        if (-not $this.Check) { $b.Position = $this.ToBlocks + 28 * $before; $b.Write($blocks, 0, $blocks.Length) }
    }

    # A block back into the released file's eight words, digit by digit.
    static [void] Digits([byte[]] $blocks, [int] $at, [int[]] $y) {
        [Array]::Clear($y, 0, 8)
        for ([int] $j = 0; $j -lt 26; $j++) {
            [int] $first = $j
            [int] $apart = 16
            [int] $count = 5
            if ($j -ge 24) { $first = 96 + $j; $apart = 2; $count = 4 } elseif ($j -ge 16) { $first = 64 + $j; $apart = 8 }
            [int] $rest = [int]$blocks[$at + $j]
            for ([int] $t = 0; $t -lt $count; $t++) {
                [int] $i = $first + $apart * $t
                $rest = 3 * $rest
                $y[$i -shr 4] = $y[$i -shr 4] -bor (($rest -shr 8) -shl (2 * ($i -band 15)))
                $rest = $rest -band 255
            }
        }
    }

    # For each byte its five digits as the layers' codes: 11, 00 and 01 for 0, 1 and 2.
    static [int[]] Table() {
        [int[]] $table = [int[]]::new(1280)
        for ([int] $b = 0; $b -lt 256; $b++) {
            [int] $rest = $b
            for ([int] $t = 0; $t -lt 5; $t++) { $rest = 3 * $rest; $table[5 * $b + $t] = (($rest -shr 8) - 1) -band 3; $rest = $rest -band 255 }
        }
        return $table
    }
    # $many rows of blocks into a matrix's panels, from output $first on.
    static [void] Unpack([byte[]] $blocks, [int] $first, [int] $many, [QwenMatrix] $m, [int[]] $table) {
        [int] $groups = $m.Inputs -shr 7
        for ([int] $r = 0; $r -lt $many; $r++) {
            [int] $o = $first + $r
            [int] $lane = $o -band 31
            for ([int] $g = 0; $g -lt $groups; $g++) {
                [int] $at = 28 * ($r * $groups + $g)
                [int] $to = ($o -band -32) * 8 * $groups + 256 * $g + $lane
                [int] $a = 0
                [int] $b = 0
                [int] $c = 0
                [int] $d = 0
                [int] $e = 0
                for ([int] $j = 0; $j -lt 16; $j++) {
                    [int] $n = 5 * [int]$blocks[$at + $j]
                    [int] $s = 2 * [QwenTernary]::Place($j)
                    $a = $a -bor ($table[$n] -shl $s)
                    $b = $b -bor ($table[$n + 1] -shl $s)
                    $c = $c -bor ($table[$n + 2] -shl $s)
                    $d = $d -bor ($table[$n + 3] -shl $s)
                    $e = $e -bor ($table[$n + 4] -shl $s)
                }
                $m.Codes[$to] = $a
                $m.Codes[$to + 32] = $b
                $m.Codes[$to + 64] = $c
                $m.Codes[$to + 96] = $d
                $m.Codes[$to + 128] = $e
                $a = 0
                $b = 0
                $c = 0
                for ([int] $j = 0; $j -lt 8; $j++) {
                    [int] $n = 5 * [int]$blocks[$at + 16 + $j]
                    [int] $s = 2 * [QwenTernary]::Place($j)
                    [int] $u = 2 * [QwenTernary]::Place($j + 8)
                    $a = $a -bor ($table[$n] -shl $s) -bor ($table[$n + 1] -shl $u)
                    $b = $b -bor ($table[$n + 2] -shl $s) -bor ($table[$n + 3] -shl $u)
                    $c = $c -bor ($table[$n + 4] -shl $s)
                }
                for ([int] $j = 0; $j -lt 2; $j++) {
                    [int] $n = 5 * [int]$blocks[$at + 24 + $j]
                    for ([int] $t = 0; $t -lt 4; $t++) { $c = $c -bor ($table[$n + $t] -shl (2 * [QwenTernary]::Place(8 + $j + 2 * $t))) }
                }
                $m.Codes[$to + 160] = $a
                $m.Codes[$to + 192] = $b
                $m.Codes[$to + 224] = $c
                $m.Steps[($o -band -32) * $groups + 32 * $g + $lane] = [BitConverter]::ToUInt16($blocks, $at + 26)
            }
        }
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

    [string] Text([int[]] $tokens) {
        [System.IO.MemoryStream] $all = [System.IO.MemoryStream]::new()
        foreach ($t in $tokens) { [byte[]] $b = $this.Raw($t); $all.Write($b, 0, $b.Length) }
        return [System.Text.Encoding]::UTF8.GetString($all.ToArray())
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
