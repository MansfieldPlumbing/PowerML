# A recurrent layer's attention half in one call: the tables' line with its recurrence (Tables.Program.ps1 -Recurrence), then out_proj (Out.Program.ps1) on what the recurrence left, added to x. One after the other, so that
# nothing of either changes; running out_proj's first half beside the recurrence is not done. Dot-source it after Tables.Program.ps1 and Out.Program.ps1.
# Buffers: 1: as the tables' with -Recurrence. 2, from 4,096: New-TablesRecord's, then, from Get-HalfGiven, New-OutRecord's. 4: the tables' output (its record, the digests, what goes on to out_proj, the 48 tables), then from
# Get-HalfSecond out_proj's output: its record, digests, and from 8,192 x1. Record word 44 is the second's where the first ended well, and word 8 the call's last tick.
function Get-HalfGiven { ([TablesCall]::Given() + 4095) -band -4096 }
function Get-HalfSecond([int]$Groups, [switch]$Emulate) { ((Get-TablesOutput) + 1572864 * $Groups + 1572864 + ($Emulate ? 65536 : 0) + 4095) -band -4096 }

# every label of a program under another name, so that two programs can stand in one library
function Rename-HalfLabels([object]$made, [string]$by) {
    $names = [Collections.Generic.HashSet[string]]::new(); $lists = @(, $made.Job) + @($made.Parts | ForEach-Object { , $_.Steps })
    foreach ($list in $lists) { foreach ($step in $list) { if ([string]$step.Op -ceq 'label') { $null = $names.Add([string]$step.Name) } } }
    $new = { param($list) [hashtable[]]$out = foreach ($step in $list) { $one = [hashtable]$step.Clone(); foreach ($key in 'Name', 'Label') { if ($one.ContainsKey($key) -and $names.Contains([string]$one[$key])) { $one[$key] = "$by$($one[$key])" } }; $one }; , $out }
    [pscustomobject]@{ Job = (& $new $made.Job); Parts = @($made.Parts | ForEach-Object { @{ Name = "$by$($_.Name)"; Mode = $_.Mode; Steps = (& $new $_.Steps) } }); Wired = @($made.Wired | ForEach-Object { @{ At = $_.At; To = ($names.Contains([string]$_.To) ? "$by$($_.To)" : $_.To) } }); Multiplies = $made.Multiplies; OutputBytes = $made.OutputBytes; VtcmUsed = $made.VtcmUsed }
}

# A conditional branch reaches 64 KB, and a program's routines and its job jump to each other, which in one library is too far for some. Each such jump goes by a call, which reaches 8 MB, from a place at the end of its own routine. Nothing
# that is jumped to this way returns (the engine of the stand-ins, and a thread's way out), so what a call leaves in r31 doesn't matter.
function Add-HalfBridges([hashtable[]]$list, [string]$name) {
    $here = [Collections.Generic.HashSet[string]]::new(); foreach ($step in $list) { if ([string]$step.Op -ceq 'label') { $null = $here.Add([string]$step.Name) } }
    $far = [ordered]@{}; [hashtable[]]$out = foreach ($step in $list) { if ([string]$step.Op -ceq 'jump-p' -and !$here.Contains([string]$step.Label)) { $far[[string]$step.Label] = "${name}_to_$($step.Label)"; $one = [hashtable]$step.Clone(); $one.Label = $far[[string]$step.Label]; $one } else { $step } }
    foreach ($to in $far.Keys) { $out += @{ Op = 'label'; Name = $far[$to] }; $out += @{ Op = 'call-direct'; Label = $to } }
    , $out
}
function New-HalfSteps([switch]$Emulate, [ValidateRange(1, 2)][int]$Groups = 1, [switch]$Touch, [long]$VtcmBytes = 8388608, [hashtable]$Form = @{}) {
    $second = Get-HalfSecond $Groups -Emulate:$Emulate
    $first_ = New-TablesSteps -Emulate:$Emulate -Recurrence -Touch:$Touch -Groups $Groups -VtcmBytes $VtcmBytes @Form
    if ($first_.OutputBytes -gt $second) { throw "The first program writes $($first_.OutputBytes) bytes, and the second begins at $second." }
    $a = Rename-HalfLabels $first_ 't_'; $b = Rename-HalfLabels (New-OutSteps -Emulate:$Emulate -Groups $Groups -Places 4 -Behind ((Get-TablesOutput) - $second) -VtcmBytes $VtcmBytes) 'o_'
    foreach ($one in $a, $b) { $one.Job = Add-HalfBridges $one.Job "$($one.Job[0].Name)"; foreach ($part in $one.Parts) { $part.Steps = Add-HalfBridges $part.Steps $part.Name } }
    $k = [StepList]::new('call'); $k.Steps.Add(@{ Op = 'label'; Name = 'connected_job' }); $k.Enter()
    $k.Steps.Add(@{ Op = 'call-direct'; Label = 't_connected_job' }); if ($a.Job[0].Name -cne 't_connected_job') { throw "The first program begins with $($a.Job[0].Name)." }
    $k.Load('load', 1, 23, 44); $k.Imm(14, 1); $k.R3('eq', 0, 1, 14); $k.Steps.Add(@{ Op = 'jump-p'; u = 0; Label = 'call_second' }); $k.Leave()
    $k.Label('second'); $k.Imm(15, (Get-HalfGiven)); $k.R3('add', 21, 21, 15); $k.Imm(15, $second); $k.R3('add', 23, 23, 15); $k.Steps.Add(@{ Op = 'call-direct'; Label = 'o_connected_job' })
    $k.Load('load', 2, 23, 44); $k.Imm(15, (-$second)); $k.R3('add', 23, 23, 15); $k.Store('store', 2, 23, 44); $k.Steps.Add(@{ Op = 'hwticks'; d = 0 }); $k.Store('store-d', 0, 23, 8); $k.Leave()
    $head = $k.Steps.ToArray()
    $wired = @($a.Wired | ForEach-Object { @{ At = $_.At + $head.Length; To = $_.To } }) + @($b.Wired | ForEach-Object { @{ At = $_.At + $head.Length + $a.Job.Length; To = $_.To } })
    [pscustomobject]@{ Job = [hashtable[]]($head + $a.Job + $b.Job); Parts = @($a.Parts) + @($b.Parts); Wired = $wired; Multiplies = $a.Multiplies + $b.Multiplies; OutputBytes = $second + $b.OutputBytes; VtcmUsed = [Math]::Max($a.VtcmUsed, $b.VtcmUsed) }
}
