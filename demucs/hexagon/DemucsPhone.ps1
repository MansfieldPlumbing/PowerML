#requires -Version 7.7
# Demucs v4 (htdemucs_6s) on a phone's Hexagon chip (V73): turns the author's weights and the largest values at each place into one list of calls to PSC's
# kernels, with every tensor's place in fast and ordinary memory, and shares the list among a matrix thread, four vector threads and the copies.
# Compiled by PSC together with Demucs.ps1 before use (Test-DemucsPhone.ps1); nothing here runs on the phone.

# A table of numbers with three sides: places that a kernel looks at, numbers that go in, numbers that come out.
class PhoneCube {
    [double[]] $Value
    [int] $Taps
    [int] $Ins
    [int] $Outs
    static [PhoneCube] Create([int] $k, [int] $j, [int] $o) {
        [PhoneCube] $c = [PhoneCube]::new()
        $c.Value = [double[]]::new($k * $j * $o)
        $c.Taps = $k
        $c.Ins = $j
        $c.Outs = $o
        return $c
    }
    # The largest size among outputs $from up to $to.
    [double] Largest([int] $from, [int] $to) {
        [double] $top = 0
        for ([int] $i = 0; $i -lt $this.Value.Length; $i += $this.Outs) { for ([int] $o = $from; $o -lt $to; $o++) { $top = [Math]::Max($top, [Math]::Abs($this.Value[$i + $o])) } }
        return $top
    }
    [PhoneCube] Outputs([int] $from, [int] $to) {
        [PhoneCube] $c = [PhoneCube]::Create($this.Taps, $this.Ins, $to - $from)
        for ([int] $i = 0; $i -lt $this.Taps * $this.Ins; $i++) { [Array]::Copy($this.Value, $i * $this.Outs + $from, $c.Value, $i * $c.Outs, $c.Outs) }
        return $c
    }
}
# What one unit of a 16-bit number stands for: one step for everything, or one for each line, and in a line one for each place or output.
class PhoneScale {
    [double[]] $Value
    [int] $Lines
    [int] $Each
    static [PhoneScale] One([double] $v) { [double[]] $a = [double[]]::new(1); $a[0] = $v; return [PhoneScale]::Table($a, 1) }
    static [PhoneScale] Line([double[]] $v) { return [PhoneScale]::Table($v, $v.Length) }
    static [PhoneScale] Table([double[]] $v, [int] $many) {
        [PhoneScale] $s = [PhoneScale]::new()
        $s.Value = $v
        $s.Lines = $many
        $s.Each = [int]($v.Length / $many)
        return $s
    }
    [double] At([int] $line, [int] $i) {
        [int] $l = [Math]::Min($line, $this.Lines - 1)
        if ($this.Each -eq 1) { return $this.Value[$l] }
        return $this.Value[$l * $this.Each + $i]
    }
    [double] Largest([int] $line) {
        [double] $top = $this.At($line, 0)
        for ([int] $i = 1; $i -lt $this.Each; $i++) { $top = [Math]::Max($top, $this.At($line, $i)) }
        return $top
    }
    [PhoneScale] Outputs([int] $from, [int] $to) {
        [double[]] $v = [double[]]::new($this.Lines * ($to - $from))
        for ([int] $l = 0; $l -lt $this.Lines; $l++) { for ([int] $o = $from; $o -lt $to; $o++) { $v[$l * ($to - $from) + $o - $from] = $this.Value[$l * $this.Each + $o] } }
        return [PhoneScale]::Table($v, $this.Lines)
    }
}
# Weights ready for the matrix unit: where they and their table lie, and whether the low bytes' product may be added.
class PhoneReady {
    [long] $Weights
    [long] $Table
    [bool] $Fourth
}
class PhonePanel {
    [long] $At
    [int[]] $High
    [int[]] $Low
}
class PhoneConst {
    [long] $At
    [double[]] $Top
}
class PhoneSums {
    [long] $At
    [int] $Count
}
class PhoneHeld {
    [long] $At
    [int] $Bytes
}
# One call: 1 a kernel, 5 sums, 6 a copy, 8 the matrix unit, 9 a kernel that takes a plain number, 10 a part of a longer call.
class PhoneStep {
    [int] $Kind
    [string] $Kernel
    [long[]] $Given
}
class PhoneBlob {
    [long] $At
    [byte[]] $Raw
}
# Room for a tensor: from the step that asks for it until the one after which nobody reads it.
class PhoneRoom {
    [long] $Bytes
    [int] $From
    [int] $Until
}
class PhoneLayer {
    [string] $Name
    [int] $First
}

# What the build needs to know about the model: the weights, and the largest value at each place over many passages of music.
class PhoneModel {
    [System.Collections.Generic.Dictionary[string,double[]]] $Weights
    [System.Collections.Generic.Dictionary[string,int[]]] $Shapes
    [System.Collections.Generic.Dictionary[string,double[]]] $Tops
    # Reads the author's .safetensors file: eight bytes that say how long its header is, the header, and the numbers, 16 bits each.
    static [PhoneModel] Open([byte[]] $raw) {
        [PhoneModel] $m = [PhoneModel]::new()
        $m.Weights = [System.Collections.Generic.Dictionary[string,double[]]]::new()
        $m.Shapes = [System.Collections.Generic.Dictionary[string,int[]]]::new()
        $m.Tops = [System.Collections.Generic.Dictionary[string,double[]]]::new()
        [int] $length = [BitConverter]::ToInt32($raw, 0)
        [double[]] $halves = [PhoneModel]::Halves()
        [string] $header = [System.Text.Encoding]::Latin1.GetString($raw, 8, $length)
        [int] $at = $header.IndexOf('"dtype"', [StringComparison]::Ordinal)
        while ($at -ge 0) {
            [int] $stop = $header.IndexOf('}', $at)
            [int] $start = $header.LastIndexOf('{', $at)
            [int] $quote = $header.LastIndexOf('"', $start)
            [int] $before = $header.LastIndexOf('"', $quote - 1)
            [string] $name = $header.Substring($before + 1, $quote - $before - 1)
            [string] $entry = $header.Substring($start, $stop - $start)
            [PhoneNet]::Must($entry.IndexOf('"F16"', [StringComparison]::Ordinal) -ge 0, 'weights that are not 16-bit')
            [int[]] $offsets = [PhoneModel]::List($entry, 'data_offsets')
            [int] $p = 8 + $length + $offsets[0]
            [double[]] $v = [double[]]::new(($offsets[1] - $offsets[0]) -shr 1)
            for ([int] $i = 0; $i -lt $v.Length; $i++) { $v[$i] = $halves[[int]$raw[$p + 2 * $i] + 256 * [int]$raw[$p + 2 * $i + 1]] }
            $m.Weights.Add($name, $v)
            $m.Shapes.Add($name, [PhoneModel]::List($entry, 'shape'))
            $at = $header.IndexOf('"dtype"', $stop, [StringComparison]::Ordinal)
        }
        return $m
    }
    # There are only 65,536 different 16-bit numbers, so their values are looked up.
    static [double[]] Halves() {
        [double[]] $v = [double[]]::new(65536)
        for ([int] $i = 0; $i -lt 65536; $i++) {
            [int] $power = ($i -shr 10) -band 31
            [double] $x = $i -band 1023
            if ($power -eq 0) { $x = $x / 16777216 } else { $x = ($x + 1024) * [Math]::Pow(2, $power - 25) }
            if ($i -ge 32768) { $x = -$x }
            $v[$i] = $x
        }
        return $v
    }
    static [int[]] List([string] $entry, [string] $name) {
        [int] $open = $entry.IndexOf('[', $entry.IndexOf('"' + $name + '"', [StringComparison]::Ordinal))
        [string[]] $f = $entry.Substring($open + 1, $entry.IndexOf(']', $open) - $open - 1).Split(',')
        [int[]] $r = [int[]]::new($f.Length)
        for ([int] $i = 0; $i -lt $r.Length; $i++) { $r[$i] = [int]::Parse($f[$i].Trim()) }
        return $r
    }
    # A transposed convolution's [in, out, places] as places by in by out.
    [PhoneCube] Turned([string] $name) {
        [double[]] $w = $this.Weights[$name + '.weight']
        [int[]] $s = $this.Shapes[$name + '.weight']
        [PhoneCube] $c = [PhoneCube]::Create($s[2], $s[0], $s[1])
        [int] $p = 0
        for ([int] $j = 0; $j -lt $c.Ins; $j++) { for ([int] $o = 0; $o -lt $c.Outs; $o++) { for ([int] $k = 0; $k -lt $c.Taps; $k++) { $c.Value[($k * $c.Ins + $j) * $c.Outs + $o] = $w[$p]; $p++ } } }
        return $c
    }
    # Two places of a table by themselves.
    static [PhoneCube] Places([PhoneCube] $w, [int] $a, [int] $b) {
        [PhoneCube] $c = [PhoneCube]::Create(2, $w.Ins, $w.Outs)
        [int] $n = $w.Ins * $w.Outs
        [Array]::Copy($w.Value, $a * $n, $c.Value, 0, $n)
        [Array]::Copy($w.Value, $b * $n, $c.Value, $n, $n)
        return $c
    }
    # Eight places, four rows apart, as two places over the four phases side by side.
    static [PhoneCube] Phases([PhoneCube] $w, [int] $inputs, [int] $blocks) {
        [PhoneCube] $c = [PhoneCube]::Create(2, 128 * $blocks, $w.Outs)
        for ([int] $k = 0; $k -lt 8; $k++) { [Array]::Copy($w.Value, $k * $inputs * $w.Outs, $c.Value, (($k -shr 2) * $c.Ins + ($k -band 3) * 32 * $blocks) * $w.Outs, $inputs * $w.Outs) }
        return $c
    }
    [double[]] W([string] $name) { return $this.Weights[$name] }
    [double[]] Top([string] $name) {
        if (!$this.Tops.ContainsKey($name)) { throw [ArgumentException]::new('No largest value for ' + $name) }
        return $this.Tops[$name]
    }
    # A convolution's [out, in, places] or a linear layer's [out, in] as places by in by out.
    [PhoneCube] Mixer([string] $name) {
        [double[]] $w = $this.Weights[$name + '.weight']
        [int[]] $s = $this.Shapes[$name + '.weight']
        [int] $places = 1
        for ([int] $i = 2; $i -lt $s.Length; $i++) { $places = $places * $s[$i] }
        [PhoneCube] $c = [PhoneCube]::Create($places, $s[1], $s[0])
        [int] $p = 0
        for ([int] $o = 0; $o -lt $c.Outs; $o++) { for ([int] $j = 0; $j -lt $c.Ins; $j++) { for ([int] $k = 0; $k -lt $places; $k++) { $c.Value[($k * $c.Ins + $j) * $c.Outs + $o] = $w[$p]; $p++ } } }
        return $c
    }
}

class PhoneMath {
    static [double] $Head = 1.25      # a step leaves a quarter of room
    static [int] Up([int] $n) { return ($n + 31) -shr 5 }
    static [double] Power([double] $v) { return [Math]::Pow(2, [Math]::Ceiling([Math]::Log2($v))) }
    static [double[]] Powers([double[]] $v) {
        [double[]] $r = [double[]]::new($v.Length)
        for ([int] $i = 0; $i -lt $v.Length; $i++) { $r[$i] = [PhoneMath]::Power([PhoneMath]::Head * $v[$i] / 32768) }
        return $r
    }
    # Lines in groups of n share a step: a product that reads several lines mostly finds one step in them.
    static [double[]] Grouped([double[]] $v, [int] $n) {
        [double[]] $r = [double[]]::new($v.Length)
        for ([int] $i = 0; $i -lt $v.Length; $i += $n) {
            [double] $top = $v[$i]
            for ([int] $j = 1; $j -lt $n; $j++) { $top = [Math]::Max($top, $v[$i + $j]) }
            for ([int] $j = 0; $j -lt $n; $j++) { $r[$i + $j] = $top }
        }
        return $r
    }
    # No finer steps than the matrix step can make from x's.
    static [double] Finest([double] $step, [double] $largest) { return [PhoneMath]::Power($step * $largest / 31) }
    static [double[]] Larger([double[]] $a, [double[]] $b) {
        [double[]] $r = [double[]]::new($a.Length)
        for ([int] $i = 0; $i -lt $r.Length; $i++) { $r[$i] = [Math]::Max($a[$i], $b[$i]) }
        return $r
    }
    static [double] Largest([double[]] $v) {
        [double] $top = 0
        for ([int] $i = 0; $i -lt $v.Length; $i++) { $top = [Math]::Max($top, [Math]::Abs($v[$i])) }
        return $top
    }
    static [double[]] Times([double[]] $v, [double] $k) {
        [double[]] $r = [double[]]::new($v.Length)
        for ([int] $i = 0; $i -lt $r.Length; $i++) { $r[$i] = $v[$i] * $k }
        return $r
    }
    static [double[]] Over([double[]] $v, [double] $k) {
        [double[]] $r = [double[]]::new($v.Length)
        for ([int] $i = 0; $i -lt $r.Length; $i++) { $r[$i] = $v[$i] / $k }
        return $r
    }
    static [double[]] Part([double[]] $v, [int] $from, [int] $count) {
        [double[]] $r = [double[]]::new($count)
        [Array]::Copy($v, $from, $r, 0, $count)
        return $r
    }
    static [double[]] Full([int] $n, [double] $v) {
        [double[]] $r = [double[]]::new($n)
        [Array]::Fill($r, $v)
        return $r
    }
    static [bool] Same([double[]] $a, [double[]] $b) {
        for ([int] $i = 0; $i -lt $a.Length; $i++) { if ($a[$i] -ne $b[$i]) { return $false } }
        return $true
    }
    static [bool] Near([double[]] $a, [double[]] $b) {
        for ([int] $i = 0; $i -lt $a.Length; $i++) { if ($a[$i] / $b[$i] -ge 8 -or $b[$i] / $a[$i] -ge 8) { return $false } }
        return $true
    }
    # Whole numbers as bytes, with zeros up to $room bytes.
    static [byte[]] Words([int[]] $v, [int] $room) {
        [byte[]] $r = [byte[]]::new([Math]::Max($room, 4 * $v.Length))
        [Buffer]::BlockCopy($v, 0, $r, 0, 4 * $v.Length)
        return $r
    }
    static [int] Pair([double] $v) { [long] $w = ([long]$v -band 65535) * 65537; if ($w -gt 2147483647) { $w = $w - 4294967296 }; return [int]$w }
    # A key for what an array holds: its length and two sums of its words, each by the powers of a large number and within a prime.
    static [string] Key([byte[]] $raw) {
        [long] $one = $raw.Length
        [long] $two = $raw.Length
        [int] $whole = $raw.Length - $raw.Length % 4
        for ([int] $i = 0; $i -lt $whole; $i += 4) {
            [long] $w = [long][BitConverter]::ToInt32($raw, $i) + 2147483648
            $one = ($one * 1583458089 + $w) % 2147483647
            $two = ($two * 784588716 + $w) % 2147483629
        }
        for ([int] $i = $whole; $i -lt $raw.Length; $i++) { $one = ($one * 1583458089 + $raw[$i]) % 2147483647; $two = ($two * 784588716 + $raw[$i]) % 2147483629 }
        return $raw.Length.ToString() + ' ' + $one.ToString() + ' ' + $two.ToString()
    }
}

# The model as one list of calls to PSC's Hexagon kernels, each with the places it works on. Nothing runs here. Addresses are in four spaces until
# PhoneProgram gives them places: what is given (from 128 on), rooms (a trillion apart), and the phone's fast memory (from 2 to the 62nd on).
class PhoneNet {
    static [long] $Space = 1099511627776
    static [long] $FastAt = 4611686018427387904
    static [int] $Page = 4194304          # fast memory's pages, as the phone is asked for them
    static [int] $Tile = 2048             # 32 rows of 32 channels, 16 bits each
    static [int] $LineTiles = 11          # tiles of one line's 336 frames
    static [int] $Frames = 336
    static [int] $Workers = 4             # how many vector threads share a long call, and the packets that a part of one should have at least
    static [int] $Least = 2000
    static [string] $Plain = 'line:1:1:0'

    [PhoneModel] $Model
    [System.Collections.Generic.Dictionary[string,byte[]]] $Tables        # the kernels' own tables, by name
    [System.Collections.Generic.List[PhoneStep]] $Steps
    [System.Collections.Generic.List[PhoneBlob]] $Blobs
    [System.Collections.Generic.List[PhoneRoom]] $Rooms
    [System.Collections.Generic.List[PhoneLayer]] $Layers
    [System.Collections.Generic.Dictionary[string,string]] $Specs         # the matrix kernels, each with what PSC needs to build it
    [System.Collections.Generic.Dictionary[string,long]] $Kept            # tensors that a later layer reads
    [System.Collections.Generic.Dictionary[string,PhoneScale]] $KeptScale
    [System.Collections.Generic.HashSet[string]] $Reads
    [System.Collections.Generic.Dictionary[string,long]] $Memo
    [System.Collections.Generic.Dictionary[string,PhonePanel]] $Panels
    [System.Collections.Generic.Dictionary[string,PhoneReady]] $Ready
    [System.Collections.Generic.Dictionary[string,bool]] $MixedUp
    [System.Collections.Generic.Dictionary[long,int]] $Sizes
    [System.Collections.Generic.Dictionary[string,long]] $Joins
    [System.Collections.Generic.Dictionary[long,PhoneHeld]] $Held
    [long] $GivenTop
    [int] $FirstRoom
    [long] $Fast                          # how much fast memory there is
    [long] $Pointer                       # where the next piece of it goes
    [long] $High
    [bool] $Paged
    [int] $Stride                         # bytes between byte planes
    [int] $Ring                           # room for weights, brought in when they are not there
    [long] $RingAt
    [int] $RingNext
    [long[]] $Sets                        # byte planes; more than one set, so that the last step's can still be read
    [long] $Planes
    [bool] $Fourth
    [int] $PartFrom                       # the lines that are being worked on
    [int] $PartCount
    [int] $KeepIn
    [int] $MostSets
    [int] $Heads

    static [void] Must([bool] $so, [string] $what) { if (!$so) { throw [InvalidOperationException]::new($what) } }

    static [PhoneNet] Create([PhoneModel] $demucs, [System.Collections.Generic.Dictionary[string,byte[]]] $kernelTables) {
        [PhoneNet] $n = [PhoneNet]::new()
        $n.Model = $demucs
        $n.Tables = $kernelTables
        $n.Steps = [System.Collections.Generic.List[PhoneStep]]::new()
        $n.Blobs = [System.Collections.Generic.List[PhoneBlob]]::new()
        $n.Rooms = [System.Collections.Generic.List[PhoneRoom]]::new()
        $n.Layers = [System.Collections.Generic.List[PhoneLayer]]::new()
        $n.Specs = [System.Collections.Generic.Dictionary[string,string]]::new()
        $n.Kept = [System.Collections.Generic.Dictionary[string,long]]::new()
        $n.KeptScale = [System.Collections.Generic.Dictionary[string,PhoneScale]]::new()
        $n.Reads = [System.Collections.Generic.HashSet[string]]::new()
        $n.Memo = [System.Collections.Generic.Dictionary[string,long]]::new()
        $n.Panels = [System.Collections.Generic.Dictionary[string,PhonePanel]]::new()
        $n.Ready = [System.Collections.Generic.Dictionary[string,PhoneReady]]::new()
        $n.MixedUp = [System.Collections.Generic.Dictionary[string,bool]]::new()
        $n.Sizes = [System.Collections.Generic.Dictionary[long,int]]::new()
        $n.Joins = [System.Collections.Generic.Dictionary[string,long]]::new()
        $n.Held = [System.Collections.Generic.Dictionary[long,PhoneHeld]]::new()
        $n.GivenTop = 128
        $n.Fast = 7864320
        return $n
    }

    # ---- places
    [long] Room([long] $bytes) {
        [PhoneRoom] $r = [PhoneRoom]::new()
        $r.Bytes = $bytes
        $r.From = $this.Steps.Count
        $r.Until = -1
        $this.Rooms.Add($r)
        return $this.Rooms.Count * [PhoneNet]::Space
    }
    [long] Data([byte[]] $raw, [int] $align) {
        if ($raw.Length -ge 512) {
            [bool] $empty = $true
            for ([int] $i = 0; $i -lt $raw.Length; $i++) { if ($raw[$i] -ne 0) { $empty = $false; break } }
            if ($empty) { [long] $r = $this.Room($raw.Length); $this.Number(9, 'zeros', $r, [int]($raw.Length / 128), 0, 0); return $r }      # sums start at nothing each time
        }
        $this.GivenTop = ($this.GivenTop + $align - 1) - ($this.GivenTop + $align - 1) % $align
        [PhoneBlob] $b = [PhoneBlob]::new()
        $b.At = $this.GivenTop
        $b.Raw = $raw
        $this.Blobs.Add($b)
        $this.GivenTop += $raw.Length
        return $b.At
    }
    [long] Data([byte[]] $raw) { return $this.Data($raw, 128) }
    [long] Numbers([int[]] $v) { return $this.Data([PhoneMath]::Words($v, 0), 128) }
    # A record that never changes once. $k: another of the same, for kernels that write into theirs.
    [long] Small([byte[]] $raw, [int] $k) {
        [string] $key = 'small' + $k.ToString() + [PhoneMath]::Key($raw)
        if (!$this.Memo.ContainsKey($key)) { $this.Memo.Add($key, $this.Data($raw, 128)) }
        return $this.Memo[$key]
    }
    # Room in ordinary memory for a tensor, with blank tiles before and after it. They are made in fast memory, where there is room just now, and copied out.
    [long] Far([int] $tiles, [int] $blocks, [int] $before, [int] $after) {
        [int] $row = $blocks * [PhoneNet]::Tile
        [long] $a = $this.Room([long]($before + $tiles + $after) * $row)
        [int] $most = [Math]::Max($before, $after) * $row
        if ($most -gt 0) {
            [long] $b = $this.Pointer + (2048 - $this.Pointer % 2048) % 2048
            [long] $m = [Math]::Min([Math]::Min($most, 524288), [PhoneNet]::FastAt + $this.Fast - $b)
            $m = $m - $m % 2048
            [PhoneNet]::Must($m -gt 0, 'no fast memory left for blank tiles')
            $this.Fill($b, [int]($m / 2048), 2048, 0)
            for ([long] $o = 0; $o -lt $before * $row; $o += $m) { $this.Copy($b, $a + $o, [int][Math]::Min($m, $before * $row - $o)) }
            [long] $end = $a + [long]($before + $tiles) * $row
            for ([long] $o = 0; $o -lt $after * $row; $o += $m) { $this.Copy($b, $end + $o, [int][Math]::Min($m, $after * $row - $o)) }
        }
        return $a + $before * $row
    }
    [long] Far([int] $tiles, [int] $blocks) { return $this.Far($tiles, $blocks, 0, 0) }
    [long] Result([int] $tiles, [int] $blocks) { return $this.Far($tiles, $blocks, 33, 55) }      # with blank lines around, as much as any reader looks at
    [long] Read([string] $name) { $null = $this.Reads.Add($name); return $this.Kept[$name] }
    [void] Keep([string] $name, [long] $at, [PhoneScale] $scale) { $this.Kept[$name] = $at; $this.KeptScale[$name] = $scale }

    [void] Enter([string] $name, [int] $ringBytes, [int] $hold, [int] $setCount) {
        $this.Reads.Clear()
        $this.FirstRoom = $this.Rooms.Count
        [PhoneLayer] $l = [PhoneLayer]::new()
        $l.Name = $name
        $l.First = $this.Steps.Count
        $this.Layers.Add($l)
        $this.Layout($ringBytes, $hold, [Math]::Min($setCount, $this.MostSets))
        $this.PartFrom = 0
        $this.PartCount = 0
    }
    [void] Enter([string] $name, [int] $ringBytes, [int] $hold) { $this.Enter($name, $ringBytes, $hold, 4) }
    [void] Leave() {
        [int] $end = $this.Steps.Count
        [System.Collections.Generic.HashSet[int]] $keep = [System.Collections.Generic.HashSet[int]]::new()
        foreach ($v in $this.Kept.Values) { if ($v -ge [PhoneNet]::Space) { $null = $keep.Add([int]([Math]::Floor([double]($v -shr 40))) - 1) } }
        for ([int] $i = $this.FirstRoom; $i -lt $this.Rooms.Count; $i++) { if (!$keep.Contains($i)) { $this.Rooms[$i].Until = $end } }
        foreach ($n in $this.Reads) { $this.Rooms[[int]($this.Kept[$n] -shr 40) - 1].Until = $end }
    }
    # Fast memory laid out anew. $hold: tile blocks in a byte plane.
    [void] Layout([int] $ringBytes, [int] $hold, [int] $setCount) {
        $this.Paged = $false
        $this.Stride = $hold * 2048
        $this.Pointer = [PhoneNet]::FastAt
        $this.Ring = $ringBytes
        $this.RingAt = $this.Near($ringBytes)
        $this.RingNext = 0
        $this.Held.Clear()
        $this.Sets = [long[]]::new($setCount)
        for ([int] $i = 0; $i -lt $setCount; $i++) { $this.Sets[$i] = $this.Near(6 * $this.Stride) }
        $this.Planes = $this.Sets[0]
        $this.Joins.Clear()
        $this.Paged = $true
    }
    # The next piece of fast memory.
    [long] Near([int] $bytes) {
        [long] $a = $this.Pointer + (2048 - $this.Pointer % 2048) % 2048
        [long] $in = $a - [PhoneNet]::FastAt
        [long] $edge = $in - $in % [PhoneNet]::Page + [PhoneNet]::Page
        if ($this.Paged -and $bytes -le $this.KeepIn -and $in + $bytes + [Math]::Min($bytes, 98304) -gt $edge) { $a = [PhoneNet]::FastAt + $edge }      # no small tensor lies across two pages; Product sees to the large ones
        $this.Pointer = $a + $bytes
        $this.High = [Math]::Max($this.High, $this.Pointer - [PhoneNet]::FastAt)
        [PhoneNet]::Must($this.High -le $this.Fast, 'more fast memory than there is')
        return $a
    }
    [long[]] Pairs([int] $bytes) { [long[]] $p = [long[]]::new(2); $p[0] = $this.Near($bytes); $p[1] = $this.Near($bytes); return $p }      # one is copied while the other is worked on
    [long] Tensor([int] $tiles, [int] $blocks, [int] $before, [int] $after) {
        [long] $a = $this.Near(($before + $tiles + $after) * $blocks * 2048) + $before * $blocks * 2048
        if ($before -gt 0) { $this.Fill($a - $before * $blocks * 2048, $before * $blocks, 2048, 0) }
        if ($after -gt 0) { $this.Fill($a + $tiles * $blocks * 2048, $after * $blocks, 2048, 0) }
        return $a
    }
    # Weights in fast memory: there already, or brought in over the oldest.
    [long] Bring([long] $a) {
        if ($this.Held.ContainsKey($a)) { return $this.Held[$a].At }
        [int] $n = $this.Sizes[$a] + (2048 - $this.Sizes[$a] % 2048) % 2048
        [PhoneNet]::Must($n -le [Math]::Floor($this.Ring * 3 / 4.0), 'weights too large to hold')
        [int] $p = $this.RingNext
        if ($p + $n -gt $this.Ring) { $p = 0 }
        [long] $from = $this.RingAt + $p
        [System.Collections.Generic.List[long]] $gone = [System.Collections.Generic.List[long]]::new()
        foreach ($k in $this.Held.Keys) { [PhoneHeld] $h = $this.Held[$k]; if ($h.At + $h.Bytes -gt $from -and $h.At -lt $from + $n) { $gone.Add($k) } }
        for ([int] $i = 0; $i -lt $gone.Count; $i++) { $null = $this.Held.Remove($gone[$i]) }
        [PhoneHeld] $new = [PhoneHeld]::new()
        $new.At = $from
        $new.Bytes = $n
        $this.Held.Add($a, $new)
        $this.RingNext = $p + $n
        $this.Copy($a, $from, $this.Sizes[$a] + (128 - $this.Sizes[$a] % 128) % 128)
        return $from
    }
    [int] Lines() { return $this.PartCount }

    # ---- calls
    [void] Step([int] $kind, [string] $kernel, [long] $a, [long] $b, [long] $c, [long] $d, [long] $e, [long] $f) {
        [PhoneStep] $s = [PhoneStep]::new()
        $s.Kind = $kind
        $s.Kernel = $kernel
        $s.Given = [long[]]::new(6)
        $s.Given[0] = $a
        $s.Given[1] = $b
        $s.Given[2] = $c
        $s.Given[3] = $d
        $s.Given[4] = $e
        $s.Given[5] = $f
        $this.Steps.Add($s)
    }
    [void] Call([string] $kernel, [long] $a, [long] $b, [long] $c, [long] $d) { $this.Step(1, $kernel, $a, $b, $c, $d, 0, 0) }
    [void] Call([string] $kernel, [long] $a, [long] $b, [long] $c) { $this.Step(1, $kernel, $a, $b, $c, 0, 0, 0) }
    [void] Number([int] $kind, [string] $kernel, [long] $a, [long] $b, [long] $c, [long] $d) { $this.Step($kind, $kernel, $a, $b, $c, $d, 0, 0) }
    [void] Copies([long] $a, [long] $b, [int] $bytes, [int] $times, [int] $da, [int] $db) {
        [PhoneNet]::Must($bytes % 128 -eq 0 -and $da % 128 -eq 0 -and $db % 128 -eq 0 -and $times -le 128, 'a copy that the phone cannot make')
        $this.Step(6, $null, $a, $b, $bytes, $times, $da, $db)
    }
    [void] Copy([long] $a, [long] $b, [int] $bytes) { $this.Copies($a, $b, $bytes, 1, 0, 0) }
    [void] Fill([long] $a, [int] $tiles, [int] $gap, [int] $value) {
        [int[]] $v = [int[]]::new(32)
        [Array]::Fill($v, $value)
        $this.FillEach($a, $tiles, $gap, $v)
    }
    # Every row of $tiles tiles, $gap bytes apart, becomes these 32 numbers.
    [void] FillEach([long] $a, [int] $tiles, [int] $gap, [int[]] $v) {
        [int[]] $w = [int[]]::new(32)
        for ([int] $i = 0; $i -lt 32; $i++) { $w[$i] = [PhoneMath]::Pair($v[$i] + 32768) }
        [long] $what = $this.Numbers($w)
        $this.Call('fill', $a, $what, $this.Numbers([int[]]@($tiles, $gap)))
    }
    # A long call in parts for the vector threads: where each part starts, and at the end how many there are. $per: packets a tile.
    static [int[]] Parts([int] $n, [int] $per) {
        [int] $k = [Math]::Max(1, [Math]::Min([Math]::Min([PhoneNet]::Workers, $n), [int][Math]::Round([double]$n * $per / [PhoneNet]::Least)))
        [int[]] $e = [int[]]::new($k + 1)
        for ([int] $i = 0; $i -le $k; $i++) { $e[$i] = [int][Math]::Floor([double]$n * $i / $k) }
        return $e
    }
    # Rows from $rows on back to zero in each of $lines lines of $h tiles.
    [void] Blank([long] $a, [int] $rows, [int] $h, [int] $blocks, [int] $lines) {
        [int] $e = $rows + $rows % 2
        [int] $t = $e -shr 5
        [int] $row = $blocks * 2048
        if ($e % 32 -ne 0) { $this.Call('blanklines', $a + $t * $row, 0, $this.Numbers([int[]]@($lines, ($h * $row), $blocks, ($e % 32)))); $t++ }
        if ($t -lt $h -and $lines -eq 1) { $this.Fill($a + $t * $row, ($h - $t) * $blocks, 2048, 0) }
        if ($rows % 2 -eq 1) {
            [PhoneNet]::Must($lines -eq 1, 'an odd row in several lines')
            $this.Number(9, 'blankodd', $a + ($rows -shr 5) * $row + (($rows % 32) -shr 1) * 128, $blocks, 0, 0)
        }
    }
    [void] EndBlank([long] $a, [int] $start, [int] $tiles, [int] $rows, [int] $blocks) {
        [int] $r = $rows - 32 * $start
        if ($r -lt 32 * $tiles) { $this.Blank($a, [Math]::Max($r, 0), $tiles, $blocks, 1) }
    }

