#requires -Version 7.7
# A small procedure for the 512 numbers per phone that the original text encoder makes.
# The first window reads only symbols, so its products are kept as a table. Each later matrix is kept only where its
# products really go, weighed by how far each direction moves the output.

$ErrorActionPreference = 'Stop'

# One matrix. Rank 0 is the matrix itself. Otherwise Weights holds Rank rows that read the source, then the rows that write.
class StudentTextPart {
    [string] $Name
    [int] $Rows
    [int] $Columns
    [int] $Rank
    [single[]] $Weights
    [single[]] $Bias
}
class StudentTextModel {
    # Token ids with a place in the table, in order.
    [int[]] $Symbols
    [single[]] $Table
    [single[]] $Gain
    [single[]] $Shift
    # Two windows, then the forward and backward gates.
    [StudentTextPart[]] $Parts
    [string] $Origin
    [int] Count() { $n = $this.Table.Length + $this.Gain.Length + $this.Shift.Length; foreach ($p in $this.Parts) { $n += $p.Weights.Length + $p.Bias.Length }; return $n }
}

# The original engine's arrays (Kokoro.TextEncoder.psm1) laid out with each window's and each gate's inputs side by side.
function Open-StudentTextOriginal {
    param([Parameter(Mandatory)] $Engine, [Parameter(Mandatory)][string] $Origin, [Parameter(Mandatory)][int[]] $Symbols, [Parameter(Mandatory)][type] $Operation)
    $windows = foreach ($layer in 0..2) {
        $weights = [single[]]::new(1310720)
        for ($row = 0; $row -lt 512; $row++) {
            $from = $layer * 1310720 + $row * 2560
            for ($c = 0; $c -lt 512; $c++) { for ($tap = 0; $tap -lt 5; $tap++) { $weights[$row * 2560 + $tap * 512 + $c] = $Engine.ConvWeights[$from + $c * 5 + $tap] } }
        }
        $bias = [single[]]::new(512); [Array]::Copy($Engine.ConvBias, 512 * $layer, $bias, 0, 512)
        [StudentTextPart]@{ Name = "window $($layer + 1)"; Rows = 512; Columns = 2560; Weights = $weights; Bias = $bias }
    }
    $gates = foreach ($way in 0, 1) {
        $weights = [single[]]::new(1024 * 768); $bias = [single[]]::new(1024)
        for ($row = 0; $row -lt 1024; $row++) {
            $at = $way * 1024 + $row; $bias[$row] = $Engine.InputBias[$at] + $Engine.HiddenBias[$at]
            [Array]::Copy($Engine.InputWeights, 512 * $at, $weights, 768 * $row, 512); [Array]::Copy($Engine.HiddenWeights, 256 * $at, $weights, 768 * $row + 512, 256)
        }
        [StudentTextPart]@{ Name = ('forward', 'backward')[$way]; Rows = 1024; Columns = 768; Weights = $weights; Bias = $bias }
    }
    # The first window's products for each symbol at each of the five places. Its own bias joins the middle place.
    $count = $Symbols.Length; $table = [single[]]::new(2560 * $count); $column = [single[]]::new(2560)
    for ($tap = 0; $tap -lt 5; $tap++) { for ($s = 0; $s -lt $count; $s++) {
        $to = 512 * ($tap * $count + $s); [Array]::Clear($column); [Array]::Copy($Engine.Embedding, 512 * $Symbols[$s], $column, 512 * $tap, 512)
        if ($tap -eq 2) { [Array]::Copy($windows[0].Bias, 0, $table, $to, 512) }
        $Operation::Project($windows[0].Weights, 0, 512, 2560, $column, 0, $table, $to)
    } }
    [StudentTextModel]@{ Symbols = $Symbols; Table = $table; Gain = [single[]]$Engine.Gamma.Clone(); Shift = [single[]]$Engine.Beta.Clone(); Parts = @($windows[1], $windows[2], $gates[0], $gates[1]); Origin = $Origin }
}

