# Text to sound through the generator that starts once and stops once. Front end workers make passages in any order, the live
# input (Kokoro.LiveInput.ps1) turns them into spans in theirs, and the DSP runs in one call from start to stop.
# $Session holds what the caller opened: Abi, Native, Invoke, Handle, Weights, Tables (bytes), Payloads (freed by the caller),
# Ring (live-ring.clixml's numbers), InputType, System (PowerML.ps1), Composition, Scales, Workers. CallScript stands in for the
# DSP in tools/Test-LiveSession.ps1. FollowPitch makes the voice levels follow the running pitch in place of one steady set per voice.
function Open-KokoroLive($Session) {
    $M = [Runtime.InteropServices.Marshal]; $r = $Session.Ring
    $live = [hashtable]::Synchronized(@{ Session = $Session; Ring = $r; M = $M; Jobs = [Collections.Concurrent.BlockingCollection[object]]::new(); Waiting = [Collections.Generic.Queue[object]]::new(); Sound = [Collections.Generic.List[byte[]]]::new(); Pinned = [Collections.Generic.List[object]]::new() })
    foreach ($name in 'Weights', 'Tables') { $p = & $Session.Abi.NewSharedPayload $Session.Native $Session.$name; $Session.Payloads.Add($p); $live[$name] = $p }
    foreach ($name in 'Input', 'Output') { $p = & $Session.Abi.NewSharedPayload $Session.Native -AllocationBytes $r["${name}Bytes"]; $Session.Payloads.Add($p); $live[$name] = $p }
    $live.Base = $live.Input.Pointer
    # In the app the commands were added after its runspace opened, so the workers are given the same ones. Elsewhere pass State.
    $state = $Session.State ? $Session.State : [initialsessionstate]::CreateDefault2()
    # A command whose module isn't loaded yet is listed without its type; these two modules are what the front end uses.
    if (!$Session.State) { foreach ($module in 'Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management') { try { Import-Module $module -ErrorAction Stop } catch {} } }
    if (!$Session.State) { foreach ($command in Get-Command -CommandType Cmdlet | Where-Object ImplementingType) { if (!@($state.Commands[$command.Name]).Count) { $state.Commands.Add([Management.Automation.Runspaces.SessionStateCmdletEntry]::new($command.Name, $command.ImplementingType, $null)) } } }
    $live.Wake = [Threading.AutoResetEvent]::new($false); $live.State = $state; $ready = [Threading.CountdownEvent]::new($Session.Workers)
    # A desk for each front end thread. A passage takes one; the first words after a silence take all that are free, but leave one for the
    # passage after them if there is one, since a short one doesn't fill the first span alone. The passages behind wait until they have.
    # So sharing never puts more threads to work than there are workers.
    $live.Desks = [Threading.SemaphoreSlim]::new($Session.Workers)
    # They are ready after one sentence, and warm up on the others while there is nothing to read.
    $live.Rota = New-KokoroCrew $Session.Workers
    $live.Crew = @(for ($i = 0; $i -lt $Session.Workers; $i++) {
        $shell = [powershell]::Create(); $space = [runspacefactory]::CreateRunspace($state); $space.Open(); $shell.Runspace = $space
        $null = $shell.AddScript({ param($Script, $Composition, $Jobs, $Ready, $Heights, $Feed, $Scales, $Wake, $Desks, $Crew)
            $ErrorActionPreference = 'Stop'
            try { . $Script; $system = Open-Kokoro $Script '' $Composition; $voices = @{}; if ($Heights) { foreach ($name in $Heights.Keys) { $system.Manifest.VoicePacks.Height[$name] = [double]$Heights[$name] } }; $null = Start-KokoroStages $system 0 0; $own = @{ Next = 1; Busy = $false } } finally { $null = $Ready.Signal() }
            # A text with more sounds than the front end reads at once is said in two, cut at the sentence end nearest its middle, or else
            # at a comma or a blank; and each of those again if need be. So no words are lost, however long a line somebody gives.
            $stages = { param($who, [string] $line, $first)
                try { return Invoke-KokoroStages $who $line @first } catch { $why = $_; if ($line.Length -lt 40 -or $why.Exception.Message -cne 'FAIL_PHONEMIZER') { throw }
                    foreach ($mark in '(?<=[.!?\u2026]["\u201D\u2019'')\]]*)\s+(?=\S)', '(?<=[,;:])\s+(?=\S)', '(?<=\S)\s+(?=\S)') { $at = @([regex]::Matches($line, $mark) | Sort-Object { [Math]::Abs(2 * $_.Index - $line.Length) })[0]; if ($at) { break } }
                    if (!$at) { throw $why }; & $stages $who $line.Substring(0, $at.Index) @{}; & $stages $who $line.Substring($at.Index + $at.Length) @{} } }
            while ($job = Receive-KokoroJob $system $Jobs $Crew $own) {
                if ($job.Dropped) { if ($job.Seated) { $job.Seated.Set() }; continue }
                if ($job.After) { $job.After.Wait() }; $Desks.Wait(); $seats = 1
                if ($job.Seated) { while ($seats -lt $job.Seats -and $Desks.Wait(0)) { $seats++ }; $job.Seated.Set() }
                $watch = [Diagnostics.Stopwatch]::StartNew(); $haste = @{}
                # First words: the levels can start once the pitch is settled, the generator once its first span's ticks are made.
                if ($job.Seated -and (Get-Command Invoke-KokoroStages).Parameters.ContainsKey('Haste')) { $haste.Haste = @{ Threads = $seats; Lead = $job.Lead
                    Shaped = { param($p, $s) $job.F0 = [float[]]$p.Clone(); $job.Style = $s; $job.Shaped = $true; $null = $Wake.Set()
                        # The second passage has to make what the first leaves of a span.
                        if ($job.Follows -and $job.Follows.Shaped) { $left = $job.Lead - $job.Follows.F0.Length; while ($left -le 0) { $left += 384 }; $haste.Haste.Lead = $left } }.GetNewClosure()
                    Early = { param($all, $made) $n = $all.Length / 512; if ($made -lt $n -and !$job.Early) { $some = [float[]]::new(512 * $made); for ($c = 0; $c -lt 512; $c++) { [Array]::Copy($all, $c * $n, $some, $c * $made, $made) }; $job.Early = $Feed::Round($some, $Scales); $null = $Wake.Set() } }.GetNewClosure() } }
                try { $one = $system; if ($job.Voice) { if (!$voices.ContainsKey($job.Voice)) { $voices[$job.Voice] = Select-Kokoro $system @{ Voice = $job.Voice } }; $one = $voices[$job.Voice] }; $made, $more = @(& $stages $one $job.Text $haste)
                    $part = $made.Field; if ($job.Early) { $n = $made.F0.Length; $was = $job.Early.Length / 512; $part = [float[]]::new(512 * ($n - $was)); for ($c = 0; $c -lt 512; $c++) { [Array]::Copy($made.Field, $c * $n + $was, $part, $c * ($n - $was), $n - $was) } }
                    $job.Cells = $Feed::Round($part, $Scales); $job.F0 = $made.F0; $job.Style = $made.Style; if ($more) { $job.More = [Collections.Generic.Queue[object]]::new(); foreach ($next in $more) { $job.More.Enqueue(@{ Cells = $Feed::Round($next.Field, $Scales); F0 = $next.F0 }) } } } catch { $job.Error = "$($_.Exception.Message) $($_.ScriptStackTrace)" } finally { $null = $Desks.Release($seats) }
                $job.Seats = $seats; $job.Ms = $watch.Elapsed.TotalMilliseconds; $job.Done = $true; $null = $Wake.Set()
            } }).AddArgument($Session.System).AddArgument($Session.Composition).AddArgument($live.Jobs).AddArgument($ready).AddArgument($Session.Heights).AddArgument($Session.InputType).AddArgument($Session.Scales).AddArgument($live.Wake).AddArgument($live.Desks).AddArgument($live.Rota)
        [pscustomobject]@{ Shell = $shell; Space = $space; Working = $shell.BeginInvoke() } })
    $live.Kokoro = Open-Kokoro $Session.System '' $Session.Composition
    $live.Style = Open-KokoroGeneratorStyle $live.Kokoro $Session.Tables
    # One worker makes the voice levels as soon as their speech is known.
    $live.LevelJobs = [Collections.Concurrent.BlockingCollection[object]]::new(); $shell = [powershell]::Create(); $space = [runspacefactory]::CreateRunspace($state); $space.Open(); $shell.Runspace = $space; $null = $ready.AddCount()
    $null = $shell.AddScript({ param($Script, $Jobs, $Ready, $Style, $Wake, $Feed, $System, $Follow)
        $ErrorActionPreference = 'Stop'; $tables = @{}; $middles = @{}; $own = { param($name, $middle, $wide) if ($middles[$name] -ne $middle) { $tables[$name] = [float[]](Get-KokoroVoiceLevels $System $Style $name -Follow:$Follow -Middle $middle -Wide $wide); $middles[$name] = $middle } }
        try { . $Script; . $own ([string]$System.Composition.Voice) $Feed::HeartMiddle $Feed::HeartWide } finally { $null = $Ready.Signal() }
        foreach ($job in $Jobs.GetConsumingEnumerable()) {
            # Assigned whole: as a value of an expression the pipeline would unroll the bytes.
            $watch = [Diagnostics.Stopwatch]::StartNew()
            try { . $own $job.Voice $job.Middle $job.Wide; $made = Get-KokoroGeneratorCoefficients $Style $job.Style $tables[$job.Voice] ([float[]]$Feed::Typical($job.Mean, $job.Spread)); if ($made -isnot [byte[]]) { throw 'The levels came back in pieces.' }; $job.Kms = $made } catch { $job.Error = "$($_.Exception.Message) $($_.ScriptStackTrace)" }
            $job.Ms = $watch.Elapsed.TotalMilliseconds; $job.Done = $true; $null = $Wake.Set()
        } }).AddArgument($Session.System).AddArgument($live.LevelJobs).AddArgument($ready).AddArgument($live.Style).AddArgument($live.Wake).AddArgument($Session.InputType).AddArgument($live.Kokoro).AddArgument([bool]$Session.FollowPitch)
    $live.Crew += [pscustomobject]@{ Shell = $shell; Space = $space; Working = $shell.BeginInvoke() }
    $ready.Wait(); foreach ($one in $live.Crew) { if ($one.Working.IsCompleted) { $null = $one.Shell.EndInvoke($one.Working); throw 'A front end worker stopped.' } }
    # The DSP call: tile count, input, weights, tables, output.
    $pin = { param([byte[]] $bytes) $h = [Runtime.InteropServices.GCHandle]::Alloc($bytes, 'Pinned'); $live.Pinned.Add($h); $h.AddrOfPinnedObject() }
    $live.Arguments = $M::AllocHGlobal(80); $at = 0
    foreach ($pair in @((& $pin ([BitConverter]::GetBytes([uint32]$r.Tiles))), 4L), @($live.Input.Pointer, [long]$r.InputBytes), @($live.Weights.Pointer, [long]$Session.Weights.Length), @($live.Tables.Pointer, [long]$Session.Tables.Length), @($live.Output.Pointer, [long]$r.OutputBytes)) {
        $M::WriteIntPtr($live.Arguments, $at, $pair[0]); $M::WriteInt64($live.Arguments, $at + 8, $pair[1]); $at += 16 }
    $live.CallSpace = [runspacefactory]::CreateRunspace($state); $live.CallSpace.Open()
    $live.Slot = [byte[]]::new($r.SlotBytes); $live.Switches = [byte[]]::new(64); $live.Parts = @(@(128, 0, 55296), @(221312, 73728, 27648), @(331904, 55296, 18432), @(405632, 101376, 9216))
    $live
}