    # ---- matrix steps
    static [string] KeyOf([PhoneCube] $w, [double[]] $b) {
        [byte[]] $raw = [byte[]]::new(8 * ($w.Value.Length + $b.Length) + 12)
        [Buffer]::BlockCopy($w.Value, 0, $raw, 0, 8 * $w.Value.Length)
        [Buffer]::BlockCopy($b, 0, $raw, 8 * $w.Value.Length, 8 * $b.Length)
        [Buffer]::BlockCopy([int[]]@($w.Taps, $w.Ins, $w.Outs), 0, $raw, $raw.Length - 12, 12)
        return [PhoneMath]::Key($raw)
    }
    static [string] KeyOf([PhoneScale] $sx, [PhoneScale] $sy, [int] $line) {
        [byte[]] $raw = [byte[]]::new(8 * ($sx.Each + $sy.Each))
        [Buffer]::BlockCopy($sx.Value, 8 * [Math]::Min($line, $sx.Lines - 1) * $sx.Each, $raw, 0, 8 * $sx.Each)
        [Buffer]::BlockCopy($sy.Value, 8 * [Math]::Min($line, $sy.Lines - 1) * $sy.Each, $raw, 8 * $sx.Each, 8 * $sy.Each)
        return [Convert]::ToHexString($raw)
    }
    # Weights in 16 bits for one line's steps, and for each output the power of two they were raised by (in $power).
    static [int[]] Scaled([PhoneCube] $w, [PhoneScale] $sx, [PhoneScale] $sy, [int] $line, [int[]] $power) {
        [double[]] $m = [double[]]::new($w.Value.Length)
        [double[]] $top = [double[]]::new($w.Outs)
        [int] $i = 0
        for ([int] $k = 0; $k -lt $w.Taps; $k++) {
            [double] $a = $sx.At($line, $k)
            for ([int] $j = 0; $j -lt $w.Ins; $j++) {
                for ([int] $o = 0; $o -lt $w.Outs; $o++) {
                    [double] $v = $w.Value[$i] * ($a / $sy.At($line, $o))
                    $m[$i] = $v
                    $top[$o] = [Math]::Max($top[$o], [Math]::Abs($v))
                    $i++
                }
            }
        }
        [double[]] $by = [double[]]::new($w.Outs)
        for ([int] $o = 0; $o -lt $w.Outs; $o++) {
            [double] $big = $top[$o] * 65536
            if ($big -eq 0) { $big = 0.000000001 }
            $power[$o] = [int][Math]::Max(-6.0, [Math]::Min(7.0, [Math]::Floor([Math]::Log2(32639 / $big))))
            $by[$o] = [Math]::Pow(2, $power[$o])
        }
        [int[]] $q = [int[]]::new($m.Length)
        for ([int] $p = 0; $p -lt $m.Length; $p++) {
            $q[$p] = [int][Math]::Round($m[$p] * 65536 * $by[$p % $w.Outs])
            [PhoneNet]::Must([Math]::Abs($q[$p]) -le 32640, 'a weight is too large')
        }
        return $q
    }
    # For each output, whether the low bytes' product may be added (PSC's FourthFits).
    static [bool[]] FourthFits([int[]] $q, [int] $outs, [int[]] $power) {
        [double[]] $square = [double[]]::new($outs)
        [long[]] $sum = [long[]]::new($outs)
        [int] $o = 0
        for ([int] $i = 0; $i -lt $q.Length; $i++) {
            [int] $v = $q[$i] - ((($q[$i] + 128) -shr 8) * 256)
            $square[$o] += [double]$v * $v
            $sum[$o] += $v
            $o++
            if ($o -eq $outs) { $o = 0 }
        }
        [bool[]] $fits = [bool[]]::new($outs)
        for ([int] $i = 0; $i -lt $outs; $i++) { $fits[$i] = [Math]::Max(4.5 * 73.9 * [Math]::Sqrt($square[$i]), 128.0 * [Math]::Abs($sum[$i])) -lt 32000 * [Math]::Pow(2, $power[$i] + 8) }
        return $fits
    }
    # Whether low bytes fit for some groups of 64 outputs only. The answer has to be the same for a whole layer and for its pieces.
    [bool] Mixed([PhoneCube] $w, [string] $key, [PhoneScale] $sx, [PhoneScale] $sy) {
        for ([int] $l = 0; $l -lt [Math]::Max($sx.Lines, $sy.Lines); $l++) {
            [string] $k = $key + [PhoneNet]::KeyOf($sx, $sy, $l)
            if (!$this.MixedUp.ContainsKey($k)) {
                [int[]] $power = [int[]]::new($w.Outs)
                [bool[]] $f = [PhoneNet]::FourthFits([PhoneNet]::Scaled($w, $sx, $sy, $l, $power), $w.Outs, $power)
                [int] $yes = 0
                [int] $no = 0
                for ([int] $g = 0; $g -lt $w.Outs; $g += 64) {
                    [bool] $all = $true
                    for ([int] $o = $g; $o -lt [Math]::Min($g + 64, $w.Outs); $o++) { if (!$f[$o]) { $all = $false } }
                    if ($all) { $yes++ } else { $no++ }
                }
                $this.MixedUp.Add($k, $yes -gt 0 -and $no -gt 0)
            }
            if ($this.MixedUp[$k]) { return $true }
        }
        return $false
    }
    # High bytes and low bytes in the matrix unit's order: group of 64 outputs, place, block of 32 inputs, half of the group, 8 fours of inputs, output, input.
    [PhonePanel] Panel([int[]] $q, [PhoneCube] $w) {
        [string] $key = $w.Taps.ToString() + ' ' + $w.Ins.ToString() + ' ' + $w.Outs.ToString() + ' ' + [PhoneMath]::Key([PhoneMath]::Words($q, 0))
        if ($this.Panels.ContainsKey($key)) { return $this.Panels[$key] }
        [int] $groups = ($w.Outs + 63) -shr 6
        [int] $blocks = [PhoneMath]::Up($w.Ins)
        [int] $half = $w.Taps * $blocks * 32 * $groups * 64
        [byte[]] $raw = [byte[]]::new(2 * $half)
        [PhonePanel] $p = [PhonePanel]::new()
        $p.High = [int[]]::new($groups * 64)
        $p.Low = [int[]]::new($groups * 64)
        [int] $i = 0
        for ([int] $k = 0; $k -lt $w.Taps; $k++) {
            for ([int] $j = 0; $j -lt $w.Ins; $j++) {
                [int] $in = (($k * $blocks + ($j -shr 5)) * 2048) + ((($j -band 31) -shr 2) * 128) + ($j -band 3)
                for ([int] $o = 0; $o -lt $w.Outs; $o++) {
                    [int] $hi = ($q[$i] + 128) -shr 8
                    [int] $lo = $q[$i] - 256 * $hi
                    [int] $at = ($o -shr 6) * $w.Taps * $blocks * 2048 + $in + (($o -band 32) -shr 5) * 1024 + ($o -band 31) * 4
                    $raw[$at] = [byte]($hi -band 255)
                    $raw[$half + $at] = [byte]($lo -band 255)
                    $p.High[$o] += $hi
                    $p.Low[$o] += $lo
                    $i++
                }
            }
        }
        $p.At = $this.Data($raw, 2048)
        $this.Sizes[$p.At] = $raw.Length
        $this.Panels.Add($key, $p)
        return $p
    }
    # What the matrix unit adds and by how much it shifts, for each output: 32 at a time, six kinds, shifts and then sums.
    static [byte[]] Table([PhonePanel] $p, [int[]] $power, [double[]] $b, [PhoneScale] $sy, [int] $line) {
        [int] $outs = $p.High.Length
        [int[]] $t = [int[]]::new($outs * 12)
        for ([int] $o = 0; $o -lt $outs; $o++) {
            [int] $e = 0
            [double] $add = 0
            if ($o -lt $b.Length) { $e = $power[$o]; $add = $b[$o] / $sy.At($line, $o) }
            [double] $u = [Math]::Pow(2, $e)
            [double] $sw = $p.High[$o]
            [double] $sv = $p.Low[$o]
            [int] $first = [int][Math]::Round(-128 * $sw + $sw / 2 + $u * 32768 + $u / 2 - 0.25 + $add * $u)
            [int] $second = [int][Math]::Round(-128 * $sw + $u * 128)
            [int] $third = [int][Math]::Round(-128 * $sv + $sv / 2 + $u * 128)
            [int] $at = ($o -shr 5) * 384 + ($o -band 31)
            for ([int] $n = 0; $n -lt 6; $n++) {
                [int] $shift = 16
                [int] $what = $first
                if ($n -eq 1) { $shift = 24 }
                if ($n -eq 2 -or $n -eq 4) { $shift = 8 }
                if ($n -eq 2 -or $n -eq 3) { $what = $second }
                if ($n -ge 4) { $what = $third }
                $t[$at + 64 * $n] = ($shift - $e) * 1024
                $t[$at + 64 * $n + 32] = $what
            }
        }
        return [PhoneMath]::Words($t, 0)
    }
    # $x: address of the first row under place 0, tiles of $ib blocks side by side. $y, $dy: where each block of outputs goes, and how far apart its tiles are.
    # With steps for more than one line every line gets weights and tables of its own, shared where they are the same. $callX, $callY: where each line starts.
    [void] Product([long] $x, [int] $ib, [long[]] $y, [int[]] $dy, [int] $tiles, [PhoneCube] $w, [double[]] $b, [PhoneScale] $sx, [PhoneScale] $sy, [string] $shape, [long[]] $callX, [long[]] $callY) {
        [int] $ob = [PhoneMath]::Up($w.Outs)
        [int] $groups = ($ob + 1) -shr 1
        [int] $many = [Math]::Max($sx.Lines, $sy.Lines)
        [string] $key = [PhoneNet]::KeyOf($w, $b)
        [int] $h = [int][Math]::Floor([double]$tiles / $many)
        if ($groups -gt 1 -and ([long]2 * $w.Taps * [PhoneMath]::Up($w.Ins) * 2048 * $groups -gt ($this.Ring -shr 1) -or $this.Mixed($w, $key, $sx, $sy))) {
            # too many weights to hold, or low bytes that fit for some outputs only: 64 outputs at a time
            if ($null -eq $callX -and $many -gt 1) {
                $callX = [long[]]::new($many)
                $callY = [long[]]::new($many)
                for ([int] $l = 0; $l -lt $many; $l++) { $callX[$l] = [long]$l * $h * $ib * 2048; $callY[$l] = [long]$l * $h * $ob * 2048 }
            }
            for ([int] $g = 0; $g -lt $groups; $g++) {
                [int] $to = [Math]::Min(64 * $g + 64, $w.Outs)
                [int] $n = [Math]::Min(2, $ob - 2 * $g)
                [long[]] $yg = [long[]]::new($n)
                [int[]] $dg = [int[]]::new($n)
                for ([int] $i = 0; $i -lt $n; $i++) { $yg[$i] = $y[2 * $g + $i]; $dg[$i] = $dy[2 * $g + $i] }
                [PhoneScale] $s = $sy
                if ($sy.Each -gt 1) { $s = $sy.Outputs(64 * $g, $to) }
                $this.Product($x, $ib, $yg, $dg, $tiles, $w.Outputs(64 * $g, $to), [PhoneMath]::Part($b, 64 * $g, $to - 64 * $g), $sx, $s, $shape, $callX, $callY)
            }
            return
        }
        for ([int] $l = 0; $l -lt $many; $l++) {
            [string] $k = $key + [PhoneNet]::KeyOf($sx, $sy, $l)
            if (!$this.Ready.ContainsKey($k)) {
                [int[]] $power = [int[]]::new($w.Outs)
                [int[]] $q = [PhoneNet]::Scaled($w, $sx, $sy, $l, $power)
                [PhonePanel] $p = $this.Panel($q, $w)
                [byte[]] $t = [PhoneNet]::Table($p, $power, $b, $sy, $l)
                [bool[]] $f = [PhoneNet]::FourthFits($q, $w.Outs, $power)
                [string] $tk = 'table' + [PhoneMath]::Key($t)
                if (!$this.Memo.ContainsKey($tk)) { [long] $ta = $this.Data($t, 256); $this.Memo.Add($tk, $ta); $this.Sizes[$ta] = $t.Length }
                [PhoneReady] $r = [PhoneReady]::new()
                $r.Weights = $p.At
                $r.Table = $this.Memo[$tk]
                $r.Fourth = $true
                for ([int] $i = 0; $i -lt $f.Length; $i++) { if (!$f[$i]) { $r.Fourth = $false } }
                $this.Ready.Add($k, $r)
            }
            [PhoneReady] $now = $this.Ready[$k]
            $this.Fourth = $now.Fourth
            if ($many -eq 1) {
                if ($null -eq $callX) { $this.Apply($x, $ib, $y, $dy, $tiles, $now, $shape, $ob, 0, 0); continue }
                for ([int] $c = 0; $c -lt $callX.Length; $c++) { $this.Apply($x, $ib, $y, $dy, $tiles, $now, $shape, $ob, $callX[$c], $callY[$c]) }
            }
            elseif ($null -ne $callX) { $this.Apply($x, $ib, $y, $dy, $h, $now, $shape, $ob, $callX[$l], $callY[$l]) }
            else { $this.Apply($x, $ib, $y, $dy, $h, $now, $shape, $ob, [long]$l * $h * $ib * 2048, [long]$l * $h * $ob * 2048) }
        }
    }
    [void] Product([long] $x, [int] $ib, [long] $y, [int] $tiles, [PhoneCube] $w, [double[]] $b, [PhoneScale] $sx, [PhoneScale] $sy, [string] $shape, [long[]] $callX, [long[]] $callY) {
        [int] $ob = [PhoneMath]::Up($w.Outs)
        [long[]] $to = [long[]]::new($ob)
        [int[]] $gap = [int[]]::new($ob)
        for ([int] $o = 0; $o -lt $ob; $o++) { $to[$o] = $y + $o * 2048; $gap[$o] = $ob * 2048 }
        $this.Product($x, $ib, $to, $gap, $tiles, $w, $b, $sx, $sy, $shape, $callX, $callY)
    }
    [void] Product([long] $x, [int] $ib, [long] $y, [int] $tiles, [PhoneCube] $w, [double[]] $b, [PhoneScale] $sx, [PhoneScale] $sy, [string] $shape) { $this.Product($x, $ib, $y, $tiles, $w, $b, $sx, $sy, $shape, $null, $null) }
    # Which tiles before and after its own a matrix kernel names, each with the one after it (PSC's [HexagonTap]::Line and ::Image).
    static [int[]] Reach([string] $shape) {
        [string[]] $f = $shape.Split(':')
        [int] $a = [int]::Parse($f[1])
        [int] $b = [int]::Parse($f[2])
        [int] $c = [int]::Parse($f[3])
        [System.Collections.Generic.List[int]] $r = [System.Collections.Generic.List[int]]::new()
        if ([string]::Equals($f[0], 'line')) {
            for ([int] $i = 0; $i -lt $a; $i++) { [int] $t = ($b * ($i - (($a - 1) -shr 1)) - $c) -shr 5; if (!$r.Contains($t)) { $r.Add($t) } }
        } else {
            for ([int] $y = 0; $y -lt $a; $y++) { for ([int] $i = 0; $i -lt $b; $i++) { [int] $t = (32 * ($y - (($a - 1) -shr 1)) * $c + $i - (($b - 1) -shr 1)) -shr 5; if (!$r.Contains($t)) { $r.Add($t) } } }
        }
        $r.Sort()
        return $r.ToArray()
    }
    [void] Turn() {      # the next matrix step's planes
        [long] $first = $this.Sets[0]
        for ([int] $i = 1; $i -lt $this.Sets.Length; $i++) { $this.Sets[$i - 1] = $this.Sets[$i] }
        $this.Sets[$this.Sets.Length - 1] = $first
        $this.Planes = $this.Sets[0]
    }
    [void] Apply([long] $x, [int] $ib, [long[]] $y, [int[]] $dy, [int] $tiles, [PhoneReady] $use, [string] $shape, [int] $ob, [long] $plusX, [long] $plusY) {
        [int] $groups = ($ob + 1) -shr 1
        [int] $half = 2
        if ($ob -eq 1) { $half = 1 }
        [int] $oe = 2 * $groups
        [string] $n = 'm' + $ib.ToString() + 'x' + $groups.ToString() + 'h' + $half.ToString() + '_' + $shape.Replace(':', '_') + 's' + ($this.Stride -shr 11).ToString()
        $this.Specs[$n] = $ib.ToString() + ':' + $groups.ToString() + ':' + $half.ToString() + ':' + $this.Stride.ToString() + ':' + $shape
        # bringing in the second can push out the first
        [long] $wa = $this.Bring($use.Weights)
        [long] $ta = $this.Bring($use.Table)
        while (!$this.Held.ContainsKey($use.Weights) -or !$this.Held.ContainsKey($use.Table)) { $wa = $this.Bring($use.Weights); $ta = $this.Bring($use.Table) }
        [int] $row = $ib * 2048
        [int] $most = [int][Math]::Floor([double]($this.Stride -shr 11) / $oe)
        [int[]] $r = [PhoneNet]::Reach($shape)
        [bool] $whole = $oe -eq $ob
        for ([int] $o = 0; $o -lt $ob; $o++) { if ($y[$o] -ne $y[0] + $o * 2048 -or $dy[$o] -ne $ob * 2048) { $whole = $false } }
        for ([int] $t = 0; $t -lt $tiles; $t += $most) {
            [int] $c = [Math]::Min($most, $tiles - $t)
            $this.Turn()
            [long] $a = $x + $plusX + [long]$t * $row
            # The matrix unit names a tile and the next one, and both must lie in one page of fast memory. Where they don't, that output tile's input is
            # copied to a place where they do, right before it is used.
            [int] $done = 0
            for ([int] $i = 0; $i -lt $c; $i++) {
                [bool] $fits = $true
                for ([int] $v = 0; $v -lt $r.Length; $v++) {
                    [long] $at = $a - [PhoneNet]::FastAt + ($i + $r[$v]) * $row
                    if (($at -shr 22) -ne (($at + 2 * $row - 1) -shr 22)) { $fits = $false }
                }
                if ($fits) { continue }
                if ($i -gt $done) { $this.Matrix($n, $a + $done * $row, $wa, $ta, $i - $done, $this.Planes + $done * $oe * 2048) }
                [int] $bytes = ($r[$r.Length - 1] - $r[0] + 2) * $row
                [long] $was = $this.Pointer
                [long] $z = $this.Near($bytes)
                $this.Pointer = $was
                $this.Copy($a + ($i + $r[0]) * $row, $z, $bytes)
                $this.Matrix($n, $z - $r[0] * $row, $wa, $ta, 1, $this.Planes + $i * $oe * 2048)
                $done = $i + 1
            }
            if ($c -gt $done) { $this.Matrix($n, $a + $done * $row, $wa, $ta, $c - $done, $this.Planes + $done * $oe * 2048) }
            if ($whole) { $this.Join($c * $ob, 2048, 2048, $this.Planes, $y[0] + $plusY + [long]$t * $ob * 2048) }
            else { for ([int] $o = 0; $o -lt $ob; $o++) { $this.Join($c, $oe * 2048, $dy[$o], $this.Planes + $o * 2048, $y[$o] + $plusY + [long]$t * $dy[$o]) } }
        }
    }
    [void] Matrix([string] $kernel, [long] $x, [long] $weights, [long] $table, [int] $tiles, [long] $to) { $this.Step(8, $kernel, $x, $x, $weights, $table, $tiles, $to) }
    # Byte planes to 16-bit tiles.
    [void] Join([int] $n, [int] $gapIn, [int] $gapOut, [long] $a, [long] $y) {
        [int[]] $e = [PhoneNet]::Parts($n, 130)
        for ([int] $i = 1; $i -lt $e.Length; $i++) {
            [int] $t = $e[$i - 1]
            [int] $c = $e[$i] - $t
            [string] $k = $c.ToString() + ' ' + $gapIn.ToString() + ' ' + $gapOut.ToString()
            if (!$this.Joins.ContainsKey($k)) { $this.Joins.Add($k, $this.Numbers([int[]]@($c, $this.Stride, $gapIn, $gapOut))) }
            [string] $kernel = 'join'
            if ($this.Fourth) { $kernel = 'joinall' }
            $this.Call($kernel, $a + [long]$t * $gapIn, $y + [long]$t * $gapOut, $this.Joins[$k])
        }
    }

    # ---- norms, gates and sums
    # The sums of $x and of its squares over every row, for each channel. A long tensor's come in several records.
    [PhoneSums] Moments([long] $x, [int] $tiles, [int] $blocks) {
        [int[]] $e = [PhoneNet]::Parts($tiles, 105 * $blocks)
        [int] $n = 0
        for ([int] $i = 1; $i -lt $e.Length; $i++) { $n += [int][Math]::Ceiling(($e[$i] - $e[$i - 1]) / 240.0) }
        [PhoneSums] $m = [PhoneSums]::new()
        $m.At = $this.Data([byte[]]::new($n * $blocks * 512))
        $m.Count = $n * $blocks
        $n = 0
        for ([int] $i = 1; $i -lt $e.Length; $i++) {
            for ([int] $a = $e[$i - 1]; $a -lt $e[$i]; $a += 240) {
                $this.Number(5, 'moments' + $blocks.ToString(), $x + [long]$a * $blocks * 2048, $m.At + $n * $blocks * 512, [Math]::Min(240, $e[$i] - $a), 0)
                $n++
            }
        }
        return $m
    }
    # A piece's sums, in parts: every piece has as many records as there are threads.
    [void] Moment([long] $x, [long] $at, [int] $tiles, [int] $blocks) {
        [int[]] $e = [PhoneNet]::Parts($tiles, 105 * $blocks)
        for ([int] $i = 1; $i -lt $e.Length; $i++) { $this.Number(5, 'moments' + $blocks.ToString(), $x + [long]$e[$i - 1] * $blocks * 2048, $at + ($i - 1) * $blocks * 512, $e[$i] - $e[$i - 1], 0) }
    }
    # A norm's weights, offsets and means' weights, in blocks of 32, each row as large as 30 bits allow.
    [PhoneConst] Const([double[]] $w, [double[]] $o, [int] $blocks) { return $this.Const3($w, $o, $w, $blocks) }
    [PhoneConst] Const3([double[]] $w, [double[]] $o, [double[]] $m, [int] $blocks) {
        [int[]] $z = [int[]]::new(96 * $blocks)
        [PhoneConst] $c = [PhoneConst]::new()
        $c.Top = [double[]]::new(3)
        for ([int] $i = 0; $i -lt 3; $i++) {
            [double[]] $v = $w
            if ($i -eq 1) { $v = $o }
            if ($i -eq 2) { $v = $m }
            $c.Top[$i] = [Math]::Max([PhoneMath]::Largest($v), 1e-30)
            for ([int] $j = 0; $j -lt $v.Length; $j++) { $z[($j -shr 5) * 96 + $i * 32 + ($j -band 31)] = [int][Math]::Round($v[$j] / $c.Top[$i] * 1073741824) }
        }
        $c.At = $this.Numbers($z)
        return $c
    }
    # Sums (or, with no records, an earlier norm's mean and spread) to the gains and offsets of a norm. $mask: which inputs count; null for all.
    [long] Norm([long] $sums, [int] $records, [double] $values, [double] $eps, [PhoneConst] $by, [int] $blocks, [long] $gain, [int] $offset, [int] $gap, [long] $shift, [int[]] $mask) {
        [int[]] $w = [int[]]::new(96)
        $w[0] = $records
        $w[1] = [BitConverter]::SingleToInt32Bits([float](1 / $values))
        $w[2] = [BitConverter]::SingleToInt32Bits([float]$eps)
        $w[3] = $blocks
        $w[4] = $gap
        $w[5] = $offset
        $w[6] = [int]($shift - $gain)
        for ([int] $i = 0; $i -lt 3; $i++) { $w[7 + $i] = [BitConverter]::SingleToInt32Bits([float]$by.Top[$i]) }
        for ([int] $i = 0; $i -lt 32; $i++) { $w[64 + $i] = -1; if ($null -ne $mask) { $w[64 + $i] = $mask[$i] } }
        [long] $r = $this.Numbers($w)
        [string] $kernel = 'normnumbers'
        if ($records -eq 0) { $kernel = 'normagain' }
        $this.Call($kernel, $sums, $gain, $r, $by.At)
        return $r
    }
    # y = x gain + offset, from the sums of x.
    [long] ApplyNorm([long] $x, [long] $y, [int] $tiles, [int] $blocks, [long] $sums, [int] $records, [double] $values, [double] $eps, [PhoneConst] $by, [int[]] $mask) {
        [long] $r = $this.Data([PhoneMath]::Words([int[]]@($tiles, $blocks, 0), 128 + 512 * $blocks))
        [long] $q = $this.Norm($sums, $records, $values, $eps, $by, $blocks, $r + 128, 256, 512, $r + 8, $mask)
        $this.Adds($x, $x, $r, $y, $tiles, $blocks)
        return $q
    }
    [void] Adds([long] $x, [long] $r, [long] $record, [long] $y, [int] $tiles, [int] $blocks) {
        [int[]] $e = [PhoneNet]::Parts($tiles, 204 * $blocks)
        if ($e.Length -eq 2) { $this.Call('scaleadd', $x, $r, $record, $y); return }
        for ([int] $i = 1; $i -lt $e.Length; $i++) { [long] $o = [long]$e[$i - 1] * $blocks * 2048; $this.Step(10, 'partadd', $x + $o, $r + $o, $record, $y + $o, $e[$i] - $e[$i - 1], 0) }
    }
    [void] Gate([long] $x, [long] $y, [long] $record, [int] $tiles, [int] $blocks) {
        [int[]] $e = [PhoneNet]::Parts($tiles, 430 * $blocks)
        if ($e.Length -eq 2) { $this.Call('normglu' + $blocks.ToString(), $x, $y, $record); return }
        for ([int] $i = 1; $i -lt $e.Length; $i++) {
            [long] $o = [long]$e[$i - 1] * $blocks * 2048
            $this.Step(10, 'partglu' + $blocks.ToString(), $x + 2 * $o, $y + $o, $record, 0, $e[$i] - $e[$i - 1], 0)
        }
    }
    # y = x gx + r gr, for each channel.
    [void] ScaleAdd([long] $x, [long] $r, [long] $y, [int] $tiles, [int] $channels, [double[]] $gx, [double[]] $gr) {
        [int] $blocks = [PhoneMath]::Up($channels)
        [double] $top = [Math]::Max([PhoneMath]::Largest($gx), [PhoneMath]::Largest($gr))
        [int] $k = [int][Math]::Min([Math]::Min(14 - [Math]::Ceiling([Math]::Log2($top * 1.0001)), 28 - [Math]::Floor([Math]::Log2(0.000000001))), 30.0)
        [PhoneNet]::Must($k -ge 1, 'a sum that needs too much')
        [double] $by = [Math]::Pow(2, $k)
        [int[]] $w = [int[]]::new(32 + 128 * $blocks)
        $w[0] = $tiles
        $w[1] = $blocks
        $w[2] = $k
        for ([int] $c = 0; $c -lt 32 * $blocks; $c++) {
            [int] $at = 32 + ($c -shr 5) * 128 + ($c -band 31)
            if ($c -lt $channels) { $w[$at] = [PhoneMath]::Pair([Math]::Round($gx[$c % $gx.Length] * $by)); $w[$at + 32] = [PhoneMath]::Pair([Math]::Round($gr[$c % $gr.Length] * $by)) }
            $w[$at + 64] = 1 -shl ($k - 1)
        }
        $this.Adds($x, $r, $this.Numbers($w), $y, $tiles, $blocks)
    }
    [void] ScaleAdd([long] $x, [long] $r, [long] $y, [int] $tiles, [int] $channels, [double] $gx, [double] $gr) { $this.ScaleAdd($x, $r, $y, $tiles, $channels, [PhoneMath]::Full(1, $gx), [PhoneMath]::Full(1, $gr)) }
    # x in steps of 2^(e-11), what comes out in steps of 2^(e-12).
    [void] Gelu([long] $x, [int] $blocks, [int] $e) {
        [byte[]] $table = $this.Tables['gelu']
        [int[]] $p = [PhoneNet]::Parts($blocks, 232)
        for ([int] $i = 1; $i -lt $p.Length; $i++) {
            [int] $most = 8191 -shr [Math]::Max($e, 0)
            if ($e -lt 0) { $most = [Math]::Min(32767, (8192 -shl (-$e)) - 1) }
            [byte[]] $r = [PhoneMath]::Words([int[]]@(($p[$i] - $p[$i - 1]), [Math]::Max($e, 0), [Math]::Max(-$e, 0), $most), 128 + $table.Length)
            [Array]::Copy($table, 0, $r, 128, $table.Length)
            $this.Call('geluscaled', $x + [long]$p[$i - 1] * 2048, $x + [long]$p[$i - 1] * 2048, $this.Small($r, 0))
        }
    }
    [void] GeluLines([long] $x, [int] $lines, [int] $blocks, [int[]] $e, [int] $first) {      # neighbours with the same step go together
        [int] $l = 0
        while ($l -lt $lines) {
            [int] $m = $l
            while ($m -lt $lines -and $e[$first + $m] -eq $e[$first + $l]) { $m++ }
            $this.Gelu($x + [long]$l * $blocks * 2048, ($m - $l) * $blocks, $e[$first + $l])
            $l = $m
        }
    }
    # A gate's record. Without gains (-1) a norm writes them later.
    [long] GateRecord([int] $tiles, [int] $blocks, [int] $e, [int] $gains) {
        [byte[]] $table = $this.Tables['sigmoid']
        [int[]] $t = [int[]]::new(128 * $blocks)
        [int] $a = 0
        [int] $b = 0
        if ($gains -ge 0) {
            $a = 14
            $b = 14 - $gains
            for ([int] $i = 0; $i -lt $t.Length; $i++) {
                [int] $row = ($i -shr 5) -band 3
                if ($row -eq 1) { $t[$i] = 8192 } elseif ($row -eq 3) { $t[$i] = 8192 -shr $gains } else { $t[$i] = [PhoneMath]::Pair(16384) }
            }
        }
        [byte[]] $r = [PhoneMath]::Words([int[]]@($tiles, $a, $b, (15 - $e), (1 -shl (14 - $e))), 128 + $table.Length + 4 * $t.Length)
        [Array]::Copy($table, 0, $r, 128, $table.Length)
        [Buffer]::BlockCopy($t, 0, $r, 128 + $table.Length, 4 * $t.Length)
        return $this.Data($r)
    }