# The second window done in two shares (StudentBentOperation). Its inputs are a fifth of their unbent value, which table rows
# give, plus four fifths of it where it is above zero. The relation is exact for the matrix and for any reduction of it.
class StudentTextSplit {
    # Outputs of the two shares: 512, or the part's rank.
    [int] $Width
    # What one symbol adds through each place the window reads (5), from each place around that one (5).
    [single[]] $Table
    [single[]] $Steady
    [single[]] $Bias
    # The same matrix, in blocks of outputs.
    [single[]] $Weights
    # Width numbers to 512, in blocks too, when the part is reduced.
    [single[]] $Expand
    [single[]] $Last
}
function Split-StudentTextWindow {
    param([Parameter(Mandatory)][StudentTextModel] $Model, [Parameter(Mandatory)][type] $Operation)
    $part = $Model.Parts[0]; $width = $part.Rank ? $part.Rank : 512; $block = 8 * [Numerics.Vector[single]]::Count; if ($width % $block) { throw "A width of $width does not divide into blocks of $block." }
    $count = $Model.Symbols.Length; $split = [StudentTextSplit]@{ Width = $width; Table = [single[]]::new(25 * $count * $width); Steady = [single[]]::new(5 * $width); Weights = [single[]]::new($width * 2560) }
    if ($part.Rank) { $split.Bias = [single[]]::new($width); $split.Last = $part.Bias; $split.Expand = [single[]]::new(512 * $width); for ($row = 0; $row -lt 512; $row++) { for ($c = 0; $c -lt $width; $c++) { $split.Expand[$width * ($row - $row % $block) + $block * $c + $row % $block] = $part.Weights[$width * (2560 + $row) + $c] } } } else { $split.Bias = $part.Bias }
    for ($row = 0; $row -lt $width; $row++) { $from = 2560 * $row; $to = 2560 * ($row - $row % $block) + $row % $block; for ($c = 0; $c -lt 2560; $c++) { $split.Weights[$to + $block * $c] = $part.Weights[$from + $c] } }
    $column = [single[]]::new(2560)
    for ($k = 0; $k -lt 5; $k++) {
        [Array]::Clear($column); for ($c = 0; $c -lt 512; $c++) { $column[512 * $k + $c] = 0.2 * $Model.Shift[$c] }; $Operation::Project($part.Weights, 0, $width, 2560, $column, 0, $split.Steady, $width * $k)
        for ($j = 0; $j -lt 5; $j++) { for ($s = 0; $s -lt $count; $s++) {
            # Taking each row's own mean off here takes the mean of their sum off.
            $from = 512 * ($j * $count + $s); $mean = 0.0; for ($c = 0; $c -lt 512; $c++) { $mean += $Model.Table[$from + $c] }; $mean /= 512
            for ($c = 0; $c -lt 512; $c++) { $column[512 * $k + $c] = 0.2 * $Model.Gain[$c] * ($Model.Table[$from + $c] - $mean) }
            $Operation::Project($part.Weights, 0, $width, 2560, $column, 0, $split.Table, $width * ((5 * $k + $j) * $count + $s))
        } }
    }
    $split
}
# From the first window's sums to the second window's, padded as the next step reads them.
function Get-StudentTextSplit {
    param([Parameter(Mandatory)][StudentTextModel] $Model, [Parameter(Mandatory)][StudentTextSplit] $Split, [Parameter(Mandatory)][int[]] $Rows, [Parameter(Mandatory)][single[]] $Sums, [Parameter(Mandatory)][type] $Bent)
    $count = $Rows.Length; $scales = [single[]]::new($count); $held = [int[]]::new($count); $columns = [int[]]::new(512 * $count); $above = [single[]]::new(512 * $count); $short = [single[]]::new($Split.Width * $count); $sums2 = [single[]]::new(512 * ($count + 4))
    $Bent::Bend($Sums, $count, $Model.Gain, $Model.Shift, $scales, $columns, $above, $held); $Bent::Straight($Split.Table, $Split.Steady, $Split.Bias, $Rows, $Model.Symbols.Length, $Split.Width, $scales, $short); $Bent::Press($Split.Weights, $Split.Width, 5, 512, $count, $columns, $above, $held, $short, 0)
    if ($Split.Expand) { for ($t = 0; $t -lt $count; $t++) { $held[$t] = $Split.Width; [Array]::Copy($Split.Last, 0, $sums2, 512 * ($t + 2), 512) }; $Bent::Press($Split.Expand, 512, 1, $Split.Width, $count, $Bent::Every($Split.Width, $count), $short, $held, $sums2, 1024) } else { [Array]::Copy($short, 0, $sums2, 1024, $short.Length) }
    , $sums2
}

