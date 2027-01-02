#requires -Version 7.7
<#
.SYNOPSIS
What the phone's approximate SiLU changes in Bonsai's answers: the whole model on a PC, with the exact SiLU, the phone's and a closer one.
.DESCRIPTION
Builds a copy of qwen/Layers.ps1 under build/ in which the SiLUs go through SiluStudy and a turned row can be rounded to the 8-bit codes that
the matrix unit takes. Every other step stays Layers.ps1's own. The first run's scores for the next token are the yardstick of the others.
A setting is a name, "<feed forward's SiLU><other SiLUs><codes>": 0 exact, 1 the phone's table, 2 the closer one, 3 the phone's without its end at 64; codes 0 or 8.
Weights: qwen/Convert-BonsaiGguf.ps1 -Weights <folder> -Fetch. Nothing here runs on the phone.
.EXAMPLE
./experiments/bonsai-silu/Study.ps1 -Weights ../bonsai-gguf -Text text.txt -Settings '000', '100', '200', '008', '108', '208'
#>
param(
    [Parameter(Mandatory)][string] $Weights,
    [Parameter(Mandatory)][string] $Text,
    [string[]] $Settings = @('000', '100', '200', '008', '108', '208'),
    [int] $Windows = 4, [int] $Window = 256,       # each window from an empty state; its second half is scored
    [string] $Scores,                              # where the first setting's scores go, about 1 MB a scored token; read again if there
    [int] $Threads = [Math]::Min(16, [Environment]::ProcessorCount)
)
foreach ($set in $Settings) { if ($set -notmatch '^[0123][0123][08]$') { throw "'$set' is not a setting: three digits, in quotes." } }
$asked = @{} + $PSBoundParameters; $asked.Settings = $Settings; $asked.Windows = $Windows; $asked.Window = $Window; $asked.Threads = $Threads; $asked.Weights = $Weights; $asked.Text = $Text; $asked.Scores = $Scores
$asked.Root = Split-Path (Split-Path $PSScriptRoot)
. "$($asked.Root)/qwen/Qwen.ps1"

