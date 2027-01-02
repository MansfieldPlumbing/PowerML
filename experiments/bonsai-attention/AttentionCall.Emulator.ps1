# Runs the one-call layer's steps in QEMU's user mode: dot-source after PSC's kernel test's beginning (Get-Code's $catalog, $step, $packets, $option, $layoutOf, $encoder, $encoding) and AttentionCall.Program.ps1.
function ConvertTo-CallSteps([object]$made, [object[]]$job) {
    $all = [Collections.Generic.List[object]]::new(); $all.AddRange($step::FromTables($catalog, $job))
    foreach ($part in $made.Parts) { $own = [object[]]$part.Steps; if ($part.Mode -eq 'Lanes') { $own = [object[]][FloatStand]::Lower([hashtable[]]$own) }; $list = $step::FromTables($catalog, $own); if ($part.Mode -ne 'Plain') { $list = $packets::Group($catalog, $list, $option::Create(4, 63, $true)) }; $all.AddRange($list) }
    $typed = [Array]::CreateInstance($step, $all.Count); $all.ToArray().CopyTo($typed, 0); , $typed
}
# Any program of that form: r18 fast memory, r20 the input, r21 what was given, from a page in, r23 the output. Returns the first $Kept bytes of the output and what was given from $BackAt on.
function Invoke-CallSteps([object]$made, [byte[]]$in, [byte[]]$given, [string]$Folder, [string]$Qemu, [int]$Kept, [int]$BackAt, [int]$Seconds = 300, [uint32]$Noise = 2463534242) {
    [long]$codeAt = 0x100000; [long]$fast = 0x10000000; [long]$inAt = 0x20000000; [long]$givenAt = 0x30000000; [long]$outAt = $given.Length -lt 0x0FF00000 ? 0x40000000 : 0x80000000L; $outBytes = $made.OutputBytes   # three layers or more of given reach past 0x40000000
    $s = [StepList]::new('start'); foreach ($pair in @(29, ($outAt + $outBytes + 65536)), @(18, $fast), @(20, $inAt), @(21, $givenAt), @(23, $outAt)) { $s.Imm($pair[0], $pair[1]) }; $s.Steps.Add(@{ Op = 'call-direct'; Label = 'connected_job' })
    foreach ($pair in @($outAt, $Kept), @(($givenAt + 4096 + $backAt), ($given.Length - $backAt))) { $s.Imm(6, 64); $s.Imm(0, 1); $s.Imm(1, $pair[0]); $s.Imm(2, $pair[1]); $s.Steps.Add(@{ Op = 'trap0'; i = 1 }) }
    $s.Imm(6, 94); $s.Imm(0, 0); $s.Steps.Add(@{ Op = 'trap0'; i = 1 })
    $list = ConvertTo-CallSteps $made ([object[]]($s.Steps.ToArray() + $made.Job)); $layout = $layoutOf::Create($catalog, $list); $code = [byte[]]::new($layout.Size); $encoder::Encode($encoding, $list, $layout, 0L, [Collections.Generic.Dictionary[string, long]]::new(), $code, 0)
    # ELF, 32 bits, for machine 164: code, fast memory with noise in it, input, given behind 4,096 bytes of a header, and room for the output
    $fastBytes = [byte[]]::new(8388608); $C::Noise($fastBytes, 0, $fastBytes.Length, $Noise); $head = [byte[]]::new(65536); ([byte[]](0x7F, 0x45, 0x4C, 0x46, 1, 1, 1)).CopyTo($head, 0)
    foreach ($pair in @(16, 2), @(18, 164), @(40, 52), @(42, 32), @(44, 5)) { [BitConverter]::GetBytes([uint16]$pair[1]).CopyTo($head, $pair[0]) }; foreach ($pair in @(20, 1), @(24, $codeAt), @(28, 52), @(36, 0x73)) { [BitConverter]::GetBytes([uint32]$pair[1]).CopyTo($head, $pair[0]) }
    $file = "$Folder/run-$PID"; $stream = [IO.File]::Create($file); $part = 52; [long]$at = 65536
    try {
        $stream.Position = 65536
        foreach ($one in @($codeAt, $code, 0, 5), @($fast, $fastBytes, 0, 6), @($inAt, $in, 0, 6), @(($givenAt + 4096), $given, 4096, 6), @($outAt, [byte[]]::new(0), ($outBytes + 131072), 6)) {
            # the given starts a page into its 64 KB
            $skip = [int]($one[0] % 65536); [long]$more = $one[0] -eq $outAt ? $one[2] : 0; $stream.Position = $at + $skip; $stream.Write($one[1], 0, $one[1].Length)
            foreach ($value in 1, ($at + $skip), $one[0], $one[0], $one[1].Length, ($one[1].Length + $more), $one[3], 65536) { [BitConverter]::GetBytes([uint32]$value).CopyTo($head, $part); $part += 4 }; $at = ($at + $skip + $one[1].Length + 65535) -band -65536
        }
        $stream.Position = 0; $stream.Write($head, 0, $head.Length)
    } finally { $stream.Dispose() }
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($file, 'UserRead,UserWrite,UserExecute') }; $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $info = [Diagnostics.ProcessStartInfo]::new($Qemu, [string[]]@('-cpu', 'v73', $file)); $info.RedirectStandardOutput = $true; $process = [Diagnostics.Process]::Start($info); $said = [IO.MemoryStream]::new(); $copying = $process.StandardOutput.BaseStream.CopyToAsync($said)
        if (!$process.WaitForExit(1000 * $Seconds)) { $process.Kill($true); throw "The program was still running after $Seconds s." }; $copying.Wait(); if ($process.ExitCode) { throw "The program ended with $($process.ExitCode)." }
    } finally { Remove-Item -LiteralPath $file -ErrorAction Ignore }
    $script:codeBytes = $code.Length; $script:ranSeconds = $clock.Elapsed.TotalSeconds; , $said.ToArray()
}
function Invoke-AttentionCall([string]$Folder, [string]$Qemu, [string]$Which = 'whole', [byte[]]$Cache, [int]$Seconds = 300, [uint32]$Noise = 2463534242, [switch]$Stall, [switch]$Late, [switch]$Everything, [switch]$Runner) {
    $made = New-AttentionCallSteps -Emulate -Which $Which -Stall:$Stall -Late:$Late -Runner:$Runner; $in = [IO.File]::ReadAllBytes("$Folder/check-in.bin"); $given = [IO.File]::ReadAllBytes("$Folder/check-tables.bin"); $cacheAt = 4096 * [BitConverter]::ToInt32($in, [AttentionCall]::XBytes + 12); if ($Cache) { $Cache.CopyTo($given, $cacheAt) }; $backAt = $Everything ? 0 : $cacheAt   # -Everything: all that was given comes back, not only this layer's cache
    $all = Invoke-CallSteps $made $in $given $Folder $Qemu (Get-AttentionCallStacks 0) $backAt $Seconds $Noise; $codeBytes = $script:codeBytes
    $first = Get-AttentionCallStacks 0; if ($all.Length -ne $first + $given.Length - $backAt) { throw "The program wrote $($all.Length) bytes." }
    $d = 512 * [AttentionCall]::Digests; $word = { param($o) [BitConverter]::ToInt32($all, $o) }
    $back = [byte[]]::new($all.Length - $first); [Array]::Copy($all, $first, $back, 0, $back.Length)   # not by a range: with -Everything it is some 200 MB
    [pscustomobject]@{ Layer = (& $word 180); Done = (& $word 44); Quit = (& $word 176); Record = $all[0..4095]; Digests = $all[4096..(4095 + $d)]; X = [byte[]]$all[(4096 + $d)..($first - 1)]; Cache = $back; Seconds = $script:ranSeconds; CodeBytes = $codeBytes }
}
# The same for AttentionLine.Program.ps1, 128 rows a call
function Invoke-AttentionLine([string]$Folder, [string]$Qemu, [byte[]]$Cache, [int]$Seconds = 300, [uint32]$Noise = 2463534242, [switch]$Stall, [switch]$Late, [switch]$Touch, [switch]$Deep = $script:deep_) {
    $made = New-AttentionLineSteps -Emulate -Stall:$Stall -Late:$Late -Touch:$Touch -Deep:$Deep; $in = [IO.File]::ReadAllBytes("$Folder/check-in.bin"); $given = [IO.File]::ReadAllBytes("$Folder/check-tables.bin"); $cacheAt = 4096 * [BitConverter]::ToInt32($in, 2 * [AttentionLine]::XBytes + 12); if ($Cache) { $Cache.CopyTo($given, $cacheAt) }
    $first = Get-AttentionLineStacks 0; $all = Invoke-CallSteps $made $in $given $Folder $Qemu $first $cacheAt $Seconds $Noise; if ($all.Length -ne $first + $given.Length - $cacheAt) { throw "The program wrote $($all.Length) bytes." }; $word = { param($o) [BitConverter]::ToInt32($all, $o) }
    [pscustomobject]@{ Layer = (& $word 180); Done = (& $word 44); Quit = (& $word 176); Record = $all[0..4095]; Digests = $all[4096..(4095 + 512 * [AttentionLine]::Digests)]; X = [byte[]]$all[8192..($first - 1)]; Cache = [byte[]]$all[$first..($all.Length - 1)]; Seconds = $script:ranSeconds; CodeBytes = $script:codeBytes }
}