# The numbers for one phone string, 512 for each token. Observe receives each stage by name.
function Get-StudentText {
    param([Parameter(Mandatory)][StudentTextModel] $Model, [Parameter(Mandatory)][int[]] $Tokens, [Parameter(Mandatory)][type] $Operation, [scriptblock] $Observe, [StudentTextSplit] $Split, [type] $Bent)
    $count = $Tokens.Length; $rows = [int[]]::new($count); $none = [single[]]::new(0)
    for ($i = 0; $i -lt $count; $i++) { $rows[$i] = [Array]::IndexOf($Model.Symbols, $Tokens[$i]); if ($rows[$i] -lt 0) { throw "INSUFFICIENT_EVIDENCE: symbol $($Tokens[$i]) at $i was never observed." } }
    $x = $Operation::Look($rows, $Model.Table, $Model.Symbols.Length); if (!$Split) { $Operation::Normalize($x, $count, $Model.Gain, $Model.Shift, 0) }
    foreach ($layer in 1, 2) {
        $part = $Model.Parts[$layer - 1]; $x = $Split -and $layer -eq 1 ? (Get-StudentTextSplit $Model $Split $rows $x $Bent) : $Operation::Window($x, $count, $part.Weights, $part.Rank, $part.Bias, 0)
        if ($Observe) { & $Observe ($layer - 1) 'products' $x $count }; $Operation::Normalize($x, $count, $Model.Gain, $Model.Shift, $layer); if ($Observe) { & $Observe ($layer - 1) 'bent' $x $count }
    }
    $text = [single[]]::new(512 * $count)
    foreach ($way in 0, 1) {
        $part = $Model.Parts[2 + $way]; $bias = $part.Bias
        if ($way) { $bias = [single[]]::new(2048); [Array]::Copy($part.Bias, 0, $bias, 1024, 1024) }
        $trace = $none; $before = $none; if ($Observe) { $trace = [single[]]::new(1024 * $count); $before = [single[]]::new(256 * $count) }
        $Operation::Recur($x, $count, $part.Weights, $part.Rank, $bias, $way, $text, $trace, $before); if ($Observe) { & $Observe (2 + $way) 'products' $trace $count }
    }
    , $text
}