# Starts the one DSP call. $Origin: spans taken to have gone before, for testing long runs without speaking for days.
function Start-KokoroLive($Live, [long] $Origin = 0) {
    $M = $Live.M; $r = $Live.Ring
    $Live.Feed = $Live.Session.InputType::new([int]$r.LoopFirst, [int]$r.Closing, [int]$r.XBytes, [int]$r.SeedsAt, [int]$r.SlotBytes, 1, 5417); $Live.Feed.Origin = $Origin; $Live.Feed.Following = [bool]$Live.Session.FollowPitch
    $M::Copy([byte[]]::new(4096), 0, $Live.Base, 4096); $M::WriteInt32($Live.Base, 72, [BitConverter]::ToInt32([BitConverter]::GetBytes([long]($Origin % 4294967296 * 115200 % 4294967296)), 0))
    $Live.Taken = 0L; $Live.Mute = 0L; $Live.Sound.Clear(); $Live.Samples = 0L; $Live.FirstAt = $null; $Live.Sets = @{}; $Live.Kept = 0L; $Live.Asked = 0L; $Live.Voices = [Collections.Generic.List[object]]::new(); $Live.Speakers = @{}; $Live.LevelMs = 0.0; $Live.LevelSets = 0; $Live.PackMs = 0.0; $Live.CopyMs = 0.0; $Live.DspWaitMs = 0.0; $Live.SentAt = [Collections.Generic.List[double]]::new(); $Live.DoneAt = [Collections.Generic.List[double]]::new(); $Live.Spans = [Collections.Generic.List[object]]::new(); $Live.FrontMs = 0.0; $Live.Idle = $null; $Live.IdleSpans = 0; $Live.IdleMs = $Live.Session.IdleMs ? $Live.Session.IdleMs : 30000
    $Live.Clock = [Diagnostics.Stopwatch]::StartNew()
    $Live.Call = [powershell]::Create(); $Live.Call.Runspace = $Live.CallSpace
    $null = $Live.Call.AddScript($Live.Session.CallScript ? $Live.Session.CallScript : { param($Invoke, $Arguments) [int]$Invoke.DynamicInvoke($Arguments) }).AddArgument($Live.Session.Invoke).AddArgument([object[]]@($Live.Session.Handle, [uint32]0x02040100, $Live.Arguments))
    $Live.Calling = $Live.Call.BeginInvoke()
}

