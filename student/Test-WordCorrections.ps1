# Words once said wrong, in sentences: the reading each has now, and that the sentence gets all the way to the generator. "Old" on its own
# used to end in a sound the front end has no timing for. Then every corrected word: its reading has only sounds with a timing.
param([Parameter(Mandatory)][string] $Package)
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); . "$PSScriptRoot/../PowerML.ps1"; $script:failed = 0
$system = Open-Kokoro "$PSScriptRoot/../PowerML.ps1" (Resolve-Path "$(Split-Path $Package)/../..").Path 'Preferred'
foreach ($row in @(
        @('The king was old.', 'old', 'ˈOld'), @('An old one.', 'old', 'ˈOld'), @('He is old.', 'old', 'ˈOld'), @('The old man slept.', 'old', 'ˈOld'), @('How old are you?', 'old', 'ˈOld'),
        @('He lied.', 'lied', 'lˈId'), @('She lied to me.', 'lied', 'lˈId'), @('The old man lied, and they knew it.', 'lied', 'lˈId'),
        @('The numbers belie it.', 'belie', 'bɪlˈI'), @('His face belied his words.', 'belied', 'bəlˈId'), @('It belies the facts.', 'belies', 'bɪlˈIz'),
        @('The detail matters.', 'detail', 'dˈitAl'), @('The details are in the back.', 'details', 'dˈitAlz'), @('Captain Janeway smiled.', 'Janeway', 'ʤˈAnwA'), @('The archway is high.', 'archway', 'ˈɑɹʧwˌA'))) {
    $why = ''
    try {
        $made = Invoke-KokoroStages $system $row[0]; $said = @($made.Read.Tokens).Where({ $_.Word -ceq $row[1] })
        if ($said.Count -ne 1 -or [string]$said[0].Pron -cne $row[2]) { $why = "is said $($said.Pron)" } elseif (!$made.Phones.Contains($row[2])) { $why = "is not in $($made.Phones)" } elseif (!$made.F0.Length) { $why = 'has no sound' }
    } catch { $why = $_.Exception.GetBaseException().Message }
    if ($why) { $script:failed++ }; "$($why ? 'FAILED' : 'ok') $($row[0]) $why"
}
$table = Read-StudentTimingTable (Read-HeartResource (Open-PowerMLPackage $system) 'TimingContext'); $count = 0; $without = 0
foreach ($line in [IO.File]::ReadAllLines("$PSScriptRoot/word-corrections.csv")) {
    $part = $line.Split(','); if ($line.StartsWith('#') -or $part.Length -lt 3 -or $part[0] -ceq 'word') { continue }; $count++
    $lost = @([char[]]$part[1]).Where({ !$table.Symbols.ContainsKey($_) }); if ($lost) { $without++; "FAILED $($part[0]) has $($lost -join ' '), which has no timing" }
}
if (!$count) { $without++; 'FAILED no corrected words were read' }
"$count corrected words, $without without a timing"; $script:failed += $without
"$script:failed failed"; if ($script:failed) { exit 1 }