# Where each matrix's products go on these strings, and what each direction moves. Any ranks can be cut from the result.
function Measure-StudentText {
    param([Parameter(Mandatory)][StudentTextModel] $Original, [Parameter(Mandatory)][int[][]] $Strings, [Parameter(Mandatory)][type] $Operation, [Parameter(Mandatory)][type] $Directions,
        # Share of the mean effect that every direction keeps, so that none counts as free.
        [double] $Floor = 0.3)
    $sums = foreach ($p in $Original.Parts) { , [double[]]::new($p.Rows) }; $products = foreach ($p in $Original.Parts) { , [double[]]::new($p.Rows * $p.Rows) }
    $above = foreach ($i in 0, 1) { , [double[]]::new(512) }; $moves = foreach ($i in 0, 1) { , [double[]]::new(1024) }; $total = 0
    $observe = { param($Part, $Kind, $Values, $Count)
        $first = $Part -lt 2 ? 1024 : 0
        if ($Kind -ceq 'bent') { $Directions::Above($Values, $first, $Count, 512, $above[$Part]); return }
        $Directions::Gather($Values, $first, $Count, $Original.Parts[$Part].Rows, $sums[$Part], $products[$Part]); if ($Part -ge 2) { $Directions::Move($Values, $Count, $Part - 2, $moves[$Part - 2]) } }
    foreach ($tokens in $Strings) { $null = Get-StudentText $Original $tokens $Operation $observe; $total += $tokens.Length }
    $means = foreach ($s in $sums) { $m = [single[]]::new($s.Length); for ($i = 0; $i -lt $m.Length; $i++) { $m[$i] = $s[$i] / $total }; , $m }
    $slopes = foreach ($i in 0, 1) { $v = [double[]]::new(512); for ($c = 0; $c -lt 512; $c++) { $share = $above[$i][$c] / $total; $v[$c] = [Math]::Sqrt($share + 0.04 * (1 - $share)) * [Math]::Abs($Original.Gain[512 * ($i + 1) + $c]) }; , $v }
    function Join-Product([single[]] $Left, [int] $Rows, [int] $Inner, [single[]] $RightTurned, [int] $Columns) { $z = [single[]]::new($Rows * $Columns); for ($i = 0; $i -lt $Rows; $i++) { $Operation::Project($RightTurned, 0, $Columns, $Inner, $Left, $i * $Inner, $z, $i * $Columns) }; , $z }
    function Get-Square([single[]] $Rows, [int] $Count, [int] $Width) { $none = [double[]]::new($Width); $p = [double[]]::new($Width * $Width); $Directions::Gather($Rows, 0, $Count, $Width, $none, $p); [Array]::Clear($none); $Directions::Close($p, $Width, $none, 1); , $p }
    function Get-Root([double[]] $Metric, [int] $Width) {
        $v = [double[]]::new($Width); $d = [single[]]$Directions::Directions($Metric, $Width, $v); $least = $Floor * $Floor * ($v | Measure-Object -Sum).Sum / $Width; $up = [single[]]$d.Clone(); $down = [single[]]$d.Clone()
        for ($k = 0; $k -lt $Width; $k++) { $size = [Math]::Sqrt([Math]::Max(0.0, $v[$k]) + $least); for ($i = 0; $i -lt $Width; $i++) { $up[$k * $Width + $i] *= $size; $down[$k * $Width + $i] /= $size } }
        $turned = $Directions::Turn($d, $Width, $Width); @{ Up = (Join-Product $turned $Width $Width $Directions::Turn($up, $Width, $Width) $Width); Down = (Join-Product $turned $Width $Width $Directions::Turn($down, $Width, $Width) $Width) }
    }
    # Directions of one part's products under a metric given by its symmetric root. Read measures a direction in a product, Write adds it back.
    function Get-Part([int] $Part, $Root) {
        $n = $Original.Parts[$Part].Rows; $Directions::Close($products[$Part], $n, $sums[$Part], $total); $v = [double[]]::new($n); $d = [single[]]$Directions::Directions($products[$Part], $n, $v)
        for ($k = 0; $k -lt $n; $k++) { $size = [Math]::Sqrt([Math]::Max(0.0, $v[$k])); for ($i = 0; $i -lt $n; $i++) { $d[$k * $n + $i] *= $size } }
        $e = [double[]]::new($n); $u = [single[]]$Directions::Directions((Get-Square (Join-Product $d $n $n $Root.Up $n) $n $n), $n, $e)
        [pscustomobject]@{ Part = $Part; Values = $e; Read = (Join-Product $u $n $n $Root.Up $n); Write = (Join-Product $u $n $n $Root.Down $n); Mean = $means[$Part] }
    }
    $result = @($null, $null, $null, $null); $reach = [single[]]::new(2048 * 512)
    foreach ($way in 0, 1) {
        $level = ($moves[$way] | Measure-Object -Sum).Sum / 1024 / $total; $up = [single[]]::new(1048576); $down = [single[]]::new(1048576); $gate = $Original.Parts[2 + $way].Weights
        for ($row = 0; $row -lt 1024; $row++) { $move = [Math]::Sqrt($moves[$way][$row] / $total); $size = [Math]::Sqrt($move * $move + $Floor * $Floor * $level); $up[$row * 1025] = $size; $down[$row * 1025] = 1 / $size; $to = 512 * (1024 * $way + $row); for ($c = 0; $c -lt 512; $c++) { $reach[$to + $c] = $gate[768 * $row + $c] * $move * $slopes[1][$c] } }
        $result[2 + $way] = Get-Part (2 + $way) @{ Up = $up; Down = $down }
    }
    $root = Get-Root (Get-Square $reach 2048 512) 512; $result[1] = Get-Part 1 $root
    # The second window is read at five places, so each place is one observation of what the first one moves.
    $half = Join-Product $root.Up 512 512 $Directions::Turn($Original.Parts[1].Weights, 512, 2560) 2560
    for ($row = 0; $row -lt 512; $row++) { for ($tap = 0; $tap -lt 5; $tap++) { $at = 512 * (5 * $row + $tap); for ($c = 0; $c -lt 512; $c++) { $half[$at + $c] *= $slopes[0][$c] } } }
    $result[0] = Get-Part 0 (Get-Root (Get-Square $half 2560 512) 512)
    $result
}