# Text to say next, a passage at a time. Returns at once. -Voice: a name from the manifest's Voices (its pack beside the
# system); without it, the composition's own. The voice can change from one passage to the next; the levels follow.
function Add-KokoroLiveText($Live, [string[]] $Text, [string] $Voice) { foreach ($job in Start-KokoroLiveText $Live $Text $Voice) { $Live.Waiting.Enqueue($job) } }

# Text that may be said later, such as a reply to someone still talking: the workers prepare it now, and nothing is heard. Say it
# with Add-KokoroLivePrepared, or drop it with Stop-KokoroLiveText when it has changed. An interruption leaves it alone.
function Start-KokoroLiveText($Live, [string[]] $Text, [string] $Voice) {
    $after = $null; $lead = $null
    foreach ($one in $Text) { $job = [hashtable]::Synchronized(@{ Text = $one; Voice = $Voice; Done = $false; Error = $null; Dropped = $false; After = $after })
        # With nothing else to be said these are the first words: the free workers share them and the passage after them.
        if (!$after -and !$Live.Waiting.Count) { $lead = $job; $job.Lead = $Live.Feed ? [Math]::Max(1, $Live.Feed.Lead()) : 416; $job.Seats = $Text.Count -gt 1 ? [Math]::Max(1, $Live.Session.Workers - 1) : $Live.Session.Workers }
        elseif ($lead) { $job.Lead = $lead.Lead; $job.Follows = $lead; $job.Seats = 1; $lead = $null }
        if ($job.Lead) { $after = $job.Seated = [Threading.ManualResetEventSlim]::new($false) }
        $Live.Jobs.Add($job); $job }
}
function Add-KokoroLivePrepared($Live, [object[]] $Prepared) { foreach ($job in $Prepared) { if ($job.Dropped) { throw 'This text was dropped.' }; $Live.Waiting.Enqueue($job) } }
# A worker already on it finishes that passage; the others are never begun.
function Stop-KokoroLiveText([object[]] $Prepared) { foreach ($job in $Prepared) { $job.Dropped = $true } }

