#requires -Version 7.7
# The arithmetic that Chatterbox's stages share, in 32-bit floating point on a PC's processor. Compiled by PSC.
#
# Every tensor is rows (positions or frames) by channels. A convolution over time is then one more matrix: the frames that it
# reaches lie side by side, or its taps a whole number of rows apart. A matrix is in panels of 32 outputs, and a kernel takes six
# rows by two panels at a time, so that all numbers it adds to stay in registers.

# A matrix with its offsets, in panels of 32 outputs: for each panel, each input's 32 weights together.
class ChatterboxMatrix {
    [int] $Inputs
    [int] $Outputs
    [int] $Wide          # Outputs up to the next 32: the room that a row of results takes
    [float[]] $Panels
    [float[]] $Bias

    static [ChatterboxMatrix] Room([int] $made, [int] $from) {
        [ChatterboxMatrix] $m = [ChatterboxMatrix]::new()
        $m.Outputs = $made
        $m.Inputs = $from
        $m.Wide = ($made + 31) -band -32
        $m.Panels = [float[]]::new($m.Wide * $from)
        $m.Bias = [float[]]::new($m.Wide)
        return $m
    }

    # From outputs by inputs by taps, or, Turned, from inputs by outputs. The taps' inputs follow each other, first tap first.
    static [ChatterboxMatrix] Create([float[]] $weight, [float[]] $offsets, [int] $made, [int] $count, [bool] $turned) {
        [ChatterboxMatrix] $m = [ChatterboxMatrix]::Room($made, [int]($weight.Length / $made))
        if ($offsets.Length -gt 0) { [Array]::Copy($offsets, 0, $m.Bias, 0, $made) }
        if ($turned) { $m.Turn($weight, 0, 0, $m.Inputs) } else { $m.Fill($weight, 0, 0, $made, $count) }
        return $m
    }

    # Rows of outputs, each its inputs channel by channel and tap by tap.
    [void] Fill([float[]] $weight, [int] $at, [int] $first, [int] $rows, [int] $count) {
        [int] $channels = [int]($this.Inputs / $count)
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [int] $o = $first + $r
            [int] $to = ($o -shr 5) * 32 * $this.Inputs + ($o -band 31)
            [int] $from = $at + $r * $this.Inputs
            for ([int] $k = 0; $k -lt $count; $k++) {
                for ([int] $c = 0; $c -lt $channels; $c++) { $this.Panels[$to + 32 * ($k * $channels + $c)] = $weight[$from + $c * $count + $k] }
            }
        }
    }
    # Rows of inputs, each its outputs.
    [void] Turn([float[]] $weight, [int] $at, [int] $first, [int] $rows) {
        for ([int] $r = 0; $r -lt $rows; $r++) {
            for ([int] $o = 0; $o -lt $this.Outputs; $o += 32) { [Array]::Copy($weight, $at + $r * $this.Outputs + $o, $this.Panels, $o * $this.Inputs + 32 * ($first + $r), [Math]::Min(32, $this.Outputs - $o)) }
        }
    }
}

# A matrix again, in whole numbers of 8 bits, in pairs of panels and pairs of inputs: for drafts, which the matrix itself then checks.
class ChatterboxDraft {
    [int] $Inputs
    [int] $Wide          # up to the next 64
    [sbyte[]] $Panels    # for each 64 outputs and two inputs: each output's two weights together
    [float[]] $Steps     # one for each output: its largest weight over 127
    [float[]] $Bias

    static [ChatterboxDraft] Create([ChatterboxMatrix] $m) {
        [ChatterboxDraft] $d = [ChatterboxDraft]::new()
        $d.Inputs = $m.Inputs
        $d.Wide = ($m.Wide + 63) -band -64
        $d.Bias = [float[]]::new($d.Wide)
        [Array]::Copy($m.Bias, 0, $d.Bias, 0, $m.Wide)
        $d.Panels = [sbyte[]]::new($d.Wide * $m.Inputs)
        $d.Steps = [float[]]::new($d.Wide)
        for ([int] $o = 0; $o -lt $m.Wide; $o++) {
            [int] $from = ($o -shr 5) * 32 * $m.Inputs + ($o -band 31)
            [int] $to = ($o -shr 6) * 64 * $m.Inputs + 2 * ($o -band 63)
            [float] $top = 0
            for ([int] $i = 0; $i -lt $m.Inputs; $i++) { $top = [MathF]::Max($top, [MathF]::Abs($m.Panels[$from + 32 * $i])) }
            if ($top -eq [float]0) { continue }
            $d.Steps[$o] = [float]([double]$top / [double]127)
            [double] $by = [double]127 / [double]$top
            for ([int] $i = 0; $i -lt $m.Inputs; $i++) { $d.Panels[$to + 128 * ($i -shr 1) + ($i -band 1)] = [sbyte][int][Math]::Round([double]$m.Panels[$from + 32 * $i] * $by) }
        }
        return $d
    }

    # A row in whole numbers up to 2,047, two to an int, as the kernels take it; gives the step. Sums of 4,096 products stay below 2^31.
    # The count is a whole number of 16.
    static [float] Halve([float[]] $x, [int] $count, [int[]] $y) {
        [System.Runtime.Intrinsics.Vector256[float]] $tops = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        for ([int] $i = 0; $i -lt $count; $i += 8) { $tops = [System.Runtime.Intrinsics.Vector256]::Max($tops, [System.Runtime.Intrinsics.Vector256]::Abs([System.Runtime.Intrinsics.Vector256]::Create($x, $i))) }
        [float] $top = 0
        for ([int] $i = 0; $i -lt 8; $i++) { $top = [MathF]::Max($top, [System.Runtime.Intrinsics.Vector256]::GetElement($tops, $i)) }
        if ($top -eq [float]0) { [Array]::Clear($y, 0, $count -shr 1); return [float]0 }
        [float] $by = [float]([float]2047 / $top)
        [System.Runtime.Intrinsics.Vector256[float]] $all = [System.Runtime.Intrinsics.Vector256]::Create($by)
        for ([int] $i = 0; $i -lt $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector256[int]] $one = [System.Runtime.Intrinsics.Vector256]::ConvertToInt32([System.Runtime.Intrinsics.Vector256]::Round([System.Runtime.Intrinsics.Vector256]::Multiply([System.Runtime.Intrinsics.Vector256]::Create($x, $i), $all)))
            [System.Runtime.Intrinsics.Vector256[int]] $two = [System.Runtime.Intrinsics.Vector256]::ConvertToInt32([System.Runtime.Intrinsics.Vector256]::Round([System.Runtime.Intrinsics.Vector256]::Multiply([System.Runtime.Intrinsics.Vector256]::Create($x, $i + 8), $all)))
            [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::AsInt32([System.Runtime.Intrinsics.Vector256]::Narrow($one, $two)), $y, $i -shr 1)
        }
        return [float]([float]1 / $by)
    }
}

