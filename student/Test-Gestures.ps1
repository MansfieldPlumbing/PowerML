# When "lol" is a laugh and when it is a word, and that joining keeps every tick.
$ErrorActionPreference = 'Stop'; . "$PSScriptRoot/../PowerML.ps1"; $failed = 0
foreach ($row in @(@('My DMs are open, so HMU, lol.', 1), @('That was great lol', 1), @('lol that was great', 1), @('He put salt in his coffee, haha, and then he drank it.', 1), @('LOL!', 1), @('Hahaha, no.', 1),
        @('What does lol mean?', 0), @('She typed lol.', 0), @('He wrote "lol" back.', 0), @('Lol means laughing out loud.', 0), @('Did you lol?', 0), @('The lol was sarcastic.', 0), @('We all lol every day.', 0), @('A lollipop fell.', -1), @('Aloha, friend.', -1))) {
    $g = @(Find-StudentGestures $row[0]); $got = !$g.Count ? -1 : $g[0].Status -ceq 'Resolved' ? 1 : 0; $ok = $got -eq $row[1]; if (!$ok) { $failed++ }; "$($ok ? 'ok' : 'FAILED') $($row[0]) $($g.Evidence)"
}
$laughs = @{ Short = Read-StudentGestureInput ([IO.File]::ReadAllBytes("$PSScriptRoot/gestures/laugh-short.f32")); Long = Read-StudentGestureInput ([IO.File]::ReadAllBytes("$PSScriptRoot/gestures/laugh-long.f32")); Style = [float[]]::new(128) }
$said = [Collections.Generic.List[string]]::new(); $speak = { param($t) $said.Add($t); [pscustomobject]@{ F0 = [float[]]::new(20); Field = [float[]]::new(10240); Style = [float[]]::new(128) } }
$r = ConvertTo-StudentGesturedInput 'He put salt in his coffee, haha, and then he drank it.' $speak $laughs; $want = 40 + $laughs.Short.F0.Length
$ok = $r.F0.Length -eq $want -and $r.Field.Length -eq 512 * $want -and $r.Gain[0] -eq 1 -and $r.Gain[25] -gt 2 -and $r.Field[100 * $want + 30] -eq $laughs.Short.Field[100 * $laughs.Short.F0.Length + 10] -and ($said -join '|') -ceq 'He put salt in his coffee,|and then he drank it.'
if (!$ok) { $failed++ }; "$($ok ? 'ok' : 'FAILED') joined input $($said -join '|')"
$r = ConvertTo-StudentGesturedInput 'What does lol mean?' $speak $laughs; $ok = $r.F0.Length -eq 20 -and $said[-1] -ceq 'What does lol mean?'; if (!$ok) { $failed++ }; "$($ok ? 'ok' : 'FAILED') the word is left to the voice"
# A held start: off unless asked for, on any word with one before it, and turned by Amount.
$voice = (& "$PSScriptRoot/../PowerML.ps1" -Mode Api).With('Preferred').Voices['Heart']; $text = 'I think we should leave now.'; $plain = $voice.Analyze($text); $none = $voice.Hesitate($text, @{ Word = 'we'; Amount = 0 }, $false)
$ok = !$plain.Hesitations.Count -and $none.Provenance.Field -ceq $plain.Provenance.Field; if (!$ok) { $failed++ }; "$($ok ? 'ok' : 'FAILED') amount 0 is the plain sentence"
foreach ($row in @(@('Hesitation', 19), @('Stammer', 18), @('Drawn', 17))) {
    $one = $voice.Hesitate($text, @{ Kind = $row[0]; Word = 'we' }, $false); $two = $voice.Hesitate($text, @{ Kind = $row[0]; Word = 'we'; Amount = 2 }, $false); $h = $one.Hesitations[0]
    $moved = @(for ($i = 0; $i -lt $plain.Timing.Count; $i++) { if ($one.Timing[$i].Ticks -ne $plain.Timing[$i].Ticks) { $i } })
    $ok = $h.Ticks -eq $row[1] -and $moved.Count -eq 1 -and $moved[0] -eq $h.At + 1 -and $one.Phones[$h.At] -ceq ' ' -and $two.Hesitations[0].Ticks -eq 2 * $row[1]; if (!$ok) { $failed++ }; "$($ok ? 'ok' : 'FAILED') $($row[0]) holds the space before the word and nothing else"
}
foreach ($bad in @{ Word = 'tuna' }, @{ Word = 'I' }, @{ Word = 'we'; Nth = 2 }, @{ Word = 'we'; Kind = 'Cough' }, @{ Word = 'we'; Amount = 9 }) { $ok = $false; try { $null = $voice.Hesitate($text, $bad, $false) } catch { $ok = $true }; if (!$ok) { $failed++ }; "$($ok ? 'ok' : 'FAILED') refused: $($bad.Values -join ' ')" }
"$failed failed"; if ($failed) { exit 1 }
