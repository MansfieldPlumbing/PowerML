# What Test-Ends.ps1 and New-EndCallFixture.ps1 share: the reference's numbers, the output table as the chip takes it, and the program in QEMU. Dot-source it after qwen/Qwen.ps1's Import-Qwen.

# A class of typed arithmetic, compiled once by PSC
function Import-EndsClass([string]$source, [string]$class, [string]$Psc, [string]$Work) {
    $dll = "$Work/$class-$((Get-FileHash $source).Hash.Substring(0, 16)).dll"
    if (!(Test-Path -LiteralPath $dll)) { $said = & ([Environment]::ProcessPath) -NoProfile -Command { param($tool, $source, $dll, $class) & $tool -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName $class } -args $Psc, $source, $dll, $class 2>&1; if (!(Test-Path -LiteralPath $dll)) { throw "PSC could not compile ${class}: $($said | Out-String)" } }
    [Reflection.Assembly]::LoadFrom($dll).GetType($class, $true)
}
# The arithmetic of the layer reference, the attention layer and the ends, each compiled once by PSC
function Import-EndsArithmetic([string]$Psc, [string]$Work) {
    $folder = Split-Path $PSScriptRoot
    foreach ($one in @("$folder/bonsai-layer-reference/Layer.Arithmetic.ps1", 'BonsaiPlain'), @("$folder/bonsai-attention/Attention.Arithmetic.ps1", 'AttentionPlain'), @("$folder/bonsai-attention/AttentionCall.Arithmetic.ps1", 'AttentionCallPlain'), @("$PSScriptRoot/Ends.Arithmetic.ps1", 'EndsPlain')) {
        Import-EndsClass $one[0] $one[1] $Psc $Work
    }
}
# 64 tokens of the layer reference's passage, and the rows that layer 63 gives for them, by PowerML's own model; kept in the build folder
function Get-EndsText([string]$Weights, [string]$Root, [string]$Work, [int]$Threads) {
    $words = ([type]'QwenWords')::Create([IO.File]::ReadAllLines("$Weights/merges.txt"), $script:QwenUnmade, $script:QwenSigns); $tokens = [int[]]$words.Tokens([IO.File]::ReadAllText("$Root/experiments/bonsai-layer-reference/passage.txt").Replace("`r`n", "`n"))[0..63]
    $path = "$Work/last-layer.f32"; $x = [float[]]::new(64 * 5120)
    if (Test-Path -LiteralPath $path) { [Buffer]::BlockCopy([IO.File]::ReadAllBytes($path), 0, $x, 0, 4 * $x.Length) }
    else {
        $q = Open-Qwen $Weights -Threads $Threads -Room 64
        foreach ($from in 0, 32) { $q.Model.Read([int[]]$tokens[$from..($from + 31)]); [Array]::Copy($q.Model.Flow, 0, $x, 5120 * $from, 32 * 5120) }
        $b = [byte[]]::new(4 * $x.Length); [Buffer]::BlockCopy($x, 0, $b, 0, $b.Length); [IO.File]::WriteAllBytes($path, $b); $q = $null; [GC]::Collect()
    }
    [pscustomobject]@{ Tokens = $tokens; X = $x; Words = $words }
}
# A ternary matrix with one power of two for all its steps: a step is a whole number times 2^(Unit - 25), a sum of the chip's is worth 2^(Unit - 25) times what a code is
# -Each leaves every output its own
function Get-EndsTable($File, [string]$Name, $P, [int]$Threads, [switch]$Each) {
    $t = $File.Find("$Name.weight"); $m = @{ Outputs = [int]$t.Dimensions[0]; Across = [int]$t.Dimensions[1] }; $m.Raw = [byte[]]::new($t.Length); $part = 67108864L
    for ([long]$from = 0; $from -lt $t.Length; $from += $part) { [Array]::Copy($t.Bytes($from, [int][Math]::Min($part, $t.Length - $from)), 0, $m.Raw, $from, [Math]::Min($part, $t.Length - $from)) }
    $m.S = $P::Scales($m.Raw, $m.Outputs * $m.Across); $least = [int[]]::new($m.Outputs); $most = $P::Least($m.S, $m.Across, $least); $m.Unit = [int]($least | Measure-Object -Minimum).Minimum; $m.Most = $Each ? $most : [Math]::ScaleB(($m.S | Measure-Object -Maximum).Maximum, 25 - $m.Unit); $m.Least = $least; if (!$Each) { [Array]::Fill([int[]]$m.Least, [int]$m.Unit) }; if ($m.Most -gt 32767) { throw "The steps of $Name do not fit 16 bits." }
    $m.T = [sbyte[]]::new([long]$m.Outputs * 128 * $m.Across)
    0..($Threads - 1) | ForEach-Object -ThrottleLimit $Threads -Parallel { $m = $using:m; ($using:P)::Codes($m.Raw, $m.Across, $m.T, [int][Math]::Floor($m.Outputs * $_ / $using:Threads), [int][Math]::Floor($m.Outputs * ($_ + 1) / $using:Threads)) }; $m.Raw = $null; $m
}
# 64 rows of turned numbers or codes by the matrix, exactly where they are whole
function Invoke-EndsTable($m, [double[]]$Rows64, $P, [int]$Threads) {
    $w = @{ M = $m; Z = $P::About($Rows64); Y = [double[]]::new(64 * $m.Outputs) }
    0..(8 * $Threads - 1) | ForEach-Object -ThrottleLimit $Threads -Parallel { $w = $using:w; $m = $w.M; $of = 8 * $using:Threads; ($using:P)::Ternary($m.T, $m.S, $m.Outputs, 128 * $m.Across, $w.Z, $w.Y, [int][Math]::Floor($m.Outputs * $_ / $of), [int][Math]::Floor($m.Outputs * ($_ + 1) / $of)) }; , $w.Y
}
# The small tables: the norm's largest gain as RowTimes wants it, what 1 in a sum is worth over what a code is, the matrix unit's output columns, and the gains with the transform's signs
function New-EndsSmall($Head, [double[]]$Gains, [double[]]$Signs, $A) {
    $made = [byte[]]::new([EndCall]::Small().End); $g = [double[]]::new(5120); for ($i = 0; $i -lt 5120; $i++) { $g[$i] = $Gains[$i] * $Signs[$i] }; $top = ($g.ForEach({ [Math]::Abs($_) }) | Measure-Object -Maximum).Maximum; $A::PutHalves($g, 32767 / $top, $made, [EndCall]::Small().Gains)
    [BitConverter]::GetBytes([float]($top * 32768 / 32767 / 32)).CopyTo($made, 0); [BitConverter]::GetBytes([float][Math]::Pow(2, $Head.Unit - 25)).CopyTo($made, 4)
    $n = 0; foreach ($e in 24, 16, 8, 1) { for ($column = 0; $column -lt 32; $column++) { [BitConverter]::GetBytes([uint32]($e -shl 10)).CopyTo($made, [EndCall]::Small().Columns + 256 * $n + 4 * $column) }; $n++ }; , $made
}
# What stays mapped: the small tables and the tiles in the order in which the program takes them
function New-EndsGiven($Head, [byte[]]$Small, $C, [int]$Threads) {
    $made = [byte[]]::new([EndCall]::Stream + [long][EndCall]::Tiles * [EndCall]::RingBytes); $Small.CopyTo($made, 0); $m = $Head.Clone(); $m.Least = [int[]]::new($m.Outputs); [Array]::Fill([int[]]$m.Least, [int]$m.Unit)
    $w = @{ M = $m; Made = $made; Tiles = [EndCall]::Tiles; Bytes = [EndCall]::RingBytes; Stream = [EndCall]::Stream; Quarter = [EndCall]::Quarter }
    0..($Threads - 1) | ForEach-Object -ThrottleLimit $Threads -Parallel { $w = $using:w; $m = $w.M; for ($k = $_; $k -lt $w.Tiles; $k += $using:Threads) { ($using:C)::Tile($m.T, $m.S, $m.Least, $m.Across, ($w.Quarter * ($k -band 3) + 32 * ($k -shr 2)), 0, 40, $w.Made, ($w.Stream + $w.Bytes * $k), ($w.Stream + $w.Bytes * $k + 40960)) } }; , $made
}
# What the phone is given without a model: weights, gains, signs and rows made up from fixed numbers, in the real sizes. What it has to give back was worked out in QEMU like the rest (EndCall.Expected.csv, 'made')
function New-EndsMade($A, $E, [int]$Threads) {
    $random = [Random]::new(20270101); $gains = [double[]]::new(5120); $signs = [double[]]::new(5120); for ($i = 0; $i -lt 5120; $i++) { $gains[$i] = 0.5 + 1.5 * $random.NextDouble(); $signs[$i] = $random.Next(2) ? 1 : -1 }
    $made = [byte[]]::new([EndCall]::Stream + [long][EndCall]::Tiles * [EndCall]::RingBytes); (New-EndsSmall @{ Unit = 5 } $gains $signs $A).CopyTo($made, 0); $w = @{ Made = $made; Stream = [EndCall]::Stream; Tiles = [EndCall]::Tiles }
    0..($Threads - 1) | ForEach-Object -ThrottleLimit $Threads -Parallel { $w = $using:w; ($using:E)::Made([uint32]2463534242, $w.Made, $w.Stream, $w.Tiles, 40, $_, $using:Threads) }
    $x = [byte[]]::new(20480); for ($i = 0; $i -lt 5120; $i++) { [BitConverter]::GetBytes([int]$random.Next(-4194304, 4194305)).CopyTo($x, 4 * $i) }
    @{ Given = $made; In = New-EndsInput $x ([int[]]@(0)) ([int[]](0..999).ForEach({ 7 * $_ })) ([float]1.5) $E }
}
# What changes from call to call. $X64: rows of x in parts of 2^-20
function New-EndsInput([byte[]]$X64, [int[]]$Rows, [int[]]$Said, [float]$Penalty, $E, [switch]$Timed) {
    $made = [byte[]]::new([EndCall]::InBytes); for ($r = 0; $r -lt $Rows.Count; $r++) { [Array]::Copy($X64, 20480 * $Rows[$r], $made, 20480 * $r, 20480) }; foreach ($one in $Said) { $E::Bit([EndCall]::Said($one), $made, [EndCall]::XBytes) }
    $at = [EndCall]::XBytes + [EndCall]::SaidBytes; [BitConverter]::GetBytes([int]!$Timed).CopyTo($made, $at); [BitConverter]::GetBytes([int]$Rows.Count).CopyTo($made, $at + 4); for ($r = 0; $r -lt 4; $r++) { [BitConverter]::GetBytes($Penalty).CopyTo($made, $at + 16 + 4 * $r) }; , $made
}
# The phone's input: the last rows of what layer 3 gives in the layer reference, and every seventh token of the first 7,000 as written before
function Get-EndsPhoneInput([string]$Values, [int]$Rows, $A, $P, $E, [switch]$Timed) {
    $b = [IO.File]::ReadAllBytes("$Values/layer3/block0/exact/x2.f32"); $x = [float[]]::new(64 * 5120); [Buffer]::BlockCopy($b, 0, $x, 0, $b.Length); $whole = [byte[]]::new($b.Length); $null = $A::PutNumbers([double[]]$P::Wide($x), 1048576, $whole, 0)
    , (New-EndsInput $whole ([int[]](60..(59 + $Rows))) ([int[]](0..999).ForEach({ 7 * $_ })) ([float]1.5) $E -Timed:$Timed)
}
# The program in QEMU's user mode, as AttentionCall.Emulator.ps1 runs the attention layer's; only the addresses leave more room here, for 339 MB of weights
function Invoke-EndCall([byte[]]$In, [byte[]]$Given, [string]$Folder, [string]$Qemu, [int]$Seconds = 1500, [switch]$Slow) {
    $made = New-EndCallSteps -Emulate -Slow:$Slow; [long]$codeAt = 0x100000; [long]$fast = 0x1000000; [long]$inAt = 0x2000000; [long]$givenAt = 0x3000000; [long]$outAt = 0x20000000; $outBytes = $made.OutputBytes; $keep = Get-AttentionCallStacks 0
    $s = [StepList]::new('start'); foreach ($pair in @(29, ($outAt + $outBytes + 65536)), @(18, $fast), @(20, $inAt), @(21, $givenAt), @(23, $outAt)) { $s.Imm($pair[0], $pair[1]) }; $s.Steps.Add(@{ Op = 'call-direct'; Label = 'connected_job' })
    $s.Imm(6, 64); $s.Imm(0, 1); $s.Imm(1, $outAt); $s.Imm(2, $keep); $s.Steps.Add(@{ Op = 'trap0'; i = 1 }); $s.Imm(6, 94); $s.Imm(0, 0); $s.Steps.Add(@{ Op = 'trap0'; i = 1 })
    $list = ConvertTo-CallSteps $made ([object[]]($s.Steps.ToArray() + $made.Job)); $layout = $layoutOf::Create($catalog, $list); $code = [byte[]]::new($layout.Size); $encoder::Encode($encoding, $list, $layout, 0L, [Collections.Generic.Dictionary[string, long]]::new(), $code, 0)
    $noise = [byte[]]::new(8388608); $C::Noise($noise, 0, $noise.Length, [uint32]362436069); $head = [byte[]]::new(65536); ([byte[]](0x7F, 0x45, 0x4C, 0x46, 1, 1, 1)).CopyTo($head, 0)
    foreach ($pair in @(16, 2), @(18, 164), @(40, 52), @(42, 32), @(44, 5)) { [BitConverter]::GetBytes([uint16]$pair[1]).CopyTo($head, $pair[0]) }; foreach ($pair in @(20, 1), @(24, $codeAt), @(28, 52), @(36, 0x73)) { [BitConverter]::GetBytes([uint32]$pair[1]).CopyTo($head, $pair[0]) }
    $file_ = "$Folder/run-$PID"; $stream_ = [IO.File]::Create($file_); $part = 52; [long]$at = 65536
    try {
        foreach ($one in @($codeAt, $code, 0, 5), @($fast, $noise, 0, 6), @($inAt, $In, 0, 6), @(($givenAt + 4096), $Given, 0, 6), @($outAt, [byte[]]::new(0), ($outBytes + 131072), 6)) {
            $skip = [int]($one[0] % 65536); $stream_.Position = $at + $skip; $stream_.Write($one[1], 0, $one[1].Length)
            foreach ($value in 1, ($at + $skip), $one[0], $one[0], $one[1].Length, ($one[1].Length + $one[2]), $one[3], 65536) { [BitConverter]::GetBytes([uint32]$value).CopyTo($head, $part); $part += 4 }; $at = ($at + $skip + $one[1].Length + 65535) -band -65536
        }
        $stream_.Position = 0; $stream_.Write($head, 0, $head.Length)
    } finally { $stream_.Dispose() }
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($file_, 'UserRead,UserWrite,UserExecute') }; $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $info = [Diagnostics.ProcessStartInfo]::new($Qemu, [string[]]@('-cpu', 'v73', $file_)); $info.RedirectStandardOutput = $true; $process = [Diagnostics.Process]::Start($info); $said = [IO.MemoryStream]::new(); $copying = $process.StandardOutput.BaseStream.CopyToAsync($said)
        if (!$process.WaitForExit(1000 * $Seconds)) { $process.Kill($true); throw "The program was still running after $Seconds s." }; $copying.Wait(); if ($process.ExitCode) { throw "The program ended with $($process.ExitCode)." }
    } finally { Remove-Item -LiteralPath $file_ -ErrorAction Ignore }
    $all = $said.ToArray(); if ($all.Length -ne $keep) { throw "The program wrote $($all.Length) bytes." }; $to = [EndCall]::Lists
    [pscustomobject]@{ Done = [BitConverter]::ToInt32($all, 44); Quit = [BitConverter]::ToInt32($all, 176); Out = [byte[]]$all[4096..($to + 1151)]; Digests = [byte[]]$all[4096..($to - 1)]; Lists = [byte[]]$all[$to..($to + 1151)]; Seconds = $watch.Elapsed.TotalSeconds; CodeBytes = $code.Length }
}
