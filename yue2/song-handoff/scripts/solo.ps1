# One song from lyrics, a style line and a score, with no plan and no band: name seed lyrics-file style score-file. Without a score file YuE2 writes its own first.
. $PSScriptRoot/Tokenizer.ps1; . $PSScriptRoot/Yue2.ps1
$name, [int]$seed, $lyrics, $style, $score = $args; $words = (Get-Content -Raw $lyrics).Trim(); $net = [Yue2Writer]::new($WriterFile)
$ask = { param($text) [int[]](@(151643) + (toks "Generate a chord-annotated ABC transcription, then generate music with codec tokens from the given conditions.`n[Tags]`n$style`n[Lyrics]`n$text`n") + 151847) }
$own = "$Work/score-$name.abc"
if ($score) { [int[]]$notes = toks ((Get-Content -Raw $score) -replace "`r") }
elseif (Test-Path $own) { [int[]]$notes = toks ([IO.File]::ReadAllText($own)) }
else { [int[]]$notes = $net.Compose((& $ask "$words`n"), 2500, $seed); [IO.File]::WriteAllText($own, (untoks $notes)); "wrote $own, $($notes.Count) tokens; read it, then run this again to sing it"; return }
$abc = untoks $notes; $tempo = [int][regex]::Match($abc, 'Q:1/4=(\d+)').Groups[1].Value; $meter = [regex]::Match($abc, 'M:(\d+)/(\d+)'); $bars = 0
foreach ($line in ($abc -split "V: Vocal`n" | Select-Object -Skip 1)) { $bars += [regex]::Matches(($line -split "`n")[0], '\|').Count }
$codes = [int][Math]::Round($bars * [int]$meter.Groups[1].Value * 4 / [int]$meter.Groups[2].Value * 60 * 25 / $tempo); "$bars bars at $tempo, $codes codes"
[int[]]$end = @($notes) + 151848, 151851; [int[]]$none = @(); $prompt = [int[]]((& $ask "$words`n") + $end)
$sung = $net.SingP($prompt, [int[]]((& $ask '') + $end), $none, $codes, 1, $seed, @(1), $none, 0, 0, $null, 0, $none, 0)
$sung -join ' ' | Set-Content "$Work/songs-$name.txt"; $prompt -join ' ' | Set-Content "$Work/prompt-$name.txt"; "$name sung"