    # ---- numbers about the model
    [double] Cal([string] $name) { return $this.Model.Top($name)[0] }
    [double] ScaleOf([string] $name) { return [PhoneMath]::Head * $this.Cal($name) / 32767 }
    [double] ScaleOf([string] $a, [string] $b) { return [PhoneMath]::Head * [Math]::Max($this.Cal($a), $this.Cal($b)) / 32767 }
    # Each line's largest value over many passages, with some room.
    [double[]] Peak([string] $name) {
        [double[]] $v = $this.Model.Top('peak ' + $name)
        [double[]] $r = [double[]]::new($v.Length)
        for ([int] $i = 0; $i -lt $v.Length; $i++) { $r[$i] = $v[$i] * 1.02 / [PhoneMath]::Head }
        return $r
    }
    [double[]] PartPeak([string] $name) { return [PhoneMath]::Part($this.Peak($name), $this.PartFrom, $this.PartCount) }
    # Steps (powers of two) of the values after GELU, between and after the residual layers, for each line. Neighbours less than 8 apart become one tensor.
    [double[][]] ResidualSteps([string] $n, [int] $lines, [bool] $down) {
        [double[]] $z = $null
        [double[]] $m = $null
        [double[]] $o = $null
        [double[]] $p = $null
        if ($lines -gt 1) {
            $z = $this.Peak($n + '.dconv.in')
            $m = $this.Peak($n + '.dconv.layers.1.0.in')
            $o = $this.Peak($n + '.dconv.out')
            if ($down) { $p = $this.Peak($n + '.conv.out') }
        } else {
            $z = $this.Model.Top($n + '.dconv.in')
            $m = $this.Model.Top($n + '.dconv.layers.1.0.in')
            $o = $this.Model.Top($n + '.dconv.out')
            if ($down) { $p = $this.Model.Top($n + '.conv.out') }
        }
        [double[][]] $a = [double[][]]::new(3)
        $z = [PhoneMath]::Powers($z)
        $a[0] = $z
        if ($down) { $a[0] = [PhoneMath]::Larger($z, [PhoneMath]::Powers([PhoneMath]::Over($p, 2))) }
        $m = [PhoneMath]::Powers($m)
        $a[1] = [PhoneMath]::Larger($m, $z)
        $a[2] = [PhoneMath]::Larger([PhoneMath]::Powers($o), $m)      # what a layer adds can take away most of what was there, and both must fit
        if ([PhoneMath]::Near($a[1], $a[2])) { $a[1] = [PhoneMath]::Larger($a[1], $a[2]); $a[2] = $a[1] }
        if ([PhoneMath]::Near($a[0], $a[1])) {
            [double[]] $both = [PhoneMath]::Larger($a[0], $a[1])
            $a[0] = $both
            if ([PhoneMath]::Same($a[1], $a[2])) { $a[2] = [PhoneMath]::Larger($both, $a[1]) }
            $a[1] = $both
        }
        return $a
    }
    static [int[]] Exponents([double[]] $v) {
        [int[]] $e = [int[]]::new($v.Length)
        for ([int] $i = 0; $i -lt $e.Length; $i++) { $e[$i] = [int]([Math]::Log2($v[$i]) + 12) }
        return $e
    }
    # The power of two that a residual layer's narrow values, or a layer's values before GELU, need.
    [int] Rise([double] $a, [double] $b) {
        [int] $e = 0
        while ([PhoneMath]::Head * [Math]::Max($a / 16, $b / 8) -gt [Math]::Pow(2, $e)) { $e++ }
        return $e
    }
    # Weights for twice the channels as values and gates, each with blocks of its own.
    static [PhoneCube] Halves([PhoneCube] $w, [int] $channels) {
        [int] $side = [PhoneMath]::Up($channels) * 32
        [PhoneCube] $c = [PhoneCube]::Create($w.Taps, $w.Ins, 2 * $side)
        for ([int] $i = 0; $i -lt $w.Taps * $w.Ins; $i++) {
            [Array]::Copy($w.Value, $i * $w.Outs, $c.Value, $i * $c.Outs, $channels)
            [Array]::Copy($w.Value, $i * $w.Outs + $channels, $c.Value, $i * $c.Outs + $side, $channels)
        }
        return $c
    }
    static [double[]] Halves([double[]] $b, [int] $channels) {
        [int] $side = [PhoneMath]::Up($channels) * 32
        [double[]] $c = [double[]]::new(2 * $side)
        [Array]::Copy($b, 0, $c, 0, $channels)
        [Array]::Copy($b, $channels, $c, $side, $channels)
        return $c
    }
    static [double[]] TimesEach([double[]] $a, [double[]] $b, [double] $over) {
        [double[]] $r = [double[]]::new($b.Length)
        for ([int] $i = 0; $i -lt $r.Length; $i++) { $r[$i] = $a[$i] * $b[$i] / $over }
        return $r
    }
    # Whether a matrix step since $first names two tiles in different pages of fast memory.
    [bool] Crossing([int] $first) {
        for ([int] $i = $first; $i -lt $this.Steps.Count; $i++) {
            [PhoneStep] $q = $this.Steps[$i]
            if ($q.Kind -ne 8) { continue }
            [string[]] $f = $this.Specs[$q.Kernel].Split(':', 5)
            [int] $row = [int]::Parse($f[0]) * 2048
            [int[]] $r = [PhoneNet]::Reach($f[4])
            for ([int] $t = 0; $t -lt $r.Length; $t++) {
                [long] $low = $q.Given[0] - [PhoneNet]::FastAt + [long]$r[$t] * $row
                [PhoneNet]::Must($low -ge 0, 'a matrix step before fast memory')
                if (($low -shr 22) -ne (($low + ($q.Given[4] + 1) * $row - 1) -shr 22)) { return $true }
            }
        }
        return $false
    }
}

# The layers, each cut into pieces that fit the phone's fast memory. A piece is copied in, worked on while the next one comes, and copied out.
class PhoneLayers {
    static [int] $RowTile = 24576              # a tile of the transformer: 12 blocks
    [PhoneNet] $Net
    [PhoneModel] $Model
    [int] $Pair                           # tensors of two heads at once in the transformer, if there is room
    [int] $Norms                          # layer norms so far; each keeps sums in its record, so neighbours take different ones
    [long] $Pcm
    [int] $PcmBytes
    [double] $PcmStep
    [double] $SoundStep

    static [PhoneLayers] Create([PhoneNet] $calls) {
        [PhoneLayers] $l = [PhoneLayers]::new()
        $l.Net = $calls
        $l.Model = $calls.Model
        return $l
    }
    static [int] LineTiles([int] $k) { return 512 -shr (2 * $k) }
    static [PhoneScale] Rows([double[]] $v, [int] $from, [int] $count) { return [PhoneScale]::Line([PhoneMath]::Part($v, $from, $count)) }

    # Two residual layers over $lines lines of $h tiles, $rows rows used in each. $z is in steps of $step, one for each line; $after: the steps after each layer.
    # A tensor is written anew where its steps change. Returns where the result is; its steps are $after2.
    [long] Residual([long] $z, [int] $channels, [int] $lines, [int] $h, [int] $rows, [string] $name, [double[]] $step, [double[]] $after1, [double[]] $after2, [int] $edge) {
        [PhoneNet] $s = $this.Net
        [int] $b = [PhoneMath]::Up($channels)
        [int] $tl = $lines * $h
        [int] $hc = $channels -shr 3
        [int] $hb = [PhoneMath]::Up($hc)
        [int] $size = $h * $b * 2048
        for ([int] $i = 0; $i -lt 2; $i++) {
            [string] $q = $name + '.dconv.layers.' + $i.ToString() + '.'
            [long] $x = $z
            [double[]] $sx = $step
            [double[]] $sy = $after1
            if ($i -eq 1) { $sy = $after2 }
            [bool] $same = [PhoneMath]::Same($sx, $sy)
            [long] $y = $x
            if (!$same) { $y = $s.Tensor($tl, $b, $edge, $edge) }
            [int] $e = $s.Rise($s.Cal($q + '1.out'), $s.Cal($q + '2.out'))
            [PhoneCube] $first = $this.Model.Mixer($q + '0')
            [double] $big = [PhoneMath]::Largest($first.Value)
            [double[]] $sn = $s.PartPeak($q + '0.out')
            for ([int] $l = 0; $l -lt $lines; $l++) { $sn[$l] = [Math]::Max([PhoneMath]::Power([PhoneMath]::Head * $sn[$l] / 32767), [PhoneMath]::Finest($sx[$l], $big)) }
            [double] $sw = [PhoneMath]::Head * $s.Cal($q + '3.out') / 32767
            [double] $sg = [Math]::Pow(2, $e - 12)
            [double] $si = [Math]::Pow(2, $e - 11)
            [long] $spot = $s.Pointer
            [long] $narrow = $s.Tensor($tl, $hb, 0, 0)
            [long] $wide = $s.Tensor($tl, 2 * $b, 0, 0)
            $s.Product($x, $b, $narrow, $tl, $first, $this.Model.W($q + '0.bias'), [PhoneScale]::Line($sx), [PhoneScale]::Line($sn), 'line:3:' + ($i + 1).ToString() + ':0')
            $s.Blank($narrow, $rows, $h, $hb, $lines)
            [PhoneConst] $con = $s.Const([PhoneMath]::Over($this.Model.W($q + '1.weight'), $si), [PhoneMath]::Over($this.Model.W($q + '1.bias'), $si), $hb)
            for ([int] $l = 0; $l -lt $lines; $l++) {
                [long] $a = $narrow + [long]$l * $h * $hb * 2048
                [PhoneSums] $m = $s.Moments($a, $h, $hb)
                $null = $s.ApplyNorm($a, $a, $h, $hb, $m.At, $m.Count, [double]$rows * $hc, 0.00001 / ($sn[$l] * $sn[$l]), $con, $null)
            }
            $s.Gelu($narrow, $tl * $hb, $e)
            $s.Product($narrow, $hb, $wide, $tl, [PhoneNet]::Halves($this.Model.Mixer($q + '3'), $channels), [PhoneNet]::Halves($this.Model.W($q + '3.bias'), $channels), [PhoneScale]::One($sg), [PhoneScale]::One($sw), [PhoneNet]::Plain)
            $s.Blank($wide, $rows, $h, 2 * $b, $lines)
            if (!$same) { for ([int] $l = 0; $l -lt $lines; $l++) { $s.ScaleAdd($x + [long]$l * $size, $x + [long]$l * $size, $y + [long]$l * $size, $h, $channels, $sx[$l] / $sy[$l], 0) } }
            $z = $y
            $step = $sy
            [double[]] $scale = $this.Model.W($q + '6.scale')
            [double[]] $w = $this.Model.W($q + '4.weight')
            [double[]] $o = $this.Model.W($q + '4.bias')
            [double] $top = $this.LargestTimes($q + '5.each', $scale, $channels)
            [PhoneConst] $gates = $s.Const([PhoneMath]::Times([PhoneMath]::Part($w, $channels, $channels), 4096), [PhoneMath]::Times([PhoneMath]::Part($o, $channels, $channels), 4096), $b)
            [System.Collections.Generic.Dictionary[double,PhoneConst]] $values = [System.Collections.Generic.Dictionary[double,PhoneConst]]::new()
            for ([int] $l = 0; $l -lt $lines; $l++) {
                [int] $ev = [PhoneLayers]::Lift($top, $sy[$l])
                [double] $t = $sy[$l] * [Math]::Pow(2, $ev)
                if (!$values.ContainsKey($t)) { $values.Add($t, $s.Const([PhoneNet]::TimesEach($w, $scale, $t), [PhoneNet]::TimesEach($o, $scale, $t), $b)) }
                [long] $a = $wide + 2 * [long]$l * $size
                [PhoneSums] $m = $s.Moments($a, $h, 2 * $b)
                [long] $r = $s.GateRecord($h, $b, $ev, -1)
                [double] $eps = 0.00001 / ($sw * $sw)
                $null = $s.Norm($m.At, $m.Count, [double]$rows * 2 * $channels, $eps, $values[$t], $b, $r + 384, 128, 512, $r + 4, $null)
                $null = $s.Norm($m.At, $m.Count, [double]$rows * 2 * $channels, $eps, $gates, $b, $r + 640, 128, 512, $r + 8, $null)
                $s.Gate($a, $y + [long]$l * $size, $r, $h, $b)
            }
            $s.Blank($y, $rows, $h, $b, $lines)      # the offsets land in the rows past the end too, and the next convolution would read them
            $s.Pointer = $spot
        }
        return $z
    }
    [double] LargestTimes([string] $name, [double[]] $scale, [int] $channels) {
        [double[]] $each = $this.Model.Top($name)
        [double] $top = 0
        for ([int] $c = 0; $c -lt $channels; $c++) { $top = [Math]::Max($top, $each[$c] * [Math]::Abs($scale[$c])) }
        return $top
    }
    static [int] Lift([double] $top, [double] $step) { return [int][Math]::Max(0.0, [Math]::Min(8.0, [Math]::Ceiling([Math]::Log2([PhoneMath]::Head * $top / (32767 * $step))))) }

    # A convolution to twice the channels, then the gate into $y; $sx and $sy for each line. $widths: the value half's largest for each line; $widest: x's largest step.
    [void] Rewrite([long] $x, [long] $y, [int] $channels, [int] $tiles, [PhoneCube] $w, [double[]] $b, [PhoneScale] $sx, [double[]] $sy, [string] $shape, [double[]] $widths, [double] $widest) {
        [PhoneNet] $s = $this.Net
        [int] $blocks = [PhoneMath]::Up($channels)
        [long] $wide = $s.Tensor($tiles, 2 * $blocks, 0, 0)
        [int] $lines = [Math]::Max($sx.Lines, $sy.Length)
        [double] $value = $w.Largest(0, $channels)
        [double] $gate = $w.Largest($channels, 2 * $channels) * $widest * 4096
        [int] $gx = 0
        while ($gate -gt 31 * [Math]::Pow(2, $gx)) { $gx++ }
        [int[]] $ev = [int[]]::new($lines)
        [int] $side = 32 * $blocks
        [double[]] $to = [double[]]::new($lines * 2 * $side)
        [bool] $same = $true
        for ([int] $l = 0; $l -lt $lines; $l++) {
            [double] $v = $sy[[Math]::Min($l, $sy.Length - 1)]
            [double] $need = [Math]::Max([PhoneMath]::Head * $widths[[Math]::Min($l, $widths.Length - 1)] / 32767, [PhoneMath]::Finest($sx.Largest($l), $value))
            $ev[$l] = [int][Math]::Max(0.0, [Math]::Min(12.0, [Math]::Ceiling([Math]::Log2($need / $v))))
            if ($ev[$l] -ne $ev[0]) { $same = $false }
            [Array]::Fill($to, $v * [Math]::Pow(2, $ev[$l]), 2 * $l * $side, $side)
            [Array]::Fill($to, [Math]::Pow(2, $gx - 12), (2 * $l + 1) * $side, $side)
        }
        $s.Product($x, $blocks, $wide, $tiles, [PhoneNet]::Halves($w, $channels), [PhoneNet]::Halves($b, $channels), $sx, [PhoneScale]::Table($to, $lines), $shape)
        [int] $h = [int][Math]::Floor([double]$tiles / $lines)
        if ($same) { $s.Gate($wide, $y, $s.GateRecord($tiles, $blocks, $ev[0], $gx), $tiles, $blocks); return }
        for ([int] $l = 0; $l -lt $lines; $l++) { $s.Gate($wide + 2 * [long]$l * $h * $blocks * 2048, $y + [long]$l * $h * $blocks * 2048, $s.GateRecord($h, $blocks, $ev[$l], $gx), $h, $blocks) }
    }

    # ---- the spectrum's branch, $g lines at a time
    [void] EncodeLines([int] $k, [int] $g) {
        [PhoneNet] $s = $this.Net
        [string] $n = 'encoder.' + $k.ToString()
        [string] $in = 'f' + $k.ToString()
        if ($k -eq 0) { $in = 'fin' }
        [int[]] $rings = @(524288, 1048576, 2097152, 2097152)
        [int[]] $holds = @(44, 66, 132, 132)
        [int] $h = 11
        [int] $c = 48 -shl $k
        [int] $b = [PhoneMath]::Up($c)
        [int] $bi = 1
        if ($k -gt 0) { $bi = [PhoneMath]::Up($c -shr 1) }
        [int] $lines = 512 -shr (2 * $k)
        [int] $size = $h * $b * 2048
        $s.Enter($n, $rings[$k], $holds[$k])
        [PhoneCube] $w = $this.Model.Mixer($n + '.conv')
        [double[]] $bias = $this.Model.W($n + '.conv.bias')
        [PhoneScale] $sx = $s.KeptScale[$in]
        [double[][]] $a = $s.ResidualSteps($n, $lines, $true)
        [int[]] $e = [PhoneNet]::Exponents($a[0])
        [double[]] $si = [PhoneMath]::Times($a[0], 2)
        [double[]] $so = [double[]]::new(1)
        $so[0] = $s.ScaleOf($n + '.out', 'decoder.' + (3 - $k).ToString() + '.in')
        [long] $done = $s.Result($lines * $h, $b)
        [long] $from = $s.Read($in)
        [double[]] $s0 = $null
        [double[]] $total = [double[]]::new($c)
        [double] $top = 0
        [long] $m = 0
        [long] $q = 0
        [int[]] $mask = [int[]]::new(32)
        [int[]] $places = [int[]]::new(64 * $lines)
        [int] $lb = $h * $bi * 2048
        [double[]] $taps = $null
        if ($k -eq 0) {
            $w.Ins = 32
            $w.Taps = 1
            for ([int] $i = 0; $i -lt $w.Value.Length; $i++) { $total[$i % $c] += $w.Value[$i] }
            for ([int] $i = 8; $i -lt 24; $i++) { $mask[$i] = -1 }
            $s0 = $s.Peak($n + '.conv.raw')
            [double] $big = [PhoneMath]::Largest($w.Value)
            for ([int] $l = 0; $l -lt $lines; $l++) { $s0[$l] = [Math]::Max([PhoneMath]::Power([PhoneMath]::Head * $s0[$l] / 32767), [PhoneMath]::Finest($sx.At($l, 0), $big)) }
            $top = [PhoneMath]::Largest($sx.Value)
            $m = $s.Data([byte[]]::new(512 * $lines))
            # Each line's place in the spectrum is added right after the gate.
            [double[]] $place = $this.Model.W('freq_emb.embedding.weight')
            $so = $s.Peak($n + '.end')
            for ([int] $l = 0; $l -lt $lines; $l++) { $so[$l] += [PhoneMath]::Largest([PhoneMath]::Part($place, 48 * $l, 48)) * 2 / [PhoneMath]::Head }
            $so = [PhoneMath]::Powers([PhoneMath]::Grouped($so, 4))
            for ([int] $l = 0; $l -lt $lines; $l++) { for ([int] $i = 0; $i -lt 48; $i++) { $places[64 * $l + $i] = [int][Math]::Round($place[48 * $l + $i] * 2 / $so[$l]) } }
            for ([int] $at = 0; $at -lt $lines; $at += 64) {      # the spectrum's mean and spread
                [long] $spot = $s.Pointer
                [long] $x = $s.Tensor(64 * $h, 1, 0, 0)
                $s.Copy($from + [long]$at * $h * 2048, $x, 64 * $h * 2048)
                for ([int] $l = $at; $l -lt $at + 64; $l++) {
                    [int] $d = [int][Math]::Log2($top / $sx.At($l, 0))
                    $s.Number(5, 'moments1', $x + [long]($l - $at) * $h * 2048, $m + $l * 512, $h, 0)
                    if ($d -ne 0) { $s.Number(9, 'shiftrecord', $m + $l * 512, $d, 2 * $d, 0) }
                }
                $s.Pointer = $spot
            }
        }
        elseif ($sx.Lines -gt 1) {
            $taps = [double[]]::new(8 * $lines)
            for ([int] $l = 0; $l -lt $lines; $l++) { for ([int] $i = 0; $i -lt 8; $i++) { $taps[8 * $l + $i] = $sx.Value[[Math]::Max(0, [Math]::Min($sx.Lines - 1, 4 * $l + $i - 2))] } }
        }
        else { $taps = [PhoneMath]::Full($lines, $sx.Value[0]) }
        [int] $bytes = $g * $h * 2048
        if ($k -gt 0) { $bytes = (4 * $g + 4) * $lb }
        [long[]] $xs = $s.Pairs($bytes)
        [long[]] $outs = $s.Pairs($g * $size)
        [double] $widest = [PhoneMath]::Largest($a[2])
        for ([int] $at = 0; $at -lt $lines; $at += $g) {
            $s.PartFrom = $at
            $s.PartCount = $g
            [int] $turn = [int]($at / $g) -band 1
            [long] $x = $xs[$turn]
            [long] $out = $outs[$turn]
            [int] $tl = $g * $h
            [long] $spot = $s.Pointer
            [long] $y = $s.Tensor($tl, $b, 1, 1)
            if ($k -eq 0) {
                $s.Copy($from + [long]$at * $h * 2048, $x, $g * $h * 2048)
                $s.Product($x, 1, $y, $tl, $w, [double[]]::new($c), [PhoneLayers]::Rows($sx.Value, $at, $g), [PhoneLayers]::Rows($s0, $at, $g), [PhoneNet]::Plain)
                for ([int] $i = 0; $i -lt $g; $i++) {
                    [int] $l = $at + $i
                    [long] $v = $y + [long]$i * $size
                    [PhoneConst] $con = $s.Const3([PhoneMath]::Full($c, $s0[$l] / $top / $si[$l]), [PhoneMath]::Over($bias, $si[$l]), [PhoneMath]::Over($total, $si[$l]), $b)
                    if ($l -eq 0) { $q = $s.ApplyNorm($v, $v, $h, $b, $m, $lines, 2752512, 0, $con, $mask) } else { $null = $s.ApplyNorm($v, $v, $h, $b, $q, 0, 2752512, 0, $con, $mask) }
                    $s.Kept['fstat'] = $q
                }
            }
            else {
                $s.Copy($from + (4 * [long]$at - 2) * $lb, $x, (4 * $g + 4) * $lb)
                [long[]] $callX = [long[]]::new($g)
                [long[]] $callY = [long[]]::new($g)
                for ([int] $i = 0; $i -lt $g; $i++) { $callX[$i] = 4 * [long]$i * $lb; $callY[$i] = [long]$i * $size }
                [int] $each = [int]($taps.Length / $lines)
                $s.Product($x + 3 * $lb, $bi, $y, $tl, $w, $bias, [PhoneScale]::Table([PhoneMath]::Part($taps, $at * $each, $g * $each), $g), [PhoneLayers]::Rows($si, $at, $g), 'image:8:1:11', $callX, $callY)
            }
            $s.Blank($y, [PhoneNet]::Frames, $h, $b, $g)
            $s.GeluLines($y, $g, $h * $b, $e, $at)
            $y = $this.Residual($y, $c, $g, $h, [PhoneNet]::Frames, $n, [PhoneMath]::Part($a[0], $at, $g), [PhoneMath]::Part($a[1], $at, $g), [PhoneMath]::Part($a[2], $at, $g), 1)
            if ($k -eq 0) {
                for ([int] $i = 0; $i -lt $g; $i++) {
                    for ([int] $j = 0; $j -lt $b; $j++) {
                        [int[]] $row = [int[]]::new(32)
                        [Array]::Copy($places, 64 * ($at + $i) + 32 * $j, $row, 0, 32)
                        $s.FillEach($out + ([long]$i * $h * $b + $j) * 2048, $h, $b * 2048, $row)
                    }
                }
            }
            else { $s.Fill($out, $tl * $b, 2048, 0) }
            [double[]] $to = $so
            if ($k -eq 0) { $to = [PhoneMath]::Part($so, $at, $g) }
            $this.Rewrite($y, $out, $c, $tl, $this.Model.Mixer($n + '.rewrite'), $this.Model.W($n + '.rewrite.bias'), [PhoneLayers]::Rows($a[2], $at, $g), $to, [PhoneNet]::Plain, $s.PartPeak($n + '.conv.value'), $widest)
            $s.Blank($out, [PhoneNet]::Frames, $h, $b, $g)
            $s.Copy($out, $done + [long]$at * $size, $g * $size)
            $s.Pointer = $spot
        }
        $s.Keep('f' + ($k + 1).ToString(), $done, [PhoneScale]::Line($so))
        $s.Leave()
    }
    # Each output line comes from two lines, so the last one done is carried to the next piece.
    [void] DecodeLines([int] $k, [int] $g) {
        [PhoneNet] $s = $this.Net
        [string] $n = 'decoder.' + $k.ToString()
        [int[]] $rings = @(1048576, 1310720, 1048576, 524288)
        [int[]] $holds = @(66, 66, 66, 44)
        [int] $h = 11
        [int] $c = 384 -shr $k
        [int] $b = [PhoneMath]::Up($c)
        [int] $lines = 8 -shl (2 * $k)
        [int] $co = 24
        if ($k -lt 3) { $co = $c -shr 1 }
        [int] $bo = [PhoneMath]::Up($co)
        [int] $size = $h * $b * 2048
        [int] $many = 4 * $lines
        [int] $osize = $h * $bo * 2048
        [string] $in = 'fd' + $k.ToString()
        [string] $skip = 'f' + (4 - $k).ToString()
        $s.Enter($n, $rings[$k], $holds[$k])
        [PhoneScale] $sx = $s.KeptScale[$in]
        [PhoneScale] $ss = $s.KeptScale[$skip]
        [long] $from = $s.Read($in)
        [long] $kept = $s.Read($skip)
        [double[]] $sm = [double[]]::new(1)
        $sm[0] = $s.ScaleOf($n + '.rewrite.in')
        if ($sx.Lines -gt 1 -and $ss.Lines -gt 1) { $sm = [PhoneMath]::Powers([PhoneMath]::Grouped($s.Peak($n + '.mid'), 4)) }
        [double[][]] $a = $s.ResidualSteps($n, $lines, $false)
        [double[]] $px = [PhoneLayers]::Edged($sx.Value, $lines)      # line l at l + 1
        [double[]] $ps = [PhoneLayers]::Edged($ss.Value, $lines)
        [double[]] $pm = [PhoneLayers]::Edged($sm, $lines)
        [double[]] $sp = [PhoneLayers]::Edged($a[2], $lines)
        [bool] $flat = $true
        for ([int] $l = 0; $l -lt $pm.Length; $l++) { if ($pm[$l] -ne $pm[0]) { $flat = $false } }
        [double] $widest = [PhoneMath]::Largest($pm)
        [PhoneCube] $w = $this.Model.Turned($n + '.conv_tr')
        [double[]] $bias = $this.Model.W($n + '.conv_tr.bias')
        [long] $done = $s.Result($many * $h, $bo)
        [double] $big = [PhoneMath]::Largest($w.Value)
        [double[]] $top = $s.Peak($n + '.conv_tr.kept')
        [double[]] $end = $s.Peak($n + '.out')
        [int[]] $e = [int[]]::new($many)
        [double[]] $so = [double[]]::new($many)
        for ([int] $i = 0; $i -lt $many; $i++) {
            [double] $v = $top[$i] / 16
            if ($k -lt 3) { $v = [Math]::Max($v, $end[$i] / 8) }
            [int] $l = ($i + 2) -shr 2
            $e[$i] = [int][Math]::Max([Math]::Ceiling([Math]::Log2([PhoneMath]::Head * $v)), [Math]::Ceiling([Math]::Log2($big * [Math]::Max($sp[$l], $sp[$l + 1]) / 31)) + 11)      # no finer than the matrix step can make
            $so[$i] = [Math]::Pow(2, $e[$i] - 11)
        }
        [long[]] $xs = [long[]]::new(4)
        $xs[0] = $s.Near(($g + 2) * $size)
        $xs[1] = $s.Near(($g + 2) * $size)
        if ($k -eq 0) { $xs[2] = $xs[0]; $xs[3] = $xs[1] } else { $xs[2] = $s.Near(($g + 2) * $size); $xs[3] = $s.Near(($g + 2) * $size) }
        [long[]] $outs = $s.Pairs((4 * $g + 2) * $osize)
        [long] $carry = $s.Near($size)
        $s.Fill($carry, $h * $b, 2048, 0)
        for ([int] $at = 0; $at -lt $lines; $at += $g) {
            $s.PartFrom = $at
            $s.PartCount = $g
            [int] $turn = [int]($at / $g) -band 1
            [long] $x = $xs[2 * $turn]
            [long] $sk = $xs[2 * $turn + 1]
            [long] $out = $outs[$turn]
            [int] $tl = $g * $h
            [int] $last = 0
            if ($at + $g -eq $lines) { $last = 1 }
            $s.Copy($from + ([long]$at - 1) * $size, $x, ($g + 2) * $size)
            $s.Copy($kept + ([long]$at - 1) * $size, $sk, ($g + 2) * $size)
            [long] $spot = $s.Pointer
            [long] $m = $s.Tensor(($g + 2) * $h, $b, 1, 1)
            [long] $y = $s.Tensor($tl, $b, $h, $h)
            [long] $spot2 = $s.Pointer
            if ($sx.Lines -gt 1) { for ([int] $i = 0; $i -lt $g + 2; $i++) { [long] $o = [long]$i * $size; $s.ScaleAdd($x + $o, $sk + $o, $m + $o, $h, $c, $px[$at + $i] / $pm[$at + $i], $ps[$at + $i] / $pm[$at + $i]) } }
            else { $s.ScaleAdd($x, $sk, $m, ($g + 2) * $h, $c, $sx.Value[0] / $sm[0], $ss.Value[0] / $sm[0]) }
            $s.Fill($y, $tl * $b, 2048, 0)
            [PhoneScale] $mid = [PhoneScale]::One($pm[0])
            if (!$flat) {
                [double[]] $t = [double[]]::new(9 * $g)
                for ([int] $i = 0; $i -lt $t.Length; $i++) { $t[$i] = $pm[$at + [int][Math]::Floor($i / 9.0) + [int][Math]::Floor(($i % 9) / 3.0)] }
                $mid = [PhoneScale]::Table($t, $g)
            }
            $this.Rewrite($m + $size, $y, $c, $tl, $this.Model.Mixer($n + '.rewrite'), $this.Model.W($n + '.rewrite.bias'), $mid, [PhoneMath]::Part($a[0], $at, $g), 'image:3:3:11', $s.PartPeak($n + '.conv.value'), $widest)
            $s.Pointer = $spot2
            $s.Blank($y, [PhoneNet]::Frames, $h, $b, $g)
            $y = $this.Residual($y, $c, $g, $h, [PhoneNet]::Frames, $n, [PhoneMath]::Part($a[0], $at, $g), [PhoneMath]::Part($a[1], $at, $g), [PhoneMath]::Part($a[2], $at, $g), $h)
            $s.Copy($carry, $y - $size, $size)
            $s.Copy($y + ($g - 1) * [long]$size, $carry, $size)
            [int] $first = [Math]::Max(0, 4 * $at - 2)
            [int] $count = 4 * ($at + $g) - 2 + 2 * $last - $first
            for ([int] $p = 0; $p -lt 4; $p++) {
                [int] $l0 = $at
                while (4 * $l0 + $p -lt 2) { $l0++ }
                [int] $l1 = $at + $g + $last
                while (4 * ($l1 - 1) + $p - 2 -ge $many) { $l1-- }
                [int] $ls = $l1 - $l0
                if ($ls -le 0) { continue }
                [double[]] $two = [double[]]::new(2 * $ls)
                [double[]] $to = [double[]]::new($ls)
                [long[]] $callX = [long[]]::new($ls)
                [long[]] $callY = [long[]]::new($ls)
                for ([int] $i = 0; $i -lt $ls; $i++) {
                    [int] $l = $l0 + $i
                    $two[2 * $i] = $sp[$l]
                    $two[2 * $i + 1] = $sp[$l + 1]
                    $to[$i] = $so[4 * $l + $p - 2]
                    $callX[$i] = [long]($l - 1 - $at) * $size
                    $callY[$i] = [long](4 * $l + $p - 2 - $first) * $osize
                }
                $s.Product($y, $b, $out, $ls * $h, [PhoneModel]::Places($w, $p + 4, $p), $bias, [PhoneScale]::Table($two, $ls), [PhoneScale]::Line($to), 'image:2:1:11', $callX, $callY)
            }
            $s.Blank($out, [PhoneNet]::Frames, $h, $bo, $count)
            if ($k -lt 3) { $s.GeluLines($out, $count, $h * $bo, $e, $first) }
            $s.Copy($out, $done + [long]$first * $osize, $count * $osize)
            $s.Pointer = $spot
        }
        if ($k -lt 3) { $s.Keep('fd' + ($k + 1).ToString(), $done, [PhoneScale]::Line([PhoneMath]::Over($so, 2))) } else { $s.Keep('fout', $done, [PhoneScale]::Line($so)) }
        $s.Leave()
    }
    static [double[]] Edged([double[]] $v, [int] $lines) {
        [double[]] $r = [double[]]::new($lines + 2)
        for ([int] $i = 0; $i -lt $r.Length; $i++) { $r[$i] = $v[[Math]::Min($v.Length - 1, [Math]::Max(0, [Math]::Min($lines - 1, $i - 1)))] }
        return $r
    }