# Speech the front end has finished already, in pieces of any size that follow each other without a seam: Field, F0 and
# Style, as Step-KokoroTalk of the front end's moving window gives them. Nothing uses this unless its caller does: text still goes
# through the workers. Give a new voice's pieces its name.
function Add-KokoroLivePiece($Live, [object[]] $Piece, [string] $Voice) {
    foreach ($one in $Piece) { $Live.Waiting.Enqueue([hashtable]::Synchronized(@{ Voice = $Voice; Cells = $Live.Session.InputType::Round($one.Field, $Live.Session.Scales); F0 = $one.F0; Style = $one.Style; Done = $true; Error = $null; Dropped = $false; Ms = 0.0 })) }
}

# The next span into its slot, with its level sets. False while one of those is still being made.
function Send-KokoroLiveSpan($Live) {
    $M = $Live.M; $r = $Live.Ring; $feed = $Live.Feed; $k = $feed.Next; $q = $k % $r.Slots
    $watch = [Diagnostics.Stopwatch]::StartNew(); $levelAt = [long]$r.LevelsAt + $q * $r.LevelSlotBytes; $levels = [long[]]$feed.Levels(); $there = $true
    $banks = @(for ($e = 0; $e -lt $levels.Length; $e += 2) { $Live.Sets[$levels[$e]] }); if (!$banks.Count) { $banks = @(@{ Done = $true; Kms = [byte[]]::new(110592) }) }
    foreach ($set in $banks) { if ($set.Error) { throw $set.Error }; $there = $there -and $set.Done }
    if (!$there) { return $false }
    $Live.LevelMs += $watch.Elapsed.TotalMilliseconds; $watch.Restart()
    for ($bank = 0; $bank -lt $banks.Count; $bank++) { foreach ($part in $Live.Parts) { $M::Copy($banks[$bank].Kms, $part[1], [IntPtr]::Add($Live.Base, [int]($levelAt + $part[0] + $bank * $part[2])), $part[2]) } }
    [Buffer]::BlockCopy([int[]]$Live.Session.InputType::Switches($levels), 0, $Live.Switches, 0, 64); $M::Copy($Live.Switches, 0, [IntPtr]::Add($Live.Base, [int]$levelAt), 64)
    $feed.Take($Live.Slot); $M::Copy($Live.Slot, 0, [IntPtr]::Add($Live.Base, [int]([long]$r.At + $q * $r.SlotBytes)), $Live.Slot.Length)
    while ($Live.Voices.Count -gt 1 -and $Live.Voices[1].From -lt 384 * $k - 2048) { $Live.Voices.RemoveAt(0) }
    [Threading.Thread]::MemoryBarrier(); $M::WriteInt32($Live.Base, 0, [int]($k + 1)); $Live.SentAt.Add($Live.Clock.Elapsed.TotalMilliseconds); $Live.CopyMs += $watch.Elapsed.TotalMilliseconds
    if ($levels.Length) { while ($Live.Kept -lt $levels[0]) { $Live.Sets.Remove($Live.Kept); $Live.Kept++ } }
    $true
}

