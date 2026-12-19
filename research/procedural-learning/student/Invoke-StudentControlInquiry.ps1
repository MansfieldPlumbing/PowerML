#requires -Version 7.7
<#
.SYNOPSIS
Judge what is claimed about the controls from retained interventions, and keep each judgment, its domain, its counterexamples and its procedure in Providence.
.DESCRIPTION
The claims and bounds are written by the investigator. "Under half" means under a quarter of the squared move. A trial is one case in one
sentence; cases of one sentence are not independent, so a low tail probability speaks for these sentences and not for English.
#>
param([Parameter(Mandatory)][string] $Observations, [Parameter(Mandatory)][string] $WorkDirectory, [Parameter(Mandatory)][string] $PscPath, [Parameter(Mandatory)][string] $PscRuntime)
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/Providence.Field.psm1", "$PSScriptRoot/Providence.Realization.psm1", "$PSScriptRoot/StudentControls.psm1"
$work = [IO.Directory]::CreateDirectory($WorkDirectory).FullName; $at = (Resolve-Path -LiteralPath $Observations).Path
$field = New-ProvidenceField; $null = $field.Suppliers.Add((Get-FileHash -LiteralPath $PscPath).Hash)
$operation = (Add-ProvidenceRealization $field "$PSScriptRoot/StudentResponseOperation.ps1" $PscPath $PscRuntime "$work/units" | Where-Object Name -CEQ 'StudentResponseOperation').Type
$trials = [ordered]@{
    'local-response' = Read-StudentControlTrials "$at/bumps.csv" 'With the rescaling held, a one-frame push of pitch or loudness moves nothing beyond 12 frames.' { "$($_.What) at frame $($_.Frame) of line $($_.Line)" } { $_.Line } { $_.Far } { 1e-12 }
    'pitch-contour-own-response' = Read-StudentControlTrials "$at/contours.csv" 'With the rescaling held, a pitch contour is rebuilt to under half by the responses of its own places.' { "$($_.Line) x$($_.Times)" } { $_.Line } { $_.HeldByOwn } { .5 * $_.HeldMove } { $_.What -eq 'pitch' }
    'loud-contour-own-response' = Read-StudentControlTrials "$at/contours.csv" 'With the rescaling held, a loudness contour is rebuilt to under half by the responses of its own places.' { "$($_.Line) x$($_.Times)" } { $_.Line } { $_.HeldByOwn } { .5 * $_.HeldMove } { $_.What -eq 'loud' }
    'contour-shared-response' = Read-StudentControlTrials "$at/contours.csv" 'One response for all places rebuilds a contour to under half, with the rescaling live.' { "$($_.What) $($_.Line) x$($_.Times)" } { $_.Line } { $_.LiveByShared } { .5 * $_.LiveMove }
    'sum-inside-sentence' = Read-StudentControlTrials "$at/overlap.csv" 'Inside one sentence, the consonant move and the vowel move add to under half.' { "$($_.C)$($_.V) in $($_.Line)" } { $_.Line } { $_.OwnSum } { .25 * $_.Moved }
    'field-moves-carry' = Read-StudentControlTrials "$at/overlap.csv" 'Finished field moves carry to other sentences to under half.' { "$($_.C)$($_.V) in $($_.Line)" } { $_.Line } { $_.Sum } { .25 * $_.Moved }
    'interaction-carries' = Read-StudentControlTrials "$at/overlap.csv" 'The interaction of one sentence lowers what is left in others.' { "$($_.C)$($_.V) in $($_.Line)" } { $_.Line } { $_.WithInteraction } { $_.Sum }
    'pushes-carry' = Read-StudentControlTrials "$at/pushes.csv" 'Pushes on the symbol states carry to other sentences to under half.' { "$($_.C)$($_.V) in $($_.Line)" } { $_.Line } { $_.Left } { .25 * $_.Moved }
    'words-from-pushes' = Read-StudentControlTrials "$at/words.csv" 'Three pushes build a word to under half of the move, in other sentences.' { "$($_.Word) in $($_.Line)" } { $_.Line } { $_.Left } { .25 * $_.Moved } -PushPath "$at/pushes.bin"
    'consonants-made-from-symbols' = Read-StudentControlTrials "$at/articulate-words.csv" 'Two consonants made at the symbol input, through voicing and place, give an unseen word to under half of the move.' { "$($_.Word) in $($_.Line)" } { $_.Line } { $_.Left } { .25 * $_.Moved }
    'made-word-is-nearest' = Read-StudentControlTrials "$at/articulate-words.csv" 'That word is nearer to the right one than to any word with another consonant.' { "$($_.Word) as $($_.Nearest) in $($_.Line)" } { $_.Line } { $_.Right -eq 'True' ? 0 : 1 } { .5 }
    'one-consonant-from-symbols' = Read-StudentControlTrials "$at/articulate-home.csv" 'One consonant made at the symbol input inside its manner is under half as far from the real one as the closest other consonant.' { "$($_.Hidden)$($_.Tail)" } { 'Please say b_t again.' } { $_.Left } { .25 * $_.Closest } { $_.Level -eq 'symbol' -and $_.Rule -eq 'manner kept' }
    'one-consonant-from-states' = Read-StudentControlTrials "$at/articulate-home.csv" 'The same sums on the encoder output do as well.' { "$($_.Hidden)$($_.Tail)" } { 'Please say b_t again.' } { $_.Left } { .25 * $_.Closest } { $_.Level -eq 'state' -and $_.Rule -eq 'manner kept' }
    'bent-window-is-two-shares' = Read-StudentControlTrials "$at/bent.csv" 'Table rows for a fifth of the unbent input, plus the columns above zero, give the second window to 0.00001.' { $_.Text } { $_.Text } { $_.Gap2 } { 1e-5 }
    'two-shares-fit-a-reduction' = Read-StudentControlTrials "$at/bent.csv" 'The same two shares give the window kept on 64 directions to 0.00001.' { $_.Text } { $_.Text } { $_.Gap5 } { 1e-5 }
    'few-columns-are-read' = Read-StudentControlTrials "$at/bent.csv" 'Under 31 percent of the columns of the second window need a multiplication.' { $_.Text } { $_.Text } { $_.Active / 512 / $_.Places } { .31 }
    'two-shares-sound-the-same' = Read-StudentControlTrials "$at/bent-audio.csv" 'Speech from the two shares differs from speech from the whole product by under a millionth of its power.' { "sentence $($_.Sentence) $($_.Form)" } { $_.Sentence } { $_.Error } { 1e-6 * $_.Energy } { $_.Form -like '*-split' }
}
foreach ($key in @($trials.Keys)) { if (!$field.Register($trials[$key], "controls/$key", $trials[$key].Checksum)) { throw "Providence refused $key" } }
$type = { param($name) $trials[0].GetType().Assembly.GetType($name, $true) }
$judge = (& $type StudentControlTrials).GetMethod('ObserveJudgment'); $realize = (& $type StudentControlJudgment).GetMethod('ObserveProcedure')
# A procedure runs the admitted operation, so it stands only while that operation does.
$uses = [string[]]@($field.Realizations.Keys | Where-Object { $_.Contains('StudentResponseOperation') }); $field.PublishObservation($judge); $field.PublishObservation($realize, $uses)
function Resolve-Control($Owner, $Method, [string] $Reason) { $question = $field.Require($Owner, $Method, $Reason); for ($step = 0; $question.Status -cne 'Resolved' -and $field.Advance(1); $step++) { if ($step -gt 10000) { throw "'$Reason' stays $($question.Status)." } }; if ($field.Errors -or !$question.Resolution) { throw "'$Reason' was not answered." }; $question.Resolution }
foreach ($key in $trials.Keys) { $answer = Resolve-Control $trials[$key] $judge "Does this hold: $($trials[$key].Claim)"; if ($answer.Status -ceq 'supported' -and $answer.Trials.PushPath) { $null = Resolve-Control $answer $realize 'A supported claim with pushes can run.' } }
$judged = @($field.ByKey.Values | Where-Object { $_.GetType().Name -ceq 'StudentControlJudgment' })
$procedures = @($field.ByKey.Values | Where-Object { $_.GetType().Name -ceq 'StudentControlProcedure' })
$justified = { @($field.ByKey.Values | Where-Object { $_.GetType().Name -in 'StudentControlJudgment', 'StudentControlProcedure' -and $field.Supported($_, [Collections.Generic.HashSet[object]]::new([Collections.Generic.ReferenceEqualityComparer]::Instance)) }).Count }
# The kept procedure runs, and is refused a sound that no push was acquired for.
$play = foreach ($one in $procedures) { $states = [float[]]::new(512 * 20); $made = $one.Play($operation, $states, 8, @('1s', '2i', '3l')); $sum = 0.0; for ($i = 0; $i -lt $made.Length; $i++) { $j = [Math]::Floor($i / 512) - 5; $want = 0.0; if ($j -ge 0 -and $j -lt 10) { foreach ($k in '1s', '2i', '3l') { $want += $one.Pushes[$k][512 * $j + $i % 512] } }; $sum = [Math]::Max($sum, [Math]::Abs($want - $made[$i])) }
    $refused = $false; try { $null = $one.Play($operation, $states, 8, @('1x')) } catch { $refused = $true }; [ordered]@{ Pushes = $one.Pushes.Count; Numbers = 5120 * $one.Pushes.Count; Checksum = $one.Checksum; LargestDifference = $sum; RefusesUnknown = $refused } }
$method = @($field.Capabilities.Keys | Where-Object { $_.Contains('/ObserveJudgment/') })[0]; $before = & $justified; $field.Withdraw($method); $without = & $justified; $field.Restore($method); $after = & $justified
$field.Withdraw($uses[0]); $unrealized = & $justified; $field.Restore($uses[0]); $again = & $justified
Save-ProvidenceField $field "$work/controls.field"
$report = [ordered]@{ Operation = (Get-FileHash "$PSScriptRoot/StudentResponseOperation.ps1").Hash
    Judgments = @($judged | Sort-Object { $_.Trials.Claim } | ForEach-Object { [ordered]@{ Claim = $_.Trials.Claim; Status = $_.Status; For = $_.For; Against = $_.Against; Tail = $_.Tail; Evidence = $_.Trials.Checksum; Domain = $_.Domain; Counterexamples = $_.Counterexamples } })
    Procedures = @($play); Justified = [ordered]@{ Before = $before; Withdrawn = $without; Restored = $after; OperationWithdrawn = $unrealized; OperationRestored = $again } }
[IO.File]::WriteAllText("$work/controls.json", ($report | ConvertTo-Json -Depth 6)); [pscustomobject]$report
