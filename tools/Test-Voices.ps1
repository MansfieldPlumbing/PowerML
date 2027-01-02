#requires -Version 7.7
# Every voice entry in PowerML.psd1: its own levels and height reach the generator, and it is offered only once it is accepted by
# ear and has levels. -Tables is the generator's tables.bin. It says nothing about how a voice sounds.
param([Parameter(Mandatory)][string] $Tables, [string] $Assets)
$ErrorActionPreference = 'Stop'; $script:failed = 0
function Assert-Case([string] $Case, [bool] $Pass) { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Case" }
$source = (Resolve-Path "$PSScriptRoot/../PowerML.ps1").Path; . $source; $system = Open-Kokoro $source $Assets 'Preferred'
$style = Open-KokoroGeneratorStyle $system ([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Tables).Path)); $packs = $system.Manifest.VoicePacks
$same = { param($a, $b) [Linq.Enumerable]::SequenceEqual([byte[]]$a, [byte[]]$b) }
$text = 'Nobody had touched it since morning, so she stood by the window.'; $heart = Invoke-KokoroStages $system $text; $plain = Get-KokoroVoiceLevels $system $style 'Heart'
foreach ($name in $packs.Calibrated.Keys | Sort-Object) {
    $own = Get-KokoroVoiceLevels $system $style $name; $made = Invoke-KokoroStages (Select-Kokoro $system @{ Voice = $name }) $text
    $k = Get-KokoroGeneratorCoefficients $style $made.Style $own; $hearts = Get-KokoroGeneratorCoefficients $style $made.Style $plain; $has = $packs.Levels.ContainsKey($name) -or $name -cin $packs.LevelRows
    Assert-Case "$name speaks with $($has ? 'its own levels' : "Heart's levels, having none")" ((& $same $k $hearts) -eq !$has)
    $height = $packs.Calibrated[$name].Height; $off = 0.0; for ($t = 0; $t -lt $made.F0.Length; $t++) { if ($heart.F0[$t] -ge 40) { $off = [Math]::Max($off, [Math]::Abs($made.F0[$t] / $heart.F0[$t] - $height)) } }
    Assert-Case "$name speaks at $height of Heart's height" ($made.F0.Length -eq $heart.F0.Length -and $off -lt 0.0001)
    Assert-Case "$name is offered exactly when it has levels and was accepted by ear" (($name -cin $system.Choices().Name) -eq ($has -and [bool]$packs.Calibrated[$name].Heard))
}
Assert-Case 'Heart is offered first' (@($system.Choices())[0].Name -ceq 'Heart')
"$script:failed failed"; exit ($script:failed ? 1 : 0)
