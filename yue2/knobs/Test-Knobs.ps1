# Runs the page's server and makes one very short round through it, the way the browser would. Needs the files in place, not a browser.
param([string]$HomeFolder = (Join-Path $HOME 'YuE2-knobs'), [string]$Weights = '*q4*', [int]$Seconds = 3, [int]$Takes = 2, [int]$Steps = 2, [string]$Tune = 'paste', [int]$Port = 8766)
$ErrorActionPreference = 'Stop'; $site = "http://localhost:$Port"; $songs = "$PSScriptRoot/../song-handoff"
function Assert([bool]$Holds, [string]$What) { if (-not $Holds) { throw "FAILED: $What" }; "ok: $What" }
function Send([string]$Path, $Body, $Headers = @{}) { Invoke-RestMethod "$site$Path" -Method Post -ContentType application/json -Headers $Headers -Body (ConvertTo-Json $Body -Depth 8) -SkipHttpErrorCheck -StatusCodeVariable code }
$server = Start-Process (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-File', "`"$PSScriptRoot/Start-Knobs.ps1`"", '-HomeFolder', "`"$HomeFolder`"", '-Port', $Port, '-NoBrowser' -PassThru -RedirectStandardOutput "$HomeFolder/test-server.txt"
try {
    for ($i = 0; ; $i++) { try { $state = Invoke-RestMethod "$site/api/state"; break } catch { if ($i -gt 40) { throw }; Start-Sleep -Milliseconds 500 } }
    $page = (Invoke-WebRequest "$site/").Content
    Assert ($page.Contains("<title>Music settings</title>") -and $page.Contains("<h1>Music settings</h1>")) "the page is named Music settings"
    Assert (-not $state.missing) "nothing is missing ($($state.missing -join ', '))"
    $file = $state.weights | Where-Object name -Like $Weights | Select-Object -First 1; Assert ($null -ne $file) "weights: $($file.name)"
    $knobs = @{ lyrics = Get-Content -Raw "$songs/lyrics/lights-low.txt"; style = (Get-Content "$songs/seeds.txt")[-1]; tune = $Tune; score = Get-Content -Raw "$songs/scores/lights-low-yue2.abc"; tuneEach = $false; tempo = 96; meter = '4/4'; key = 'Fm'; seconds = $Seconds; seed = 91; takes = $Takes; guidance = 2; warmth = 1; topcount = 100; topshare = 0.95; repeat = 1.2; window = 50; weights = $file.path; steps = $Steps }
    Assert ((Send '/api/rounds' @{ knobs = $knobs } @{ Origin = 'https://example.com' }).problem -eq 'Not from this page.') 'another site can not add a round'
    $id = (Send '/api/rounds' @{ title = 'Test'; hidden = $true; estimate = 60; knobs = $knobs }).id; Assert ([bool]$id) "round $id is in the queue"
    do { Start-Sleep 3; $round = (Invoke-RestMethod "$site/api/state").rounds | Where-Object id -EQ $id } while ($round.state -eq 'waiting')
    Assert ($round.state -eq 'done') "the round is $($round.state) $($round.error)"
    Assert (-not $round.knobs -and $null -eq $round.takes[0].seed) 'its settings are hidden'
    $sound = Invoke-WebRequest "$site/sound/$id/A" -Headers @{ Range = 'bytes=0-43' }; Assert ($sound.StatusCode -eq 206 -and [Text.Encoding]::ASCII.GetString($sound.Content[0..3]) -eq 'RIFF') 'take A plays, a piece at a time'
    $null = Send "/api/marks?id=$id" @{ order = @('B', 'A')[(2 - [Math]::Min(2, $Takes))..1]; revealed = $true; takes = @{ A = @{ tags = @('crunch'); comment = 'häh?' } } }
    $marks = Get-Content -Raw "$HomeFolder/rounds/$id/marks.json" | ConvertFrom-Json; $a = $marks.takes | Where-Object letter -EQ 'A'
    Assert ($a.rank -eq [Math]::Min(2, $Takes) -and $a.tags -contains 'crunch' -and $a.comment -eq 'häh?' -and $marks.knobs.guidance -eq 2) 'marks are saved with the settings'
    (Invoke-RestMethod "$site/api/state").rounds | Where-Object id -EQ $id | ForEach-Object { $_.times | Format-List }
    foreach ($n in 1..$Takes) { "codes of take $n, SHA-256: $((Get-FileHash "$HomeFolder/rounds/$id/codes-$n.txt").Hash)" }
} finally { if (-not $server.HasExited) { $server.Kill($true) } }
