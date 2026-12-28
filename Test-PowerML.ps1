#requires -Version 7.7
<#
.SYNOPSIS
Every check Kokoro has, and what they do not settle. Run it as ./PowerML.ps1 -Mode Qualify
.DESCRIPTION
Resources against their digests, the entry point against the launcher it replaces, each stage changed alone, refusals, a replay,
and the older checks PowerML.psd1 names. -Package names the folder of a packed Kokoro to check instead. Ends with what is still open. A check
whose optional files are not here says NOT RUN and is counted apart. Exit code 1 when anything failed.
#>
param($System, [string] $Package, [switch] $Quick)
$ErrorActionPreference = 'Stop'; if ($Package) { $System = & (Join-Path $Package 'PowerML.ps1') -Mode Api }; $script:failed = 0; $script:skipped = 0; $pwsh = [Environment]::ProcessPath; $manifest = $System.Manifest
function Assert-Case([string] $Name, [bool] $Pass, [string] $Seen = '') { if (!$Pass) { $script:failed++ }; "$($Pass ? 'PASS' : 'FAIL') $Name$($Seen ? ": $Seen" : '')" }
function Skip-Case([string] $Name, [string] $Why) { $script:skipped++; "NOT RUN ${Name}: $Why" }
function Get-Refusal([scriptblock] $Act) { try { $null = & $Act; 'nothing refused' } catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; $e.Message } }

# What a pack carries has to be here. The rest, such as the original model and the other decoders, is optional in the repository.
$gone = @(); $bad = @(foreach ($name in $manifest.Resources.Keys) { $state = $System.Check($name); if ($state -ceq 'Altered' -or ($state -ceq 'Missing' -and $manifest.Resources[$name].Pack)) { "$name $state" } elseif ($state -ceq 'Missing') { $gone += $name } })
Assert-Case "$($manifest.Resources.Count) resources: each one that is here matches its digest" (!$bad.Count) ($bad -join ', ')
if ($gone.Count -and !$System.Packed) { Skip-Case "$($gone.Count) optional resources" "not here: $(($gone | Sort-Object) -join ', ')" }
$bad = @(foreach ($c in $manifest.Compositions.Keys) { foreach ($s in $manifest.Compositions[$c].Keys) { $n = $manifest.Compositions[$c][$s]; if (!($s -ceq 'Voice' ? $manifest.Voices.ContainsKey($n) : $manifest.Stages[$s].ContainsKey($n))) { "$c $s $n" } } }) + @(foreach ($s in $manifest.Stages.Keys) { foreach ($n in $manifest.Stages[$s].Keys) { $a = $manifest.Stages[$s][$n]; if ($a.Status -cnotin 'Production', 'Candidate', 'Reference') { "$s $n status" }; foreach ($r in $a.Needs) { if (!$manifest.Resources.ContainsKey($r)) { "$s $n needs $r" } } } })
Assert-Case 'every composition and resource named in the manifest exists in it' (!$bad.Count) ($bad -join ', ')

foreach ($r in $manifest.References) { $made = $System.With($r.Composition).Voices[$r.Voice].Speak($r.Text); Assert-Case "$($r.Composition) sounds exactly as the old launcher" ($made.Provenance.Audio -ceq $r.Audio) $r.Text }
$again = $System.Replay($made.Provenance); Assert-Case 'a replay from provenance is the same sound' ($again.SameField -and $again.SameAudio -and $again.SameSource)

