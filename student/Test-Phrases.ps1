# Counted numbers and the word that, in one sentence and in either order: the sentence is read, and every word's sound is where its token says.
param([Parameter(Mandatory)][string] $Package)
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); . "$PSScriptRoot/../PowerML.ps1"; $script:failed = 0
$front = Open-KokoroPronunciation (Open-Kokoro "$PSScriptRoot/../PowerML.ps1" (Resolve-Path "$(Split-Path $Package)/../..").Path 'Preferred') 'Objects'
# "Three" has no stress of its own to lose. The sentence, how many times that has its weight, and how many numbers lean on what they count.
foreach ($row in @(
        @('Sort that out. I know that he left. That is that. One two three, the one who counts; twenty-five horses.', 2, 2),
        @('said Alice; not that she wanted much to know, but the Dodo had paused as if it thought that _somebody_ ought to speak, and no one else seemed inclined to say anything.', 0, 1),
        @('nd found that, as nearly as she could guess, she was now about two feet high, and was going on shrinking rapidly: she soon found out that the cause of this was the fan she was holding, and she dropped it hastily, just in time to avoid shrinking away altogether.', 1, 1),
        @('Two horses saw that, and three dogs saw that.', 2, 1), @('I saw that.', 1, 0), @('I thought that *somebody* ought to speak.', 0, 0), @('I thought that "somebody" ought to speak.', 0, 0), @('I thought _that_ somebody ought to speak.', 1, 0),
        @('He has two horses.', 0, 1))) {
    $why = ''; $that = 0; $counts = 0
    try {
        $read = $front.Pronounce.Invoke($row[0]); $phones = [string]$read.KokoroPhones
        foreach ($t in $read.Tokens) {
            $said = [string]$t.Pron; if (!$said -or $null -eq $t.EmissionStart) { continue }; $source = [string]$t.PronunciationSource
            if ([string]::CompareOrdinal($phones, $t.EmissionStart, $said, 0, $said.Length)) { $why = "$($t.Word) is not at its place" }
            if ($source -ceq 'Phrase that stands for a thing') { $that++ } elseif ($source.StartsWith('Phrase counts ')) { $counts++ }
        }
        if (!$why -and ($that -ne $row[1] -or $counts -ne $row[2])) { $why = "that $that, numbers $counts" }
    } catch { $why = $_.Exception.GetBaseException().Message }
    if ($why) { $script:failed++ }; "$($why ? 'FAILED' : 'ok') $($row[0]) $why"
}
"$script:failed failed"; if ($script:failed) { exit 1 }
