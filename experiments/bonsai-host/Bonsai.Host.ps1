# The whole of Bonsai 2.5 27B on the phone's chip, from tokens to the likeliest next words: the front, 64 layers in stretches, and the end, 128 tokens at a time. PSC compiles it behind Arena.ps1, against the assembly that makes the layers' files
# (../bonsai-layers/Use-LayersFixtures.ps1), and it runs in the app's .NET.
#
# A child process (Arena.ps1) for each stretch of layers, because one process gets about 2.4 GB of the chip's addresses, and one piece of shared memory ends below 2 GiB. The front goes with the first stretch and the end with the last one.
# x never is copied between them: a stretch leaves it, with the block's words and the angles behind it, at byte 16,384 of its output, and that place is the next one's input.
class BonsaiHost {
    [int]$Layers = 64; [string]$Folder; [string]$Weights; [int]$Positions = 2048; [int]$Threads = 4; [int]$Stretches = 4; [string]$Kept = ''; [Action[string]]$Say; [HostCalls]$Calls; [Diagnostics.Stopwatch]$Clock = [Diagnostics.Stopwatch]::StartNew()
    # how a child is started: the program, what comes before its file, and its environment; and the libraries where it finds C and FastRPC
    [string]$Program; [string[]]$Before; [string[]]$About; [string]$System = 'libc.so'; [string]$Driver = 'libcdsprpc.so'
    [Arena[]]$Arenas; [ArenaCall]$Front; [ArenaCall[]]$Middle; [ArenaCall]$End; [SharedMemory]$FrontIn; [SharedMemory]$FrontOut; [SharedMemory[]]$Outs; [SharedMemory]$EndIn; [SharedMemory]$EndOut; [SharedMemory]$Nothing
    BonsaiHost([string]$Folder, [string]$Weights, [HostCalls]$Calls, [Action[string]]$Say) { $this.Folder = $Folder; $this.Weights = $Weights; $this.Calls = $Calls; $this.Say = $Say; $this.Arenas = [Arena[]]::new(0) }
    [void] Tell([string]$what) { $this.Say.Invoke([string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0,7:0.0} s  {1}', [object[]]@($this.Clock.Elapsed.TotalSeconds, $what))) }
    static [string] Number([double]$x, [string]$as) { return $x.ToString($as, [Globalization.CultureInfo]::InvariantCulture) }
    # what is left of the phone's memory
    [void] Memory([string]$when) {
        if (![IO.File]::Exists('/proc/meminfo')) { return }; [string]$free = ''; [string]$own = ''; foreach ($line in [IO.File]::ReadAllLines('/proc/meminfo')) { if ($line.StartsWith('MemAvailable:', [StringComparison]::Ordinal)) { $free = [BonsaiHost]::Kilobytes($line) } }; foreach ($line in [IO.File]::ReadAllLines('/proc/self/status')) { if ($line.StartsWith('VmRSS:', [StringComparison]::Ordinal)) { $own = [BonsaiHost]::Kilobytes($line) } }
        $this.Tell("memory ${when}: $free MiB free on the phone, the host has $own MiB in hand")
    }
    static [string] Kilobytes([string]$line) { [string]$digits = ''; [char[]]$all = $line.ToCharArray(); for ([int]$n = 0; $n -lt $all.Length; $n++) { if ([char]::IsDigit($all[$n])) { $digits += $line.Substring($n, 1) } }; return [string][long]([long]::Parse($digits) / 1024) }

    # ---- The files. Each is made on the phone from the checkpoint, or read if the host kept it the last time
    [int] First([int]$stretch) { return $this.Many() * $stretch }
    [int] Many() { return [int]($this.Layers / $this.Stretches) }
    [long] OutputBytes() { return [LayersCall]::OutputsAt + [Math]::Max([LayersCall]::OutputBytes(0, $false), [LayersCall]::OutputBytes(1, $false)) }
    # the 4,096 bytes in front of what is given: the libraries' wrapper reads them
    hidden [void] Head([SharedMemory]$m) { $m.Write(0, [byte[]]::new(4096), 0, 4096); $m.PutWord(0, 1); $m.PutWord(4, 1) }
    hidden [bool] Read([SharedMemory]$m, [string]$name, [long]$bytes) {
        if (!$this.Kept) { return $false }; [string]$path = [IO.Path]::Combine($this.Kept, $name); if (![IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -ne $bytes) { return $false }; [byte[]]$part = [byte[]]::new(16777216); [IO.FileStream]$file = [IO.File]::OpenRead($path)
        try { [long]$at = 0; while ($at -lt $bytes) { [int]$got = $file.Read($part, 0, $part.Length); if ($got -le 0) { throw "$name ended early." }; $m.Write(4096 + $at, $part, 0, $got); $at += $got } } finally { $file.Dispose() }; return $true
    }
    hidden [void] Save([SharedMemory]$m, [string]$name, [long]$bytes) {
        if (!$this.Kept) { return }; $null = [IO.Directory]::CreateDirectory($this.Kept); [string]$path = [IO.Path]::Combine($this.Kept, $name); if ([IO.DriveInfo]::new($this.Kept).AvailableFreeSpace -lt $bytes + 4294967296L) { $this.Tell("no room to keep $name"); return }
        [byte[]]$part = [byte[]]::new(16777216); [IO.FileStream]$file = [IO.File]::Create("$path.part"); try { for ([long]$at = 0; $at -lt $bytes; $at += $part.Length) { [int]$many_ = [int][Math]::Min([long]$part.Length, $bytes - $at); [Runtime.InteropServices.Marshal]::Copy($m.Place(4096 + $at), $part, 0, $many_); $file.Write($part, 0, $many_) } } finally { $file.Dispose() }; [IO.File]::Move("$path.part", $path, $true)
    }
    # $what is front or end
    hidden [SharedMemory] Ends([string]$what) {
        [long]$bytes = [TokenCall]::GivenBytes(); if ($what -ceq 'end') { $bytes = [EndCall]::GivenBytes() }; [SharedMemory]$m = [SharedMemory]::new($this.Calls, $what, 4096 + $bytes); $this.Head($m)
        if (!$this.Read($m, "$what.bin", $bytes)) { [TensorModel]$file = [Safetensors]::Open($this.Weights); [byte[]]$made = $null; try { if ($what -ceq 'end') { $made = [EndFixture]::Given($file, $this.Threads) } else { $made = [TokenFixture]::Given($file, $this.Threads) } } finally { $file.Close() }; $m.Write(4096, $made, 0, $made.Length); $made = $null; [GC]::Collect(); $this.Save($m, "$what.bin", $bytes) }
        $this.Tell("$what is there, $bytes bytes"); return $m
    }
    hidden [SharedMemory] Stretch([int]$stretch) {
        [int]$first = $this.First($stretch); [int]$many = $this.Many(); [long]$bytes = [LayersFile]::Bytes($first, $many, $this.Positions); [string]$name = "layers-$first-$many-$($this.Positions)"; [SharedMemory]$m = [SharedMemory]::new($this.Calls, $name, 4096 + $bytes); $this.Head($m)
        if (!$this.Read($m, "$name.bin", $bytes)) {
            [byte[]]$head = [LayersFile]::Head($first, $many, $this.Positions, 0); $m.Write(4096, $head, 0, $head.Length); [long]$at = 4096 + $head.Length; [TensorModel]$file = [Safetensors]::Open($this.Weights)
            try { for ([int]$n = $first; $n -lt $first + $many; $n++) { [byte[]]$its = [LayersFile]::Record($file, $n, $this.Threads); $m.Write($at, $its, 0, $its.Length); $at += [LayersFile]::LayerBytes([LayersCall]::Kind($n), $this.Positions); $its = $null } } finally { $file.Close() }; [GC]::Collect(); $this.Save($m, "$name.bin", $bytes)
        }
        # every layer's own output goes to one place: what it keeps from block to block stands behind its weights
        for ([int]$n = 0; $n -lt $many; $n++) { $m.PutWord(4096 + [LayersCall]::Table + [LayersCall]::Entry * $n + 12, [LayersCall]::OutputsAt) }
        $this.Tell("layers $first to $($first + $many - 1) are there, $bytes bytes"); return $m
    }

    # ---- The children and their calls
    static [string] Uri([string]$name) { return "file:///libbg_${name}_skel.so?bg_${name}_skel_handle_invoke&_modver=1.0&_dom=cdsp" }
    [void] Open() {
        [SharedMemory]$end_ = $this.Ends('end'); [SharedMemory]$front_ = $this.Ends('front'); [SharedMemory[]]$layers_ = [SharedMemory[]]::new($this.Stretches); for ([int]$s = 0; $s -lt $this.Stretches; $s++) { $layers_[$s] = $this.Stretch($s) }
        $this.Nothing = [SharedMemory]::new($this.Calls, 'parameters', 4096); $this.Nothing.Write(0, [byte[]]::new(4096), 0, 4096); $this.FrontIn = [SharedMemory]::new($this.Calls, 'tokens', [TokenCall]::InBytes); $this.FrontOut = [SharedMemory]::new($this.Calls, 'x0', [Math]::Max([TokenCall]::OutBytes(), [TokenCall]::XAt + [LayersCall]::InputBytes))
        $this.EndIn = [SharedMemory]::new($this.Calls, 'last row', [EndCall]::InBytes); $this.EndOut = [SharedMemory]::new($this.Calls, 'words', [EndCall]::OutBytes()); $this.Outs = [SharedMemory[]]::new($this.Stretches); for ([int]$s = 0; $s -lt $this.Stretches; $s++) { $this.Outs[$s] = [SharedMemory]::new($this.Calls, "x$($s + 1)", $this.OutputBytes()) }
        $this.Memory('with the model in it'); $this.Arenas = [Arena[]]::new($this.Stretches); $this.Middle = [ArenaCall[]]::new($this.Stretches)
        for ([int]$s = 0; $s -lt $this.Stretches; $s++) {
            [Arena]$a = [Arena]::new($this.Calls, $s, $this.Program, $this.Before, $this.About); $this.Arenas[$s] = $a; $a.Session($this.System, $this.Driver); $a.Share($this.Nothing, $true); $a.Share($layers_[$s], $true); [SharedMemory]$from = $this.FrontOut; [long]$at = [TokenCall]::XAt; if ($s) { $from = $this.Outs[$s - 1]; $at = [LayersCall]::XAt }; $a.Share($from, $false); $a.Share($this.Outs[$s], $false)
            if (!$s) { $a.Share($front_, $true); $a.Share($this.FrontIn, $false); $this.Front = [ArenaCall]::new($a, 'front', $a.Load([BonsaiHost]::Uri('tokencall')), $front_, $this.Nothing, $this.FrontIn, 0, [TokenCall]::InBytes, $this.FrontOut, [TokenCall]::OutBytes()) }
            $this.Middle[$s] = [ArenaCall]::new($a, "layers $($this.First($s)) to $($this.First($s) + $this.Many() - 1)", $a.Load([BonsaiHost]::Uri('layers')), $layers_[$s], $this.Nothing, $from, $at, [LayersCall]::InputBytes, $this.Outs[$s], $this.OutputBytes())
            if ($s -eq $this.Stretches - 1) { $a.Share($end_, $true); $a.Share($this.EndIn, $false); $a.Share($this.EndOut, $false); $this.End = [ArenaCall]::new($a, 'end', $a.Load([BonsaiHost]::Uri('endcall')), $end_, $this.Nothing, $this.EndIn, 0, [EndCall]::InBytes, $this.EndOut, [EndCall]::OutBytes()) }
            $this.Tell("child $s has its session and its memory")
        }
        $this.Memory('with all children')
    }
    [void] Close() { foreach ($a in $this.Arenas) { if ($a) { $a.Stop() } } }

    # ---- A prompt. Gives the lines of the 20 likeliest next words, and the times: a row for each call, block by block
    [int[]]$Likeliest; [double[]]$Logits; [Collections.Generic.List[double[]]]$Times
    [double] Read([int[]]$tokens, [string]$expected) {
        [int]$blocks = [int][Math]::Ceiling($tokens.Length / 128.0); [int]$rest = $tokens.Length - 128 * ($blocks - 1); if (!$tokens.Length -or $tokens.Length -gt $this.Positions) { throw "A prompt has 1 to $($this.Positions) tokens." }; if ($rest -lt 3) { throw 'A last block of one or two tokens is not possible yet.' }
        # the words behind x and the angles, before the clock runs
        [byte[][]]$behind = [byte[][]]::new($blocks); [int]$tail = [LayersCall]::InputBytes - [LayersCall]::XBytes; for ([int]$b = 0; $b -lt $blocks; $b++) { [byte[]]$all = [LayersFile]::Input(128 * $b, $false); $behind[$b] = [byte[]]::new($tail); [Array]::Copy($all, [LayersCall]::XBytes, $behind[$b], 0, $tail); [int]$count = 0; if ($b -eq $blocks - 1 -and $rest -lt 128) { $count = $rest }; [BonsaiRecord]::PutWord($behind[$b], 24, $count) }
        [byte[]]$last = [byte[]]::new([EndCall]::InBytes); [BonsaiRecord]::PutWord($last, [EndCall]::XBytes + [EndCall]::SaidBytes + 4, 1); $this.EndIn.Write(0, $last, 0, $last.Length); [byte[]]$in = [byte[]]::new([TokenCall]::InBytes); $this.Times = [Collections.Generic.List[double[]]]::new()
        [long]$from = [Diagnostics.Stopwatch]::GetTimestamp()
        for ([int]$b = 0; $b -lt $blocks; $b++) {
            [Array]::Clear($in, 0, $in.Length); [int]$here = [Math]::Min(128, $tokens.Length - 128 * $b); [Buffer]::BlockCopy($tokens, 512 * $b, $in, 0, 4 * $here); [BonsaiRecord]::PutWord($in, 512, 128); $this.FrontIn.Write(0, $in, 0, $in.Length); $this.Front.Run(); $this.Note($this.Front)
            $this.FrontOut.Write([TokenCall]::XAt + [LayersCall]::XBytes, $behind[$b], 0, $tail)
            for ([int]$s = 0; $s -lt $this.Stretches; $s++) { $this.Middle[$s].Run(); $this.Note($this.Middle[$s]) }
            if (!$b -and $expected) { $this.Compare($expected) }
        }
        [byte[]]$row = $this.Outs[$this.Stretches - 1].Read([LayersCall]::XAt + 20480 * ($rest - 1), 20480); $this.EndIn.Write(0, $row, 0, 20480); $this.End.Run(); $this.Note($this.End); [double]$took = [Diagnostics.Stopwatch]::GetElapsedTime($from).TotalMilliseconds
        [byte[]]$said = $this.EndOut.Read([EndCall]::Lists, 1056); [double]$unit = [BitConverter]::ToSingle($said, 1024); $this.Likeliest = [int[]]::new(20); $this.Logits = [double[]]::new(20); for ([int]$q = 0; $q -lt 20; $q++) { [long]$key = [BitConverter]::ToInt64($said, 8 * $q); if (!$key) { $this.Likeliest[$q] = -1; continue }; $this.Likeliest[$q] = [EndKernels]::KeyPlace($key); $this.Logits[$q] = [EndKernels]::KeySum($key) * $unit }; return $took
    }
    hidden [void] Note([ArenaCall]$one) { $this.Times.Add([double[]]@($one.Milliseconds, $one.Child, $one.Chip)) }
    # x behind each stretch against the reference's, rows 31, 63, 95 and 127, where the folder has them: x-15.f16 for what stands behind layer 15, four rows of 5,120 half floats. The reference has one prompt, so only the first block of it is held.
    hidden [void] Compare([string]$from) {
        for ([int]$s = 0; $s -lt $this.Stretches; $s++) {
            [int]$number = $this.First($s) + $this.Many() - 1; [string]$path = [IO.Path]::Combine($from, "x-$number.f16"); if (![IO.File]::Exists($path)) { continue }; [byte[]]$want = [IO.File]::ReadAllBytes($path); [string]$made = ''
            for ([int]$r = 0; $r -lt 4; $r++) {
                [byte[]]$got = $this.Outs[$s].Read([LayersCall]::XAt + 20480 * (32 * $r + 31), 20480); [double]$off = 0.0; [double]$all = 0.0
                for ([int]$i = 0; $i -lt 5120; $i++) { [double]$w = [BonsaiHost]::FromHalf([int][BitConverter]::ToUInt16($want, 2 * (5120 * $r + $i))); [double]$d = [BitConverter]::ToInt32($got, 4 * $i) / 1048576.0 - $w; $off += $d * $d; $all += $w * $w }; $made += " $([BonsaiHost]::Number(100 * [Math]::Sqrt($off / $all), '0.00'))"
            }
            $this.Tell("x behind layer ${number}, % off the reference in rows 31, 63, 95, 127:$made")
        }
    }
    static [double] FromHalf([int]$bits) { [int]$e = ($bits -shr 10) -band 31; [double]$m = $bits -band 1023; if ($e) { $m += 1024.0 } else { $e = 1 }; if ($bits -band 32768) { $m = -$m }; return [Math]::ScaleB($m, $e - 25) }
    # medians of a kind of call over the blocks: as the host saw them, the driver's call in the child, the chip's own ticks
    [string] Medians() {
        [int]$each = $this.Stretches + 1; [string]$made = ''; for ([int]$k = 0; $k -lt $each + 1; $k++) {
            [string]$name = 'front'; if ($k -gt 0 -and $k -lt $each) { $name = $this.Middle[$k - 1].Name }; if ($k -eq $each) { $name = 'end' }; $made += "`n  ${name}:"
            for ([int]$w = 0; $w -lt 3; $w++) { [Collections.Generic.List[double]]$all = [Collections.Generic.List[double]]::new(); if ($k -eq $each) { $all.Add($this.Times[$this.Times.Count - 1][$w]) } else { for ([int]$n = $k; $n -lt $this.Times.Count - 1; $n += $each) { $all.Add($this.Times[$n][$w]) } }; $all.Sort(); $made += " $([BonsaiHost]::Number($all[[int][Math]::Floor($all.Count / 2)], '0.000'))" }; $made += ' ms'
        }; return $made
    }
    static [int[]] Tokens([string]$path) { [Collections.Generic.List[int]]$all = [Collections.Generic.List[int]]::new(); foreach ($one in [IO.File]::ReadAllText($path).Split([char[]]@([char]32, [char]10, [char]13), [StringSplitOptions]::RemoveEmptyEntries)) { $all.Add([int]::Parse($one)) }; return $all.ToArray() }
    # What the runner's script calls. $want: Tokens, files with token numbers, a comma between two files; Passes of each; Keep, where files may stay; Expected, a folder
    static [BonsaiHost] Main([string]$folder, [string]$weights, [Collections.IDictionary]$want, [HostCalls]$calls, [Action[string]]$say, [string]$program, [string[]]$before, [string[]]$about) {
        [BonsaiHost]$h = [BonsaiHost]::new($folder, $weights, $calls, $say); $h.Program = $program; $h.Before = $before; $h.About = $about; if ($want['System']) { $h.System = [string]$want['System'] }; if ($want['Driver']) { $h.Driver = [string]$want['Driver'] }; if ($want['Threads']) { $h.Threads = [int]$want['Threads'] }; if ($want['Positions']) { $h.Positions = [int]$want['Positions'] }; if ($want['Layers']) { $h.Layers = [int]$want['Layers'] }; if ($want['Stretches']) { $h.Stretches = [int]$want['Stretches'] }; if ($h.Layers % (4 * $h.Stretches)) { throw 'A stretch has whole groups of four layers.' }; if ($want['Keep']) { $h.Kept = [string]$want['Keep'] }
        try {
            $h.Memory('at the start'); [string[]]$files = ([string]$want['Tokens']).Split(','); [int[][]]$prompts = [int[][]]::new($files.Length); for ([int]$f = 0; $f -lt $files.Length; $f++) { $prompts[$f] = [BonsaiHost]::Tokens($files[$f]) }; $h.Open(); [int]$passes = 1; if ($want['Passes']) { $passes = [int]$want['Passes'] }
            for ([int]$f = 0; $f -lt $files.Length; $f++) { for ([int]$p = 0; $p -lt $passes; $p++) {
                [string]$expected = ''; if (!$f -and !$p -and $want['Expected']) { $expected = [string]$want['Expected'] }; [int]$many_ = $prompts[$f].Length; [double]$took = $h.Read($prompts[$f], $expected); [string]$likely = ''; for ([int]$q = 0; $q -lt 5; $q++) { $likely += " $($h.Likeliest[$q])=$([BonsaiHost]::Number($h.Logits[$q], '0.00'))" }
                $h.Tell("prompt $f pass ${p}: $many_ tokens in $([BonsaiHost]::Number($took, '0.0')) ms, $([BonsaiHost]::Number(1000 * $many_ / $took, '0.0')) tokens a second, likeliest$likely; medians, host, child, chip:$($h.Medians())")
            } }; $h.Tell('finished=bonsai')
        } finally { $h.Close() }; return $h
    }
}