# The original with each matrix kept on its first Ranks directions. A product's mean stays exact.
function New-StudentTextModel {
    param([Parameter(Mandatory)][StudentTextModel] $Original, [Parameter(Mandatory)] $Measured, [Parameter(Mandatory)][int[]] $Ranks, [Parameter(Mandatory)][type] $Operation, [Parameter(Mandatory)][type] $Directions)
    $parts = foreach ($i in 0..3) {
        $from = $Original.Parts[$i]; $m = $Measured[$i]; $rank = $Ranks[$i]; $n = $from.Rows; $w = $from.Columns; $weights = [single[]]::new($rank * ($n + $w)); $turned = $Directions::Turn($from.Weights, $n, $w); $bias = [double[]]$m.Mean
        for ($k = 0; $k -lt $rank; $k++) {
            $Operation::Project($turned, 0, $w, $n, $m.Read, $k * $n, $weights, $k * $w); $off = 0.0
            for ($c = 0; $c -lt $n; $c++) { $off += $m.Read[$k * $n + $c] * ($from.Bias[$c] - $m.Mean[$c]) }
            for ($c = 0; $c -lt $n; $c++) { $weights[$rank * $w + $c * $rank + $k] = $m.Write[$k * $n + $c]; $bias[$c] += $off * $m.Write[$k * $n + $c] }
        }
        [StudentTextPart]@{ Name = $from.Name; Rows = $n; Columns = $w; Rank = $rank; Weights = $weights; Bias = [single[]]$bias }
    }
    [StudentTextModel]@{ Symbols = $Original.Symbols; Table = $Original.Table; Gain = $Original.Gain; Shift = $Original.Shift; Parts = $parts; Origin = $Original.Origin }
}

# One file: a text header, then every number in half precision.
function Write-StudentTextModel([string] $Path, [StudentTextModel] $Model) {
    $writer = [IO.BinaryWriter]::new([IO.File]::Create($Path))
    try {
        $writer.Write('StudentText/1'); $writer.Write($Model.Origin); $writer.Write($Model.Symbols.Length); foreach ($s in $Model.Symbols) { $writer.Write([int]$s) }; foreach ($p in $Model.Parts) { $writer.Write([int]$p.Rank) }
        foreach ($block in @($Model.Table, $Model.Gain, $Model.Shift) + @($Model.Parts | ForEach-Object { , $_.Weights; , $_.Bias })) {
            $bytes = [byte[]]::new(2 * $block.Length); for ($i = 0; $i -lt $block.Length; $i++) { $h = [BitConverter]::HalfToInt16Bits([Half]$block[$i]); $bytes[2 * $i] = $h -band 255; $bytes[2 * $i + 1] = ($h -shr 8) -band 255 }; $writer.Write($bytes) }
    } finally { $writer.Dispose() }
}
function Read-StudentTextModel([string] $Path, [type] $Operation) {
    $bytes = [IO.File]::ReadAllBytes($Path); $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($bytes)); if ($reader.ReadString() -cne 'StudentText/1') { throw 'Not a text procedure.' }
    $model = [StudentTextModel]@{ Origin = $reader.ReadString() }; $model.Symbols = [int[]]@(for ($i = $reader.ReadInt32(); $i -gt 0; $i--) { $reader.ReadInt32() }); $ranks = foreach ($i in 0..3) { $reader.ReadInt32() }; $at = [int]$reader.BaseStream.Position
    $sizes = @((2560 * $model.Symbols.Length), 1536, 1536); foreach ($i in 0..3) { $rows, $columns = $i -lt 2 ? (512, 2560) : (1024, 768); $sizes += ($ranks[$i] ? $ranks[$i] * ($rows + $columns) : $rows * $columns), $rows }
    $blocks = foreach ($size in $sizes) { , $Operation::Widen($bytes, $at, $size); $at += 2 * $size }; if ($at -ne $bytes.Length) { throw 'The file has another length than its header says.' }
    $model.Table, $model.Gain, $model.Shift = $blocks[0], $blocks[1], $blocks[2]
    $model.Parts = foreach ($i in 0..3) { [StudentTextPart]@{ Name = ('window 2', 'window 3', 'forward', 'backward')[$i]; Rows = $i -lt 2 ? 512 : 1024; Columns = $i -lt 2 ? 2560 : 768; Rank = $ranks[$i]; Weights = $blocks[3 + 2 * $i]; Bias = $blocks[4 + 2 * $i] } }
    $model
}

Export-ModuleMember -Function Open-StudentTextOriginal, Split-StudentTextWindow, Get-StudentTextSplit, Get-StudentText, Measure-StudentText, New-StudentTextModel, Write-StudentTextModel, Read-StudentTextModel
