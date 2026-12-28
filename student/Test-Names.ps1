# Passages with the same last line and different beginnings. Each: what it tests, the beginning, the last line, the name, the sound wanted.
param([Parameter(Mandatory)][string] $Package, [string] $Story)
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); . "$PSScriptRoot/../PowerML.ps1"; $script:failed = 0
$names = Open-StudentNames (Open-StudentPronunciation ([Reflection.Assembly]::LoadFrom((Resolve-Path $Package))))
# The second process: no passage, only the saved story.
if ($Story) { Read-StudentStory $names $Story; $w = [Diagnostics.Stopwatch]::StartNew(); Read-StudentStory $names $Story; $ms = $w.Elapsed.TotalMilliseconds
    $r = foreach ($s in 'Nobody had seen Read since noon.', 'Major Read entered the room.', 'Anna Read entered the room.', 'Nobody had seen Read since.') { $d = $names.Pronounce.Invoke($s).Names[0]; "$($d.Spoken) $($d.Status)" }
    "$($r -join '; ') | $($names.People[0].Statements.Count) statements, first replaced $($names.People[0].Statements[0].Replaced), because '$(@($names.People[0].Statements)[-1].Text)' | $([Math]::Round($ms, 2)) ms to open"; exit }
$plain = 'We walked home slowly that evening.', 'Nobody in the house had thought to close the window.', 'She read the letter twice and said very little.', 'Read the sign before you open the gate.', 'In the morning the road was covered with leaves.', 'He asked Captain Smith whether the train had come.', 'It was the coldest day that anyone could remember.'
$middle = @(for ($i = 0; $i -lt 56; $i++) { $plain[$i % $plain.Count] }); $red = 'ɹˈɛd'; $reed = 'ɹˈid'
$usual = @($names.Pronounce.Invoke('Major Read entered the room.').Tokens.Where({ $_.Word -ceq 'Read' }))[0].Pron; $more = @($names.Pronounce.Invoke('more.').Tokens.Where({ $_.Word }))[0].Pron; $moore = @($names.Pronounce.Invoke('They sent for Doctor Moore at once.').Tokens.Where({ $_.Word -ceq 'Moore' }))[0].Pron; & $names.Forget; "Moore is $moore and more is $more; Read with nothing said about it is $usual"
$cases = @(
    @('stated, red', @('Everyone called him Major.', 'His surname was Read, pronounced like the color red.'), 'Major Read entered the room.', 'Read', $red),
    @('stated, reed', @('Everyone called him Major.', 'His surname was Read, pronounced like reed.'), 'Major Read entered the room.', 'Read', $reed),
    @('nothing stated', @('Everyone called him Major.', 'His surname was Read.'), 'Major Read entered the room.', 'Read', $usual),
    @('two people, the first', @('Major Read, pronounced like red, lived upstairs.', 'Anna Read, pronounced like reed, lived downstairs.'), 'Major Read entered the room.', 'Read', $red),
    @('two people, the second', @('Major Read, pronounced like red, lived upstairs.', 'Anna Read, pronounced like reed, lived downstairs.'), 'Anna Read entered the room.', 'Read', $reed),
    @('two people, not said which', @('Major Read, pronounced like red, lived upstairs.', 'Anna Read, pronounced like reed, lived downstairs.'), 'Nobody had seen Read since noon.', 'Read', 'InsufficientEvidence'),
    @('corrected', @('Major Read, pronounced like reed, lived upstairs.', 'In fact it was pronounced like red.'), 'Major Read entered the room.', 'Read', $red),
    @('first word of the sentence', @('Major Read, pronounced like red, lived upstairs.'), 'Read entered the room.', 'Read', $red),
    @('the verb, not the person', @('Major Read, pronounced like red, lived upstairs.'), 'Read the letter to me.', 'Read', $null),
    @('possessive', @('Major Read, pronounced like red, lived upstairs.'), "We knocked on Major Read's door.", "Read's", ($red + 'z')),
    @('corrected by name, after a detour', @('Major Read, pronounced like reed, lived upstairs.', 'Doctor Moore, pronounced like more, ran the clinic.', 'Major Read was really pronounced like red.'), 'Major Read entered the room.', 'Read', $red),
    @('an ordinary sentence about sounding', @('Major Read lived upstairs.', 'Paris is often said like the city it is.'), 'Major Read entered the room.', 'Read', $usual),
    @('another name', @('Her surname was hard to place.', 'Doctor Moore, pronounced like more, ran the clinic.'), 'They sent for Doctor Moore at once.', 'Moore', $more))
foreach ($c in $cases) {
    & $names.Forget; $last = $null; $touched = 0; $all = @($c[1]) + $middle; foreach ($s in $all) { $r = $names.Pronounce.Invoke($s); if ($plain -ccontains $s) { $touched += $r.Names.Count } }
    $r = $names.Pronounce.Invoke($c[2]); $d = @($r.Names.Where({ $_.Word -ceq $c[3] }))[0]; $t = @($r.Tokens.Where({ $_.SourceStart -eq $c[2].IndexOf($c[3]) }))[0]
    $got = $null -eq $c[4] ? ($d ? 'a person' : $null) : $c[4] -ceq 'InsufficientEvidence' ? $d.Status : [string]$t.Pron
    $ok = $got -ceq $c[4] -and !$touched -and ([string]$r.KokoroPhones).Contains([string]$t.Pron); if (!$ok) { $script:failed++ }
    "$($ok ? 'ok' : 'FAILED') $($c[0]): '$($c[2])' $($t.Pron)$($touched ? ", $touched changes in between" : '')$($d ? ", $($d.Status), because '$($d.Because -join "' and '")'" : '')"
}
& $names.Forget; $r = $names.Pronounce.Invoke('Major Read entered the room.'); $ok = !$r.Names.Count; if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') the next story does not inherit it"
# Across processes.
$file = [IO.Path]::GetTempFileName(); try {
    & $names.Forget; foreach ($s in 'Major Read, pronounced like reed, lived upstairs.', 'In fact it was pronounced like red.', 'Anna Read, pronounced like reed, lived downstairs.') { $null = $names.Pronounce.Invoke($s) }; Save-StudentStory $names $file; & $names.Forget
    $again = & ([Environment]::ProcessPath) -NoProfile -File $PSCommandPath -Package $Package -Story $file
    $ok = "$again".StartsWith("$usual InsufficientEvidence; $red Resolved; $reed Resolved; $reed Resolved | 2 statements, first replaced True"); if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') a new process, from a $((Get-Item $file).Length)-byte file: $again"
    $null = $names.Pronounce.Invoke('Major Read, pronounced like reed, lived alone.'); $here = $names.Pronounce.Invoke('Major Read left.').Names[0].Spoken; Read-StudentStory $names $file; $there = $names.Pronounce.Invoke('Major Read left.').Names[0].Spoken
    $ok = $here -ceq $reed -and $there -ceq $red; if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') this story says $here, and the reopened one says $there"
    [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file).Replace('upstairs', 'downstair')); $refused = $false; try { Read-StudentStory $names $file } catch { $refused = "$_".Contains('FAIL_STORY_ALTERED') }
    $ok = $refused -and $names.Pronounce.Invoke('Major Read left.').Names[0].Spoken -ceq $red; if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') an altered file is refused and the open story is untouched"
} finally { [IO.File]::Delete($file) }
"$(($middle -join ' ').Split(' ').Count) words in between; $script:failed failed"; if ($script:failed) { exit 1 }