    # ---- the transformer: rows in pieces of 7 tiles for everything that works row by row, one head at a time for attention
    [void] LayerNorm([long] $x, [long] $y, [int] $h, [double] $sx, [string] $n, [double] $sy) {
        [PhoneNet] $s = $this.Net
        [double[]] $g = [PhoneMath]::Over([PhoneMath]::Over($this.Model.W($n + '.weight'), 1024), $sy)
        [double[]] $o = [PhoneMath]::Over($this.Model.W($n + '.bias'), $sy)
        [int] $k = [int][Math]::Min([Math]::Min(14 - [Math]::Floor([Math]::Log2([PhoneMath]::Largest($g) * 1.0001)), 28 - [Math]::Floor([Math]::Log2([PhoneMath]::Largest($o) + 0.000000001))), 30.0)
        [PhoneNet]::Must($k -ge 1, 'a norm that needs too much')
        [double] $by = [Math]::Pow(2, $k)
        [int[]] $e = [PhoneNet]::Parts($h, 6900)
        for ([int] $i = 1; $i -lt $e.Length; $i++) {
            [int[]] $w = [int[]]::new(64 + 768)
            $w[0] = $e[$i] - $e[$i - 1]
            $w[1] = 12
            $w[2] = [BitConverter]::SingleToInt32Bits([float](1 / 384.0))
            $w[3] = [BitConverter]::SingleToInt32Bits([float](0.00001 / ($sx * $sx)))
            $w[4] = $k
            for ([int] $c = 0; $c -lt 384; $c++) {
                [int] $at = 64 + ($c -shr 5) * 64 + ($c -band 31)
                $w[$at] = [PhoneMath]::Pair([Math]::Max(-32768.0, [Math]::Min(32767.0, [Math]::Round($g[$c] * $by))))
                $w[$at + 32] = [int][Math]::Round($o[$c] * $by + $by / 2)
            }
            $this.Norms = ($this.Norms + 1) % 8
            [long] $r = $s.Small([PhoneMath]::Words($w, 0), $this.Norms)
            [long] $go = [long]$e[$i - 1] * [PhoneLayers]::RowTile
            $s.Call('layernorm', $x + $go, $y + $go, $r)
        }
    }
    # Norm and projection of a tensor into ordinary memory: each head's share by itself, two blocks wide. $steps: 8 for each part; $first: which part of the weights.
    [long[]] Project([long] $from, [int] $h, [double] $sx, [string] $norm, [double] $sn, [string] $at, [int] $first, [double[]] $steps) {
        [PhoneNet] $s = $this.Net
        [int] $n = 7
        [int] $t2 = [PhoneLayers]::RowTile
        [int] $heads = $steps.Length
        [long[]] $far = [long[]]::new($heads)
        for ([int] $g = 0; $g -lt $heads; $g++) { $far[$g] = $s.Far($h, 2) }
        [double[]] $p = $this.Model.W($at + '.in_proj_weight')
        [double[]] $pb = $this.Model.W($at + '.in_proj_bias')
        [PhoneCube] $w = [PhoneCube]::Create(1, 384, 64 * $heads)
        [double[]] $b = [double[]]::new(64 * $heads)
        [double[]] $st = [double[]]::new(64 * $heads)
        for ([int] $g = 0; $g -lt $heads; $g++) {
            for ([int] $i = 0; $i -lt 64; $i++) { $st[64 * $g + $i] = $steps[$g] }
            for ([int] $i = 0; $i -lt 48; $i++) {
                [int] $row = $first * 384 + 48 * $g + $i
                $b[64 * $g + $i] = $pb[$row]
                for ([int] $j = 0; $j -lt 384; $j++) { $w.Value[$j * $w.Outs + 64 * $g + $i] = $p[$row * 384 + $j] }
            }
        }
        [long] $spot = $s.Pointer
        [long[]] $xs = $s.Pairs($n * $t2)
        [long[]] $ys = $s.Pairs($n * 4096 * $heads)
        [long[]] $zs = $s.Pairs($n * $t2)
        for ([int] $t = 0; $t -lt $h; $t += $n) {
            [int] $turn = [int]($t / $n) -band 1
            [long] $x = $xs[$turn]
            [long] $y = $ys[$turn]
            [long] $z = $zs[$turn]
            $s.Copy($from + [long]$t * $t2, $x, $n * $t2)
            $this.LayerNorm($x, $z, $n, $sx, $norm, $sn)
            [long[]] $to = [long[]]::new(2 * $heads)
            [int[]] $gap = [int[]]::new(2 * $heads)
            for ([int] $j = 0; $j -lt 2 * $heads; $j++) { $to[$j] = $y + ($j -shr 1) * $n * 4096 + ($j -band 1) * 2048; $gap[$j] = 4096 }
            $s.Product($z, 12, $to, $gap, $n, $w, $b, [PhoneScale]::One($sn), [PhoneScale]::Table($st, 1), [PhoneNet]::Plain, $null, $null)
            for ([int] $j = 0; $j -lt $heads; $j++) { $s.Copy($y + $j * $n * 4096, $far[$j] + [long]$t * 4096, $n * 4096) }
        }
        $s.Pointer = $spot
        return $far
    }
    static [double[]] Together([double[]] $a, [double[]] $b) {
        [double[]] $r = [double[]]::new($a.Length + $b.Length)
        [Array]::Copy($a, 0, $r, 0, $a.Length)
        [Array]::Copy($b, 0, $r, $a.Length, $b.Length)
        return $r
    }
    [void] Attend([int] $k, [string] $which) {
        [PhoneNet] $s = $this.Net
        [int] $t2 = [PhoneLayers]::RowTile
        [int] $n = 7
        [bool] $sound = [string]::Equals($which, 't')
        [int] $rows = 2688
        [int] $h = 84
        [string] $other = 't'
        [string] $name = 'crosstransformer.layers.' + $k.ToString()
        if ($sound) { $rows = 1344; $h = 42; $other = 'f'; $name = 'crosstransformer.layers_t.' + $k.ToString() }
        [bool] $cross = $k % 2 -eq 1
        [string] $at = $name + '.self_attn'
        [string] $ln = $name + '.norm2'
        if ($cross) { $at = $name + '.cross_attn'; $ln = $name + '.norm3' }
        $s.Enter('ct' + $k.ToString() + $which, 1310720, 64, 1)
        [string] $in = $which + (5 + $k).ToString()
        [double] $sx = $s.KeptScale[$in].Value[0]
        [long] $x0 = $s.Read($in)
        [double] $sq = $s.ScaleOf($name + '.norm1.out')
        [int] $hk = $h
        [double[]] $qs = [PhoneMath]::Over([PhoneMath]::Times($this.Model.Top($at + '.heads.0'), [PhoneMath]::Head), 32767)
        [double[]] $ks = [PhoneMath]::Over([PhoneMath]::Times($this.Model.Top($at + '.heads.1'), [PhoneMath]::Head), 32767)
        [double[]] $vs = [PhoneMath]::Over([PhoneMath]::Times($this.Model.Top($at + '.heads.2'), [PhoneMath]::Head), 32767)
        [double[]] $scores = $this.Model.Top($at + '.heads.3')
        [long[]] $q = $null
        [long[]] $kv = $null
        [int] $kAt = 0
        if ($cross) {
            $hk = 126 - $h
            [string] $in2 = $other + (5 + $k).ToString()
            [long] $x2 = $s.Read($in2)
            $q = $this.Project($x0, $h, $sx, $name + '.norm1', $sq, $at, 0, $qs)
            $kv = $this.Project($x2, $hk, $s.KeptScale[$in2].Value[0], $name + '.norm2', $s.ScaleOf($name + '.norm2.out'), $at, 1, [PhoneLayers]::Together($ks, $vs))
        } else {
            $q = $this.Project($x0, $h, $sx, $name + '.norm1', $sq, $at, 0, [PhoneLayers]::Together([PhoneLayers]::Together($qs, $ks), $vs))
            $kv = $q
            $kAt = 8
        }
        [int] $setCount = $s.MostSets
        [int] $half = ($hk + 1) -shr 1
        $s.Layout(0, 2 * $half, $setCount)
        [long] $av = $s.Far($h, 16)
        [long[]] $turns = [long[]]::new(7 * $this.Pair)
        for ([int] $i = 0; $i -lt $this.Pair; $i++) {
            $turns[7 * $i] = $s.Near(4096 * $h)              # queries, keys and values as they come
            $turns[7 * $i + 1] = $s.Near(4096 * $hk)
            $turns[7 * $i + 2] = $s.Near(4096 * $hk)
            $turns[7 * $i + 3] = $s.Near(4096 * $h)          # the answer
            $turns[7 * $i + 4] = $s.Near(4096 * $h)          # queries, values and the answer on their sides
            $turns[7 * $i + 5] = $s.Near(4096 * $hk)
            $turns[7 * $i + 6] = $s.Near(4096 * $h)
        }
        [long] $lw = $s.Numbers([int[]]@(2, ($h * 2048), 4096, -2147450880))
        [long] $lp = $s.Numbers([int[]]@($hk, 2048, ($hk * 2048), 0))
        [long[]] $tiny = [long[]]::new($setCount)            # the second product's planes are small
        for ([int] $i = 0; $i -lt $setCount; $i++) { $tiny[$i] = $s.Near(49152) }
        # For each set of planes: two scores, two weights, two tables, then records: four sums, two shares, two sizes, two scales
        [long[]] $u = [long[]]::new(16 * $setCount)
        for ([int] $i = 0; $i -lt $setCount; $i++) {
            [int] $o = 16 * $i
            $u[$o] = $s.Near(2048 * $hk)
            $u[$o + 1] = $s.Near(2048 * $hk)
            $u[$o + 2] = $s.Near(8192)
            $u[$o + 3] = $s.Near(4096 * $hk)
            $u[$o + 4] = $s.Near(3072)
            $u[$o + 5] = $s.Near(3072)
            for ([int] $j = 6; $j -lt 12; $j++) { $u[$o + $j] = $s.Room(256) }
            for ([int] $j = 12; $j -lt 14; $j++) { $u[$o + $j] = $s.Data([PhoneMath]::Words([int[]]@($hk, [BitConverter]::SingleToInt32Bits([float]16384)), 256)) }
            for ([int] $j = 14; $j -lt 16; $j++) { $u[$o + $j] = $s.Data([PhoneMath]::Words([int[]]@(2, 8192, 4096, ($h * 2048)), 384)) }
        }
        [long] $tq = $s.Numbers([int[]]@($h, 2, 4096, 2048, 2048, ($h * 2048)))
        [long] $tv = $s.Numbers([int[]]@($hk, 2, 4096, 2048, 2048, ($hk * 2048)))
        [long] $tb = $s.Numbers([int[]]@(2, $h, ($h * 2048), 2048, 2048, 4096))
        [string] $keys = 'm2x1h2_line_1_1_0s' + ($s.Stride -shr 11).ToString()
        [string] $two = 'm' + $hk.ToString() + 'x1h2_line_1_1_0s4'
        $s.Specs[$two] = $hk.ToString() + ':1:2:8192:line:1:1:0'
        $s.Specs[$keys] = '2:1:2:' + $s.Stride.ToString() + ':line:1:1:0'
        for ([int] $g = 0; $g -lt 8; $g++) {
            [int] $o = 7 * ($g % $this.Pair)
            [long] $qt = $turns[$o + 4]
            [long] $vt = $turns[$o + 5]
            [long] $answer = $turns[$o + 6]
            $s.Copy($q[$g], $turns[$o], 4096 * $h)
            $s.Copy($kv[$kAt + $g], $turns[$o + 1], 4096 * $hk)
            $s.Copy($kv[$kAt + 8 + $g], $turns[$o + 2], 4096 * $hk)
            $s.Call('transpose', $turns[$o], $qt, $tq)
            $s.Call('transpose', $turns[$o + 2], $vt, $tv)
            [int] $down = 0
            [double] $m = 0
            [double] $lift = 0
            while ($true) {      # scores in steps of 2^down / 512, so that the largest fit
                $m = $qs[$g] * $ks[$g] / [Math]::Sqrt(48) / [Math]::Log(2) * 512 * 65536 / [Math]::Pow(2, $down)
                $lift = [Math]::Max(-6.0, [Math]::Min(7.0, [Math]::Floor(-[Math]::Log2($m))))
                if ($scores[$g] * 1.3 * 512 / [Math]::Pow(2, $down) -lt 32767 * $m * [Math]::Pow(2, $lift) -or $down -eq 2) { break }
                $down++
            }
            [int[]] $lifts = [int[]]::new(32)
            [Array]::Fill($lifts, [int]$lift)
            [long] $lv = $s.Numbers($lifts)
            [long[]] $rr = [long[]]::new(2)
            for ([int] $i = 0; $i -lt 2; $i++) {
                [int[]] $r = [int[]]::new(64)
                $r[0] = $half
                if ($i -eq 1) { $r[0] = $hk - $half }
                $r[1] = $s.Stride
                $r[2] = 4096
                $r[3] = 2048
                for ([int] $j = 32; $j -lt 64; $j++) { $r[$j] = [PhoneMath]::Pair([Math]::Min(32767.0, [Math]::Round($m * [Math]::Pow(2, $lift) * 32768))) }
                $rr[$i] = $s.Numbers($r)
            }
            [string] $soft = 'softmaxdown' + $down.ToString()
            for ([int] $row = 0; $row -lt $h; $row += 2) {
                [int] $set = ($row -shr 1) % $setCount
                [int] $v = 16 * $set
                [long] $w1 = $u[$v + 2]
                [long] $w2 = $u[$v + 3]
                for ([int] $i = 0; $i -lt 2; $i++) {
                    $s.Call('liveweights', $qt + ($row + $i) * 2048, $w1 + $i * 1024, $lw, $u[$v + 6 + $i])
                    $s.Call('livetables', $u[$v + 6 + $i], $u[$v + 4] + $i * 1536, $lv)
                }
                for ([int] $i = 0; $i -lt 2; $i++) {
                    [int] $from = $i * $half
                    [int] $count = $half
                    if ($i -eq 1) { $count = $hk - $half }
                    $s.Turn()
                    $s.Matrix($keys, $turns[$o + 1] + $from * 4096, $w1, $u[$v + 4], $count, $s.Planes)
                    for ([int] $j = 0; $j -lt 2; $j++) { $s.Call('joinscale', $s.Planes + $j * 2048, $u[$v + $j] + $from * 2048, $rr[$i]) }
                }
                for ([int] $i = 0; $i -lt 2; $i++) {
                    [long] $rec = $u[$v + 14 + $i]
                    $s.Call($soft, $u[$v + $i], $u[$v + $i], $u[$v + 12 + $i], $u[$v + 10 + $i])
                    $s.Call('sharenumbers', $u[$v + 10 + $i], $rec, 0)
                    $s.Call('liveweights', $u[$v + $i], $w2 + $i * 1024, $lp, $u[$v + 8 + $i])
                    $s.Call('livetables', $u[$v + 8 + $i], $u[$v + 5] + $i * 1536, $rec + 256)
                }
                $s.Matrix($two, $vt, $w2, $u[$v + 5], 2, $tiny[$set])
                for ([int] $i = 0; $i -lt 2; $i++) { $s.Call('joinscale', $tiny[$set] + $i * 2048, $answer + ($row + $i) * 2048, $u[$v + 14 + $i]) }
            }
            $s.Call('transpose', $answer, $turns[$o + 3], $tb)
            $s.Copy($turns[$o + 3], $av + [long]$g * $h * 4096, $h * 4096)
        }
        # The heads together, then what follows, row by row.
        $s.Layout(3145728, 48, 1)
        [double[]] $ow = $this.Model.W($at + '.out_proj.weight')
        [double] $sv = [PhoneMath]::Largest($vs)
        [PhoneCube] $w = [PhoneCube]::Create(1, 512, 384)
        for ([int] $g = 0; $g -lt 8; $g++) { [double] $ratio = $vs[$g] / $sv; for ([int] $i = 0; $i -lt 48; $i++) { for ([int] $c = 0; $c -lt 384; $c++) { $w.Value[(64 * $g + $i) * 384 + $c] = $ow[$c * 384 + 48 * $g + $i] * $ratio } } }
        [double] $so = $s.ScaleOf($at + '.out')
        [double] $sm = $s.ScaleOf($ln + '.in')
        [double] $sl = $s.ScaleOf($ln + '.out')
        [double] $sf = $s.ScaleOf($name + '.linear2.out')
        [double] $se = $s.ScaleOf($name + '.norm_out.in')
        [long] $f0 = $s.Far($h, 12)
        [int] $pieces = [int]($h / $n)
        [int] $records = 12 * [PhoneNet]::Workers
        [long] $sums = $s.Data([byte[]]::new($pieces * $records * 512))
        [long] $done = $s.Result($h, 12)
        [int] $e = $s.Rise($s.Cal($name + '.linear1.out'), 0)
        [double[]] $g1 = [PhoneMath]::Over([PhoneMath]::Times($this.Model.W($name + '.gamma_1.scale'), $so), $sm)
        [double[]] $g2 = [PhoneMath]::Over([PhoneMath]::Times($this.Model.W($name + '.gamma_2.scale'), $sf), $se)
        [PhoneCube] $up = $this.Model.Mixer($name + '.linear1')
        [PhoneCube] $back = $this.Model.Mixer($name + '.linear2')
        [long] $spot = $s.Pointer
        [long] $a16 = $s.Near($n * 32768)
        [long] $z16 = $s.Near($n * 32768)
        [long] $x = $s.Near($n * $t2)
        [long] $f = $s.Near($n * $t2)
        for ([int] $t = 0; $t -lt $h; $t += $n) {
            for ([int] $g = 0; $g -lt 8; $g++) { $s.Copy($av + ([long]$g * $h + $t) * 4096, $a16 + $g * $n * 4096, $n * 4096) }
            $s.Copy($x0 + [long]$t * $t2, $x, $n * $t2)
            [long] $spot2 = $s.Pointer
            [long] $attn = $s.Tensor($n, 12, 0, 0)
            for ([int] $g = 0; $g -lt 8; $g++) { for ([int] $i = 0; $i -lt $n; $i++) { $s.Copy($a16 + ($g * $n + $i) * 4096, $z16 + ($i * 8 + $g) * 4096, 4096) } }      # the product wants the heads side by side
            $s.Product($z16, 16, $attn, $n, $w, $this.Model.W($at + '.out_proj.bias'), [PhoneScale]::One($sv), [PhoneScale]::One($so), [PhoneNet]::Plain)
            [long] $mid = $s.Tensor($n, 12, 0, 0)
            $s.ScaleAdd($attn, $x, $mid, $n, 384, $g1, [PhoneMath]::Full(1, $sx / $sm))
            $this.LayerNorm($mid, $attn, $n, $sm, $ln, $sl)
            [long] $f1 = $s.Tensor($n, 48, 0, 0)
            $s.Product($attn, 12, $f1, $n, $up, $this.Model.W($name + '.linear1.bias'), [PhoneScale]::One($sl), [PhoneScale]::One([Math]::Pow(2, $e - 11)), [PhoneNet]::Plain)
            $s.Gelu($f1, $n * 48, $e)
            $s.Product($f1, 48, $f, $n, $back, $this.Model.W($name + '.linear2.bias'), [PhoneScale]::One([Math]::Pow(2, $e - 12)), [PhoneScale]::One($sf), [PhoneNet]::Plain)
            $s.ScaleAdd($f, $mid, $f, $n, 384, $g2, [PhoneMath]::Full(1, $sm / $se))
            $s.Pointer = $spot2
            $s.Moment($f, $sums + [int]($t / $n) * $records * 512, $n, 12)
            $s.Copy($f, $f0 + [long]$t * $t2, $n * $t2)
        }
        $s.Pointer = $spot
        [double] $sn = $s.ScaleOf($name + '.norm_out.out')
        [long] $rec2 = $s.Data([PhoneMath]::Words([int[]]@($n, 12, 0), 6272))
        [PhoneConst] $con = $s.Const([PhoneMath]::Over($this.Model.W($name + '.norm_out.weight'), $sn), [PhoneMath]::Over($this.Model.W($name + '.norm_out.bias'), $sn), 12)
        $null = $s.Norm($sums, $pieces * $records, [double]$rows * 384, 0.00001 / ($se * $se), $con, 12, $rec2 + 128, 256, 512, $rec2 + 8, $null)
        [long[]] $fs = $s.Pairs($n * $t2)
        for ([int] $t = 0; $t -lt $h; $t += $n) {
            [long] $p = $fs[[int]($t / $n) -band 1]
            $s.Copy($f0 + [long]$t * $t2, $p, $n * $t2)
            $s.Adds($p, $p, $rec2, $p, $n, 12)
            $s.Copy($p, $done + [long]$t * $t2, $n * $t2)
        }
        $s.Keep($which + (6 + $k).ToString(), $done, [PhoneScale]::One($sn))
        $s.Leave()
    }