# Layers.ps1 with the study's three hooks. Each place has to be there exactly once.
function Get-StudySource([string] $Root) {
    $source = [IO.File]::ReadAllText("$Root/qwen/Layers.ps1").Replace("`r`n", "`n")
    $put = { param($old, $new) if ($source.Split($old).Count -ne 2) { throw "Layers.ps1 has changed: '$($old.Trim())' is not there once." }; $script:source = $null; $source.Replace($old, $new) }
    $source = & $put "    [float[]] `$Small`n    [float[]] `$Logits`n" "    [float[]] `$Small`n    [float[]] `$Logits`n    [int] `$Bent`n    [int] `$BentToo`n    [int] `$Coded`n    [int[]] `$BentTable`n    [int[]] `$BentTableToo`n    [float[]] `$Turning`n"
    $source = & $put '[QwenMath]::Silu($this.WorkE, $r * $this.Inner + $first, $count)' '[SiluStudy]::Bend($this.Bent, $this.BentTable, $this.WorkE, $r * $this.Inner + $first, $count)'
    $source = & $put '[QwenMath]::Silu($this.WorkA, $across * $r + $first, $count)' '[SiluStudy]::Bend($this.BentToo, $this.BentTableToo, $this.WorkA, $across * $r + $first, $count)'
    $source = & $put '[QwenMath]::Silu($this.WorkC, $y, 128)' '[SiluStudy]::Bend($this.BentToo, $this.BentTableToo, $this.WorkC, $y, 128)'
    # The turn and the table of sums apart, with the row's codes between them.
    $source = & $put '            [QwenTernary]::Spin($x, $r * $step + $first, $m.Signs, $first, $this.Small, $work, $this.Spun, 8 * ($r * $m.Inputs + $first))' @'
            if ($this.Coded -eq 0) { [QwenTernary]::Spin($x, $r * $step + $first, $m.Signs, $first, $this.Small, $work, $this.Spun, 8 * ($r * $m.Inputs + $first)); continue }
            [Array]::Copy($x, $r * $step + $first, $this.Turning, $r * $m.Inputs + $first, 1024)
            [QwenMath]::Multiply($m.Signs, $first, $this.Turning, $r * $m.Inputs + $first, 1024)
            [QwenTernary]::Walsh($this.Turning, $r * $m.Inputs + $first, $this.Small)
        }
        if ($this.Coded -ne 0) {
            $this.Gate.SignalAndWait()
            for ([int] $r = $this.Low($me, $this.Rows); $r -lt $this.Low($me + 1, $this.Rows); $r++) { [SiluStudy]::Codes($this.Turning, $r * $m.Inputs, $m.Inputs) }
            $this.Gate.SignalAndWait()
            for ([int] $n = $this.Low($me, $parts); $n -lt $this.Low($me + 1, $parts); $n++) { [QwenTernary]::Sums($this.Turning, 1024 * $n, $work, $this.Spun, 8192 * $n) }
'@
    $source = & $put "        [Array]::Copy(`$x, `$at, `$work, 0, 1024)`n        [QwenMath]::Multiply(`$signs, `$first, `$work, 0, 1024)`n        [QwenTernary]::Walsh(`$work, 0, `$small)`n        [float[]] `$ways = [float[]]::new(32)`n" @'
        [Array]::Copy($x, $at, $work, 0, 1024)
        [QwenMath]::Multiply($signs, $first, $work, 0, 1024)
        [QwenTernary]::Walsh($work, 0, $small)
        [QwenTernary]::Sums($work, 0, $work, $table, $to)
    }
    static [void] Sums([float[]] $x, [int] $at, [float[]] $work, [float[]] $table, [int] $to) {
        if ($at -ne 0 -or -not [object]::ReferenceEquals($x, $work)) { [Array]::Copy($x, $at, $work, 0, 1024) }
        [float[]] $ways = [float[]]::new(32)

'@
    "$source`n$([IO.File]::ReadAllText("$Root/experiments/bonsai-silu/Study.Arithmetic.ps1"))"
}
function Import-Study([string] $Root) {
    . "$Root/src/hexagon/PowerML.Psc.ps1"; $psc = Get-PowerMLPsc $Root; $folder = "$Root/build/bonsai-silu"; $null = New-Item -ItemType Directory -Force $folder
    $source = Get-StudySource $Root; $name = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($source + $psc.SHA256))).Substring(0, 16); $dll = "$folder/$name.dll"
    if (!(Test-Path -LiteralPath $dll)) {
        [IO.File]::WriteAllText("$folder/$name.ps1", $source)
        $said = & (Get-Process -Id $PID).Path -NoProfile -Command { param($psc, $source, $dll) & $psc -Mode Compile -SourcePath $source -OutputPath $dll -Deterministic -ClassName QwenThread -ClassNames QwenMatrix, QwenMath, QwenTernary, QwenLayer, QwenPick, QwenModel, QwenPack, QwenThread, QwenWords, SiluStudy } -args $psc.Path, "$folder/$name.ps1", "$dll.$PID" 2>&1
        if (!(Test-Path -LiteralPath "$dll.$PID")) { throw "PSC could not compile the study: $($said | Out-String)" }
        Move-Item -LiteralPath "$dll.$PID" -Destination $dll
    }
    # The readers are Qwen.ps1's own build; it is there after any run of Qwen.ps1.
    $readers = "$Root/build/qwen/readers-$($psc.SHA256.Substring(0, 16))"; if (!(Test-Path -LiteralPath "$readers/Safetensors.dll")) { throw 'Run qwen/Qwen.ps1 once first, so that PSC''s readers are built.' }
    foreach ($one in 'HandleTable', 'ScriptType', 'Sha256', 'ByteSource', 'Tensor', 'Json', 'Safetensors') { $null = [Reflection.Assembly]::LoadFrom("$readers/$one.dll") }
    $null = [Reflection.Assembly]::LoadFrom($dll); $dll
}
$null = Import-Study $asked.Root
if ($asked.Weights -eq '-') { return }                  # only the build and the functions
$qwen = Open-Qwen $asked.Weights -Threads $asked.Threads -Room $asked.Window
$m = $qwen.Model; $m.Score = $true; $study = [type]'SiluStudy'; $math = [type]'QwenMath'; $wide = $m.Head.Outputs; $m.Turning = [float[]]::new(32 * $m.Inner)
$ids = $qwen.Words.Tokens([IO.File]::ReadAllText((Resolve-Path -LiteralPath $asked.Text).Path)); $half = $asked.Window / 2; $rows = $asked.Windows * ($half - 1)
$path = $asked.Scores ? $asked.Scores : "$($asked.Root)/build/bonsai-silu/scores.f32"; $raw = [byte[]]::new(4 * $wide); $key = [float[]]::new($wide); $first = $true
foreach ($set in $asked.Settings) {
    $clock = [Diagnostics.Stopwatch]::StartNew(); $m.Bent = [int]"$($set[0])"; $m.BentToo = [int]"$($set[1])"; $m.Coded = [int]"$($set[2])"; $m.BentTable = $study::Table($m.Bent); $m.BentTableToo = $study::Table($m.BentToo)
    $write = $first -and !(Test-Path -LiteralPath $path); if ($first -and !$write) { $first = $false; continue }
    $file = $write ? [IO.File]::Create("$path.part") : [IO.File]::OpenRead($path); $drifts = [Collections.Generic.List[double]]::new(); $same = 0; $loss = 0.0
    try {
        for ($w = 0; $w -lt $asked.Windows; $w++) {
            $m.Fresh()
            for ($i = 0; $i -lt $asked.Window; $i += 32) {
                $m.Read([int[]]$ids[($w * $asked.Window + $i)..($w * $asked.Window + $i + 31)])
                for ($r = 0; $r -lt 32; $r++) {
                    if ($i + $r -lt $half -or $i + $r -ge $asked.Window - 1) { continue }
                    $loss += $study::Surprise($m.Logits, $r * $m.Head.Wide, $wide, $ids[$w * $asked.Window + $i + $r + 1])
                    if ($write) { [Buffer]::BlockCopy($m.Logits, 4 * $r * $m.Head.Wide, $raw, 0, 4 * $wide); $file.Write($raw, 0, $raw.Length); continue }
                    $file.ReadExactly($raw, 0, $raw.Length); [Buffer]::BlockCopy($raw, 0, $key, 0, $raw.Length)
                    $d = $math::Drift($m.Logits, $r * $m.Head.Wide, $key, 0, $wide); $drifts.Add($d[0]); $same += $d[1]
                }
            }
        }
    } finally { $file.Dispose() }
    if ($write) { Move-Item -LiteralPath "$path.part" -Destination $path; $first = $false }
    $drifts.Sort()
    [pscustomobject]@{ Setting = $set; Rows = $rows; Drift = $write ? 0 : ($drifts | Measure-Object -Average).Average; Median = $write ? 0 : $drifts[[int]($drifts.Count / 2)]; Worst = $write ? 0 : $drifts[-1]; SameChoice = $write ? 1 : $same / $rows; Perplexity = [Math]::Exp($loss / $rows); Seconds = [Math]::Round($clock.Elapsed.TotalSeconds) }
}
