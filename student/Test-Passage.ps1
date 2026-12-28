# A word whose reading was decided 500 words earlier. Each case: word, the early sentence, the last sentence, the reading wanted.
param([Parameter(Mandatory)][string] $Package)
$ErrorActionPreference = 'Stop'; . "$PSScriptRoot/../PowerML.ps1"; $assembly = [Reflection.Assembly]::LoadFrom((Resolve-Path $Package)); $script:failed = 0
$name = @($assembly.GetManifestResourceNames().Where({ $_.EndsWith('HeartReadings.tsv') }))[0]; $reader = [IO.StreamReader]::new($assembly.GetManifestResourceStream($name)); $table = Read-StudentReadings $reader.ReadToEnd()
$front = Open-StudentReadings (Open-StudentPronunciation $assembly) $table; $passage = Open-StudentPassage $front $table ([IO.File]::ReadAllText("$PSScriptRoot/passage-clues.txt"))
$plain = 'We walked home slowly that evening.', 'Nobody in the house had thought to close the window.', 'The letter was still on the table, unopened.', 'She made tea and said very little.', 'In the morning the road was covered with leaves.', 'He asked twice whether the train had come.', 'It was the coldest day that anyone could remember.'
$middle = @(for ($i = 0; $i -lt 63; $i++) { $plain[$i % $plain.Count] }); $count = ($middle -join ' ').Split(' ').Count
foreach ($case in
    @('bass', 'My brother spent every summer fishing for trout.', 'The bass was huge.', 'bæs'),
    @('bass', 'My brother played guitar in a jazz band.', 'The bass was huge.', 'bAs'),
    @('bass', 'My brother spent every summer walking.', 'The bass was huge.', 'bAs'),
    @('bass', 'My brother spent every summer fishing for trout.', 'He played bass in a jazz band.', 'bAs'),
    @('bow', 'The archer reached for another arrow.', 'The bow was old.', 'bO'),
    @('bow', 'My brother spent every summer walking.', 'The bow was old.', 'bW')) {
    $last = @(& $passage.Read (@($case[1]) + $middle + $case[2]))[-1]; $word = @($last.Decisions.Where({ $_.Word -ceq $case[0] }))[0]; $said = $word.Spoken.Replace('ˈ', '')
    $ok = $said -ceq $case[3]; if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') $count words after '$($case[1])': '$($case[2])' $($case[0]) is $said$($word.PSObject.Properties['Because'] ? ", because of '$($word.Because)' in sentence $($word.Sentence + 1)" : '')"
}
$again = @($front.Pronounce.Invoke('The bass was huge.').Decisions.Where({ $_.Word -ceq 'bass' }))[0]; $ok = $again.Spoken.Replace('ˈ', '') -ceq 'bAs'; if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') nothing is remembered once the passage ends"
# Names and meanings remembered in one reading.
$both = Open-StudentPassage (Open-StudentNames $front) $table ([IO.File]::ReadAllText("$PSScriptRoot/passage-clues.txt"))
$r = @(& $both.Read (@('Major Read, pronounced like red, loved fishing for trout.') + $middle + 'Major Read said the bass was huge.'))[-1]; $ok = $r.KokoroPhones.Contains('ɹˈɛd') -and $r.KokoroPhones.Contains('bˈæs'); if (!$ok) { $script:failed++ }; "$($ok ? 'ok' : 'FAILED') both at once: $($r.KokoroPhones)"
"$script:failed failed"; if ($script:failed) { exit 1 }
