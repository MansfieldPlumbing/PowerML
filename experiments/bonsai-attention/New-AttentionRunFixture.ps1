#requires -Version 7.7
<#
.SYNOPSIS
What the runner is given: several of Bonsai 2.5 27B's full attention layers in one call, one behind the other (library attnrun).
.DESCRIPTION
New-AttentionCallFixture.ps1's folder for the first of -Layers, with the others' weights and caches laid in front, and the runner's words behind x:
the count of layers at byte 32, then from byte 36, for each layer after the first, its number and its cache's page (AttentionCall.Program.ps1).
check-expected.bin holds the digests that the call leaves, those of its last layer, from AttentionRun.Expected.csv (Test-AttentionCall.ps1 -Case run -Write). -Timed asks for
no digests, so that the call's ticks are the layers' own: it is then held against zeros, which says nothing about the answer.
.EXAMPLE
./experiments/bonsai-attention/New-AttentionRunFixture.ps1 -Weights ../bonsai-gguf -Values build/bonsai-layer-reference/values -Psc ../PSC/PSC.ps1
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Values, [Parameter(Mandatory)][string]$Psc, [ValidateScript({ $_ -in 0..63 -and $_ % 4 -eq 3 })][int[]]$Layers = @(3, 7), [ValidateRange(0, 1)][int]$Block = 1, [switch]$Timed, [string]$Out)
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot)
if ($Layers.Count -lt 2 -or $Layers.Count -gt 8) { throw 'The runner takes two to eight layers.' }
if (!$Out) { $Out = "$root/build/bonsai-attention/run-$($Layers -join '-')-$Block$($Timed ? '-timed' : '')" }
$said = & "$PSScriptRoot/New-AttentionCallFixture.ps1" -Weights $Weights -Values $Values -Psc $Psc -Layer $Layers[0] -Beside $Layers[1..($Layers.Count - 1)] -Block $Block -Timed:$Timed -Out $Out
$in = [IO.File]::ReadAllBytes("$Out/check-in.bin"); $x = 1310720; $room = 2097152   # x's bytes, and a layer's cache of four chunks a head
# New-AttentionCallFixture.ps1's order: the other layers' records, the first layer's, then their caches in the same order, this one's last
$given = (Get-Item "$Out/check-tables.bin").Length; $pages = [int[]]::new($Layers.Count); $pages[0] = [BitConverter]::ToInt32($in, $x + 12); for ($i = 1; $i -lt $Layers.Count; $i++) { $pages[$i] = ($given - ($Layers.Count - $i + 1) * $room) / 4096 }
if ($pages[0] * 4096 -ne $given - $room) { throw 'The fixture''s caches are not where they are expected.' }
[BitConverter]::GetBytes($Layers.Count).CopyTo($in, $x + 32); for ($i = 1; $i -lt $Layers.Count; $i++) { [BitConverter]::GetBytes($Layers[$i]).CopyTo($in, $x + 28 + 8 * $i); [BitConverter]::GetBytes($pages[$i]).CopyTo($in, $x + 32 + 8 * $i) }
[IO.File]::WriteAllBytes("$Out/check-in.bin", $in)
$run = [IO.File]::ReadAllText("$Out/check-run.txt"); [IO.File]::WriteAllText("$Out/check-run.txt", ($run -replace '^attncall ', 'attnrun '))
$expected = [byte[]]::new(40960); if (!$Timed) {
    $lines = @(Import-Csv "$PSScriptRoot/AttentionRun.Expected.csv" | Where-Object { $_.Layers -eq ($Layers -join ' ') -and $_.Block -eq $Block })
    if (!$lines) { throw 'AttentionRun.Expected.csv has no digests for these layers and this block.' }
    foreach ($line in $lines) { $d = [Convert]::FromHexString($line.Digest); foreach ($n in 0..7) { $d.CopyTo($expected, 512 * [int]$line.Step + 128 * [int]$line.Hand + 16 * $n) } }
}
[IO.File]::WriteAllBytes("$Out/check-expected.bin", $expected)
($said -replace '^.*?: ', "${Out}: ")
