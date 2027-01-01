#requires -Version 7.4
# Runs on the phone, inside PowerML's runner (-HostScript): how long a handover between arenas takes (New-Handover.ps1 says what is timed). The app allocates and fills the baton and starts one child per arena; no arena is the
# app's own here, so that all of them are the same program. Each form has children and a baton of its own. Arguments: Arenas, Turns (of each arena), Bytes (that move, a multiple of 128), Forms (such as 2013; 3 is form 2
# without dropping the line before a look, the control), Reserve.
param([hashtable]$Phone)
$ErrorActionPreference = 'Stop'; $culture = [Globalization.CultureInfo]::InvariantCulture
$M = [Runtime.InteropServices.Marshal]; $native = $Phone.Native; $abi = $Phone.Abi
$want = @{}; foreach ($pair in $Phone.Arguments.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) { $two = $pair.Split(':', 2); $want[$two[0]] = $two[1] }
$progress = [IO.Path]::Combine($Phone.Directory, 'ring-stream-progress.txt'); [IO.File]::WriteAllText($progress, ''); $lines = [Collections.Generic.List[string]]::new()
function Say([string]$text) { $lines.Add($text); [IO.File]::AppendAllText($progress, "$text`n") }
$allocate = & $abi.BindExport $native 'rpcmem_alloc' ([IntPtr]) ([Type[]]@([int], [uint32], [int])); $release = & $abi.BindExport $native 'rpcmem_free' ([void]) ([Type[]]@([IntPtr])); $toFile = & $abi.BindExport $native 'rpcmem_to_fd' ([int]) ([Type[]]@([IntPtr]))
# sockets and file numbers by the kernel's own calls (New-Handover.ps1's end), without a C runtime
$calls = [Runtime.InteropServices.NativeLibrary]::Load([IO.Path]::Combine($Phone.Directory, 'libhand-calls.so')); $socketpair = & $abi.BindExport $calls 'ask_socketpair' ([int]) ([Type[]]@([int], [int], [int], [IntPtr])); $dup3 = & $abi.BindExport $calls 'ask_dup3' ([int]) ([Type[]]@([int], [int], [int])); $close = & $abi.BindExport $calls 'ask_close' ([int]) ([Type[]]@([int])); $sendmsg = & $abi.BindExport $calls 'ask_sendmsg' ([IntPtr]) ([Type[]]@([int], [IntPtr], [int]))
[int]$arenas = $want.Arenas; [int]$turns = $want.Turns; [int]$bytes = $want.Bytes; [int]$room = 4194304; [int]$words = $bytes / 4; [int]$wordsAt = 1572864; [int]$turnsAt = 2097152
$search = [IO.Path]::GetFullPath([IO.Path]::Combine($Phone.Directory, '..', 'dsp')) + ';/vendor/lib/rfsa/adsp;/vendor/dsp/cdsp;/dsp'; $children = [Collections.Generic.List[object]]::new()
# The child's lines up to one that says $until, within 60 s
function Read-Child($one, [string]$until) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 60) {
        if (!$one.Reading) { $one.Reading = $one.Process.StandardOutput.ReadLineAsync() }; if (!$one.Reading.Wait(200)) { continue }
        $line = $one.Reading.Result; $one.Reading = $null; if ($null -eq $line) { break }; if ($line -eq $until) { return }; Say "arena=$($one.Number) $line"
    }
    $said = ''; if ($one.Errors.Wait(2000)) { $said = $one.Errors.Result }; throw "arena $($one.Number) did not say $until; exited=$($one.Process.HasExited) $($said.Substring(0, [Math]::Min(300, $said.Length)).Replace("`n", ' '))"
}
function Start-Arena([int]$arena, [int]$form, [IntPtr]$baton) {
    $pair = $M::AllocHGlobal(8); if ($socketpair.Invoke(1, 0x80001, 0, $pair)) { throw 'socketpair failed' }; [int]$mine = $M::ReadInt32($pair, 0); [int]$theirs = $M::ReadInt32($pair, 4); $M::FreeHGlobal($pair); if ($dup3.Invoke($theirs, 900, 0) -ne 900) { throw 'dup3 failed' }
    $start = [Diagnostics.ProcessStartInfo]::new('/system/bin/linker64'); $start.ArgumentList.Add([IO.Path]::Combine($Phone.Directory, 'hand-child')); $start.UseShellExecute = $false; $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    $plain = [int]($form -eq 3); $library = $form -eq 1 ? 'handpart' : 'hand'; foreach ($one in @('ADSP_LIBRARY_PATH', $search), @('DSP_LIBRARY_PATH', $search), @('LD_LIBRARY_PATH', '/vendor/lib64'), @('ARENA_LIBRARY', "file:///libbg_${library}_skel.so?bg_${library}_skel_handle_invoke&_modver=1.0&_dom=cdsp"), @('ARENA', "$arena"), @('ARENAS', "$arenas"), @('TURNS', "$turns"), @('FORM', "$($plain ? 2 : $form)"), @('BYTES', "$bytes"), @('PLAIN', "$plain"), @('TICKS', ($plain ? '19200000' : '96000000'))) { $start.Environment[$one[0]] = $one[1] }
    $process = [Diagnostics.Process]::Start($start); $null = $close.Invoke(900); $null = $close.Invoke($theirs); $one = [pscustomobject]@{ Number = $arena; Process = $process; Errors = $process.StandardError.ReadToEndAsync(); Reading = $null }; $children.Add($one)
    # the baton's file number, as RingStream.Children.Host.ps1 sent a whole arena's
    $block = $M::AllocHGlobal(512); for ([int]$i = 0; $i -lt 512; $i += 8) { $M::WriteInt64($block, $i, 0) }; $M::WriteIntPtr($block, 16, [IntPtr]::Add($block, 64)); $M::WriteInt64($block, 24, 1); $M::WriteIntPtr($block, 64, [IntPtr]::Add($block, 96)); $M::WriteInt64($block, 72, 1)
    $M::WriteIntPtr($block, 32, [IntPtr]::Add($block, 128)); $M::WriteInt64($block, 40, 24); $M::WriteInt64($block, 128, 20); $M::WriteInt32($block, 136, 1); $M::WriteInt32($block, 140, 1); $M::WriteInt32($block, 144, [int]$toFile.Invoke($baton))
    [long]$sent = ([IntPtr]$sendmsg.Invoke($mine, $block, 0)).ToInt64(); $M::FreeHGlobal($block); $null = $close.Invoke($mine); if ($sent -ne 1) { throw "sendmsg gave $sent" }; Read-Child $one 'mapped'; $one
}
function Stop-Children { foreach ($one in $children) { $process = $one.Process; try { if (!$process.HasExited) { $process.StandardInput.Close(); if (!$process.WaitForExit(8000)) { $process.Kill(); $null = $process.WaitForExit(3000); Say "note=killed arena $($one.Number)" } } } catch { Say "note=could not end a child: $($_.Exception.Message)" } }; $children.Clear() }
# microseconds from ticks of 19.2 MHz: median, 99 in 100, worst
function Show([string]$name, [Collections.Generic.List[double]]$of) { $of.Sort(); $n = $of.Count; $at = { param([double]$q) ($of[[int][Math]::Min($n - 1, [Math]::Floor($q * $n))] / 19.2).ToString('0.0', $culture) }; "$name=$(& $at 0.5)/$(& $at 0.99)/$(& $at 1)" }
try {
    foreach ($form in $want.Forms.ToCharArray().ForEach({ [int]"$_" })) {
        $baton = $allocate.Invoke(25, [uint32]0, $room); if ($baton -eq [IntPtr]::Zero) { throw 'rpcmem_alloc gave nothing' }
        try {
            $M::Copy([byte[]]::new($room), 0, $baton, $room); [int[]]$given = [int[]]::new($words); $random = [Random]::new(1 + $form); for ([int]$i = 0; $i -lt $words; $i++) { $given[$i] = $random.Next() }; $M::Copy($given, 0, $baton, $words); $M::WriteInt32($baton, $wordsAt, 1); [Threading.Thread]::MemoryBarrier()
            $all = @(for ([int]$a = 0; $a -lt $arenas; $a++) { Start-Arena $a $form $baton })
            # the first arena last, when the others are waiting
            for ([int]$a = $arenas - 1; $a -ge 0; $a--) { $all[$a].Process.StandardInput.Write('g'); $all[$a].Process.StandardInput.Flush(); [Threading.Thread]::Sleep(50) }; $failed = ''; foreach ($one in $all) { try { Read-Child $one 'done' } catch { $failed += " $($_.Exception.Message)" } }
            [Threading.Thread]::MemoryBarrier(); $counts = @(for ([int]$a = 0; $a -lt $arenas; $a++) { $M::ReadInt32($baton, $wordsAt + 512 + 128 * $a) }); [int]$had = ($counts | Measure-Object -Sum).Sum
            # x becomes 3 x + 65,537 (arena + 1) a turn, all modulo 2^32: what the turns that were had should have made of the numbers
            [long]$times = 1; [long]$more = 0; for ([int]$n = 0; $n -lt $had; $n++) { $times = 3 * $times -band 0xFFFFFFFFL; $more = (3 * $more + 65537 * ($n % $arenas + 1)) -band 0xFFFFFFFFL }
            [byte[]]$got = [byte[]]::new($bytes); $M::Copy($baton, $got, 0, $bytes); [int]$wrong = 0; for ([int]$i = 0; $i -lt $words; $i++) { if ([long][BitConverter]::ToUInt32($got, 4 * $i) -ne (($times * $given[$i] + $more) -band 0xFFFFFFFFL)) { $wrong++ } }
            Say "form=$form arenas=$arenas bytes=$bytes turns=$($counts -join ',') of=$turns wrong=$wrong of=$words$($failed ? " failed:$failed" : '')"
            [int]$last = [Math]::Min($had, $arenas * $turns); $t = { param([int]$n, [int]$o) [long][BitConverter]::ToUInt32([BitConverter]::GetBytes($M::ReadInt32($baton, $turnsAt + 128 * $n + $o)), 0) }; $less = { param([long]$one, [long]$other) [double](($one - $other) -band 0xFFFFFFFFL) }
            $lists = @{}; foreach ($name in 'handover', 'word', 'take', 'in', 'change', 'out', 'give', 'round') { $lists[$name] = [Collections.Generic.List[double]]::new() }
            # the first round is a warm-up and counts nowhere. A handover: from the last byte out of fast memory to the next arena having all it needs to start reading
            for ([int]$n = $arenas; $n -lt $last; $n++) {
                $seen, $ready, $in, $changed, $out, $gave = foreach ($o in 0, 4, 8, 12, 16, 20) { & $t $n $o }; $before = & $t ($n - 1) 16
                $lists.handover.Add((& $less $ready $before)); $lists.word.Add((& $less $seen $before)); $lists.take.Add((& $less $ready $seen)); $lists.in.Add((& $less $in $ready)); $lists.change.Add((& $less $changed $in)); $lists.out.Add((& $less $out $changed)); $lists.give.Add((& $less $gave $out)); $lists.round.Add((& $less $ready (& $t ($n - $arenas) 4)))
            }
            if ($lists.handover.Count) { Say "form=$form us, median/99 %/worst of $($lists.handover.Count): $(@(foreach ($name in 'handover', 'word', 'take', 'in', 'change', 'out', 'give', 'round') { Show $name $lists[$name] }) -join ' ')" }
        } finally { Stop-Children; $release.Invoke($baton) }
    }
    Say 'finished=handover'
}
catch { Say "error=$(($_.Exception.Message + ' ' + $_.ScriptStackTrace).Replace("`r", ' ').Replace("`n", ' '))" }
, [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n")
