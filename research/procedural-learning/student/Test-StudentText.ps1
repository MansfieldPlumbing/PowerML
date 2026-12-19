#requires -Version 7.7
# Known answers for the text procedure, on an encoder of the original's shape filled with made numbers.
param([Parameter(Mandatory)][string] $PscPath, [Parameter(Mandatory)][string] $PscRuntime)
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/Providence.Field.psm1", "$PSScriptRoot/Providence.Realization.psm1", "$PSScriptRoot/StudentText.psm1"
$work = [IO.Directory]::CreateTempSubdirectory('student-text-').FullName
$field = New-ProvidenceField; $null = $field.Suppliers.Add((Get-FileHash -LiteralPath $PscPath).Hash)
$operation, $directions, $bent = foreach ($name in 'StudentTextOperation', 'StudentDirectionOperation', 'StudentBentOperation') { (Add-ProvidenceRealization $field "$PSScriptRoot/$name.ps1" $PscPath $PscRuntime "$work/units" | Where-Object Name -CEQ $name).Type }
$script:fails = 0
function Check([string] $Name, [bool] $Pass) { if (!$Pass) { $script:fails++ }; "$($Pass ? 'PASS' : 'FAIL') $Name" }
$random = [Random]::new(11)
function New-Made([int] $Count, [double] $Size) { $v = [single[]]::new($Count); for ($i = 0; $i -lt $Count; $i++) { $v[$i] = $Size * ($random.NextDouble() + $random.NextDouble() + $random.NextDouble() - 1.5) }; , $v }
function Get-Gap([single[]] $Left, [single[]] $Right) { $most = 0.0; for ($i = 0; $i -lt $Left.Length; $i++) { $most = [Math]::Max($most, [Math]::Abs([double]$Left[$i] - $Right[$i])) }; $most }
try {
    $weights = New-Made (7 * 61) 1; $source = New-Made 61 1; $target = [single[]]::new(7); $operation::Project($weights, 0, 7, 61, $source, 0, $target, 0)
    $plain = [single[]]::new(7); for ($r = 0; $r -lt 7; $r++) { $s = 0.0; for ($c = 0; $c -lt 61; $c++) { $s += $weights[61 * $r + $c] * $source[$c] }; $plain[$r] = $s }
    Check 'a product with a remainder after the vector lanes' ((Get-Gap $target $plain) -lt 1e-5)

    # Directions: a known matrix whose values fall from 4 to 0.0001. Values under a half must survive.
    $n = 40; $rows = New-Made (200 * $n) 1; for ($i = 0; $i -lt $rows.Length; $i++) { $rows[$i] *= [Math]::Pow(0.9, $i % $n) }
    $sums = [double[]]::new($n); $square = [double[]]::new($n * $n); $directions::Gather($rows, 0, 200, $n, $sums, $square); $directions::Close($square, $n, $sums, 200); $values = [double[]]::new($n); $found = $directions::Directions($square, $n, $values)
    $worst = 0.0; for ($i = 0; $i -lt $n; $i++) { for ($j = 0; $j -lt $n; $j++) { $s = 0.0; $one = 0.0; for ($k = 0; $k -lt $n; $k++) { $s += $values[$k] * $found[$k * $n + $i] * $found[$k * $n + $j]; $one += $found[$i * $n + $k] * $found[$j * $n + $k] }; $worst = [Math]::Max($worst, [Math]::Max([Math]::Abs($s - $square[$i * $n + $j]), [Math]::Abs($one - ($i -eq $j)))) } }
    Check 'directions are independent and rebuild the matrix' ($worst -lt 1e-12 -and $values[0] -ge $values[1])
    $right = [double[]]::new($n); for ($i = 0; $i -lt $n; $i++) { for ($j = 0; $j -lt $n; $j++) { $right[$i] += $square[$i * $n + $j] * ($j - 3) } }; $directions::Solve([double[]]$square.Clone(), $n, $right, 1); $worst = 0.0; for ($i = 0; $i -lt $n; $i++) { $worst = [Math]::Max($worst, [Math]::Abs($right[$i] - ($i - 3))) }
    Check 'a solved system gives back its answer' ($worst -lt 1e-6)

    $engine = [pscustomobject]@{ Embedding = New-Made (178 * 512) 1; ConvWeights = New-Made (3 * 1310720) 0.02; ConvBias = New-Made 1536 0.1; Gamma = New-Made 1536 0.5; Beta = New-Made 1536 0.2
        InputWeights = New-Made (2048 * 512) 0.1; HiddenWeights = New-Made (2048 * 256) 0.1; InputBias = New-Made 2048 0.2; HiddenBias = New-Made 2048 0.2 }
    $original = Open-StudentTextOriginal $engine 'made' ([int[]](0, 4, 9, 43)) $operation; $tokens = [int[]](0, 4, 9, 9, 43, 4, 0)
    # The table against the window it replaces.
    $padded = [single[]]::new(512 * 11); for ($i = 0; $i -lt 7; $i++) { [Array]::Copy($engine.Embedding, 512 * $tokens[$i], $padded, 512 * ($i + 2), 512) }
    $first = [single[]]::new(1310720); for ($r = 0; $r -lt 512; $r++) { for ($c = 0; $c -lt 512; $c++) { for ($tap = 0; $tap -lt 5; $tap++) { $first[2560 * $r + 512 * $tap + $c] = $engine.ConvWeights[($r * 512 + $c) * 5 + $tap] } } }
    $seen = $operation::Window($padded, 7, $first, 0, $engine.ConvBias, 0); $looked = $operation::Look([int[]](0, 1, 2, 2, 3, 1, 0), $original.Table, 4)
    $gap = 0.0; for ($i = 1024; $i -lt 512 * 9; $i++) { $gap = [Math]::Max($gap, [Math]::Abs($seen[$i] - $looked[$i])) }; Check 'the table gives the first window' ($gap -lt 1e-5)

    $whole = Get-StudentText $original $tokens $operation; $strings = [int[][]]@(foreach ($i in 1..12) { , [int[]](@(0) + @(foreach ($k in 1..40) { (4, 9, 43)[$random.Next(3)] }) + @(0)) })
    $measured = Measure-StudentText $original $strings $operation $directions
    $full = New-StudentTextModel $original $measured @(512, 512, 1024, 1024) $operation $directions; $gap = Get-Gap $whole (Get-StudentText $full $tokens $operation)
    Check "every direction kept gives the original ($('{0:e1}' -f $gap))" ($gap -lt 0.01)
    $small = New-StudentTextModel $original $measured @(64, 64, 96, 96) $operation $directions; $some = New-StudentTextModel $original $measured @(8, 8, 8, 8) $operation $directions; $text = Get-StudentText $small $tokens $operation
    Check 'fewer directions are further away' ((Get-Gap $whole $text) -lt (Get-Gap $whole (Get-StudentText $some $tokens $operation)))
    foreach ($case in @('the whole second window', $original, 1e-4), @('a reduced second window', $small, 1e-4)) { $split = Split-StudentTextWindow $case[1] $operation; $gap = Get-Gap (Get-StudentText $case[1] $tokens $operation) (Get-StudentText $case[1] $tokens $operation -Split $split -Bent $bent); Check "two shares give $($case[0]) ($('{0:e1}' -f $gap))" ($gap -lt $case[2]) }
    Write-StudentTextModel "$work/made.bin" $small; $back = Read-StudentTextModel "$work/made.bin" $operation
    Check 'half precision on disk, and the same size' ((Get-Gap $text (Get-StudentText $back $tokens $operation)) -lt 0.005 -and $back.Count() -eq $small.Count())
    $stopped = $false; try { $null = Get-StudentText $small ([int[]](0, 5, 0)) $operation } catch { $stopped = "$_" -like 'INSUFFICIENT_EVIDENCE*' }; Check 'a symbol that was never observed stops' $stopped
} finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore }
"$($script:fails) failed"
if ($script:fails) { exit 1 }
