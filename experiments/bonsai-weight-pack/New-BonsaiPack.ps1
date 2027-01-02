#requires -Version 7.7
<#
.SYNOPSIS
Packs Bonsai 2.5 27B's ternary weights for the phone: every tile in the order in which its layer's program reads it, each once, in arenas of whole layers. Reads every packed weight back.
.DESCRIPTION
Writes arena-0.bin and so on, and prints a line for each layer: its tiles, its bytes, and the SHA-256 of its lines and tiles. Each tile is read back from where the matrix unit and FoldPlanes will read it, and held
against the checkpoint; each set of 128 inputs of each output has to come exactly once. -DryRun does all of that and writes no file. -Table writes the lines as CSV.
-ArenaNumber makes one arena only, by its number. -Layers takes some layers only (64 is the output table), for a check; no arena is written then. -Fixture is a check-tables.bin of ../bonsai-attention/New-AttentionCallFixture.ps1 (whole layer 3), whose lines and
tiles have to be this pack's.
The small tables of a layer belong to its program, and room is left for them. Filled in so far: the output table's, and of the recurrent layers the matrices that are not ternary (rates a and b, the taps), in 16 bits.
.EXAMPLE
./experiments/bonsai-weight-pack/New-BonsaiPack.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1 -Out ../bonsai-pack
.EXAMPLE
./experiments/bonsai-weight-pack/New-BonsaiPack.ps1 -Weights ../bonsai-gguf -Psc ../PSC/PSC.ps1 -DryRun -Layers 3 -Fixture build/bonsai-attention/call-whole-0/check-tables.bin
#>
param([Parameter(Mandatory)][string]$Weights, [Parameter(Mandatory)][string]$Psc, [string]$Out, [ValidateRange(1, 65)][int]$Arenas = 3, [int]$ArenaNumber = -1, [int[]]$Layers, [string]$Fixture, [switch]$DryRun, [string]$Table, [int]$Threads = [Math]::Min(16, [Environment]::ProcessorCount))
$ErrorActionPreference = 'Stop'; $root = Split-Path (Split-Path $PSScriptRoot); $psc_ = (Resolve-Path -LiteralPath $Psc).Path; $with = (Resolve-Path -LiteralPath $Weights).Path; $threads_ = $Threads; $many = $Arenas; $only = $Layers; $which = $ArenaNumber; $table_ = $Table; $fixture_ = $Fixture ? (Resolve-Path -LiteralPath $Fixture).Path : ''
$dry = [bool]$DryRun -or $only; if (!$dry -and !$Out) { throw 'Say with -Out where the arenas go, or -DryRun.' }; $to = $Out; if (!$dry) { $null = New-Item -ItemType Directory -Force $to; $to = (Resolve-Path -LiteralPath $to).Path }
$env:POWERML_PSC = $psc_; . "$root/qwen/Qwen.ps1"; Import-Qwen; . "$root/experiments/bonsai-attention/AttentionCall.Program.ps1"; . "$root/experiments/bonsai-ends/EndCall.Program.ps1"; . "$root/experiments/bonsai-ends/Ends.Common.ps1"; . "$PSScriptRoot/BonsaiPack.ps1"
$work = "$root/build/bonsai-ends"; $null = New-Item -ItemType Directory -Force $work; $P, $A, $C, $null = Import-EndsArithmetic $psc_ $work; $K = Import-EndsClass "$PSScriptRoot/Pack.Arithmetic.ps1" 'PackPlain' $psc_ $work
$clock = [Diagnostics.Stopwatch]::StartNew(); $plan = [BonsaiPack]::All($many); $file = ([type]'Safetensors')::Open("$with/$($script:QwenModels['bonsai-2.5-27b-gguf'].Opens[0])")
foreach ($a_ in $plan) { Write-Host "arena $($a_.Number): layers $($a_.Layers[0].Number) to $($a_.Layers[-1].Number), $($a_.Bytes.ToString('N0')) bytes" }
$read = [long](($plan.Layers.Tiles | ForEach-Object { $_.Bytes() } | Measure-Object -Sum).Sum); Write-Host "a pass reads $($read.ToString('N0')) bytes of tiles, each once; $(($read - 338708480).ToString('N0')) without the output table"
function Get-PackMatrix([string]$name, [bool]$one) {
    $m = Get-EndsTable $file $name $P $threads_ -Each:(!$one); $m.Seen = [bool[]]::new($m.Outputs * $m.Across); $m
}
$rows = [Collections.Generic.List[object]]::new(); $bad = 0
try {
    foreach ($arena in $plan) {
        if ($which -ge 0 -and $arena.Number -ne $which) { continue }
        $mine = @($arena.Layers.Where({ !$only -or $_.Number -in $only })); if (!$mine) { continue }
        $stream = $dry ? $null : [IO.File]::Create("$to/arena-$($arena.Number).bin")
        try {
            if ($stream) { $stream.Write([BonsaiPack]::Head($arena, $plan.Count)) }
            foreach ($layer in $mine) {
                $head = $layer.Kind -eq 'head'; $matrices = @{}; foreach ($name in @($layer.Tiles.Matrix | Select-Object -Unique)) { $matrices[$name] = Get-PackMatrix ($head ? $name : "model.language_model.layers.$($layer.Number).$name") ([BonsaiPack]::One($name)) }
                $made = [byte[]]::new($layer.Bytes); $at = $layer.Stream; $todo = [Collections.Generic.List[object]]::new(); $n = 0; $twice = 0
                if ($head) { (New-EndsSmall $matrices.lm_head $P::Wide($file.Find('model.language_model.norm.weight').Floats(0, 5120)) ([double[]]($file.Find('signs.5120').Bytes(0, 5120).ForEach({ $_ -gt 127 ? -1 : 1 }))) $A).CopyTo($made, 0) }
                $coarse = 0
                if ($layer.Kind -eq 'recurrent') {
                    $name = "model.language_model.layers.$($layer.Number).linear_attn"; $d = [BonsaiPack]::Dense(); $both = [float[]]::new(491520); foreach ($n_ in 0, 1) { $file.Find("$name.in_proj_$('ab'[$n_]).weight").Floats(0, 245760).CopyTo($both, 245760 * $n_) }
                    $coarse = $K::Dense($both, 96, 5120, $made, $d.Rates, $d.Powers) + $K::Dense($K::Turned($file.Find("$name.conv1d.weight").Floats(0, 40960), 10240, 4), 1, 40960, $made, $d.Taps, $d.Powers + 384)
                }
                foreach ($tile in $layer.Tiles) {
                    if ($layer.Lines) { [Buffer]::BlockCopy([int[]]@($at, $tile.Bytes(), $tile.Sets, $tile.Rest[0], $tile.Rest[1], $tile.Rest[2], $tile.Rest[3], 0), 0, $made, $layer.Lines + 32 * $n++, 32) }
                    $todo.Add(@($tile.Matrix, $tile.First, $tile.From, $tile.Sets, $at)); $at += $tile.Bytes(); $m = $matrices[$tile.Matrix]; $twice += $K::Mark($m.Seen, $m.Across, $tile.First, $tile.From, $tile.Sets)
                }
                $wrong = 0..($threads_ - 1) | ForEach-Object -ThrottleLimit $threads_ -Parallel {
                    $todo = $using:todo; $made = $using:made; $all = $using:matrices; $w = [long[]]::new(3)
                    for ($i = $_; $i -lt $todo.Count; $i += $using:threads_) { $one = $todo[$i]; $m = $all[$one[0]]; ($using:C)::Tile($m.T, $m.S, $m.Least, $m.Across, $one[1], $one[2], $one[3], $made, $one[4], ($one[4] + 1024 * $one[3])); $r = ($using:K)::Wrong($m.T, $m.S, $m.Least, $m.Across, $one[1], $one[2], $one[3], $made, $one[4]); foreach ($q in 0..2) { $w[$q] += $r[$q] } }; $w -join ' '
                }
                $off = ($wrong | ForEach-Object { $_.Split(' ') } | Measure-Object -Sum).Sum; $missed = 0; foreach ($m in $matrices.Values) { $missed += [Linq.Enumerable]::Count($m.Seen, [Func[bool, bool]] { param($b) !$b }) }; $from = $layer.Lines ? $layer.Lines : $layer.Stream; $ok = !($off + $twice + $missed + $coarse); if (!$ok) { $bad++ }
                $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.MemoryStream]::new($made, $from, $made.Length - $from))); $same = ''
                if ($fixture_ -and $layer.Number -eq 3) { $f = [IO.File]::ReadAllBytes($fixture_); $is = $f.Length -ge $made.Length -and $sha -eq [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.MemoryStream]::new($f, $from, $made.Length - $from))); if (!$is) { $bad++ }; $same = $is ? ', the fixture''s bytes' : ', NOT THE FIXTURE''S BYTES' }
                $rows.Add([pscustomobject][ordered]@{ Layer = $layer.Number; Kind = $layer.Kind; Arena = $arena.Number; At = $layer.At; Bytes = $layer.Bytes; Tiles = $layer.Tiles.Length; LargestStep = ($matrices.Values.Most | Measure-Object -Maximum).Maximum; SHA256 = $sha })
                Write-Host ('{0,6:0.0} s  layer {1}, {2}: {3} tiles, {4}{5}' -f $clock.Elapsed.TotalSeconds, $layer.Number, $layer.Kind, $layer.Tiles.Length, ($ok ? 'every weight, step and seed right and there once' : "$off WRONG, $twice TWICE, $missed MISSING, $coarse TOO COARSE"), $same)
                if ($stream) { $stream.Write($made, 0, $made.Length) }
            }
        } finally { if ($stream) { $stream.Dispose() } }
        if (!$dry) { if ((Get-Item "$to/arena-$($arena.Number).bin").Length -ne $arena.Bytes) { throw 'The arena has another size than planned.' }; Write-Host "arena-$($arena.Number).bin SHA-256 $((Get-FileHash "$to/arena-$($arena.Number).bin").Hash)" }
    }
} finally { $file.Close() }
if ($table_) { $rows | Export-Csv -LiteralPath $table_ -UseQuotes AsNeeded }
if ($bad) { throw "$bad layers are not right." }; Write-Host "$($rows.Count) layers right."
