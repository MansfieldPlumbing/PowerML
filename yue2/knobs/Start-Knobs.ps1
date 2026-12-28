#requires -Version 7.4
# The YuE2 knobs page: a small web server on this computer only, and the queue behind it. Ctrl+C stops both.
#   ./Start-Knobs.ps1                         looks for what it needs in Home, and for weights in the usual places
#   ./Start-Knobs.ps1 -Weights C:\some\file.gguf, D:\folder
param(
    [string]$HomeFolder = (Join-Path $HOME 'YuE2-knobs'),   # the songs, the marks, and files/ with the downloads
    [string[]]$Weights = @('C:\Dev\YuE2-phone-test-4\model'),
    [string]$Maker = (Join-Path $PSScriptRoot 'Maker-Cpu.ps1'),
    [int]$Port = 8765, [switch]$NoBrowser)
$ErrorActionPreference = 'Stop'
. $PSScriptRoot/Knobs.Common.ps1
$HomeFolder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($HomeFolder)
$Files = Join-Path $HomeFolder 'files'; $Rounds = Join-Path $HomeFolder 'rounds'; $null = New-Item -ItemType Directory -Force $Files, $Rounds
$Site = "http://localhost:$Port"; $Letters = 'ABCDEFGH'; $script:Worker = $null

function Get-WeightFiles {
    foreach ($place in @($Files) + $Weights) {
        if (Test-Path -LiteralPath $place) { Get-ChildItem -LiteralPath $place -Filter *.gguf -File | Where-Object Length -gt 1.5GB | ForEach-Object { [ordered]@{ path = $_.FullName; name = $_.Name; gb = [Math]::Round($_.Length / 1e9, 2) } } }
    }
}
function Get-Missing {
    if (-not (Get-WeightFiles)) { 'the weights (a .gguf file)' }
    if (-not (Test-Path "$Files/vae16.gguf")) { 'the sound half (vae16.gguf)' }
    if (-not (Test-Path "$Files/tik.txt")) { 'the word list (tik.txt)' }
    if (-not (Get-ChildItem "$Files/ggml" -Filter '*ggml-base*' -ErrorAction Ignore)) { 'ggml (the ggml folder)' }
}

# One maker at a time, started when there is something to make. If it dies on a round, that round is marked, so the next can go on.
function Update-Worker {
    if ($script:Worker -and $script:Worker.HasExited) {
        if ($script:Worker.ExitCode -ne 0 -and ($folder = Get-NextRound $Rounds)) {
            $said = (Get-Content "$HomeFolder/maker.txt" -Tail 12 -ErrorAction Ignore) -join "`n"
            Write-Whole "$folder/error.txt" "The maker stopped by itself. The usual reason is too little free memory: try fewer takes, fewer seconds or smaller weights.`n$said"
        }
        $script:Worker = $null
    }
    if (-not $script:Worker -and -not (Get-Missing) -and (Get-NextRound $Rounds)) {
        $start = @{ FilePath = (Get-Process -Id $PID).Path; ArgumentList = @('-NoProfile', '-File', "`"$Maker`"", '-Rounds', "`"$Rounds`"", '-Files', "`"$Files`""); PassThru = $true; RedirectStandardError = "$HomeFolder/maker.txt"; RedirectStandardOutput = "$HomeFolder/maker-out.txt" }
        if ($IsWindows) { $start.WindowStyle = 'Hidden' }
        $script:Worker = Start-Process @start; $null = $script:Worker.Handle   # held, or the exit code is lost
    }
}
function Stop-Worker { if ($script:Worker -and -not $script:Worker.HasExited) { $script:Worker.Kill(); $script:Worker.WaitForExit() }; $script:Worker = $null }

function Get-RoundFolder([string]$Id) {
    if ($Id -notmatch '^\d{8}-\d{6}-\d{3}$' -or -not (Test-Path "$Rounds/$Id/round.json")) { throw 'No such round.' }
    "$Rounds/$Id"
}
function Get-Round([string]$Id) {
    $folder = Get-RoundFolder $Id; $round = Read-Record "$folder/round.json"; $state = Get-RoundState $folder; $marks = (Test-Path "$folder/marks.json") ? (Read-Record "$folder/marks.json") : $null
    $veiled = $round.hidden -and -not $marks.revealed
    $takes = foreach ($take in $round.takes | Sort-Object letter) {
        $shown = [ordered]@{ letter = $take.letter; ready = Test-Path "$folder/take-$($take.take).wav" }
        if (-not $veiled) { $shown.seed = $take.seed; $shown.score = Test-Path "$folder/score-$($take.take).abc" }
        $shown
    }
    $out = [ordered]@{ id = $Id; title = $round.title; hidden = $round.hidden; veiled = $veiled; state = $state; takes = @($takes); marks = $marks.takes; estimate = $round.estimate }
    if (-not $veiled) { $out.knobs = $round.knobs }
    if ($state -eq 'waiting' -and (Test-Path "$folder/now.json")) { $out.now = Read-Record "$folder/now.json" }
    if ($state -eq 'error') { $out.error = [IO.File]::ReadAllText("$folder/error.txt") }
    if (Test-Path "$folder/times.json") { $out.times = Read-Record "$folder/times.json"; if ($veiled) { $out.times.weights = '' } }
    $out
}

