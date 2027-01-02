# Makes the songs in the queue on this computer's processor, oldest round first, and leaves when none are left.
# A maker is any script that takes these three folders and keeps this bargain, so another one can take its place:
#   it reads   rounds/ID/round.json    the knobs, and one seed for each take
#   it writes  rounds/ID/take-N.wav, score-N.abc, now.json (how far it is), times.json, and at the end done.txt or error.txt
# Whatever a round already has is kept, so a round that was cut off goes on from there.
param([Parameter(Mandatory)][string]$Rounds, [Parameter(Mandatory)][string]$Files)
$ErrorActionPreference = 'Stop'
$env:YUE2_WORK = $Files; $env:YUE2_GGML = Join-Path $Files 'ggml'
. $PSScriptRoot/../song-handoff/scripts/Tokenizer.ps1; . $PSScriptRoot/../song-handoff/scripts/Yue2.ps1
. $PSScriptRoot/Knobs.Common.ps1

$Loaded = ''; $Net = $null
if ($IsWindows) {
    # Ask Windows not to sleep until this process ends.
    $module = [Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly('Knobs.Awake', 'Run').DefineDynamicModule('Awake'); $type = $module.DefineType('Awake', 'Public, Abstract, Sealed')
    $type.DefinePInvokeMethod('SetThreadExecutionState', 'kernel32.dll', 'Public, Static, PinvokeImpl', 'Standard', [uint], [type[]]@([uint]), 'Winapi', 'Unicode').SetImplementationFlags('PreserveSig')
    $null = $type.CreateType()::SetThreadExecutionState([uint]2147483649)
}

function Get-FreeBytes {
    if ($IsWindows) { return [long](Get-CimInstance Win32_OperatingSystem -Property FreePhysicalMemory).FreePhysicalMemory * 1KB }
    [long][regex]::Match([IO.File]::ReadAllText('/proc/meminfo'), 'MemAvailable:\s+(\d+)').Groups[1].Value * 1KB
}

function Invoke-Round([string]$Folder) {
    $script:Here = $Folder   # where $tell writes: the engine calls it from outside this function
    $round = Read-Record "$Folder/round.json"; $k = $round.knobs; $seeds = @($round.takes | ForEach-Object { [int]$_.seed }); $many = $seeds.Count
    $script:Told = [DateTime]::MinValue; $script:Doing = ''
    $tell = {
        param($Stage, $Done, $Of)
        $now = [DateTime]::UtcNow; if ($Stage -eq $script:Doing -and $Done -lt $Of -and ($now - $script:Told).TotalSeconds -lt 1) { return }
        $script:Doing = $Stage; $script:Told = $now; Write-Record "$script:Here/now.json" ([ordered]@{ stage = $Stage; done = $Done; of = $Of; take = $script:Take; at = $now.ToString('o') })
    }
    $times = [ordered]@{ weights = [IO.Path]::GetFileName($k.weights); load = 0.0; tune = 0.0; sing = 0.0; paint = 0.0; sound = 0.0; codes = 0; notes = 0; prompt = 0; sung = 0; painted = 0; together = 0; steps = [int]$k.steps; guided = $k.guidance -gt 1 }
    $clock = [Diagnostics.Stopwatch]::StartNew(); $script:Take = 0
    if ($script:Loaded -ne $k.weights) {
        if ($script:Net) { [Yue2Net]::Lib::ggml_free($script:Net.Weights); $script:Net = $null; $script:Loaded = '' }
        $null = & $tell 'loading the weights' 0 1; [Yue2Net]::PoolBytes = 2GB; $script:Net = [Yue2Writer]::new($k.weights); $script:Loaded = $k.weights
    }
    $net = $script:Net; $net.Tell = $tell; $times.load = $clock.Elapsed.TotalSeconds
    [Yue2Writer]::Lately = $k.window; [Yue2Writer]::Dearer = $k.repeat; [Yue2Writer]::TopCount = $k.topcount; [Yue2Writer]::TopShare = $k.topshare; [Yue2Writer]::Warmth = $k.warmth

    # What she is asked, up to the place where the score goes.
    $words = Limit-Lines $k.lyrics
    $free = $k.tune -eq 'none'; $chords = $k.tune -ne 'paste' -or $k.score -match '"[A-G]'
    $order = $free ? 'Generate music with codec tokens from the given conditions.' : $chords ? 'Generate a chord-annotated ABC transcription, then generate music with codec tokens from the given conditions.' : 'Generate a melody-only ABC transcription without chord symbols, then generate music with codec tokens from the given conditions.'
    $ask = { param($Text) $said = toks "$order`n[Tags]`n$($k.style)`n[Lyrics]`n$Text`n"; [int[]](@(151643) + $said + 151847) }

    # The score of each take. Takes that share one are sung together.
    $scores = [object[]]::new($many)
    for ($i = 0; $i -lt $many; $i++) {
        $file = "$Folder/score-$($i + 1).abc"
        if ($free) { $scores[$i] = ''; continue }
        if (-not (Test-Path $file)) {
            if ($k.tune -eq 'paste') { $abc = Limit-Lines $k.score; $abc += "`n" }
            elseif ($i -and -not $k.tuneEach) { $abc = $scores[0] }
            else {
                $script:Take = $i + 1; $clock.Restart(); $null = & $tell 'writing the tune' 0 2500; $head = New-ScoreHead $k; $start = toks $head; [int[]]$prompt = (& $ask "$words`n") + $start
                Set-Room ($prompt.Length); $notes = $net.Compose($prompt, 2500, $seeds[$i]); $abc = $head + (untoks $notes); $times.tune += $clock.Elapsed.TotalSeconds; $times.notes += $notes.Length
            }
            Write-Whole $file $abc
        }
        $scores[$i] = [IO.File]::ReadAllText($file)
    }

    # Codes.
    $prompts = [object[]]::new($many); $codes = [object[]]::new($many)
    foreach ($group in (0..($many - 1) | Group-Object { $scores[$_] })) {
        $who = @($group.Group); $abc = $scores[$who[0]]; [int[]]$notes = @(); if ($abc) { $notes = toks $abc }
        $length = $free ? [int]$k.seconds * 25 : (Measure-Score $abc).Codes; if ($k.seconds -gt 0) { $length = [Math]::Min($length, [int]$k.seconds * 25) }
        if ($length -lt 50) { throw 'The score is under two seconds long, or its "V: Vocal" lines are missing.' }
        [int[]]$end = $notes + 151848, 151851; [int[]]$prompt = (& $ask "$words`n") + $end; [int[]]$bare = (& $ask '') + $end; $times.codes = $length; $times.prompt = $prompt.Length
        if ($prompt.Length + 2 * $length -gt 24576) { throw 'This is longer than YuE2 can hold: use fewer seconds or a shorter score.' }
        foreach ($i in $who) { $prompts[$i] = $prompt; if (Test-Path "$Folder/codes-$($i + 1).txt") { $codes[$i] = Read-Codes "$Folder/codes-$($i + 1).txt" } }
        $left = @($who | Where-Object { $null -eq $codes[$_] }); if (-not $left.Count) { continue }
        Set-Room ($prompt.Length); $each = [Yue2Writer]::CacheBytes($prompt.Length + $length) * ($k.guidance -gt 1 ? 2 : 1)
        while ($left.Count) {
            $fit = [Math]::Max(1, [Math]::Min($left.Count, [Math]::Floor(((Get-FreeBytes) - 1.5GB) / $each))); $now = @($left[0..($fit - 1)]); $left = @($left | Select-Object -Skip $fit)
            $script:Take = $now[0] + 1; $clock.Restart(); $null = & $tell 'singing' 0 $length; $sung = $net.SingTakes($prompt, $bare, $length, [float]($k.guidance - 1), [int[]]$seeds[$now])
            for ($j = 0; $j -lt $fit; $j++) { $codes[$now[$j]] = $sung[$j]; Write-Whole "$Folder/codes-$($now[$j] + 1).txt" ($sung[$j] -join ' ') }
            $times.sing += $clock.Elapsed.TotalSeconds; $times.sung += $fit; $times.together = [Math]::Max($times.together, $fit)
        }
    }

    # Sound.
    for ($i = 0; $i -lt $many; $i++) {
        $wav = "$Folder/take-$($i + 1).wav"; if (Test-Path $wav) { continue }; if (-not $codes[$i].Length) { throw "Take $($i + 1) has no codes." }
        $script:Take = $i + 1; $clock.Restart(); $null = & $tell 'making the sound' 0 ([int]$k.steps); [int[]]$ids = $prompts[$i] + @($codes[$i] | ForEach-Object { $_ + 151853 }) + 151852; Set-Room $ids.Length
        $latents = $net.Paint($ids, [Yue2Writer]::Noise($codes[$i].Length * 64, 831001), [int]$k.steps); $times.paint += $clock.Elapsed.TotalSeconds; $clock.Restart()
        [Yue2Net]::Room(5.5GB); if (-not $script:Sound) { $script:Sound = [Yue2Sound]::new($SoundFile) }; $script:Sound.Tell = $tell
        $pcm = $script:Sound.Decode($latents); [Yue2Sound]::Save("$wav.part", $pcm); [IO.File]::Move("$wav.part", $wav, $true); $times.sound += $clock.Elapsed.TotalSeconds; $times.painted++
        [Yue2Net]::Room(256MB)
    }
    Write-Record "$Folder/times.json" $times
}

# Working room for reading $n tokens at once, from measured use: 323 MB at 900 tokens, 617 MB at 1,450.
function Set-Room([int]$n) { [Yue2Net]::Room([long](1.25 * (200MB + 260.0 * $n * $n))) }

while ($nextRound = Get-NextRound $Rounds) {
    try { Invoke-Round $nextRound; Write-Whole "$nextRound/done.txt" ([DateTime]::UtcNow.ToString('o')) }
    catch { Write-Whole "$nextRound/error.txt" "$($_.Exception.Message)`n$($_.ScriptStackTrace)" }
}