# One stage changed alone leaves what comes before it as it was.
$base = $System.With('Baseline'); $text = 'Yes, I think so.'
$here = @($System.Parts()).Where({ $_.Resources -ceq 'here' })
foreach ($name in $here.Where({ $_.Stage -ceq 'Field' }).Name) { if ($name -ceq 'Split') { continue }; $c = $base.Compare('Field', 'Split', $name, $text); Assert-Case "Field $name leaves phones, timing and pitch alone" ($c.SamePhones -and $c.SameTiming -and $c.SamePitch) ('{0:p3} off Split' -f $c.FieldOff) }
foreach ($p in $System.Parts()) { if ($p.Stage -ceq 'Field' -and $p.Name -cnotin $here.Where({ $_.Stage -ceq 'Field' }).Name) { Skip-Case "Field $($p.Name) leaves phones, timing and pitch alone" $p.Resources } }
$c = $base.Compare('Field', 'Split', 'Shipping', $text); Assert-Case 'Field Split is the Shipping sum' ($c.FieldOff -lt 0.0001)
$c = $base.Compare('Pitch', 'Steady', 'Shipping', $text); Assert-Case 'Pitch leaves phones and timing alone' ($c.SamePhones -and $c.SameTiming -and !$c.SamePitch) ('{0:n0} cents' -f $c.PitchCents)
$c = $base.Compare('Timing', 'Context', 'Shipping', $text); Assert-Case 'Timing leaves phones alone' ($c.SamePhones -and !$c.SameTiming)
if ($here.Name -ccontains 'am_michael') { $c = $base.Compare('Voice', 'Heart', 'am_michael', $text); Assert-Case 'Voice leaves the field alone' $c.SameField } else { Assert-Case 'a voice pack that is not here is refused' ((Get-Refusal { $System.Voices['am_michael'].Speak($text) }) -clike 'FAIL_VOICE_PACK*') }
$c = $base.Compare('Gestures', 'None', 'Laughs', $text); Assert-Case 'Gestures leave a sentence without one alone' $c.SameField

# The original model against its own PyTorch output, each stage given what PyTorch gave it.
if ($here.Where({ $_.Stage -ceq 'Timing' -and $_.Name -ceq 'Stock' })) {
    $floats = { param($b) $v = [float[]]::new($b.Length / 4); [Buffer]::BlockCopy($b, 0, $v, 0, $b.Length); , $v }
    $near = { param([float[]] $x, [float[]] $y) if ($x.Length -ne $y.Length) { return -1 }; $signal = 0.0; $noise = 0.0; for ($i = 0; $i -lt $y.Length; $i++) { $d = [double]$x[$i] - $y[$i]; $signal += [double]$y[$i] * $y[$i]; $noise += $d * $d }; $noise ? 10 * [Math]::Log10($signal / $noise) : 999 }
    $phones = "`u{F0}`u{259} f`u{259}t`u{2C8}`u{251}`u{261}`u{279}`u{259}f`u{259}`u{279} l`u{2C8}`u{25B}ft h`u{25C}`u{279} k`u{2C8}`u{E6}m`u{259}`u{279}`u{259} bI `u{F0}`u{259} d`u{2C8}`u{254}`u{279} ."
    $style = [float[]]$null
    $d = [int[]][Text.Encoding]::ASCII.GetString($System.Open('PytorchDurations')).Trim().Split(' '); $f = & $floats $System.Open('PytorchF0'); $n = & $floats $System.Open('PytorchN'); $x = & $floats $System.Open('PytorchField')
    Assert-Case 'Timing Stock is PyTorch''s timing' (($System.Stock($phones, $style, $null, $null, $null).Durations -join ' ') -ceq ($d -join ' '))
    $s = $System.Stock($phones, $style, $d, $null, $null); $a = & $near $s.F0 $f; $b = & $near $s.N $n; Assert-Case 'Pitch Stock is PyTorch''s pitch and energy' ($a -gt 60 -and $b -gt 60) ('{0:n0} and {1:n0} dB' -f $a, $b)
    $a = & $near $System.Stock($phones, $style, $d, $f, $n).Features $x; Assert-Case 'Field Stock is PyTorch''s field' ($a -gt 60) ('{0:n0} dB' -f $a)
} else { Skip-Case 'the original model against its PyTorch output' 'its files are not here' }