    # ---- the sound's branch. A norm covers the whole length, so the narrow tensor stays; the wide one is made twice, for its sums and for its gate, and is never kept.
    [long] Record([int] $tiles, [int] $blocks) { return $this.Net.Data([PhoneMath]::Words([int[]]@($tiles, $blocks, 0), 128 + 512 * $blocks)) }
    # $y: ordinary memory, a blank tile at each end. $n tiles at a time where the wide tensor is made, $m where the narrow one is.
    [void] Residuals([long] $y, [int] $tl, [int] $rows, [int] $c, [string] $name, [double] $step, [double] $after1, [double] $after2, [int] $n, [int] $m) {
        [PhoneNet] $s = $this.Net
        [int] $b = [PhoneMath]::Up($c)
        [int] $hc = $c -shr 3
        [int] $hb = [PhoneMath]::Up($hc)
        [int] $tb = $b * 2048
        [int] $nb = $hb * 2048
        [int] $w4 = [PhoneNet]::Workers
        [int] $pm = [int][Math]::Ceiling([double]$tl / $m)
        [int] $pn = [int][Math]::Ceiling([double]$tl / $n)
        [int] $lastN = $tl - ($pn - 1) * $n
        [long] $top0 = $s.Pointer
        for ([int] $i = 0; $i -lt 2; $i++) {
            [string] $q = $name + '.dconv.layers.' + $i.ToString() + '.'
            [double] $sx = $step
            [double] $sy = $after1
            if ($i -eq 1) { $sy = $after2 }
            $s.Pointer = $top0
            [int] $e = $s.Rise($s.Cal($q + '1.out'), $s.Cal($q + '2.out'))
            [double] $sn = [PhoneMath]::Head * $s.Cal($q + '0.out') / 32767
            [double] $sw = [PhoneMath]::Head * $s.Cal($q + '3.out') / 32767
            [double] $sg = [Math]::Pow(2, $e - 12)
            [double] $si = [Math]::Pow(2, $e - 11)
            [long] $narrow = $s.Near($tl * $nb)
            [long] $m1 = $s.Data([byte[]]::new($pm * $hb * 512 * $w4))
            [long] $m2 = $s.Data([byte[]]::new($pn * 2 * $b * 512 * $w4))
            [PhoneCube] $first = $this.Model.Mixer($q + '0')
            [long] $spot = $s.Pointer
            [long[]] $xs = $s.Pairs(($m + 2) * $tb)
            for ([int] $p = 0; $p -lt $pm; $p++) {
                [int] $t = $p * $m
                [int] $count = [Math]::Min($m, $tl - $t)
                [long] $x = $xs[$p -band 1]
                [long] $a = $narrow + [long]$t * $nb
                $s.Copy($y + ([long]$t - 1) * $tb, $x, ($count + 2) * $tb)
                $s.Product($x + $tb, $b, $a, $count, $first, $this.Model.W($q + '0.bias'), [PhoneScale]::One($sx), [PhoneScale]::One($sn), 'line:3:' + ($i + 1).ToString() + ':0')
                $s.EndBlank($a, $t, $count, $rows, $hb)
                $s.Moment($a, $m1 + $p * $hb * 512 * $w4, $count, $hb)
            }
            $s.Pointer = $spot
            [PhoneConst] $con = $s.Const([PhoneMath]::Over($this.Model.W($q + '1.weight'), $si), [PhoneMath]::Over($this.Model.W($q + '1.bias'), $si), $hb)
            [long[]] $rr = [long[]]::new(2)
            for ([int] $j = 0; $j -lt 2; $j++) {
                [int] $count = $n
                if ($j -eq 1) { $count = $lastN; if ($lastN -eq $n) { $rr[1] = $rr[0]; break } }
                $rr[$j] = $this.Record($count, $hb)
                $null = $s.Norm($m1, $pm * $hb * $w4, [double]$rows * $hc, 0.00001 / ($sn * $sn), $con, $hb, $rr[$j] + 128, 256, 512, $rr[$j] + 8, $null)
            }
            [PhoneCube] $w2 = [PhoneNet]::Halves($this.Model.Mixer($q + '3'), $c)
            [double[]] $b2 = [PhoneNet]::Halves($this.Model.W($q + '3.bias'), $c)
            [long] $wide = $s.Near($n * 2 * $tb)
            for ([int] $p = 0; $p -lt $pn; $p++) {
                [int] $t = $p * $n
                [int] $count = [Math]::Min($n, $tl - $t)
                [long] $a = $narrow + [long]$t * $nb
                [long] $rec = $rr[0]
                if ($count -ne $n) { $rec = $rr[1] }
                $s.Adds($a, $a, $rec, $a, $count, $hb)
                $s.Gelu($a, $count * $hb, $e)
                $s.Product($a, $hb, $wide, $count, $w2, $b2, [PhoneScale]::One($sg), [PhoneScale]::One($sw), [PhoneNet]::Plain)
                $s.EndBlank($wide, $t, $count, $rows, 2 * $b)
                $s.Moment($wide, $m2 + $p * 2 * $b * 512 * $w4, $count, 2 * $b)
            }
            [double[]] $scale = $this.Model.W($q + '6.scale')
            [double[]] $w = $this.Model.W($q + '4.weight')
            [double[]] $o = $this.Model.W($q + '4.bias')
            [int] $ev = [PhoneLayers]::Lift($this.LargestTimes($q + '5.each', $scale, $c), $sy)
            [double] $st = $sy * [Math]::Pow(2, $ev)
            [PhoneConst] $gates = $s.Const([PhoneMath]::Times([PhoneMath]::Part($w, $c, $c), 4096), [PhoneMath]::Times([PhoneMath]::Part($o, $c, $c), 4096), $b)
            [PhoneConst] $values = $s.Const([PhoneNet]::TimesEach($w, $scale, $st), [PhoneNet]::TimesEach($o, $scale, $st), $b)
            [long[]] $gate = [long[]]::new(2)
            $gate[0] = $s.GateRecord($n, $b, $ev, -1)
            $gate[1] = $gate[0]
            if ($lastN -ne $n) { $gate[1] = $s.GateRecord($lastN, $b, $ev, -1) }
            for ([int] $j = 0; $j -lt 2; $j++) {
                if ($j -eq 1 -and $lastN -eq $n) { break }
                [long] $r = $gate[$j]
                [double] $eps = 0.00001 / ($sw * $sw)
                $null = $s.Norm($m2, $pn * 2 * $b * $w4, [double]$rows * 2 * $c, $eps, $values, $b, $r + 384, 128, 512, $r + 4, $null)
                $null = $s.Norm($m2, $pn * 2 * $b * $w4, [double]$rows * 2 * $c, $eps, $gates, $b, $r + 640, 128, 512, $r + 8, $null)
            }
            [long[]] $ys = $s.Pairs($n * $tb)
            for ([int] $p = 0; $p -lt $pn; $p++) {
                [int] $t = $p * $n
                [int] $count = [Math]::Min($n, $tl - $t)
                [long] $z = $ys[$p -band 1]
                $s.Copy($y + [long]$t * $tb, $z, $count * $tb)
                $s.Product($narrow + [long]$t * $nb, $hb, $wide, $count, $w2, $b2, [PhoneScale]::One($sg), [PhoneScale]::One($sw), [PhoneNet]::Plain)
                $s.EndBlank($wide, $t, $count, $rows, 2 * $b)
                if ($sx -ne $sy) { $s.ScaleAdd($z, $z, $z, $count, $c, $sx / $sy, 0) }
                [long] $rec = $gate[0]
                if ($count -ne $n) { $rec = $gate[1] }
                $s.Gate($wide, $z, $rec, $count, $b)
                $s.EndBlank($z, $t, $count, $rows, $b)
                $s.Copy($z, $y + [long]$t * $tb, $count * $tb)
            }
            $step = $sy
        }
        $s.Pointer = $top0
    }
    # The convolution to twice the channels and its gate. $skip: another tensor in steps of $ss to add first, for a sum in steps of $sm; 0 for none.
    [void] LastGate([string] $name, [long] $y, [long] $done, [int] $c, [int] $tl, [int] $rows, [int] $n, [double] $sx, [double] $so, [string] $shape, [int] $halo, [long] $skip, [double] $ss, [double] $sm) {
        [PhoneNet] $s = $this.Net
        [int] $b = [PhoneMath]::Up($c)
        [int] $tb = $b * 2048
        [long] $spot = $s.Pointer
        [long[]] $xs = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { if (($i -band 1) -eq 0 -or $skip -ne 0) { $xs[$i] = $s.Near(($n + 2 * $halo) * $tb) } }
        [long[]] $outs = $s.Pairs($n * $tb)
        [double] $step = $sx
        if ($skip -ne 0) { $step = $sm }
        [double[]] $to = [PhoneMath]::Full(1, $so)
        [double[]] $widest = [PhoneMath]::Full(1, [PhoneMath]::Largest([PhoneMath]::Part($this.Model.Top($name + '.rewrite.each'), 0, $c)))
        [PhoneCube] $w = $this.Model.Mixer($name + '.rewrite')
        for ([int] $t = 0; $t -lt $tl; $t += $n) {
            [int] $count = [Math]::Min($n, $tl - $t)
            [int] $turn = [int]($t / $n) -band 1
            [long] $x = $xs[2 * $turn]
            [long] $out = $outs[$turn]
            [int] $bytes = ($count + 2 * $halo) * $tb
            $s.Copy($y + ([long]$t - $halo) * $tb, $x, $bytes)
            if ($skip -ne 0) {
                $s.Copy($skip + ([long]$t - $halo) * $tb, $xs[2 * $turn + 1], $bytes)
                $s.ScaleAdd($x, $xs[2 * $turn + 1], $x, $count + 2 * $halo, $c, $sx / $sm, $ss / $sm)
            }
            [long] $spot2 = $s.Pointer
            $s.Fill($out, $count * $b, 2048, 0)
            $this.Rewrite($x + $halo * $tb, $out, $c, $count, $w, $this.Model.W($name + '.rewrite.bias'), [PhoneScale]::One($step), $to, $shape, $widest, $step)
            $s.Pointer = $spot2
            $s.EndBlank($out, $t, $count, $rows, $b)
            $s.Copy($out, $done + [long]$t * $tb, $count * $tb)
        }
        $s.Pointer = $spot
    }
    [void] EncodeSound([int] $k) {
        [PhoneNet] $s = $this.Net
        [string] $n = 'tencoder.' + $k.ToString()
        [string] $in = 't' + $k.ToString()
        if ($k -eq 0) { $in = 'tin' }
        [int[]] $lengths = @(343980, 85995, 21499, 5375)
        [int[]] $rings = @(131072, 524288, 1572864, 3145728)
        [int[]] $wides = @(16, 24, 16, 8)
        [int[]] $narrows = @(96, 48, 24, 8)
        [int[]] $holds = @(8, 24, 24, 48)
        [int] $size = $wides[$k]
        [int] $c = 48 -shl $k
        [int] $ci = $c -shr 1
        [int] $b = [PhoneMath]::Up($c)
        [int] $bi = 1
        if ($k -gt 0) { $bi = [PhoneMath]::Up($ci) }
        [int] $rows = ($lengths[$k] + 3) -shr 2
        [int] $ti = [PhoneMath]::Up($lengths[$k])
        [int] $tl = [PhoneMath]::Up($rows)
        [int] $tb = $b * 2048
        $s.Enter($n, $rings[$k], $holds[$k])
        [double] $sx = $s.KeptScale[$in].Value[0]
        [double[]] $bias = $this.Model.W($n + '.conv.bias')
        [PhoneCube] $w = $this.Model.Mixer($n + '.conv')
        [double[][]] $a = $s.ResidualSteps($n, 1, $true)
        [int] $e = [PhoneNet]::Exponents($a[0])[0]
        [double] $si = [Math]::Pow(2, $e - 11)
        [long] $y0 = $s.Far($tl, $b, 1, 1)
        [long] $from = $s.Read($in)
        [PhoneCube] $wk = $null
        [int[]] $mask = [int[]]::new(32)
        [PhoneConst] $con = $null
        [double] $s0 = 0
        [long] $m = 0
        [long] $q = 0
        [int] $pieces = [int][Math]::Ceiling($tl / 128.0)
        if ($k -eq 0) {
            $wk = [PhoneCube]::Create(1, 32, $c)
            [double[]] $total = [double[]]::new($c)
            for ([int] $side = 0; $side -lt 2; $side++) {
                for ([int] $j = 0; $j -lt 8; $j++) {
                    [int] $v = 8 * $side + 4 * (($j -shr 1) -band 1) + 2 * ($j -shr 2) + ($j -band 1)
                    if ($j -ge 2 -and $j -lt 6) { $mask[$v] = -1 }
                    for ([int] $o = 0; $o -lt $c; $o++) { [double] $weight = $w.Value[($j * 2 + $side) * $c + $o]; $wk.Value[$v * $c + $o] = $weight; $total[$o] += $weight }
                }
            }
            $s0 = [PhoneMath]::Head * ([PhoneMath]::Largest($this.Model.Top($n + '.conv.each')) + [PhoneMath]::Largest($bias)) * $this.Model.Top('mix.stat.1')[0] / 32767
            [int] $records = 512 * [PhoneNet]::Workers
            $m = $s.Data([byte[]]::new($pieces * $records))
            [long] $spot0 = $s.Pointer
            [long[]] $ins = $s.Pairs(262144)
            for ([int] $p = 0; $p -lt $pieces; $p++) {
                [int] $count = [Math]::Min(128, $tl - 128 * $p)
                $s.Copy($from + [long]$p * 262144, $ins[$p -band 1], $count * 2048)
                $s.Moment($ins[$p -band 1], $m + $p * $records, $count, 1)
            }
            $s.Pointer = $spot0
            $con = $s.Const3([PhoneMath]::Full($c, $s0 / $sx / $si), [PhoneMath]::Over($bias, $si), [PhoneMath]::Over($total, $si), $b)
        }
        else { $wk = [PhoneModel]::Phases($w, $ci, $bi) }
        [long] $spot = $s.Pointer
        [int] $bytes = $size * 2048
        if ($k -gt 0) { $bytes = (4 * $size + 8) * $bi * 2048 }
        [long[]] $xs = $s.Pairs($bytes)
        [long[]] $ys = $s.Pairs($size * $tb)
        [long] $phases = 0
        if ($k -gt 0) { $phases = $s.Near(($size + 1) * 4 * $bi * 2048) }
        for ([int] $t = 0; $t -lt $tl; $t += $size) {
            [int] $count = [Math]::Min($size, $tl - $t)
            [int] $turn = [int]($t / $size) -band 1
            [long] $x = $xs[$turn]
            [long] $y = $ys[$turn]
            if ($k -eq 0) {
                $s.Copy($from + [long]$t * 2048, $x, $count * 2048)
                $s.Product($x, 1, $y, $count, $wk, [double[]]::new($c), [PhoneScale]::One($sx), [PhoneScale]::One($s0), [PhoneNet]::Plain)
                [long] $r = $this.Record($count, $b)
                if ($q -eq 0) { $q = $s.Norm($m, $pieces * [PhoneNet]::Workers, 687960, 0, $con, $b, $r + 128, 256, 512, $r + 8, $mask) } else { $null = $s.Norm($q, 0, 687960, 0, $con, $b, $r + 128, 256, 512, $r + 8, $mask) }
                $s.Kept['tstat'] = $q
                $s.Adds($y, $y, $r, $y, $count, $b)
            }
            else {
                [int] $tiles = [Math]::Min(4 * $count + 8, $ti + 9 - 4 * $t)
                $s.Copy($from + (4 * [long]$t - 1) * $bi * 2048, $x, $tiles * $bi * 2048)
                for ([int] $j = 0; $j -lt $bi; $j++) { $s.Call('splitphases', $x + ($bi + $j) * 2048, $phases + $j * 2048, $s.Numbers([int[]]@(($count + 1), ($bi * 2048), (4 * $bi * 2048), ($bi * 2048)))) }
                $s.Product($phases, 4 * $bi, $y, $count, $wk, $bias, [PhoneScale]::One($sx), [PhoneScale]::One($si), 'line:2:1:0')
            }
            $s.EndBlank($y, $t, $count, $rows, $b)
            $s.Gelu($y, $count * $b, $e)
            $s.Copy($y, $y0 + [long]$t * $tb, $count * $tb)
        }
        $s.Pointer = $spot
        $this.Residuals($y0, $tl, $rows, $c, $n, $a[0][0], $a[1][0], $a[2][0], $size, $narrows[$k])
        [double] $so = $s.ScaleOf($n + '.out', 'tdecoder.' + (3 - $k).ToString() + '.in')
        [long] $done = $s.Result($tl, $b)
        $this.LastGate($n, $y0, $done, $c, $tl, $rows, $size, $a[2][0], $so, [PhoneNet]::Plain, 0, 0, 0, 0)
        $s.Keep('t' + ($k + 1).ToString(), $done, [PhoneScale]::One($so))
        $s.Leave()
    }
    [void] DecodeSound([int] $k) {
        [PhoneNet] $s = $this.Net
        [string] $n = 'tdecoder.' + $k.ToString()
        [int[]] $lengths = @(1344, 5375, 21499, 85995, 343980)
        [int[]] $rings = @(3145728, 1572864, 524288, 131072)
        [int[]] $wides = @(8, 16, 24, 16)
        [int[]] $narrows = @(8, 24, 48, 96)
        [int[]] $holds = @(48, 24, 24, 8)
        [int] $size = $wides[$k]
        [int] $c = 384 -shr $k
        [int] $b = [PhoneMath]::Up($c)
        [int] $rows = $lengths[$k]
        [int] $co = 12
        if ($k -lt 3) { $co = $c -shr 1 }
        [int] $bo = [PhoneMath]::Up($co)
        [int] $tl = [PhoneMath]::Up($rows)
        [int] $tb = $b * 2048
        [string] $in = 'td' + $k.ToString()
        [string] $skip = 't' + (4 - $k).ToString()
        $s.Enter($n, $rings[$k], $holds[$k])
        [long] $from = $s.Read($in)
        [long] $kept = $s.Read($skip)
        [double[][]] $a = $s.ResidualSteps($n, 1, $false)
        [long] $y0 = $s.Far($tl, $b, 1, 1)
        $this.LastGate($n, $from, $y0, $c, $tl, $rows, $size, $s.KeptScale[$in].Value[0], $a[0][0], 'line:3:1:0', 1, $kept, $s.KeptScale[$skip].Value[0], $s.ScaleOf($n + '.rewrite.in'))
        $this.Residuals($y0, $tl, $rows, $c, $n, $a[0][0], $a[1][0], $a[2][0], $size, $narrows[$k])
        [PhoneCube] $w = $this.Model.Turned($n + '.conv_tr')
        [double[]] $bias = $this.Model.W($n + '.conv_tr.bias')
        [int] $h2 = [PhoneMath]::Up($rows + 1)
        [int] $e = 0
        [double] $so = 0
        [int] $o = 2
        [int] $side = 1                   # outputs of one phase
        if ($k -lt 3) {
            $e = $s.Rise($s.Cal($n + '.conv_tr.out'), $s.Cal($n + '.out'))
            $so = [Math]::Pow(2, $e - 11)
            $o = 4 * $bo
            $side = 32 * $bo
        }
        else { $so = [PhoneMath]::Head * $s.Cal($n + '.out') / 32767 }
        # Four rows come out of one: as phases side by side, or, at the end, four neighbours for each of the twelve signals.
        [PhoneCube] $wt = [PhoneCube]::Create(2, $c, 32 * $o)
        [double[]] $bb = [double[]]::new(32 * $o)
        for ([int] $p = 0; $p -lt 4; $p++) {
            for ([int] $v = 0; $v -lt $co; $v++) {
                [int] $to = $p * $side + $v
                if ($k -eq 3) { $to = 4 * $v + $p }
                $bb[$to] = $bias[$v]
                for ([int] $j = 0; $j -lt $c; $j++) {
                    $wt.Value[$j * $wt.Outs + $to] = $w.Value[(($p + 4) * $c + $j) * $co + $v]
                    $wt.Value[($c + $j) * $wt.Outs + $to] = $w.Value[($p * $c + $j) * $co + $v]
                }
            }
        }
        [long] $done = 0
        if ($k -lt 3) { $done = $s.Result(4 * $h2, $bo) } else { $done = $s.Result($h2, 2) }
        [int] $ob = $o * 2048
        [long[]] $ys = $s.Pairs(($size + 2) * $tb)
        [long[]] $outs = $s.Pairs(($size + 2) * $ob)
        [long] $ph = $s.Near(($size + 1) * $ob)      # phases become rows two rows early, so the last two of a piece come from the next tile
        for ([int] $t = 0; $t -lt $h2; $t += $size) {
            [int] $count = [Math]::Min($size, $h2 - $t)
            [int] $turn = [int]($t / $size) -band 1
            [long] $y = $ys[$turn]
            [long] $out = $outs[$turn] + $ob
            [int] $d = $count
            [long] $to2 = $out
            if ($k -lt 3) { $d = [Math]::Min($count + 1, $h2 - $t); $to2 = $ph }
            $s.Copy($y0 + ([long]$t - 1) * $tb, $y, [Math]::Min($d + 1, $tl + 2 - $t) * $tb)
            $s.Product($y + $tb, $b, $to2, $d, $wt, $bb, [PhoneScale]::One($a[2][0]), [PhoneScale]::One($so), 'line:2:1:1')
            if ($k -lt 3) {
                for ([int] $j = 0; $j -lt $bo; $j++) { $s.Call('joinphases', $ph + $j * 2048, $out + $j * 2048, $s.Numbers([int[]]@($d, (4 * $bo * 2048), ($bo * 2048), ($bo * 2048)))) }
                $s.EndBlank($out, 4 * $t, 4 * $count, $lengths[$k + 1], $bo)
                $s.Gelu($out, 4 * $count * $bo, $e)
            }
            $s.Copy($out, $done + [long]$t * $ob, $count * $ob)
        }
        if ($k -lt 3) { $s.Keep('td' + ($k + 1).ToString(), $done, [PhoneScale]::One($so / 2)) } else { $s.Keep('tout', $done, [PhoneScale]::One($so)) }
        $s.Leave()
    }

    # ---- sound in and out, and the two turns around the transformer
    static [byte[]] Padded([short[]] $sound, [int] $from, [int] $before, [int] $after, [int] $mirror) {      # 64 empty samples, the piece with mirrored ends, more empty samples
        [short[]] $r = [short[]]::new(64 + $before + 343980 + $mirror + $after)
        [Array]::Copy($sound, $from, $r, 64 + $before, 343980)
        for ([int] $i = 1; $i -le $before; $i++) { $r[64 + $before - $i] = $sound[$from + $i] }
        for ([int] $i = 1; $i -le $mirror; $i++) { $r[64 + $before + 343979 + $i] = $sound[$from + 343979 - $i] }
        [byte[]] $raw = [byte[]]::new(2 * $r.Length)
        [Buffer]::BlockCopy($r, 0, $raw, 0, $raw.Length)
        return $raw
    }
    [void] CopyIn([long] $a, [long] $to, [int] $bytes) { $this.Net.Copy($a, $to, $bytes + (128 - $bytes % 128) % 128) }
    # $sound: the left and then the right samples of a piece.
    [void] Front([short[]] $sound) {
        [PhoneNet] $s = $this.Net
        [int] $n = 128
        [int] $h = 11
        $s.Enter('front', 0, 1)
        $this.SoundStep = [PhoneMath]::Head * $s.Cal('mix') / 32767
        [int] $tl = 2688
        [long[]] $framed = [long[]]::new(2)
        [long[]] $plain = [long[]]::new(2)
        for ([int] $c = 0; $c -lt 2; $c++) { $framed[$c] = $s.Data([PhoneLayers]::Padded($sound, 343980 * $c, 1536, 20480, 1620)) }
        for ([int] $c = 0; $c -lt 2; $c++) { $plain[$c] = $s.Data([PhoneLayers]::Padded($sound, 343980 * $c, 0, 4608, 0)) }
        [long] $to = $s.Result($tl, 1)
        [long] $f = $s.Result(512 * $h, 1)
        [double[]] $sf = $s.Peak('mag')
        [double[]] $gain = [double[]]::new(512)
        for ([int] $l = 0; $l -lt 512; $l++) {
            $sf[$l] = [PhoneMath]::Power([Math]::Max([PhoneMath]::Head * $sf[$l] / 32767, 32 * $this.SoundStep / 16384 * 1.01))
            $gain[$l] = 32 * $this.SoundStep / 16384 / $sf[$l]
        }
        [long] $spot = $s.Pointer
        [long[]] $ins = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { $ins[$i] = $s.Near($n * 256 + 256) }
        [long[]] $ts = $s.Pairs($n * 2048)
        for ([int] $t = 0; $t -lt $tl; $t += $n) {
            [int] $turn = [int]($t / $n) -band 1
            [long] $y = $ts[$turn]
            for ([int] $c = 0; $c -lt 2; $c++) { $s.Copy($plain[$c] + $t * 256, $ins[2 * $turn + $c], $n * 256 + 256) }
            $s.Call('soundin', $ins[2 * $turn] + 128, $ins[2 * $turn + 1] + 128, $s.Numbers([int[]]@($n)), $y)
            $s.EndBlank($y, $t, $n, 85995, 1)
            $s.Copy($y, $to + $t * 2048, $n * 2048)
        }
        $s.Pointer = $spot
        [int[]] $half = [int[]]::new(2048)      # a Hann window, 16 bits each
        for ([int] $i = 0; $i -lt 4096; $i++) { $half[$i -shr 1] = $half[$i -shr 1] -bor ([int][Math]::Round(0.5 * (1 - [Math]::Cos(2 * [Math]::PI * $i / 4096)) * 16384) -shl (16 * ($i -band 1))) }
        [long] $win = $s.Numbers($half)
        [byte[]] $table = $s.Tables['rfft4096.tables']
        [long] $td = $s.Data($table)
        [long[]] $frames = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { $frames[$i] = $s.Near(524288) }
        [long] $tab = $s.Near([PhoneMath]::Up($table.Length -shr 6) * 2048)
        $this.CopyIn($td, $tab, $table.Length)
        [long[]] $lines = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { $lines[$i] = $s.Near(526336) }
        [long[]] $samples = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { $samples[$i] = $s.Near(71680) }
        [long[]] $fs = $s.Pairs(1048576)
        [long[]] $each = [long[]]::new(4)      # n lines at a time from here on, each with its gain
        for ([int] $i = 0; $i -lt 4; $i++) {
            [int[]] $w = [int[]]::new(32 + $n)
            $w[0] = $n
            $w[1] = 2048
            for ([int] $l = 0; $l -lt $n; $l++) { $w[32 + $l] = [int][Math]::Round($gain[$i * $n + $l] * 2147483648) }
            $each[$i] = $s.Numbers($w)
        }
        for ([int] $i = 0; $i -lt 4; $i++) { $s.Number(9, 'zeros', $lines[$i], 4, 0, 0) }
        for ([int] $g = 0; $g -lt $h; $g++) {
            [int] $two = 2 * ($g -band 1)
            [long] $y = $fs[$g -band 1]
            for ([int] $c = 0; $c -lt 2; $c++) {
                [long] $x = $lines[$two + $c]
                $s.Copy($framed[$c] + 128 + $g * 65536, $samples[$two + $c], 71680)
                $s.Call('framesin', $samples[$two + $c], $frames[$two + $c], $win)
                $s.Call('rfft4096', $frames[$two + $c], $x + 512, $tab)
                $s.Number(9, 'zeros', $x + 512 + 524288, 6, 0, 0)
            }
            for ([int] $i = 0; $i -lt 4; $i++) { $s.Call('linesdown', $lines[$two] + $i * $n * 1024, $lines[$two + 1] + $i * $n * 1024, $each[$i], $y + $i * $n * 2048) }
            if ($g -eq $h - 1) { $s.Call('blanklines', $y, 0, $s.Numbers([int[]]@(512, 2048, 1, 16))) }
            for ([int] $i = 0; $i -lt 4; $i++) { $s.Copies($y + $i * $n * 2048, $f + ($i * $n * $h + $g) * 2048, 2048, $n, 2048, $h * 2048) }
        }
        $s.Keep('tin', $to, [PhoneScale]::One($this.SoundStep))
        $s.Keep('fin', $f, [PhoneScale]::Line($sf))
        $s.Leave()
    }
    # What each of the transformer's rows adds to say where it is. Rows of the spectrum: line by line, 336 frames each.
    static [double[]] Positions([bool] $sound) {
        [double] $slow = [Math]::Log(10000)
        [int] $rows = 2688
        if ($sound) { $rows = 1344 }
        [double[]] $p = [double[]]::new($rows * 384)
        for ([int] $t = 0; $t -lt $rows; $t++) {
            [int] $at = $t * 384
            if ($sound) {
                for ([int] $k = 0; $k -lt 192; $k++) {
                    [double] $v = $t * [Math]::Exp(-$slow * $k / 191)
                    $p[$at + $k] = [Math]::Cos($v)
                    $p[$at + 192 + $k] = [Math]::Sin($v)
                }
                continue
            }
            for ([int] $k = 0; $k -lt 96; $k++) {
                [double] $rate = [Math]::Exp(-$slow * $k / 96)
                [int] $line = [int][Math]::Floor($t / 336.0)
                [double] $v = ($t - 336 * $line) * $rate
                $p[$at + 2 * $k] = [Math]::Sin($v)
                $p[$at + 2 * $k + 1] = [Math]::Cos($v)
                $p[$at + 192 + 2 * $k] = [Math]::Sin($line * $rate)
                $p[$at + 193 + 2 * $k] = [Math]::Cos($line * $rate)
            }
        }
        return $p
    }
    [void] TurnIn([string] $which) {
        [PhoneNet] $s = $this.Net
        [int] $t2 = [PhoneLayers]::RowTile
        [int] $n = 21
        [bool] $sound = [string]::Equals($which, 't')
        [int] $h = 84
        [int] $rows = 2688
        [string] $name = 'crosstransformer.norm_in'
        if ($sound) { $h = 42; $rows = 1344; $name = 'crosstransformer.norm_in_t' }
        $s.Enter('in' + $which, 0, 1)
        [double] $sx = $s.KeptScale[$which + '4'].Value[0]
        [long] $x = $s.Read($which + '4')
        [long] $done = $s.Result($h, 12)
        [double] $sl = $s.ScaleOf($name + '.out')
        [double] $sp = 1.0001 / 32767
        [double] $so = [PhoneMath]::Head * ($s.Cal($name + '.out') + 1) / 32767
        [double[]] $places = [PhoneLayers]::Positions($sound)
        [byte[]] $raw = [byte[]]::new($h * $t2)      # tiles: 16 pairs of rows, 32 channels, the two rows side by side, zero at 32768
        for ([int] $r = 0; $r -lt $rows; $r++) {
            for ([int] $c = 0; $c -lt 384; $c++) {
                [int] $v = [int][Math]::Round([float]$places[$r * 384 + $c] / $sp) + 32768
                [int] $at = (($r -shr 5) * 12 + ($c -shr 5)) * 2048 + (($r -band 31) -shr 1) * 128 + ($c -band 31) * 4 + ($r -band 1) * 2
                $raw[$at] = [byte]($v -band 255)
                $raw[$at + 1] = [byte]($v -shr 8)
            }
        }
        [long] $p = $s.Data($raw, 2048)
        [long[]] $xs = $s.Pairs(22 * $t2)
        [long] $z = $s.Near($n * $t2)
        [long] $pv = $s.Near($n * $t2)
        [long] $y = $s.Near($n * $t2)
        for ([int] $i = 0; $i -lt [int]($h / $n); $i++) {
            [long] $a = $xs[$i -band 1]
            if ($sound) { $s.Copy($x + [long]$i * $n * $t2, $z, $n * $t2) }
            else {      # two lines of ten and a half tiles become 21 tiles
                $s.Copy($x + [long]$i * 22 * $t2, $a, 22 * $t2)
                for ([int] $l = 0; $l -lt 2; $l++) { for ([int] $q = 0; $q -lt 12; $q++) { $s.Call('movehalves', $a + ($l * 132 + $q) * 2048, $z + ($l * 120 + $q) * 2048, $s.Numbers([int[]]@(21, $t2, $t2, 0, $l))) } }
            }
            $this.LayerNorm($z, $z, $n, $sx, $name, $sl)
            $s.Copy($p + [long]$i * $n * $t2, $pv, $n * $t2)
            $s.ScaleAdd($z, $pv, $y, $n, 384, $sl / $so, $sp / $so)
            $s.Copy($y, $done + [long]$i * $n * $t2, $n * $t2)
        }
        $s.Keep($which + '5', $done, [PhoneScale]::One($so))
        $s.Leave()
    }
    [void] TurnOut() {
        [PhoneNet] $s = $this.Net
        [int] $t2 = [PhoneLayers]::RowTile
        $s.Enter('outf', 0, 1)
        [long] $x = $s.Read('f10')
        [long] $done = $s.Result(88, 12)
        [long] $z = $s.Near(21 * $t2)
        [long] $y = $s.Near(22 * $t2)
        for ([int] $i = 0; $i -lt 4; $i++) {
            $s.Copy($x + [long]$i * 21 * $t2, $z, 21 * $t2)
            $s.Fill($y, 264, 2048, 0)
            for ([int] $l = 0; $l -lt 2; $l++) { for ([int] $q = 0; $q -lt 12; $q++) { $s.Call('movehalves', $z + ($l * 120 + $q) * 2048, $y + ($l * 132 + $q) * 2048, $s.Numbers([int[]]@(21, $t2, $t2, $l, 0))) } }
            $s.Copy($y, $done + [long]$i * 22 * $t2, 22 * $t2)
        }
        $s.Keep('fd0', $done, $s.KeptScale['f10'])
        $s.Keep('td0', $s.Kept['t10'], $s.KeptScale['t10'])
        $s.Leave()
    }
    static [byte[]] Floats([double] $a, [double] $b) { return [PhoneMath]::Words([int[]]@([BitConverter]::SingleToInt32Bits([float]$a), [BitConverter]::SingleToInt32Bits([float]$b)), 0) }
    # Both branches back to sound and added: six stems of 16-bit stereo samples.
    [void] SoundOut() {
        [PhoneNet] $s = $this.Net
        [int] $h = 11
        $s.Enter('sound', 0, 1)
        [double[]] $sf = $s.KeptScale['fout'].Value
        [double] $st = $s.KeptScale['tout'].Value[0]
        [long] $f = $s.Read('fout')
        [long] $t = $s.Read('tout')
        [int] $tt = 2688
        [double] $sm = $s.KeptScale['tin'].Value[0]
        [double] $topf = [PhoneMath]::Largest($s.KeptScale['fin'].Value)
        # The inverse FFT's input, 32 bits with 8 times room. It sums 2,049 bins, and a frame's samples come out 64 times as large as they will be: a drum's click fills far more than any bin.
        [double] $sx = [Math]::Max(1.4 * $s.Cal('zout'), 64 * $s.Cal('ispec')) / 268435456
        [double] $sa = [PhoneMath]::Head * $s.Cal('out') / 32767
        [int] $tb = ($tt * 128 + 64) * 4
        [long] $time = $s.Room(12 * $tb)
        [long] $r = $s.Data([byte[]]::new(128))
        $s.Call('backnumbers', $s.Kept['tstat'], $r, $s.Data([PhoneLayers]::Floats($st * $sm / $sa, $sm / $sa)))
        [int] $n = 64
        [int] $yb = $n * 512 + 256
        [long] $spot = $s.Pointer
        [long[]] $xs = $s.Pairs($n * 4096)
        [long[]] $ys = $s.Pairs(12 * $yb)
        for ([int] $a = 0; $a -lt $tt; $a += $n) {      # the sound's branch
            [long] $x = $xs[[int]($a / $n) -band 1]
            [long] $y = $ys[[int]($a / $n) -band 1]
            $s.Copy($t + $a * 4096, $x, $n * 4096)
            $s.Call('soundout8', $x, $y, $r, $s.Numbers([int[]]@($n, 4096, $yb)))
            $s.Call('soundout4', $x + 2048, $y + 8 * $yb, $r, $s.Numbers([int[]]@($n, 4096, $yb)))
            for ([int] $q = 0; $q -lt 12; $q++) { $s.Copy($y + $q * $yb, $time + [long]$q * $tb + $a * 512, $n * 512) }
        }
        $s.Pointer = $spot
        [int] $ab = ($h * 32768 + 4096) * 4
        [long] $acc = $s.Room(12 * $ab)
        [int[]] $wide = [int[]]::new(4096)
        for ([int] $i = 0; $i -lt 4096; $i++) { $wide[$i] = [int][Math]::Round(0.5 * (1 - [Math]::Cos(2 * [Math]::PI * $i / 4096)) / 1.5 * 64 * $sx / $sa * 2147483648) }
        [long] $win = $s.Numbers($wide)
        [byte[]] $table = $s.Tables['irfft4096.tables']
        [long] $td = $s.Data($table)
        [long] $tab = $s.Near($table.Length + 2047)
        $this.CopyIn($td, $tab, $table.Length)
        [int] $p = 128
        [int] $sb = 526336
        [long[]] $tiles = $s.Pairs($p * 2048)
        [long[]] $lines = $s.Pairs(4 * $sb)
        [long[]] $frames = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { $frames[$i] = $s.Near(524544) }
        [long[]] $over = [long[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) { $over[$i] = $s.Near(147456) }
        [System.Collections.Generic.List[double]] $each = [System.Collections.Generic.List[double]]::new()
        for ([int] $l = 0; $l -lt 2048; $l++) { if (!$each.Contains($sf[$l])) { $each.Add($sf[$l]) } }
        $each.Sort()
        [long] $nums = $s.Data([byte[]]::new(128 * [Math]::Max(4, $each.Count)))
        [long[]] $where = [long[]]::new(16)
        for ([int] $i = 0; $i -lt 16; $i++) {
            [int[]] $w = [int[]]::new(32 + $p)
            $w[0] = $sb
            $w[1] = $p
            for ([int] $l = 0; $l -lt $p; $l++) { $w[32 + $l] = 128 * $each.IndexOf($sf[$i * $p + $l]) }
            $where[$i] = $s.Numbers($w)
        }
        for ([int] $i = 0; $i -lt 2; $i++) { $s.Number(9, 'zeros', $lines[$i], 16448, 0, 0) }
        for ([int] $i = 0; $i -lt $each.Count; $i++) { $s.Call('backnumbers', $s.Kept['fstat'], $nums + 128 * $i, $s.Data([PhoneLayers]::Floats($each[$i] * $topf / $sx, $topf / $sx))) }
        for ([int] $g = 0; $g -lt $h; $g++) {      # the spectrum's branch, 32 frames of four signals at a time
            for ([int] $four = 0; $four -lt 3; $four++) {
                [long] $x = $lines[(3 * $g + $four) -band 1]
                for ([int] $i = 0; $i -lt 16; $i++) {
                    [long] $y = $tiles[$i -band 1]
                    $s.Copies($f + ([long]$i * $p * $h + $g) * 2048, $y, 2048, $p, $h * 2048, 2048)
                    $s.Call('linesout' + (4 * $four).ToString(), $y, $x + $i * $p * 256, $nums, $where[$i])
                }
                for ([int] $i = 0; $i -lt 4; $i++) {
                    [long] $v = $x + $i * $sb
                    [long] $o = $acc + (4 * [long]$four + $i) * $ab + $g * 131072
                    $s.Number(9, 'zeros', $v + 128, 1, 0, 0)
                    $s.Call('irfft4096', $v, $frames[$i], $tab)
                    if ($g -gt 0) { $s.Copy($o, $over[$i], 16384); $s.Number(9, 'zeros', $over[$i] + 16384, 1024, 0, 0) } else { $s.Number(9, 'zeros', $over[$i], 1152, 0, 0) }
                    $s.Call('framesout', $frames[$i], $over[$i], $win)
                    $s.Copy($over[$i], $o, 147456)
                }
            }
        }
        $s.Pointer = $spot
        [int] $all = [PhoneMath]::Up(343980)
        [int] $m = 1024
        $this.PcmBytes = 6 * $all * 128
        $this.PcmStep = $sa
        $this.Pcm = $s.Room($this.PcmBytes)
        [long[]] $bufs = [long[]]::new(20)
        for ([int] $i = 0; $i -lt 20; $i++) { [int] $more = 256; if ($i % 5 -eq 4) { $more = 0 }; $bufs[$i] = $s.Near($m * 128 + $more) }
        [int] $turn = 0
        for ([int] $q = 0; $q -lt 6; $q++) {
            for ([int] $a = 0; $a -lt $all; $a += $m) {
                [int] $count = [Math]::Min($m, $all - $a)
                [int] $u = 5 * ($turn % 4)
                $turn++
                for ([int] $c = 0; $c -lt 2; $c++) { $s.Copy($acc + (2 * [long]$q + $c) * $ab + 6144 + $a * 128, $bufs[$u + $c], $count * 128) }
                for ([int] $c = 0; $c -lt 2; $c++) { $s.Copy($time + (2 * [long]$q + $c) * $tb + $a * 128, $bufs[$u + 2 + $c], $count * 128 + 128) }
                $s.Call('pcm', $bufs[$u], $bufs[$u + 1], $s.Numbers([int[]]@($count, 1, [int]($bufs[$u + 2] - $bufs[$u]), [int]($bufs[$u + 3] - $bufs[$u + 1]))), $bufs[$u + 4])
                $s.Copy($bufs[$u + 4], $this.Pcm + ([long]$q * $all + $a) * 128, $count * 128)
            }
        }
        $s.Reads.Clear()                  # these two are free at the end like everything else
        $s.Kept['pcm'] = $this.Pcm
        $s.Leave()
    }

    # Every layer after the other. Each gets as many sets of byte planes as fit, and pairs of heads; small tensors stay within a page of fast memory where the
    # matrix unit would otherwise have to name two tiles in different pages, which on the phone is a crash.
    [void] Layer([int] $i, [short[]] $sound) {
        if ($i -eq 0) { $this.Front($sound); return }
        [int[]] $down = @(16, 4, 2, 1)
        [int[]] $up = @(1, 2, 4, 8)
        if ($i -lt 9) { [int] $k = ($i - 1) -shr 1; if ($i % 2 -eq 1) { $this.EncodeSound($k) } else { $this.EncodeLines($k, $down[$k]) }; return }
        if ($i -eq 9) { $this.TurnIn('f'); return }
        if ($i -eq 10) { $this.TurnIn('t'); return }
        if ($i -lt 21) { if ($i % 2 -eq 1) { $this.Attend(($i - 11) -shr 1, 'f') } else { $this.Attend(($i - 11) -shr 1, 't') }; return }
        if ($i -eq 21) { $this.TurnOut(); return }
        [int] $j = ($i - 22) -shr 1
        if ($i % 2 -eq 0) { $this.DecodeSound($j) } else { $this.DecodeLines($j, $up[$j]) }
    }
    [void] All([short[]] $sound) {
        [PhoneNet] $s = $this.Net
        [int[]] $setsOf = @(4, 4, 3, 2, 1)
        [int[]] $pairOf = @(2, 1, 1, 1, 1)
        [int[]] $keepOf = @(0, 262144, 1048576)
        for ([int] $i = 0; $i -lt 30; $i++) {
            [int] $steps = $s.Steps.Count
            [int] $roomCount = $s.Rooms.Count
            [int] $layerCount = $s.Layers.Count
            [long] $most = $s.High
            [System.Collections.Generic.Dictionary[string,long]] $places = [System.Collections.Generic.Dictionary[string,long]]::new($s.Kept)
            [bool] $right = $false
            for ([int] $try = 0; $try -lt 15 -and !$right; $try++) {
                [int] $way = [int][Math]::Floor($try / 3.0)
                $s.MostSets = $setsOf[$way]
                $this.Pair = $pairOf[$way]
                $s.KeepIn = $keepOf[$try % 3]
                try { $this.Layer($i, $sound); $right = !$s.Crossing($steps) } catch [InvalidOperationException] { $right = $false }
                if ($right) { break }
                if ($try -eq 14) { throw [InvalidOperationException]::new('A layer does not fit: ' + $i.ToString()) }
                $s.Steps.RemoveRange($steps, $s.Steps.Count - $steps)
                $s.Rooms.RemoveRange($roomCount, $s.Rooms.Count - $roomCount)
                $s.Layers.RemoveRange($layerCount, $s.Layers.Count - $layerCount)
                $s.Kept = [System.Collections.Generic.Dictionary[string,long]]::new($places)
                $s.High = $most
            }
        }
        $this.SoundOut()
    }
}

# Numbers taken out smallest first; the same time goes by which step is earlier.
class PhoneHeap {
    [double[]] $Times
    [int[]] $Ids
    [int] $Count
    static [PhoneHeap] Create([int] $room) {
        [PhoneHeap] $h = [PhoneHeap]::new()
        $h.Times = [double[]]::new($room + 1)
        $h.Ids = [int[]]::new($room + 1)
        return $h
    }
    [bool] Before([int] $a, [int] $b) { return $this.Times[$a] -lt $this.Times[$b] -or ($this.Times[$a] -eq $this.Times[$b] -and $this.Ids[$a] -lt $this.Ids[$b]) }
    [void] Swap([int] $a, [int] $b) {
        [double] $t = $this.Times[$a]
        [int] $i = $this.Ids[$a]
        $this.Times[$a] = $this.Times[$b]
        $this.Ids[$a] = $this.Ids[$b]
        $this.Times[$b] = $t
        $this.Ids[$b] = $i
    }
    [void] Add([double] $time, [int] $id) {
        $this.Count++
        [int] $p = $this.Count
        $this.Times[$p] = $time
        $this.Ids[$p] = $id
        while ($p -gt 1 -and $this.Before($p, $p -shr 1)) { $this.Swap($p, $p -shr 1); $p = $p -shr 1 }
    }
    [int] Take() {
        [int] $id = $this.Ids[1]
        $this.Swap(1, $this.Count)
        $this.Count--
        [int] $p = 1
        while (2 * $p -le $this.Count) {
            [int] $q = 2 * $p
            if ($q -lt $this.Count -and $this.Before($q + 1, $q)) { $q++ }
            if (!$this.Before($q, $p)) { break }
            $this.Swap($p, $q)
            $p = $q
        }
        return $id
    }
}
# A stretch of memory that a step reads or writes.
class PhoneRange {
    [int] $Space
    [long] $From
    [long] $Bytes
}
# What one thread of the phone does, in order: 0 a step of the program, 1 wait until another thread has told a number, 2 tell one, 3 note the time.
class PhoneOrder {
    [int] $Kind
    [int] $A
    [int] $B
}
class PhoneSlice {
    [int] $At
    [int] $Count
}

# The list of calls with everything in its place, over four memories: 1 what is given and only copied (weights, the sound), 2 room for tensors, places used
# again, 3 the phone's fast memory, 4 records, small tables that kernels read and write themselves through the cache. 1 and 2 are only ever touched by the
# phone's DMA, which goes round the cache, and 4 never is. 0 stands for a plain number.
class PhoneProgram {
    [PhoneNet] $Calls
    [System.Collections.Generic.List[PhoneStep]] $Steps
    [byte[][]] $Kinds                     # for each step, the memory of each of its six arguments
    [System.Collections.Generic.List[int]] $Marks      # where each layer starts
    [System.Collections.Generic.List[string]] $Names
    [byte[]] $Fixed
    [byte[]] $Records
    [long] $More                          # room for records that the kernels make
    [long] $TensorRoom
    [int] $AnswerBytes
    [double] $AnswerStep
    [int] $Ahead                          # steps in front of the program's own: they bring in the records
    [long[]] $BlobAt
    [int[]] $BlobHome
    [long[]] $BlobTo
    [int[]] $RoomHome
    [long[]] $RoomTo
    [double[]] $Costs                     # clocks of each step
    [int[][]] $Needs                      # the earlier steps that each must wait for
    [int[]] $Who
    [int[]] $Queue
    [double] $Clocks
    [int] $Waits
    [System.Collections.Generic.List[string]] $Routines
    [PhoneSlice[]] $Lists                 # one thread's list, then six: the matrix unit, four vector threads, the copies
    [int] $FixedBytes
    [int] $RecordBytes
    [System.Collections.Generic.List[PhoneRange]] $Reading
    [System.Collections.Generic.List[PhoneRange]] $Written

