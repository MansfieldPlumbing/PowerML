#requires -Version 7.7
<#
.SYNOPSIS
What stands around Bonsai's 64 layers, by the chip's kernels in QEMU and against exact arithmetic: a token's row, the final norm, the output table, the next word. No phone.
.DESCRIPTION
The text is the first 64 tokens of ../bonsai-layer-reference/passage.txt, and what layer 63 gives for them comes from PowerML's own model on the PC (qwen/Layers.ps1). Limits, set before the first run:
tokens: every number of 64 rows is the exact one, rounded once to parts of 2^-20; every row of the table fits the packing. words: the norm's codes are within 1 of the exact ones; the logits are within
3 % relative RMS, none off by more than 10 % of its row's largest, and the likeliest word is the same wherever the exact first is more than 0.25 ahead of its second. call: the whole end as one
program (EndCall.Program.ps1) for the last four rows, with one hand that falls behind; all sums of the output table are the exact ones for the program's codes, and so are the 20 likeliest, in order. phone: the program on the phone's
input (New-EndCallFixture.ps1), for one row and for four; the bytes have to be EndCall.Expected.csv's, which -Write writes. It needs the layer reference's values.
QEMU has no matrix unit, no DMA and no fast memory: what stands in for them is the attention layer's (../bonsai-attention/README.md). QEMU says nothing about time.
.EXAMPLE
./experiments/bonsai-ends/Test-Ends.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1
#>
param([string]$Weights, [Parameter(Mandatory)][string]$Psc, [string]$Qemu = 'qemu-hexagon', [ValidateSet('tokens', 'words', 'call', 'phone', 'made')][string[]]$Case = @('tokens', 'words', 'call', 'phone'), [string]$Values, [switch]$Write, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $with = $Weights ? (Resolve-Path -LiteralPath $Weights).Path : ''; $tool = Split-Path $psc_; $qemu_ = $Qemu; $cases = $Case; $write_ = [bool]$Write; $values_ = $Values ? (Resolve-Path -LiteralPath $Values).Path : "$root/build/bonsai-layer-reference/values"; $threads_ = $Threads
$work = "$root/build/bonsai-ends"; $null = New-Item -ItemType Directory -Force $work; $clock = [Diagnostics.Stopwatch]::StartNew(); function Say([string]$text) { Write-Host ('{0,6:0.0} s  {1}' -f $clock.Elapsed.TotalSeconds, $text) }
$env:POWERML_PSC = $psc_; . "$root/qwen/Qwen.ps1"; Import-Qwen; . "$PSScriptRoot/Ends.Common.ps1"
$P, $A, $C, $E = Import-EndsArithmetic $psc_ $work
# PSC's kernels and what runs them, as its own kernel test has them: everything before its first check
$lines = [IO.File]::ReadAllLines("$tool/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$tool/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime $work -Qemu $qemu_
. "$root/experiments/bonsai-attention/AttentionCall.Program.ps1"; . "$root/experiments/bonsai-attention/AttentionCall.Emulator.ps1"; . "$PSScriptRoot/EndCall.Program.ps1"
# where Invoke-Kernel puts its data
function Get-Addresses([byte[][]]$data) { [long]$to = 0x1000000 + 128; foreach ($one in $data) { $to; $to += ($one.Length + 127) -band -128 } }
function New-Bytes([int]$length, [object[]]$words_) { $made = [byte[]]::new($length); foreach ($one in $words_) { [BitConverter]::GetBytes($one[1]).CopyTo($made, $one[0]) }; , $made }
$bad = 0; function Test-That([bool]$ok, [string]$text) { if (!$ok) { $script:bad++ }; Say "$($ok ? 'PASS' : 'FAIL') $text" }
# What one run wrote, as EndCall.Expected.csv has it, and that it wrote nothing else
function Get-Written($run, [string]$name, [int]$many) {
    $made = @(foreach ($part in @(0, 128), @(512, 128), @(640, 128), @(768, 128), @(896, 128)) { [pscustomobject][ordered]@{ Rows = $name; What = 'digest'; At = $part[0]; Bytes = [Convert]::ToHexString($run.Out, $part[0], $part[1]) } }) +
        @(for ($r = 0; $r -lt $many; $r++) { $at = [EndCall]::Lists - 4096; [pscustomobject][ordered]@{ Rows = $name; What = "list $r"; At = $at + 256 * $r; Bytes = [Convert]::ToHexString($run.Out, $at + 256 * $r, 160) }; [pscustomobject][ordered]@{ Rows = $name; What = "unit $r"; At = $at + 1024 + 8 * $r; Bytes = [Convert]::ToHexString($run.Out, $at + 1024 + 8 * $r, 8) } })
    $seen = [byte[]]$run.Out.Clone(); foreach ($one in $made) { [Array]::Clear($seen, $one.At, $one.Bytes.Length / 2) }; Test-That (![Linq.Enumerable]::Any($seen, [Func[byte, bool]] { param($b) $b -ne 0 })) 'and it writes nothing else'; $made
}
# -Write puts these rows in the place of their like; else they have to be the file's
function Compare-Written([object[]]$made, [string[]]$names) {
    $csv = "$PSScriptRoot/EndCall.Expected.csv"; $all = @(Import-Csv $csv); if ($write_) { @($all.Where({ $_.Rows -notin $names })) + $made | Export-Csv -LiteralPath $csv -UseQuotes AsNeeded; Say 'written to EndCall.Expected.csv'; return }
    $lines_ = foreach ($rows_ in $made, $all.Where({ $_.Rows -in $names })) { ($rows_ | ForEach-Object { "$($_.Rows) $($_.What) $($_.At) $($_.Bytes)" }) -join "`n" }; Test-That ($lines_[0] -ceq $lines_[1]) 'the bytes of EndCall.Expected.csv'
}
if ($cases -contains 'made') { $made_ = New-EndsMade $A $E $threads_; $run = Invoke-EndCall $made_.In $made_.Given $work $qemu_; Test-That ($run.Done -eq 1) "made-up weights, one row: $($run.Seconds.ToString('0')) s in QEMU"; Compare-Written (Get-Written $run 'made' 1) 'made' }
if (!$cases.Where({ $_ -ne 'made' })) { if ($bad) { throw "$bad checks failed." }; return }; if (!$with) { throw 'These cases need -Weights.' }
$text = Get-EndsText $with $root $work $threads_; $file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])"); $signs = [double[]]($file.Find('signs.5120').Bytes(0, 5120).ForEach({ $_ -gt 127 ? -1 : 1 }))
Say "64 tokens, and what layer 63 makes of them"
try {
    if ($cases -contains 'tokens') {
        $words = $file.Find('model.language_model.embed_tokens.weight'); $count = [int]$words.Dimensions[0]; $raw = [byte[]]::new(64 * 1120); for ($r = 0; $r -lt 64; $r++) { [Array]::Copy($words.Bytes(1120L * $text.Tokens[$r], 1120), 0, $raw, 1120 * $r, 1120) }
        $t = [sbyte[]]::new(64 * 5120); $P::Codes($raw, 40, $t, 0, 64); $s = $P::Scales($raw, 64 * 40); $least = [int[]]::new(64); $null = $P::Least($s, 40, $least); $packed = [byte[]]::new(64 * 1152); $want = [int[]]::new(64 * 5120); $flips = [byte[]]::new(640); $E::Bits($signs, $flips, 0)
        for ($r = 0; $r -lt 64; $r++) { $E::Pack($t, $s, $r, $least[$r], $packed, 1152 * $r); $E::Token($t, $s, $r, $least[$r], $signs, $want, 5120 * $r) }
        $row = Get-Code ([EndKernels]::TokenRow('k')); $turnCode = Get-Code ([HeadKernels]::RowTurn('k')); $last = Get-Code ([EndKernels]::TokenEnd('k')); $wrong = 0; $cost = 0; $got = [int[]]::new(64 * 5120)
        for ($r = 0; $r -lt 64; $r++) {
            $own = [byte[]]$packed[(1152 * $r)..(1152 * $r + 1151)]; $times_ = Invoke-Kernel $null @($own, [byte[]]::new(20480)) $null $row; $turned = Invoke-Kernel $null @(, $times_.Data[1]) @(@(0, 0), 5) $turnCode; $came = Invoke-Kernel $null @($turned.Data[0], $flips, $own, [byte[]]::new(20480)) $null $last
            [Buffer]::BlockCopy($came.Data[3], 0, $got, 20480 * $r, 20480); $cost += $times_.Packets + $turned.Packets + $came.Packets
        }
        for ($i = 0; $i -lt $got.Length; $i++) { if ($got[$i] -ne $want[$i]) { $wrong++ } }; Test-That (!$wrong) "the rows of 64 tokens: $wrong of 327,680 numbers wrong, $([int]($cost / 64)) packets a row"
        $exact = $P::Single($P::Embed($t, $s, $signs)); $apart = 0.0; for ($i = 0; $i -lt $got.Length; $i++) { $apart = [Math]::Max($apart, [Math]::Abs($exact[$i] * 1048576 - $got[$i])) }; Test-That ($apart -le 0.51) "and against the layer reference's embedding, at most $($apart.ToString('0.000')) of 2^-20 apart"
        # every row of the table: its steps and its shift
        $all = [double[]]::new(0); $most = 0L; $shifts = @{}; for ($from = 0; $from -lt $count; $from += 8192) { $n = [Math]::Min(8192, $count - $from); $s = $P::Scales($words.Bytes(1120L * $from, 1120 * $n), 40 * $n); $least = [int[]]::new($n); $most = [Math]::Max($most, $P::Least($s, 40, $least)); foreach ($one in $least) { $shifts[18 - $one]++ } }
        $keys = $shifts.Keys | Sort-Object; Test-That ($most -le 8191 -and $keys[0] -ge 1 -and $keys[-1] -le 30) "all $count rows fit: largest step $most of 8,191, shifts $($keys[0]) to $($keys[-1]) of 1 to 30"
    }
    if ($cases.Where({ $_ -ne 'tokens' })) {
        $head = Get-EndsTable $file 'lm_head' $P $threads_; Say "the output table: $($head.Outputs) tokens, one power of two for all, largest step $($head.Most) of 32,767"
        $gains = $P::Wide($file.Find('model.language_model.norm.weight').Floats(0, 5120)); $x = [double[]]$P::Wide($text.X); $z = $P::Spin($P::Norm($x, $gains, 1.0 / 5120), $signs)
        $small = New-EndsSmall $head $gains $signs $A; $xs = [byte[]]::new(64 * 20480); $null = $A::PutNumbers($x, 1048576, $xs, 0); $steps = [double[]]::new(64); $codes = $P::Coded($z, $steps)
        $times = Get-Code ([HeadKernels]::RowTimes('k')) -Groups 31; $turnCode = Get-Code ([HeadKernels]::RowTurn('k')) -Groups 31; $code = Get-Code ([HeadKernels]::RowCodes('k')) -Groups 31; $gainBytes = [byte[]]$small[2048..12287]; $top = [BitConverter]::ToSingle($small, 0)
    }
    # one row's codes by the chip's kernels, and what 1 in them is worth
    function Get-RowCodes([int]$r) {
        $record = New-Bytes 384 @(@(0, 80), @(4, [float][Math]::Pow(2, -20)), @(8, [float]1e-6), @(12, [float](1 / 5120)), @(16, [float]$top), @(20, 1)); $normed = Invoke-Kernel $null @([byte[]]$xs[(20480 * $r)..(20480 * $r + 20479)], $gainBytes, $record, [byte[]]::new(20480)) $null $times; $turned = Invoke-Kernel $null @(, $normed.Data[3]) @(@(0, 0), 5) $turnCode
        # the record of RowCodes holds addresses: what 1 in the row is worth, and where what a code is worth goes
        $data = @($turned.Data[0], [byte[]]::new(5120), (New-Bytes 256 @(, @(0, 40))), (New-Bytes 128 @(, @(0, [BitConverter]::ToSingle($normed.Data[2], 24))))); $at = Get-Addresses $data; [BitConverter]::GetBytes([int]$at[3]).CopyTo($data[2], 4); [BitConverter]::GetBytes([int]($at[3] + 4)).CopyTo($data[2], 8); $coded = Invoke-Kernel $null $data $null $code
        @{ Codes = [double[]]$A::Signed($coded.Data[1], 0, 5120); Unit = [BitConverter]::ToSingle($coded.Data[3], 4) }
    }
    if ($cases -contains 'words') {
        $made = [double[]]::new($z.Length); $units = [double[]]::new(64); $off = 0.0; $differ = 0
        for ($r = 0; $r -lt 64; $r++) { $one = Get-RowCodes $r; $units[$r] = $one.Unit; $one.Codes.CopyTo($made, 5120 * $r); for ($i = 0; $i -lt 5120; $i++) { $d = [Math]::Abs($one.Codes[$i] - $codes[5120 * $r + $i]); if ($d) { $differ++; $off = [Math]::Max($off, $d) } } }
        Test-That ($off -le 1) "codes of 64 rows: $differ of 327,680 differ from the exact ones, by $off at most"
        $exact = Invoke-EndsTable $head $z $P $threads_; $sums = Invoke-EndsTable $head $made $P $threads_; $logits = $P::Stepped($sums, $units); $far = $P::Off($exact, $logits, $head.Outputs); Test-That ($far[0] -le 0.03 -and $far[1] -le 0.10) "logits of 64 rows: $((100 * $far[0]).ToString('0.000')) % relative RMS, the worst $((100 * $far[1]).ToString('0.00')) % of its row's largest"
        $same = 0; $clear = 0; $wrong = 0; $none = [bool[]]::new($head.Outputs); $scale = 65536.0
        for ($r = 0; $r -lt 64; $r++) {
            $pair = foreach ($y in $exact, $logits) { $whole = [int[]]::new($head.Outputs); for ($i = 0; $i -lt $whole.Length; $i++) { $whole[$i] = [int]($y[$r * $head.Outputs + $i] * $scale) }; , $E::Likeliest($whole, 0, $whole.Length, $none, 0, 2) }
            $is = $pair[0][0] -eq $pair[1][0]; if ($is) { $same++ }; if (($pair[0][2] - $pair[0][3]) / $scale -gt 0.25) { $clear++; if (!$is) { $wrong++ } }
        }
        Test-That (!$wrong) "the likeliest word: the same in $same of 64 rows, and in $($clear - $wrong) of the $clear where the exact first is more than 0.25 ahead"
        Say "the largest sum takes $([Math]::Ceiling(1 + [Math]::Log2(($sums | Measure-Object -Maximum -Minimum | ForEach-Object { [Math]::Max($_.Maximum, -$_.Minimum) }) * [Math]::Pow(2, 25 - $head.Unit)))) bits of the 30 that may be used"
    }
    if ($cases.Where({ $_ -in 'call', 'phone' })) { $given = New-EndsGiven $head $small $C $threads_ }
    if ($cases -contains 'call') {
        $rows = 60..63; $penalty = [float]1.5; $in = New-EndsInput $xs $rows $text.Tokens $penalty $E; Say "what the call is given: $($given.Length) bytes that stay mapped, read once; input $($in.Length)"
        $run = Invoke-EndCall $in $given $work $qemu_ -Slow; Test-That ($run.Done -eq 1) "the end in one call, four rows: $($run.Seconds.ToString('0')) s in QEMU"
        # the same kernels one by one give the codes that the program must have had, and those give the sums
        $four = [double[]]::new(64 * 5120); for ($r = 0; $r -lt 4; $r++) { (Get-RowCodes $rows[$r]).Codes.CopyTo($four, 5120 * $r) }; $sums = Invoke-EndsTable $head $four $P $threads_; $n = [int[]]::new(4 * $head.Outputs); for ($i = 0; $i -lt $n.Length; $i++) { $n[$i] = [int][Math]::ScaleB($sums[$i], 25 - $head.Unit) }
        $same = 0; for ($w = 0; $w -lt 4; $w++) { if ([Convert]::ToHexString($E::Digest($n, $head.Outputs, 62080 * $w, 62080)) -eq [Convert]::ToHexString($run.Digests, 512 + 128 * $w, 16)) { $same++ } }; Test-That ($same -eq 4) "its 993,280 sums: the digests of $same of 4 quarters are the exact sums'"
        $said = [bool[]]::new($head.Outputs); foreach ($one in $text.Tokens) { $said[$one] = $true }; $spell = $text.Words
        for ($r = 0; $r -lt 4; $r++) {
            $unit = [BitConverter]::ToSingle($run.Lists, 1024 + 8 * $r); $less = [BitConverter]::ToInt32($run.Lists, 1028 + 8 * $r); $want = $E::Likeliest($n, $r * $head.Outputs, $head.Outputs, $said, $less, 20); $wrong = 0
            for ($q = 0; $q -lt 20; $q++) { $key = [BitConverter]::ToInt64($run.Lists, 256 * $r + 8 * $q); if ([EndKernels]::KeyPlace($key) -ne $want[$q] -or [EndKernels]::KeySum($key) -ne $want[20 + $q]) { $wrong++ } }
            $off = [Math]::Abs($less * $unit / $penalty - 1); Test-That (!$wrong -and $off -le 1e-5) "row $($rows[$r]): $wrong of the 20 likeliest wrong; the penalty is $(($less * $unit).ToString('0.00000')). First '$($spell.Text([int[]]@($want[0])))', then '$($spell.Text([int[]]@($want[1])))'"
        }
    }
    if ($cases -contains 'phone') {
        # the phone's two fixtures: one row, as a prompt's last block has it, and four
        $made = foreach ($many in 1, 4) { $run = Invoke-EndCall (Get-EndsPhoneInput $values_ $many $A $P $E) $given $work $qemu_; Test-That ($run.Done -eq 1) "the phone's fixture, $many wanted: $($run.Seconds.ToString('0')) s in QEMU"; Get-Written $run "$many" $many }
        Compare-Written $made ('1', '4')
    }
} finally { $file.Close() }
if ($bad) { throw "$bad checks failed." }; Write-Host 'All checks passed. The multiply, the copies and the threads are stand-ins here; nothing ran on a phone.'