# Has the level worker make every level set there is by now, to be there when its span goes. A voice's steady set is made once.
function Request-KokoroLiveLevels($Live) {
    for (; $Live.Asked -lt $Live.Feed.Sets; $Live.Asked++) {
        $level = [double[]]$Live.Feed.Level($Live.Asked); $who = $Live.Speakers[[int]$level[0]]
        if ($who.Set -and !$Live.Feed.Following) { $Live.Sets[$Live.Asked] = $who.Set; continue }
        $set = $who.Set = [hashtable]::Synchronized(@{ Style = $who.Style; Voice = $who.Name; Middle = $who.Middle; Wide = $who.Wide; Mean = $level[1]; Spread = $level[2]; Kms = $null; Done = $false; Error = $null }); $Live.Sets[$Live.Asked] = $set; $Live.LevelSets++; $Live.LevelJobs.Add($set)
    }
}

# Who says this passage: a number for the feed, the voice's row and its volume. New voices start from their own middle pitch.
function Get-KokoroLiveSpeaker($Live, $Job) {
    $name = $Job.Voice ? $Job.Voice : [string]$Live.Kokoro.Composition.Voice; $who = $Live.Speakers[$name]; if ($who) { return $who }
    $heights = $Live.Kokoro.Manifest.VoicePacks['Height']; $height = if ($Live.Session.Heights -and $Live.Session.Heights[$name]) { [double]$Live.Session.Heights[$name] } elseif ($heights -and $heights[$name]) { [double]$heights[$name] } else { 1.0 }
    $who = [pscustomobject]@{ Name = $name; Middle = $height * $Live.Session.InputType::HeartMiddle; Wide = $height * $Live.Session.InputType::HeartWide; Number = $Live.Speakers.Count -shr 1; Style = $Job.Style; Gain = Get-KokoroLiveGain $Live $name; Set = $null }
    $Live.Speakers[$name] = $who; $Live.Speakers[[int]$who.Number] = $who; $Live.Feed.Voice($who.Number, $who.Middle, $who.Wide); $who
}

