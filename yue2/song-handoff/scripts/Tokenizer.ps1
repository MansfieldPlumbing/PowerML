# YuE2's exact tokenizer. Dot-source it, then: toks 'text'
. $PSScriptRoot/paths.ps1
$TokenRank = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
$Latin = [Text.Encoding]::Latin1
foreach ($line in [IO.File]::ReadLines("$Work/tik.txt")) {
    $cut = $line.IndexOf(' ')
    $TokenRank[$Latin.GetString([Convert]::FromBase64String($line.Substring(0, $cut)))] = [int]$line.Substring($cut + 1)
}
$TokenSplit = [regex]::new("(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+")

function toks([string]$Text) {
    $ids = [Collections.Generic.List[int]]::new()
    $rank = 0
    foreach ($match in $TokenSplit.Matches($Text.Normalize([Text.NormalizationForm]::FormC))) {
        # One character per byte; the lowest ranked neighbours join until none are left to join.
        $word = $Latin.GetString([Text.Encoding]::UTF8.GetBytes($match.Value))
        $edges = [Collections.Generic.List[int]]::new([int[]](0..$word.Length))
        while ($edges.Count -gt 2) {
            $best = [int]::MaxValue; $at = -1
            for ($i = 0; $i + 2 -lt $edges.Count; $i++) {
                if ($TokenRank.TryGetValue($word.Substring($edges[$i], $edges[$i + 2] - $edges[$i]), [ref]$rank) -and $rank -lt $best) { $best = $rank; $at = $i }
            }
            if ($at -lt 0) { break }
            $edges.RemoveAt($at + 1)
        }
        for ($i = 0; $i + 1 -lt $edges.Count; $i++) { $ids.Add($TokenRank[$word.Substring($edges[$i], $edges[$i + 1] - $edges[$i])]) }
    }
    , $ids.ToArray()
}

function untoks([int[]]$Ids) {
    if (-not $script:TokenText) { $script:TokenText = @{}; foreach ($pair in $TokenRank.GetEnumerator()) { $script:TokenText[$pair.Value] = $pair.Key } }
    [Text.Encoding]::UTF8.GetString($Latin.GetBytes(-join ($Ids | ForEach-Object { $script:TokenText[$_] })))
}