    static [int] $Threads = 6

    static [long] Round([long] $n, [int] $to) { return $n + ($to - $n % $to) % $to }
    static [int[]] Pointers([int] $kind) {
        if ($kind -eq 1 -or $kind -eq 10) { return [int[]]@(0, 1, 2, 3) }
        if ($kind -eq 8) { return [int[]]@(0, 1, 2, 3, 5) }
        if ($kind -eq 9) { return [int[]]@(0, 0) }
        return [int[]]@(0, 1)
    }
    [int] BlobOf([long] $at) {
        [int] $low = 0
        [int] $high = $this.BlobAt.Length - 1
        while ($low -lt $high) {
            [int] $mid = ($low + $high + 1) -shr 1
            if ($this.BlobAt[$mid] -le $at) { $low = $mid } else { $high = $mid - 1 }
        }
        return $low
    }
    # Largest first, each at the lowest place that is free for all of its life. Returns how much room that takes.
    [long] Place([System.Collections.Generic.List[int]] $group, [int] $end, [long] $first) {
        [int] $n = $group.Count
        [int[]] $order = $group.ToArray()
        [long[]] $keys = [long[]]::new($n)
        for ([int] $i = 0; $i -lt $n; $i++) { $keys[$i] = -$this.Calls.Rooms[$order[$i]].Bytes * 1048576 + $i }
        [Array]::Sort($keys, $order)
        [long[]] $from = [long[]]::new($n)      # in order of place
        [long[]] $to = [long[]]::new($n)
        [int[]] $born = [int[]]::new($n)
        [int[]] $dead = [int[]]::new($n)
        [long] $top = 0
        for ([int] $i = 0; $i -lt $n; $i++) {
            [PhoneRoom] $r = $this.Calls.Rooms[$order[$i]]
            [int] $until = $r.Until
            if ($until -lt 0) { $until = $end }
            [int] $unit = 128
            if ($r.Bytes -gt 4096) { $unit = 2048 }
            [long] $size = [PhoneProgram]::Round($r.Bytes, $unit)
            [long] $y = 0
            for ([int] $j = 0; $j -lt $i; $j++) {
                if ($born[$j] -ge $until -or $dead[$j] -le $r.From) { continue }
                if ($y + $size -le $from[$j]) { break }
                $y = [Math]::Max($y, $to[$j])
                if ($unit -eq 2048) { $y = [PhoneProgram]::Round($y, 2048) }
            }
            [int] $k = $i
            while ($k -gt 0 -and $from[$k - 1] -gt $y) { $from[$k] = $from[$k - 1]; $to[$k] = $to[$k - 1]; $born[$k] = $born[$k - 1]; $dead[$k] = $dead[$k - 1]; $k-- }
            $from[$k] = $y
            $to[$k] = $y + $size
            $born[$k] = $r.From
            $dead[$k] = $until
            $this.RoomTo[$order[$i]] = $first + $y
            $top = [Math]::Max($top, $y + $size)
        }
        return [PhoneProgram]::Round($top, 65536)
    }
    static [PhoneProgram] Create([PhoneLayers] $layers) {
        [PhoneProgram] $p = [PhoneProgram]::new()
        [PhoneNet] $net = $layers.Net
        $p.Calls = $net
        $p.AnswerBytes = $layers.PcmBytes
        $p.AnswerStep = $layers.PcmStep
        $p.Reading = [System.Collections.Generic.List[PhoneRange]]::new()
        $p.Written = [System.Collections.Generic.List[PhoneRange]]::new()
        [int] $blobs = $net.Blobs.Count
        [int] $rooms = $net.Rooms.Count
        $p.BlobAt = [long[]]::new($blobs)
        $p.BlobHome = [int[]]::new($blobs)
        $p.BlobTo = [long[]]::new($blobs)
        $p.RoomHome = [int[]]::new($rooms)
        $p.RoomTo = [long[]]::new($rooms)
        for ([int] $i = 0; $i -lt $blobs; $i++) { $p.BlobAt[$i] = $net.Blobs[$i].At }
        # Who touches what: 1 copies, 2 kernels
        [int[]] $blobBy = [int[]]::new($blobs)
        [int[]] $roomBy = [int[]]::new($rooms)
        for ([int] $i = 0; $i -lt $net.Steps.Count; $i++) {
            [PhoneStep] $q = $net.Steps[$i]
            [int[]] $where = [PhoneProgram]::Pointers($q.Kind)
            [int] $by = 2
            if ($q.Kind -eq 6) { $by = 1 }
            for ([int] $j = 0; $j -lt $where.Length; $j++) {
                [long] $v = $q.Given[$where[$j]]
                if ($v -eq 0 -or $v -ge [PhoneNet]::FastAt) { continue }
                if ($v -ge [PhoneNet]::Space) { [int] $r = [int]($v -shr 40) - 1; $roomBy[$r] = $roomBy[$r] -bor $by } else { [int] $b = $p.BlobOf($v); $blobBy[$b] = $blobBy[$b] -bor $by }
            }
        }
        # What is given and the records, one after the other. Room 0 of the tensors is the answer's.
        [long] $given = 128
        [long] $record = 128
        for ([int] $i = 0; $i -lt $blobs; $i++) {
            [PhoneNet]::Must($blobBy[$i] -ne 3, 'data that both copies and kernels touch')
            if ($blobBy[$i] -eq 1) { $given = [PhoneProgram]::Round($given, 2048); $p.BlobHome[$i] = 1; $p.BlobTo[$i] = $given; $given += $net.Blobs[$i].Raw.Length }
            else { $record = [PhoneProgram]::Round($record, 128); $p.BlobHome[$i] = 4; $p.BlobTo[$i] = $record; $record += $net.Blobs[$i].Raw.Length }
        }
        $p.Fixed = [byte[]]::new([PhoneProgram]::Round($given, 2048))
        $p.Records = [byte[]]::new([PhoneProgram]::Round($record, 2048))
        for ([int] $i = 0; $i -lt $blobs; $i++) {
            [byte[]] $to = $p.Records
            if ($p.BlobHome[$i] -eq 1) { $to = $p.Fixed }
            [Array]::Copy($net.Blobs[$i].Raw, 0, $to, $p.BlobTo[$i], $net.Blobs[$i].Raw.Length)
        }
        [System.Collections.Generic.List[int]] $small = [System.Collections.Generic.List[int]]::new()
        [System.Collections.Generic.List[int]] $large = [System.Collections.Generic.List[int]]::new()
        [int] $answer = [int]($layers.Pcm -shr 40) - 1
        for ([int] $i = 0; $i -lt $rooms; $i++) {
            [PhoneNet]::Must($roomBy[$i] -ne 3, 'room that both copies and kernels touch')
            $p.RoomHome[$i] = 2
            if ($roomBy[$i] -eq 2) { $p.RoomHome[$i] = 4; $small.Add($i) } elseif ($i -ne $answer) { $large.Add($i) }
        }
        [long] $ahead4 = [PhoneProgram]::Round($p.AnswerBytes, 4096)
        $p.TensorRoom = $p.Place($large, $net.Steps.Count, $ahead4) + $ahead4
        $p.More = $p.Place($small, $net.Steps.Count, $p.Records.Length)
        # The steps, with the records' first copy in front
        $p.FixedBytes = [int][PhoneProgram]::Round($p.Fixed.Length, 4096)
        $p.RecordBytes = [int][PhoneProgram]::Round($p.Records.Length, 4096)
        [int] $each = 262144
        $p.Ahead = [int][Math]::Ceiling([double]$p.Records.Length / $each)
        $p.Steps = [System.Collections.Generic.List[PhoneStep]]::new()
        $p.Kinds = [byte[][]]::new($p.Ahead + $net.Steps.Count)
        for ([int] $i = 0; $i -lt $p.Ahead; $i++) {
            [PhoneStep] $s = [PhoneStep]::new()
            $s.Kind = 1
            $s.Kernel = 'copyvectors'
            $s.Given = [long[]]::new(6)
            $s.Given[0] = [long]$i * $each
            $s.Given[1] = $p.FixedBytes + [long]$i * $each
            $s.Given[2] = [Math]::Min($each, $p.Records.Length - $i * $each) -shr 7
            $p.Steps.Add($s)
            [byte[]] $k = [byte[]]::new(6)
            $k[0] = 4
            $k[1] = 1
            $p.Kinds[$i] = $k
        }
        for ([int] $i = 0; $i -lt $net.Steps.Count; $i++) {
            [PhoneStep] $q = $net.Steps[$i]
            [PhoneStep] $s = [PhoneStep]::new()
            $s.Kind = $q.Kind
            $s.Kernel = $q.Kernel
            $s.Given = [long[]]::new(6)
            [Array]::Copy($q.Given, $s.Given, 6)
            [byte[]] $k = [byte[]]::new(6)
            [int[]] $where = [PhoneProgram]::Pointers($q.Kind)
            for ([int] $j = 0; $j -lt $where.Length; $j++) {
                [long] $v = $q.Given[$where[$j]]
                if ($v -eq 0) { continue }
                if ($v -ge [PhoneNet]::FastAt) { $k[$where[$j]] = 3; $s.Given[$where[$j]] = $v - [PhoneNet]::FastAt; continue }
                if ($v -ge [PhoneNet]::Space) { [int] $r = [int]($v -shr 40) - 1; $k[$where[$j]] = [byte]$p.RoomHome[$r]; $s.Given[$where[$j]] = $p.RoomTo[$r] + $v % [PhoneNet]::Space; continue }
                [int] $b = $p.BlobOf($v)
                $k[$where[$j]] = [byte]$p.BlobHome[$b]
                $s.Given[$where[$j]] = $p.BlobTo[$b] + $v - $p.BlobAt[$b]
            }
            $p.Steps.Add($s)
            $p.Kinds[$p.Ahead + $i] = $k
        }
        $p.Marks = [System.Collections.Generic.List[int]]::new()
        $p.Names = [System.Collections.Generic.List[string]]::new()
        $p.Marks.Add(0)
        $p.Names.Add('records')
        for ([int] $i = 0; $i -lt $net.Layers.Count; $i++) { $p.Marks.Add($p.Ahead + $net.Layers[$i].First); $p.Names.Add($net.Layers[$i].Name) }
        return $p
    }