# A calibrated voice's own volume (GainDb in the manifest), in 1/32768. Heart and every other voice: 32768, left as made.
function Get-KokoroLiveGain($Live, [string] $Voice) {
    if (!$Voice) { $Voice = $Live.Kokoro.Composition.Voice }
    $all = $Live.Kokoro.Manifest.VoicePacks['Calibrated']; $db = if ($all -and $all[$Voice]) { [double]$all[$Voice].GainDb } else { 0.0 }
    [int][Math]::Round(32768 * [Math]::Pow(10, $db / 20))
}

# Each voice's volume on its own part of a piece of sound that starts at sample $At of the stream.
function Set-KokoroLiveVolume($Live, [byte[]] $Sound, [long] $At) {
    $count = $Sound.Length / 2; $start = 0
    while ($start -lt $count) {
        # The voice here is the last one given whose passage has begun; it goes on to the next passage's start.
        $gain = 32768; $end = $count
        foreach ($voice in $Live.Voices) { $from = 300 * $voice.From - $At; if ($from -le $start) { $gain = $voice.Gain; $end = $count } elseif ($from -lt $end) { $end = [int]$from } }
        if ($gain -ne 32768) { $Live.Session.InputType::Trim($Sound, $start, $end - $start, $gain) }; $start = $end
    }
}