function Get-Number($Value, [string]$Name, [double]$Low, [double]$High) {
    $n = 0.0; if (-not [double]::TryParse("$Value", [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$n) -or $n -lt $Low -or $n -gt $High) { throw "$Name must be from $Low to $High." }
    $n
}
function New-Round($Asked) {
    $k = $Asked.knobs; $many = [int](Get-Number $k.takes 'Takes' 1 8); $seed = [int](Get-Number $k.seed 'Seed' 0 2000000000)
    $knobs = [ordered]@{
        lyrics = Limit-Lines "$($k.lyrics)"; style = (Limit-Lines "$($k.style)") -replace '\s*\n\s*', ', '; tune = "$($k.tune)"; score = Limit-Lines "$($k.score)"; tuneEach = [bool]$k.tuneEach
        tempo = [int](Get-Number $k.tempo 'Tempo' 40 220); meter = "$($k.meter)"; key = "$($k.key)"; seconds = [int](Get-Number $k.seconds 'Seconds' 0 300); seed = $seed; takes = $many
        guidance = Get-Number $k.guidance 'Lyric guidance' 1 6; warmth = Get-Number $k.warmth 'Looseness' 0.1 2; topcount = [int](Get-Number $k.topcount 'Choices kept' 1 1000); topshare = Get-Number $k.topshare 'Share of the odds' 0.05 1
        repeat = Get-Number $k.repeat 'Repeat penalty' 1 3; window = [int](Get-Number $k.window 'Repeat window' 0 1000); weights = "$($k.weights)"; steps = [int](Get-Number $k.steps 'Sound passes' 1 64); form = $k.form
    }
    if (-not $knobs.style) { throw 'Say something about the style.' }
    if ($knobs.tune -cnotin 'write', 'paste', 'none') { throw 'Choose where the tune comes from.' }
    if ($knobs.meter -cnotin '4/4', '3/4', '6/8') { throw 'That meter is not offered.' }
    if ($knobs.key -cnotmatch '^([A-G][b#]?m?)?$') { throw 'That key is not one she knows.' }
    if ($knobs.weights -cnotin @(Get-WeightFiles | ForEach-Object { $_.path })) { throw 'Choose a weights file that is on this computer.' }
    if ($knobs.tune -eq 'none' -and $knobs.seconds -lt 2) { throw 'Without a score she needs a length in seconds.' }
    if ($knobs.tune -eq 'paste') { if (-not ($size = Measure-Score "$($knobs.score)`n").Bars) { throw 'The score has no "V: Vocal" lines with bars in them.' } }
    $id = [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff'); $folder = "$Rounds/$id"; $letters = @(0..($many - 1)); if ($Asked.hidden) { $letters = @($letters | Get-Random -Shuffle) }
    $takes = @(0..($many - 1) | ForEach-Object { [ordered]@{ take = $_ + 1; letter = "$($Letters[$letters[$_]])"; seed = $seed + $_ } }); $null = New-Item -ItemType Directory $folder
    Write-Record "$folder/round.json" ([ordered]@{ id = $id; title = Limit-Lines "$($Asked.title)"; hidden = [bool]$Asked.hidden; estimate = $Asked.estimate; maker = [IO.Path]::GetFileName($Maker); knobs = $knobs; takes = $takes })
    @{ id = $id }
}
# Every tap saves the whole judgement again, beside what made each take.
function Save-Marks([string]$Id, $Asked) {
    $folder = Get-RoundFolder $Id; $round = Read-Record "$folder/round.json"; $order = @($Asked.order | Where-Object { $_ })
    $takes = foreach ($take in $round.takes) {
        $mark = $Asked.takes.($take.letter)
        [ordered]@{ take = $take.take; letter = $take.letter; seed = $take.seed; rank = $order.IndexOf($take.letter) + 1; tags = @($mark.tags | Where-Object { $_ }); comment = "$($mark.comment)" }
    }
    Write-Record "$folder/marks.json" ([ordered]@{ saved = [DateTime]::Now.ToString('s'); revealed = [bool]$Asked.revealed; takes = @($takes); knobs = $round.knobs })
    @{ saved = $true }
}

function Send-Bytes($Response, [byte[]]$Bytes, [string]$Type) { $Response.ContentType = $Type; $Response.ContentLength64 = $Bytes.Length; $Response.OutputStream.Write($Bytes, 0, $Bytes.Length) }
function Send-Answer($Response, $Value) { Send-Bytes $Response ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json $Value -Depth 9 -Compress))) 'application/json; charset=utf-8' }
function Send-Sound($Request, $Response, [string]$Path) {
    # Browsers ask for a piece at a time so that you can skip around in the song.
    $file = [IO.File]::OpenRead($Path)
    try {
        $from = 0L; $to = $file.Length - 1; $range = [regex]::Match("$($Request.Headers['Range'])", '^bytes=(\d+)-(\d*)$')
        if ($range.Success) { $from = [long]$range.Groups[1].Value; if ($range.Groups[2].Value) { $to = [Math]::Min($to, [long]$range.Groups[2].Value) }; if ($from -gt $to) { $Response.StatusCode = 416; return }; $Response.StatusCode = 206; $Response.AddHeader('Content-Range', "bytes $from-$to/$($file.Length)") }
        $Response.AddHeader('Accept-Ranges', 'bytes'); $Response.ContentType = 'audio/wav'; $Response.ContentLength64 = $to - $from + 1; $file.Position = $from
        $piece = [byte[]]::new(256KB); $left = $to - $from + 1
        while ($left -gt 0) { $n = $file.Read($piece, 0, [Math]::Min($piece.Length, $left)); if (-not $n) { break }; $Response.OutputStream.Write($piece, 0, $n); $left -= $n }
    } finally { $file.Dispose() }
}

