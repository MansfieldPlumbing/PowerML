#requires -Version 7.7
# Known answers for the split field step: made numbers of the shipping shape, against the sum written out tick by tick in double precision.
param([Parameter(Mandatory)][string] $PscPath, [Parameter(Mandatory)][string] $PscRuntime)
$ErrorActionPreference = 'Stop'; Import-Module "$PSScriptRoot/Providence.Field.psm1", "$PSScriptRoot/Providence.Realization.psm1"
$work = [IO.Directory]::CreateTempSubdirectory('student-field-').FullName; $field = New-ProvidenceField; $null = $field.Suppliers.Add((Get-FileHash -LiteralPath $PscPath).Hash); $bad = 0
function Check([string] $Name, [bool] $Good) { "$($Good ? 'PASS' : 'FAIL') $Name"; if (!$Good) { $script:bad++ } }
try {
    $split = (Add-ProvidenceRealization $field "$PSScriptRoot/StudentFieldOperation.ps1" $PscPath $PscRuntime "$work/units" | Where-Object Name -CEQ 'StudentFieldOperation').Type
    $random = [Random]::new(5); function New-Made([int] $Count, [double] $Size, [double] $Middle = 0) { $v = [single[]]::new($Count); for ($i = 0; $i -lt $Count; $i++) { $v[$i] = $Middle + $Size * ($random.NextDouble() - 0.5) }; , $v }
    $mean = New-Made 2576 1; $scale = New-Made 2576 0.5 1; $bias = New-Made 512 2; $weights = New-Made 65536 0.4; $indices = [int[]]::new(65536); for ($i = 0; $i -lt 65536; $i++) { $indices[$i] = $random.Next(2576) }
    $coefficients = New-Made (40 * 1024) 1; $tokens = [int[]](0, 7, 9, 0); $durations = [int[]](1, 3, 2, 1); $ticks = 14; $pitch = New-Made $ticks 40 200; $noise = New-Made $ticks 4
    $rows = [int[]]::new(92); $factors = New-Made 92 1; for ($i = 0; $i -lt 92; $i++) { $rows[$i] = $i % 11 ? $random.Next(1, 40) : -1 }
    $context = [single[]]::new(4096); for ($i = 0; $i -lt 4; $i++) { for ($k = 0; $k -lt 1024; $k++) { $s = [double]$coefficients[$k]; for ($j = 23 * $i; $j -lt 23 * ($i + 1); $j++) { if ($rows[$j] -ge 0) { $s += [double]$factors[$j] * $coefficients[1024 * $rows[$j] + $k] } }; $context[1024 * $i + $k] = $s } }
    $owner = [int[]]@(foreach ($i in 0..3) { @($i) * (2 * $durations[$i]) }); $want = [double[]]::new(512 * $ticks)
    for ($t = 0; $t -lt $ticks; $t++) { $p = $owner[$t]; $x = [double[]]::new(2576); $phase = ($t - [Array]::IndexOf($owner, $p) + 0.5) / (2 * $durations[$p]); $x[$tokens[$p]] = 1; $x[256 + $tokens[$p]] = $phase - 0.5; $x[512] = $phase; $x[513] = $phase * $phase; $x[514] = $phase * $phase * $phase; $x[515] = [Math]::Log(1 + $durations[$p]); $x[516] = $pitch[$t]; $x[517] = $noise[$t]
        $at = 518; foreach ($q in -1, 1, -4, 4) { $u = [Math]::Clamp($t + $q, 0, $ticks - 1); $x[$at++] = $pitch[$u] - $pitch[$t]; $x[$at++] = $noise[$u] - $noise[$t] }; $x[526] = $t / ($ticks - 1); $x[527] = $t % 2; $l = $owner[[Math]::Max(0, $t - 4)]; $r = $owner[[Math]::Min($ticks - 1, $t + 4)]
        for ($k = 0; $k -lt 1024; $k++) { $x[528 + $k] = $context[1024 * $p + $k] }; for ($k = 0; $k -lt 512; $k++) { $x[1552 + $k] = [double]$context[1024 * $l + $k] - $context[1024 * $p + $k]; $x[2064 + $k] = [double]$context[1024 * $r + $k] - $context[1024 * $p + $k] }
        for ($c = 0; $c -lt 512; $c++) { $s = [double]$bias[$c]; for ($j = 128 * $c; $j -lt 128 * ($c + 1); $j++) { $k = $indices[$j]; $s += [double]$weights[$j] * (($x[$k] - $mean[$k]) / $scale[$k]) }; $want[$c * $ticks + $t] = $s } }
    $steady = [single[]]::new(512); $gains = $split::Scale($mean, $scale, $bias, $indices, $weights, $steady); $columns = $split::Columns($indices, $gains); $starts = [int[]]::new(1537); $places = [int[]]::new(65536); $values = [single[]]::new(65536); $null = $split::Sort($indices, $gains, $starts, $places, $values)
    $once = $split::Gather($context, 4, $starts, $places, $values); $table = $split::Gather($coefficients, 40, $starts, $places, $values); $kept = $split::Add($rows, $factors, $table)
    foreach ($form in @('the product done once for each phone', $once), @('the product kept as rows', $kept)) { $got = $split::Play($tokens, $durations, $form[1], $pitch, $noise, $steady, $columns); $most = 0.0; for ($i = 0; $i -lt $want.Length; $i++) { $most = [Math]::Max($most, [Math]::Abs($got[$i] - $want[$i])) }; Check "$($form[0]) ($('{0:e1}' -f $most))" ($most -lt 1e-3) }
    $stopped = $false; try { $null = $split::Play($tokens, [int[]](1, 3, 2, 2), $once, $pitch, $noise, $steady, $columns) } catch { $stopped = $true }; Check 'durations that do not match the clock stop' $stopped
} finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore }
exit $bad