    # ---- which steps wait for which, from the memory that each one reads and writes
    [void] Note([System.Collections.Generic.List[PhoneRange]] $list, [int] $space, [long] $from, [long] $bytes) {
        [PhoneRange] $r = [PhoneRange]::new()
        $r.Space = $space
        $r.From = $from
        $r.Bytes = $bytes
        $list.Add($r)
    }
    [void] Many([System.Collections.Generic.List[PhoneRange]] $list, [int] $space, [long] $from, [int] $times, [long] $gap, [long] $bytes) {
        if ($gap -eq $bytes) { $this.Note($list, $space, $from, $times * $bytes); return }
        for ([int] $i = 0; $i -lt $times; $i++) { $this.Note($list, $space, $from + $i * $gap, $bytes) }
    }
    [int] Word([int] $step, [int] $argument, [int] $i) {
        [byte[]] $from = $this.Fixed
        if ($this.Kinds[$step][$argument] -eq 4) { $from = $this.Records }
        return [BitConverter]::ToInt32($from, [int]$this.Steps[$step].Given[$argument] + 4 * $i)
    }
    [void] Touch([int] $step) {
        [System.Collections.Generic.List[PhoneRange]] $r = $this.Reading
        [System.Collections.Generic.List[PhoneRange]] $w = $this.Written
        $r.Clear()
        $w.Clear()
        [PhoneStep] $q = $this.Steps[$step]
        [long[]] $a = $q.Given
        [byte[]] $k = $this.Kinds[$step]
        [int] $t2 = 2048
        if ($q.Kind -eq 6) {
            $this.Many($r, $k[0], $a[0], [int]$a[3], $a[4], $a[2])
            $this.Many($w, $k[1], $a[1], [int]$a[3], $a[5], $a[2])
            return
        }
        [string] $n = $q.Kernel
        if ($q.Kind -eq 8) {
            [string[]] $f = $this.Calls.Specs[$n].Split(':')
            [int] $row = [int]::Parse($f[0]) * $t2
            [int] $g = [int]::Parse($f[1])
            [int] $stride = [int]::Parse($f[3])
            [int] $places = [int]::Parse($f[5])
            [int] $c = [int]$a[4]
            if ([string]::Equals($f[4], 'line')) { if ($places -eq 1) { $this.Note($r, $k[0], $a[0], $c * $row) } else { $this.Note($r, $k[0], $a[0] - $row, ($c + 2) * $row) } }
            else {
                [int] $wide = 0
                if ([int]::Parse($f[6]) -gt 1) { $wide = 1 }
                for ([int] $d = -($places -shr 1); $d -lt $places; $d++) { $this.Note($r, $k[0], $a[0] + ($d * [int]::Parse($f[7]) - $wide) * $row, ($c + 2 * $wide) * $row) }      # generous: kernels of lines reach either way
                $places = $places * [int]::Parse($f[6])
            }
            [int] $tables = 1
            if ([string]::Equals($f[2], '2')) { $tables = 2 * $g }
            $this.Note($r, $k[2], $a[2], 2 * $places * $g * $row)
            $this.Note($r, $k[3], $a[3], 1536 * $tables)
            $this.Many($w, $k[5], $a[5], 6, $stride, $c * 2 * $g * $t2)
            return
        }
        [int] $end = $n.Length
        while ($end -gt 0 -and [char]::IsAsciiDigit($n[$end - 1])) { $end-- }
        [string] $base = $n.Substring(0, $end)
        [int] $num = 0
        if ($end -lt $n.Length) { $num = [int]::Parse($n.Substring($end)) }
        switch ($base) {
            'copyvectors' { $this.Note($w, $k[0], $a[0], $a[2] * 128) }
            'fill' {
                $this.Note($r, $k[1], $a[1], 128); $this.Note($r, $k[2], $a[2], 128)
                $this.Many($w, $k[0], $a[0], $this.Word($step, 2, 0), $this.Word($step, 2, 1), $t2)
            }
            'blanklines' {
                [int] $many = $this.Word($step, 2, 0)
                for ([int] $i = 0; $i -lt $many; $i++) {
                    [long] $at = $a[0] + [long]$i * $this.Word($step, 2, 1)
                    [long] $size = $this.Word($step, 2, 2) * $t2
                    $this.Note($r, $k[0], $at, $size); $this.Note($w, $k[0], $at, $size)
                }
                $this.Note($r, $k[2], $a[2], 128)
            }
            'blankodd' { $this.Many($r, $k[0], $a[0], [int]$a[1], $t2, 128); $this.Many($w, $k[0], $a[0], [int]$a[1], $t2, 128) }
            'zeros' { $this.Note($w, $k[0], $a[0], $a[1] * 128) }
            'soundin' {
                [int] $many = $this.Word($step, 2, 0)
                $this.Note($r, $k[0], $a[0] - 128, $many * 256 + 256); $this.Note($r, $k[1], $a[1] - 128, $many * 256 + 256); $this.Note($r, $k[2], $a[2], 128)
                $this.Note($w, $k[3], $a[3], $many * $t2)
            }
            'framesin' { $this.Note($r, $k[0], $a[0], 71680); $this.Note($r, $k[2], $a[2], 8192); $this.Note($w, $k[1], $a[1], 524288) }
            'rfft' {
                $this.Note($r, $k[0], $a[0], 524288); $this.Note($r, $k[2], $a[2], $this.Calls.Tables['rfft4096.tables'].Length)
                $this.Note($w, $k[0], $a[0], 524288); $this.Note($w, $k[1], $a[1], 524544)
            }
            'irfft' {
                $this.Note($r, $k[0], $a[0], 524544); $this.Note($r, $k[2], $a[2], $this.Calls.Tables['irfft4096.tables'].Length)
                $this.Note($w, $k[0], $a[0], 524544); $this.Note($w, $k[1], $a[1], 524544)
            }
            'moments' { $this.Note($r, $k[0], $a[0], $a[2] * $num * $t2); $this.Note($r, $k[1], $a[1], 512 * $num); $this.Note($w, $k[1], $a[1], 512 * $num) }
            'shiftrecord' { $this.Note($r, $k[0], $a[0], 512); $this.Note($w, $k[0], $a[0], 512) }
            { $_ -in 'join', 'joinall', 'joinscale' } {
                [int] $many = $this.Word($step, 2, 0)
                for ([int] $i = 0; $i -lt 6; $i++) { for ([int] $j = 0; $j -lt $many; $j++) { $this.Note($r, $k[0], $a[0] + [long]$i * $this.Word($step, 2, 1) + [long]$j * $this.Word($step, 2, 2), $t2) } }
                [int] $size = 128
                if ([string]::Equals($base, 'joinscale')) { $size = 384 }
                $this.Note($r, $k[2], $a[2], $size)
                $this.Many($w, $k[1], $a[1], $many, $this.Word($step, 2, 3), $t2)
            }
            { $_ -in 'normnumbers', 'normagain' } {
                [int] $size = 256
                if ([string]::Equals($base, 'normnumbers')) { $size = $this.Word($step, 2, 0) * 512 }
                [int] $many = $this.Word($step, 2, 3)
                [int] $shift = [Math]::Min(0, $this.Word($step, 2, 6))
                $this.Note($r, $k[0], $a[0], $size); $this.Note($r, $k[2], $a[2], 384); $this.Note($r, $k[3], $a[3], 384 * $many)
                $this.Note($w, $k[2], $a[2], 384); $this.Note($w, $k[1], $a[1] + $shift, $many * $this.Word($step, 2, 4) - $shift)
            }
            { $_ -in 'scaleadd', 'partadd' } {
                [int] $many = $this.Word($step, 2, 0)
                [int] $wide = $this.Word($step, 2, 1)
                if ($q.Kind -eq 10) { $many = [int]$a[4] }
                $this.Note($r, $k[0], $a[0], $many * $wide * $t2); $this.Note($r, $k[1], $a[1], $many * $wide * $t2); $this.Note($r, $k[2], $a[2], 128 + 512 * $wide)
                $this.Note($w, $k[3], $a[3], $many * $wide * $t2)
            }
            'geluscaled' { [int] $size = $this.Word($step, 2, 0) * $t2; $this.Note($r, $k[0], $a[0], $size); $this.Note($r, $k[2], $a[2], 384); $this.Note($w, $k[1], $a[1], $size) }
            { $_ -in 'normglu', 'partglu' } {
                [int] $size = $this.Word($step, 2, 0) * $num * $t2
                if ($q.Kind -eq 10) { $size = [int]$a[4] * $num * $t2 }
                $this.Note($r, $k[0], $a[0], 2 * $size); $this.Note($r, $k[1], $a[1], $size); $this.Note($r, $k[2], $a[2], 384 + 512 * $num)
                $this.Note($w, $k[1], $a[1], $size)
            }
            'softmaxdown' {
                [int] $size = $this.Word($step, 2, 0) * $t2
                $this.Note($r, $k[0], $a[0], $size); $this.Note($r, $k[2], $a[2], 256)
                $this.Note($w, $k[1], $a[1], $size); $this.Note($w, $k[2], $a[2] + 128, 128); $this.Note($w, $k[3], $a[3], 256)
            }
            'transpose' { [int] $size = $this.Word($step, 2, 0) * $this.Word($step, 2, 1) * $t2; $this.Note($r, $k[0], $a[0], $size); $this.Note($r, $k[2], $a[2], 128); $this.Note($w, $k[1], $a[1], $size) }
            'liveweights' {
                [int] $many = $this.Word($step, 2, 0)
                $this.Many($r, $k[0], $a[0], $many, $this.Word($step, 2, 1), $t2); $this.Note($r, $k[2], $a[2], 128)
                for ([int] $i = 0; $i -lt $many; $i++) { $this.Note($w, $k[1], $a[1] + $i * $t2, 1024) }
                for ([int] $i = 0; $i -lt $many; $i++) { $this.Note($w, $k[1], $a[1] + $i * $t2 + $this.Word($step, 2, 2), 1024) }
                $this.Note($w, $k[3], $a[3], 256)
            }
            'livetables' { $this.Note($r, $k[0], $a[0], 256); $this.Note($r, $k[2], $a[2], 128); $this.Note($w, $k[1], $a[1], 1536) }
            'sharenumbers' { $this.Note($r, $k[0], $a[0], 128); $this.Note($w, $k[1], $a[1] + 128, 256) }
            'layernorm' {
                [int] $wide = $this.Word($step, 2, 1)
                [int] $size = $this.Word($step, 2, 0) * $wide * $t2
                $this.Note($r, $k[0], $a[0], $size); $this.Note($r, $k[2], $a[2], 256 + 256 * $wide); $this.Note($w, $k[1], $a[1], $size)
            }
            'movehalves' {
                [int] $many = ($this.Word($step, 2, 0) -shr 1) + 1
                $this.Many($r, $k[0], $a[0], $many, $this.Word($step, 2, 1), $t2); $this.Many($r, $k[1], $a[1], $many, $this.Word($step, 2, 2), $t2); $this.Note($r, $k[2], $a[2], 128)
                $this.Many($w, $k[1], $a[1], $many, $this.Word($step, 2, 2), $t2)
            }
            'splitphases' {
                [int] $many = $this.Word($step, 2, 0)
                [int] $gap = $this.Word($step, 2, 1)
                $this.Many($r, $k[0], $a[0] - $gap, 4 * $many + 2, $gap, $t2); $this.Note($r, $k[2], $a[2], 128)
                for ([int] $i = 0; $i -lt 4; $i++) { for ([int] $j = 0; $j -lt $many; $j++) { $this.Note($w, $k[1], $a[1] + [long]$i * $this.Word($step, 2, 3) + [long]$j * $this.Word($step, 2, 2), $t2) } }
            }
            'joinphases' {
                [int] $many = $this.Word($step, 2, 0)
                [int] $gap = $this.Word($step, 2, 2)
                for ([int] $i = 0; $i -lt 4; $i++) { for ([int] $j = 0; $j -lt $many; $j++) { $this.Note($r, $k[0], $a[0] + [long]$i * $this.Word($step, 2, 3) + [long]$j * $this.Word($step, 2, 1), $t2) } }
                $this.Note($r, $k[2], $a[2], 128); $this.Note($r, $k[1], $a[1] - $gap, $t2)
                $this.Many($w, $k[1], $a[1] - $gap, 4 * $many + 1, $gap, $t2)
            }
            'backnumbers' { $this.Note($r, $k[0], $a[0], 256); $this.Note($r, $k[2], $a[2], 128); $this.Note($w, $k[1], $a[1], 128) }
            'linesdown' {
                [int] $many = $this.Word($step, 2, 0)
                $this.Note($r, $k[0], $a[0], $many * 1024 + 1024); $this.Note($r, $k[1], $a[1], $many * 1024 + 1024); $this.Note($r, $k[2], $a[2], 128 + 4 * $many)
                $this.Note($w, $k[3], $a[3], $many * $t2)
            }
            'linesout' {
                [int] $many = $this.Word($step, 3, 1)
                [int] $most = 0
                for ([int] $i = 0; $i -lt $many; $i++) { $most = [Math]::Max($most, $this.Word($step, 3, 32 + $i)) }
                $this.Note($r, $k[0], $a[0], $many * $t2); $this.Note($r, $k[2], $a[2], $most + 128); $this.Note($r, $k[3], $a[3], 128 + 4 * $many)
                $this.Many($w, $k[1], $a[1], 4, $this.Word($step, 3, 0), $many * 256)
            }
            'framesout' { $this.Note($r, $k[0], $a[0], 524288); $this.Note($r, $k[1], $a[1], 147456); $this.Note($r, $k[2], $a[2], 16384); $this.Note($w, $k[1], $a[1], 147456) }
            'soundout' {
                [int] $many = $this.Word($step, 3, 0)
                $this.Many($r, $k[0], $a[0], $many, $this.Word($step, 3, 1), $t2); $this.Note($r, $k[2], $a[2], 128); $this.Note($r, $k[3], $a[3], 128)
                $this.Many($w, $k[1], $a[1], $num, $this.Word($step, 3, 2), $many * 512)
            }
            'pcm' {
                [int] $size = $this.Word($step, 2, 0) * 128
                $this.Note($r, $k[0], $a[0], $size); $this.Note($r, $k[1], $a[1], $size)
                $this.Note($r, $k[0], $a[0] + $this.Word($step, 2, 2), $size + 128); $this.Note($r, $k[1], $a[1] + $this.Word($step, 2, 3), $size + 128)
                $this.Note($r, $k[2], $a[2], 128); $this.Note($w, $k[3], $a[3], $size)
            }
            default { throw [ArgumentException]::new('Nobody knows what ' + $n + ' reads') }
        }
    }
    # 256 bytes are watched together, with twelve readers of a place kept apart; one more takes the place of the oldest, and waits for it.
    [void] Watch() {
        [int] $slots = 12
        [int] $n = $this.Steps.Count
        [long[]] $size = [long[]]::new(5)
        $size[2] = $this.TensorRoom
        $size[3] = $this.Calls.Fast + 1048576
        $size[4] = $this.Records.Length + $this.More + 4096
        [int[][]] $wrote = [int[][]]::new(5)
        [int[][]] $read = [int[][]]::new(5)
        for ([int] $m = 2; $m -lt 5; $m++) {
            $wrote[$m] = [int[]]::new([int]($size[$m] -shr 8) + 64)
            $read[$m] = [int[]]::new($wrote[$m].Length * $slots)
            [Array]::Fill($wrote[$m], -1)
            [Array]::Fill($read[$m], -1)
        }
        [int[]] $seen = [int[]]::new($n)
        [Array]::Fill($seen, -1)
        [int[]] $most = [int[]]::new($slots)
        $this.Needs = [int[][]]::new($n)
        [System.Collections.Generic.List[int]] $need = [System.Collections.Generic.List[int]]::new()
        for ([int] $i = 0; $i -lt $n; $i++) {
            $this.Touch($i)
            $need.Clear()
            for ([int] $p = 0; $p -lt $this.Reading.Count; $p++) {
                [PhoneRange] $r = $this.Reading[$p]
                if ($r.Space -lt 2 -or $r.Bytes -le 0) { continue }
                [int] $u = [int][Math]::Max(0L, $r.From -shr 8)
                [int] $v = [int](($r.From + $r.Bytes - 1) -shr 8) + 1
                [int[]] $by = $wrote[$r.Space]
                [int[]] $to = $read[$r.Space]
                [Array]::Fill($most, -2)
                for ([int] $c = $u; $c -lt $v; $c++) {
                    [int] $j = $by[$c]
                    if ($j -ge 0 -and $seen[$j] -ne $i) { $seen[$j] = $i; $need.Add($j) }
                    [int] $at = $c * $slots
                    for ([int] $s = 0; $s -lt $slots; $s++) { if ($to[$at + $s] -gt $most[$s]) { $most[$s] = $to[$at + $s] } }
                }
                [int] $best = 0
                for ([int] $s = 1; $s -lt $slots; $s++) { if ($most[$s] -lt $most[$best]) { $best = $s } }
                for ([int] $c = $u; $c -lt $v; $c++) {
                    [int] $at = $c * $slots + $best
                    [int] $j = $to[$at]
                    if ($j -ge 0 -and $j -ne $i -and $seen[$j] -ne $i) { $seen[$j] = $i; $need.Add($j) }
                    $to[$at] = $i
                }
            }
            for ([int] $p = 0; $p -lt $this.Written.Count; $p++) {
                [PhoneRange] $r = $this.Written[$p]
                [PhoneNet]::Must($r.Space -ge 2, 'a step that writes what is given')
                [int] $u = [int][Math]::Max(0L, $r.From -shr 8)
                [int] $v = [int](($r.From + $r.Bytes - 1) -shr 8) + 1
                [int[]] $by = $wrote[$r.Space]
                [int[]] $to = $read[$r.Space]
                for ([int] $c = $u; $c -lt $v; $c++) {
                    [int] $j = $by[$c]
                    if ($j -ge 0 -and $j -ne $i -and $seen[$j] -ne $i) { $seen[$j] = $i; $need.Add($j) }
                    $by[$c] = $i
                    [int] $at = $c * $slots
                    for ([int] $s = 0; $s -lt $slots; $s++) {
                        $j = $to[$at + $s]
                        if ($j -ge 0 -and $j -ne $i -and $seen[$j] -ne $i) { $seen[$j] = $i; $need.Add($j) }
                        $to[$at + $s] = -1
                    }
                }
            }
            $need.Sort()
            $this.Needs[$i] = $need.ToArray()
        }
    }
    # How many packets a kernel takes: QEMU counted them for every kernel, and each is a straight line in what its record says.
    [double] PacketsOf([int] $step) {
        [PhoneStep] $q = $this.Steps[$step]
        [string] $n = $q.Kernel
        [int] $end = $n.Length
        while ($end -gt 0 -and [char]::IsAsciiDigit($n[$end - 1])) { $end-- }
        [int] $b = 0
        if ($end -lt $n.Length) { $b = [int]::Parse($n.Substring($end)) }
        switch ($n.Substring(0, $end)) {
            'copyvectors' { return 2 * $q.Given[2] }
            'fill' { return 20 + 17 * $this.Word($step, 2, 0) }
            'blanklines' { [int] $w = $this.Word($step, 2, 2); return 22 + $this.Word($step, 2, 0) * (6 + 4 * $w + $w * (32 - $this.Word($step, 2, 3))) }
            'blankodd' { return 23 + 5 * $q.Given[1] }
            'zeros' { return 19 + 2 * $q.Given[1] }
            'soundin' { return 21 + 161 * $this.Word($step, 2, 0) }
            'framesin' { return 26912 }
            'framesout' { return 33058 }
            'rfft' { return 167643 }
            'irfft' { return 175811 }
            'moments' { return 22 + 16 * $b + 93 * $b * $q.Given[2] }
            'shiftrecord' { return 25 }
            'join' { return 24 + 124 * $this.Word($step, 2, 0) }
            'joinall' { return 25 + 136 * $this.Word($step, 2, 0) }
            'joinscale' { return 25 + 128 * $this.Word($step, 2, 0) }
            'normnumbers' { return 212 + 12 * $this.Word($step, 2, 3) + 8 * $this.Word($step, 2, 0) }
            'normagain' { return 82 + 12 * $this.Word($step, 2, 3) }
            'scaleadd' { return 20 + $this.Word($step, 2, 0) * (6 + 198 * $this.Word($step, 2, 1)) }
            'partadd' { return 21 + $q.Given[4] * (6 + 198 * $this.Word($step, 2, 1)) }
            'geluscaled' { return 30 + 232 * $this.Word($step, 2, 0) }
            'normglu' { return 30 + 6 * $b + 403 * $b * $this.Word($step, 2, 0) }
            'partglu' { return 31 + 6 * $b + 403 * $b * $q.Given[4] }
            'softmaxdown' { return 742 + (160 + 4 * $b) * $this.Word($step, 2, 0) }
            'transpose' { return 35 + 4 * $this.Word($step, 2, 0) + 97 * $this.Word($step, 2, 0) * $this.Word($step, 2, 1) }
            'liveweights' { return 33 + 85 * $this.Word($step, 2, 0) }
            'livetables' { return 45 }
            'sharenumbers' { return 680 }
            'layernorm' { return 38 + 6582 * $this.Word($step, 2, 0) }
            'movehalves' { return 394 }
            'splitphases' { return 22 + 204 * $this.Word($step, 2, 0) }
            'joinphases' { return 22 + 204 * $this.Word($step, 2, 0) }
            'backnumbers' { return 68 }
            'linesdown' { return 21 + 167 * $this.Word($step, 2, 0) }
            'linesout' { return 21 + 83 * $this.Word($step, 3, 1) }
            'soundout' { return 34 + (50 + 16 * $b) * $this.Word($step, 3, 0) }
            'pcm' { return 23 + 13 * $this.Word($step, 2, 0) }
        }
        throw [ArgumentException]::new('Nobody has counted ' + $n)
    }
    # Clocks of 1.48 GHz: a vector thread's packets at its share of 1.65 a clock over four, 9.4 for a matrix product, copies at 20 GB/s and a microsecond each.
    [void] Weigh() {
        $this.Costs = [double[]]::new($this.Steps.Count)
        for ([int] $i = 0; $i -lt $this.Costs.Length; $i++) {
            [PhoneStep] $q = $this.Steps[$i]
            if ($q.Kind -eq 6) { $this.Costs[$i] = [double]($q.Given[2] * $q.Given[3]) / 20000000000 * 1480000000 + 1500 + 200 * ($q.Given[3] - 1); continue }
            if ($q.Kind -eq 8) {
                [string[]] $f = $this.Calls.Specs[$q.Kernel].Split(':')
                [int] $pairs = [int]::Parse($f[0]) * [int]::Parse($f[1]) * 2 * [int]::Parse($f[5])
                if ([string]::Equals($f[4], 'image')) { $pairs = $pairs * [int]::Parse($f[6]) }
                $this.Costs[$i] = [double]($q.Given[4] * $pairs) * 9.4 + 100
                continue
            }
            $this.Costs[$i] = $this.PacketsOf($i) / 0.41 + 40
        }
    }
    static [int] Unit([PhoneStep] $q) { if ($q.Kind -eq 8) { return 0 }; if ($q.Kind -eq 6) { return 1 }; return 2 }
    # Whoever is free takes the earliest step that can start, no further ahead than $look steps.
    [void] Share([int] $look) {
        [int] $n = $this.Steps.Count
        [int[]] $wait = [int[]]::new($n)
        [int[]] $first = [int[]]::new($n + 1)
        for ([int] $i = 0; $i -lt $n; $i++) { $wait[$i] = $this.Needs[$i].Length; for ([int] $j = 0; $j -lt $wait[$i]; $j++) { $first[$this.Needs[$i][$j] + 1]++ } }
        for ([int] $i = 0; $i -lt $n; $i++) { $first[$i + 1] += $first[$i] }
        [int[]] $after = [int[]]::new($first[$n])
        [int[]] $fill = [int[]]::new($n)
        for ([int] $i = 0; $i -lt $n; $i++) { for ([int] $j = 0; $j -lt $wait[$i]; $j++) { [int] $k = $this.Needs[$i][$j]; $after[$first[$k] + $fill[$k]] = $i; $fill[$k]++ } }
        [PhoneHeap[]] $ready = [PhoneHeap[]]::new(3)
        [int[]] $free = [int[]]::new(24)            # for each unit, who has nothing to do; the last one in goes first
        [int[]] $idle = [int[]]::new(3)
        for ([int] $u = 0; $u -lt 3; $u++) { $ready[$u] = [PhoneHeap]::Create($n); $idle[$u] = 1 }
        $idle[2] = [PhoneNet]::Workers
        for ([int] $i = 0; $i -lt [PhoneNet]::Workers; $i++) { $free[16 + $i] = $i }
        for ([int] $i = 0; $i -lt $n; $i++) { if ($wait[$i] -eq 0) { $ready[[PhoneProgram]::Unit($this.Steps[$i])].Add(0, $i) } }
        [PhoneHeap] $busy = [PhoneHeap]::Create(16)
        [bool[]] $done = [bool[]]::new($n + 1)
        $this.Who = [int[]]::new($n)
        $this.Queue = [int[]]::new($n)
        [int] $taken = 0
        [int] $low = 0
        [double] $now = 0
        while ($true) {
            for ([int] $u = 0; $u -lt 3; $u++) {
                while ($idle[$u] -gt 0 -and $ready[$u].Count -gt 0 -and $ready[$u].Ids[1] -lt $low + $look) {
                    [int] $i = $ready[$u].Take()
                    $idle[$u]--
                    $this.Who[$i] = $free[8 * $u + $idle[$u]]
                    $this.Queue[$taken] = $i
                    $taken++
                    $busy.Add($now + $this.Costs[$i], $i)
                }
            }
            if ($busy.Count -eq 0) { break }
            $now = $busy.Times[1]
            [int] $i = $busy.Take()
            [int] $u2 = [PhoneProgram]::Unit($this.Steps[$i])
            $done[$i] = $true
            $free[8 * $u2 + $idle[$u2]] = $this.Who[$i]
            $idle[$u2]++
            while ($low -lt $n -and $done[$low]) { $low++ }
            for ([int] $j = $first[$i]; $j -lt $first[$i + 1]; $j++) {
                [int] $k = $after[$j]
                $wait[$k]--
                if ($wait[$k] -eq 0) { $ready[[PhoneProgram]::Unit($this.Steps[$k])].Add(0, $k) }
            }
        }
        [PhoneNet]::Must($taken -eq $n, 'steps that wait for each other')
        $this.Clocks = $now
    }

    # ---- the lists for the phone's threads
    static [PhoneOrder] Order([int] $kind, [int] $a, [int] $b) {
        [PhoneOrder] $o = [PhoneOrder]::new()
        $o.Kind = $kind
        $o.A = $a
        $o.B = $b
        return $o
    }
    [System.Collections.Generic.List[PhoneOrder][]] Threaded() {
        [int] $t6 = [PhoneProgram]::Threads
        [int] $n = $this.Steps.Count
        [int[]] $rank = [int[]]::new($n)
        [int[]] $thread = [int[]]::new($n)
        [int[]] $layer = [int[]]::new($n)
        for ([int] $i = 0; $i -lt $n; $i++) {
            $rank[$this.Queue[$i]] = $i + 1
            [int] $unit = [PhoneProgram]::Unit($this.Steps[$i])
            if ($unit -eq 1) { $thread[$i] = $t6 - 1 } elseif ($unit -eq 2) { $thread[$i] = $this.Who[$i] + 1 }
        }
        for ([int] $l = 0; $l -lt $this.Marks.Count; $l++) { for ([int] $i = $this.Marks[$l]; $i -lt $n; $i++) { $layer[$i] = $l } }
        [System.Collections.Generic.List[PhoneOrder][]] $out = [System.Collections.Generic.List[PhoneOrder][]]::new($t6)
        [int[]] $mark = [int[]]::new($t6)
        for ([int] $t = 0; $t -lt $t6; $t++) { $out[$t] = [System.Collections.Generic.List[PhoneOrder]]::new(); $mark[$t] = -1 }
        [int[]] $know = [int[]]::new($t6 * $t6)      # what each thread knows that each other one has done
        [bool[]] $asked = [bool[]]::new($n + 2)
        [int[]] $need = [int[]]::new($t6)
        [int[]] $turn = [int[]]::new($t6)
        $this.Waits = 0
        for ([int] $o = 0; $o -lt $n; $o++) {
            [int] $i = $this.Queue[$o]
            [int] $t = $thread[$i]
            [int] $many = 0
            [Array]::Clear($need, 0, $t6)
            for ([int] $j = 0; $j -lt $this.Needs[$i].Length; $j++) {      # only the waits that nothing earlier in the thread covers
                [int] $k = $this.Needs[$i][$j]
                [int] $u = $thread[$k]
                if ($u -ne $t -and $rank[$k] -gt [Math]::Max($know[$t * $t6 + $u], $need[$u])) { if ($need[$u] -eq 0) { $turn[$many] = $u; $many++ }; $need[$u] = $rank[$k] }
            }
            while ($mark[$t] -lt $layer[$i]) { $mark[$t]++; $out[$t].Add([PhoneProgram]::Order(3, $mark[$t], 0)) }
            for ([int] $j = 0; $j -lt $many; $j++) {
                [int] $u = $turn[$j]
                $know[$t * $t6 + $u] = $need[$u]
                $asked[$need[$u]] = $true
                $this.Waits++
                $out[$t].Add([PhoneProgram]::Order(1, $u, $need[$u]))
            }
            $out[$t].Add([PhoneProgram]::Order(0, $i, $rank[$i]))
        }
        for ([int] $t = 0; $t -lt $t6; $t++) {
            [System.Collections.Generic.List[PhoneOrder]] $list = [System.Collections.Generic.List[PhoneOrder]]::new()
            for ([int] $j = 0; $j -lt $out[$t].Count; $j++) {
                [PhoneOrder] $q = $out[$t][$j]
                $list.Add($q)
                if ($q.Kind -eq 0 -and $asked[$q.B]) { $list.Add([PhoneProgram]::Order(2, $t, $q.B)) }
            }
            while ($mark[$t] -lt $this.Marks.Count - 1) { $mark[$t]++; $list.Add([PhoneProgram]::Order(3, $mark[$t], 0)) }
            $list.Add([PhoneProgram]::Order(2, $t, $n + 1))
            for ([int] $u = 0; $u -lt $t6; $u++) { if ($u -ne $t) { $list.Add([PhoneProgram]::Order(1, $u, $n + 1)) } }
            $list.Add([PhoneProgram]::Order(3, $this.Marks.Count, 0))
            $out[$t] = $list
        }
        return $out
    }
    # Eight words for each order. Word 0: for each of six arguments 3 bits, its memory, 5 being the job's own page; word 1: which routine.
    [int] Write([byte[]] $to, [int] $at, [System.Collections.Generic.List[PhoneOrder]] $list, [System.Collections.Generic.Dictionary[string,int]] $number) {
        [int[]] $w = [int[]]::new(8)
        for ([int] $i = 0; $i -lt $list.Count; $i++) {
            [PhoneOrder] $o = $list[$i]
            [Array]::Clear($w, 0, 8)
            if ($o.Kind -eq 0) {
                [PhoneStep] $q = $this.Steps[$o.A]
                for ([int] $j = 0; $j -lt 6; $j++) {
                    [int] $from = $j
                    if ($q.Kind -eq 6 -and $j -lt 2) { $from = 1 - $j }      # a copy names where it goes first
                    $w[0] = $w[0] -bor ([int]$this.Kinds[$o.A][$from] -shl (3 * $j))
                    [long] $v = $q.Given[$from]
                    if ($v -gt 2147483647) { $v = $v - 4294967296 }
                    $w[2 + $j] = [int]$v
                }
                if ($q.Kind -ne 6) { $w[1] = $number[$q.Kernel] }
            }
            elseif ($o.Kind -eq 3) { $w[1] = 3; $w[2] = 8 * $o.A }
            else { $w[0] = 5; $w[1] = $o.Kind; $w[2] = 128 * ($o.A + 1); $w[3] = $o.B }
            [Buffer]::BlockCopy($w, 0, $to, $at + 32 * $i, 32)
        }
        return 32 * $list.Count
    }
    # What the phone gets: what is given, the records as they start, and the lists.
    [byte[]] Pack() {
        [System.Collections.Generic.List[PhoneOrder][]] $six = $this.Threaded()
        [System.Collections.Generic.List[PhoneOrder]] $one = [System.Collections.Generic.List[PhoneOrder]]::new()
        [int] $layer = 0
        for ([int] $i = 0; $i -lt $this.Steps.Count; $i++) {
            if ($layer -lt $this.Marks.Count -and $this.Marks[$layer] -eq $i) { $one.Add([PhoneProgram]::Order(3, $layer, 0)); $layer++ }
            $one.Add([PhoneProgram]::Order(0, $i, 0))
        }
        $one.Add([PhoneProgram]::Order(3, $this.Marks.Count, 0))
        $this.Routines = [System.Collections.Generic.List[string]]::new()
        $this.Routines.AddRange([string[]]@('copy', 'wait', 'tell', 'mark'))
        [System.Collections.Generic.Dictionary[string,int]] $number = [System.Collections.Generic.Dictionary[string,int]]::new()
        for ([int] $i = 0; $i -lt $this.Steps.Count; $i++) {
            [string] $n = $this.Steps[$i].Kernel
            if (![string]::IsNullOrEmpty($n) -and !$number.ContainsKey($n)) { $number.Add($n, $this.Routines.Count); $this.Routines.Add($n) }
        }
        [int] $all = $one.Count
        for ([int] $t = 0; $t -lt $six.Length; $t++) { $all += $six[$t].Count }
        [int] $at = $this.FixedBytes + $this.RecordBytes
        [byte[]] $raw = [byte[]]::new([PhoneProgram]::Round($at + 32 * [long]$all, 4096))
        [Array]::Copy($this.Fixed, 0, $raw, 0, $this.Fixed.Length)
        [Array]::Copy($this.Records, 0, $raw, $this.FixedBytes, $this.Records.Length)
        $this.Lists = [PhoneSlice[]]::new(1 + $six.Length)
        for ([int] $t = -1; $t -lt $six.Length; $t++) {
            [System.Collections.Generic.List[PhoneOrder]] $list = $one
            if ($t -ge 0) { $list = $six[$t] }
            [PhoneSlice] $s = [PhoneSlice]::new()
            $s.At = $at
            $s.Count = $list.Count
            $this.Lists[$t + 1] = $s
            $at += $this.Write($raw, $at, $list, $number)
        }
        return $raw
    }
}

# Listens to music through the plain model on the PC and keeps the largest value at every place where the phone needs a step: the phone's numbers have
# 16 bits, so how large a value can get has to be known before. The same layers as in Demucs.ps1, but one after the other, with every value in between at hand.
class PhoneEars {
    [DemucsModel] $Model
    [System.Collections.Generic.Dictionary[string,double[]]] $Tops
    [float[]] $KeysNow                    # for the scores: one attention's queries and keys
    [DemucsGrid] $QueriesNow
    [int] $PlacesNow
    [int] $FilledNow
    [double[]] $ScoresNow
    [int] $HeadNow