function Invoke-Request($Context) {
    $request = $Context.Request; $response = $Context.Response; $response.AddHeader('Cache-Control', 'no-store'); $path = $request.Url.AbsolutePath; $id = $request.QueryString['id']
    if ($request.HttpMethod -eq 'POST') {
        # Only this page may change anything: another site open in the browser can't send this kind of request here.
        if ($request.ContentType -notlike 'application/json*' -or ($request.Headers['Origin'] -and $request.Headers['Origin'] -ne $Site)) { throw 'Not from this page.' }
        $asked = [IO.StreamReader]::new($request.InputStream, [Text.Encoding]::UTF8).ReadToEnd() | ConvertFrom-Json
        switch ($path) {
            '/api/rounds' { Send-Answer $response (New-Round $asked) }
            '/api/marks' { Send-Answer $response (Save-Marks $id $asked) }
            '/api/stop' {
                $folder = Get-RoundFolder $id; $running = (Get-NextRound $Rounds) -eq (Get-Item $folder).FullName
                if ((Get-RoundState $folder) -eq 'waiting') { if ($running) { Stop-Worker }; Write-Whole "$folder/stopped.txt" '' }
                Send-Answer $response @{ stopped = $true }
            }
            '/api/again' { $folder = Get-RoundFolder $id; Remove-Item "$folder/stopped.txt", "$folder/error.txt" -ErrorAction Ignore; Send-Answer $response @{ again = $true } }
            default { $response.StatusCode = 404 }
        }
        return
    }
    switch -Regex ($path) {
        '^/$' { Send-Bytes $response ([IO.File]::ReadAllBytes("$PSScriptRoot/page.html")) 'text/html; charset=utf-8' }
        '^/api/state$' {
            $list = @(Get-ChildItem $Rounds -Directory | Where-Object { Test-Path "$($_.FullName)/round.json" } | Sort-Object Name -Descending | Select-Object -First 40 | ForEach-Object { Get-Round $_.Name })
            Send-Answer $response ([ordered]@{ weights = @(Get-WeightFiles); missing = @(Get-Missing); files = $Files; songs = $Rounds; rounds = $list })
        }
        '^/(sound|score)/([\d-]+)/([A-H])$' {
            $kind, $id, $letter = $Matches[1..3]; $folder = Get-RoundFolder $id; $take = (Read-Record "$folder/round.json").takes | Where-Object letter -CEQ $letter
            $file = $kind -eq 'sound' ? "$folder/take-$($take.take).wav" : "$folder/score-$($take.take).abc"
            if (-not $take -or -not (Test-Path $file)) { $response.StatusCode = 404 } elseif ($kind -eq 'sound') { Send-Sound $request $response $file } else { Send-Bytes $response ([IO.File]::ReadAllBytes($file)) 'text/plain; charset=utf-8' }
        }
        default { $response.StatusCode = 404 }
    }
}

$listener = [Net.HttpListener]::new(); $listener.Prefixes.Add("$Site/"); $listener.Start()
"The page is at $Site and songs are kept in $Rounds. Ctrl+C stops it."; foreach ($gap in Get-Missing) { "Missing: $gap. See ./Get-KnobsFiles.ps1" }
if (-not $NoBrowser) { if ($IsWindows) { Start-Process $Site } else { "Open $Site in a browser." } }
try {
    $next = $listener.GetContextAsync()
    while ($true) {
        if ($next.Wait(500)) {
            $context = $next.Result; $next = $listener.GetContextAsync()
            try { Invoke-Request $context }
            catch { try { $context.Response.StatusCode = 400; Send-Answer $context.Response @{ problem = $_.Exception.Message } } catch { } }   # the browser may have gone
            finally { try { $context.Response.Close() } catch { } }
        }
        Update-Worker
    }
} finally { Stop-Worker; $listener.Close() }
