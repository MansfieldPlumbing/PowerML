#requires -Version 7.7
<#
.SYNOPSIS
How large the keys and values that Bonsai's 16 full attention layers keep get on text, and the rows that go down the model, by PowerML's own 32-bit model on the PC. No phone.
.DESCRIPTION
The phone keeps a value in 16 bits, and how many of them stand behind the point is a number of each layer (AttentionCall.Layer.ps1, $AttentionValueBits). This is where those numbers come from: each file in
-Text is read from its start, -Tokens of it, as a text of its own, and for each layer comes out the largest value, the largest apart from each text's first token, the largest key, and the root mean square of the values.
Rows are kept in 32 bits as whole numbers of 2^-20, so nothing in them may reach 2,048: the largest number in them after each of the 64 layers comes out too.
-Chat reads each text as a question, with the model's own words around it.
.EXAMPLE
./experiments/bonsai-attention/Measure-KeptNumbers.ps1 -Weights ../bonsai-gguf -Text README.md, PowerML.ps1, docs/bonsai-on-hexagon-design.md -Tokens 512
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string[]]$Text, [ValidateRange(32, 8192)][int]$Tokens = 512, [switch]$Chat, [string]$Save, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $folder = (Resolve-Path -LiteralPath $Weights).Path; $files = @($Text | ForEach-Object { (Resolve-Path -LiteralPath $_).Path }); $many = $Tokens; $save_ = $Save; $threads_ = $Threads; $chat_ = [bool]$Chat
$root = Split-Path (Split-Path $PSScriptRoot); . "$root/qwen/Qwen.ps1"; $clock = [Diagnostics.Stopwatch]::StartNew(); $q = Open-Qwen $folder -Threads $threads_ -Room $many; $m = $q.Model; Write-Host "$($clock.Elapsed.TotalSeconds.ToString('0')) s  open"
$plain = @(Get-ChildItem "$root/build/bonsai-layer-reference/*.dll" | Sort-Object LastWriteTime)[-1]; if (!$plain) { throw 'Run New-LayerReference.ps1 first.' }; $P = [Reflection.Assembly]::LoadFrom($plain.FullName).GetType('BonsaiPlain', $true); $rows = [Collections.Generic.List[object]]::new()
foreach ($path in $files) {
    $words = [IO.File]::ReadAllText($path).Replace("`r`n", "`n"); if ($chat_) { $words = "<|im_start|>user`n$words" }; $ids = [int[]]@($q.Words.Tokens($words.Substring(0, [Math]::Min($words.Length, 8 * $many))) | Select-Object -First $many); $m.Fresh(); $n = $ids.Length
    # a layer at a time over the whole text, to see the rows between the layers
    $wide = $m.Width; $x = [float[]]::new($wide * $n); for ($i = 0; $i -lt $n; $i++) { $m.Words.Row($ids[$i], $x, $wide * $i) }
    foreach ($layer in 0..63) {
        $m.Since = $layer; $m.Until = $layer + 1; $m.Past = 0; for ($i = 0; $i -lt $n; $i += 32) { $now = [Math]::Min(32, $n - $i); [Array]::Copy($x, $wide * $i, $m.Flow, 0, $wide * $now); $m.Tile($now); [Array]::Copy($m.Flow, 0, $x, $wide * $i, $wide * $now) }
        $r = $P::Range($P::Wide($x)); $row = [pscustomobject][ordered]@{ Text = Split-Path $path -Leaf; Tokens = $n; Layer = $layer; LargestInRows = [Math]::Round([Math]::Max(-$r[0], $r[1]), 1); LargestValue = ''; AfterTheFirstToken = ''; LargestKey = ''; ValuesRms = '' }; $rows.Add($row); if ($layer % 4 -ne 3) { continue }
        $l = $m.Layers[$layer]; $most = 0.0; $later = 0.0; $key = 0.0; $sum = 0.0
        foreach ($h in 0..3) {
            $part = { param($from, [int]$first, [int]$count) $one = [float[]]::new(256 * $count); [Array]::Copy($from, 256 * ($many * $h + $first), $one, 0, $one.Length); $r = $P::Range($P::Wide($one)); [Math]::Max(-$r[0], $r[1]); $r[2] }
            $top, $rms = & $part $l.KeptValues 0 $n; $most = [Math]::Max($most, $top); $sum += $rms * $rms / 4; $later = [Math]::Max($later, (& $part $l.KeptValues 1 ($n - 1))[0]); $key = [Math]::Max($key, (& $part $l.KeptKeys 0 $n)[0])
        }
        $row.LargestValue = [Math]::Round($most, 2); $row.AfterTheFirstToken = [Math]::Round($later, 2); $row.LargestKey = [Math]::Round($key, 2); $row.ValuesRms = [Math]::Round([Math]::Sqrt($sum), 3)
    }
    Write-Host "$($clock.Elapsed.TotalSeconds.ToString('0')) s  $(Split-Path $path -Leaf), $n tokens"
}
if ($save_) { $rows | Export-Csv -LiteralPath $save_ -UseQuotes AsNeeded }
Write-Host "the largest number in a row after any layer: $(($rows.LargestInRows | Measure-Object -Maximum).Maximum), after layer $(($rows | Sort-Object LargestInRows)[-1].Layer)"
$rows.Where({ $_.LargestValue -ne '' }) | Group-Object Layer | ForEach-Object { $g = $_.Group; [pscustomobject]@{ Layer = $g[0].Layer; LargestInRows = ($g.LargestInRows | Measure-Object -Maximum).Maximum; LargestValue = ($g.LargestValue | Measure-Object -Maximum).Maximum; AfterTheFirstToken = ($g.AfterTheFirstToken | Measure-Object -Maximum).Maximum; LargestKey = ($g.LargestKey | Measure-Object -Maximum).Maximum; LeastRms = ($g.ValuesRms | Measure-Object -Minimum).Minimum } } | Format-Table | Out-String | Write-Host