    static [PhoneEars] Create([DemucsModel] $demucs) {
        [PhoneEars] $e = [PhoneEars]::new()
        $e.Model = $demucs
        $e.Tops = [System.Collections.Generic.Dictionary[string,double[]]]::new()
        return $e
    }
    [void] Keep([string] $name, [double[]] $v) {
        if (!$this.Tops.ContainsKey($name)) { $this.Tops.Add($name, $v); return }
        [double[]] $old = $this.Tops[$name]
        for ([int] $i = 0; $i -lt $v.Length; $i++) { $old[$i] = [Math]::Max($old[$i], $v[$i]) }
    }
    [void] KeepOne([string] $name, [double] $v) { $this.Keep($name, [PhoneMath]::Full(1, $v)) }
    static [float] Highest([System.Runtime.Intrinsics.Vector512[float]] $top) {
        [float] $most = 0
        for ([int] $l = 0; $l -lt [System.Runtime.Intrinsics.Vector512[float]]::Count; $l++) { $most = [Math]::Max($most, [System.Runtime.Intrinsics.Vector512]::GetElement($top, $l)) }
        return $most
    }
    # The largest size in each row, among $count numbers of each place from $first on.
    static [double[]] Lines([DemucsGrid] $g, [int] $first, [int] $count) {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [double[]] $r = [double[]]::new($g.Rows)
        [float[]] $x = $g.V
        for ([int] $i = 0; $i -lt $g.Rows; $i++) {
            [System.Runtime.Intrinsics.Vector512[float]] $top = [System.Runtime.Intrinsics.Vector512]::Create([float]0)
            [float] $rest = 0
            [int] $p = $g.At + $i * $g.Row + $first
            for ([int] $c = 0; $c -lt $g.Cols; $c++) {
                [int] $j = 0
                while ($j + $lot -le $count) { $top = [System.Runtime.Intrinsics.Vector512]::Max($top, [System.Runtime.Intrinsics.Vector512]::Abs([System.Runtime.Intrinsics.Vector512]::Create($x, $p + $j))); $j += $lot }
                while ($j -lt $count) { $rest = [Math]::Max($rest, [Math]::Abs($x[$p + $j])); $j++ }
                $p += $g.Step
            }
            $r[$i] = [Math]::Max([PhoneEars]::Highest($top), $rest)
        }
        return $r
    }
    # The largest size of each of the first $count channels.
    static [double[]] Each([DemucsGrid] $g, [int] $count) {
        [float[]] $top = [float[]]::new($g.Step)
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        for ([int] $i = 0; $i -lt $g.Rows; $i++) {
            [int] $p = $g.At + $i * $g.Row
            for ([int] $c = 0; $c -lt $g.Cols; $c++) {
                for ([int] $j = 0; $j -lt $g.Step; $j += $lot) { [System.Runtime.Intrinsics.Vector512]::CopyTo([System.Runtime.Intrinsics.Vector512]::Max([System.Runtime.Intrinsics.Vector512]::Create($top, $j), [System.Runtime.Intrinsics.Vector512]::Abs([System.Runtime.Intrinsics.Vector512]::Create($g.V, $p + $j))), $top, $j) }
                $p += $g.Step
            }
        }
        [double[]] $r = [double[]]::new($count)
        for ([int] $c = 0; $c -lt $count; $c++) { $r[$c] = $top[$c] }
        return $r
    }
    # A whole tensor's largest value and, on the spectrum's side, each line's.
    [void] Hear([string] $name, [DemucsGrid] $g) {
        [double[]] $l = [PhoneEars]::Lines($g, 0, $g.Step)
        if ($g.Rows -gt 1) { $this.Keep($name + '.lines', $l) }
        $this.KeepOne($name, [PhoneMath]::Largest($l))
    }
    # Normalises $rows rows at a time.
    [void] Normalize([DemucsGrid] $g, [int] $channels, [string] $norm, [bool] $whole) {
        [double[]] $sums = [double[]]::new(2 * $g.Rows)
        for ([int] $r = 0; $r -lt $g.Rows; $r++) { [DemucsLoops]::MeasureTile($g.V, $g.At + $r * $g.Row, $g.Cols * $g.Step, $sums, $r) }
        [double[]] $level = $null
        if ($whole) { $level = [DemucsJob]::Join($sums, 0, $g.Rows, [double]$g.Rows * $g.Cols * $channels) }
        for ([int] $r = 0; $r -lt $g.Rows; $r++) {
            if (!$whole) { $level = [DemucsJob]::Join($sums, $r, 1, [double]$g.Cols * $channels) }
            [DemucsLoops]::ScaleTile($g.V, $g.At + $r * $g.Row, $g.Step, $g.Cols, $level[0], $level[1], $this.Model.Norms[$norm])
        }
    }
    [void] Gelu([DemucsGrid] $g) { $this.Model.Crew.Run($this.Model.Each($g, $g, 1), $g.Rows * $g.Tiles) }
    [void] Residual([DemucsGrid] $x, [string] $name, [int] $channels) {
        [DemucsModel] $m = $this.Model
        [int[]] $here = [int[]]::new(1)
        $this.Hear($name + '.dconv.in', $x)
        for ([int] $i = 0; $i -lt 2; $i++) {
            [string] $q = $name + '.dconv.layers.' + $i.ToString() + '.'
            if ($i -eq 1) { $this.Hear($q + '0.in', $x) }
            [DemucsGrid] $h = $m.Grid($x.Rows, $x.Cols, $m.Mixers[$q + '0'].Step)
            [double[]] $none = $m.Mix($x, $q + '0', [DemucsModel]::Reach(-1, 3, ($i + 1) * $x.Step), $h, 1, 1, 0)
            $this.Hear($q + '0.out', $h)
            $this.Normalize($h, $channels -shr 3, $q + '1', $false)
            $this.Hear($q + '1.out', $h)
            $this.Gelu($h)
            $this.Hear($q + '2.out', $h)
            [DemucsGrid] $y = $m.Grid($x.Rows, $x.Cols, $m.Mixers[$q + '3'].Step)
            $none = $m.Mix($h, $q + '3', $here, $y, 1, 1, 0)
            $this.Hear($q + '3.out', $y)
            $this.Normalize($y, 2 * $channels, $q + '4', $false)
            $this.Keep($q + '5.each', [PhoneEars]::Each($y, $channels))
            for ([int] $r = 0; $r -lt $x.Rows; $r++) { [DemucsLoops]::AddGated($y.V, $y.At + $r * $y.Row, $x.Step, $x.Cols, $m.Scales[$q + '6.scale'], 1, $x.V, $x.At + $r * $x.Row) }
            $m.Free($h)
            $m.Free($y)
        }
        $this.Hear($name + '.dconv.out', $x)
    }
    # The convolution to twice the channels: what it gives, and then the same through its gate.
    [DemucsGrid] Rewrite([DemucsGrid] $x, [string] $name, [int] $channels, [int[]] $taps) {
        [DemucsModel] $m = $this.Model
        [int] $step = $m.Mixers[$name + '.rewrite'].Step
        [DemucsGrid] $w = $m.Grid($x.Rows, $x.Cols, $step)
        [double[]] $none = $m.Mix($x, $name + '.rewrite', $taps, $w, 1, 1, 0)
        $this.Keep($name + '.rewrite.each', [PhoneEars]::Each($w, $channels))
        if ($x.Rows -gt 1) { $this.Keep($name + '.conv.value', [PhoneEars]::Lines($w, 0, $channels)) }
        [DemucsGrid] $z = $m.Grid($x.Rows, $x.Cols, $step -shr 1)
        for ([int] $r = 0; $r -lt $x.Rows; $r++) { [DemucsLoops]::AddGated($w.V, $w.At + $r * $w.Row, $z.Step, $z.Cols, $m.Ones, 0, $z.V, $z.At + $r * $z.Row) }
        $m.Free($w)
        return $z
    }
    [DemucsGrid] Encoder([DemucsGrid] $x, [string] $name, [int] $channels) {
        [DemucsModel] $m = $this.Model
        [int] $step = $m.Mixers[$name + '.conv'].Step
        [DemucsGrid] $y = $null
        [double[]] $none = $null
        if ($x.Rows -eq 1) {
            $y = $m.Grid(1, [int][Math]::Ceiling([double]$x.Cols / 4), $step)
            $none = $m.Mix($x, $name + '.conv', [DemucsModel]::Reach(-2, 8, $x.Step), $y, 1, 4, 0)
        } else {
            $y = $m.Grid([int]($x.Rows / 4), $x.Cols, $step)
            $none = $m.Mix($x, $name + '.conv', [DemucsModel]::Reach(-2, 8, $x.Row), $y, 4, 1, 0)
        }
        $this.Hear($name + '.conv.out', $y)
        if ([string]::Equals($name, 'tencoder.0')) { $this.Keep($name + '.conv.each', [PhoneEars]::Each($y, $channels)) }
        $this.Gelu($y)
        $this.Residual($y, $name, $channels)
        [DemucsGrid] $z = $this.Rewrite($y, $name, $channels, [int[]]::new(1))
        $m.Free($y)
        $this.Hear($name + '.out', $z)
        return $z
    }
    [DemucsGrid] Decoder([DemucsGrid] $x, [DemucsGrid] $skip, [string] $name, [int] $channels, [int] $cols, [bool] $last) {
        [DemucsModel] $m = $this.Model
        [bool] $waveform = $x.Rows -eq 1
        [int] $c = $x.Step
        $this.Hear($name + '.in', $x)
        $m.Add($x, $skip)
        $this.Hear($name + '.rewrite.in', $x)
        [int[]] $taps = [DemucsModel]::Reach(-1, 3, $c)
        if (!$waveform) {
            $taps = [int[]]::new(9)
            for ([int] $i = 0; $i -lt 9; $i++) { $taps[$i] = ([int][Math]::Floor($i / 3.0) - 1) * $x.Row + ($i % 3 - 1) * $c }
        }
        [DemucsGrid] $y = $this.Rewrite($x, $name, $channels, $taps)
        $this.Residual($y, $name, $channels)
        [int] $step = $m.Mixers[$name + '.conv_tr.0'].Step
        [int] $rows = 1
        [int] $jump = $y.Step
        if (!$waveform) { $rows = 4 * $y.Rows; $jump = $y.Row }
        [DemucsGrid] $z = $m.Grid($rows, $cols, $step)
        for ([int] $p = 0; $p -lt 4; $p++) {
            [DemucsGrid] $part = [DemucsGrid]::new()
            $part.V = $z.V
            $part.Rows = $y.Rows
            $part.Cols = $y.Cols
            $part.Step = $step
            $part.Row = 4 * $z.Row
            $part.At = $z.At + $p * $z.Row
            if ($waveform) { $part.Cols = [int][Math]::Ceiling(($cols - $p) / 4.0); $part.Step = 4 * $step; $part.Row = $z.Row; $part.At = $z.At + $p * $step }
            $part.Tiles = [int][Math]::Ceiling([double]$part.Cols / 48)
            [int[]] $two = [int[]]::new(2)
            if ($p -lt 2) { $two[1] = -$jump } else { $two[0] = $jump }
            [double[]] $none = $m.Mix($y, $name + '.conv_tr.' + $p.ToString(), $two, $part, 1, 1, 0)
        }
        $m.Free($y)
        $this.Hear($name + '.conv_tr.out', $z)
        if (!$last) { $this.Gelu($z) }
        $this.Hear($name + '.out', $z)
        return $z
    }
    # The largest size of any query times any key in each head, each head on whichever thread is free. In base-2 logarithms, as the phone has them.
    [void] Score() {
        [int] $lot = [System.Runtime.Intrinsics.Vector512[float]]::Count
        [float[]] $share = [float[]]::new(24 * $this.FilledNow)
        [float[]] $none = [float[]]::new(0)
        [float[]] $k = [float[]]::new(48 * $this.FilledNow)
        [DemucsGrid] $g = $this.QueriesNow
        while ($true) {
            [System.Threading.Monitor]::Enter($this)
            [int] $h = $this.HeadNow
            $this.HeadNow = $h + 1
            [System.Threading.Monitor]::Exit($this)
            if ($h -ge 8) { return }
            [Array]::Copy($this.KeysNow, $h * 48 * $this.FilledNow, $k, 0, $k.Length)
            [float] $most = 0
            for ([int] $r = 0; $r -lt $g.Rows; $r++) {
                for ([int] $c = 0; $c -lt $g.Cols; $c += 24) {
                    [int] $n = [Math]::Min(24, $g.Cols - $c)
                    [DemucsLoops]::MixTile($g.V, $g.At + $r * $g.Row + $c * 384 + $h * 48, 384, [int[]]::new(1), 48, $k, $none, $share, 0, $this.FilledNow, $n, [int]($this.FilledNow / $lot))
                    for ([int] $q = 0; $q -lt $n; $q++) {
                        [int] $at = $q * $this.FilledNow
                        [int] $end = $at + $this.PlacesNow
                        [System.Runtime.Intrinsics.Vector512[float]] $top = [System.Runtime.Intrinsics.Vector512]::Create([float]0)
                        while ($at + $lot -le $end) { $top = [System.Runtime.Intrinsics.Vector512]::Max($top, [System.Runtime.Intrinsics.Vector512]::Abs([System.Runtime.Intrinsics.Vector512]::Create($share, $at))); $at += $lot }
                        while ($at -lt $end) { $most = [Math]::Max($most, [Math]::Abs($share[$at])); $at++ }
                        $most = [Math]::Max($most, [PhoneEars]::Highest($top))
                    }
                }
            }
            $this.ScoresNow[$h] = $most / [Math]::Sqrt(48) / [Math]::Log(2)
        }
    }
    static [double[]] Heads([double[]] $each, [int] $first) {
        [double[]] $r = [double[]]::new(8)
        for ([int] $h = 0; $h -lt 8; $h++) { $r[$h] = [PhoneMath]::Largest([PhoneMath]::Part($each, $first + 48 * $h, 48)) }
        return $r
    }
    [DemucsGrid] Listen([DemucsGrid] $x, [DemucsGrid] $other, [string] $name) {
        [DemucsModel] $m = $this.Model
        [int[]] $here = [int[]]::new(1)
        [bool] $cross = $null -ne $other
        [string] $by = $name + '.self_attn'
        [string] $second = $name + '.norm2'
        if ($cross) { $by = $name + '.cross_attn' }
        [DemucsGrid] $n = $m.Places($x, $name + '.norm1')
        $this.Hear($name + '.norm1.out', $n)
        [DemucsGrid] $q = $m.Grid($x.Rows, $x.Cols, 384)
        [double[]] $none = $m.Mix($n, $by + '.query', $here, $q, 1, 1, 0)
        if ($cross) { $m.Free($n); $n = $m.Places($other, $second); $this.Hear($second + '.out', $n); $second = $name + '.norm3' }
        [DemucsGrid] $kv = $m.Grid($n.Rows, $n.Cols, 768)
        $none = $m.Mix($n, $by + '.key_value', $here, $kv, 1, 1, 0)
        $m.Free($n)
        [double[]] $each = [PhoneEars]::Each($kv, 768)
        $this.Keep($by + '.heads.0', [PhoneEars]::Heads([PhoneEars]::Each($q, 384), 0))
        $this.Keep($by + '.heads.1', [PhoneEars]::Heads($each, 0))
        $this.Keep($by + '.heads.2', [PhoneEars]::Heads($each, 384))
        [DemucsGrid] $y = $m.Grid($x.Rows, $x.Cols, 384)
        [DemucsJob] $j = $m.Job('LayOut', $kv, $y)
        [int] $pair = 2 * [System.Runtime.Intrinsics.Vector512[float]]::Count
        $j.Places = $kv.Rows * $kv.Cols
        $j.Filled = [int][Math]::Ceiling([double]$j.Places / $pair) * $pair
        [DemucsGrid] $keys = $m.Room('keys ' + $j.Filled.ToString(), $j.Filled * 384)
        [DemucsGrid] $values = $m.Room('values ' + $j.Places.ToString(), $j.Places * 384)
        $j.ListA = $keys.V
        $j.ListB = $values.V
        $m.Crew.Run($j, 8)
        $m.Free($kv)
        $this.KeysNow = $keys.V
        $this.QueriesNow = $q
        $this.PlacesNow = $j.Places
        $this.FilledNow = $j.Filled
        $this.ScoresNow = [double[]]::new(8)
        $this.HeadNow = 0
        [Action] $go = [Action][Delegate]::CreateDelegate([Action], $this, 'Score')
        [System.Threading.Tasks.Task[]] $others = [System.Threading.Tasks.Task[]]::new($m.Crew.Threads - 1)
        for ([int] $i = 0; $i -lt $others.Length; $i++) { $others[$i] = [System.Threading.Tasks.Task]::Run($go) }
        $this.Score()
        [System.Threading.Tasks.Task]::WaitAll($others)
        $this.Keep($by + '.heads.3', $this.ScoresNow)
        $j.Kind = 'Attend'
        $j.GridIn = $q
        $m.Crew.Run($j, 8 * $x.Rows * [int][Math]::Ceiling($x.Cols / 24.0))
        $m.Free($keys)
        $m.Free($values)
        [DemucsGrid] $z = $x
        if ($cross) { $z = $m.Grid($x.Rows, $x.Cols, 384); [Array]::Copy($x.V, $z.V, $x.V.Length) }
        $none = $m.Mix($y, $by + '.out_proj', $here, $q, 1, 1, 0)
        $this.Hear($by + '.out', $q)
        $this.AddScaled($z, $q, $name + '.gamma_1.scale')
        $this.Hear($second + '.in', $z)
        $m.Free($y)
        $m.Free($q)
        $n = $m.Places($z, $second)
        $this.Hear($second + '.out', $n)
        [DemucsGrid] $broad = $m.Grid($x.Rows, $x.Cols, 1536)
        $none = $m.Mix($n, $name + '.linear1', $here, $broad, 1, 1, 0)
        $this.Hear($name + '.linear1.out', $broad)
        $this.Gelu($broad)
        $none = $m.Mix($broad, $name + '.linear2', $here, $n, 1, 1, 0)
        $m.Free($broad)
        $this.Hear($name + '.linear2.out', $n)
        $this.AddScaled($z, $n, $name + '.gamma_2.scale')
        $m.Free($n)
        $this.Hear($name + '.norm_out.in', $z)
        $this.Normalize($z, 384, $name + '.norm_out', $true)
        $this.Hear($name + '.norm_out.out', $z)
        return $z
    }
    [void] AddScaled([DemucsGrid] $x, [DemucsGrid] $y, [string] $scale) {
        [DemucsJob] $j = $this.Model.Each($x, $y, 4)
        $j.Scale1 = $this.Model.Scales[$scale]
        $this.Model.Crew.Run($j, $x.Rows * $x.Tiles)
    }
    # One piece: all of left, then all of right. Returns its stems.
    [float[]] Listen([float[]] $mix) {
        [DemucsModel] $m = $this.Model
        [int] $size = 343980
        [DemucsGrid] $t = $m.Grid(1, $size, 2)
        [double] $top = 0
        for ([int] $i = 0; $i -lt $size; $i++) { $t.V[$t.At + 2 * $i] = $mix[$i]; $t.V[$t.At + 2 * $i + 1] = $mix[$size + $i]; $top = [Math]::Max($top, [Math]::Max([Math]::Abs($mix[$i]), [Math]::Abs($mix[$size + $i]))) }
        $this.KeepOne('mix', $top)
        [DemucsGrid] $woven = $m.Room('woven', 2 * $size)
        [Array]::Copy($t.V, $t.At, $woven.V, 0, 2 * $size)
        [DemucsGrid] $f = $m.Grid(2048, 336, 4)
        [DemucsJob] $j = $m.Job('ToSpectrum', $f, $f)
        $j.ListA = $woven.V
        $j.Places = $size
        $m.Crew.Run($j, [int][Math]::Ceiling(336.0 / [System.Runtime.Intrinsics.Vector512[float]]::Count))
        $m.Free($woven)
        $this.Keep('mag.lines', [PhoneEars]::Lines($f, 0, 4))
        # The first convolution before the mean is taken out, and without what it adds
        [DemucsGrid] $raw = $m.Grid(512, 336, $m.Mixers['encoder.0.conv'].Step)
        [double[]] $none = $m.Mix($f, 'encoder.0.conv', [DemucsModel]::Reach(-2, 8, $f.Row), $raw, 4, 1, 0)
        [float[]] $less = [float[]]::new($raw.Step)
        for ([int] $c = 0; $c -lt $less.Length; $c++) { $less[$c] = -$m.Mixers['encoder.0.conv'].Bias[$c] }
        for ([int] $r = 0; $r -lt 512; $r++) { for ([int] $c = 0; $c -lt 336; $c++) { [DemucsLoops]::AddTile($raw.V, $raw.At + $r * $raw.Row + $c * $raw.Step, $less, 0, $raw.Step, 1, $m.Ones) } }
        $this.Keep('encoder.0.conv.raw', [PhoneEars]::Lines($raw, 0, $raw.Step))
        $m.Free($raw)
        [float[]] $wasF = $m.Settle($f)
        [float[]] $wasT = $m.Settle($t)
        $this.KeepOne('mix.stat.1', $wasT[1])
        [DemucsGrid[]] $skip = [DemucsGrid[]]::new(4)
        [DemucsGrid[]] $skipT = [DemucsGrid[]]::new(4)
        [int[]] $lengths = [int[]]::new(4)
        for ([int] $i = 0; $i -lt 4; $i++) {
            [string] $s = $i.ToString()
            $lengths[$i] = $t.Cols
            $skip[$i] = $this.Encoder($f, 'encoder.' + $s, 48 -shl $i)
            $skipT[$i] = $this.Encoder($t, 'tencoder.' + $s, 48 -shl $i)
            if ($i -eq 0) { $m.Free($f); $m.Free($t); $m.Add($skip[0], $m.Frequencies) }
            $f = $skip[$i]
            $t = $skipT[$i]
        }
        $f = $m.Places($f, 'crosstransformer.norm_in')
        $this.Hear('crosstransformer.norm_in.out', $f)
        $m.Add($f, $m.Positions)
        $t = $m.Places($t, 'crosstransformer.norm_in_t')
        $this.Hear('crosstransformer.norm_in_t.out', $t)
        $m.Add($t, $m.PositionsT)
        for ([int] $i = 0; $i -lt 5; $i++) {
            [string] $s = $i.ToString()
            if ($i % 2 -eq 1) {
                [DemucsGrid] $f2 = $this.Listen($f, $t, 'crosstransformer.layers.' + $s)
                [DemucsGrid] $t2 = $this.Listen($t, $f, 'crosstransformer.layers_t.' + $s)
                $m.Free($f)
                $m.Free($t)
                $f = $f2
                $t = $t2
            } else {
                $f = $this.Listen($f, $null, 'crosstransformer.layers.' + $s)
                $t = $this.Listen($t, $null, 'crosstransformer.layers_t.' + $s)
            }
        }
        for ([int] $i = 0; $i -lt 4; $i++) {
            [string] $s = $i.ToString()
            [DemucsGrid] $g = $this.Decoder($f, $skip[3 - $i], 'decoder.' + $s, 384 -shr $i, 336, $i -eq 3)
            $m.Free($f)
            $m.Free($skip[3 - $i])
            $f = $g
            $g = $this.Decoder($t, $skipT[3 - $i], 'tdecoder.' + $s, 384 -shr $i, $lengths[3 - $i], $i -eq 3)
            $m.Free($t)
            $m.Free($skipT[3 - $i])
            $t = $g
        }
        # Back to sound: first what the spectrum's side gives alone, then with the other side.
        [double] $edge = 0
        for ([int] $r = 0; $r -lt $f.Rows; $r++) {
            for ([int] $c = 0; $c -lt $f.Cols; $c++) { for ([int] $k = 0; $k -lt 24; $k++) { $edge = [Math]::Max($edge, [Math]::Abs($f.V[$f.At + $r * $f.Row + $c * $f.Step + $k] * $wasF[1] + $wasF[0])) } }
        }
        $this.KeepOne('zout', $edge)
        [DemucsGrid] $frames = $m.Room('frames', 6 * 336 * 8192)
        $j = $m.Job('FromSpectrum', $f, $f)
        $j.ListA = $frames.V
        $j.Base = $wasF[0]
        $j.Gain = $wasF[1]
        $m.Crew.Run($j, [int](2016 / [System.Runtime.Intrinsics.Vector512[float]]::Count))
        $m.Free($f)
        [float[]] $stems = [float[]]::new(12 * $size)
        $j = $m.Job('JoinSides', $t, $t)
        $j.ListA = $frames.V
        $j.ListB = $stems
        $j.Places = $size
        for ([int] $round = 0; $round -lt 2; $round++) {
            if ($round -eq 1) { $j.Base = $wasT[0]; $j.Gain = $wasT[1] }
            $m.Crew.Run($j, 2016)
            [float] $most = 0
            for ([int] $i = 0; $i -lt $stems.Length; $i++) { $most = [Math]::Max($most, [Math]::Abs($stems[$i])) }
            if ($round -eq 0) { $this.KeepOne('ispec', $most) } else { $this.KeepOne('out', $most) }
        }
        $m.Free($t)
        $m.Free($frames)
        return $stems
    }

    # A song at another speed, so that its notes fall on other lines: $up samples for every $down. Both channels, one after the other.
    static [float[]] Resampled([float[]] $x, [int] $up, [int] $down) {
        [int] $n = $x.Length -shr 1
        [int] $many = [int][Math]::Floor([double]$n * $up / $down)
        [float[]] $y = [float[]]::new(2 * $many)
        [double] $cut = [Math]::Min(1.0, [double]$up / $down) * 0.945
        [int] $half = [int][Math]::Ceiling(24 / $cut)
        [float[]] $w = [float[]]::new($up * 2 * $half)      # a sinc under a cosine-squared window, for each place between two samples
        for ([int] $p = 0; $p -lt $up; $p++) {
            [double] $sum = 0
            for ([int] $k = 0; $k -lt 2 * $half; $k++) {
                [double] $d = $k - $half + 1 - [double]$p / $up
                [double] $v = $cut
                if ($d -ne 0) { $v = [Math]::Sin([Math]::PI * $d * $cut) / ([Math]::PI * $d) }
                [double] $c = [Math]::Cos([Math]::PI * $d / (2 * $half))
                $v = $v * $c * $c
                $w[$p * 2 * $half + $k] = [float]$v
                $sum += $v
            }
            for ([int] $k = 0; $k -lt 2 * $half; $k++) { $w[$p * 2 * $half + $k] = [float]($w[$p * 2 * $half + $k] / $sum) }
        }
        for ([int] $i = 0; $i -lt $many; $i++) {
            [long] $at = [long]$i * $down
            [int] $p = [int]($at % $up)
            [int] $from = [int](($at - $p) / $up) - $half + 1
            for ([int] $c = 0; $c -lt 2; $c++) {
                [float] $sum = 0
                for ([int] $k = [Math]::Max(0, -$from); $k -lt [Math]::Min(2 * $half, $n - $from); $k++) { $sum += $x[$c * $n + $from + $k] * $w[$p * 2 * $half + $k] }
                $y[$c * $many + $i] = $sum
            }
        }
        return $y
    }
    static [float[]] Piece([float[]] $x, [int] $at) {
        [int] $n = $x.Length -shr 1
        [float[]] $y = [float[]]::new(687960)
        for ([int] $c = 0; $c -lt 2; $c++) { [Array]::Copy($x, $c * $n + $at, $y, $c * 343980, [Math]::Min(343980, $n - $at)) }
        return $y
    }
    # As loud as Demucs makes every song: the middle of both channels has mean 0 and deviation 1.
    static [void] Level([float[]] $x) {
        [int] $n = $x.Length -shr 1
        [double] $sum = 0
        [double] $square = 0
        for ([int] $i = 0; $i -lt $n; $i++) { [double] $v = 0.5 * ([double]$x[$i] + $x[$n + $i]); $sum += $v; $square += $v * $v }
        [double] $mean = $sum / $n
        [double] $gain = 1 / [Math]::Sqrt([Math]::Max($square / $n - $mean * $mean, 0.000000000001))
        for ([int] $i = 0; $i -lt $x.Length; $i++) { $x[$i] = [float](($x[$i] - $mean) * $gain) }
    }
    # What the phone needs to know, with room to spare. Lines of the spectrum differ thousands of times in level, and a quiet one's rounding comes back as
    # loud as a loud one's after its norm. So every bit of room costs 6 dB, and a line that is louder than its room is cut off, which costs more. Most places
    # get 15% above the loudest that was heard; songs differ most in the first and in the last layer.
    [void] Tell([PhoneModel] $to) {
        foreach ($name in $this.Tops.Keys) { $to.Tops[$name] = $this.Tops[$name] }
        [double[]] $m = [double[]]::new(2056)
        [Array]::Copy($this.Tops['mag.lines'], 0, $m, 2, 2048)
        [double[]] $eight = [double[]]::new(512)      # a line of the first tensor holds eight of the spectrum
        for ([int] $l = 0; $l -lt 512; $l++) { for ([int] $i = 0; $i -lt 8; $i++) { $eight[$l] = [Math]::Max($eight[$l], $m[4 * $l + $i]) } }
        $to.Tops['peak mag'] = [PhoneMath]::Times($eight, 1.15 * 1.2)
        $to.Tops['peak encoder.0.conv.raw'] = [PhoneMath]::Times($this.Tops['encoder.0.conv.raw'], 1.15)
        [string[]] $each = [string[]]@('.dconv.in', '.dconv.layers.0.0.out', '.dconv.layers.1.0.out', '.dconv.layers.1.0.in', '.dconv.out')
        for ([int] $k = 0; $k -lt 4; $k++) {
            for ([int] $side = 0; $side -lt 2; $side++) {
                [string] $n = 'encoder.' + $k.ToString()
                [double] $room = 1.15
                if ($side -eq 1) { $n = 'decoder.' + $k.ToString(); if ($k -eq 3) { $room = 2.3 } }
                for ([int] $i = 0; $i -lt $each.Length; $i++) { $to.Tops['peak ' + $n + $each[$i]] = [PhoneMath]::Times($this.Tops[$n + $each[$i] + '.lines'], $room) }
                $to.Tops['peak ' + $n + '.conv.value'] = [PhoneMath]::Times($this.Tops[$n + '.conv.value'], 1.15)
            }
            [string] $e = 'encoder.' + $k.ToString()
            [string] $d = 'decoder.' + $k.ToString()
            [double] $last = 1.15
            if ($k -eq 3) { $last = 4.6 }
            $to.Tops['peak ' + $e + '.conv.out'] = [PhoneMath]::Times($this.Tops[$e + '.conv.out.lines'], 1.15)
            $to.Tops['peak ' + $e + '.end'] = [PhoneMath]::Times($this.Tops[$e + '.out.lines'], 1.15)
            $to.Tops['peak ' + $d + '.conv_tr.kept'] = [PhoneMath]::Times($this.Tops[$d + '.conv_tr.out.lines'], $last)
            $to.Tops['peak ' + $d + '.mid'] = [PhoneMath]::Times($this.Tops[$d + '.rewrite.in.lines'], 1.15)
            $to.Tops['peak ' + $d + '.out'] = [PhoneMath]::Times($this.Tops[$d + '.out.lines'], 1.15)
        }
    }
}
# What goes to the phone and what comes back.
class PhoneSound {
    static [int] $Size = 343980
    static [short[]] Whole([float[]] $x, [double] $by) {
        [short[]] $y = [short[]]::new($x.Length)
        for ([int] $i = 0; $i -lt $x.Length; $i++) { $y[$i] = [short][Math]::Max(-32768.0, [Math]::Min(32767.0, [Math]::Round($x[$i] * $by))) }
        return $y
    }
    # Six stems of 16-bit stereo, 344,000 samples each, to stems as the plain model leaves them: a stem after a stem, left and then right.
    static [float[]] Stems([byte[]] $raw, [int] $from, [double] $step) {
        [float[]] $y = [float[]]::new(12 * [PhoneSound]::Size)
        for ([int] $s = 0; $s -lt 6; $s++) {
            [int] $p = $from + $s * 1376000
            [int] $q = 2 * $s * [PhoneSound]::Size
            for ([int] $i = 0; $i -lt [PhoneSound]::Size; $i++) {
                $y[$q + $i] = [float]([BitConverter]::ToInt16($raw, $p) * $step)
                $y[$q + [PhoneSound]::Size + $i] = [float]([BitConverter]::ToInt16($raw, $p + 2) * $step)
                $p += 4
            }
        }
        return $y
    }
    # For each stem how far $got is from $want, in decibels under $want itself, and then under all six together.
    static [double[]] Compare([float[]] $got, [float[]] $want) {
        [double[]] $r = [double[]]::new(12)
        [int] $n = 2 * [PhoneSound]::Size
        [double] $mix = 0
        for ([int] $i = 0; $i -lt $n; $i++) { [double] $sum = 0; for ([int] $s = 0; $s -lt 6; $s++) { $sum += $want[$s * $n + $i] }; $mix += $sum * $sum }
        for ([int] $s = 0; $s -lt 6; $s++) {
            [double] $signal = 0.000000001
            [double] $noise = 0.000000001
            for ([int] $i = $s * $n; $i -lt ($s + 1) * $n; $i++) { [double] $d = [double]$got[$i] - $want[$i]; $noise += $d * $d; $signal += [double]$want[$i] * $want[$i] }
            $r[$s] = 10 * [Math]::Log10($signal / $noise)
            $r[6 + $s] = 10 * [Math]::Log10($mix / $noise)
        }
        return $r
    }
    # Two halves, left and right, from left and right by turns.
    static [float[]] Apart([byte[]] $raw) {
        [int] $n = $raw.Length -shr 3
        [float[]] $x = [float[]]::new(2 * $n)
        [Buffer]::BlockCopy($raw, 0, $x, 0, 8 * $n)
        [float[]] $y = [float[]]::new(2 * $n)
        for ([int] $i = 0; $i -lt $n; $i++) { $y[$i] = $x[2 * $i]; $y[$n + $i] = $x[2 * $i + 1] }
        return $y
    }
    static [void] Save([string] $path, [float[]] $stems, [int] $stem, [double] $gain) {
        [int] $n = [PhoneSound]::Size
        [float[]] $y = [float[]]::new(2 * $n)
        for ([int] $i = 0; $i -lt $n; $i++) { $y[2 * $i] = [float]($stems[2 * $stem * $n + $i] * $gain); $y[2 * $i + 1] = [float]($stems[(2 * $stem + 1) * $n + $i] * $gain) }
        [System.IO.FileStream] $f = [System.IO.File]::Create($path)
        try { [DemucsSong]::Head($f, $n); [DemucsSong]::Put($y, $y.Length, $f) } finally { $f.Dispose() }
    }
}
