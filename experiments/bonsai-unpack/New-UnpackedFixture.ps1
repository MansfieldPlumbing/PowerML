#requires -Version 7.7
<#
.SYNOPSIS
Writes the unpacking probe's folders, one a case, for ../ring-stream/Invoke-RingStream.ps1 -Check; with -Test, runs each case for 48 bites in QEMU instead.
.DESCRIPTION
Made-up rows, codes and scales from a fixed seed; no model is needed. What has to come back is Unpacked.Arithmetic.ps1's, compiled by PSC: the planes and the weights of the last eight bites, and in the counted
cases the sums of all planes before. README.md says what the cases are. 1,632 bites are one layer's feed-forward half.
.EXAMPLE
./experiments/bonsai-unpack/New-UnpackedFixture.ps1 -Psc ../PSC/PSC.ps1
./experiments/bonsai-unpack/New-UnpackedFixture.ps1 -Psc ../PSC/PSC.ps1 -Test
#>
param([Parameter(Mandatory)][string]$Psc, [string]$Out, [switch]$Test, [string]$Qemu = 'qemu-hexagon', [string[]]$Only, [int]$Bites = 0, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $tool = Split-Path $psc_; $to = $Out ? $Out : "$root/build/bonsai-unpack"; $null = New-Item -ItemType Directory -Force $to; $to = (Resolve-Path -LiteralPath $to).Path
$test_ = [bool]$Test; $qemu_ = $Qemu; $threads_ = $Threads; $chosen = $Only; $many = $Bites ? $Bites : $test_ ? 48 : 1632; if ($many % 8 -or $many -lt 16) { throw 'The bites are a multiple of 8, from 16 on.' }
$dll = "$to/UnpackedPlain-$((Get-FileHash "$PSScriptRoot/Unpacked.Arithmetic.ps1").Hash.Substring(0, 12)).dll"; if (!(Test-Path -LiteralPath $dll)) { $null = & $psc_ -Mode Compile -SourcePath "$PSScriptRoot/Unpacked.Arithmetic.ps1" -OutputPath $dll -Deterministic -ClassName UnpackedPlain }
$U = [Reflection.Assembly]::LoadFrom($dll).GetType('UnpackedPlain', $true); $C = $U
# PSC's kernels and what runs them, as its own kernel test has them: everything before its first check
$lines = [IO.File]::ReadAllLines("$tool/transfer/hexagon-kernels/Test-Kernels.ps1"); $end = [array]::FindIndex($lines, [Predicate[string]] { param($x) $x.StartsWith('# Tile order') }); if ($end -lt 0) { throw 'PSC''s kernel test has changed.' }
. ([scriptblock]::Create(($lines[0..($end - 1)] -join "`n").Replace('$PSScriptRoot', "'$tool/transfer/hexagon-kernels'"))) -Psc $psc_ -Runtime $to -Qemu $qemu_
. "$root/experiments/bonsai-attention/AttentionCall.Emulator.ps1"; . "$PSScriptRoot/Unpacked.Program.ps1"
# rows: 64, 128 or 192. Copies: the bites come from memory all the time, 256 different ones, more than the phone's caches hold. Otherwise the same eight stay in fast memory
$cases = foreach ($one in @(
        @('one-hand', 64, $false, 1, $false), @('four-hands', 64, $false, 4, $false), @('four-hands-copies', 64, $false, 4, $true),
        @('unit-64', 64, $true, 0, $false), @('unit-128', 128, $true, 0, $false), @('unit-192', 192, $true, 0, $false),
        @('both-64', 64, $true, 4, $false), @('both-128', 128, $true, 4, $false), @('both-192', 192, $true, 4, $false),
        @('all-64', 64, $true, 4, $true), @('all-128', 128, $true, 4, $true), @('all-192', 192, $true, 4, $true), @('all-128-counted', 128, $true, 4, $true, 0, $true),
        @('all-128-copier', 128, $true, 4, $true, 1), @('all-128-quiet', 128, $true, 4, $true, 2), @('all-128-fours', 128, $true, 4, $true, 4), @('all-128-clocks', 128, $true, 4, $true, 8),
        @('all-128-fours-quiet', 128, $true, 4, $true, 6), @('all-128-copier-fours-quiet', 128, $true, 4, $true, 7), @('copier-counted', 128, $true, 4, $true, 7, $true), @('fours-counted', 128, $true, 4, $true, 6, $true))) { [pscustomobject]@{ Name = $one[0]; Groups = $one[1] / 64; Unit = $one[2]; Hands = $one[3]; Copies = $one[4]; Form = $one.Count -gt 5 ? $one[5] : 0; Count = $one.Count -gt 6 } }
if ($chosen) { $cases = $cases.Where({ $_.Name -in $chosen }); if (!$cases) { throw 'There is no such case.' } }
$random = [Random]::new(20270102); $acts = [byte[]]::new([UnpackedCall]::WordsAt); $random.NextBytes($acts); $different = $test_ ? 32 : 256; $bite = [UnpackedCall]::BiteBytes; $stream = [UnpackedCall]::Stream
$tables = [byte[]]::new($stream + $different * $bite); $random.NextBytes($tables); [UnpackedCall]::Small().CopyTo($tables, 0); for ($i = 0; $i -lt $different; $i++) { $U::Mend($tables, $stream + $i * $bite) }; $bad = 0
foreach ($case in $cases) {
    $mask = $case.Copies ? $different - 1 : 7; $alone = $case.Unit -and !$case.Hands; $never = [UnpackedCall]::Never; $hands = $alone ? 4 : $case.Hands
    $words = @{ Rows = $case.Groups; Unit = [int]$case.Unit; Hands = $hands; Bites = $many; Mask = $mask; Asks = ($case.Copies ? $many : 16); Unpacks = ($alone ? 8 : $many); Alone = [int]$alone; Count = [int]$case.Count; Used = ($case.Unit ? 0 : $never); Trail = [int]($case.Unit -or $case.Copies); Form = $case.Form }
    $in = [byte[]]::new([UnpackedCall]::InBytes); $acts.CopyTo($in, 0); $at = [UnpackedCall]::WordsAt; foreach ($name in [UnpackedCall]::Words) { [BitConverter]::GetBytes([int]$words[$name]).CopyTo($in, $at); $at += 4 }
    $expected = [byte[]]::new([UnpackedCall]::Fast().Kept); $f = [UnpackedCall]::Fast(); $p = [UnpackedCall]::PlaneBytes
    for ($b = $many - 8; $b -lt $many; $b++) { $from = $stream + ($b -band $mask) * $bite; $U::Weights($tables, $from, $expected, $f.Weights + ($b -band 7) * [UnpackedCall]::WeightBytes); if ($case.Unit) { $U::Planes($tables, $from, $acts, $case.Groups, $expected, ($b -band 7) * $p) } }
    if ($case.Count) {
        # each different bite's planes once, several at a time
        $all = [byte[]]::new($different * $p); $null = 0..($different - 1) | ForEach-Object -ThrottleLimit $threads_ -Parallel { ($using:U)::Planes($using:tables, $using:stream + $_ * $using:bite, $using:acts, ($using:case).Groups, $using:all, $_ * $using:p) }
        $often = [int[]]::new(4 * $different); for ($b = 0; $b -lt $many - 8; $b++) { $often[4 * ($b -band $mask) + ($b -band 3)]++ }; for ($i = 0; $i -lt $often.Length; $i++) { if ($often[$i]) { $U::Count($all, ($i -shr 2) * $p, $often[$i], $expected, $f.Counts + ($i -band 3) * $p) } }
    }
    $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expected))
    if ($test_) {
        $made = New-UnpackedSteps -Emulate; $got = Invoke-CallSteps $made $in $tables $to $qemu_ (4096 + $expected.Length) $tables.Length 600; $wrong = 0; $where = @{}
        for ($i = 0; $i -lt $expected.Length; $i++) { if ($got[4096 + $i] -ne $expected[$i]) { $wrong++; $where[$i -lt $f.Counts ? 'planes' : $i -lt $f.Weights ? 'counts' : 'weights']++ } }
        $ok = !$wrong -and [BitConverter]::ToInt32($got, 44) -eq 1; if (!$ok) { $bad++ }; "$($ok ? 'PASS' : 'FAIL') $($case.Name): $many bites, done $([BitConverter]::ToInt32($got, 44)), wrong bytes $wrong $($where.Keys.ForEach({ "$_ $($where[$_])" }) -join ' '), $($script:ranSeconds.ToString('0.0')) s in QEMU"
    } else {
        $folder = "$to/$($case.Name)"; $null = New-Item -ItemType Directory -Force $folder
        [IO.File]::WriteAllBytes("$folder/check-in.bin", $in); [IO.File]::WriteAllBytes("$folder/check-tables.bin", $tables); [IO.File]::WriteAllBytes("$folder/check-expected.bin", $expected); [IO.File]::WriteAllText("$folder/check-run.txt", "unpacked $($in.Length) $($tables.Length) $(Get-UnpackedStacks 7)")
        "$($case.Name): $many bites, expected SHA-256 $sha"
    }
}
if ($test_) { if ($bad) { throw "$bad cases failed." }; 'All cases pass. The unit, the copies and the threads are stand-ins here; nothing ran on a phone.' }