# Does whatever can be done now, and says whether that was anything. -Hold keeps unfinished speech back: more is coming.
function Step-KokoroLive($Live, [switch] $Hold, [switch] $Stop) {
    $M = $Live.M; $r = $Live.Ring; $feed = $Live.Feed; $done = $M::ReadInt32($Live.Base, 128)
    # The generator's own times for the span it finished last, in milliseconds and cycles; one it has already written over is left out.
    if ($Live.DoneAt.Count -lt $done) { $t = [long[]]::new(4); $M::Copy([IntPtr]::Add($Live.Base, 160), $t, 0, 4); [Threading.Thread]::MemoryBarrier(); if ($t[3] -and $M::ReadInt32($Live.Base, 128) -eq $done) { $Live.Spans.Add([pscustomobject]@{ Span = $done - 1; From = $t[0] / 19200.0; Ms = ($t[2] - $t[0]) / 19200.0; Cycles = $t[3] - $t[1] }) } }
    while ($Live.DoneAt.Count -lt $done) { $Live.DoneAt.Add($Live.Clock.Elapsed.TotalMilliseconds) }
    # The generator has nothing to work on: how long, as seen from here.
    if ($done -eq $feed.Next) { $Live.Idle ??= $Live.Clock.Elapsed.TotalMilliseconds } elseif ($null -ne $Live.Idle) { $Live.DspWaitMs += $Live.Clock.Elapsed.TotalMilliseconds - $Live.Idle; $Live.Idle = $null }
    if ($done -gt $Live.Taken) {
        $k = $Live.Taken; $slot = [long]$r.PcmAt + ($k % $r.Slots) * $r.PcmSlotBytes
        if ($k -ge $Live.Mute) { $pairs = [int[]]$feed.Speech($k); for ($i = 0; $i -lt $pairs.Length; $i += 2) { $bytes = [byte[]]::new(2 * $pairs[$i + 1]); $M::Copy([IntPtr]::Add($Live.Base, [int]($slot + 2 * $pairs[$i])), $bytes, 0, $bytes.Length); Set-KokoroLiveVolume $Live $bytes ([Math]::Max(0L, 115200L * $k - 4640) + $pairs[$i]); $Live.Sound.Add($bytes); $Live.Samples += $pairs[$i + 1]; $Live.FirstAt ??= $Live.Clock.Elapsed.TotalMilliseconds } }
        [Threading.Thread]::MemoryBarrier(); $M::WriteInt32($Live.Base, 4, [int]($k + 1)); $Live.Taken = $k + 1; return $true
    }
    if ($Live.Calling.IsCompleted -and (!$feed.Spans -or $done -lt $feed.Spans)) { throw "The generator returned early: $($Live.Call.EndInvoke($Live.Calling)), done $done, sent $($feed.Next)." }
    if ($feed.Ready()) { if ($feed.Next -lt $done + $r.Slots) { return Send-KokoroLiveSpan $Live }; return $false }
    if ($Live.Waiting.Count) {
        $job = $Live.Waiting.Peek()
        # Told once, and out of the way: what comes after a passage that failed is still said.
        if ($job.Error) { $null = $Live.Waiting.Dequeue(); $feed.Release(); $Live.Asked = [Math]::Min($Live.Asked, $feed.Sets); throw $job.Error }
        $done = $job.Done; $watch = [Diagnostics.Stopwatch]::StartNew()
        if (!$job.Planned) {
            if (!$done -and !$job.Shaped) { return $false }
            $who = Get-KokoroLiveSpeaker $Live $job; $Live.Voices.Add([pscustomobject]@{ From = $feed.Ticks; Gain = $who.Gain }); $feed.Plan($job.F0, $who.Number); $job.Planned = $true; $job.Laid = 0
            Request-KokoroLiveLevels $Live
            $Live.PackMs += $watch.Elapsed.TotalMilliseconds; return $true
        }
        # Its beginning, when that came first, then the rest.
        $early = $job.Early -and !$job.Laid; if (!$early -and !$done) { return $false }
        # Assigned whole: from an expression the pipeline would hand over its numbers one by one.
        if ($early) { $cells = $job.Early } else { $cells = $job.Cells }
        # A long piece goes in a span at a time: all of it may be more than the feed has room for.
        $all = $cells.Length / 512; $n = $all -gt 942 ? [Math]::Min(384, $all - [int]$job.Cut) : $all
        if (!$feed.Fits($n)) { return $false }
        if ($n -lt $all) { $cells = $Live.Session.InputType::Slice($cells, [int]$job.Cut, $n); $job.Cut += $n }
        $feed.LayPart($cells, $job.F0, $job.Laid); $job.Laid += $cells.Length / 512
        if ($job.Laid -eq $job.F0.Length) {
            # The rest of a text that was said in two or more.
            if ($job.More -and $job.More.Count) { $next = $job.More.Dequeue(); $job.Cells = $next.Cells; $job.F0 = $next.F0; $job.Early = $null; $job.Cut = 0; $job.Laid = 0; $job.Planned = $false }
            else { $null = $Live.Waiting.Dequeue(); $Live.FrontMs += $job.Ms }
        }
        $Live.PackMs += $watch.Elapsed.TotalMilliseconds; return $true
    }
    if (!$feed.Flushed) { if (!$Hold) { $feed.Flush(); Request-KokoroLiveLevels $Live; return $true }; return $false }
    # Silent for long: a silent span, which nobody hears, before the generator's wait limit of a minute.
    if (!$Stop -and !$feed.Spans -and $null -ne $Live.Idle -and $Live.Clock.Elapsed.TotalMilliseconds - $Live.Idle -gt $Live.IdleMs) { $feed.Idle(); Request-KokoroLiveLevels $Live; $Live.IdleSpans++; return $true }
    # The end mark goes before the span after which the generator reads it.
    if ($Stop -and !$feed.Spans) { $feed.End(); $M::WriteInt32($Live.Base, 8, [int]$feed.Spans); [Threading.Thread]::MemoryBarrier(); return $true }
    $false
}

# Runs until everything given has been said (or, with -Stop, until the generator has returned).
function Wait-KokoroLive($Live, [switch] $Stop, [int] $TimeoutMs = 20000) {
    $quiet = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if (Step-KokoroLive $Live -Stop:$Stop) { $quiet.Restart(); continue }
        if ($Stop) { if ($Live.Feed.Spans -and $Live.Taken -eq $Live.Feed.Spans) { break } }
        elseif (!$Live.Waiting.Count -and $Live.Feed.Flushed -and !$Live.Feed.Ready() -and $Live.Taken -eq $Live.Feed.Next) { break }
        if ($quiet.ElapsedMilliseconds -gt $TimeoutMs) { throw "Stalled: sent $($Live.Feed.Next), done $($Live.M::ReadInt32($Live.Base, 128)), taken $($Live.Taken), waiting $($Live.Waiting.Count)." }
        foreach ($one in $Live.Crew) { if ($one.Working.IsCompleted) { throw 'A front end worker stopped.' } }
        # Asleep until a worker is done, or for a millisecond: the processors are the front end's.
        $null = $Live.Wake.WaitOne(1)
    }
    if ($Stop) {
        $code = [int]$Live.Call.EndInvoke($Live.Calling)[0]; $Live.Call.Dispose(); $Live.Call = $null; $late = $Live.M::ReadInt32($Live.Base, 132)
        if ($code -or $late) { throw "The generator returned $code with $late spans that gave up waiting." }
    }
}

