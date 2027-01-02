#requires -Version 7.7
<#
.SYNOPSIS
Runs the tables' one call in QEMU for a recurrent layer of Bonsai 2.5 27B and 64, 128 or 192 rows, and holds its rows against exact arithmetic. No phone.
.DESCRIPTION
The matrix unit, the copies and the threads are stand-ins (../bonsai-attention/README.md, "What stands in"). Limit, set before its first run: 1 % relative RMS for each kind of rows. Left out of the reference are both the 8-bit codes and the
odd scales, so what differs is those and the chip. -Write puts the digests into Tables.Expected.csv, otherwise they are held against it. -Again takes the folder that an earlier run has filled. -Late and -Stall: copies that come late, or stop after 100.
-Touch, with -Recurrence: the matrix unit's thread runs the recurrence's jobs by the phone's own steps, and a routine stands in place of each of the unit's words and takes what the steps left in the registers: a wrong address or a register
that does not last shows in the numbers.
-Recurrence goes on through the recurrence, from empty tables, and holds what goes on to out_proj and the 48 tables against the reference; a second call gets the first one's tables and kept rows.
-OutProj runs the matrix behind the recurrence instead (Out.Program.ps1), on the reference's numbers of the heads; the limit is the same, for what it adds to x.
.EXAMPLE
./experiments/bonsai-recur-tables/Test-Tables.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1 -RowGroups 1, 2
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateRange(0, 62)][int[]]$Layer = 0, [ValidateRange(1, 3)][int[]]$RowGroups = 1, [int]$Places = 32, [int]$Ring = 4, [int]$Tiles = 8, [int]$Slots = 4, [switch]$Write, [switch]$Late, [switch]$Stall, [switch]$Again, [switch]$Recurrence, [switch]$Touch, [switch]$OutProj, [switch]$Half)
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $given_ = @{ Weights = (Resolve-Path -LiteralPath $Weights).Path; Values = (Resolve-Path -LiteralPath $Values).Path; Psc = $psc_ }; $tool = Split-Path $psc_
$form = @{ Places = $Places; Ring = $Ring; Bytes = $Tiles; Slots = $Slots; Late = [bool]$Late; Stall = [bool]$Stall }; $qemu_ = $Qemu; $layers_ = $Layer; $counts_ = $RowGroups; $write_ = [bool]$Write; $again_ = [bool]$Again; $work = "$root/build/bonsai-attention"; $null = New-Item -ItemType Directory -Force $work
$clock_ = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock_.Elapsed.TotalSeconds, $text) }
$lines = [IO.File]::ReadAllLines("$tool/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$tool/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime $work; . "$PSScriptRoot/Tables.Program.ps1"; . "$PSScriptRoot/Out.Program.ps1"; . "$PSScriptRoot/Recurrence.Steps.ps1"; . "$PSScriptRoot/Half.Program.ps1"; . "$PSScriptRoot/../bonsai-attention/AttentionCall.Emulator.ps1"
$out_ = [bool]$OutProj; $half_ = [bool]$Half; $recur_ = [bool]$Recurrence -or $half_; $touch_ = [bool]$Touch; if ($recur_) { . "$root/qwen/Qwen.ps1"; Import-Qwen }; $name_ = $out_ ? 'Out' : 'Tables'; $csv = "$PSScriptRoot/$name_.Expected.csv"; $there = @(if (Test-Path -LiteralPath $csv) { Import-Csv $csv }); $made = [Collections.Generic.List[object]]::new(); $table = [Collections.Generic.List[object]]::new(); $bad = 0
foreach ($now in $layers_) { $runs = @{}; foreach ($count in $counts_) {
        $rows = 64 * $count; $folder_ = "$root/build/bonsai-recur-tables/$($half_ ? 'half-' : $out_ ? 'out-' : $recur_ ? 'recur-' : '')layer$now-$count"; if (!$again_ -or !(Test-Path -LiteralPath "$folder_/check-run.txt")) { Say (& "$PSScriptRoot/New-TablesFixture.ps1" @given_ -Layer $now -RowGroups $count -Everything -Recurrence:$recur_ -OutProj:$out_ -Half:$half_) }
        $P = [Reflection.Assembly]::LoadFrom(@(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1].FullName).GetType('BonsaiPlain', $true)
        $C, $T = foreach ($name in "$PSScriptRoot/../bonsai-attention/AttentionCall", "$PSScriptRoot/Tables") { $class = "$(Split-Path -Leaf $name)Plain"; [Reflection.Assembly]::LoadFrom("$work/$class-$((Get-FileHash "$name.Arithmetic.ps1").Hash.Substring(0, 16)).dll").GetType($class, $true) }
        if ($out_) {
            $form.Remove('Slots'); if ($form.Places -gt 8) { $form.Places = 4 }; $steps = New-OutSteps -Emulate -Groups $count @form; $in = [IO.File]::ReadAllBytes("$folder_/check-in.bin"); $tables = [IO.File]::ReadAllBytes("$folder_/check-tables.bin")
            $all = Invoke-CallSteps $steps $in $tables $folder_ $qemu_ (8192 + $count * [OutCall]::XBytes) $tables.Length 500 (88675123 + $count); $done = [BitConverter]::ToInt32($all, 44); $quit = [BitConverter]::ToInt32($all, 176)
            if ($form.Stall) { if ($done -eq 2) { Say "layer $now, $rows rows: the copies stopped, wait $quit gave up, all threads left" } else { $bad++; Say "the copies stopped, and done says $done" }; continue }
            if ($done -ne 1) { throw "Layer ${now}: done says $done, wait $quit." }; Say "layer $now, $rows rows: one call, $($script:ranSeconds.ToString('0')) s in QEMU, $($steps.VtcmUsed) bytes of fast memory"
            $was = [int[]]::new($count * 327680); $is = [int[]]::new($was.Length); [Buffer]::BlockCopy($in, 0, $was, 0, 4 * $was.Length); [Buffer]::BlockCopy($all, 8192, $is, 0, 4 * $is.Length); $line = [ordered]@{ Layer = $now; Rows = $rows }
            foreach ($name in 'joined', 'x1') {
                [double]$d = 0; [double]$whole = 0; for ($g = 0; $g -lt $count; $g++) { $b = [IO.File]::ReadAllBytes("$($given_.Values)/layer$now/block$($g -band 1)/exact/$name.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); for ($i = 0; $i -lt $v.Length; $i++) { $n = 327680 * $g + $i; $got = ($is[$n] - ($name -eq 'joined' ? $was[$n] : 0)) / 1048576.0; $d += ($got - $v[$i]) * ($got - $v[$i]); $whole += [double]$v[$i] * $v[$i] } }
                $r = [Math]::Sqrt($d / $whole); if (!($r -le 0.01)) { $bad++ }; $line[$name] = '{0:0.000} %' -f (100 * $r)
            }
            $table.Add([pscustomobject]$line); for ($n = 0; $n -lt 8; $n++) { $made.Add([pscustomobject][ordered]@{ Layer = $now; Groups = $count; Block = $n; Digest = [Convert]::ToHexString($all, 4096 + 128 * $n, 16) }) }; continue
        }
        if ($recur_) {
            $steps = $half_ ? (New-HalfSteps -Emulate -Touch:$touch_ -Groups $count -Form $form) : (New-TablesSteps -Emulate -Recurrence -Touch:$touch_ -Groups $count @form); $second = Get-HalfSecond $count -Emulate; $in = [IO.File]::ReadAllBytes("$folder_/check-in.bin"); $tables = [IO.File]::ReadAllBytes("$folder_/check-tables.bin"); $valuesAt = Get-TablesOutput; $x = [TablesCall]::XBytes; $tablesAt = $valuesAt + 6 * $count * [RecurCall]::HeadBytes
            $file = ([type]'Safetensors')::Open("$($given_.Weights)/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $signs = $file.Find('signs.6144').Bytes(0, 6144); $file.Close()
            # 64 rows: two calls, the second with what the first gave back. 128: one
            foreach ($turn_ in 0..($count -eq 1 ? 1 : 0)) {
                if ($turn_) { if ($form.Stall) { break }; if (!(Test-Path -LiteralPath "$root/build/bonsai-recur-tables/recur-layer$now-2/check-run.txt")) { Say (& "$PSScriptRoot/New-TablesFixture.ps1" @given_ -Layer $now -RowGroups 2 -Everything -Recurrence) }; [Buffer]::BlockCopy([IO.File]::ReadAllBytes("$root/build/bonsai-recur-tables/recur-layer$now-2/check-in.bin"), $x, $in, 0, $x); [Array]::Copy($all, 184, $in, $x + 16, 4); [Array]::Copy($all, 8192, $in, $x + 128, [TablesCall]::KeptBytes); [Array]::Copy($all, $tablesAt, $in, $x + 128 + [TablesCall]::KeptBytes, [RecurCall]::TableBytes) }
                $all = Invoke-CallSteps $steps $in $tables $folder_ $qemu_ ($half_ ? $second + 8192 + $count * $x : $tablesAt + [RecurCall]::TableBytes) $tables.Length 900 (88675123 + $count); $done = [BitConverter]::ToInt32($all, 44); $quit = [BitConverter]::ToInt32($all, 176)
                if ($form.Stall) { if ($done -eq 2) { Say "layer $now, $rows rows: the copies stopped, wait $quit gave up, all threads left" } else { $bad++; Say "the copies stopped, and done says $done" }; continue }
                if ($done -ne 1) { throw "Layer ${now}: done says $done, wait $quit." }; Say "layer $now, $rows rows, call $($turn_ + 1): $($script:ranSeconds.ToString('0')) s in QEMU, $($steps.VtcmUsed) bytes of fast memory"
                $read = { param($block, $name) $b = [IO.File]::ReadAllBytes("$($given_.Values)/layer$now/block$block/exact/$name.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , [double[]]$P::Wide($v) }
                $got = $T::Heads($all, $valuesAt, $rows, $signs); $line = [ordered]@{ Layer = $now; Rows = $rows; From = 64 * $turn_ }; $off = [double[]]::new(2); foreach ($g in 0..($count - 1)) { $d = $T::Off([double[]]$got[(393216 * $g)..(393216 * $g + 393215)], (& $read (($g + $turn_) -band 1) 'e')); $off[0] += $d[0]; $off[1] += $d[1] }
                $last = $turn_ + $count - 1; $d = $T::Off($T::Tables($all, $tablesAt), (& $read $last 'state')); foreach ($one in @('e', $off), @('tables', $d)) { $r = [Math]::Sqrt($one[1][0] / $one[1][1]); if (!($r -le 0.01)) { $bad++ }; $line[$one[0]] = '{0:0.000} %' -f (100 * $r) }; $table.Add([pscustomobject]$line)
                $runs["$count-$turn_"] = $all
                # the answer that a phone is held against (check-expected.bin), counted as the host counts it, has to say the same
                if ($half_) {
                    # out_proj behind it: what it adds to x, and x1, against the reference
                    $is = [int[]]::new($count * 327680); $was = [int[]]::new($is.Length); [Buffer]::BlockCopy($all, $second + 8192, $is, 0, 4 * $is.Length); [Buffer]::BlockCopy($in, 0, $was, 0, 4 * $was.Length); $said_ = @()
                    foreach ($name in 'joined', 'x1') {
                        [double]$sum_ = 0; [double]$whole_ = 0; for ($g = 0; $g -lt $count; $g++) { $v = & $read (($g + $turn_) -band 1) $name; for ($i = 0; $i -lt 327680; $i++) { $n = 327680 * $g + $i; $one_ = ($is[$n] - ($name -eq 'joined' ? $was[$n] : 0)) / 1048576.0 - $v[$i]; $sum_ += $one_ * $one_; $whole_ += $v[$i] * $v[$i] } }
                        $r = [Math]::Sqrt($sum_ / $whole_); if (!($r -le 0.01)) { $bad++ }; $said_ += '{0}={1:0.000} %' -f $name, (100 * $r)
                    }
                    Say "layer $now, $rows rows, call $($turn_ + 1), behind out_proj: $($said_ -join ' ')"
                }
                if (!$turn_ -and !$half_) { $want_ = [IO.File]::ReadAllBytes("$folder_/check-expected.bin"); $is = [int[]]::new(($want_.Length - 1572864) / 4); $was = [int[]]::new($is.Length); [Buffer]::BlockCopy($all, $valuesAt, $is, 0, 4 * $is.Length); [Buffer]::BlockCopy($want_, 0, $was, 0, 4 * $is.Length); [double]$sum_ = 0; [double]$whole_ = 0; for ($i = 0; $i -lt $is.Length; $i++) { [double]$v = $was[$i]; [double]$e_ = $is[$i] - $v; $sum_ += $e_ * $e_; $whole_ += $v * $v }; [double]$sum2_ = 0; [double]$whole2_ = 0; for ($i = 4 * $is.Length; $i -lt $want_.Length; $i += 2) { [double]$v = [BitConverter]::ToHalf($want_, $i); [double]$e_ = [double][BitConverter]::ToHalf($all, $valuesAt + $i) - $v; $sum2_ += $e_ * $e_; $whole2_ += $v * $v }
                    $heads_ = [Math]::Sqrt($sum_ / $whole_); $kept_tables = [Math]::Sqrt($sum2_ / $whole2_); if (!($heads_ -le 0.01 -and $kept_tables -le 0.01)) { $bad++ }; Say ('layer {0}, {1} rows, as the host counts it: off_by heads={2:0.000}% tables={3:0.000}%' -f $now, $rows, (100 * $heads_), (100 * $kept_tables)) }
                if (!$turn_) { for ($n = 0; $n -lt 18; $n++) { $made.Add([pscustomobject][ordered]@{ Layer = $now; Groups = $count; Block = $n; Digest = [Convert]::ToHexString($all, 4096 + 128 * $n, 16) }) } }
            }; continue
        }
        $steps = New-TablesSteps -Emulate -Groups $count @form; $in = [IO.File]::ReadAllBytes("$folder_/check-in.bin"); $tables = [IO.File]::ReadAllBytes("$folder_/check-tables.bin"); $valuesAt = Get-TablesOutput; $block = [TablesCall]::BlockBytes * $count
        $all = Invoke-CallSteps $steps $in $tables $folder_ $qemu_ ($valuesAt + [TablesCall]::Blocks * $block) $tables.Length 500 (88675123 + $count); $done = [BitConverter]::ToInt32($all, 44); $quit = [BitConverter]::ToInt32($all, 176)
        if ($form.Stall) { if ($done -eq 2) { Say "layer $now, $rows rows: the copies stopped, wait $quit gave up, all threads left" } else { $bad++; Say "the copies stopped, and done says $done" }; continue }
        if ($done -ne 1) { throw "Layer ${now}: done says $done, wait $quit." }; Say "layer $now, $rows rows: one call, $($script:ranSeconds.ToString('0')) s in QEMU, $($steps.VtcmUsed) bytes of fast memory"
        $read = { param($set, $name, $width) $y = [Collections.Generic.List[double]]::new(); for ($g = 0; $g -lt $count; $g++) { $b = [IO.File]::ReadAllBytes("$($given_.Values)/layer$now/block$($g -band 1)/$set/$name.f32"); $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); $y.AddRange([double[]]$P::Wide($v)) }; , $y.ToArray() }
        # columns $first to $first + $columns - 1 of rows of $width, and, for the gate, their SiLU
        $cut = { param([double[]]$y, $width, $first, $columns) $made_ = [double[]]::new($rows * $columns); for ($r = 0; $r -lt $rows; $r++) { [Array]::Copy($y, $width * $r + $first, $made_, $columns * $r, $columns) }; , $made_ }
        $kinds = 'queries', 'keys', 'values', 'gate', 'fade', 'rate'
        foreach ($set in 'exact', 'coded') {
            $bent = & $read $set 'bent' 10240; $side = & $read $set 'side' 6144; for ($i = 0; $i -lt $side.Length; $i++) { $side[$i] = $P::Silu($side[$i]) }; $off = [ordered]@{}; foreach ($kind in $kinds) { $off[$kind] = [double[]]::new(2) }
            $take = { param($kind, $got, $want) $d = $T::Off([double[]]$got, [double[]]$want); $off[$kind][0] += $d[0]; $off[$kind][1] += $d[1] }
            for ($h = 0; $h -lt 16; $h++) { foreach ($e in 0..7) { $kind, $from, $width, $first = switch ($e) { 0 { 'queries', $bent, 10240, (128 * $h) } 1 { 'keys', $bent, 10240, (2048 + 128 * $h) } { $_ -in 2, 3, 4 } { 'values', $bent, 10240, (4096 + 128 * (3 * $h + $e - 2)) } default { 'gate', $side, 6144, (128 * (3 * $h + $e - 5)) } }; & $take $kind ($T::Read($all, $valuesAt + $block * ($h + 1), $rows, $e, 0, 128)) (& $cut $from $width $first 128) } }
            & $take 'fade' ($T::Read($all, $valuesAt, $rows, 7, 32, 48)) (& $read $set 'fade' 48); & $take 'rate' ($T::Read($all, $valuesAt, $rows, 7, 80, 48)) (& $read $set 'rate' 48)
            $line = [ordered]@{ Layer = $now; Rows = $rows; Against = $set }; foreach ($kind in $kinds) { $r = [Math]::Sqrt($off[$kind][0] / $off[$kind][1]); if (!($r -le 0.01)) { $bad++ }; $line[$kind] = '{0:0.000} %' -f (100 * $r) }; $table.Add([pscustomobject]$line)
        }
        $runs[$count] = @($in, $tables, $all); for ($n = 0; $n -lt 18; $n++) { $made.Add([pscustomobject][ordered]@{ Layer = $now; Groups = $count; Block = $n; Digest = [Convert]::ToHexString($all, 4096 + 128 * $n, 16) }) }
    }
    if ($recur_ -and $runs['1-1'] -and $runs['2-0']) {
        $one, $two, $both = $runs['1-0'], $runs['1-1'], $runs['2-0']; $h_ = [RecurCall]::HeadBytes; $same = [Linq.Enumerable]::SequenceEqual([ArraySegment[byte]]::new($two, $valuesAt + 6 * $h_, [RecurCall]::TableBytes), [ArraySegment[byte]]::new($both, $valuesAt + 12 * $h_, [RecurCall]::TableBytes))
        foreach ($p_ in 0..5) { foreach ($g in 0, 1) { $same = $same -and [Linq.Enumerable]::SequenceEqual([ArraySegment[byte]]::new(($g ? $two : $one), $valuesAt + $p_ * $h_, $h_), [ArraySegment[byte]]::new($both, $valuesAt + (2 * $p_ + $g) * $h_, $h_)) } }
        if (!$same) { $bad++; Say 'NOT THE SAME: two calls of 64 rows and one of 128' } else { Say "layer ${now}: two calls of 64 rows give the same bytes as one of 128, and the same tables" }
    }
    # 64 rows, then the next 64 with the three rows that the first call gave back, have to be the same bytes as 128 together
    if ($runs[1] -and $runs[2]) {
        $x = [TablesCall]::XBytes; $in, $tables, $before = $runs[1]; $both = $runs[2][2]; $in = [byte[]]$in.Clone(); [Array]::Copy($runs[2][0], $x, $in, 0, $x); [Array]::Copy($before, 184, $in, $x + 16, 4); [Array]::Copy($before, 8192, $in, $x + 128, [TablesCall]::KeptBytes)
        $steps = New-TablesSteps -Emulate -Groups 1 @form; $block = [TablesCall]::BlockBytes; $after = Invoke-CallSteps $steps $in $tables $folder_ $qemu_ ($valuesAt + [TablesCall]::Blocks * $block) $tables.Length 500 88675123; if ([BitConverter]::ToInt32($after, 44) -ne 1) { throw 'The second call didn''t end.' }
        $one = { param($all, $rows, $first) $sha = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256'); for ($b = 0; $b -lt [TablesCall]::Blocks; $b++) { for ($e = $b ? 0 : 7; $e -lt 8; $e++) { $skip = $b ? 0 : 128; for ($r = 0; $r -lt 64; $r++) { $sha.AppendData($all, $valuesAt + [TablesCall]::BlockBytes / 64 * $rows * $b + 512 * ($rows * $e + $first + $r) + $skip, 512 - $skip) } } }; [Convert]::ToHexString($sha.GetHashAndReset(), 0, 8) }
        $pairs = @((& $one $before 64 0), (& $one $both 128 0)), @((& $one $after 64 0), (& $one $both 128 64)); $kept_ = [Convert]::ToHexString($after, 8192, [TablesCall]::KeptBytes) -ceq [Convert]::ToHexString($both, 8192, [TablesCall]::KeptBytes)
        if ($pairs[0][0] -cne $pairs[0][1] -or $pairs[1][0] -cne $pairs[1][1] -or !$kept_) { $bad++; Say "NOT THE SAME: two calls of 64 rows and one of 128: $(($pairs | ForEach-Object { $_ -join ' ' }) -join ', '), kept rows $kept_" } else { Say "layer ${now}: two calls of 64 rows give the same bytes as one of 128, and the same three rows for the next" }
    }
}
$table | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
if ($made.Count) {
    $mine = { param($one) [int]$one.Layer -in $layers_ -and [int]$one.Groups -in $counts_ }; $text = { param($list) ($list | Sort-Object -Stable { [int]$_.Layer }, { [int]$_.Groups } | ForEach-Object { $_.psobject.Properties.Value -join ' ' }) -join "`n" }
    if ($write_) { @($there.Where({ !(& $mine $_) })) + $made | Sort-Object -Stable { [int]$_.Layer }, { [int]$_.Groups } | Export-Csv -LiteralPath $csv -UseQuotes AsNeeded; Say "$($made.Count) digests written" }
    elseif ((& $text $there.Where({ & $mine $_ })) -cne (& $text $made)) { $bad++; Say "NOT THE SAME: the digests and $name_.Expected.csv" } else { Say "the same: $($made.Count) digests and $name_.Expected.csv" }
}
if ($bad) { throw "$bad checks failed." }; 'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