Assert-Case 'an unknown stage is refused' ((Get-Refusal { $System.With(@{ Colour = 'Red' }) }) -clike 'No stage Colour*')
Assert-Case 'an unknown realization is refused' ((Get-Refusal { $System.With(@{ Field = 'Bigger' }) }) -clike 'Field has no Bigger*')
$about = $manifest.Resources['WordStress']; $was = $about.SHA256; $null = $System.Cache.Remove('WordStress'); $null = $System.Cache.Remove('Pronunciation:Objects'); $about.SHA256 = '0' * 64
try { Assert-Case 'an altered resource is refused' ((Get-Refusal { $System.With(@{ Pronunciation = 'Objects' }).Voices['Heart'].Analyze($text) }) -clike 'FAIL_ALTERED_RESOURCE*') } finally { $about.SHA256 = $was }
Assert-Case 'nothing to say is refused' ((Get-Refusal { $System.Voices['Heart'].Analyze(' ') }) -clike 'FAIL_*')
$s = $System.With('Preferred').Voices['Heart'].Analyze('What does lol mean?'); Assert-Case 'lol as a word stays InsufficientEvidence' ($s.Gestures.Count -eq 1 -and $s.Gestures[0].Status -ceq 'InsufficientEvidence')
$s = $System.With('Preferred').Voices['Heart'].Analyze('Major Read read the report.'); Assert-Case 'Read the name and read the verb are two objects' ($s.Words[1].IsProperName() -and !$s.Words[2].IsProperName() -and $s.Words[2].Types -ccontains 'Past')

if (!$Quick) {
    # Before the repository is loaded beside the package: two copies in one process mix up their classes.
    foreach ($name in @('Shipping', 'Baseline', 'Preferred') + @($here.Where({ $_.Stage -ceq 'Timing' -and $_.Name -ceq 'Stock' }).Name)) {
        $c = $System.With($name).Voices['Heart']; $null = $c.Speak($text); $m = foreach ($i in 1..3) { $s = $c.Speak('The photographer left her camera by the door.'); $front = 0.0; foreach ($n in 'Pronunciation', 'Timing', 'Pitch', 'Field') { $front += $s.Milliseconds[$n] }; [pscustomobject]@{ Front = $front; All = $front + $s.Milliseconds.Generator } }
        $f = ($m.Front | Sort-Object)[1]; $a = ($m.All | Sort-Object)[1]; '{0}: {1:n2} s of speech, front end {2:n0} ms, text to sound {3:n0} ms, {4:n2} times real time on this processor, warm' -f $name, $s.Seconds, $f, $a, (1000 * $s.Seconds / $a)
    }
    # The older checks take files, so a packed system lends its assembly and the repository lends the rest.
    $repository = $System.Packed ? (& "$PSScriptRoot/PowerML.ps1" -Mode Api) : $System
    foreach ($check in $manifest.Checks) {
        $needs = @(foreach ($a in $check.Arguments.Values) { if ($manifest.Resources.ContainsKey($a) -and !$manifest.Resources[$a].Pack -and $System.Check($a) -ceq 'Missing') { $a } }); if ($needs.Count) { Skip-Case "$($check.Name) ($($check.Covers))" "not here: $($needs -join ', ')"; continue }
        $more = @(foreach ($a in $check.Arguments.Keys) { "-$a"; ($check.Arguments[$a] -ceq 'Package' ? $System : $repository).Where($check.Arguments[$a]) })
        $out = @(& $pwsh -NoProfile -File (Join-Path $PSScriptRoot $check.File) @more 2>&1); Assert-Case "$($check.Name) ($($check.Covers))" ($LASTEXITCODE -eq 0) "$($out[-1])"
    }
}
''; 'Still open:'
foreach ($p in $System.Parts()) { if ($p.Open -and ($p.Stage -cne 'Voice' -or $p.Name -clike '*Recovered')) { "  $($p.Stage) $($p.Name) [$($p.Status)]: $($p.Open)" } }
foreach ($n in $manifest.Elsewhere.Keys | Sort-Object) { $e = $manifest.Elsewhere[$n]; "  $n [$($e.Status)], $($e.Where): $($e.Open)" }
''; "$script:failed failed, $script:skipped not run"; exit ($script:failed ? 1 : 0)