# Where threads wait for each other between steps. Steps are short, so a thread looks again and again before it lets another have the processor.
class ChatterboxGate {
    [int[]] $Steps                   # how many steps each thread has done, far enough apart that none disturbs another

    static [ChatterboxGate] Create([int] $threads) { [ChatterboxGate] $g = [ChatterboxGate]::new(); $g.Steps = [int[]]::new(32 * $threads); return $g }
    [void] Wait([int] $me) {
        [int[]] $s = $this.Steps
        [int] $mine = $s[32 * $me] + 1
        [System.Threading.Interlocked]::MemoryBarrier()
        $s[32 * $me] = $mine
        [System.Threading.Interlocked]::MemoryBarrier()
        for ([int] $t = 0; $t -lt $s.Length; $t += 32) {
            [int] $turns = 0
            while ($s[$t] -lt $mine) {
                $turns++
                if ($turns -lt 4000) { [System.Threading.Thread]::SpinWait(8) } elseif ($turns -lt 8000) { $null = [System.Threading.Thread]::Yield() } else { [System.Threading.Thread]::Sleep(1) }
            }
        }
        [System.Threading.Interlocked]::MemoryBarrier()
    }
    # A thread that failed never holds the others up.
    [void] Leave([int] $me) { $this.Steps[32 * $me] = 2000000000 }
}

# Work for many threads at the start: reading tensors of a safetensors file in 32-bit floating point, straight into their matrices.
class ChatterboxLoad {
    [string] $Path
    [long[]] $Place                  # where each tensor starts in the file
    [int[]] $Count                   # its numbers
    [ChatterboxMatrix[]] $To         # the matrix that it is for
    [int[]] $Taps
    [bool[]] $Turned
    [long[]] $Gains                  # where the size of each row is kept, if apart from its direction; 0 if not
    [ChatterboxDraft[]] $Drafts
    [bool[]] $Draft

    static [float[]] Read([System.IO.FileStream] $file, [long] $at, [int] $numbers) {
        [float[]] $y = [float[]]::new($numbers)
        [byte[]] $b = [byte[]]::new([Math]::Min(4 * $numbers, 1048576))
        $file.Position = $at
        [int] $done = 0
        while ($done -lt $numbers) {
            [int] $some = [Math]::Min(262144, $numbers - $done)
            $file.ReadExactly($b, 0, 4 * $some)
            [Buffer]::BlockCopy($b, 0, $y, 4 * $done, 4 * $some)
            $done += $some
        }
        return $y
    }
    # Each row as long as its gain says.
    static [void] Size([float[]] $x, [int] $rows, [float[]] $gain, [int] $first) {
        [int] $wide = [int]($x.Length / $rows)
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [double] $sum = 0
            for ([int] $i = $r * $wide; $i -lt ($r + 1) * $wide; $i++) { $sum += [double]$x[$i] * [double]$x[$i] }
            [double] $by = [double]$gain[$first + $r] / [Math]::Sqrt($sum)
            for ([int] $i = $r * $wide; $i -lt ($r + 1) * $wide; $i++) { $x[$i] = [float]([double]$x[$i] * $by) }
        }
    }

    [void] Go([int] $n) {
        [ChatterboxMatrix] $m = $this.To[$n]
        [System.IO.FileStream] $file = [System.IO.FileStream]::new($this.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read, 1)
        try {
            [int] $wide = $m.Inputs
            if ($this.Turned[$n]) { $wide = $m.Outputs }
            [int] $rows = [int]($this.Count[$n] / $wide)
            [int] $step = [Math]::Max(1, [int][Math]::Floor([double]262144 / [double]$wide))
            for ([int] $r = 0; $r -lt $rows; $r += $step) {
                [int] $some = [Math]::Min($step, $rows - $r)
                [float[]] $x = [ChatterboxLoad]::Read($file, $this.Place[$n] + [long]4 * [long]$r * [long]$wide, $some * $wide)
                if ($this.Gains[$n] -gt 0) { [ChatterboxLoad]::Size($x, $some, [ChatterboxLoad]::Read($file, $this.Gains[$n] + [long](4 * $r), $some), 0) }
                if ($this.Turned[$n]) { $m.Turn($x, 0, $r, $some) } else { $m.Fill($x, 0, $r, $some, $this.Taps[$n]) }
            }
        } finally { $file.Dispose() }
        if ($this.Draft[$n]) { $this.Drafts[$n] = [ChatterboxDraft]::Create($m) }
    }
}