# Where the generator's time went, as seen from here (within about a millisecond): its middle time for a span that was there
# before it finished the last one (also in the run's first and last quarter), for one it had to wait for, and the time it had none.
function Get-KokoroLivePace($Live) {
    $busy = [Collections.Generic.List[double]]::new(); $waited = [Collections.Generic.List[double]]::new(); $starved = $Live.SentAt[0]
    for ($k = 1; $k -lt $Live.DoneAt.Count; $k++) { $late = $Live.SentAt[$k] - $Live.DoneAt[$k - 1]; if ($late -le 0) { $busy.Add($Live.DoneAt[$k] - $Live.DoneAt[$k - 1]) } else { $starved += $late; $waited.Add($Live.DoneAt[$k] - $Live.SentAt[$k]) } }
    $middle = { param($list) if (!$list.Count) { return 0.0 }; $list = [double[]]@($list); [Array]::Sort($list); $list[$list.Length -shr 1] }
    $n = $busy.Count -shr 2
    [pscustomobject]@{ SpanMs = & $middle $busy; FirstMs = & $middle $busy.GetRange(0, $n); LastMs = & $middle $busy.GetRange($busy.Count - $n, $n); WaitedMs = & $middle $waited; Backed = $busy.Count; Spans = $Live.DoneAt.Count; StarvedMs = $starved }
}

# The same from the generator's own clocks, a quarter of the run at a time: time and millions of cycles a span, and the core clock
# they give. Cycles that stay the same while the time grows mean a slower clock; more cycles mean waiting for memory.
function Get-KokoroLiveSpanClock($Live) {
    $all = @($Live.Spans); if ($all.Count -lt 4) { return 'none' }; $inv = [Globalization.CultureInfo]::InvariantCulture
    @(for ($q = 0; $q -lt 4; $q++) { $part = $all[[int][Math]::Floor($q * $all.Count / 4)..([int][Math]::Floor(($q + 1) * $all.Count / 4) - 1)]
        $ms = [double[]]@($part.Ms); $cycles = [double[]]@($part.Cycles); $clock = ($cycles | Measure-Object -Sum).Sum / ($ms | Measure-Object -Sum).Sum / 1000; [Array]::Sort($ms); [Array]::Sort($cycles)
        "$($ms[$ms.Length -shr 1].ToString('F2', $inv))ms/$(($cycles[$cycles.Length -shr 1] / 1e6).ToString('F2', $inv))M/$($clock.ToString('F0', $inv))MHz" }) -join ','
}

# Interrupted: nothing said so far is heard any more, and what was not made yet is not made.
function Clear-KokoroLive($Live) { Stop-KokoroLiveText $Live.Waiting.ToArray(); $Live.Waiting.Clear(); $Live.Feed.Drop(); $Live.Asked = [Math]::Min($Live.Asked, $Live.Feed.Sets); $Live.Mute = $Live.Feed.Next; $Live.FirstAt = $null }

function Get-KokoroLiveSound($Live) { $all = [byte[]]::new(2 * $Live.Samples); $at = 0; foreach ($part in $Live.Sound) { [Buffer]::BlockCopy($part, 0, $all, $at, $part.Length); $at += $part.Length }; , $all }

function Close-KokoroLive($Live) {
    # A call still running is told to end: the mark, then silent spans up to it.
    if ($Live.Call) { try { Clear-KokoroLive $Live; Wait-KokoroLive $Live -Stop -TimeoutMs 5000 } catch { } }
    $Live.Jobs.CompleteAdding(); $Live.LevelJobs.CompleteAdding(); foreach ($one in $Live.Crew) { try { $null = $one.Shell.EndInvoke($one.Working) } finally { $one.Shell.Dispose(); $one.Space.Dispose() } }
    $Live.CallSpace.Dispose(); foreach ($h in $Live.Pinned) { $h.Free() }; $Live.M::FreeHGlobal($Live.Arguments)
}