class ChatterboxMath {
    # Six rows, or one, by a pair of panels, or by one. A convolution's taps lie $columns numbers apart, and $jump more.
    static [void] Six([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $size, [int] $taps, [int] $columns, [int] $jump, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a00 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a01 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a02 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a03 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a10 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a11 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a12 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a13 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a20 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a21 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a22 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a23 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a30 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a31 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a32 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a33 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a40 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a41 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a42 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a43 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a50 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a51 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a52 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a53 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [int] $i0 = $at
        [int] $i1 = $at + 1 * $step
        [int] $i2 = $at + 2 * $step
        [int] $i3 = $at + 3 * $step
        [int] $i4 = $at + 4 * $step
        [int] $i5 = $at + 5 * $step
        [int] $j0 = $from
        [int] $j1 = $from + $size
        for ([int] $k = 0; $k -lt $taps; $k++) {
            for ([int] $i = 0; $i -lt $columns; $i++) {
                [System.Runtime.Intrinsics.Vector512[float]] $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0)
                [System.Runtime.Intrinsics.Vector512[float]] $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0 + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $w2 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j1)
                [System.Runtime.Intrinsics.Vector512[float]] $w3 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j1 + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $u0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i0])
                $a00 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w0, $a00)
                $a01 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w1, $a01)
                $a02 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w2, $a02)
                $a03 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w3, $a03)
                [System.Runtime.Intrinsics.Vector512[float]] $u1 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i1])
                $a10 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u1, $w0, $a10)
                $a11 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u1, $w1, $a11)
                $a12 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u1, $w2, $a12)
                $a13 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u1, $w3, $a13)
                [System.Runtime.Intrinsics.Vector512[float]] $u2 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i2])
                $a20 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u2, $w0, $a20)
                $a21 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u2, $w1, $a21)
                $a22 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u2, $w2, $a22)
                $a23 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u2, $w3, $a23)
                [System.Runtime.Intrinsics.Vector512[float]] $u3 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i3])
                $a30 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u3, $w0, $a30)
                $a31 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u3, $w1, $a31)
                $a32 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u3, $w2, $a32)
                $a33 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u3, $w3, $a33)
                [System.Runtime.Intrinsics.Vector512[float]] $u4 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i4])
                $a40 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u4, $w0, $a40)
                $a41 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u4, $w1, $a41)
                $a42 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u4, $w2, $a42)
                $a43 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u4, $w3, $a43)
                [System.Runtime.Intrinsics.Vector512[float]] $u5 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i5])
                $a50 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u5, $w0, $a50)
                $a51 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u5, $w1, $a51)
                $a52 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u5, $w2, $a52)
                $a53 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u5, $w3, $a53)
                $i0++; $i1++; $i2++; $i3++; $i4++; $i5++
                $j0 += 32; $j1 += 32
            }
            $i0 += $jump; $i1 += $jump; $i2 += $jump; $i3 += $jump; $i4 += $jump; $i5 += $jump
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a00, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a01, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a02, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a03, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a10, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 1 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a11, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 1 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a12, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 1 * $wide + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a13, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 1 * $wide + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a20, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 2 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a21, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 2 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a22, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 2 * $wide + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a23, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 2 * $wide + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a30, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 3 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a31, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 3 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a32, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 3 * $wide + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a33, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 3 * $wide + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a40, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 4 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a41, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 4 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a42, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 4 * $wide + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a43, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 4 * $wide + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a50, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 5 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a51, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 5 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a52, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 5 * $wide + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a53, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 5 * $wide + 48)
    }
    static [void] One([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $size, [int] $taps, [int] $columns, [int] $jump, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a00 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a01 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a02 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a03 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [int] $i0 = $at
        [int] $j0 = $from
        [int] $j1 = $from + $size
        for ([int] $k = 0; $k -lt $taps; $k++) {
            for ([int] $i = 0; $i -lt $columns; $i++) {
                [System.Runtime.Intrinsics.Vector512[float]] $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0)
                [System.Runtime.Intrinsics.Vector512[float]] $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0 + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $w2 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j1)
                [System.Runtime.Intrinsics.Vector512[float]] $w3 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j1 + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $u0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i0])
                $a00 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w0, $a00)
                $a01 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w1, $a01)
                $a02 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w2, $a02)
                $a03 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w3, $a03)
                $i0++
                $j0 += 32; $j1 += 32
            }
            $i0 += $jump
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a00, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a01, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a02, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a03, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 48)
    }
    static [void] SixHalf([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $size, [int] $taps, [int] $columns, [int] $jump, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a00 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a01 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a10 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a11 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a20 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a21 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a30 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a31 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a40 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a41 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a50 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a51 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [int] $i0 = $at
        [int] $i1 = $at + 1 * $step
        [int] $i2 = $at + 2 * $step
        [int] $i3 = $at + 3 * $step
        [int] $i4 = $at + 4 * $step
        [int] $i5 = $at + 5 * $step
        [int] $j0 = $from
        for ([int] $k = 0; $k -lt $taps; $k++) {
            for ([int] $i = 0; $i -lt $columns; $i++) {
                [System.Runtime.Intrinsics.Vector512[float]] $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0)
                [System.Runtime.Intrinsics.Vector512[float]] $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0 + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $u0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i0])
                $a00 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w0, $a00)
                $a01 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w1, $a01)
                [System.Runtime.Intrinsics.Vector512[float]] $u1 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i1])
                $a10 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u1, $w0, $a10)
                $a11 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u1, $w1, $a11)
                [System.Runtime.Intrinsics.Vector512[float]] $u2 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i2])
                $a20 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u2, $w0, $a20)
                $a21 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u2, $w1, $a21)
                [System.Runtime.Intrinsics.Vector512[float]] $u3 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i3])
                $a30 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u3, $w0, $a30)
                $a31 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u3, $w1, $a31)
                [System.Runtime.Intrinsics.Vector512[float]] $u4 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i4])
                $a40 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u4, $w0, $a40)
                $a41 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u4, $w1, $a41)
                [System.Runtime.Intrinsics.Vector512[float]] $u5 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i5])
                $a50 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u5, $w0, $a50)
                $a51 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u5, $w1, $a51)
                $i0++; $i1++; $i2++; $i3++; $i4++; $i5++
                $j0 += 32
            }
            $i0 += $jump; $i1 += $jump; $i2 += $jump; $i3 += $jump; $i4 += $jump; $i5 += $jump
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a00, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a01, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a10, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 1 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a11, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 1 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a20, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 2 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a21, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 2 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a30, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 3 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a31, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 3 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a40, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 4 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a41, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 4 * $wide + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a50, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to + 5 * $wide)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a51, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 5 * $wide + 16)
    }
    static [void] OneHalf([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $size, [int] $taps, [int] $columns, [int] $jump, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector512[float]] $a00 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $a01 = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [int] $i0 = $at
        [int] $j0 = $from
        for ([int] $k = 0; $k -lt $taps; $k++) {
            for ([int] $i = 0; $i -lt $columns; $i++) {
                [System.Runtime.Intrinsics.Vector512[float]] $w0 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0)
                [System.Runtime.Intrinsics.Vector512[float]] $w1 = [System.Runtime.Intrinsics.Vector512]::Create($w, $j0 + 16)
                [System.Runtime.Intrinsics.Vector512[float]] $u0 = [System.Runtime.Intrinsics.Vector512]::Create($x[$i0])
                $a00 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w0, $a00)
                $a01 = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($u0, $w1, $a01)
                $i0++
                $j0 += 32
            }
            $i0 += $jump
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a00, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add($a01, [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
    }
    # For processors without 512-bit registers: six rows, or one, by half a panel, or a whole one.
    static [void] SixNear([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $size, [int] $taps, [int] $columns, [int] $jump, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector256[float]] $a00 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a01 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a10 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a11 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a20 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a21 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a30 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a31 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a40 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a41 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a50 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a51 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [int] $i0 = $at
        [int] $i1 = $at + 1 * $step
        [int] $i2 = $at + 2 * $step
        [int] $i3 = $at + 3 * $step
        [int] $i4 = $at + 4 * $step
        [int] $i5 = $at + 5 * $step
        [int] $j0 = $from
        for ([int] $k = 0; $k -lt $taps; $k++) {
            for ([int] $i = 0; $i -lt $columns; $i++) {
                [System.Runtime.Intrinsics.Vector256[float]] $w0 = [System.Runtime.Intrinsics.Vector256]::Create($w, $j0)
                [System.Runtime.Intrinsics.Vector256[float]] $w1 = [System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 8)
                [System.Runtime.Intrinsics.Vector256[float]] $u0 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i0])
                $a00 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u0, $w0, $a00)
                $a01 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u0, $w1, $a01)
                [System.Runtime.Intrinsics.Vector256[float]] $u1 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i1])
                $a10 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u1, $w0, $a10)
                $a11 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u1, $w1, $a11)
                [System.Runtime.Intrinsics.Vector256[float]] $u2 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i2])
                $a20 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u2, $w0, $a20)
                $a21 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u2, $w1, $a21)
                [System.Runtime.Intrinsics.Vector256[float]] $u3 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i3])
                $a30 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u3, $w0, $a30)
                $a31 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u3, $w1, $a31)
                [System.Runtime.Intrinsics.Vector256[float]] $u4 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i4])
                $a40 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u4, $w0, $a40)
                $a41 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u4, $w1, $a41)
                [System.Runtime.Intrinsics.Vector256[float]] $u5 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i5])
                $a50 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u5, $w0, $a50)
                $a51 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u5, $w1, $a51)
                $i0++; $i1++; $i2++; $i3++; $i4++; $i5++
                $j0 += 32
            }
            $i0 += $jump; $i1 += $jump; $i2 += $jump; $i3 += $jump; $i4 += $jump; $i5 += $jump
        }
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a00, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a01, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a10, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to + 1 * $wide)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a11, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 1 * $wide + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a20, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to + 2 * $wide)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a21, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 2 * $wide + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a30, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to + 3 * $wide)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a31, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 3 * $wide + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a40, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to + 4 * $wide)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a41, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 4 * $wide + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a50, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to + 5 * $wide)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a51, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 5 * $wide + 8)
    }
    static [void] OneNear([float[]] $x, [int] $at, [int] $step, [float[]] $w, [int] $from, [int] $size, [int] $taps, [int] $columns, [int] $jump, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to, [int] $wide) {
        [System.Runtime.Intrinsics.Vector256[float]] $a00 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a01 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a02 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [System.Runtime.Intrinsics.Vector256[float]] $a03 = [System.Runtime.Intrinsics.Vector256[float]]::Zero
        [int] $i0 = $at
        [int] $j0 = $from
        for ([int] $k = 0; $k -lt $taps; $k++) {
            for ([int] $i = 0; $i -lt $columns; $i++) {
                [System.Runtime.Intrinsics.Vector256[float]] $w0 = [System.Runtime.Intrinsics.Vector256]::Create($w, $j0)
                [System.Runtime.Intrinsics.Vector256[float]] $w1 = [System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 8)
                [System.Runtime.Intrinsics.Vector256[float]] $w2 = [System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 16)
                [System.Runtime.Intrinsics.Vector256[float]] $w3 = [System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 24)
                [System.Runtime.Intrinsics.Vector256[float]] $u0 = [System.Runtime.Intrinsics.Vector256]::Create($x[$i0])
                $a00 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u0, $w0, $a00)
                $a01 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u0, $w1, $a01)
                $a02 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u0, $w2, $a02)
                $a03 = [System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd($u0, $w3, $a03)
                $i0++
                $j0 += 32
            }
            $i0 += $jump
        }
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a00, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a01, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a02, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::Add($a03, [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 24)), $y, $to + 24)
    }
    # A row of whole numbers by a pair of 8-bit panels, two inputs at a time; the steps go on at the end. Near takes half the outputs.
    static [void] Eight([int[]] $x, [sbyte[]] $w, [int] $from, [int] $pairs, [float] $step, [float[]] $steps, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[int]] $a0 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a1 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a2 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a3 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [int] $j = $from
        for ([int] $i = 0; $i -lt $pairs; $i++) {
            [System.Runtime.Intrinsics.Vector512[int16]] $u = [System.Runtime.Intrinsics.Vector512]::AsInt16([System.Runtime.Intrinsics.Vector512]::Create($x[$i]))
            $a0 = [System.Runtime.Intrinsics.Vector512]::Add($a0, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j))))
            $a1 = [System.Runtime.Intrinsics.Vector512]::Add($a1, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j + 32))))
            $a2 = [System.Runtime.Intrinsics.Vector512]::Add($a2, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j + 64))))
            $a3 = [System.Runtime.Intrinsics.Vector512]::Add($a3, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j + 96))))
            $j += 128
        }
        [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create($step)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a0), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a1), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 16), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a2), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 32), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a3), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 48), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 48)
    }
    # Four pairs at once, $size apart: memory gives more when several places of it are read side by side.
    static [void] EightFour([int[]] $x, [sbyte[]] $w, [int] $from, [int] $size, [int] $pairs, [float] $step, [float[]] $steps, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[int]] $a0 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a1 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a2 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a3 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a4 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a5 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a6 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a7 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a8 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a9 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a10 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a11 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a12 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a13 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a14 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [System.Runtime.Intrinsics.Vector512[int]] $a15 = [System.Runtime.Intrinsics.Vector512[int]]::Zero
        [int] $j0 = $from
        [int] $j1 = $from + 1 * $size
        [int] $j2 = $from + 2 * $size
        [int] $j3 = $from + 3 * $size
        for ([int] $i = 0; $i -lt $pairs; $i++) {
            [System.Runtime.Intrinsics.Vector512[int16]] $u = [System.Runtime.Intrinsics.Vector512]::AsInt16([System.Runtime.Intrinsics.Vector512]::Create($x[$i]))
            $a0 = [System.Runtime.Intrinsics.Vector512]::Add($a0, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j0))))
            $a1 = [System.Runtime.Intrinsics.Vector512]::Add($a1, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 32))))
            $a2 = [System.Runtime.Intrinsics.Vector512]::Add($a2, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 64))))
            $a3 = [System.Runtime.Intrinsics.Vector512]::Add($a3, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j0 + 96))))
            $a4 = [System.Runtime.Intrinsics.Vector512]::Add($a4, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j1))))
            $a5 = [System.Runtime.Intrinsics.Vector512]::Add($a5, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j1 + 32))))
            $a6 = [System.Runtime.Intrinsics.Vector512]::Add($a6, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j1 + 64))))
            $a7 = [System.Runtime.Intrinsics.Vector512]::Add($a7, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j1 + 96))))
            $a8 = [System.Runtime.Intrinsics.Vector512]::Add($a8, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j2))))
            $a9 = [System.Runtime.Intrinsics.Vector512]::Add($a9, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j2 + 32))))
            $a10 = [System.Runtime.Intrinsics.Vector512]::Add($a10, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j2 + 64))))
            $a11 = [System.Runtime.Intrinsics.Vector512]::Add($a11, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j2 + 96))))
            $a12 = [System.Runtime.Intrinsics.Vector512]::Add($a12, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j3))))
            $a13 = [System.Runtime.Intrinsics.Vector512]::Add($a13, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j3 + 32))))
            $a14 = [System.Runtime.Intrinsics.Vector512]::Add($a14, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j3 + 64))))
            $a15 = [System.Runtime.Intrinsics.Vector512]::Add($a15, [System.Runtime.Intrinsics.X86.Avx512BW]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx512BW]::ConvertToVector512Int16([System.Runtime.Intrinsics.Vector256]::Create($w, $j3 + 96))))
            $j0 += 128; $j1 += 128; $j2 += 128; $j3 += 128
        }
        [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create($step)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a0), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a1), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 16), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a2), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 32), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 32)), $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a3), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 48), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 48)), $y, $to + 48)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a4), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 64), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 64)), $y, $to + 64)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a5), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 80), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 80)), $y, $to + 80)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a6), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 96), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 96)), $y, $to + 96)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a7), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 112), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 112)), $y, $to + 112)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a8), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 128), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 128)), $y, $to + 128)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a9), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 144), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 144)), $y, $to + 144)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a10), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 160), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 160)), $y, $to + 160)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a11), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 176), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 176)), $y, $to + 176)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a12), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 192), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 192)), $y, $to + 192)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a13), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 208), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 208)), $y, $to + 208)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a14), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 224), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 224)), $y, $to + 224)
        [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::ConvertToSingle($a15), $s), [System.Runtime.Intrinsics.Vector512]::Create($steps, $first + 240), [System.Runtime.Intrinsics.Vector512]::Create($offsets, $first + 240)), $y, $to + 240)
    }
    static [void] EightNear([int[]] $x, [sbyte[]] $w, [int] $from, [int] $pairs, [float] $step, [float[]] $steps, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector256[int]] $a0 = [System.Runtime.Intrinsics.Vector256[int]]::Zero
        [System.Runtime.Intrinsics.Vector256[int]] $a1 = [System.Runtime.Intrinsics.Vector256[int]]::Zero
        [System.Runtime.Intrinsics.Vector256[int]] $a2 = [System.Runtime.Intrinsics.Vector256[int]]::Zero
        [System.Runtime.Intrinsics.Vector256[int]] $a3 = [System.Runtime.Intrinsics.Vector256[int]]::Zero
        [int] $j = $from
        for ([int] $i = 0; $i -lt $pairs; $i++) {
            [System.Runtime.Intrinsics.Vector256[int16]] $u = [System.Runtime.Intrinsics.Vector256]::AsInt16([System.Runtime.Intrinsics.Vector256]::Create($x[$i]))
            $a0 = [System.Runtime.Intrinsics.Vector256]::Add($a0, [System.Runtime.Intrinsics.X86.Avx2]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx2]::ConvertToVector256Int16([System.Runtime.Intrinsics.Vector128]::Create($w, $j))))
            $a1 = [System.Runtime.Intrinsics.Vector256]::Add($a1, [System.Runtime.Intrinsics.X86.Avx2]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx2]::ConvertToVector256Int16([System.Runtime.Intrinsics.Vector128]::Create($w, $j + 16))))
            $a2 = [System.Runtime.Intrinsics.Vector256]::Add($a2, [System.Runtime.Intrinsics.X86.Avx2]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx2]::ConvertToVector256Int16([System.Runtime.Intrinsics.Vector128]::Create($w, $j + 32))))
            $a3 = [System.Runtime.Intrinsics.Vector256]::Add($a3, [System.Runtime.Intrinsics.X86.Avx2]::MultiplyAddAdjacent($u, [System.Runtime.Intrinsics.X86.Avx2]::ConvertToVector256Int16([System.Runtime.Intrinsics.Vector128]::Create($w, $j + 48))))
            $j += 128
        }
        [System.Runtime.Intrinsics.Vector256[float]] $s = [System.Runtime.Intrinsics.Vector256]::Create($step)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector256]::Multiply([System.Runtime.Intrinsics.Vector256]::ConvertToSingle($a0), $s), [System.Runtime.Intrinsics.Vector256]::Create($steps, $first), [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first)), $y, $to)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector256]::Multiply([System.Runtime.Intrinsics.Vector256]::ConvertToSingle($a1), $s), [System.Runtime.Intrinsics.Vector256]::Create($steps, $first + 8), [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 8)), $y, $to + 8)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector256]::Multiply([System.Runtime.Intrinsics.Vector256]::ConvertToSingle($a2), $s), [System.Runtime.Intrinsics.Vector256]::Create($steps, $first + 16), [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 16)), $y, $to + 16)
        [System.Runtime.Intrinsics.Vector256]::CopyTo([System.Runtime.Intrinsics.Vector256]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector256]::Multiply([System.Runtime.Intrinsics.Vector256]::ConvertToSingle($a3), $s), [System.Runtime.Intrinsics.Vector256]::Create($steps, $first + 24), [System.Runtime.Intrinsics.Vector256]::Create($offsets, $first + 24)), $y, $to + 24)
    }
    static [void] EightPlain([int[]] $x, [sbyte[]] $w, [int] $from, [int] $pairs, [float] $step, [float[]] $steps, [float[]] $offsets, [int] $first, [float[]] $y, [int] $to) {
        for ([int] $o = 0; $o -lt 64; $o++) {
            [int] $sum = 0
            for ([int] $i = 0; $i -lt $pairs; $i++) { $sum += (($x[$i] -shl 16) -shr 16) * [int]$w[$from + 128 * $i + 2 * $o] + ($x[$i] -shr 16) * [int]$w[$from + 128 * $i + 2 * $o + 1] }
            $y[$to + $o] = [float]([float]([float]$sum * $step) * $steps[$first + $o] + $offsets[$first + $o])
        }
    }

    # Rows from $x, $step apart, by a matrix, to rows of $y that are $m.Wide apart. Panels $first up to $last only.
    static [void] Times([float[]] $x, [int] $at, [int] $step, [int] $rows, [ChatterboxMatrix] $m, [float[]] $y, [int] $to, [int] $first, [int] $last) {
        [ChatterboxMath]::Reach($x, $at, $step, $rows, $m.Panels, $m.Inputs, 1, 0, $m.Bias, $y, $to, $m.Wide, $first, $last)
    }

    # The same for any panels of $inputs numbers an output, in $taps parts that lie $jump numbers further apart in $x than side by side.
    static [void] Reach([float[]] $x, [int] $at, [int] $step, [int] $rows, [float[]] $w, [int] $inputs, [int] $taps, [int] $jump, [float[]] $offsets, [float[]] $y, [int] $to, [int] $wide, [int] $first, [int] $last) {
        [int] $size = 32 * $inputs
        [int] $columns = [int]($inputs / $taps)
        [int] $p = $first
        if (![System.Runtime.Intrinsics.Vector512]::IsHardwareAccelerated) {
            for (; $p -lt $last; $p++) {
                [int] $q = 0
                for (; $q + 6 -le $rows; $q += 6) {
                    [ChatterboxMath]::SixNear($x, $at + $q * $step, $step, $w, $p * $size, $size, $taps, $columns, $jump, $offsets, 32 * $p, $y, $to + $q * $wide + 32 * $p, $wide)
                    [ChatterboxMath]::SixNear($x, $at + $q * $step, $step, $w, $p * $size + 16, $size, $taps, $columns, $jump, $offsets, 32 * $p + 16, $y, $to + $q * $wide + 32 * $p + 16, $wide)
                }
                for (; $q -lt $rows; $q++) { [ChatterboxMath]::OneNear($x, $at + $q * $step, $step, $w, $p * $size, $size, $taps, $columns, $jump, $offsets, 32 * $p, $y, $to + $q * $wide + 32 * $p, $wide) }
            }
            return
        }
        for (; $p + 2 -le $last; $p += 2) {
            [int] $r = 0
            for (; $r + 6 -le $rows; $r += 6) { [ChatterboxMath]::Six($x, $at + $r * $step, $step, $w, $p * $size, $size, $taps, $columns, $jump, $offsets, 32 * $p, $y, $to + $r * $wide + 32 * $p, $wide) }
            for (; $r -lt $rows; $r++) { [ChatterboxMath]::One($x, $at + $r * $step, $step, $w, $p * $size, $size, $taps, $columns, $jump, $offsets, 32 * $p, $y, $to + $r * $wide + 32 * $p, $wide) }
        }
        if ($p -lt $last) {
            [int] $r = 0
            for (; $r + 6 -le $rows; $r += 6) { [ChatterboxMath]::SixHalf($x, $at + $r * $step, $step, $w, $p * $size, $size, $taps, $columns, $jump, $offsets, 32 * $p, $y, $to + $r * $wide + 32 * $p, $wide) }
            for (; $r -lt $rows; $r++) { [ChatterboxMath]::OneHalf($x, $at + $r * $step, $step, $w, $p * $size, $size, $taps, $columns, $jump, $offsets, 32 * $p, $y, $to + $r * $wide + 32 * $p, $wide) }
        }
    }

    # Queries of 64 numbers by the first $seen keys in panels, a whole number of 64: rows of scores, $wide apart.
    static [void] Panels([float[]] $x, [int] $at, [int] $step, [int] $rows, [float[]] $w, [int] $from, [int] $inputs, [float[]] $offsets, [float[]] $y, [int] $to, [int] $wide, [int] $seen) {
        for ([int] $p = 0; $p -lt ($seen -shr 5); $p += 2) { [ChatterboxMath]::Pair($x, $at, $step, $rows, $w, $from + 32 * $p * $inputs, 32 * $inputs, $inputs, $offsets, $y, $to + 32 * $p, $wide) }
    }
    # Shares, $wide apart, by the values of a head in two panels that lie $size apart: 64 numbers for each row, $apart from each other.
    static [void] Hear([float[]] $x, [int] $wide, [int] $rows, [float[]] $w, [int] $from, [int] $size, [int] $count, [float[]] $offsets, [float[]] $y, [int] $to, [int] $apart) {
        [ChatterboxMath]::Pair($x, 0, $wide, $rows, $w, $from, $size, $count, $offsets, $y, $to, $apart)
    }
    static [void] Pair([float[]] $x, [int] $at, [int] $step, [int] $rows, [float[]] $w, [int] $from, [int] $size, [int] $inputs, [float[]] $offsets, [float[]] $y, [int] $to, [int] $wide) {
        [int] $r = 0
        if (![System.Runtime.Intrinsics.Vector512]::IsHardwareAccelerated) {
            for ([int] $h = 0; $h -lt 2; $h++) {
                [int] $a = $from + $h * $size
                for ($r = 0; $r + 6 -le $rows; $r += 6) {
                    [ChatterboxMath]::SixNear($x, $at + $r * $step, $step, $w, $a, 0, 1, $inputs, 0, $offsets, 0, $y, $to + $r * $wide + 32 * $h, $wide)
                    [ChatterboxMath]::SixNear($x, $at + $r * $step, $step, $w, $a + 16, 0, 1, $inputs, 0, $offsets, 0, $y, $to + $r * $wide + 32 * $h + 16, $wide)
                }
                for (; $r -lt $rows; $r++) { [ChatterboxMath]::OneNear($x, $at + $r * $step, $step, $w, $a, 0, 1, $inputs, 0, $offsets, 0, $y, $to + $r * $wide + 32 * $h, $wide) }
            }
            return
        }
        for (; $r + 6 -le $rows; $r += 6) { [ChatterboxMath]::Six($x, $at + $r * $step, $step, $w, $from, $size, 1, $inputs, 0, $offsets, 0, $y, $to + $r * $wide, $wide) }
        for (; $r -lt $rows; $r++) { [ChatterboxMath]::One($x, $at + $r * $step, $step, $w, $from, $size, 1, $inputs, 0, $offsets, 0, $y, $to + $r * $wide, $wide) }
    }

    # One row by the pairs of panels from $first up to $last of a draft matrix. $half has room for half as many ints as inputs.
    static [void] Guess([float[]] $x, [ChatterboxDraft] $m, [float[]] $y, [int] $first, [int] $last, [int[]] $half) {
        [float] $step = [ChatterboxDraft]::Halve($x, $m.Inputs, $half)
        [int] $pairs = $m.Inputs -shr 1
        [int] $p = $first
        if ([System.Runtime.Intrinsics.X86.Avx512BW]::IsSupported) { for (; $p + 4 -le $last; $p += 4) { [ChatterboxMath]::EightFour($half, $m.Panels, 64 * $p * $m.Inputs, 64 * $m.Inputs, $pairs, $step, $m.Steps, $m.Bias, 64 * $p, $y, 64 * $p) } }
        for (; $p -lt $last; $p++) {
            [int] $from = 64 * $p * $m.Inputs
            if ([System.Runtime.Intrinsics.X86.Avx512BW]::IsSupported) { [ChatterboxMath]::Eight($half, $m.Panels, $from, $pairs, $step, $m.Steps, $m.Bias, 64 * $p, $y, 64 * $p) }
            elseif ([System.Runtime.Intrinsics.X86.Avx2]::IsSupported) {
                [ChatterboxMath]::EightNear($half, $m.Panels, $from, $pairs, $step, $m.Steps, $m.Bias, 64 * $p, $y, 64 * $p)
                [ChatterboxMath]::EightNear($half, $m.Panels, $from + 64, $pairs, $step, $m.Steps, $m.Bias, 64 * $p + 32, $y, 64 * $p + 32)
            }
            else { [ChatterboxMath]::EightPlain($half, $m.Panels, $from, $pairs, $step, $m.Steps, $m.Bias, 64 * $p, $y, 64 * $p) }
        }
    }

    # e to the power of x, to the last bit or two of 32-bit floating point: a whole power of two and a curve for the rest.
    static [System.Runtime.Intrinsics.Vector512[float]] Power([System.Runtime.Intrinsics.Vector512[float]] $x) {
        [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Min([System.Runtime.Intrinsics.Vector512]::Max($x, [System.Runtime.Intrinsics.Vector512]::Create([float]-87.3)), [System.Runtime.Intrinsics.Vector512]::Create([float]88))
        [System.Runtime.Intrinsics.Vector512[float]] $n = [System.Runtime.Intrinsics.Vector512]::Floor([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($v, [System.Runtime.Intrinsics.Vector512]::Create([float]1.44269504), [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)))
        [System.Runtime.Intrinsics.Vector512[float]] $r = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]0.000212194440), [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.693359375), $v))
        [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create([float]0.00019875691500), $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0013981999507))
        $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0083334519073))
        $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.041665795894))
        $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.16666665459))
        $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $r, [System.Runtime.Intrinsics.Vector512]::Create([float]0.50000001201))
        $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply($p, $r), $r, [System.Runtime.Intrinsics.Vector512]::Add($r, [System.Runtime.Intrinsics.Vector512]::Create([float]1)))
        return [System.Runtime.Intrinsics.Vector512]::Multiply($p, [System.Runtime.Intrinsics.Vector512]::AsSingle([System.Runtime.Intrinsics.Vector512]::ShiftLeft([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::ConvertToInt32($n), [System.Runtime.Intrinsics.Vector512]::Create(127)), 23)))
    }

    # s[j] += q . k[j], for $count keys of 64 numbers that are $apart from each other.
    static [void] Dots([float[]] $q, [int] $at, [float[]] $keys, [int] $from, [int] $apart, [int] $count, [float[]] $s, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[float]] $q0 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at)
        [System.Runtime.Intrinsics.Vector512[float]] $q1 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at + 16)
        [System.Runtime.Intrinsics.Vector512[float]] $q2 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at + 32)
        [System.Runtime.Intrinsics.Vector512[float]] $q3 = [System.Runtime.Intrinsics.Vector512]::Create($q, $at + 48)
        [int] $k = $from
        for ([int] $j = $to; $j -lt $to + $count; $j++) {
            [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512]::Multiply($q0, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k))
            [System.Runtime.Intrinsics.Vector512[float]] $b = [System.Runtime.Intrinsics.Vector512]::Multiply($q1, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k + 16))
            $a = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($q2, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k + 32), $a)
            $b = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($q3, [System.Runtime.Intrinsics.Vector512]::Create($keys, $k + 48), $b)
            $s[$j] = [float]($s[$j] + [System.Runtime.Intrinsics.Vector512]::Sum([System.Runtime.Intrinsics.Vector512]::Add($a, $b)))
            $k += $apart
        }
    }

    # y = the values, 64 numbers each, by their shares.
    static [void] Gather([float[]] $shares, [float[]] $values, [int] $from, [int] $count, [float[]] $y, [int] $to) {
        [System.Runtime.Intrinsics.Vector512[float]] $a = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $b = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $c = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        [int] $k = $from
        for ([int] $j = 0; $j -lt $count; $j++) {
            [System.Runtime.Intrinsics.Vector512[float]] $s = [System.Runtime.Intrinsics.Vector512]::Create($shares[$j])
            $a = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k), $a)
            $b = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k + 16), $b)
            $c = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k + 32), $c)
            $d = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($s, [System.Runtime.Intrinsics.Vector512]::Create($values, $k + 48), $d)
            $k += 64
        }
        [System.Runtime.Intrinsics.Vector512]::CopyTo($a, $y, $to)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($b, $y, $to + 16)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($c, $y, $to + 32)
        [System.Runtime.Intrinsics.Vector512]::CopyTo($d, $y, $to + 48)
    }

    # Scores, times $scale, to shares that add up to one. $s has room up to the next 16.
    static [void] Softmax([float[]] $s, [int] $at, [int] $count, [float] $scale) {
        [int] $stop = $at + $count
        for ([int] $j = $stop; (($j - $at) -band 15) -ne 0; $j++) { $s[$j] = [float]-1e30 }
        [System.Runtime.Intrinsics.Vector512[float]] $t = [System.Runtime.Intrinsics.Vector512]::Create([float]-1e30)
        for ([int] $j = $at; $j -lt $stop; $j += 16) { $t = [System.Runtime.Intrinsics.Vector512]::Max($t, [System.Runtime.Intrinsics.Vector512]::Create($s, $j)) }
        [float] $top = [float]-1e30
        for ([int] $j = 0; $j -lt 16; $j++) { $top = [MathF]::Max($top, [System.Runtime.Intrinsics.Vector512]::GetElement($t, $j)) }
        $t = [System.Runtime.Intrinsics.Vector512]::Create($top)
        [System.Runtime.Intrinsics.Vector512[float]] $f = [System.Runtime.Intrinsics.Vector512]::Create($scale)
        [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
        for ([int] $j = $at; $j -lt $stop; $j += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $e = [ChatterboxMath]::Power([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($s, $j), $t), $f))
            $sum = [System.Runtime.Intrinsics.Vector512]::Add($sum, $e)
            [System.Runtime.Intrinsics.Vector512]::CopyTo($e, $s, $j)
        }
        [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create([float]([float]1 / [System.Runtime.Intrinsics.Vector512]::Sum($sum)))
        for ([int] $j = $at; $j -lt $stop; $j += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Create($s, $j), $g), $s, $j) }
    }

    # Rows with mean 0 and variance 1, times a gain and plus an offset for each channel. $numbers is the gains, then the offsets.
    static [void] Norm([float[]] $x, [int] $at, [int] $rows, [int] $channels, [float[]] $numbers, [double] $least, [float[]] $y, [int] $to) {
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [int] $i = $at + $r * $channels
            [int] $o = $to + $r * $channels
            [System.Runtime.Intrinsics.Vector512[float]] $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $c = 0; $c -lt $channels; $c += 16) { $sum = [System.Runtime.Intrinsics.Vector512]::Add($sum, [System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c)) }
            [float] $mean = [float]([System.Runtime.Intrinsics.Vector512]::Sum($sum) / [float]$channels)
            [System.Runtime.Intrinsics.Vector512[float]] $m = [System.Runtime.Intrinsics.Vector512]::Create($mean)
            $sum = [System.Runtime.Intrinsics.Vector512[float]]::Zero
            for ([int] $c = 0; $c -lt $channels; $c += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $d = [System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c), $m)
                $sum = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($d, $d, $sum)
            }
            [System.Runtime.Intrinsics.Vector512[float]] $g = [System.Runtime.Intrinsics.Vector512]::Create([float]([double]1 / [Math]::Sqrt([double][System.Runtime.Intrinsics.Vector512]::Sum($sum) / [double]$channels + $least)))
            for ([int] $c = 0; $c -lt $channels; $c += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $z = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c), $m), $g)
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($z, [System.Runtime.Intrinsics.Vector512]::Create($numbers, $c), [System.Runtime.Intrinsics.Vector512]::Create($numbers, $channels + $c)), $y, $o + $c)
            }
        }
    }

    static [void] Add([float[]] $x, [int] $at, [float[]] $y, [int] $to, [int] $count) {
        for ([int] $c = 0; $c -lt $count; $c += 16) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Add([System.Runtime.Intrinsics.Vector512]::Create($x, $at + $c), [System.Runtime.Intrinsics.Vector512]::Create($y, $to + $c)), $y, $to + $c) }
    }

    # The activations, in place, 16 numbers at a time. GELU by its tanh form, as GPT-2 has it: x over 1 + e^(-2u), with u = 0.79788456 (x + 0.044715 x^3).
    static [void] GeluTanh([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512[float]] $u = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Multiply($v, [System.Runtime.Intrinsics.Vector512]::Create([float]-1.5957691216057308)), [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply($v, $v), [System.Runtime.Intrinsics.Vector512]::Create([float]0.044715), $one))
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Divide($v, [System.Runtime.Intrinsics.Vector512]::Add($one, [ChatterboxMath]::Power($u))), $x, $i)
        }
    }
    # GELU itself: x times the part of the normal distribution below x, by a curve for the part beyond (Numerical Recipes' erfc, good to 1.2e-7 of it).
    static [void] Gelu([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512[float]] $z = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Abs($v), [System.Runtime.Intrinsics.Vector512]::Create([float]0.70710678118654752))
            [System.Runtime.Intrinsics.Vector512[float]] $t = [System.Runtime.Intrinsics.Vector512]::Divide($one, [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($z, [System.Runtime.Intrinsics.Vector512]::Create([float]0.5), $one))
            [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create([float]0.17087277), $t, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.82215223))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]1.48851587))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]-1.13520398))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]0.27886807))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.18628806))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]0.09678418))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]0.37409196))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]1.00002368))
            $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $t, [System.Runtime.Intrinsics.Vector512]::Create([float]-1.26551223))
            $p = [System.Runtime.Intrinsics.Vector512]::Multiply([System.Runtime.Intrinsics.Vector512]::Multiply($t, [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)), [ChatterboxMath]::Power([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512[float]]::Zero, $z), $z, $p)))
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($v, [System.Runtime.Intrinsics.Vector512]::ConditionalSelect([System.Runtime.Intrinsics.Vector512]::LessThan($v, [System.Runtime.Intrinsics.Vector512[float]]::Zero), $p, [System.Runtime.Intrinsics.Vector512]::Subtract($one, $p))), $x, $i)
        }
    }
    # x times tanh(ln(1 + e^x)), which is x a / (a + 2) with a = e^x (e^x + 2).
    static [void] Mish([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $two = [System.Runtime.Intrinsics.Vector512]::Create([float]2)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512[float]] $e = [ChatterboxMath]::Power([System.Runtime.Intrinsics.Vector512]::Min($v, [System.Runtime.Intrinsics.Vector512]::Create([float]30)))
            $e = [System.Runtime.Intrinsics.Vector512]::Multiply($e, [System.Runtime.Intrinsics.Vector512]::Add($e, $two))
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Multiply($v, [System.Runtime.Intrinsics.Vector512]::Divide($e, [System.Runtime.Intrinsics.Vector512]::Add($e, $two))), $x, $i)
        }
    }
    static [void] Silu([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Divide($v, [System.Runtime.Intrinsics.Vector512]::Add($one, [ChatterboxMath]::Power([System.Runtime.Intrinsics.Vector512]::Subtract([System.Runtime.Intrinsics.Vector512[float]]::Zero, $v)))), $x, $i)
        }
    }
    # Below zero e^x - 1.
    static [void] Elu([float[]] $x, [int] $at, [int] $count) {
        [System.Runtime.Intrinsics.Vector512[float]] $one = [System.Runtime.Intrinsics.Vector512]::Create([float]1)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::ConditionalSelect([System.Runtime.Intrinsics.Vector512]::LessThan($v, [System.Runtime.Intrinsics.Vector512[float]]::Zero), [System.Runtime.Intrinsics.Vector512]::Subtract([ChatterboxMath]::Power($v), $one), $v), $x, $i)
        }
    }
    # Below zero $part of it.
    static [void] Leaky([float[]] $x, [int] $at, [int] $count, [float] $part) {
        [System.Runtime.Intrinsics.Vector512[float]] $f = [System.Runtime.Intrinsics.Vector512]::Create($part)
        for ([int] $i = $at; $i -lt $at + $count; $i += 16) {
            [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i)
            [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::ConditionalSelect([System.Runtime.Intrinsics.Vector512]::LessThan($v, [System.Runtime.Intrinsics.Vector512[float]]::Zero), [System.Runtime.Intrinsics.Vector512]::Multiply($v, $f), $v), $x, $i)
        }
    }
    # x + sin(a x)^2 / a for rows of $channels, with an a for each channel; $turns is 1 / a.
    static [void] Snake([float[]] $x, [int] $at, [int] $rows, [int] $channels, [float[]] $rate, [float[]] $turns, [float[]] $y, [int] $to) {
        for ([int] $r = 0; $r -lt $rows; $r++) {
            [int] $i = $at + $r * $channels
            [int] $o = $to + $r * $channels
            for ([int] $c = 0; $c -lt $channels; $c += 16) {
                [System.Runtime.Intrinsics.Vector512[float]] $v = [System.Runtime.Intrinsics.Vector512]::Create($x, $i + $c)
                [System.Runtime.Intrinsics.Vector512[float]] $z = [System.Runtime.Intrinsics.Vector512]::Multiply($v, [System.Runtime.Intrinsics.Vector512]::Create($rate, $c))
                # What is left after whole half turns, and its sine; the square forgets the sign.
                [System.Runtime.Intrinsics.Vector512[float]] $n = [System.Runtime.Intrinsics.Vector512]::Floor([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($z, [System.Runtime.Intrinsics.Vector512]::Create([float]0.31830988618379067), [System.Runtime.Intrinsics.Vector512]::Create([float]0.5)))
                $z = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0000000874227800), [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($n, [System.Runtime.Intrinsics.Vector512]::Create([float]-3.14159274101257324), $z))
                [System.Runtime.Intrinsics.Vector512[float]] $q = [System.Runtime.Intrinsics.Vector512]::Multiply($z, $z)
                [System.Runtime.Intrinsics.Vector512[float]] $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Create([float]-0.000000023889859), $q, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0000027525562))
                $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.00019840874))
                $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, [System.Runtime.Intrinsics.Vector512]::Create([float]0.0083333310))
                $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd($p, $q, [System.Runtime.Intrinsics.Vector512]::Create([float]-0.16666667))
                $p = [System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply($p, $q), $z, $z)
                [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::FusedMultiplyAdd([System.Runtime.Intrinsics.Vector512]::Multiply($p, $p), [System.Runtime.Intrinsics.Vector512]::Create($turns, $c), $v), $y, $o + $c)
            }
        }
    }
    # How far a's difference from b is below b, in decibels: for checks.
    static [double] Match([float[]] $a, [float[]] $b) {
        if ($a.Length -ne $b.Length) { throw [ArgumentException]::new('Not as many numbers.') }
        [double] $signal = 0
        [double] $off = [double]1e-300
        for ([int] $i = 0; $i -lt $a.Length; $i++) {
            [double] $d = [double]$a[$i] - [double]$b[$i]
            $off += $d * $d
            $signal += [double]$b[$i] * [double]$b[$i]
        }
        return [double]10 * [Math]::Log10($signal / $off)
    }
}
